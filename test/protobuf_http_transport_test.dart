import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/network/source_network_route.dart';
import 'package:kazumi/services/plugin/rule_protobuf_http_transport.dart';
import 'package:pointycastle/export.dart' as pc;

final _curve = pc.ECDomainParameters('prime256v1');
String _hash(List<int> bytes) => crypto.sha256.convert(bytes).toString();
Uint8List _fixed(BigInt value) {
  final result = Uint8List(32);
  for (var i = 31; i >= 0; i--) {
    result[i] = (value & BigInt.from(255)).toInt();
    value >>= 8;
  }
  return result;
}

List<int> _wire(List<(int, Object)> fields) {
  final result = <int>[];
  void put(int n) {
    while (n >= 128) {
      result.add((n & 127) | 128);
      n >>= 7;
    }
    result.add(n);
  }

  for (final (n, value) in fields) {
    put(n * 8 + (value is int ? 0 : 2));
    if (value is int) {
      put(value);
    } else {
      final bytes = value as List<int>;
      put(bytes.length);
      result.addAll(bytes);
    }
  }
  return result;
}

Map<int, Object> _parse(List<int> bytes) {
  var position = 0;
  int read() {
    var n = 0;
    var shift = 0;
    while (true) {
      final b = bytes[position++];
      n |= (b & 127) << shift;
      if (b < 128) return n;
      shift += 7;
    }
  }

  final output = <int, Object>{};
  while (position < bytes.length) {
    final tag = read();
    if ((tag & 7) == 0) {
      output[tag >> 3] = read();
    } else {
      final size = read();
      output[tag >> 3] = bytes.sublist(position, position + size);
      position += size;
    }
  }
  return output;
}

List<int> _cipher(
  bool encrypt,
  Uint8List key,
  List<int> nonce,
  List<int> body,
  String context,
) {
  final cipher = pc.GCMBlockCipher(pc.AESEngine())
    ..init(
      encrypt,
      pc.AEADParameters(
        pc.KeyParameter(key),
        128,
        Uint8List.fromList(nonce),
        Uint8List.fromList(utf8.encode(context)),
      ),
    );
  return cipher.process(Uint8List.fromList(body));
}

class _Server implements HttpClientAdapter {
  final signingPrivate = BigInt.from(7);
  final exchangePrivate = BigInt.from(11);
  int handshakes = 0;
  int requests = 0;
  String? corruption;
  int? rejection;
  bool networkError = false;
  bool redirect = false;
  bool wrongId = false;
  bool wrongOuterId = false;
  bool malformed = false;
  bool corruptPayload = false;
  bool block = false;
  bool oversizedWire = false;
  bool oversizedPlaintext = false;
  int responseChunks = 0;
  final states = <String, Uint8List>{};
  final devices = <String, String>{};
  final seen = <RequestOptions>[];
  String get pin =>
      base64Encode((_curve.G * signingPrivate)!.getEncoded(false));

  ProtobufHttpSessionOptions options({
    List<String>? pins,
    Uri? handshakeEndpoint,
  }) => ProtobufHttpSessionOptions(
    handshakeEndpoint:
        handshakeEndpoint ?? Uri.parse('https://example.test/handshake'),
    appVersion: 'test-version',
    serverPublicKeys: pins ?? [pin],
    handshakeContext: 'test-handshake',
    sessionContext: 'test-session',
    requestContext: 'test-request',
    responseContext: 'test-response',
  );

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    seen.add(options);
    if (block) {
      await cancelFuture;
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
      );
    }
    if (networkError) {
      throw DioException(
        requestOptions: options,
        message: 'secret-session https://example.test/private',
      );
    }
    if (redirect) {
      return ResponseBody.fromBytes(
        [],
        302,
        headers: {
          'location': ['https://example.test/elsewhere'],
        },
      );
    }
    expect(options.followRedirects, isFalse);
    expect(options.receiveTimeout, const Duration(seconds: 20));
    expect(options.contentType, 'application/x-protobuf');
    if (oversizedWire) {
      Stream<Uint8List> chunks() async* {
        for (var i = 0; i < 32; i++) {
          responseChunks++;
          yield Uint8List(1024 * 1024);
        }
      }

      return ResponseBody(chunks(), 200);
    }
    final input = options.data as Uint8List;
    if (options.uri.path == '/handshake') {
      handshakes++;
      final fields = _parse(input);
      expect(utf8.decode(fields[2] as List<int>), 'test-version');
      final capabilities = _parse(fields[3] as List<int>);
      expect(capabilities, {1: 1, 3: 1});
      final id = handshakes.toRadixString(16).padLeft(32, '0');
      final response = _wire([
        (1, utf8.encode(id)),
        (
          2,
          corruption == 'point'
              ? [4, ...List<int>.filled(64, 0)]
              : (_curve.G * exchangePrivate)!.getEncoded(false),
        ),
        (4, 60),
      ]);
      final client = _curve.curve.decodePoint(fields[1] as List<int>)!;
      final secret = _fixed((client * exchangePrivate)!.x!.toBigInteger()!);
      final prk = crypto.Hmac(
        crypto.sha256,
        utf8.encode(id),
      ).convert(secret).bytes;
      states[id] = Uint8List.fromList(
        crypto.Hmac(
          crypto.sha256,
          prk,
        ).convert([...utf8.encode('test-session'), 1]).bytes,
      );
      devices[id] = options.headers['X-Transport-Device'] as String;
      final keyId = _hash(base64Decode(pin));
      final message = utf8.encode(
        [
          'test-handshake',
          _hash(input),
          _hash(response),
          _hash(utf8.encode(devices[id]!)),
          options.headers['X-Transport-Key-Ids'],
          keyId,
        ].join('\n'),
      );
      final signer =
          pc.ECDSASigner(pc.SHA256Digest(), pc.HMac(pc.SHA256Digest(), 64))
            ..init(
              true,
              pc.PrivateKeyParameter(pc.ECPrivateKey(signingPrivate, _curve)),
            );
      final signature =
          signer.generateSignature(Uint8List.fromList(message))
              as pc.ECSignature;
      final raw = [..._fixed(signature.r), ..._fixed(signature.s)];
      if (corruption == 'signature') raw[0] ^= 1;
      return ResponseBody.fromBytes(
        response,
        200,
        headers: {
          'x-transport-key-id': [corruption == 'keyId' ? 'unknown' : keyId],
          'x-transport-signature': [base64Encode(raw)],
        },
      );
    }
    requests++;
    if (malformed) return ResponseBody.fromBytes([10, 255], 200);
    if (rejection != null) {
      final outer = _parse(input);
      return ResponseBody.fromBytes(
        _wire([(1, outer[1]!), (2, rejection!)]),
        200,
      );
    }
    final id = options.headers['X-Session-Id'] as String;
    final key = states[id]!;
    final outer = _parse(input);
    final payload = outer[2] as List<int>;
    final plain = _parse(
      ZLibDecoder(raw: true).convert(
        _cipher(
          false,
          key,
          payload.sublist(0, 12),
          payload.sublist(12),
          'test-request',
        ),
      ),
    );
    expect(outer[1], plain[1]);
    expect(plain[2], 17);
    expect(plain[3], 29);
    expect(plain[5], isEmpty);
    expect(_hash(plain[4] as List<int>), devices[id]);
    expect(
      utf8.decode(plain[4] as List<int>),
      matches(RegExp(r'^[0-9a-f]{16}$')),
    );
    final responseId = (outer[1] as int) + (wrongId ? 1 : 0);
    final inner = _wire([
      (1, responseId),
      (2, 0),
      (4, oversizedPlaintext ? Uint8List(8 * 1024 * 1024) : plain[6]!),
    ]);
    final nonce = List<int>.filled(12, 5);
    final encrypted = _cipher(
      true,
      key,
      nonce,
      ZLibEncoder(raw: true).convert(inner),
      'test-response',
    );
    if (corruptPayload) encrypted[encrypted.length - 1] ^= 1;
    return ResponseBody.fromBytes(
      _wire([
        (1, (outer[1] as int) + (wrongOuterId ? 1 : 0)),
        (2, [...nonce, ...encrypted]),
      ]),
      200,
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _Server server;
  late ProtobufHttpTransport transport;
  late DateTime now;
  final routes = <SourceNetworkRoute>[];
  setUp(() {
    server = _Server();
    now = DateTime.utc(2026);
    routes.clear();
    final dio = Dio()..httpClientAdapter = server;
    transport = ProtobufHttpTransport(
      resolver: SourceNetworkResolver(
        isAndroid: false,
        isVpnActive: () async => false,
        startGateway: () async => 1,
        defaultRoute: (_) => const SourceNetworkRoute.system(),
      ),
      dioForRoute: (route) {
        routes.add(route);
        return dio;
      },
      now: () => now,
    );
  });
  Future<List<int>> send({
    ProtobufHttpSessionOptions? options,
    bool direct = false,
    Map<String, String> metadata = const {},
    CancelToken? token,
  }) => transport.send(
    endpoint: Uri.parse('https://example.test/business'),
    module: 17,
    action: 29,
    body: [10, 3, 97, 98, 99],
    session: options ?? server.options(),
    directConnection: direct,
    cancelToken: token,
    metadata: metadata,
  );

  test(
    'authenticated handshake and encrypted roundtrip cache sessions',
    () async {
      expect(await send(metadata: {'x-client-test': 'value'}), [
        10,
        3,
        97,
        98,
        99,
      ]);
      expect(await send(), [10, 3, 97, 98, 99]);
      expect(server.handshakes, 1);
      expect(server.requests, 2);
      expect(server.seen.first.headers['x-client-test'], 'value');
      expect(routes.every((r) => r.mode == SourceNetworkMode.system), isTrue);
    },
  );
  test(
    'cross-origin handshake rejects before sending credential metadata',
    () async {
      for (final url in [
        'https://other.test/handshake',
        'http://example.test/handshake',
        'https://example.test:8443/handshake',
      ]) {
        await expectLater(
          send(
            options: server.options(handshakeEndpoint: Uri.parse(url)),
            metadata: {
              'Authorization': 'test-credential',
              'Cookie': 'test-cookie',
            },
          ),
          throwsA(
            isA<ProtobufHttpTransportException>().having(
              (e) => e.message,
              'message',
              '握手与业务地址必须同源',
            ),
          ),
        );
      }
      expect(server.seen, isEmpty);
    },
  );
  test('network response stops when cumulative bytes exceed 8 MiB', () async {
    server.oversizedWire = true;
    await expectLater(
      send(),
      throwsA(
        isA<ProtobufHttpTransportException>().having(
          (e) => e.message,
          'message',
          '加密传输数据超过大小限制',
        ),
      ),
    );
    expect(server.responseChunks, lessThanOrEqualTo(10));
    expect(server.requests, 0);
  });
  test('authenticated response cannot inflate beyond 8 MiB', () async {
    server.oversizedPlaintext = true;
    await expectLater(
      send(),
      throwsA(
        isA<ProtobufHttpTransportException>().having(
          (e) => e.message,
          'message',
          '加密传输数据超过大小限制',
        ),
      ),
    );
    expect(server.handshakes, 1);
    expect(server.requests, 1);
  });
  test(
    'completed request detaches internal token from caller cancellation',
    () async {
      final caller = CancelToken();
      await send(token: caller);
      final internal = server.seen.last.cancelToken!;
      expect(internal.isCancelled, isFalse);
      caller.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(internal.isCancelled, isFalse);
    },
  );
  test('expired cache refreshes exactly once', () async {
    await send();
    now = now.add(const Duration(seconds: 61));
    await send();
    await send();
    expect(server.handshakes, 2);
    expect(server.requests, 3);
  });
  test('changed session options do not reuse cached state', () async {
    await send();
    final changed = ProtobufHttpSessionOptions(
      handshakeEndpoint: Uri.parse('https://example.test/handshake'),
      appVersion: 'test-version',
      serverPublicKeys: [server.pin, server.pin],
      handshakeContext: 'test-handshake',
      sessionContext: 'test-session',
      requestContext: 'test-request',
      responseContext: 'test-response',
    );
    await send(options: changed);
    expect(server.handshakes, 2);
  });
  test('direct route has an isolated session', () async {
    await send();
    await send(direct: true);
    expect(server.handshakes, 2);
    expect(routes.last.mode, SourceNetworkMode.direct);
  });
  for (final tampering in ['keyId', 'signature', 'point']) {
    test('rejects altered $tampering before business request', () async {
      server.corruption = tampering;
      await expectLater(send(), throwsA(isA<ProtobufHttpTransportException>()));
      expect(server.requests, 0);
    });
  }
  test('rejects untrusted pin', () async {
    final otherPin = base64Encode(
      (_curve.G * BigInt.from(8))!.getEncoded(false),
    );
    await expectLater(
      send(options: server.options(pins: [otherPin])),
      throwsA(isA<ProtobufHttpTransportException>()),
    );
    expect(server.requests, 0);
  });
  test('rejects response ID mismatch', () async {
    server.wrongId = true;
    await expectLater(send(), throwsA(isA<ProtobufHttpTransportException>()));
  });
  test('rejects outer response ID mismatch', () async {
    server.wrongOuterId = true;
    await expectLater(send(), throwsA(isA<ProtobufHttpTransportException>()));
  });
  test('rejects truncated response wire', () async {
    server.malformed = true;
    await expectLater(send(), throwsA(isA<ProtobufHttpTransportException>()));
  });
  test('rejects altered GCM response tag', () async {
    server.corruptPayload = true;
    await expectLater(send(), throwsA(isA<ProtobufHttpTransportException>()));
  });
  test('device mismatch does not retry', () async {
    server.rejection = 10004;
    await expectLater(
      send(),
      throwsA(
        isA<ProtobufHttpTransportException>().having(
          (e) => e.code,
          'code',
          10004,
        ),
      ),
    );
    expect(server.handshakes, 1);
    expect(server.requests, 1);
  });
  test('network exceptions hide upstream URL and session details', () async {
    server.networkError = true;
    await expectLater(
      send(),
      throwsA(
        isA<ProtobufHttpTransportException>().having(
          (e) => e.toString(),
          'message',
          '加密传输网络请求失败',
        ),
      ),
    );
    expect(server.seen.length, 1);
  });
  test('redirects are rejected', () async {
    server.redirect = true;
    await expectLater(send(), throwsA(isA<ProtobufHttpTransportException>()));
    expect(server.seen.length, 1);
  });
  test('pre-cancelled request does not reach network', () async {
    final token = CancelToken()..cancel('sensitive reason');
    await expectLater(
      send(token: token),
      throwsA(
        isA<ProtobufHttpTransportException>().having(
          (e) => e.cancelled,
          'cancelled',
          true,
        ),
      ),
    );
    expect(server.seen, isEmpty);
  });
  test('inflight request cancellation stops handshake', () async {
    server.block = true;
    final token = CancelToken();
    final pending = send(token: token);
    await Future<void>.delayed(Duration.zero);
    token.cancel('sensitive reason');
    await expectLater(
      pending,
      throwsA(
        isA<ProtobufHttpTransportException>().having(
          (e) => e.cancelled,
          'cancelled',
          true,
        ),
      ),
    );
    expect(server.requests, 0);
  });
  testWidgets('total timeout cancels a stalled handshake', (tester) async {
    server.block = true;
    final pending = expectLater(
      send(),
      throwsA(
        isA<ProtobufHttpTransportException>().having(
          (e) => e.message,
          'message',
          '加密传输请求超时',
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 21));
    await pending;
    expect(server.requests, 0);
  });
  test('metadata cannot override transport headers', () async {
    for (final header in [
      'Host',
      'X-Session-Id',
      'X-Transport-Device',
      'Content-Type',
      'Connection',
    ]) {
      await expectLater(
        send(metadata: {header: 'override'}),
        throwsA(isA<ProtobufHttpTransportException>()),
      );
    }
    expect(server.seen, isEmpty);
  });
}
