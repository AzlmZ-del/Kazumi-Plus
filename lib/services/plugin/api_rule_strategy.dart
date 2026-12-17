import 'dart:convert';

import 'package:json_path/json_path.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/services/plugin/reverse_prefix.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';
import 'package:kazumi/utils/episode_url.dart';

class ApiRuleFormatException implements Exception {
  const ApiRuleFormatException(this.message);

  final String message;

  @override
  String toString() => 'ApiRuleFormatException: $message';
}

class RestrictedJsonPath {
  const RestrictedJsonPath._();

  static void validate(String expression) {
    if (expression.isEmpty || !expression.startsWith(r'$')) {
      throw ApiRuleFormatException('JSONPath 必须以 \$ 开头: $expression');
    }
    var index = 1;
    while (index < expression.length) {
      final char = expression[index];
      if (char == '.') {
        index++;
        final start = index;
        while (index < expression.length &&
            RegExp(r'[A-Za-z0-9_$-]').hasMatch(expression[index])) {
          index++;
        }
        if (index == start) {
          throw ApiRuleFormatException('不支持的 JSONPath: $expression');
        }
        continue;
      }
      if (char == '[') {
        final end = _findBracketEnd(expression, index);
        final content = expression.substring(index + 1, end).trim();
        final isIndex = RegExp(r'^\d+$').hasMatch(content);
        final isWildcard = content == '*';
        final isQuoted =
            content.length >= 2 &&
            ((content.startsWith("'") && content.endsWith("'")) ||
                (content.startsWith('"') && content.endsWith('"')));
        if (!isIndex && !isWildcard && !isQuoted) {
          throw ApiRuleFormatException('不支持的 JSONPath 片段: [$content]');
        }
        index = end + 1;
        continue;
      }
      throw ApiRuleFormatException('不支持的 JSONPath: $expression');
    }
  }

  static int _findBracketEnd(String expression, int start) {
    String? quote;
    var escaped = false;
    for (var i = start + 1; i < expression.length; i++) {
      final char = expression[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (char == '\\') {
        escaped = true;
        continue;
      }
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == "'" || char == '"') {
        quote = char;
        continue;
      }
      if (char == ']') return i;
    }
    throw ApiRuleFormatException('JSONPath 缺少 ]: $expression');
  }

  static List<Object?> read(dynamic document, String expression) {
    validate(expression);
    try {
      return JsonPath(expression).readValues(document).toList();
    } catch (error) {
      throw ApiRuleFormatException('JSONPath 解析失败 $expression: $error');
    }
  }

  static Object? readFirst(dynamic document, String expression) {
    final values = read(document, expression);
    return values.isEmpty ? null : values.first;
  }
}

/// Executes API request templates and parses supported JSON response shapes.
class ApiRuleStrategy {
  const ApiRuleStrategy();

  /// Internal sentinel for a gRPC header's `@token`; the engine replaces it
  /// from the rule's local credential store immediately before sending.
  static const String grpcTokenPlaceholder = '\uE000kazumi-grpc-token\uE000';

  dynamic decodeResponse(String raw) {
    try {
      return jsonDecode(raw);
    } on FormatException catch (error) {
      throw ApiRuleFormatException('API 响应不是有效 JSON: ${error.message}');
    }
  }

  PreparedRuleRequest prepareRequest(
    ApiRequestConfig config,
    Map<String, Object?> variables,
  ) {
    if (config.bodyType == ApiBodyType.protobufHttp) {
      return _prepareProtobufHttpRequest(config, variables);
    }
    if (config.bodyType == ApiBodyType.protobuf) {
      return _prepareGrpcRequest(config, variables);
    }
    final method = config.method.toUpperCase();
    if (method != 'GET' && method != 'POST') {
      throw ApiRuleFormatException('仅支持 GET/POST，当前为 $method');
    }
    if (config.url.trim().isEmpty) {
      throw const ApiRuleFormatException('API 请求 URL 不能为空');
    }
    final url = _renderTemplate(config.url.trim(), variables, encode: true);
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw ApiRuleFormatException('API 请求 URL 无效: $url');
    }
    final hasBody = method == 'POST' && config.bodyType != ApiBodyType.none;
    return PreparedRuleRequest(
      method: method,
      url: url,
      headers: _renderMap(config.headers, variables),
      query: _renderMap(config.query, variables),
      bodyType: config.bodyType,
      body: hasBody ? _renderValue(config.body, variables) : null,
      includeCookies: true,
    );
  }

  PreparedRuleRequest _prepareProtobufHttpRequest(
    ApiRequestConfig config,
    Map<String, Object?> variables,
  ) {
    final uri = Uri.tryParse(config.url);
    if (config.method.toUpperCase() != 'POST' ||
        uri == null ||
        !const ['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        config.url.contains(RegExp(r'\s')) ||
        config.query.isNotEmpty) {
      throw const ApiRuleFormatException(
        'protobuf HTTP 请求须为无查询参数的 HTTP(S) POST',
      );
    }
    if (config.protoMethod.isEmpty ||
        config.module == null ||
        config.action == null ||
        config.module! < 0 ||
        config.action! < 0 ||
        config.body is! Map) {
      throw const ApiRuleFormatException('protobuf HTTP 请求缺少描述符方法、模块、动作或字段对象');
    }
    return PreparedRuleRequest(
      method: 'POST',
      url: config.url,
      headers: _renderMap(config.headers, variables),
      bodyType: ApiBodyType.protobufHttp,
      body: _renderValue(config.body, variables),
      protoMethod: config.protoMethod,
      module: config.module,
      action: config.action,
      followRedirects: false,
    );
  }

  /// Prepares a generic unary gRPC call. Other rules continue to use HTTP.
  PreparedRuleRequest _prepareGrpcRequest(
    ApiRequestConfig config,
    Map<String, Object?> variables,
  ) {
    if (config.method.toUpperCase() != 'POST') {
      throw const ApiRuleFormatException('gRPC 请求必须使用 POST');
    }
    final rawUrl = config.url.trim();
    final uri = Uri.tryParse(rawUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        rawUrl.contains(RegExp(r'\s'))) {
      throw const ApiRuleFormatException('gRPC 上游 URL 须为无查询参数的 HTTPS 地址');
    }
    if (!RegExp(r'^/[A-Za-z_][\w.]*/[A-Za-z_]\w*$').hasMatch(uri.path)) {
      throw const ApiRuleFormatException('gRPC URL 路径须为 /服务/方法');
    }
    if (config.query.isNotEmpty) {
      throw const ApiRuleFormatException('gRPC 请求不支持独立 query 映射');
    }
    if (config.body != null && config.body is! Map) {
      throw const ApiRuleFormatException('gRPC 请求体必须是命名字段对象');
    }
    final rendered = _renderMap(config.headers, <String, Object?>{
      ...variables,
      'token': grpcTokenPlaceholder,
    });
    final headers = <String, dynamic>{
      for (final e in rendered.entries) e.key.toLowerCase(): e.value,
    };
    if (config.headers.keys.any((key) {
      final lower = key.toLowerCase();
      return lower.startsWith(':') ||
          const {
            'content-type',
            'te',
            'host',
            'connection',
            'upgrade',
            'accept-encoding',
          }.contains(lower);
    })) {
      throw const ApiRuleFormatException('gRPC 请求头不能覆盖协议保留头');
    }
    final body = config.body == null
        ? <String, Object?>{}
        : Map<String, Object?>.from(
            _renderValue(config.body, variables) as Map,
          );
    return PreparedRuleRequest(
      method: 'POST',
      url: rawUrl,
      headers: headers,
      query: const {},
      bodyType: ApiBodyType.protobuf,
      body: body,
      includeCookies: false,
      followRedirects: false,
    );
  }

  /// Validates all JSONPath expressions in a search rule. Also used by the
  /// plugin editor to reject invalid rules before saving.
  void validateSearchConfig(ApiSearchConfig config) {
    RestrictedJsonPath.validate(config.listPath);
    RestrictedJsonPath.validate(config.namePath);
    RestrictedJsonPath.validate(config.sourcePath);
    final template = config.sourceTemplate;
    if (template.isNotEmpty && !template.contains('@source')) {
      throw const ApiRuleFormatException('详情页地址模板必须引用 @source');
    }
  }

  RuleSearchParseResult parseSearch(String raw, ApiSearchConfig config) {
    validateSearchConfig(config);
    final document = decodeApiDocument(raw);
    final nodes = RestrictedJsonPath.read(document, config.listPath);
    final template = config.sourceTemplate;
    final results = <SearchItem>[];
    final fragments = <String>[];
    final diagnostics = <String>[];
    for (var index = 0; index < nodes.length; index++) {
      final node = nodes[index];
      try {
        final name = _stringValue(
          RestrictedJsonPath.readFirst(node, config.namePath),
        );
        final source = _stringValue(
          RestrictedJsonPath.readFirst(node, config.sourcePath),
        );
        if (name.isEmpty || source.isEmpty) {
          diagnostics.add('搜索节点 $index 缺少名称或来源，已跳过');
          continue;
        }
        // Plain replacement so @source may follow a letter (`/GV@source`).
        final src = template.isEmpty
            ? source
            : template.replaceAll('@source', Uri.encodeComponent(source));
        results.add(SearchItem(name: name, src: src));
        fragments.add(jsonEncode(node));
      } on ApiRuleFormatException {
        rethrow;
      } catch (error) {
        diagnostics.add('搜索节点 $index 解析失败: $error');
      }
    }
    return RuleSearchParseResult(
      items: results,
      matchedFragments: fragments,
      diagnostics: diagnostics,
    );
  }

  RuleChapterParseResult parseChapters(
    String raw,
    ApiChapterConfig config, {
    required String source,
    required String baseUrl,
    bool preserveRawResources = false,
  }) {
    validateChapterConfig(config);
    final document = decodeApiDocument(raw);
    final rootVariables = <String, Object?>{'source': source};
    for (final entry in config.variables.entries) {
      final value = RestrictedJsonPath.readFirst(document, entry.value);
      if (value == null) {
        throw ApiRuleFormatException(
          '章节响应变量 ${entry.key} 未匹配到值: ${entry.value}',
        );
      }
      rootVariables[entry.key] = value;
    }
    final diagnostics = <String>[];
    if (config.playVariables.isNotEmpty &&
        config.format == ApiChapterFormat.delimited) {
      throw const ApiRuleFormatException('playVariables 需要嵌套 JSON 原始选集节点');
    }
    final roads = config.format == ApiChapterFormat.delimited
        ? _parseDelimited(
            document,
            config,
            rootVariables,
            baseUrl,
            diagnostics,
            preserveRawResources: preserveRawResources,
          )
        : _parseNested(
            document,
            config,
            rootVariables,
            baseUrl,
            diagnostics,
            preserveRawResources: preserveRawResources,
          );
    return RuleChapterParseResult(roads: roads, diagnostics: diagnostics);
  }

  List<Road> _parseNested(
    dynamic document,
    ApiChapterConfig config,
    Map<String, Object?> rootVariables,
    String baseUrl,
    List<String> diagnostics, {
    bool preserveRawResources = false,
  }) {
    // Only the episode list honours the reverse prefix; road lists and road
    // names pair by index, so the marker is stripped there and reported.
    final episodesSelector = splitReversePrefix(config.episodesPath);
    final roadsSelector = splitReversePrefix(config.roadsPath);
    if (roadsSelector.reverse) {
      diagnostics.add('$reversePrefixLabel 只对剧集列表生效，播放线路列表已忽略');
    }
    final roadNameSelector = splitReversePrefix(config.roadNamePath);
    if (roadNameSelector.reverse) {
      diagnostics.add('$reversePrefixLabel 只对剧集列表生效，线路名称列表已忽略');
    }
    final hasRoads = roadsSelector.expression.trim().isNotEmpty;
    final roadNodes = hasRoads
        ? RestrictedJsonPath.read(document, roadsSelector.expression)
        : <Object?>[document];
    final roads = <Road>[];
    for (var roadIndex = 0; roadIndex < roadNodes.length; roadIndex++) {
      final roadNode = roadNodes[roadIndex];
      try {
        final roadName =
            hasRoads && roadNameSelector.expression.trim().isNotEmpty
            ? _stringValue(
                RestrictedJsonPath.readFirst(
                  roadNode,
                  roadNameSelector.expression,
                ),
              )
            : '';
        final episodeNodes = RestrictedJsonPath.read(
          roadNode,
          episodesSelector.expression,
        );
        final urls = <String>[];
        final names = <String>[];
        final episodeVariables = <Map<String, Object?>>[];
        for (
          var episodeIndex = 0;
          episodeIndex < episodeNodes.length;
          episodeIndex++
        ) {
          try {
            final episodeNode = episodeNodes[episodeIndex];
            final episodeName = _stringValue(
              RestrictedJsonPath.readFirst(episodeNode, config.episodeNamePath),
            );
            final rawUrl = config.episodeUrlPath.trim().isEmpty
                ? ''
                : _stringValue(
                    RestrictedJsonPath.readFirst(
                      episodeNode,
                      config.episodeUrlPath,
                    ),
                  );
            final pageUrl = _resolveEpisodeUrl(
              config,
              rootVariables,
              rawUrl: rawUrl,
              roadIndex: roadIndex,
              episodeIndex: episodeIndex,
              baseUrl: baseUrl,
              preserveResource: preserveRawResources,
            );
            if (pageUrl.isEmpty) {
              diagnostics.add('线路 $roadIndex 的剧集节点 $episodeIndex 缺少 URL，已跳过');
              continue;
            }
            urls.add(pageUrl);
            names.add(episodeName);
            episodeVariables.add(
              config.play == null
                  ? const <String, Object?>{}
                  : _readPlayVariables(episodeNode, roadNode, config),
            );
          } on ApiRuleFormatException {
            rethrow;
          } catch (error) {
            diagnostics.add('线路 $roadIndex 的剧集节点 $episodeIndex 解析失败: $error');
          }
        }
        if (urls.isEmpty) {
          diagnostics.add('线路节点 $roadIndex 没有有效剧集，已跳过');
          continue;
        }
        final orderedUrls = episodesSelector.reverse
            ? urls.reversed.toList()
            : urls;
        final orderedNames = episodesSelector.reverse
            ? names.reversed.toList()
            : names;
        final orderedPlayVariables = episodesSelector.reverse
            ? episodeVariables.reversed.toList()
            : episodeVariables;
        roads.add(
          Road(
            name: roadName.isEmpty ? '播放线路${roads.length + 1}' : roadName,
            data: orderedUrls,
            identifier: [
              for (var i = 0; i < orderedNames.length; i++)
                orderedNames[i].isEmpty ? '第${i + 1}集' : orderedNames[i],
            ],
            episodeVariables: orderedPlayVariables,
          ),
        );
      } on ApiRuleFormatException {
        rethrow;
      } catch (error) {
        diagnostics.add('线路节点 $roadIndex 解析失败: $error');
      }
    }
    return roads;
  }

  List<Road> _parseDelimited(
    dynamic document,
    ApiChapterConfig config,
    Map<String, Object?> rootVariables,
    String baseUrl,
    List<String> diagnostics, {
    bool preserveRawResources = false,
  }) {
    final episodesSelector = splitReversePrefix(config.roadEpisodesPath);
    final roadNamesSelector = splitReversePrefix(config.roadNamesPath);
    if (roadNamesSelector.reverse) {
      diagnostics.add('$reversePrefixLabel 只对剧集列表生效，线路名称列表已忽略');
    }
    final namesValue = _stringValue(
      RestrictedJsonPath.readFirst(document, roadNamesSelector.expression),
    );
    final episodesValue = _stringValue(
      RestrictedJsonPath.readFirst(document, episodesSelector.expression),
    );
    if (episodesValue.isEmpty) return <Road>[];
    final roadNames = namesValue.split(config.roadSeparator);
    final roadGroups = episodesValue.split(config.roadSeparator);
    final roads = <Road>[];
    for (var roadIndex = 0; roadIndex < roadGroups.length; roadIndex++) {
      final urls = <String>[];
      final names = <String>[];
      final entries = roadGroups[roadIndex].split(config.episodeSeparator);
      for (
        var episodeIndex = 0;
        episodeIndex < entries.length;
        episodeIndex++
      ) {
        final entry = entries[episodeIndex].trim();
        if (entry.isEmpty) continue;
        final separatorIndex = entry.indexOf(config.fieldSeparator);
        if (separatorIndex < 0) {
          diagnostics.add('线路 $roadIndex 的剧集条目 $episodeIndex 缺少字段分隔符，已跳过');
          continue;
        }
        final name = entry.substring(0, separatorIndex).trim();
        final rawUrl = entry
            .substring(separatorIndex + config.fieldSeparator.length)
            .trim();
        try {
          final pageUrl = _resolveEpisodeUrl(
            config,
            rootVariables,
            rawUrl: rawUrl,
            roadIndex: roadIndex,
            episodeIndex: episodeIndex,
            baseUrl: baseUrl,
            preserveResource: preserveRawResources,
          );
          if (pageUrl.isEmpty) {
            diagnostics.add('线路 $roadIndex 的剧集条目 $episodeIndex 缺少 URL，已跳过');
            continue;
          }
          urls.add(pageUrl);
          names.add(name);
        } on ApiRuleFormatException {
          rethrow;
        } catch (error) {
          diagnostics.add('线路 $roadIndex 的剧集条目 $episodeIndex 解析失败: $error');
        }
      }
      if (urls.isEmpty) {
        diagnostics.add('线路 $roadIndex 没有有效剧集，已跳过');
        continue;
      }
      final configuredName = roadIndex < roadNames.length
          ? roadNames[roadIndex].trim()
          : '';
      final orderedUrls = episodesSelector.reverse
          ? urls.reversed.toList()
          : urls;
      final orderedNames = episodesSelector.reverse
          ? names.reversed.toList()
          : names;
      roads.add(
        Road(
          name: configuredName.isEmpty
              ? '播放线路${roads.length + 1}'
              : configuredName,
          data: orderedUrls,
          identifier: [
            for (var i = 0; i < orderedNames.length; i++)
              orderedNames[i].isEmpty ? '第${i + 1}集' : orderedNames[i],
          ],
        ),
      );
    }
    return roads;
  }

  Map<String, Object?> _readPlayVariables(
    Object? episode,
    Object? road,
    ApiChapterConfig config,
  ) {
    if (config.playVariables.isEmpty) return const <String, Object?>{};
    final scope = <String, Object?>{'episode': episode, 'road': road};
    final values = <String, Object?>{};
    for (final entry in config.playVariables.entries) {
      final matches = RestrictedJsonPath.read(scope, entry.value);
      if (matches.isEmpty) {
        throw ApiRuleFormatException(
          '播放请求变量 ${entry.key} 未匹配到值: ${entry.value}',
        );
      }
      final value = matches.first;
      if (value == null || value is Map || value is List) {
        throw ApiRuleFormatException(
          '播放请求变量 ${entry.key} 必须是非空 JSON 标量值: ${entry.value}',
        );
      }
      values[entry.key] = value;
    }
    return values;
  }

  String _resolveEpisodeUrl(
    ApiChapterConfig config,
    Map<String, Object?> rootVariables, {
    required String rawUrl,
    required int roadIndex,
    required int episodeIndex,
    required String baseUrl,
    bool preserveResource = false,
  }) {
    final page = config.episodePage;
    if (preserveResource &&
        (page == null || page.url.trim() == '@episodeUrl')) {
      return rawUrl.trim();
    }
    if (page == null) return normalizeEpisodeUrl(baseUrl, rawUrl);
    if (page.url.trim().isEmpty) {
      throw const ApiRuleFormatException('播放页地址模板不能为空');
    }
    // The template language has no arithmetic, so both 0-based and 1-based
    // indices must be provided; @episodeUrl carries the raw value extracted
    // by episodeUrlPath and has no substitute.
    final variables = <String, Object?>{
      ...rootVariables,
      'episodeUrl': rawUrl,
      'roadIndex': roadIndex,
      'roadNumber': roadIndex + 1,
      'episodeIndex': episodeIndex,
      'episodeNumber': episodeIndex + 1,
    };
    final path = _renderTemplate(page.url, variables, encode: true);
    final uri = Uri.tryParse(path);
    if (uri == null) {
      throw ApiRuleFormatException('剧集页面 URL 无效: $path');
    }
    final renderedQuery = _renderMap(
      page.query,
      variables,
    ).map((key, value) => MapEntry(key, value.toString()));
    final mergedQuery = <String, String>{
      ...uri.queryParameters,
      ...renderedQuery,
    };
    return normalizeEpisodeUrl(
      baseUrl,
      uri.replace(queryParameters: mergedQuery).toString(),
    );
  }

  /// Builds the request that turns an episode URL into a media URL.
  ///
  /// An empty template means the episode URL already is the endpoint, which is
  /// the common case: the chapter rule's `episodePage` template produced it.
  PreparedRuleRequest preparePlayRequest(
    ApiPlayConfig config,
    String episodeUrl, {
    Map<String, Object?> playVariables = const <String, Object?>{},
  }) {
    final variables = <String, Object?>{
      ...playVariables,
      'episodeUrl': episodeUrl,
    };
    if (config.request.bodyType == ApiBodyType.protobufHttp) {
      return _prepareProtobufHttpRequest(config.request, variables);
    }
    if (config.request.bodyType == ApiBodyType.protobuf) {
      return _prepareGrpcRequest(config.request, variables);
    }
    final method = config.request.method.toUpperCase();
    if (method != 'GET' && method != 'POST') {
      throw ApiRuleFormatException('播放接口仅支持 GET/POST，当前为 $method');
    }
    final template = config.request.url.trim();
    final url = template.isEmpty
        ? episodeUrl
        : _renderTemplate(template, variables, encode: true);
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw ApiRuleFormatException('播放接口地址无效: $url');
    }
    final hasBody =
        method == 'POST' && config.request.bodyType != ApiBodyType.none;
    return PreparedRuleRequest(
      method: method,
      url: url,
      headers: _renderMap(config.request.headers, variables),
      query: _renderMap(config.request.query, variables),
      bodyType: config.request.bodyType,
      body: hasBody ? _renderValue(config.request.body, variables) : null,
      includeCookies: true,
    );
  }

  /// Reads the media URL out of a play API response.
  String parsePlayUrl(String raw, ApiPlayConfig config) {
    final document = decodeApiDocument(raw);
    final value = RestrictedJsonPath.readFirst(document, config.urlPath);
    final url = _stringValue(value);
    if (url.isEmpty) {
      throw ApiRuleFormatException('播放接口响应中没有播放地址: ${config.urlPath}');
    }
    return url;
  }

  dynamic decodeApiDocument(String raw) {
    try {
      return jsonDecode(raw);
    } on FormatException catch (error) {
      throw ApiRuleFormatException('API 响应不是有效 JSON: ${error.message}');
    }
  }

  /// Validates the JSONPath and method whitelist of a play API block.
  void validatePlayConfig(ApiPlayConfig config) {
    RestrictedJsonPath.validate(config.urlPath);
    final method = config.request.method.toUpperCase();
    if (method != 'GET' && method != 'POST') {
      throw ApiRuleFormatException('播放接口仅支持 GET/POST，当前为 $method');
    }
  }

  /// Validates the JSONPath expressions and format-specific invariants of a
  /// chapter rule. Also used by the plugin editor to reject invalid rules
  /// before saving.
  void validateChapterConfig(ApiChapterConfig config) {
    for (final path in config.variables.values) {
      RestrictedJsonPath.validate(path);
    }
    for (final entry in config.playVariables.entries) {
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(entry.key) ||
          entry.key == 'episodeUrl') {
        throw ApiRuleFormatException('无效的播放请求变量名: ${entry.key}');
      }
      RestrictedJsonPath.validate(entry.value);
    }
    if (config.playVariables.isNotEmpty &&
        config.format != ApiChapterFormat.nested) {
      throw const ApiRuleFormatException('playVariables 仅支持嵌套 JSON 章节格式');
    }
    final play = config.play;
    if (play != null) {
      validatePlayConfig(play);
    }
    if (config.format == ApiChapterFormat.delimited) {
      RestrictedJsonPath.validate(
        splitReversePrefix(config.roadNamesPath).expression,
      );
      RestrictedJsonPath.validate(
        splitReversePrefix(config.roadEpisodesPath).expression,
      );
      if (config.roadSeparator.isEmpty ||
          config.episodeSeparator.isEmpty ||
          config.fieldSeparator.isEmpty) {
        throw const ApiRuleFormatException('章节分隔符不能为空');
      }
      return;
    }

    final roadsPath = splitReversePrefix(config.roadsPath).expression.trim();
    if (roadsPath.isNotEmpty) {
      RestrictedJsonPath.validate(roadsPath);
    }
    final roadNamePath = splitReversePrefix(config.roadNamePath).expression;
    if (roadNamePath.trim().isNotEmpty) {
      RestrictedJsonPath.validate(roadNamePath);
    }
    RestrictedJsonPath.validate(
      splitReversePrefix(config.episodesPath).expression,
    );
    RestrictedJsonPath.validate(config.episodeNamePath);
    if (config.episodeUrlPath.trim().isNotEmpty) {
      RestrictedJsonPath.validate(config.episodeUrlPath);
    } else if (config.episodePage == null) {
      throw const ApiRuleFormatException('必须配置播放入口地址路径或播放页地址模板');
    }
    if (config.episodePage != null && config.episodePage!.url.trim().isEmpty) {
      throw const ApiRuleFormatException('播放页地址模板不能为空');
    }
  }

  Map<String, dynamic> _renderMap(
    Map<String, dynamic> input,
    Map<String, Object?> variables,
  ) {
    return input.map(
      (key, value) => MapEntry(
        _renderTemplate(key, variables),
        _renderValue(value, variables),
      ),
    );
  }

  dynamic _renderValue(dynamic value, Map<String, Object?> variables) {
    if (value is String) {
      final exact = RegExp(r'^@([A-Za-z_][A-Za-z0-9_]*)$').firstMatch(value);
      if (exact != null) {
        final name = exact.group(1)!;
        if (!variables.containsKey(name)) {
          throw ApiRuleFormatException('缺少模板变量 @$name');
        }
        return variables[name];
      }
      return _renderTemplate(value, variables);
    }
    if (value is List) {
      return value.map((item) => _renderValue(item, variables)).toList();
    }
    if (value is Map) {
      return value.map(
        (key, item) => MapEntry(key.toString(), _renderValue(item, variables)),
      );
    }
    return value;
  }

  String _renderTemplate(
    String template,
    Map<String, Object?> variables, {
    bool encode = false,
  }) {
    return template.replaceAllMapped(
      RegExp(r'(?<![A-Za-z0-9_])@([A-Za-z_][A-Za-z0-9_]*)'),
      (match) {
        final name = match.group(1)!;
        if (!variables.containsKey(name)) {
          throw ApiRuleFormatException('缺少模板变量 @$name');
        }
        final value = variables[name]?.toString() ?? '';
        return encode ? Uri.encodeComponent(value) : value;
      },
    );
  }

  String _stringValue(Object? value) {
    if (value == null) return '';
    return value is String ? value.trim() : value.toString();
  }
}
