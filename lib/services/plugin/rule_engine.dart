import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/plugins/api_auth_config.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/request/clients/plugin_site_client.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/plugin/api_rule_strategy.dart';
import 'package:kazumi/services/plugin/plugin_cookie_manager.dart';
import 'package:kazumi/services/plugin/plugin_credentials_store.dart';
import 'package:kazumi/services/plugin/proto/proto_schema.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';
import 'package:kazumi/services/plugin/rule_grpc.dart';
import 'package:kazumi/services/plugin/rule_protobuf_http_transport.dart';
import 'package:kazumi/services/plugin/rule_grpc_transport.dart';
import 'package:kazumi/services/plugin/xpath_rule_strategy.dart';

abstract interface class RuleRequestExecutor {
  Future<String> execute(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  });

  /// Runs the rule login flow and caches the new token.
  Future<String> login(RuleExecutionConfig config, {CancelToken? cancelToken});
}

abstract interface class RuleRefreshExecutor {
  Future<String> refresh(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  });
}

class RuleEngine {
  RuleEngine({
    RuleRequestExecutor? requestExecutor,
    ApiRuleStrategy apiStrategy = const ApiRuleStrategy(),
    XPathRuleStrategy xpathStrategy = const XPathRuleStrategy(),
    bool logFailures = true,
    GrpcCaller? grpcCaller,
    ProtoSchema Function(ApiGrpcConfig config)? schemaLoader,
  }) : _requestExecutor =
           requestExecutor ??
           DefaultRuleRequestExecutor(
             grpcCaller: grpcCaller,
             schemaLoader: schemaLoader,
           ),
       _apiStrategy = apiStrategy,
       _xpathStrategy = xpathStrategy,
       _logFailures = logFailures,
       _grpcCaller = grpcCaller ?? sendRuleGrpc,
       _schemaLoader = schemaLoader ?? loadRuleProtoSchema;

  final RuleRequestExecutor _requestExecutor;
  final ApiRuleStrategy _apiStrategy;
  final XPathRuleStrategy _xpathStrategy;
  final bool _logFailures;
  final GrpcCaller _grpcCaller;
  final ProtoSchema Function(ApiGrpcConfig config) _schemaLoader;

  Future<RuleSearchTrace> search(
    RuleExecutionConfig config,
    String keyword, {
    CancelToken? cancelToken,
  }) async {
    late final PreparedRuleRequest request;
    try {
      request = config.searchMode == RuleMode.api
          ? _apiStrategy.prepareRequest(
              config.searchApiConfig.request,
              <String, Object?>{'keyword': keyword},
            )
          : _xpathStrategy.prepareSearchRequest(config, keyword);
    } catch (error, stackTrace) {
      _logFailure(config, 'search request preparation', error, stackTrace);
      throw SearchErrorException(config.pluginName, cause: error);
    }

    late final String raw;
    try {
      raw = request.isProtobuf
          ? await _executeGrpc(
              request,
              config,
              phase: 'search request',
              wrapError: (error) =>
                  SearchErrorException(config.pluginName, cause: error),
              cancelToken: cancelToken,
            )
          : await _executeRequest(
              request,
              config,
              phase: 'search request',
              wrapError: (error) =>
                  SearchErrorException(config.pluginName, cause: error),
              cancelToken: cancelToken,
            );
    } on SearchErrorException catch (error) {
      if (_isCaptchaChallengeResponse(error, config)) {
        throw CaptchaRequiredException(config.pluginName);
      }
      rethrow;
    }
    try {
      final parsed = config.searchMode == RuleMode.api
          ? _apiStrategy.parseSearch(
              _apiDocument(raw, request, config),
              config.searchApiConfig,
            )
          : _xpathStrategy.parseSearch(raw, config);
      if (parsed.items.isEmpty) {
        throw NoResultException(config.pluginName);
      }
      _logDiagnostics(config, 'search', parsed.diagnostics);
      return RuleSearchTrace(
        rawResponse: raw,
        response: PluginSearchResponse(
          pluginName: config.pluginName,
          data: parsed.items,
        ),
        matchedFragments: parsed.matchedFragments,
        diagnostics: parsed.diagnostics,
      );
    } on CaptchaRequiredException {
      rethrow;
    } on NoResultException {
      rethrow;
    } catch (error, stackTrace) {
      if (_isCancellation(error)) rethrow;
      _logFailure(config, 'search response parsing', error, stackTrace);
      throw SearchErrorException(config.pluginName, cause: error);
    }
  }

  /// Parses HTML harvested from the captcha webview as a search result,
  /// skipping one network round trip after verification. Returns null when
  /// not applicable (API/POST rules) or when the page does not parse into
  /// results (still a challenge page, redirect page, or empty list) — the
  /// caller then falls back to a regular re-search.
  PluginSearchResponse? tryParseHarvestedSearch(
    RuleExecutionConfig config,
    String raw,
  ) {
    if (raw.trim().isEmpty) return null;
    // The webview loads the search URL with GET; API-mode and POST-mode
    // rules may render a different page than the real search response.
    if (config.searchMode == RuleMode.api || config.usePost) return null;
    try {
      final parsed = _xpathStrategy.parseSearch(raw, config);
      if (parsed.items.isEmpty) return null;
      _logDiagnostics(config, 'harvested search', parsed.diagnostics);
      return PluginSearchResponse(
        pluginName: config.pluginName,
        data: parsed.items,
      );
    } catch (error) {
      if (_logFailures) {
        KazumiLogger().i(
          'Plugin: ${config.pluginName} harvested page not parseable, '
          'falling back to re-search ($error)',
        );
      }
      return null;
    }
  }

  Future<RuleChapterTrace> queryChapters(
    RuleExecutionConfig config,
    String source, {
    CancelToken? cancelToken,
  }) async {
    late final PreparedRuleRequest request;
    try {
      request = config.chapterMode == RuleMode.api
          ? _apiStrategy.prepareRequest(
              config.chapterApiConfig.request,
              <String, Object?>{'source': source},
            )
          : _xpathStrategy.prepareChapterRequest(config, source);
    } catch (error, stackTrace) {
      _logFailure(config, 'chapter request preparation', error, stackTrace);
      throw ChapterErrorException(config.pluginName, cause: error);
    }

    final raw = request.isProtobuf
        ? await _executeGrpc(
            request,
            config,
            phase: 'chapter request',
            wrapError: (error) =>
                ChapterErrorException(config.pluginName, cause: error),
            cancelToken: cancelToken,
          )
        : await _executeRequest(
            request,
            config,
            phase: 'chapter request',
            wrapError: (error) =>
                ChapterErrorException(config.pluginName, cause: error),
            cancelToken: cancelToken,
          );
    try {
      final parsed = config.chapterMode == RuleMode.api
          ? _apiStrategy.parseChapters(
              _apiDocument(raw, request, config),
              config.chapterApiConfig,
              source: source,
              baseUrl: config.baseUrl,
              preserveRawResources: request.isProtobuf,
            )
          : _xpathStrategy.parseChapters(raw, config);
      if (parsed.roads.isEmpty) {
        throw ChapterErrorException(config.pluginName);
      }
      _logDiagnostics(config, 'chapter', parsed.diagnostics);
      return RuleChapterTrace(
        rawResponse: raw,
        roads: parsed.roads,
        diagnostics: parsed.diagnostics,
      );
    } on ChapterErrorException {
      rethrow;
    } catch (error, stackTrace) {
      if (_isCancellation(error)) rethrow;
      _logFailure(config, 'chapter response parsing', error, stackTrace);
      throw ChapterErrorException(config.pluginName, cause: error);
    }
  }

  /// Native protobuf login uses the same stored account and token lifetime as
  /// an ordinary API login. It never sends a bearer token to obtain a token.
  bool _usesNativeAuthLogin(RuleExecutionConfig config) =>
      config.grpc != null &&
      config.auth != null &&
      !config.auth!.usesSavedToken &&
      config.auth!.login.bodyType == ApiBodyType.protobuf;

  /// Runs an explicit login and caches the token.
  /// Throws [RuleAuthFailedException] on failure or
  /// [RuleAuthRequiredException] when credentials are missing.
  Future<String> login(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    if (config.auth == null) {
      throw ApiRuleFormatException('该规则未声明登录流程');
    }
    final store = PluginCredentialsStore.instance;
    if (config.auth!.usesSavedToken) {
      final token = store.tokenFor(config.pluginName)?.trim();
      if (token == null || token.isEmpty)
        throw RuleAuthRequiredException(config.pluginName);
      return token;
    }
    try {
      return await _login(config, cancelToken: cancelToken);
    } on RuleAuthRequiredException {
      rethrow;
    } on RuleAuthFailedException {
      rethrow;
    } finally {
      // References the store for lint; the executor validates credentials.
      store.hasCredentials(config.pluginName);
    }
  }

  /// Resolves [episodeUrl] through the rule's playback API.
  /// Throws [ChapterErrorException] if no API is configured,
  /// allowing the caller to fall back to the webview.
  Future<String> resolvePlayUrl(
    RuleExecutionConfig config,
    String episodeUrl, {
    Map<String, Object?> playVariables = const <String, Object?>{},
    CancelToken? cancelToken,
  }) async {
    final play = config.play;
    if (play == null) {
      throw ChapterErrorException(config.pluginName);
    }
    final directMedia =
        config.grpc != null &&
        play.request.bodyType == ApiBodyType.protobuf &&
        _isDirectHttpsMedia(episodeUrl);
    if (directMedia) return episodeUrl;
    late final PreparedRuleRequest request;
    try {
      request = _apiStrategy.preparePlayRequest(
        play,
        episodeUrl,
        playVariables: playVariables,
      );
    } catch (error, stackTrace) {
      _logFailure(config, 'play request preparation', error, stackTrace);
      throw ChapterErrorException(config.pluginName, cause: error);
    }

    final raw = request.isProtobuf
        ? await _executeGrpc(
            request,
            config,
            phase: 'play request',
            refreshCachedToken: true,
            wrapError: (error) =>
                ChapterErrorException(config.pluginName, cause: error),
            cancelToken: cancelToken,
          )
        : await _executeRequest(
            request,
            config,
            phase: 'play request',
            refreshCachedToken: true,
            wrapError: (error) =>
                ChapterErrorException(config.pluginName, cause: error),
            cancelToken: cancelToken,
          );
    try {
      return _apiStrategy.parsePlayUrl(
        _apiDocument(raw, request, config),
        play,
      );
    } catch (error, stackTrace) {
      if (_isCancellation(error)) rethrow;
      _logFailure(config, 'play response parsing', error, stackTrace);
      throw ChapterErrorException(config.pluginName, cause: error);
    }
  }

  /// Exchanges the local account via the rule's protobuf login request. The
  /// account and password occur only in the rendered message body; only the
  /// server-issued access token selected by the rule is saved locally.
  Future<String> _nativeLogin(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    final auth = config.auth!;
    final store = PluginCredentialsStore.instance;
    if (!store.hasCredentials(config.pluginName)) {
      throw RuleAuthRequiredException(config.pluginName);
    }
    final credentialTemplate = RegExp(r'@(username|password)');
    final endpointText = auth.login.url.trim();
    final headerText = auth.login.headers.values
        .map((value) => value.toString())
        .join('\n');
    if (credentialTemplate.hasMatch(endpointText) ||
        credentialTemplate.hasMatch(headerText)) {
      throw RuleAuthFailedException(
        config.pluginName,
        cause: const ApiRuleFormatException('登录账号密码只能放在请求体中'),
      );
    }
    // A new exchange must never silently preserve an old credential on failure.
    await store.clearToken(config.pluginName);
    try {
      final prepared = _apiStrategy
          .prepareRequest(auth.login, <String, Object?>{
            'username': store.usernameFor(config.pluginName) ?? '',
            'password': store.passwordFor(config.pluginName) ?? '',
          });
      final raw = await _executeGrpc(
        prepared,
        config,
        phase: 'login request',
        wrapError: (error) =>
            RuleAuthFailedException(config.pluginName, cause: error),
        cancelToken: cancelToken,
      );
      final result = decodeGrpcResult(raw);
      if (!result.ok) {
        // Login rejects unknown accounts with NOT_FOUND, visible in the live
        // official API. Treat that and the usual auth statuses as rejected
        // account input, rather than as transport or parameter failures.
        final rejectedAccount =
            result.status == 5 || result.status == 7 || result.status == 16;
        throw RuleAuthFailedException(
          config.pluginName,
          cause: rejectedAccount
              ? null
              : ApiRuleFormatException(safeGrpcMessage(result.message)),
          badCredentials: rejectedAccount,
        );
      }
      final grpcConfig = config.grpc!;
      final endpoint = Uri.parse(prepared.url);
      final document = _schemaLoader(
        grpcConfig,
      ).decodeResponse(endpoint.path, result.body);
      final value = RestrictedJsonPath.readFirst(document, auth.tokenPath);
      final token = value?.toString() ?? '';
      if (token.trim().isEmpty) {
        throw RuleAuthFailedException(config.pluginName);
      }
      await store.saveTokens(
        config.pluginName,
        token: token.trim(),
        refreshToken: _readRefreshToken(document, auth),
      );
      return token.trim();
    } on RuleAuthFailedException {
      rethrow;
    } on RuleAuthRequiredException {
      rethrow;
    } on FormatException catch (error) {
      throw RuleAuthFailedException(config.pluginName, cause: error);
    } on ApiRuleFormatException catch (error) {
      throw RuleAuthFailedException(config.pluginName, cause: error);
    }
  }

  Future<String> _login(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) {
    if (_usesNativeAuthLogin(config)) {
      return _nativeLogin(config, cancelToken: cancelToken);
    }
    return _requestExecutor.login(config, cancelToken: cancelToken);
  }

  /// Native gRPC is chosen per request by its protocol shape, not by a site name.
  /// HTTP rules, including cached-token recovery, remain on the existing path.
  /// Calls with an explicit `@token` header use the locally stored access token;
  /// an absent token is obtained through either native or HTTP login as configured.
  Future<String> _executeGrpc(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    required String phase,
    required Object Function(Object error) wrapError,
    CancelToken? cancelToken,
    bool refreshCachedToken = false,
  }) async {
    try {
      if (request.isProtobufHttp) {
        return await _executeProtobufHttp(
          request,
          config,
          cancelToken: cancelToken,
        );
      }
      final grpcConfig = config.grpc;
      final endpoint = Uri.tryParse(request.url);
      if (grpcConfig == null ||
          endpoint == null ||
          endpoint.scheme != 'https' ||
          endpoint.host.isEmpty ||
          endpoint.userInfo.isNotEmpty ||
          endpoint.hasQuery ||
          endpoint.hasFragment) {
        throw const ApiRuleFormatException('gRPC 上游须为无查询参数的 HTTPS 地址');
      }
      final pin = grpcConfig.certificateSha256.trim().toLowerCase();
      final serverName = grpcConfig.tlsServerName.trim();
      if ((pin.isNotEmpty && !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin)) ||
          (serverName.isNotEmpty && pin.isEmpty)) {
        throw const ApiRuleFormatException(
          '证书固定值须为 SHA-256，tlsServerName 必须与固定值一起使用',
        );
      }
      final baseHeaders = <String, String>{
        for (final entry in request.headers.entries)
          entry.key.toLowerCase(): entry.value.toString(),
      };
      final needsToken = baseHeaders.values.any(
        (value) => value.contains(ApiRuleStrategy.grpcTokenPlaceholder),
      );
      Future<RuleGrpcResult> invoke(String? token) async {
        if (cancelToken?.isCancelled == true) {
          return RuleGrpcResult(status: 1, message: '请求已取消', body: const []);
        }
        final auth = config.auth;
        final headers = Map<String, String>.from(baseHeaders);
        if (token != null && auth != null) {
          final rawToken = token.replaceFirst(
            RegExp(r'^Bearer\s+', caseSensitive: false),
            '',
          );
          // @token is the complete configured header value (prefix plus raw token).
          final value = '${auth.tokenPrefix}$rawToken';
          for (final entry in headers.entries.toList()) {
            headers[entry.key] = entry.value.replaceAll(
              ApiRuleStrategy.grpcTokenPlaceholder,
              value,
            );
          }
        }
        final schema = _schemaLoader(grpcConfig);
        final payload = request.body;
        if (payload is! Map)
          throw const ApiRuleFormatException('gRPC 请求体必须是命名字段对象');
        final message = schema.encodeRequest(
          endpoint.path,
          Map<String, Object?>.from(payload),
        );
        return _grpcCaller(
          endpoint: endpoint,
          method: endpoint.path,
          body: message,
          metadata: headers,
          certificateSha256: pin,
          tlsServerName: serverName,
          timeout: const Duration(seconds: 20),
          cancelSignal: cancelToken?.whenCancel,
        );
      }

      if (!needsToken) return encodeGrpcResult(await invoke(null));
      final auth = config.auth;
      if (auth == null)
        throw const ApiRuleFormatException('请求需要 @token，但规则未声明 auth');
      final store = PluginCredentialsStore.instance;
      var token = store.tokenFor(config.pluginName)?.trim();
      final hadCachedToken = token != null && token.isNotEmpty;
      if (!hadCachedToken) {
        if (auth.usesSavedToken)
          throw RuleAuthRequiredException(config.pluginName);
        token = await _login(config, cancelToken: cancelToken);
      }
      var result = await invoke(token);
      // gRPC UNAUTHENTICATED corresponds to an expired/rejected cached token.
      // Refresh at most once, never loop, never retry after cancellation, and
      // never replay an explicitly supplied manual token.
      if (refreshCachedToken &&
          hadCachedToken &&
          result.status == 16 &&
          cancelToken?.isCancelled != true &&
          !auth.usesSavedToken) {
        final refreshExecutor =
            auth.canRefresh && _requestExecutor is RuleRefreshExecutor
            ? _requestExecutor as RuleRefreshExecutor
            : null;
        if (refreshExecutor != null) {
          try {
            await refreshExecutor.refresh(config, cancelToken: cancelToken);
          } on _RefreshRejected {
            if (cancelToken?.isCancelled == true) {
              throw RuleAuthFailedException(config.pluginName);
            }
            await _login(config, cancelToken: cancelToken);
          }
        } else {
          await _login(config, cancelToken: cancelToken);
        }
        final refreshed = store.tokenFor(config.pluginName)?.trim();
        if (refreshed == null || refreshed.isEmpty)
          throw RuleAuthFailedException(config.pluginName);
        result = await invoke(refreshed);
      }
      return encodeGrpcResult(result);
    } on RuleAuthRequiredException {
      rethrow;
    } on RuleAuthFailedException {
      rethrow;
    } catch (error, stackTrace) {
      if (_isCancellation(error)) rethrow;
      _logFailure(config, phase, error, stackTrace);
      throw wrapError(error);
    }
  }

  String _apiDocument(
    String raw,
    PreparedRuleRequest request,
    RuleExecutionConfig config,
  ) {
    if (!request.isProtobuf || request.isProtobufHttp) return raw;
    final result = decodeGrpcResult(raw);
    if (!result.ok) {
      final suffix = result.message.isEmpty ? '' : ': ${result.message}';
      throw ApiRuleFormatException('gRPC 请求失败（status=${result.status}$suffix）');
    }
    final path = Uri.tryParse(request.url)?.path;
    if (path == null) throw const ApiRuleFormatException('gRPC 上游地址无效');
    return jsonEncode(
      _schemaLoader(config.grpc!).decodeResponse(path, result.body),
    );
  }

  Future<String> _executeProtobufHttp(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    final options = config.protobufHttp;
    if (options == null) {
      throw const ApiRuleFormatException('规则缺少 protobuf HTTP 会话配置');
    }
    final endpoint = Uri.parse(request.url);
    final handshake = Uri.parse(options.handshakeUrl);
    if (handshake.origin != endpoint.origin ||
        handshake.hasQuery ||
        handshake.hasFragment ||
        handshake.userInfo.isNotEmpty) {
      throw const ApiRuleFormatException('protobuf 握手须使用相同上游地址');
    }
    final schema = ProtoSchema.fromDescriptorSet(
      base64Decode(options.descriptor),
      cacheKey: options.descriptor,
    );
    final payload = schema.encodeRequest(
      request.protoMethod,
      Map<String, Object?>.from(request.body as Map),
    );
    final response = await sendRuleProtobufHttp(
      endpoint: endpoint,
      module: request.module!,
      action: request.action!,
      body: payload,
      session: ProtobufHttpSessionOptions(
        handshakeEndpoint: handshake,
        appVersion: options.appVersion,
        serverPublicKeys: options.serverPublicKeys,
        handshakeContext: options.handshakeContext,
        sessionContext: options.sessionContext,
        requestContext: options.requestContext,
        responseContext: options.responseContext,
      ),
      directConnection: config.directConnection,
      cancelToken: cancelToken,
      metadata: {
        for (final entry in request.headers.entries)
          entry.key: entry.value.toString(),
      },
    );
    return jsonEncode(schema.decodeResponse(request.protoMethod, response));
  }

  static bool _isDirectHttpsMedia(String resource) {
    final value = resource.trim();
    if (value.isEmpty || RegExp(r'\s').hasMatch(value)) return false;
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }

  Future<String> _executeRequest(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    required String phase,
    required Object Function(Object error) wrapError,
    CancelToken? cancelToken,
    bool refreshCachedToken = false,
  }) async {
    final auth = config.auth;
    final cachedToken = refreshCachedToken && auth != null && !auth.canRefresh
        ? PluginCredentialsStore.instance.tokenFor(config.pluginName)
        : null;
    try {
      try {
        return await _requestExecutor.execute(
          request,
          config,
          cancelToken: cancelToken,
        );
      } on _RefreshRejected catch (error) {
        if (cancelToken?.isCancelled == true) {
          throw RuleAuthFailedException(config.pluginName, cause: error.cause);
        }
        await _login(config, cancelToken: cancelToken);
        return await _requestExecutor.execute(
          request,
          config,
          cancelToken: cancelToken,
        );
      } on NetworkException catch (error) {
        if (error.type != NetworkExceptionType.badResponse ||
            error.statusCode != 401 ||
            cachedToken == null ||
            cachedToken.isEmpty ||
            cancelToken?.isCancelled == true) {
          rethrow;
        }
        await _login(config, cancelToken: cancelToken);
        return await _requestExecutor.execute(
          request,
          config,
          cancelToken: cancelToken,
        );
      }
    } catch (error, stackTrace) {
      if (_isCancellation(error)) rethrow;
      _logFailure(config, phase, error, stackTrace);
      throw wrapError(error);
    }
  }

  bool _isCancellation(Object error) {
    return error is NetworkException &&
        error.type == NetworkExceptionType.cancel;
  }

  /// Checks whether a failed XPath search request actually returned an
  /// anti-crawler challenge page.
  ///
  /// Dio rejects non-2xx responses before [XPathRuleStrategy.parseSearch]
  /// gets a chance to inspect the response body. Protected sites commonly
  /// return challenge HTML with HTTP 403/429/503, so reuse the configured
  /// captcha detector against the preserved Dio response body and hand the
  /// request over to the existing captcha flow when it matches.
  bool _isCaptchaChallengeResponse(
    SearchErrorException error,
    RuleExecutionConfig config,
  ) {
    if (config.searchMode != RuleMode.xpath ||
        !config.antiCrawlerConfig.enabled) {
      return false;
    }

    final cause = error.cause;
    if (cause is! NetworkException ||
        cause.type != NetworkExceptionType.badResponse) {
      return false;
    }

    final rawError = cause.rawError;
    if (rawError is! DioException) return false;

    final response = rawError.response;

    // Cloudflare marks managed challenge responses with this header.
    // This is useful when the body is empty, compressed unexpectedly, or
    // otherwise unavailable to Dio on a specific platform.
    final cfMitigated = response?.headers.value('cf-mitigated');
    if (cfMitigated?.toLowerCase() == 'challenge') {
      return true;
    }

    final data = response?.data;
    final raw = data is String ? data : data?.toString() ?? '';
    if (raw.trim().isEmpty) return false;

    try {
      return _xpathStrategy.detectsCaptchaChallenge(
        raw,
        config.antiCrawlerConfig,
      );
    } catch (detectError, stackTrace) {
      _logFailure(
        config,
        'failed response captcha detection',
        detectError,
        stackTrace,
      );
      return false;
    }
  }

  /// Surfaces partially-skipped nodes so incomplete results are traceable
  /// from logs even when the rule succeeds overall.
  void _logDiagnostics(
    RuleExecutionConfig config,
    String phase,
    List<String> diagnostics,
  ) {
    if (!_logFailures || diagnostics.isEmpty) return;
    final preview = diagnostics.take(3).join('; ');
    KazumiLogger().w(
      'Plugin: ${config.pluginName} $phase skipped ${diagnostics.length} '
      'node(s): $preview',
    );
  }

  void _logFailure(
    RuleExecutionConfig config,
    String phase,
    Object error,
    StackTrace stackTrace,
  ) {
    if (!_logFailures) return;
    KazumiLogger().w(
      'Plugin: ${config.pluginName} $phase failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

/// Sends a prepared request and returns the raw response body.
/// Injectable for testing the production executor without network access.
typedef RuleTextSender =
    Future<String> Function(
      PreparedRuleRequest request,
      Map<String, dynamic> headers,
      CancelToken? cancelToken,
      RuleExecutionConfig config,
    );

/// Native unary invocation with the original endpoint and encoded protobuf request.
typedef GrpcCaller =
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

/// Executes rule requests with login and token handling from the `auth` config.
class DefaultRuleRequestExecutor
    implements RuleRequestExecutor, RuleRefreshExecutor {
  DefaultRuleRequestExecutor({
    RuleTextSender? textSender,
    GrpcCaller? grpcCaller,
    ProtoSchema Function(ApiGrpcConfig config)? schemaLoader,
    DateTime Function()? now,
  }) : _textSender = textSender ?? _sendViaClient,
       _grpcCaller = grpcCaller ?? sendRuleGrpc,
       _schemaLoader = schemaLoader ?? loadRuleProtoSchema,
       _now = now ?? DateTime.now;

  final RuleTextSender _textSender;
  final GrpcCaller _grpcCaller;
  final ProtoSchema Function(ApiGrpcConfig config) _schemaLoader;
  final DateTime Function() _now;
  final Map<String, _RefreshFlight> _refreshFlights = {};
  final Map<String, DateTime> _refreshBlockedUntil = {};
  final Map<String, int> _rateLimitFailures = {};
  static const _rateLimitBaseDelay = Duration(seconds: 30);
  static const _rateLimitMaxDelay = Duration(seconds: 300);

  static Future<String> _sendViaClient(
    PreparedRuleRequest request,
    Map<String, dynamic> headers,
    CancelToken? cancelToken,
    RuleExecutionConfig config,
  ) {
    return PluginSiteClient.instance.requestText(
      request.url,
      method: request.method,
      headers: headers,
      queryParameters: request.query,
      data: request.method == 'POST' ? request.body : null,
      cancelToken: cancelToken,
      directConnection: config.directConnection,
      followRedirects: request.followRedirects,
      // Native direct transport serializes bodies by bodyType;
      // Dio encodes maps as JSON or form data based on content-type.
      bodyType: request.bodyType,
    );
  }

  @override
  Future<String> execute(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    if (config.auth != null && !_isLoginRequest(request, config)) {
      return _executeWithAuth(request, config, cancelToken: cancelToken);
    }
    return _send(
      request,
      config,
      authenticated: config.auth != null,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<String> login(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    if (config.auth == null) {
      throw ApiRuleFormatException('该规则未声明登录流程');
    }
    final store = PluginCredentialsStore.instance;
    if (config.auth!.usesSavedToken) {
      final token = store.tokenFor(config.pluginName)?.trim();
      if (token == null || token.isEmpty)
        throw RuleAuthRequiredException(config.pluginName);
      return token;
    }
    if (!store.hasCredentials(config.pluginName)) {
      throw RuleAuthRequiredException(config.pluginName);
    }
    // Always log in again so a cached token cannot mask an invalid password.
    await store.clearToken(config.pluginName);
    return _login(config, cancelToken: cancelToken);
  }

  @override
  Future<String> refresh(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) {
    if (config.auth?.canRefresh != true) {
      throw RuleAuthFailedException(config.pluginName);
    }
    return _renewSession(config, cancelToken: cancelToken);
  }

  /// Identifies login requests, which do not need the token they obtain.
  bool _isLoginRequest(
    PreparedRuleRequest request,
    RuleExecutionConfig config,
  ) {
    final login = Uri.tryParse(config.auth!.login.url.trim());
    final target = Uri.tryParse(request.url);
    return login != null &&
        target != null &&
        login.scheme == target.scheme &&
        login.authority == target.authority &&
        login.path == target.path &&
        login.query == target.query;
  }

  Future<String> _executeWithAuth(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    _validateAuthUrl(request.url);
    final store = PluginCredentialsStore.instance;
    final auth = config.auth!;
    if (auth.usesSavedToken) {
      final saved = store.tokenFor(config.pluginName)?.trim();
      if (saved == null || saved.isEmpty)
        throw RuleAuthRequiredException(config.pluginName);
      return _send(request, config, token: saved, cancelToken: cancelToken);
    }
    if (!store.hasCredentials(config.pluginName)) {
      throw RuleAuthRequiredException(config.pluginName);
    }
    var token = store.tokenFor(config.pluginName)?.trim();
    var refreshedBeforeSend = false;
    if (token == null || token.isEmpty) {
      token = await _login(config, cancelToken: cancelToken);
    } else if (auth.canRefresh &&
        cancelToken?.isCancelled != true &&
        _isTokenExpiring(token, _now())) {
      token = await _renewSession(config, cancelToken: cancelToken);
      refreshedBeforeSend = true;
    }

    try {
      return await _send(
        request,
        config,
        token: token,
        cancelToken: cancelToken,
      );
    } on NetworkException catch (error) {
      if (!auth.canRefresh ||
          error.type != NetworkExceptionType.badResponse ||
          error.statusCode != 401 ||
          cancelToken?.isCancelled == true) {
        rethrow;
      }
      final latest = store.tokenFor(config.pluginName)?.trim();
      final String renewed;
      if (latest != null && latest.isNotEmpty && latest != token) {
        renewed = latest;
      } else {
        if (refreshedBeforeSend) rethrow;
        renewed = await _renewSession(config, cancelToken: cancelToken);
      }
      if (cancelToken?.isCancelled == true) rethrow;
      return _send(request, config, token: renewed, cancelToken: cancelToken);
    }
  }

  String _refreshKey(RuleExecutionConfig config) =>
      config.pluginName.toLowerCase().trim();

  Future<String> _renewSession(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) {
    final key = _refreshKey(config);
    final flight = _refreshFlights[key];
    if (flight != null) {
      return _waitForRefresh(flight, cancelToken);
    }
    final refreshToken = CancelToken();
    final future = _renewSessionOnce(config, cancelToken: refreshToken);
    final activeFlight = _RefreshFlight(future, refreshToken);
    _refreshFlights[key] = activeFlight;
    future.then<void>(
      (_) {
        activeFlight.completed = true;
        if (identical(_refreshFlights[key], activeFlight)) {
          _refreshFlights.remove(key);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        activeFlight.completed = true;
        if (identical(_refreshFlights[key], activeFlight)) {
          _refreshFlights.remove(key);
        }
      },
    );
    return _waitForRefresh(activeFlight, cancelToken);
  }

  Future<String> _waitForRefresh(
    _RefreshFlight flight,
    CancelToken? cancelToken,
  ) async {
    if (cancelToken?.isCancelled == true) {
      throw cancelToken!.cancelError!;
    }
    flight.waiters++;
    try {
      if (cancelToken == null) {
        final value = await flight.future;
        return value;
      }
      final cancelled = cancelToken.whenCancel.then<String>(
        (error) => throw error,
      );
      return await Future.any<String>([flight.future, cancelled]);
    } finally {
      flight.waiters--;
      if (flight.waiters == 0 &&
          !flight.completed &&
          !flight.cancelToken.isCancelled) {
        flight.cancelToken.cancel('All refresh waiters cancelled');
      }
    }
  }

  Future<String> _renewSessionOnce(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    final auth = config.auth!;
    final store = PluginCredentialsStore.instance;
    final key = _refreshKey(config);
    if (!auth.canRefresh) {
      throw RuleAuthFailedException(config.pluginName);
    }
    final blockedUntil = _refreshBlockedUntil[key];
    if (blockedUntil != null && _now().isBefore(blockedUntil)) {
      throw RuleAuthFailedException(
        config.pluginName,
        cause: const ApiRuleFormatException('令牌刷新处于冷却期，请稍后重试'),
      );
    }
    try {
      return await _refreshTokens(config, cancelToken: cancelToken);
    } on _RefreshRejected catch (error) {
      await store.clearToken(config.pluginName);
      if (auth.login.bodyType == ApiBodyType.protobuf) {
        // Native login is owned by RuleEngine; let its gRPC path perform it.
        rethrow;
      }
      if (!store.hasCredentials(config.pluginName)) {
        throw RuleAuthFailedException(config.pluginName, cause: error.cause);
      }
      if (cancelToken?.isCancelled == true) {
        throw RuleAuthFailedException(config.pluginName);
      }
      return _login(config, cancelToken: cancelToken);
    }
  }

  Future<String> _refreshTokens(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    final auth = config.auth!;
    final refresh = auth.refresh!;
    final store = PluginCredentialsStore.instance;
    final pluginName = config.pluginName;
    final oldRefresh = store.refreshTokenFor(pluginName)?.trim();
    if (oldRefresh == null || oldRefresh.isEmpty) {
      throw const _RefreshRejected('缺少可用的刷新令牌，请重新登录');
    }
    final PreparedRuleRequest request;
    try {
      _validateAuthUrl(refresh.url.trim());
      final tokenPattern = RegExp(r'@refreshToken');
      if (tokenPattern.hasMatch(refresh.url) ||
          tokenPattern.hasMatch(refresh.query.toString()) ||
          tokenPattern.hasMatch(refresh.headers.toString())) {
        throw const ApiRuleFormatException('刷新令牌只能放在请求体中');
      }
      request = const ApiRuleStrategy().prepareRequest(
        refresh,
        <String, Object?>{'refreshToken': oldRefresh},
      );
    } on ApiRuleFormatException catch (error) {
      throw RuleAuthFailedException(pluginName, cause: error);
    }
    try {
      if (cancelToken?.isCancelled == true) {
        throw RuleAuthFailedException(config.pluginName);
      }
      final String documentJson;
      if (request.isGrpc) {
        // The configured RPC path and descriptor determine the refresh call.
        final endpoint = Uri.parse(request.url);
        final grpcConfig = config.grpc;
        if (grpcConfig == null ||
            endpoint.scheme != 'https' ||
            endpoint.host.isEmpty ||
            endpoint.userInfo.isNotEmpty ||
            endpoint.hasQuery ||
            endpoint.hasFragment) {
          throw RuleAuthFailedException(
            pluginName,
            cause: const ApiRuleFormatException('gRPC 刷新配置缺少有效的 gRPC 描述符或地址'),
          );
        }
        final pin = grpcConfig.certificateSha256.trim().toLowerCase();
        final serverName = grpcConfig.tlsServerName.trim();
        if ((pin.isNotEmpty && !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin)) ||
            (serverName.isNotEmpty && pin.isEmpty)) {
          throw RuleAuthFailedException(
            pluginName,
            cause: const ApiRuleFormatException('gRPC 刷新证书固定配置无效'),
          );
        }
        final metadata = {
          for (final entry in request.headers.entries)
            entry.key.toLowerCase(): entry.value.toString(),
        };
        if (metadata.values.any(
          (value) => value.contains(ApiRuleStrategy.grpcTokenPlaceholder),
        )) {
          throw RuleAuthFailedException(
            pluginName,
            cause: const ApiRuleFormatException('刷新请求头不能引用访问令牌'),
          );
        }
        final schema = _schemaLoader(grpcConfig);
        final result = await _grpcCaller(
          endpoint: endpoint,
          method: endpoint.path,
          body: schema.encodeRequest(
            endpoint.path,
            Map<String, Object?>.from(request.body as Map),
          ),
          metadata: metadata,
          certificateSha256: pin,
          tlsServerName: serverName,
          timeout: const Duration(seconds: 20),
          cancelSignal: cancelToken?.whenCancel,
        );
        if (!result.ok) {
          if (result.status == 16 || result.status == 7) {
            throw _RefreshRejected(safeGrpcMessage(result.message));
          }
          throw RuleAuthFailedException(
            pluginName,
            cause: ApiRuleFormatException(safeGrpcMessage(result.message)),
          );
        }
        final decoded = _schemaLoader(
          grpcConfig,
        ).decodeResponse(endpoint.path, result.body);
        documentJson = jsonEncode(decoded);
      } else if (request.isProtobufHttp) {
        throw RuleAuthFailedException(
          pluginName,
          cause: const ApiRuleFormatException('暂不支持 protobuf HTTP 刷新'),
        );
      } else {
        documentJson = await _send(
          request,
          config,
          authenticated: true,
          cancelToken: cancelToken,
        );
      }
      final document = const ApiRuleStrategy().decodeResponse(documentJson);
      final accessToken =
          RestrictedJsonPath.readFirst(
            document,
            auth.tokenPath,
          )?.toString().trim() ??
          '';
      if (accessToken.isEmpty) {
        throw RuleAuthFailedException(pluginName);
      }
      final refreshPath = auth.refreshTokenPath.trim();
      final value = refreshPath.isEmpty
          ? null
          : RestrictedJsonPath.readFirst(document, refreshPath);
      final rotatedRefresh = value?.toString().trim();
      final newRefresh = rotatedRefresh == null || rotatedRefresh.isEmpty
          ? oldRefresh
          : rotatedRefresh;
      if (cancelToken?.isCancelled == true) {
        throw RuleAuthFailedException(pluginName);
      }
      await store.saveTokens(
        pluginName,
        token: accessToken,
        refreshToken: newRefresh,
      );
      _refreshBlockedUntil.remove(_refreshKey(config));
      _rateLimitFailures.remove(_refreshKey(config));
      return accessToken;
    } on RuleAuthFailedException {
      rethrow;
    } on ApiRuleFormatException catch (error) {
      throw RuleAuthFailedException(pluginName, cause: error);
    } on FormatException catch (error) {
      throw RuleAuthFailedException(pluginName, cause: error);
    } on NetworkException catch (error) {
      final status = error.statusCode;
      if (error.type == NetworkExceptionType.badResponse &&
          (status == 400 || status == 401 || status == 403)) {
        throw _RefreshRejected(error);
      }
      _recordRefreshThrottle(config, error);
      rethrow;
    }
  }

  void _recordRefreshThrottle(
    RuleExecutionConfig config,
    NetworkException error,
  ) {
    final retryAfter = _parseRetryAfter(error);
    final status = error.statusCode;
    if (status != 429 && retryAfter == null) return;
    final key = _refreshKey(config);
    final failures = (_rateLimitFailures[key] ?? 0) + 1;
    _rateLimitFailures[key] = failures;
    final fallbackSeconds = math.min(
      _rateLimitMaxDelay.inSeconds,
      _rateLimitBaseDelay.inSeconds * (1 << math.min(failures - 1, 4)),
    );
    final delay = retryAfter ?? Duration(seconds: fallbackSeconds);
    _refreshBlockedUntil[key] = _now().add(delay);
  }

  Duration? _parseRetryAfter(NetworkException error) {
    final raw = error.rawError;
    final header = raw is DioException
        ? raw.response?.headers.value('retry-after')
        : null;
    if (header == null || header.trim().isEmpty) return null;
    final seconds = double.tryParse(header.trim());
    if (seconds != null) {
      final bounded = seconds.ceil().clamp(1, 86400);
      return Duration(seconds: bounded);
    }
    try {
      final delay = HttpDate.parse(header).difference(_now());
      if (delay.isNegative) return Duration.zero;
      return delay > const Duration(days: 1) ? const Duration(days: 1) : delay;
    } on HttpException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Runs the login request, extracts the token, and caches it.
  Future<String> _login(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    final auth = config.auth!;
    final store = PluginCredentialsStore.instance;
    if (auth.usesSavedToken) {
      final saved = store.tokenFor(config.pluginName)?.trim();
      if (saved == null || saved.isEmpty)
        throw RuleAuthRequiredException(config.pluginName);
      return saved;
    }
    try {
      _validateAuthUrl(auth.login.url.trim());
      final credentialTemplate = RegExp(r'@(username|password)');
      if (credentialTemplate.hasMatch(auth.login.url) ||
          credentialTemplate.hasMatch(auth.login.query.toString())) {
        throw const ApiRuleFormatException('登录账号密码不能放在 URL 或查询参数中');
      }
      final request = const ApiRuleStrategy()
          .prepareRequest(auth.login, <String, Object?>{
            'username': store.usernameFor(config.pluginName) ?? '',
            'password': store.passwordFor(config.pluginName) ?? '',
          });
      final raw = await _send(
        request,
        config,
        authenticated: true,
        cancelToken: cancelToken,
      );
      final document = const ApiRuleStrategy().decodeResponse(raw);
      final value = RestrictedJsonPath.readFirst(document, auth.tokenPath);
      final token = value?.toString().trim() ?? '';
      if (token.isEmpty) {
        throw RuleAuthFailedException(config.pluginName);
      }
      await store.saveTokens(
        config.pluginName,
        token: token,
        refreshToken: _readRefreshToken(document, auth),
      );
      _refreshBlockedUntil.remove(_refreshKey(config));
      _rateLimitFailures.remove(_refreshKey(config));
      return token;
    } on RuleAuthFailedException {
      rethrow;
    } on ApiRuleFormatException catch (error) {
      throw RuleAuthFailedException(config.pluginName, cause: error);
    } on NetworkException catch (error) {
      // Login 401/403 indicates rejected credentials;
      // timeouts, DNS failures, and 5xx responses indicate other failures.
      final status = error.statusCode;
      throw RuleAuthFailedException(
        config.pluginName,
        cause: error,
        badCredentials: status == 401 || status == 403,
      );
    }
  }

  void _validateAuthUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.authority.contains('@')) {
      throw const ApiRuleFormatException('认证请求必须使用 HTTPS，且地址不能包含账号密码');
    }
  }

  Future<String> _send(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    String? token,
    bool authenticated = false,
    CancelToken? cancelToken,
  }) async {
    if (authenticated || token != null) {
      _validateAuthUrl(request.url);
      request = PreparedRuleRequest(
        method: request.method,
        url: request.url,
        headers: request.headers,
        query: request.query,
        bodyType: request.bodyType,
        body: request.body,
        includeCookies: request.includeCookies,
        followRedirects: false,
      );
    }
    final cookieHeader = request.includeCookies
        ? await _cookieHeaderFor(config.pluginName, request.url)
        : '';
    final verifiedUserAgent = cookieHeader.isNotEmpty
        ? PluginCookieManager.instance.userAgentFor(config.pluginName)
        : null;
    final auth = config.auth;
    // UA priority: verified clearance UA > rule UA > transport default.
    // Clearance cookies are bound to the User-Agent they were issued to,
    // so the verified UA overrides the rule's own; sending a different one
    // would make the site serve the challenge page again.
    final ruleUserAgent = config.userAgent.trim();
    final userAgent =
        verifiedUserAgent ?? (ruleUserAgent.isEmpty ? null : ruleUserAgent);
    // Header names are lowercased so a rule-supplied 'User-Agent' collides
    // with ours instead of being sent as a second, conflicting header.
    final headers = <String, dynamic>{
      'referer': '${config.baseUrl}/',
      if (cookieHeader.isNotEmpty) 'cookie': cookieHeader,
      for (final entry in request.headers.entries)
        entry.key.toLowerCase(): entry.value,
      'user-agent': ?userAgent,
    };
    // Add the token last to override any static rule header with the same name.
    final headerName = auth?.headerName.trim() ?? '';
    if (token != null && headerName.isNotEmpty) {
      headers[headerName.toLowerCase()] = '${auth!.tokenPrefix}$token';
    }
    if (request.method == 'POST') {
      switch (request.bodyType) {
        case ApiBodyType.json:
          headers.putIfAbsent('content-type', () => 'application/json');
          break;
        case ApiBodyType.form:
          headers.putIfAbsent(
            'content-type',
            () => 'application/x-www-form-urlencoded',
          );
          break;
      }
    }
    return _textSender(request, headers, cancelToken, config);
  }

  Future<String> _cookieHeaderFor(String pluginName, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return '';
    try {
      final cookies = await PluginCookieManager.instance.loadForRequest(
        pluginName,
        uri,
      );
      return cookies
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
    } catch (_) {
      return '';
    }
  }
}

const _tokenRefreshLeeway = Duration(seconds: 60);

String? _readRefreshToken(Object? document, ApiAuthConfig auth) {
  if (auth.refresh == null || auth.refreshTokenPath.trim().isEmpty) {
    return null;
  }
  final value = RestrictedJsonPath.readFirst(
    document,
    auth.refreshTokenPath.trim(),
  );
  final token = value?.toString().trim() ?? '';
  return token.isEmpty ? null : token;
}

bool _isTokenExpiring(String token, DateTime now) {
  final expiry = _jwtExpiry(token);
  if (expiry == null) return false;
  return !now.toUtc().isBefore(expiry.subtract(_tokenRefreshLeeway));
}

DateTime? _jwtExpiry(String token) {
  final parts = token.split('.');
  if (parts.length != 3) return null;
  try {
    final payload = utf8.decode(
      base64Url.decode(base64Url.normalize(parts[1])),
    );
    final decoded = jsonDecode(payload);
    if (decoded is! Map) return null;
    final exp = decoded['exp'];
    if (exp is! num) return null;
    return DateTime.fromMillisecondsSinceEpoch(
      (exp * 1000).round(),
      isUtc: true,
    );
  } catch (_) {
    return null;
  }
}

class _RefreshFlight {
  _RefreshFlight(this.future, this.cancelToken);

  final Future<String> future;
  final CancelToken cancelToken;
  bool completed = false;
  int waiters = 0;
}

class _RefreshRejected implements Exception {
  const _RefreshRejected(this.cause);

  final Object? cause;

  @override
  String toString() => 'Refresh token rejected: $cause';
}
