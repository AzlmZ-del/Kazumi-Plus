import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/network/doh_fallback_resolver.dart';

List<String> addresses(List<InternetAddress> answers) =>
    answers.map((address) => address.address).toList();

void main() {
  group('DohFallbackResolver.lookup', () {
    test('loopback IPv4 system answer falls back to DoH', () async {
      final dohCalls = <String>[];
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [InternetAddress('127.0.0.2')],
        dohLookup: (host) async {
          dohCalls.add(host);
          return [InternetAddress('93.184.216.34')];
        },
      );

      final result = await resolver.lookup('example.com');

      expect(addresses(result), ['93.184.216.34']);
      expect(dohCalls, ['example.com']);
    });

    test('loopback IPv6 system answer falls back to DoH', () async {
      final dohCalls = <String>[];
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [InternetAddress('::2')],
        dohLookup: (host) async {
          dohCalls.add(host);
          return [InternetAddress('2400:cb00::1')];
        },
      );

      final result = await resolver.lookup('example.com');

      expect(addresses(result), ['2400:cb00::1']);
      expect(dohCalls, ['example.com']);
    });

    test('IP literal bypasses both system lookup and DoH', () async {
      var systemCalled = false;
      var dohCalled = false;
      final resolver = DohFallbackResolver(
        systemLookup: (_) async {
          systemCalled = true;
          return const [];
        },
        dohLookup: (_) async {
          dohCalled = true;
          return const [];
        },
      );

      expect(addresses(await resolver.lookup('192.0.2.10')), ['192.0.2.10']);
      expect(systemCalled, isFalse);
      expect(dohCalled, isFalse);
    });

    test('local and single-label names never use DoH', () async {
      final systemCalls = <String>[];
      final resolver = DohFallbackResolver(
        systemLookup: (host) async {
          systemCalls.add(host);
          return [InternetAddress('127.0.0.1')];
        },
        dohLookup: (_) async => throw StateError('DoH must not be called'),
      );

      expect(addresses(await resolver.lookup('localhost')), ['127.0.0.1']);
      expect(addresses(await resolver.lookup('printer')), ['127.0.0.1']);
      expect(systemCalls, ['localhost', 'printer']);
    });

    test('usable system answer is returned without calling DoH', () async {
      var dohCalled = false;
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [InternetAddress('93.184.216.34')],
        dohLookup: (_) async {
          dohCalled = true;
          return [InternetAddress('8.8.8.8')];
        },
      );

      final result = await resolver.lookup('example.com');

      expect(addresses(result), ['93.184.216.34']);
      expect(dohCalled, isFalse);
    });

    test('mixed system answers keep only usable ones', () async {
      var dohCalled = false;
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [
          InternetAddress('127.0.0.2'),
          InternetAddress('93.184.216.34'),
          InternetAddress('::2'),
          InternetAddress('2400:cb00::1'),
        ],
        dohLookup: (_) async {
          dohCalled = true;
          return [InternetAddress('8.8.8.8')];
        },
      );

      final result = await resolver.lookup('example.com');

      expect(addresses(result), ['93.184.216.34', '2400:cb00::1']);
      expect(dohCalled, isFalse);
    });

    test('private network answers are preserved', () async {
      var dohCalled = false;
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [
          InternetAddress('10.0.0.5'),
          InternetAddress('172.16.0.9'),
          InternetAddress('192.168.1.10'),
        ],
        dohLookup: (_) async {
          dohCalled = true;
          return const [];
        },
      );

      final result = await resolver.lookup('example.com');

      expect(addresses(result), ['10.0.0.5', '172.16.0.9', '192.168.1.10']);
      expect(dohCalled, isFalse);
    });

    test('fake-IP answers in 198.18/15 are preserved', () async {
      var dohCalled = false;
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [
          InternetAddress('198.18.0.1'),
          InternetAddress('198.19.255.254'),
        ],
        dohLookup: (_) async {
          dohCalled = true;
          return const [];
        },
      );

      final result = await resolver.lookup('example.com');

      expect(addresses(result), ['198.18.0.1', '198.19.255.254']);
      expect(dohCalled, isFalse);
    });

    test('system lookup error falls back to DoH', () async {
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => throw StateError('dns unavailable'),
        dohLookup: (_) async => [InternetAddress('93.184.216.34')],
      );

      expect(addresses(await resolver.lookup('example.com')), [
        '93.184.216.34',
      ]);
    });

    test('system lookup timeout falls back to DoH', () async {
      final pending = Completer<List<InternetAddress>>();
      final resolver = DohFallbackResolver(
        systemLookup: (_) => pending.future,
        dohLookup: (_) async => [InternetAddress('93.184.216.34')],
        systemLookupTimeout: const Duration(milliseconds: 20),
      );

      expect(addresses(await resolver.lookup('example.com')), [
        '93.184.216.34',
      ]);
    });

    test('DoH failure returns an empty list', () async {
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [InternetAddress('127.0.0.2')],
        dohLookup: (_) async => throw StateError('doh unavailable'),
      );

      expect(await resolver.lookup('example.com'), isEmpty);
    });

    test('DoH timeout returns an empty list', () async {
      final pending = Completer<List<InternetAddress>>();
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [InternetAddress('127.0.0.2')],
        dohLookup: (_) => pending.future,
        dohLookupTimeout: const Duration(milliseconds: 20),
      );

      expect(await resolver.lookup('example.com'), isEmpty);
    });

    test('unusable DoH answers are filtered out', () async {
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [InternetAddress('127.0.0.2')],
        dohLookup: (_) async => [
          InternetAddress('127.0.0.3'),
          InternetAddress('::2'),
          InternetAddress('0.0.0.0'),
          InternetAddress('224.0.0.1'),
          InternetAddress('169.254.1.1'),
          InternetAddress('93.184.216.34'),
        ],
      );

      expect(addresses(await resolver.lookup('example.com')), [
        '93.184.216.34',
      ]);
    });

    test('DoH returning only unusable answers yields an empty list', () async {
      final resolver = DohFallbackResolver(
        systemLookup: (_) async => [InternetAddress('127.0.0.2')],
        dohLookup: (_) async => [
          InternetAddress('127.0.0.3'),
          InternetAddress('::1'),
        ],
      );

      expect(await resolver.lookup('example.com'), isEmpty);
    });
  });

  group('DohFallbackResolver.isUnusableAnswer IPv4', () {
    test('classifies loopback, unspecified, multicast and link-local', () {
      const unusable = [
        '0.0.0.0',
        '127.0.0.1',
        '127.0.0.2',
        '224.0.0.1',
        '239.255.255.250',
        '169.254.1.1',
      ];
      for (final ip in unusable) {
        expect(
          DohFallbackResolver.isUnusableAnswer(InternetAddress(ip)),
          isTrue,
          reason: ip,
        );
      }
    });

    test('keeps public, private and fake-IP addresses usable', () {
      const usable = [
        '8.8.8.8',
        '10.0.0.1',
        '172.16.0.1',
        '192.168.1.1',
        '198.18.0.1',
        '198.19.255.254',
      ];
      for (final ip in usable) {
        expect(
          DohFallbackResolver.isUnusableAnswer(InternetAddress(ip)),
          isFalse,
          reason: ip,
        );
      }
    });
  });

  group('DohFallbackResolver.isUnusableAnswer IPv6', () {
    test('classifies unspecified, loopback, multicast and link-local', () {
      const unusable = [
        '::',
        '::1',
        '::2',
        'ff02::1',
        'fe80::1',
        '::ffff:127.0.0.1',
        '::ffff:7f00:2',
      ];
      for (final ip in unusable) {
        expect(
          DohFallbackResolver.isUnusableAnswer(InternetAddress(ip)),
          isTrue,
          reason: ip,
        );
      }
    });

    test('keeps global unicast and mapped public addresses usable', () {
      const usable = ['2400:cb00::1', '2001:4860:4860::8888', '::ffff:8.8.8.8'];
      for (final ip in usable) {
        expect(
          DohFallbackResolver.isUnusableAnswer(InternetAddress(ip)),
          isFalse,
          reason: ip,
        );
      }
    });
  });

  group('DohFallbackResolver default DoH JSON parsing', () {
    test('filters records by the requested A/AAAA type', () async {
      final result = await _lookupWithDohJson({
        'A': _DohResponse(
          body: jsonEncode({
            'Answer': [
              {'type': 1, 'data': '93.184.216.34'},
              {'type': 28, 'data': '2400:cb00::1'},
              {'type': 1, 'data': '127.0.0.9'},
            ],
          }),
        ),
        'AAAA': _DohResponse(
          body: jsonEncode({
            'Answer': [
              {'type': 28, 'data': '2400:cb00::2'},
              {'type': 1, 'data': '8.8.8.8'},
            ],
          }),
        ),
      });

      expect(addresses(result), ['93.184.216.34', '2400:cb00::2']);
    });

    test('DoH queries explicitly bypass environment proxies', () async {
      final result = await _lookupWithDohJson(
        {
          'A': _DohResponse(body: '{"Answer":[{"type":1,"data":"8.8.8.8"}]}'),
          'AAAA': const _DohResponse(),
        },
        verifyClients: (clients) {
          expect(clients, hasLength(1));
          expect(
            clients.single.findProxy!(Uri.https('dns.alidns.com', '/resolve')),
            'DIRECT',
          );
        },
      );

      expect(addresses(result), ['8.8.8.8']);
    });

    test('invalid JSON and malformed records yield no answers', () async {
      const invalidBodies = [
        'not json',
        '[]',
        'null',
        '{"Answer":"oops"}',
        '{"Answer":[{"type":1,"data":"not-an-ip"}]}',
        '{"Answer":[{"type":1}]}',
      ];
      for (final body in invalidBodies) {
        final result = await _lookupWithDohJson({
          'A': _DohResponse(body: body),
          'AAAA': _DohResponse(body: body),
        });
        expect(result, isEmpty, reason: body);
      }
    });

    test('non-OK DoH responses yield no answers', () async {
      final result = await _lookupWithDohJson({
        'A': const _DohResponse(statusCode: HttpStatus.badGateway),
        'AAAA': const _DohResponse(statusCode: HttpStatus.badGateway),
      });

      expect(result, isEmpty);
    });
  });
}

Future<List<InternetAddress>> _lookupWithDohJson(
  Map<String, _DohResponse> responses, {
  void Function(List<_FakeHttpClient>)? verifyClients,
}) async {
  final clients = <_FakeHttpClient>[];
  final result = await HttpOverrides.runZoned(
    () => DohFallbackResolver(
      systemLookup: (_) async => [InternetAddress('127.0.0.2')],
    ).lookup('example.com'),
    createHttpClient: (_) {
      final client = _FakeHttpClient(responses);
      clients.add(client);
      return client;
    },
  );
  verifyClients?.call(clients);
  return result;
}

class _DohResponse {
  const _DohResponse({this.statusCode = HttpStatus.ok, this.body = '{}'});

  final int statusCode;
  final String body;
}

class _FakeHttpHeaders implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse(this.statusCode, String body)
    : _bytes = utf8.encode(body);

  @override
  final int statusCode;
  final List<int> _bytes;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable([_bytes]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this._response);

  final HttpClientResponse _response;

  @override
  HttpHeaders get headers => _FakeHttpHeaders();

  @override
  Future<HttpClientResponse> close() async => _response;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this._responses);

  final Map<String, _DohResponse> _responses;

  @override
  String Function(Uri)? findProxy;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final type = url.queryParameters['type'] ?? 'A';
    final response = _responses[type] ?? const _DohResponse();
    return _FakeHttpClientRequest(
      _FakeHttpClientResponse(response.statusCode, response.body),
    );
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
