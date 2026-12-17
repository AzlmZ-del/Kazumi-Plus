import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/plugins/anti_crawler_config.dart';
import 'package:kazumi/plugins/api_auth_config.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/plugin/api_rule_engine.dart';
import 'package:kazumi/utils/episode_url.dart';
import 'package:kazumi/utils/http_headers.dart';

export 'package:kazumi/plugins/api_auth_config.dart' show ApiAuthConfig;
export 'package:kazumi/services/plugin/rule_engine_models.dart'
    show
        CaptchaRequiredException,
        NoResultException,
        SearchErrorException,
        ChapterErrorException,
        RuleAuthRequiredException,
        RuleAuthFailedException;

String pluginNameKey(String name) => name.toLowerCase();

class Plugin {
  static final RuleEngine _ruleEngine = RuleEngine();

  String api;
  String type;
  String name;
  String version;
  bool muliSources;

  /// Legacy schema field retained for rule import/export compatibility.
  bool useWebview;

  /// Legacy schema field retained for rule import/export compatibility.
  bool useNativePlayer;
  bool usePost;
  bool useLegacyParser;
  bool adBlocker;

  /// When enabled, all requests for this rule (search/details/episodes/play API)
  /// bypass the proxy and connect directly.
  bool directConnection;

  /// Whether the user has changed the direct-connection toggle in the editor.
  /// If changed, the local value wins when updating the rule; otherwise the
  /// source's directConnection value is followed. Persisted.
  bool directConnectionUserOverridden;

  /// True when the source JSON omits the directConnection key (default state).
  /// Always false for construction outside fromJson (such as creating a rule
  /// in the editor), and omitted when serialized.
  bool directConnectionUnspecified;
  String userAgent;
  String baseUrl;
  String searchURL;
  String searchList;
  String searchName;
  String searchResult;
  String chapterRoads;
  String chapterResult;
  String referer;

  /// Optional XPath list whose text supplies chapter road names, matched by
  /// index to [chapterRoads]. When empty, roads fall back to auto-generated
  /// road names.
  String chapterRoadName;
  String searchMode;
  String chapterMode;
  ApiSearchConfig searchApiConfig;
  ApiChapterConfig chapterApiConfig;
  AntiCrawlerConfig antiCrawlerConfig;

  /// Generic native gRPC settings for rules with protobuf API requests.
  ApiGrpcConfig? grpc;
  ApiProtobufHttpConfig? protobufHttp;

  /// Optional per-rule login flow. Null for rules that do not need
  /// authentication; the credentials themselves are stored locally.
  ApiAuthConfig? auth;

  /// Rule source type label: API / XPath / mixed, derived from the search and
  /// chapter parsing modes.
  ///
  /// Does not inspect [api]: that is the minimum required client level and is
  /// saved as apiLevel (9); using it as a type would fall through to the default
  /// branch and become an empty string.
  String get sourceTypeLabel {
    final searchIsApi = searchMode == RuleMode.api;
    final chapterIsApi = chapterMode == RuleMode.api;
    if (searchIsApi && chapterIsApi) return 'API';
    if (!searchIsApi && !chapterIsApi) return 'XPath';
    return '混合';
  }

  Plugin({
    required this.api,
    required this.type,
    required this.name,
    required this.version,
    required this.muliSources,
    required this.useWebview,
    required this.useNativePlayer,
    required this.usePost,
    required this.useLegacyParser,
    required this.adBlocker,
    required this.directConnection,
    this.directConnectionUserOverridden = false,
    this.directConnectionUnspecified = false,
    required this.userAgent,
    required this.baseUrl,
    required this.searchURL,
    required this.searchList,
    required this.searchName,
    required this.searchResult,
    required this.chapterRoads,
    required this.chapterResult,
    required this.referer,
    this.chapterRoadName = '',
    this.searchMode = RuleMode.xpath,
    this.chapterMode = RuleMode.xpath,
    ApiSearchConfig? searchApiConfig,
    ApiChapterConfig? chapterApiConfig,
    AntiCrawlerConfig? antiCrawlerConfig,
    this.grpc,
    this.protobufHttp,
    this.auth,
  }) : searchApiConfig = searchApiConfig ?? ApiSearchConfig(),
       chapterApiConfig = chapterApiConfig ?? ApiChapterConfig(),
       antiCrawlerConfig = antiCrawlerConfig ?? AntiCrawlerConfig.empty();

  factory Plugin.fromJson(Map<String, dynamic> json) {
    return Plugin(
      api: json['api']?.toString() ?? '1',
      type: json['type'] as String? ?? 'anime',
      name: json['name'] as String? ?? '',
      version: json['version']?.toString() ?? '',
      muliSources: json['muliSources'] as bool? ?? true,
      useWebview: json['useWebview'] as bool? ?? true,
      useNativePlayer: json['useNativePlayer'] as bool? ?? true,
      usePost: json['usePost'] ?? false,
      useLegacyParser: json['useLegacyParser'] ?? false,
      directConnection: json['directConnection'] ?? false,
      directConnectionUserOverridden:
          json['directConnectionUserOverridden'] ?? false,
      directConnectionUnspecified: !json.containsKey('directConnection'),
      adBlocker: json['adBlocker'] ?? false,
      userAgent: json['userAgent'] as String? ?? '',
      baseUrl: json['baseURL'] as String? ?? '',
      searchURL: json['searchURL'] as String? ?? '',
      searchList: json['searchList'] as String? ?? '',
      searchName: json['searchName'] as String? ?? '',
      searchResult: json['searchResult'] as String? ?? '',
      chapterRoads: json['chapterRoads'] as String? ?? '',
      chapterResult: json['chapterResult'] as String? ?? '',
      chapterRoadName: json['chapterRoadName'] as String? ?? '',
      referer: json['referer'] ?? '',
      searchMode: RuleMode.normalize(json['searchMode']),
      chapterMode: RuleMode.normalize(json['chapterMode']),
      searchApiConfig: json['searchApiConfig'] is Map
          ? ApiSearchConfig.fromJson(
              Map<String, dynamic>.from(json['searchApiConfig']),
            )
          : ApiSearchConfig(),
      chapterApiConfig: json['chapterApiConfig'] is Map
          ? ApiChapterConfig.fromJson(
              Map<String, dynamic>.from(json['chapterApiConfig']),
            )
          : ApiChapterConfig(),
      antiCrawlerConfig: json['antiCrawlerConfig'] != null
          ? AntiCrawlerConfig.fromJson(
              Map<String, dynamic>.from(json['antiCrawlerConfig']),
            )
          : AntiCrawlerConfig.empty(),
      protobufHttp: json['protobufHttp'] is Map
          ? ApiProtobufHttpConfig.fromJson(Map<String, dynamic>.from(json['protobufHttp']))
          : null,
      grpc: json['grpc'] is Map
          ? ApiGrpcConfig.fromJson(
              Map<String, dynamic>.from(json['grpc'] as Map),
            )
          : null,
      auth: json['auth'] is Map
          ? ApiAuthConfig.fromJson(Map<String, dynamic>.from(json['auth']))
          : null,
    );
  }

  factory Plugin.fromTemplate() {
    return Plugin(
      api: ApiEndpoints.apiLevel.toString(),
      type: 'anime',
      name: '',
      version: '',
      muliSources: true,
      useWebview: true,
      useNativePlayer: true,
      usePost: false,
      useLegacyParser: false,
      directConnection: false,
      adBlocker: false,
      userAgent: '',
      baseUrl: '',
      searchURL: '',
      searchList: '',
      searchName: '',
      searchResult: '',
      chapterRoads: '',
      chapterResult: '',
      chapterRoadName: '',
      referer: '',
      searchMode: RuleMode.xpath,
      chapterMode: RuleMode.xpath,
      searchApiConfig: ApiSearchConfig(),
      chapterApiConfig: ApiChapterConfig(),
      antiCrawlerConfig: AntiCrawlerConfig.empty(),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'api': api,
      'type': type,
      'name': name,
      'version': version,
      'muliSources': muliSources,
      'useWebview': useWebview,
      'useNativePlayer': useNativePlayer,
      'usePost': usePost,
      'useLegacyParser': useLegacyParser,
      'directConnection': directConnection,
      'directConnectionUserOverridden': directConnectionUserOverridden,
      'adBlocker': adBlocker,
      'userAgent': userAgent,
      'baseURL': baseUrl,
      'searchURL': searchURL,
      'searchList': searchList,
      'searchName': searchName,
      'searchResult': searchResult,
      'chapterRoads': chapterRoads,
      'chapterResult': chapterResult,
      if (chapterRoadName.isNotEmpty) 'chapterRoadName': chapterRoadName,
      'referer': referer,
      'searchMode': searchMode,
      'chapterMode': chapterMode,
      // Persisting re-serializes the whole plugin list, so a configured API
      // rule must survive even while the mode points at XPath.
      if (searchMode == RuleMode.api || searchApiConfig.request.url.isNotEmpty)
        'searchApiConfig': searchApiConfig.toJson(),
      if (chapterMode == RuleMode.api ||
          chapterApiConfig.request.url.isNotEmpty)
        'chapterApiConfig': chapterApiConfig.toJson(),
      'antiCrawlerConfig': antiCrawlerConfig.toJson(),
      if (grpc != null) 'grpc': grpc!.toJson(),
      if (protobufHttp != null) 'protobufHttp': protobufHttp!.toJson(),
      if (auth != null) 'auth': auth!.toJson(),
    };
  }

  bool get usesApiSearch => searchMode == RuleMode.api;

  bool get requiresNewerClient => int.parse(api) > ApiEndpoints.apiLevel;

  RuleExecutionConfig get _executionConfig => RuleExecutionConfig(
    pluginName: name,
    baseUrl: baseUrl,
    usePost: usePost,
    searchMode: searchMode,
    chapterMode: chapterMode,
    searchUrl: searchURL,
    searchList: searchList,
    searchName: searchName,
    searchResult: searchResult,
    chapterRoads: chapterRoads,
    chapterResult: chapterResult,
    chapterRoadName: chapterRoadName,
    searchApiConfig: searchApiConfig,
    chapterApiConfig: chapterApiConfig,
    antiCrawlerConfig: antiCrawlerConfig,
    // The rule's own UA applies to search, chapters, and playback alike; when
    // empty, the request layer falls back to a non-browser UA.
    userAgent: userAgent,
    directConnection: directConnection,
    grpc: grpc,
    protobufHttp: protobufHttp,
    // Disabled login flows are invisible at runtime, but their configuration
    // remains in the rule.
    auth: authEnabled ? auth : null,
    play: chapterApiConfig.play,
  );

  /// Whether playback can skip the webview and call the rule's play API directly.
  bool get hasPlayApi => chapterApiConfig.play != null;

  /// Input to the play API: native protobuf rules use the resource value from
  /// the episode/chapter directly without treating the opaque identifier as a
  /// site-relative page path; other rules still expand to a full page URL.
  String buildPlayResourceUrl(String resourceUrl) {
    final usesNativeProtobufPlay =
        (grpc != null && chapterApiConfig.play?.request.bodyType == ApiBodyType.protobuf) ||
        (protobufHttp != null && chapterApiConfig.play?.request.bodyType == ApiBodyType.protobufHttp);
    return usesNativeProtobufPlay ? resourceUrl : buildFullUrl(resourceUrl);
  }

  /// Resolves the media URL for [episodeUrl] through the rule's play API.
  ///
  /// Throws [ChapterErrorException] if the request fails or the rule does not
  /// declare a play API.
  Future<String> resolvePlayUrl(
    String episodeUrl, {
    Map<String, Object?> playVariables = const <String, Object?>{},
    RuleCancelToken? cancelToken,
  }) {
    return _ruleEngine.resolvePlayUrl(
      _executionConfig,
      episodeUrl,
      playVariables: playVariables,
      cancelToken: cancelToken,
    );
  }

  /// Whether the rule's login flow is actually enabled; a rule may keep its
  /// login template while the toggle is off.
  bool get authEnabled => auth?.enabled ?? false;

  /// Runs the rule's login flow immediately and caches the new token.
  ///
  /// Throws [ApiRuleFormatException] if the rule declares no login flow;
  /// [RuleAuthRequiredException] if no account is stored;
  /// [RuleAuthFailedException] if the login endpoint rejects the request.
  Future<String> login({RuleCancelToken? cancelToken}) {
    return _ruleEngine.login(_executionConfig, cancelToken: cancelToken);
  }

  Future<RuleSearchTrace> traceSearch(
    String keyword, {
    RuleCancelToken? cancelToken,
  }) {
    return _ruleEngine.search(
      _executionConfig,
      keyword,
      cancelToken: cancelToken,
    );
  }

  Future<RuleChapterTrace> traceChapters(
    String source, {
    RuleCancelToken? cancelToken,
  }) {
    return _ruleEngine.queryChapters(
      _executionConfig,
      source,
      cancelToken: cancelToken,
    );
  }

  /// Parses HTML harvested from the captcha webview as a search result;
  /// returns null when not applicable, letting callers fall back to
  /// [queryBangumi].
  PluginSearchResponse? parseHarvestedSearch(String html) {
    return _ruleEngine.tryParseHarvestedSearch(_executionConfig, html);
  }

  Future<PluginSearchResponse> queryBangumi(
    String keyword, {
    bool shouldRethrow = false,
    RuleCancelToken? cancelToken,
  }) async {
    try {
      return (await traceSearch(keyword, cancelToken: cancelToken)).response;
    } on CaptchaRequiredException {
      rethrow;
    } on NoResultException {
      rethrow;
    } on SearchErrorException {
      if (shouldRethrow) rethrow;
      return PluginSearchResponse(pluginName: name, data: <SearchItem>[]);
    }
  }

  Future<List<Road>> queryChapterRoads(
    String source, {
    RuleCancelToken? cancelToken,
  }) async {
    return (await traceChapters(source, cancelToken: cancelToken)).roads;
  }

  String buildFullUrl(String urlItem) {
    return normalizeEpisodeUrl(baseUrl, urlItem);
  }

  /// Headers used when resolving or downloading the final media resource.
  Map<String, String> buildHttpHeaders() {
    return {
      'user-agent': userAgent.isEmpty ? getRandomUA() : userAgent,
      if (referer.isNotEmpty) 'referer': referer,
    };
  }
}
