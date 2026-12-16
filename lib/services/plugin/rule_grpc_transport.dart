import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:grpc/grpc.dart' as grpc;

import 'rule_grpc.dart';

/// Native unary gRPC over the original endpoint. With a certificate pin, only
/// the matching server leaf is accepted; otherwise platform TLS verification is used.
Future<RuleGrpcResult> sendRuleGrpc({
  required Uri endpoint,
  required String method,
  required List<int> body,
  required Map<String, String> metadata,
  required String certificateSha256,
  required String tlsServerName,
  required Duration timeout,
  Future<void>? cancelSignal,
}) async {
  final pin = certificateSha256.trim().toLowerCase();
  final port = endpoint.hasPort ? endpoint.port : 443;
  final authority = tlsServerName.isNotEmpty
      ? tlsServerName
      : (endpoint.hasPort ? '${endpoint.host}:$port' : endpoint.host);
  final grpc.ChannelCredentials credentials;
  if (pin.isNotEmpty) {
    credentials = grpc.ChannelCredentials.secure(
      authority: authority,
      onBadCertificate: (certificate, host) =>
          crypto.sha256.convert(certificate.der).toString() == pin,
    );
  } else {
    credentials = grpc.ChannelCredentials.secure(authority: authority);
  }
  final channel = grpc.ClientChannel(
    endpoint.host,
    port: port,
    options: grpc.ChannelOptions(
      credentials: credentials,
      connectTimeout: timeout < const Duration(seconds: 12)
          ? timeout
          : const Duration(seconds: 12),
      backoffStrategy: (_) => const Duration(milliseconds: 250),
    ),
  );
  grpc.ClientCall<List<int>, List<int>>? call;
  var cancelled = false;
  void cancel() {
    cancelled = true;
    try {
      call?.cancel();
    } catch (_) {}
  }

  cancelSignal?.then((_) => cancel());
  try {
    call = channel.createCall<List<int>, List<int>>(
      grpc.ClientMethod<List<int>, List<int>>(
        method,
        (value) => value,
        (value) => value,
      ),
      Stream<List<int>>.value(Uint8List.fromList(body)),
      grpc.CallOptions(
        timeout: timeout,
        metadata: Map<String, String>.from(metadata),
      ),
    );
    final chunks = await call.response.toList();
    if (cancelled) return failure(1, '请求已取消');
    if (chunks.length != 1) return failure(13, '上游未返回单个 unary 响应帧');
    return RuleGrpcResult(status: 0, message: '', body: chunks.single);
  } on grpc.GrpcError catch (error) {
    final message = error.message ?? '';
    if (error.code == grpc.StatusCode.unavailable &&
        RegExp(
          r'TlsException|certificate|HandshakeException',
          caseSensitive: false,
        ).hasMatch(message)) {
      return failure(14, 'gRPC 上游连接失败或证书固定校验未通过');
    }
    final details = safeGrpcMessage(message);
    final suffix = details.isEmpty ? '' : ': $details';
    return failure(
      error.code,
      'gRPC ${grpc.StatusCode.name(error.code) ?? error.code}$suffix',
    );
  } catch (_) {
    return failure(cancelled ? 1 : 13, cancelled ? '请求已取消' : 'gRPC 响应处理失败');
  } finally {
    unawaited(channel.shutdown().catchError((_) {}));
  }
}

RuleGrpcResult failure(int status, String message) =>
    RuleGrpcResult(status: status, message: message, body: const []);
