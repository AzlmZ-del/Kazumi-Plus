import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef HostAddressLookup = Future<List<InternetAddress>> Function(String host);

class DohFallbackResolver {
  DohFallbackResolver({
    HostAddressLookup? systemLookup,
    HostAddressLookup? dohLookup,
    this.systemLookupTimeout = const Duration(seconds: 2),
    this.dohLookupTimeout = const Duration(seconds: 5),
  }) : _systemLookup = systemLookup ?? InternetAddress.lookup,
       _dohLookup = dohLookup ?? _queryDoh;

  static const _dohEndpointHost = 'dns.alidns.com';
  static const _dohPath = '/resolve';
  static const _fallbackRecordTypes = ['A', 'AAAA'];

  final HostAddressLookup _systemLookup;
  final HostAddressLookup _dohLookup;
  final Duration systemLookupTimeout;
  final Duration dohLookupTimeout;

  Future<List<InternetAddress>> lookup(String host) async {
    final literalAddress = InternetAddress.tryParse(host);
    if (literalAddress != null) return [literalAddress];

    List<InternetAddress> systemAnswers;
    try {
      systemAnswers = await _systemLookup(host).timeout(systemLookupTimeout);
    } catch (_) {
      systemAnswers = const [];
    }

    // Local names must remain local-only, even when their answers are loopback
    // or the local resolver fails.
    if (_isLocalHost(host)) return systemAnswers;

    final usableSystemAnswers = systemAnswers
        .where((address) => !isUnusableAnswer(address))
        .toList();
    if (usableSystemAnswers.isNotEmpty) return usableSystemAnswers;

    try {
      final dohAnswers = await _dohLookup(host).timeout(dohLookupTimeout);
      return dohAnswers.where((address) => !isUnusableAnswer(address)).toList();
    } catch (_) {
      return const [];
    }
  }

  static bool _isLocalHost(String host) {
    final normalized = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    return !normalized.contains('.') ||
        normalized == 'localhost' ||
        normalized.endsWith('.localhost') ||
        normalized.endsWith('.local');
  }

  static bool isUnusableAnswer(InternetAddress address) {
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      final first = bytes[0];
      return first == 0 ||
          first == 127 ||
          first >= 224 ||
          (first == 169 && bytes[1] == 254);
    }

    if (bytes.every((byte) => byte == 0)) return true;
    if (bytes.take(15).every((byte) => byte == 0) && bytes.last == 1) {
      return true;
    }
    if (bytes[0] == 0xff || (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80)) {
      return true;
    }

    final isIpv4Compatible = bytes.take(12).every((byte) => byte == 0);
    if (isIpv4Compatible) return true;

    final isIpv4Mapped =
        bytes.take(10).every((byte) => byte == 0) &&
        bytes[10] == 0xff &&
        bytes[11] == 0xff;
    if (isIpv4Mapped) {
      return isUnusableAnswer(
        InternetAddress.fromRawAddress(bytes.sublist(12)),
      );
    }
    return false;
  }

  static Future<List<InternetAddress>> _queryDoh(String host) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3)
      ..findProxy = (_) => 'DIRECT';
    try {
      final answers = await Future.wait(
        _fallbackRecordTypes.map(
          (type) => _queryRecord(
            client,
            host,
            type,
          ).timeout(const Duration(seconds: 3), onTimeout: () => const []),
        ),
      );
      return answers.expand((answer) => answer).toList();
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<InternetAddress>> _queryRecord(
    HttpClient client,
    String host,
    String type,
  ) async {
    try {
      final uri = Uri.https(_dohEndpointHost, _dohPath, {
        'name': host,
        'type': type,
      });
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 5));
      request.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
      final response = await request.close().timeout(
        const Duration(seconds: 5),
      );
      if (response.statusCode != HttpStatus.ok) return const [];

      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 5));
      final document = jsonDecode(body);
      if (document is! Map<String, dynamic>) return const [];
      final records = document['Answer'];
      if (records is! List) return const [];

      final expectedType = type == 'A' ? 1 : 28;
      return [
        for (final record in records)
          if (record is Map<String, dynamic> && record['type'] == expectedType)
            if (InternetAddress.tryParse(record['data']?.toString() ?? '')
                case final InternetAddress address)
              address,
      ];
    } catch (_) {
      return const [];
    }
  }
}
