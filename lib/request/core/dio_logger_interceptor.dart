import 'package:dio/dio.dart';
import 'package:kazumi/services/logging/logger.dart';

class DioLoggerInterceptor extends Interceptor {
  static const _startedAtExtraKey = '_kazumiStartedAt';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra[_startedAtExtraKey] = DateTime.now();
    KazumiLogger().d('HTTP: --> ${options.method} ${options.uri}');
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final elapsed = _elapsed(response.requestOptions);
    KazumiLogger().d(
      'HTTP: <-- ${response.statusCode} '
      '${response.requestOptions.method} ${response.requestOptions.uri}'
      '${elapsed == null ? '' : ' ${elapsed}ms'}',
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final elapsed = _elapsed(err.requestOptions);
    final statusCode = err.response?.statusCode;
    final status = statusCode == null ? err.type.name : statusCode.toString();
    final safeMessage = _safeDiagnostic(err.message);
    final cause = _formatCause(err.error);
    final details = [
      ?safeMessage,
      if (cause != null) 'cause=$cause',
    ].join(' | ');
    KazumiLogger().w(
      'HTTP: <-- $status ${err.requestOptions.method} ${err.requestOptions.uri}'
      '${elapsed == null ? '' : ' ${elapsed}ms'}',
      error: details.isEmpty ? null : details,
    );
    handler.next(err);
  }

  String? _formatCause(Object? error) {
    if (error == null) return null;
    final message = _safeDiagnostic(error.toString());
    return message == null
        ? error.runtimeType.toString()
        : '${error.runtimeType}: $message';
  }

  String? _safeDiagnostic(Object? value) {
    if (value == null) return null;
    var message = value.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    message = message.replaceAll(
      RegExp(r'https?://[^\s)\]}<>]+', caseSensitive: false),
      '[url]',
    );
    message = message.replaceAll(RegExp(r'[?&][^\s]+'), '[query]');
    message = message.replaceAll(
      RegExp(
        r'\b(authorization|proxy-authorization|cookie|set-cookie)\s*[:=]\s*[^,]+',
        caseSensitive: false,
      ),
      r'$1=[redacted]',
    );
    if (message.length > 240) message = '${message.substring(0, 240)}…';
    return message.isEmpty ? null : message;
  }

  int? _elapsed(RequestOptions options) {
    final startedAt = options.extra[_startedAtExtraKey];
    if (startedAt is! DateTime) {
      return null;
    }
    return DateTime.now().difference(startedAt).inMilliseconds;
  }
}
