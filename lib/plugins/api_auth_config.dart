import 'package:kazumi/plugins/api_rule_config.dart';

/// Per-rule login flow definition.
///
/// Credentials themselves never live here (or anywhere in the rule JSON):
/// they are entered by the user and stored locally. This config only
/// describes *how* to exchange credentials for a token and where to put it.
class ApiAuthConfig {
  ApiAuthConfig({
    ApiRequestConfig? login,
    this.refresh,
    this.tokenPath = defaultTokenPath,
    this.refreshAccessTokenPath = '',
    this.refreshTokenPath = defaultRefreshTokenPath,
    this.headerName = defaultHeaderName,
    this.tokenPrefix = '',
    this.enabled = true,
  }) : login = login ?? ApiRequestConfig();

  static const String defaultTokenPath = r'$.data.token';
  static const String defaultRefreshTokenPath = r'$.refresh_token';
  static const String defaultHeaderName = 'Authorization';

  /// Whether the login flow is used at runtime.
  ///
  /// Turning the login off in the editor keeps the configuration around
  /// instead of deleting it: the request template stays in the rule JSON and
  /// only this flag flips, so re-enabling restores everything as it was.
  final bool enabled;

  /// A rule with no login request accepts a locally saved access token.
  bool get usesSavedToken => enabled && login.url.trim().isEmpty;

  /// Whether this rule can renew an access token with a refresh request.
  bool get canRefresh =>
      enabled &&
      refresh != null &&
      refresh!.url.trim().isNotEmpty;

  /// Login request template. `@username` / `@password` are rendered from the
  /// locally stored credentials via the regular template mechanism.
  final ApiRequestConfig login;

  /// Optional request that exchanges `@refreshToken` for a new session.
  final ApiRequestConfig? refresh;

  /// JSONPath over the login response that yields the access token.
  final String tokenPath;

  /// Optional JSONPath over the refresh response that yields the access token.
  /// Empty keeps using [tokenPath], preserving existing rules.
  final String refreshAccessTokenPath;

  /// JSONPath over the login or refresh response that yields the refresh token.
  final String refreshTokenPath;

  /// Request header the token is sent in.
  final String headerName;

  /// Prepended to the token when building the header value. Empty by
  /// default: some sites return tokens that already carry "Bearer ".
  final String tokenPrefix;

  /// Same flow, enabled flag flipped. Used by the editor when the user turns
  /// the login off but wants the template kept.
  ApiAuthConfig copyWith({bool? enabled}) => ApiAuthConfig(
    login: login,
    refresh: refresh,
    tokenPath: tokenPath,
    refreshAccessTokenPath: refreshAccessTokenPath,
    refreshTokenPath: refreshTokenPath,
    headerName: headerName,
    tokenPrefix: tokenPrefix,
    enabled: enabled ?? this.enabled,
  );

  factory ApiAuthConfig.fromJson(Map<String, dynamic> json) {
    final login = json['login'];
    final loginConfig = _normalizeTokenRequest(
      login is Map
          ? ApiRequestConfig.fromJson(_asStringMap(login))
          : ApiRequestConfig(),
    );
    final refresh = json['refresh'];
    final refreshConfig = refresh is Map
        ? _normalizeTokenRequest(
            ApiRequestConfig.fromJson(_asStringMap(refresh)),
          )
        : null;
    return ApiAuthConfig(
      login: loginConfig,
      refresh: refreshConfig,
      tokenPath: json['tokenPath'] as String? ?? defaultTokenPath,
      refreshAccessTokenPath:
          json['refreshAccessTokenPath'] as String? ?? '',
      refreshTokenPath:
          json['refreshTokenPath'] as String? ?? defaultRefreshTokenPath,
      headerName: json['headerName'] as String? ?? defaultHeaderName,
      tokenPrefix: json['tokenPrefix'] as String? ?? '',
      // Rules written before this field existed default to enabled.
      enabled: json['enabled'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
    'login': login.toJson(),
    if (refresh != null) 'refresh': refresh!.toJson(),
    'tokenPath': tokenPath,
    if (refreshAccessTokenPath.isNotEmpty)
      'refreshAccessTokenPath': refreshAccessTokenPath,
    if (refresh != null || refreshTokenPath != defaultRefreshTokenPath)
      'refreshTokenPath': refreshTokenPath,
    if (headerName != defaultHeaderName) 'headerName': headerName,
    if (tokenPrefix.isNotEmpty) 'tokenPrefix': tokenPrefix,
    if (!enabled) 'enabled': false,
  };

  static ApiRequestConfig _normalizeTokenRequest(ApiRequestConfig config) {
    if (config.url.trim().isNotEmpty &&
        config.method == 'GET' &&
        config.bodyType == ApiBodyType.none &&
        config.body == null) {
      // Token endpoints are POST in practice; ApiRequestConfig itself defaults
      // to GET because it also serves search/chapter requests.
      return ApiRequestConfig(
        method: 'POST',
        url: config.url,
        headers: config.headers,
        query: config.query,
        bodyType: ApiBodyType.json,
        body: config.body,
      );
    }
    return config;
  }

  static Map<String, dynamic> _asStringMap(Object? value) {
    if (value is! Map) return <String, dynamic>{};
    return value.map((key, value) => MapEntry(key.toString(), value));
  }
}
