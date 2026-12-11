import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/ech_adapter.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/network/bangumi_acceleration.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/bangumi_mirror_credentials.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/utils/crypto.dart';

class BangumiClient {
  BangumiClient._();

  static final BangumiClient instance = BangumiClient._();

  /// Forces a request onto the official host over ECH, bypassing mirror routing.
  /// Mirrors forward without credentials, so R18-scoped data (comments among
  /// them) answers with an upstream error there while the official API serves
  /// it to authorized callers.
  static const forceOfficialEchKey = 'bangumiForceOfficialEch';

  Future<dynamic> get(
    String url, {
    Map<String, dynamic>? queryParameters,
    bool requiresAuth = false,
    bool anonymous = false,
    String? accessToken,
    CancelToken? cancelToken,
    Map<String, dynamic>? extra,
    BangumiAcceleration? acceleration,
  }) => _request(
    'GET',
    url,
    queryParameters: queryParameters,
    requiresAuth: requiresAuth,
    anonymous: anonymous,
    accessToken: accessToken,
    cancelToken: cancelToken,
    extra: extra,
    acceleration: acceleration,
  );

  /// Optional auth is limited to official HTTPS routes; a 401 retry stays on the original route.
  Future<dynamic> post(
    String url, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    bool requiresAuth = false,
    bool optionalAuth = false,
    bool retryAnonymouslyOnUnauthorized = false,
    bool anonymous = false,
    String? accessToken,
    CancelToken? cancelToken,
    Map<String, dynamic>? extra,
    BangumiAcceleration? acceleration,
  }) => _request(
    'POST',
    url,
    data: data,
    queryParameters: queryParameters,
    requiresAuth: requiresAuth,
    optionalAuth: optionalAuth,
    retryAnonymouslyOnUnauthorized: retryAnonymouslyOnUnauthorized,
    anonymous: anonymous,
    accessToken: accessToken,
    cancelToken: cancelToken,
    extra: extra,
    acceleration: acceleration,
  );

  Future<dynamic> _request(
    String method,
    String url, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    required bool requiresAuth,
    required bool anonymous,
    bool optionalAuth = false,
    bool retryAnonymouslyOnUnauthorized = false,
    String? accessToken,
    CancelToken? cancelToken,
    Map<String, dynamic>? extra,
    BangumiAcceleration? acceleration,
  }) async {
    final uri = Uri.parse(url);
    final forceOfficialEch = extra?[forceOfficialEchKey] == true;
    final route = forceOfficialEch
        ? BangumiAcceleration.ech
        : _route(uri, requiresAuth, acceleration);
    // Caller metadata must not override the resolved transport.
    final requestExtra = <String, dynamic>{...?extra}
      ..removeWhere((key, _) => echExtra.containsKey(key))
      ..remove(forceOfficialEchKey);
    if (route == BangumiAcceleration.ech) requestExtra.addAll(echExtra);
    try {
      final dio = DioFactory.bangumiDio;
      final requestUrl = route == BangumiAcceleration.mirror
          ? ApiEndpoints.bangumiMirrorDomain +
                uri.path +
                (uri.hasQuery ? '?${uri.query}' : '')
          : url;
      final headers = _headers(
        route: route,
        requiresAuth:
            (requiresAuth || optionalAuth) &&
            route != BangumiAcceleration.mirror &&
            uri.scheme == 'https' &&
            uri.port == 443 &&
            ApiEndpoints.bangumiPublicApiHosts.contains(uri.host),
        anonymous: anonymous,
        accessToken: accessToken,
        method: method,
        path: uri.path,
        data: data,
      );
      Future<Response<dynamic>> send(Map<String, dynamic> requestHeaders) =>
          dio.request(
            requestUrl,
            data: data,
            queryParameters: queryParameters,
            options: Options(
              method: method,
              headers: requestHeaders,
              extra: requestExtra,
            ),
            cancelToken: cancelToken,
          );

      try {
        return (await send(headers)).data;
      } on DioException catch (e) {
        if (!retryAnonymouslyOnUnauthorized ||
            e.response?.statusCode != 401 ||
            !headers.containsKey('Authorization')) {
          rethrow;
        }
        return (await send({...headers}..remove('Authorization'))).data;
      }
    } on DioException catch (e) {
      throw await NetworkErrorMapper.mapException(e);
    }
  }

  /// User-scoped requests always reach the official API over ECH.
  BangumiAcceleration _route(
    Uri uri,
    bool requiresAuth,
    BangumiAcceleration? acceleration,
  ) {
    if (!ApiEndpoints.bangumiPublicApiHosts.contains(uri.host)) {
      return BangumiAcceleration.direct;
    }
    return requiresAuth
        ? BangumiAcceleration.ech
        : acceleration ?? BangumiAcceleration.current;
  }

  Map<String, dynamic> _headers({
    required BangumiAcceleration route,
    required bool requiresAuth,
    bool anonymous = false,
    String? accessToken,
    required String method,
    required String path,
    Object? data,
  }) {
    final headers = <String, dynamic>{...bangumiHTTPHeader};
    if (requiresAuth && !anonymous) {
      final token =
          (accessToken ??
                  GStorage.getSetting<String>(SettingsKeys.bangumiAccessToken))
              .trim();
      if (token.isNotEmpty) headers['Authorization'] = 'Bearer $token';
    }
    if (route == BangumiAcceleration.mirror &&
        _isProtectedMirrorPath(method, path)) {
      final timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final body = data == null ? '' : jsonEncode(data);
      headers['X-AppId'] = bangumiMirrorCredentials['id'];
      headers['X-Timestamp'] = timestamp;
      headers['X-Signature'] = generateBangumiMirrorSearchSignature(
        method: method,
        path: path,
        body: body,
        timestamp: timestamp,
      );
    }
    return headers;
  }

  bool _isProtectedMirrorPath(String method, String path) {
    if (method == 'POST' && path == '/v0/search/subjects') {
      return true;
    }
    if (method != 'GET') {
      return false;
    }
    return path.startsWith('/p1/subjects/') && path.endsWith('/comments') ||
        path.startsWith('/p1/episodes/') && path.endsWith('/comments') ||
        path.startsWith('/p1/characters/') && path.endsWith('/comments');
  }
}
