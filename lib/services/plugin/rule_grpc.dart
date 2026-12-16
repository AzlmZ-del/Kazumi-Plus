import 'dart:convert';

import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/services/plugin/proto/proto_schema.dart';

/// Status and binary payload of a unary gRPC call.
class RuleGrpcResult {
  RuleGrpcResult({
    required this.status,
    required this.message,
    required this.body,
  });
  final int status;
  final String message;
  final List<int> body;
  bool get ok => status == 0;
}

String encodeGrpcResult(RuleGrpcResult result) => jsonEncode({
  'status': result.status,
  'message': result.message,
  'body': base64Encode(result.body),
});

RuleGrpcResult decodeGrpcResult(String raw) {
  try {
    final value = jsonDecode(raw);
    if (value is! Map ||
        value['status'] is! int ||
        value['message'] is! String ||
        value['body'] is! String) {
      throw const FormatException('无效的 gRPC 结果');
    }
    return RuleGrpcResult(
      status: value['status'] as int,
      message: value['message'] as String,
      body: base64Decode(value['body'] as String),
    );
  } on FormatException catch (error) {
    throw FormatException('gRPC 响应无法读取: ${error.message}');
  }
}

/// Loads the standard compiled descriptor supplied by a rule. No generated
/// site classes or network downloads are used.
ProtoSchema loadRuleProtoSchema(ApiGrpcConfig config) {
  if (config.descriptor.trim().isEmpty)
    throw const FormatException('规则缺少 gRPC protobuf 描述符');
  try {
    return ProtoSchema.fromDescriptorSet(
      base64Decode(config.descriptor.trim()),
      cacheKey: config.descriptor.trim(),
    );
  } on FormatException catch (error) {
    throw FormatException('gRPC protobuf 描述符无效: ${error.message}');
  }
}

String safeGrpcMessage(String? message) {
  if (message == null) return '';
  final cleaned = message
      .replaceAll(RegExp(r'https?://\S+'), '[url]')
      .replaceAll(
        RegExp(r'Bearer\s+\S+', caseSensitive: false),
        'Bearer [redacted]',
      )
      .replaceAll(RegExp(r'eyJ[A-Za-z0-9_.-]{30,}'), '[redacted]');
  return cleaned.length > 180 ? '${cleaned.substring(0, 180)}…' : cleaned;
}
