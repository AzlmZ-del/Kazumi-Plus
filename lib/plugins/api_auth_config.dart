import 'package:kazumi/plugins/api_rule_config.dart';

/// Per-rule login flow definition.
///
/// Credentials themselves never live here (or anywhere in the rule JSON):
/// they are entered by the user and stored locally. This config only
/// describes *how* to exchange credentials for a token and where to put it.
class ApiAuthConfig {
  ApiAuthConfig({
    ApiRequestConfig? login,
    this.tokenPath = defaultTokenPath,
    this.headerName = defaultHeaderName,
    this.tokenPrefix = '',
    this.enabled = true,
  }) : login = login ?? ApiRequestConfig();

  static const String defaultTokenPath = r'$.data.token';
  static const String defaultHeaderName = 'Authorization';

  /// Whether the login flow is used at runtime.
  ///
  /// Turning the login off in the editor keeps the configuration around
  /// instead of deleting it: the request template stays in the rule JSON and
  /// only this flag flips, so re-enabling restores everything as it was.
  final bool enabled;

  /// A rule with no login request accepts a locally saved access token.
  bool get usesSavedToken => enabled && login.url.trim().isEmpty;

  /// Login request template. `@username` / `@password` are rendered from the
  /// locally stored credentials via the regular template mechanism.
  final ApiRequestConfig login;

  /// JSONPath over the login response that yields the token string.
  final String tokenPath;

  /// Request header the token is sent in.
  final String headerName;

  /// Prepended to the token when building the header value. Empty by
  /// default: some sites return tokens that already carry "Bearer ".
  final String tokenPrefix;

  /// Same flow, enabled flag flipped. Used by the editor when the user turns
  /// the login off but wants the template kept.
  ApiAuthConfig copyWith({bool? enabled}) => ApiAuthConfig(
        login: login,
        tokenPath: tokenPath,
        headerName: headerName,
        tokenPrefix: tokenPrefix,
        enabled: enabled ?? this.enabled,
      );

  factory ApiAuthConfig.fromJson(Map<String, dynamic> json) {
    final login = json['login'];
    ApiRequestConfig loginConfig = login is Map
        ? ApiRequestConfig.fromJson(_asStringMap(login))
        : ApiRequestConfig();
    if (loginConfig.url.trim().isNotEmpty && loginConfig.method == 'GET' &&
        loginConfig.bodyType == ApiBodyType.none &&
        loginConfig.body == null) {
      // Login endpoints are POST in practice; ApiRequestConfig itself
      // defaults to GET because it also serves search/chapter requests.
      loginConfig = ApiRequestConfig(
        method: 'POST',
        url: loginConfig.url,
        headers: loginConfig.headers,
        query: loginConfig.query,
        bodyType: ApiBodyType.json,
        body: loginConfig.body,
      );
    }
    return ApiAuthConfig(
      login: loginConfig,
      tokenPath: json['tokenPath'] as String? ?? defaultTokenPath,
      headerName: json['headerName'] as String? ?? defaultHeaderName,
      tokenPrefix: json['tokenPrefix'] as String? ?? '',
      // Rules written before this field existed default to enabled.
      enabled: json['enabled'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
        'login': login.toJson(),
        'tokenPath': tokenPath,
        if (headerName != defaultHeaderName) 'headerName': headerName,
        if (tokenPrefix.isNotEmpty) 'tokenPrefix': tokenPrefix,
        if (!enabled) 'enabled': false,
      };

  static Map<String, dynamic> _asStringMap(Object? value) {
    if (value is! Map) return <String, dynamic>{};
    return value.map((key, value) => MapEntry(key.toString(), value));
  }
}
