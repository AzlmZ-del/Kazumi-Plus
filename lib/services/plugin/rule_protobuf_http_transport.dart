import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/network/source_network_service.dart';
import 'package:pointycastle/export.dart' as pc;

class ProtobufHttpSessionOptions {
  ProtobufHttpSessionOptions({
    required this.handshakeEndpoint,
    required this.appVersion,
    required List<String> serverPublicKeys,
    required this.handshakeContext,
    required this.sessionContext,
    required this.requestContext,
    required this.responseContext,
  }) : serverPublicKeys = List.unmodifiable(serverPublicKeys);

  final Uri handshakeEndpoint;
  final String appVersion;
  final List<String> serverPublicKeys;
  final String handshakeContext;
  final String sessionContext;
  final String requestContext;
  final String responseContext;

  String get _identity => jsonEncode([
    handshakeEndpoint.toString(),
    appVersion,
    serverPublicKeys,
    handshakeContext,
    sessionContext,
    requestContext,
    responseContext,
  ]);
}

class ProtobufHttpTransportException implements Exception {
  const ProtobufHttpTransportException(
    this.message, {
    this.cancelled = false,
    this.code,
  });
  final String message;
  final bool cancelled;
  final int? code;
  @override
  String toString() => message;
}

final _transport = ProtobufHttpTransport();

Future<List<int>> sendRuleProtobufHttp({
  required Uri endpoint,
  required int module,
  required int action,
  required List<int> body,
  required ProtobufHttpSessionOptions session,
  required bool directConnection,
  CancelToken? cancelToken,
  Map<String, String> metadata = const {},
}) => _transport.send(
  endpoint: endpoint,
  module: module,
  action: action,
  body: body,
  session: session,
  directConnection: directConnection,
  cancelToken: cancelToken,
  metadata: metadata,
);

class ProtobufHttpTransport {
  ProtobufHttpTransport({
    SourceNetworkResolver? resolver,
    Dio Function(SourceNetworkRoute)? dioForRoute,
    DateTime Function()? now,
  }) : _resolver = resolver ?? SourceNetworkService.resolver,
       _dioForRoute = dioForRoute ?? DioFactory.pluginForRoute,
       _now = now ?? DateTime.now;

  final SourceNetworkResolver _resolver;
  final Dio Function(SourceNetworkRoute) _dioForRoute;
  final DateTime Function() _now;
  final _random = Random.secure();
  final _sessions = <String, _Session>{};
  static final _curve = pc.ECDomainParameters('prime256v1');
  static const _timeout = Duration(seconds: 20);

  Future<List<int>> send({
    required Uri endpoint,
    required int module,
    required int action,
    required List<int> body,
    required ProtobufHttpSessionOptions session,
    required bool directConnection,
    CancelToken? cancelToken,
    Map<String, String> metadata = const {},
  }) async {
    final token = CancelToken();
    if (cancelToken?.isCancelled == true) token.cancel();
    final cancellation = <CancelToken?>[token];
    unawaited(cancelToken?.whenCancel.then((_) => cancellation[0]?.cancel()));
    try {
      _checkUri(endpoint);
      _checkUri(session.handshakeEndpoint);
      if (endpoint.origin != session.handshakeEndpoint.origin) {
        throw const ProtobufHttpTransportException('握手与业务地址必须同源');
      }
      final headers = <String, String>{};
      for (final entry in metadata.entries) {
        final name = entry.key.toLowerCase();
        if (name.startsWith('x-transport-') ||
            name == 'x-session-id' ||
            const {
              'host',
              'connection',
              'content-type',
              'content-length',
              'transfer-encoding',
              'proxy-authorization',
              'upgrade',
            }.contains(name)) {
          throw const ProtobufHttpTransportException('传输保留请求头不可覆盖');
        }
        headers[name] = entry.value;
      }
      if (module < 0 || action < 0) throw const FormatException();
      if (body.length > _maxBytes) _tooLarge();
      return await _send(
        endpoint,
        module,
        action,
        body,
        session,
        directConnection,
        headers,
        token,
      ).timeout(
        _timeout,
        onTimeout: () {
          token.cancel();
          throw const ProtobufHttpTransportException('加密传输请求超时');
        },
      );
    } on ProtobufHttpTransportException {
      rethrow;
    } on DioException catch (error) {
      throw ProtobufHttpTransportException(
        error.type == DioExceptionType.cancel ? '请求已取消' : '加密传输网络请求失败',
        cancelled: error.type == DioExceptionType.cancel,
      );
    } catch (_) {
      throw const ProtobufHttpTransportException('加密传输响应无效');
    } finally {
      cancellation[0] = null;
    }
  }

  Future<List<int>> _send(
    Uri endpoint,
    int module,
    int action,
    List<int> body,
    ProtobufHttpSessionOptions options,
    bool direct,
    Map<String, String> headers,
    CancelToken token,
  ) async {
    final cacheKey = jsonEncode([
      endpoint.toString(),
      options._identity,
      direct,
    ]);
    var state = _sessions[cacheKey];
    if (state == null || !state.expires.isAfter(_now())) {
      state = await _handshake(options, direct, headers, token);
      if (token.isCancelled) throw token.cancelError!;
      _sessions[cacheKey] = state;
    }
    final id =
        _random.nextInt(1 << 26) * (1 << 26) + _random.nextInt(1 << 26) + 1;
    final envelope = _wire([
      (1, id),
      (2, module),
      (3, action),
      (4, utf8.encode(state.device)),
      (5, <int>[]),
      (6, body),
      (7, _now().millisecondsSinceEpoch),
    ]);
    final compressed = ZLibEncoder(raw: true).convert(envelope);
    final nonce = _bytes(12);
    final encrypted = _gcm(
      true,
      state.key,
      nonce,
      compressed,
      options.requestContext,
    );
    final response = await _post(
      endpoint,
      _wire([
        (1, id),
        (2, [...nonce, ...encrypted]),
      ]),
      {
        ...headers,
        'X-Session-Id': state.id,
        'X-Transport-Key-Ids': state.keyIds,
      },
      direct,
      token,
    );
    final outer = _parse(response.data!);
    if (outer[1] != id) throw const FormatException();
    if (outer[2] is! List<int>) {
      throw ProtobufHttpTransportException(
        '加密传输服务端拒绝请求',
        code: outer[2] as int?,
      );
    }
    final payload = outer[2] as List<int>;
    if (payload.length < 28) throw const FormatException();
    final plain = _gcm(
      false,
      state.key,
      payload.sublist(0, 12),
      payload.sublist(12),
      options.responseContext,
    );
    final output = _LimitedBytes();
    final decoder = ZLibDecoder(raw: true).startChunkedConversion(output);
    for (var offset = 0; offset < plain.length; offset += 16384) {
      decoder.add(plain.sublist(offset, min(offset + 16384, plain.length)));
    }
    decoder.close();
    final inner = _parse(output.takeBytes());
    if (inner[1] != id) throw const FormatException();
    final status = inner[2] ?? 0;
    if (status != 0) {
      throw ProtobufHttpTransportException('加密传输业务请求失败', code: status as int);
    }
    return (inner[4] ?? <int>[]) as List<int>;
  }

  Future<_Session> _handshake(
    ProtobufHttpSessionOptions options,
    bool direct,
    Map<String, String> headers,
    CancelToken token,
  ) async {
    final secureRandom = pc.FortunaRandom()..seed(pc.KeyParameter(_bytes(32)));
    final generator = pc.ECKeyGenerator()
      ..init(
        pc.ParametersWithRandom(
          pc.ECKeyGeneratorParameters(_curve),
          secureRandom,
        ),
      );
    final pair = generator.generateKeyPair();
    final private = pair.privateKey as pc.ECPrivateKey;
    final public = pair.publicKey as pc.ECPublicKey;
    final device = _bytes(
      8,
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final deviceHash = _hash(utf8.encode(device));
    final pins = options.serverPublicKeys.map(base64Decode).toList();
    final keyIds = pins.map(_hash).toSet().join(',');
    if (pins.isEmpty) throw const ProtobufHttpTransportException('未配置握手服务端公钥');
    final request = _wire([
      (1, public.Q!.getEncoded(false)),
      (2, utf8.encode(options.appVersion)),
      (3, _wire([(1, 1), (3, 1)])),
    ]);
    final response = await _post(
      options.handshakeEndpoint,
      request,
      {
        ...headers,
        'X-Transport-Device': deviceHash,
        'X-Transport-Key-Ids': keyIds,
      },
      direct,
      token,
    );
    final keyId = response.headers.value('x-transport-key-id') ?? '';
    final signature = base64Decode(
      response.headers.value('x-transport-signature') ?? '',
    );
    final candidates = pins.where((p) => _hash(p) == keyId);
    if (signature.length != 64 || candidates.isEmpty) {
      throw const ProtobufHttpTransportException('握手服务端认证失败');
    }
    final message = Uint8List.fromList(
      utf8.encode(
        [
          options.handshakeContext,
          _hash(request),
          _hash(response.data!),
          _hash(utf8.encode(deviceHash)),
          if (keyIds.isNotEmpty) ...[keyIds, keyId],
        ].join('\n'),
      ),
    );
    final sig = pc.ECSignature(
      _integer(signature.sublist(0, 32)),
      _integer(signature.sublist(32)),
    );
    var verified = false;
    for (final pin in candidates) {
      if (pin.length != 65 || pin[0] != 4) continue;
      try {
        final verifier = pc.ECDSASigner(pc.SHA256Digest())
          ..init(
            false,
            pc.PublicKeyParameter(pc.ECPublicKey(_point(pin), _curve)),
          );
        if (verifier.verifySignature(message, sig)) verified = true;
      } catch (_) {
        continue;
      }
    }
    if (!verified) throw const ProtobufHttpTransportException('握手服务端认证失败');
    final fields = _parse(response.data!);
    final id = utf8.decode(fields[1] as List<int>);
    final ttl = fields[4] as int;
    final encoded = fields[2] as List<int>;
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
        ttl <= 0 ||
        ttl > 86400 ||
        encoded.length != 65 ||
        encoded[0] != 4) {
      throw const FormatException();
    }
    final peer = _point(encoded);
    final point = peer * private.d!;
    if (point == null || point.isInfinity) throw const FormatException();
    final secret = _fixed(point.x!.toBigInteger()!, 32);
    final prk = crypto.Hmac(
      crypto.sha256,
      utf8.encode(id),
    ).convert(secret).bytes;
    final key = crypto.Hmac(
      crypto.sha256,
      prk,
    ).convert([...utf8.encode(options.sessionContext), 1]).bytes;
    return _Session(
      id,
      Uint8List.fromList(key),
      device,
      keyIds,
      _now().add(Duration(seconds: ttl)),
    );
  }

  Future<Response<List<int>>> _post(
    Uri uri,
    List<int> bytes,
    Map<String, String> headers,
    bool direct,
    CancelToken token,
  ) async {
    if (token.isCancelled) throw token.cancelError!;
    final route = await Future.any([
      _resolver.resolve(directConnection: direct, target: uri),
      token.whenCancel.then<SourceNetworkRoute>((error) => throw error),
    ]);
    if (token.isCancelled) throw token.cancelError!;
    if (bytes.length > _maxBytes) _tooLarge();
    var oversized = false;
    try {
      final response = await _dioForRoute(route).postUri<ResponseBody>(
        uri,
        data: Uint8List.fromList(bytes),
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          sendTimeout: _timeout,
          receiveTimeout: _timeout,
          headers: {...headers, 'Content-Type': 'application/x-protobuf'},
          validateStatus: (status) => status == 200,
        ),
        cancelToken: token,
        onReceiveProgress: (received, total) {
          if (received > _maxBytes && !oversized) {
            oversized = true;
            token.cancel();
          }
        },
      );
      final output = _LimitedBytes();
      await for (final chunk in response.data!.stream) {
        if (token.isCancelled) throw token.cancelError!;
        output.add(chunk);
      }
      return Response<List<int>>(
        data: output.takeBytes(),
        headers: response.headers,
        requestOptions: response.requestOptions,
        statusCode: response.statusCode,
      );
    } catch (_) {
      if (oversized) _tooLarge();
      rethrow;
    }
  }

  pc.ECPoint _point(List<int> encoded) {
    if (encoded.length != 65 || encoded[0] != 4) throw const FormatException();
    final x = _integer(encoded.sublist(1, 33));
    final y = _integer(encoded.sublist(33));
    final p = BigInt.parse(
      'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
      radix: 16,
    );
    final a = _curve.curve.a!.toBigInteger()!;
    final b = _curve.curve.b!.toBigInteger()!;
    // PointyCastle's uncompressed decoder does not check curve membership.
    if (x >= p ||
        y >= p ||
        (y * y - x * x * x - a * x - b) % p != BigInt.zero) {
      throw const FormatException();
    }
    return _curve.curve.decodePoint(encoded)!;
  }

  Uint8List _bytes(int length) =>
      Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));
}

const _maxBytes = 8 * 1024 * 1024;

Never _tooLarge() => throw const ProtobufHttpTransportException('加密传输数据超过大小限制');

class _LimitedBytes implements Sink<List<int>> {
  final _bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (data.length > _maxBytes - _bytes.length) _tooLarge();
    _bytes.add(data);
  }

  Uint8List takeBytes() => _bytes.takeBytes();

  @override
  void close() {}
}

class _Session {
  _Session(this.id, this.key, this.device, this.keyIds, this.expires);
  final String id;
  final Uint8List key;
  final String device;
  final String keyIds;
  final DateTime expires;
}

void _checkUri(Uri uri) {
  if (!{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    throw const ProtobufHttpTransportException('加密传输地址无效');
  }
}

String _hash(List<int> bytes) => crypto.sha256.convert(bytes).toString();
BigInt _integer(List<int> bytes) =>
    bytes.fold(BigInt.zero, (value, b) => (value << 8) | BigInt.from(b));
Uint8List _fixed(BigInt value, int length) {
  final bytes = Uint8List(length);
  for (var i = length - 1; i >= 0; i--) {
    bytes[i] = (value & BigInt.from(255)).toInt();
    value >>= 8;
  }
  return bytes;
}

Uint8List _gcm(
  bool encrypt,
  Uint8List key,
  List<int> nonce,
  List<int> input,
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
  return cipher.process(Uint8List.fromList(input));
}

List<int> _wire(List<(int, Object)> fields) {
  final output = <int>[];
  void varint(int value) {
    while (value >= 128) {
      output.add((value & 127) | 128);
      value >>= 7;
    }
    output.add(value);
  }

  for (final (number, value) in fields) {
    varint(number * 8 + (value is int ? 0 : 2));
    if (value is int) {
      varint(value);
    } else {
      final bytes = value as List<int>;
      varint(bytes.length);
      output.addAll(bytes);
    }
  }
  return output;
}

Map<int, Object> _parse(List<int> bytes) {
  var offset = 0;
  int varint() {
    var value = 0;
    for (var shift = 0; shift < 63; shift += 7) {
      if (offset >= bytes.length) throw const FormatException();
      final b = bytes[offset++];
      value |= (b & 127) << shift;
      if (b < 128) return value;
    }
    throw const FormatException();
  }

  final fields = <int, Object>{};
  while (offset < bytes.length) {
    final tag = varint();
    final number = tag >> 3;
    if (number == 0 || fields.containsKey(number)) {
      throw const FormatException();
    }
    final wire = tag & 7;
    if (wire == 0) {
      fields[number] = varint();
    } else {
      final size = wire == 2
          ? varint()
          : wire == 1
          ? 8
          : wire == 5
          ? 4
          : -1;
      if (size < 0 || size > bytes.length - offset) {
        throw const FormatException();
      }
      fields[number] = bytes.sublist(offset, offset + size);
      offset += size;
    }
  }
  return fields;
}
