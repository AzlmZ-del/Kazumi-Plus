import 'package:dio/dio.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/request/clients/plugin_site_client.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/plugin/api_rule_strategy.dart';
import 'package:kazumi/services/plugin/plugin_cookie_manager.dart';
import 'package:kazumi/services/plugin/plugin_credentials_store.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';
import 'package:kazumi/services/plugin/xpath_rule_strategy.dart';

abstract interface class RuleRequestExecutor {
  Future<String> execute(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  });

  /// Runs the rule login flow and caches the new token.
  Future<String> login(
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
  })  : _requestExecutor = requestExecutor ?? DefaultRuleRequestExecutor(),
        _apiStrategy = apiStrategy,
        _xpathStrategy = xpathStrategy,
        _logFailures = logFailures;

  final RuleRequestExecutor _requestExecutor;
  final ApiRuleStrategy _apiStrategy;
  final XPathRuleStrategy _xpathStrategy;
  final bool _logFailures;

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
      raw = await _executeRequest(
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
          ? _apiStrategy.parseSearch(raw, config.searchApiConfig)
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

    final raw = await _executeRequest(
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
              raw,
              config.chapterApiConfig,
              source: source,
              baseUrl: config.baseUrl,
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
    try {
      return await _requestExecutor.login(config, cancelToken: cancelToken);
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
    CancelToken? cancelToken,
  }) async {
    final play = config.play;
    if (play == null) {
      throw ChapterErrorException(config.pluginName);
    }
    late final PreparedRuleRequest request;
    try {
      request = _apiStrategy.preparePlayRequest(play, episodeUrl);
    } catch (error, stackTrace) {
      _logFailure(config, 'play request preparation', error, stackTrace);
      throw ChapterErrorException(config.pluginName, cause: error);
    }

    final raw = await _executeRequest(
      request,
      config,
      phase: 'play request',
      wrapError: (error) =>
          ChapterErrorException(config.pluginName, cause: error),
      cancelToken: cancelToken,
    );
    try {
      return _apiStrategy.parsePlayUrl(raw, play);
    } catch (error, stackTrace) {
      if (_isCancellation(error)) rethrow;
      _logFailure(config, 'play response parsing', error, stackTrace);
      throw ChapterErrorException(config.pluginName, cause: error);
    }
  }

  Future<String> _executeRequest(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {    required String phase,
    required Object Function(Object error) wrapError,
    CancelToken? cancelToken,
  }) async {
    try {
      return await _requestExecutor.execute(
        request,
        config,
        cancelToken: cancelToken,
      );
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
typedef RuleTextSender = Future<String> Function(
  PreparedRuleRequest request,
  Map<String, dynamic> headers,
  CancelToken? cancelToken,
  RuleExecutionConfig config,
);

/// Executes rule requests with login and token handling from the `auth` config.
class DefaultRuleRequestExecutor implements RuleRequestExecutor {
  DefaultRuleRequestExecutor({RuleTextSender? textSender})
      : _textSender = textSender ?? _sendViaClient;

  final RuleTextSender _textSender;

  /// Tracks active refreshes to prevent repeated 401s from causing login loops.
  final Set<String> _refreshing = {};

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
    return _send(request, config,
        authenticated: config.auth != null, cancelToken: cancelToken);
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
    if (!store.hasCredentials(config.pluginName)) {
      throw RuleAuthRequiredException(config.pluginName);
    }
    // Always log in again so a cached token cannot mask an invalid password.
    await store.clearToken(config.pluginName);
    return _login(config, cancelToken: cancelToken);
  }

  /// Identifies login requests, which do not need the token they obtain.
  bool _isLoginRequest(PreparedRuleRequest request, RuleExecutionConfig config) {
    final login = Uri.tryParse(config.auth!.login.url.trim());
    final target = Uri.tryParse(request.url);
    return login != null && target != null &&
        login.scheme == target.scheme && login.authority == target.authority &&
        login.path == target.path && login.query == target.query;
  }

  Future<String> _executeWithAuth(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    final auth = config.auth!;
    _validateAuthUrl(request.url);
    final store = PluginCredentialsStore.instance;
    if (!store.hasCredentials(config.pluginName)) {
      throw RuleAuthRequiredException(config.pluginName);
    }

    var token = store.tokenFor(config.pluginName);
    if (token == null || token.isEmpty) {
      token = await _login(config, cancelToken: cancelToken);
    }

    try {
      return await _send(request, config,
          token: token, cancelToken: cancelToken);
    } on NetworkException catch (error) {
      final status = error.statusCode;
      if (status == null || !auth.shouldRefreshOn(status)) rethrow;
      if (_refreshing.contains(config.pluginName)) rethrow;
      _refreshing.add(config.pluginName);
      try {
        // Discard the rejected token and log in again.
        await store.clearToken(config.pluginName);
        final fresh = await _login(config, cancelToken: cancelToken);
        return await _send(request, config,
            token: fresh, cancelToken: cancelToken);
      } finally {
        _refreshing.remove(config.pluginName);
      }
    }
  }

  /// Runs the login request, extracts the token, and caches it.
  Future<String> _login(
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    final auth = config.auth!;
    final store = PluginCredentialsStore.instance;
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
      final raw = await _send(request, config,
          authenticated: true, cancelToken: cancelToken);
      final document = const ApiRuleStrategy().decodeResponse(raw);
      final value = RestrictedJsonPath.readFirst(document, auth.tokenPath);
      final token = value?.toString() ?? '';
      if (token.trim().isEmpty) {
        throw RuleAuthFailedException(config.pluginName);
      }
      await store.saveToken(config.pluginName, token);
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
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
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
    final userAgent = verifiedUserAgent ??
        (ruleUserAgent.isEmpty ? null : ruleUserAgent);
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
      headers[headerName.toLowerCase()] =
          '${auth!.tokenPrefix}$token';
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
      final cookies =
          await PluginCookieManager.instance.loadForRequest(pluginName, uri);
      return cookies
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
    } catch (_) {
      return '';
    }
  }
}
