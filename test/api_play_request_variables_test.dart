import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/services/plugin/api_rule_strategy.dart';

void main() {
  const strategy = ApiRuleStrategy();
  const detail = r'''
  {"streams":[
    {"key":40,"label":"Stream A","items":[
      {"key":203,"label":"Episode 1","isPremium":true,"media":{"numericKey":203787,"kind":"hls"}},
      {"key":214,"label":"Episode 2","isPremium":false,"media":{"numericKey":214897,"kind":"mp4"}}
    ]},
    {"key":10,"label":"Stream B","items":[{"key":203,"label":"Episode 1","isPremium":true,"media":{"numericKey":203787,"kind":"hls"}}]},
    {"key":20,"label":"Stream C","items":[{"key":203,"label":"Episode 1","isPremium":false,"media":{"numericKey":203787,"kind":"hls"}}]}
  ]}
  ''';

  ApiChapterConfig config() => ApiChapterConfig(
    request: ApiRequestConfig(url: 'https://service.example/catalog'),
    roadsPath: r'$.streams[*]',
    roadNamePath: r'$.label',
    episodesPath: r'$.items[*]',
    episodeNamePath: r'$.label',
    episodeUrlPath: r'$.key',
    episodePage: ApiEpisodePageConfig(
      url: 'https://service.example/title/@source/item/@episodeUrl',
    ),
    play: ApiPlayConfig(
      variables: {
        'contentKey': r'$.episode.media.numericKey',
        'streamKey': r'$.road.key',
        'mediaKind': r'$.episode.media.kind',
        'premium': r'$.episode.isPremium',
      },
      request: ApiRequestConfig(
        method: 'POST',
        url: 'https://service.example/resolve',
        bodyType: ApiBodyType.json,
        body: {
          'content': '@contentKey',
          'stream': '@streamKey',
          'media_kind': '@mediaKind',
          'premium': '@premium',
          'episode_url': '@episodeUrl',
        },
      ),
      urlPath: r'$.media.url',
    ),
  );

  test(
    'declared JSON scalars keep their types from episode and stream nodes',
    () {
      final roads = strategy
          .parseChapters(
            detail,
            config(),
            source: 'title-55',
            baseUrl: 'https://service.example',
          )
          .roads;
      expect(roads.map((road) => road.data.length), [2, 1, 1]);
      expect(
        roads[0].data.first,
        'https://service.example/title/title-55/item/203',
      );
      expect(roads.map((road) => road.episodeVariables.first['streamKey']), [
        40,
        10,
        20,
      ]);
      expect(roads[0].episodeVariables.map((vars) => vars['contentKey']), [
        203787,
        214897,
      ]);

      final first = strategy.preparePlayRequest(
        config().play!,
        roads[0].data.first,
        playVariables: roads[0].episodeVariables.first,
      );
      expect(first.method, 'POST');
      expect(first.bodyType, ApiBodyType.json);
      final body = first.body as Map<String, Object?>;
      expect(body['content'], isA<int>());
      expect(body['content'], 203787);
      expect(body['stream'], 40);
      expect(body['media_kind'], 'hls');
      expect(body['premium'], isTrue);
      expect(
        body['episode_url'],
        'https://service.example/title/title-55/item/203',
      );
      expect(
        jsonEncode(first.body),
        '{"content":203787,"stream":40,"media_kind":"hls","premium":true,"episode_url":"https://service.example/title/title-55/item/203"}',
      );

      final second = strategy.preparePlayRequest(
        config().play!,
        roads[0].data[1],
        playVariables: roads[0].episodeVariables[1],
      );
      expect((second.body as Map)['content'], 214897);
      expect((second.body as Map)['stream'], 40);
      expect(jsonEncode(second.body), contains('"content":214897'));

      final otherRoad = strategy.preparePlayRequest(
        config().play!,
        roads[2].data.first,
        playVariables: roads[2].episodeVariables.first,
      );
      expect((otherRoad.body as Map)['stream'], 20);
      expect((otherRoad.body as Map)['media_kind'], 'hls');
      expect((otherRoad.body as Map)['premium'], isFalse);
    },
  );

  test(
    'episodeUrl keeps its existing string behavior when typed variables are declared',
    () {
      final play = ApiPlayConfig(
        request: ApiRequestConfig(
          method: 'POST',
          url: 'https://api.example/play',
          bodyType: ApiBodyType.json,
          body: {'content': '@contentKey', 'episode_url': '@episodeUrl'},
        ),
      );
      final request = strategy.preparePlayRequest(
        play,
        'https://service.example/title/title-55/item/203',
        playVariables: {'contentKey': 203787},
      );
      expect((request.body as Map)['content'], isA<int>());
      expect(
        (request.body as Map)['episode_url'],
        'https://service.example/title/title-55/item/203',
      );
    },
  );

  test('disabled play API ignores retained play variables', () {
    final chapterConfig = config()..play = null;
    final roads = strategy
        .parseChapters(
          '{"streams":[{"key":40,"label":"Stream A","items":[{"key":203,"label":"Episode 1"}]}]}',
          chapterConfig,
          source: 'title-55',
          baseUrl: 'https://service.example',
        )
        .roads;
    expect(roads, hasLength(1));
    expect(roads.first.data, [
      'https://service.example/title/title-55/item/203',
    ]);
    expect(roads.first.episodeVariables, [<String, Object?>{}]);
  });

  test(
    'missing, nonscalar, reserved or undeclared variables fail explicitly',
    () {
      final missing = config()
        ..play!.variables = {'contentKey': r'$.episode.missing'};
      expect(
        () => strategy.parseChapters(
          detail,
          missing,
          source: 'title-55',
          baseUrl: 'https://service.example',
        ),
        throwsA(isA<ApiRuleFormatException>()),
      );
      final nonscalar = config()
        ..play!.variables = {'contentKey': r'$.episode'};
      expect(
        () => strategy.parseChapters(
          detail,
          nonscalar,
          source: 'title-55',
          baseUrl: 'https://service.example',
        ),
        throwsA(isA<ApiRuleFormatException>()),
      );
      expect(
        () => strategy.validateChapterConfig(
          config()..play!.variables = {'episodeUrl': r'$.episode.key'},
        ),
        throwsA(isA<ApiRuleFormatException>()),
      );
      expect(
        () => strategy.preparePlayRequest(config().play!, 'url'),
        throwsA(isA<ApiRuleFormatException>()),
      );
    },
  );

  test('legacy playVariables migrate into play.variables', () {
    final chapter = config().toJson();
    final play = chapter.remove('play') as Map<String, dynamic>;
    chapter['play'] = {
      ...play,
      'variables': <String, String>{},
    };
    chapter['playVariables'] = {
      'contentKey': r'$.episode.media.numericKey',
    };
    final restored = ApiChapterConfig.fromJson(chapter);
    final serialized = restored.toJson();

    expect(restored.play!.variables, {
      'contentKey': r'$.episode.media.numericKey',
    });
    expect(serialized.containsKey('playVariables'), isFalse);
    expect(
      (serialized['play'] as Map<String, dynamic>)['variables'],
      {'contentKey': r'$.episode.media.numericKey'},
    );
  });

  test('play variables and typed body survive plugin serialization', () {
    final input = {
      'api': '9',
      'name': 'fixture',
      'version': '1',
      'searchMode': 'api',
      'chapterMode': 'api',
      'searchApiConfig': {
        'request': {
          'method': 'POST',
          'url': 'https://api.example/search',
          'bodyType': 'json',
          'body': {'kw': '@keyword'},
        },
      },
      'chapterApiConfig': config().toJson(),
    };
    final restored = Plugin.fromJson(Plugin.fromJson(input).toJson());
    expect(restored.chapterApiConfig.play!.variables, {
      'contentKey': r'$.episode.media.numericKey',
      'streamKey': r'$.road.key',
      'mediaKind': r'$.episode.media.kind',
      'premium': r'$.episode.isPremium',
    });
    expect(restored.chapterApiConfig.play!.request.body, {
      'content': '@contentKey',
      'stream': '@streamKey',
      'media_kind': '@mediaKind',
      'premium': '@premium',
      'episode_url': '@episodeUrl',
    });
  });
}
