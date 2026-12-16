import 'package:dio/dio.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/plugins/api_auth_config.dart';
import 'package:kazumi/plugins/anti_crawler_config.dart';
import 'package:kazumi/plugins/api_rule_config.dart';

typedef RuleCancelToken = CancelToken;

class CaptchaRequiredException implements Exception {
  const CaptchaRequiredException(this.pluginName);

  final String pluginName;

  @override
  String toString() =>
      'CaptchaRequiredException: $pluginName requires captcha verification';
}

class NoResultException implements Exception {
  const NoResultException(this.pluginName);

  final String pluginName;

  @override
  String toString() =>
      'NoResultException: $pluginName returned no search results';
}

class SearchErrorException implements Exception {
  const SearchErrorException(this.pluginName, {this.cause});

  final String pluginName;
  final Object? cause;

  @override
  String toString() =>
      'SearchErrorException: $pluginName search failed${cause != null ? ' ($cause)' : ''}';
}

class ChapterErrorException implements Exception {
  const ChapterErrorException(this.pluginName, {this.cause});

  final String pluginName;
  final Object? cause;

  @override
  String toString() => 'ChapterErrorException: $pluginName chapter query failed'
      '${cause != null ? ' ($cause)' : ''}';
}

/// Required rule credentials have not been provided.
class RuleAuthRequiredException implements Exception {
  const RuleAuthRequiredException(this.pluginName);

  final String pluginName;

  @override
  String toString() =>
      'RuleAuthRequiredException: $pluginName requires an account';
}

/// Login returned no token, possibly due to invalid credentials or API changes.
class RuleAuthFailedException implements Exception {
  const RuleAuthFailedException(
    this.pluginName, {
    this.cause,
    this.badCredentials = false,
  });

  final String pluginName;
  final Object? cause;

  /// True when login rejects credentials with HTTP 401/403,
  /// rather than failing due to network or other errors.
  final bool badCredentials;

  @override
  String toString() => badCredentials
      ? 'RuleAuthFailedException: $pluginName 账号或密码不正确'
      : 'RuleAuthFailedException: $pluginName login failed'
          '${cause != null ? ' ($cause)' : ''}';
}

/// Immutable runtime snapshot built from a plugin rule.
///
/// API requests may provide static headers. [userAgent] applies to search,
/// chapter, and playback requests; an empty value uses a non-browser default.
class RuleExecutionConfig {
  const RuleExecutionConfig({
    required this.pluginName,
    required this.baseUrl,
    required this.usePost,
    required this.searchMode,
    required this.chapterMode,
    required this.searchUrl,
    required this.searchList,
    required this.searchName,
    required this.searchResult,
    required this.chapterRoads,
    required this.chapterResult,
    this.chapterRoadName = '',
    required this.searchApiConfig,
    required this.chapterApiConfig,
    required this.antiCrawlerConfig,
    this.userAgent = '',
    this.directConnection = false,
    this.auth,
    this.grpc,
    this.protobufHttp,
    this.play,
  });

  /// Whether requests for this rule bypass proxies and connect directly.
  final bool directConnection;

  final String pluginName;
  final String baseUrl;
  final bool usePost;
  final String searchMode;
  final String chapterMode;
  final String searchUrl;
  final String searchList;
  final String searchName;
  final String searchResult;
  final String chapterRoads;
  final String chapterResult;

  /// Optional road-name XPath, indexed to match [chapterRoads].
  /// An empty value uses generated road labels.
  final String chapterRoadName;
  final ApiSearchConfig searchApiConfig;
  final ApiChapterConfig chapterApiConfig;
  final AntiCrawlerConfig antiCrawlerConfig;

  /// Rule User-Agent for search, chapter, and playback requests.
  /// An empty value uses a non-browser default.
  final String userAgent;

  /// Native gRPC transport and descriptor settings for protobuf API requests.
  final ApiGrpcConfig? grpc;
  final ApiProtobufHttpConfig? protobufHttp;

  /// Rule login flow, or null when authentication is not required.
  final ApiAuthConfig? auth;

  /// API that returns media URLs, or null when playback requires a webview.
  final ApiPlayConfig? play;
}

class PreparedRuleRequest {
  const PreparedRuleRequest({
    required this.method,
    required this.url,
    this.headers = const <String, dynamic>{},
    this.query = const <String, dynamic>{},
    this.bodyType = ApiBodyType.none,
    this.body,
    this.includeCookies = false,
    this.followRedirects = true,
    this.protoMethod = '',
    this.module,
    this.action,
  });

  final String method;
  final String url;
  /// Exact leaf DER SHA-256 for a pinned gRPC endpoint, or empty for platform TLS.
  bool get isGrpc => bodyType == ApiBodyType.protobuf;
  bool get isProtobufHttp => bodyType == ApiBodyType.protobufHttp;
  bool get isProtobuf => isGrpc || isProtobufHttp;
  final String protoMethod;
  final int? module;
  final int? action;

  final Map<String, dynamic> headers;
  final Map<String, dynamic> query;
  final String bodyType;
  final Object? body;

  /// Whether stored plugin cookies are attached to the request. Historically
  /// only search and API requests send cookies; XPath chapter requests do not.
  final bool includeCookies;
  final bool followRedirects;
}

class RuleSearchParseResult {
  const RuleSearchParseResult({
    required this.items,
    this.matchedFragments = const <String>[],
    this.diagnostics = const <String>[],
  });

  final List<SearchItem> items;
  final List<String> matchedFragments;
  final List<String> diagnostics;
}

class RuleChapterParseResult {
  const RuleChapterParseResult({
    required this.roads,
    this.diagnostics = const <String>[],
  });

  final List<Road> roads;
  final List<String> diagnostics;
}

class RuleSearchTrace {
  const RuleSearchTrace({
    required this.rawResponse,
    required this.response,
    required this.matchedFragments,
    required this.diagnostics,
  });

  final String rawResponse;
  final PluginSearchResponse response;
  final List<String> matchedFragments;
  final List<String> diagnostics;
}

class RuleChapterTrace {
  const RuleChapterTrace({
    required this.rawResponse,
    required this.roads,
    required this.diagnostics,
  });

  final String rawResponse;
  final List<Road> roads;
  final List<String> diagnostics;
}
