class RuleMode {
  static const String xpath = 'xpath';
  static const String api = 'api';

  static String normalize(Object? value) {
    return value == api ? api : xpath;
  }
}

class ApiBodyType {
  static const String none = 'none';
  static const String json = 'json';
  static const String form = 'form';
  static const String protobuf = 'protobuf';
  static const String protobufHttp = 'protobufHttp';

  static String normalize(Object? value) {
    return switch (value) {
      json => json,
      form => form,
      protobuf => protobuf,
      protobufHttp => protobufHttp,
      _ => none,
    };
  }
}

/// Generic native gRPC settings shared by all protobuf requests of a rule.
class ApiGrpcConfig {
  ApiGrpcConfig({
    required this.descriptor,
    this.certificateSha256 = '',
    this.tlsServerName = '',
  });

  /// Base64 of a standard compiled FileDescriptorSet used by this rule.
  final String descriptor;

  /// Optional leaf DER SHA-256 pin for servers outside the platform CA store.
  final String certificateSha256;

  /// Optional TLS authority override, used together with a certificate pin.
  final String tlsServerName;

  factory ApiGrpcConfig.fromJson(Map<String, dynamic> json) => ApiGrpcConfig(
    descriptor: (json['descriptor'] as String? ?? '').trim(),
    certificateSha256: (json['certificateSha256'] as String? ?? '').trim().toLowerCase(),
    tlsServerName: (json['tlsServerName'] as String? ?? '').trim(),
  );

  Map<String, dynamic> toJson() => {
    'descriptor': descriptor,
    if (certificateSha256.isNotEmpty) 'certificateSha256': certificateSha256,
    if (tlsServerName.isNotEmpty) 'tlsServerName': tlsServerName,
  };
}

class ApiProtobufHttpConfig {
  ApiProtobufHttpConfig({
    required this.descriptor,
    required this.handshakeUrl,
    required this.appVersion,
    required this.serverPublicKeys,
    required this.handshakeContext,
    required this.sessionContext,
    required this.requestContext,
    required this.responseContext,
  });

  final String descriptor;
  final String handshakeUrl;
  final String appVersion;
  final List<String> serverPublicKeys;
  final String handshakeContext;
  final String sessionContext;
  final String requestContext;
  final String responseContext;

  factory ApiProtobufHttpConfig.fromJson(Map<String, dynamic> json) =>
      ApiProtobufHttpConfig(
        descriptor: json['descriptor'] as String? ?? '',
        handshakeUrl: json['handshakeUrl'] as String? ?? '',
        appVersion: json['appVersion'] as String? ?? '',
        serverPublicKeys: List<String>.from(json['serverPublicKeys'] as List? ?? const []),
        handshakeContext: json['handshakeContext'] as String? ?? '',
        sessionContext: json['sessionContext'] as String? ?? '',
        requestContext: json['requestContext'] as String? ?? '',
        responseContext: json['responseContext'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
    'descriptor': descriptor,
    'handshakeUrl': handshakeUrl,
    'appVersion': appVersion,
    'serverPublicKeys': serverPublicKeys,
    'handshakeContext': handshakeContext,
    'sessionContext': sessionContext,
    'requestContext': requestContext,
    'responseContext': responseContext,
  };
}

class ApiChapterFormat {
  static const String nested = 'nested';
  static const String delimited = 'delimited';

  static String normalize(Object? value) {
    return value == delimited ? delimited : nested;
  }
}

class ApiRequestConfig {
  String method;
  String url;
  Map<String, dynamic> headers;
  Map<String, dynamic> query;
  String bodyType;
  dynamic body;
  String protoMethod;
  int? module;
  int? action;

  ApiRequestConfig({
    this.method = 'GET',
    this.url = '',
    Map<String, dynamic>? headers,
    Map<String, dynamic>? query,
    this.bodyType = ApiBodyType.none,
    this.body,
    this.protoMethod = '',
    this.module,
    this.action,
  })  : headers = headers ?? <String, dynamic>{},
        query = query ?? <String, dynamic>{};

  factory ApiRequestConfig.fromJson(Map<String, dynamic> json) {
    return ApiRequestConfig(
      method: (json['method'] as String? ?? 'GET').toUpperCase(),
      url: json['url'] as String? ?? '',
      headers: _asStringMap(json['headers']),
      query: _asStringMap(json['query']),
      bodyType: ApiBodyType.normalize(json['bodyType']),
      body: json['body'],
      protoMethod: json['protoMethod'] as String? ?? '',
      module: json['module'] as int?,
      action: json['action'] as int?,
    );
  }

  Map<String, dynamic> toJson() => {
        'method': method.toUpperCase(),
        'url': url,
        if (headers.isNotEmpty) 'headers': headers,
        if (query.isNotEmpty) 'query': query,
        if (bodyType != ApiBodyType.none) 'bodyType': bodyType,
        if (bodyType != ApiBodyType.none && body != null) 'body': body,
        if (protoMethod.isNotEmpty) 'protoMethod': protoMethod,
        if (module != null) 'module': module,
        if (action != null) 'action': action,
      };
}

class ApiSearchConfig {
  ApiRequestConfig request;
  String listPath;
  String namePath;
  String sourcePath;

  /// Detail page URL built by replacing `@source`; empty keeps the raw value.
  final String sourceTemplate;

  ApiSearchConfig({
    ApiRequestConfig? request,
    this.listPath = r'$.data[*]',
    this.namePath = r'$.name',
    this.sourcePath = r'$.url',
    String sourceTemplate = '',
  })  : request = request ?? ApiRequestConfig(),
        sourceTemplate = sourceTemplate.trim();

  factory ApiSearchConfig.fromJson(Map<String, dynamic> json) {
    return ApiSearchConfig(
      request: ApiRequestConfig.fromJson(_asStringMap(json['request'])),
      listPath: json['listPath'] as String? ?? r'$.data[*]',
      namePath: json['namePath'] as String? ?? r'$.name',
      sourcePath: json['sourcePath'] as String? ?? r'$.url',
      sourceTemplate: json['sourceTemplate'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'request': request.toJson(),
        'listPath': listPath,
        'namePath': namePath,
        'sourcePath': sourcePath,
        if (sourceTemplate.isNotEmpty) 'sourceTemplate': sourceTemplate,
      };
}

class ApiEpisodePageConfig {
  /// Template for the final playback page URL.
  String url;

  /// Query parameters rendered with response and episode index variables.
  Map<String, dynamic> query;

  ApiEpisodePageConfig({
    this.url = '',
    Map<String, dynamic>? query,
  }) : query = query ?? <String, dynamic>{};

  factory ApiEpisodePageConfig.fromJson(Map<String, dynamic> json) {
    return ApiEpisodePageConfig(
      url: json['url'] as String? ?? '',
      query: _asStringMap(json['query']),
    );
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'query': query,
      };
}

/// Turns the episode page URL into a media URL by calling an API.
///
/// Rules that serve a player page are resolved in a webview. Sites that hand
/// out a signed media URL through an authenticated endpoint cannot be handled
/// that way, because the webview has no credentials. Such rules declare this
/// block instead: the episode URL is requested as an API call and the media
/// URL is read out of the JSON response.
class ApiPlayConfig {
  static const String defaultUrlPath = r'$.data.url';

  /// Request used to fetch the media URL. An empty [ApiRequestConfig.url]
  /// means the episode page URL itself is the endpoint.
  ApiRequestConfig request;

  /// JSONPath of the media URL inside the response.
  String urlPath;

  /// Typed values extracted from each episode and road for [request].
  Map<String, String> variables;

  ApiPlayConfig({
    ApiRequestConfig? request,
    this.urlPath = defaultUrlPath,
    Map<String, String>? variables,
  }) : request = request ?? ApiRequestConfig(),
       variables = variables ?? <String, String>{};

  factory ApiPlayConfig.fromJson(Map<String, dynamic> json) {
    return ApiPlayConfig(
      request: ApiRequestConfig.fromJson(_asStringMap(json['request'])),
      urlPath: json['urlPath'] as String? ?? defaultUrlPath,
      variables: _asStringMap(json['variables']).map(
        (key, value) => MapEntry(key, value.toString()),
      ),
    );
  }

  Map<String, dynamic> toJson() => {
        'request': request.toJson(),
        'urlPath': urlPath,
        if (variables.isNotEmpty) 'variables': variables,
      };
}

class ApiChapterConfig {
  ApiRequestConfig request;
  String format;

  // Nested JSON response mapping.
  String roadsPath;
  String roadNamePath;
  String episodesPath;
  String episodeNamePath;

  /// JSONPath for a playback entry URL (page URL or direct media URL).
  /// May be empty when [episodePage] constructs the final playback page URL.
  String episodeUrlPath;

  // Delimited string response mapping.
  String roadNamesPath;
  String roadEpisodesPath;
  String roadSeparator;
  String episodeSeparator;
  String fieldSeparator;

  /// Named JSONPath captures over the chapter response, exposed as template
  /// variables to [episodePage].
  Map<String, String> variables;

  /// Optional final playback page template used instead of a response URL.
  ApiEpisodePageConfig? episodePage;

  /// Optional API call that turns the episode URL into a media URL. When set,
  /// playback skips the webview and requests the endpoint directly.
  ApiPlayConfig? play;

  ApiChapterConfig({
    ApiRequestConfig? request,
    this.format = ApiChapterFormat.nested,
    this.roadsPath = r'$.data.roads[*]',
    this.roadNamePath = r'$.name',
    this.episodesPath = r'$.episodes[*]',
    this.episodeNamePath = r'$.name',
    this.episodeUrlPath = r'$.url',
    this.roadNamesPath = '',
    this.roadEpisodesPath = '',
    this.roadSeparator = r'$$$',
    this.episodeSeparator = '#',
    this.fieldSeparator = r'$',
    Map<String, String>? variables,
    this.episodePage,
    this.play,
  })  : request = request ?? ApiRequestConfig(),
        variables = variables ?? <String, String>{};

  factory ApiChapterConfig.fromJson(Map<String, dynamic> json) {
    final rawVariables = _asStringMap(json['variables']);
    final play = json['play'];
    final playConfig = play is Map
        ? ApiPlayConfig.fromJson(_asStringMap(play))
        : null;
    if (playConfig != null && playConfig.variables.isEmpty) {
      playConfig.variables = _asStringMap(json['playVariables']).map(
        (key, value) => MapEntry(key, value.toString()),
      );
    }
    return ApiChapterConfig(
      request: ApiRequestConfig.fromJson(_asStringMap(json['request'])),
      format: ApiChapterFormat.normalize(json['format']),
      roadsPath: json['roadsPath'] as String? ?? r'$.data.roads[*]',
      roadNamePath: json['roadNamePath'] as String? ?? r'$.name',
      episodesPath: json['episodesPath'] as String? ?? r'$.episodes[*]',
      episodeNamePath: json['episodeNamePath'] as String? ?? r'$.name',
      episodeUrlPath: json['episodeUrlPath'] as String? ?? r'$.url',
      roadNamesPath: json['roadNamesPath'] as String? ?? '',
      roadEpisodesPath: json['roadEpisodesPath'] as String? ?? '',
      roadSeparator: json['roadSeparator'] as String? ?? r'$$$',
      episodeSeparator: json['episodeSeparator'] as String? ?? '#',
      fieldSeparator: json['fieldSeparator'] as String? ?? r'$',
      variables: rawVariables.map(
        (key, value) => MapEntry(key, value.toString()),
      ),
      episodePage: json['episodePage'] is Map
          ? ApiEpisodePageConfig.fromJson(_asStringMap(json['episodePage']))
          : null,
      play: playConfig,
    );
  }

  /// Whether any nested-format field deviates from its default. Persisting
  /// re-serializes every plugin, so a customized inactive side must survive
  /// even while [format] points at the other one.
  bool get _hasNestedConfig =>
      roadsPath != r'$.data.roads[*]' ||
      roadNamePath != r'$.name' ||
      episodesPath != r'$.episodes[*]' ||
      episodeNamePath != r'$.name' ||
      episodeUrlPath != r'$.url';

  bool get _hasDelimitedConfig =>
      roadNamesPath.isNotEmpty || roadEpisodesPath.isNotEmpty;

  /// Serializes the active [format]'s fields, plus the inactive format's
  /// fields when they carry non-default configuration.
  Map<String, dynamic> toJson() => {
        'request': request.toJson(),
        'format': format,
        if (format == ApiChapterFormat.nested || _hasNestedConfig) ...{
          'roadsPath': roadsPath,
          'roadNamePath': roadNamePath,
          'episodesPath': episodesPath,
          'episodeNamePath': episodeNamePath,
          'episodeUrlPath': episodeUrlPath,
        },
        if (format == ApiChapterFormat.delimited || _hasDelimitedConfig) ...{
          'roadNamesPath': roadNamesPath,
          'roadEpisodesPath': roadEpisodesPath,
          'roadSeparator': roadSeparator,
          'episodeSeparator': episodeSeparator,
          'fieldSeparator': fieldSeparator,
        },
        if (variables.isNotEmpty) 'variables': variables,
        if (episodePage != null) 'episodePage': episodePage!.toJson(),
        if (play != null) 'play': play!.toJson(),
      };
}

Map<String, dynamic> _asStringMap(Object? value) {
  if (value is! Map) return <String, dynamic>{};
  return value.map((key, value) => MapEntry(key.toString(), value));
}
