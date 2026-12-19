import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/services/plugin/proto/proto_schema.dart';
import 'package:kazumi/services/plugin/rule_grpc.dart';
import 'package:kazumi/services/plugin/rule_grpc_transport.dart';
import 'package:kazumi/services/plugin/rule_protobuf_http_transport.dart';

/// Shared protobuf codec and transport boundary for API rules.
class ProtobufModuleException implements Exception {
  const ProtobufModuleException(this.message);

  final String message;
}

class ProtobufRuleModule {
  ProtobufRuleModule({
    ProtobufGrpcCaller? grpcCaller,
    ProtoSchema Function(ApiGrpcConfig config)? schemaLoader,
  }) : _grpcCaller = grpcCaller ?? sendRuleGrpc,
       _schemaLoader = schemaLoader ?? loadRuleProtoSchema;

  final ProtobufGrpcCaller _grpcCaller;
  final ProtoSchema Function(ApiGrpcConfig config) _schemaLoader;

  ProtoSchema schema(ApiGrpcConfig config) => _schemaLoader(config);

  List<int> encodeGrpcRequest(
    ApiGrpcConfig config,
    String method,
    Map<String, Object?> body,
  ) => schema(config).encodeRequest(method, body);

  Map<String, Object?> decodeGrpcResponse(
    ApiGrpcConfig config,
    String method,
    List<int> body,
  ) => schema(config).decodeResponse(method, body);

  Future<RuleGrpcResult> sendGrpc({
    required Uri endpoint,
    required String method,
    required List<int> body,
    required Map<String, String> metadata,
    required String certificateSha256,
    required String tlsServerName,
    required Duration timeout,
    Future<void>? cancelSignal,
  }) => _grpcCaller(
    endpoint: endpoint,
    method: method,
    body: body,
    metadata: metadata,
    certificateSha256: certificateSha256,
    tlsServerName: tlsServerName,
    timeout: timeout,
    cancelSignal: cancelSignal,
  );

  Future<String> sendProtobufHttp({
    required Uri endpoint,
    required String protoMethod,
    required Map<String, Object?> fields,
    required String responseMethod,
    required int module,
    required int action,
    required Map<String, String> metadata,
    required ApiProtobufHttpConfig config,
    required bool directConnection,
    CancelToken? cancelToken,
  }) async {
    final handshake = Uri.parse(config.handshakeUrl);
    if (handshake.origin != endpoint.origin ||
        handshake.hasQuery ||
        handshake.hasFragment ||
        handshake.userInfo.isNotEmpty) {
      throw const ProtobufModuleException('protobuf 握手须使用相同上游地址');
    }
    final schema = ProtoSchema.fromDescriptorSet(
      base64Decode(config.descriptor),
      cacheKey: config.descriptor,
    );
    final payload = schema.encodeRequest(protoMethod, fields);
    final response = await sendRuleProtobufHttp(
      endpoint: endpoint,
      module: module,
      action: action,
      body: payload,
      session: ProtobufHttpSessionOptions(
        handshakeEndpoint: handshake,
        appVersion: config.appVersion,
        serverPublicKeys: config.serverPublicKeys,
        handshakeContext: config.handshakeContext,
        sessionContext: config.sessionContext,
        requestContext: config.requestContext,
        responseContext: config.responseContext,
      ),
      directConnection: directConnection,
      cancelToken: cancelToken,
      metadata: metadata,
    );
    return jsonEncode(schema.decodeResponse(responseMethod, response));
  }
}

typedef ProtobufGrpcCaller =
    Future<RuleGrpcResult> Function({
      required Uri endpoint,
      required String method,
      required List<int> body,
      required Map<String, String> metadata,
      required String certificateSha256,
      required String tlsServerName,
      required Duration timeout,
      Future<void>? cancelSignal,
    });
