import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/plugin_editor/editor_form_widgets.dart';
import 'package:kazumi/pages/plugin_editor/plugin_editor_page.dart';
import 'package:kazumi/plugins/anti_crawler_config.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

Plugin _plugin({ApiPlayConfig? play, ApiEpisodePageConfig? episodePage}) {
  return Plugin(
    api: '9',
    type: 'anime',
    name: 'huazidm',
    version: '1.0',
    muliSources: true,
    useWebview: true,
    useNativePlayer: true,
    usePost: false,
    useLegacyParser: false,
    adBlocker: false,
    directConnection: false,
    userAgent: '',
    baseUrl: 'https://www.huazidm.com',
    searchURL: '',
    searchList: '',
    searchName: '',
    searchResult: '',
    chapterRoads: '',
    chapterResult: '',
    referer: '',
    searchMode: RuleMode.api,
    chapterMode: RuleMode.api,
    searchApiConfig: ApiSearchConfig(
      request: ApiRequestConfig(url: 'https://www.huazidm.com/api/videos'),
      listPath: r'$.list[*]',
      namePath: r'$.vodName',
      sourcePath: r'$.vodId',
    ),
    chapterApiConfig: ApiChapterConfig(
      request:
          ApiRequestConfig(url: 'https://www.huazidm.com/api/videos/@source'),
      roadsPath: r'$.data.playSources[*]',
      roadNamePath: r'$.sourceName',
      episodesPath: r'$.episodes[*]',
      episodeNamePath: r'$.name',
      episodeUrlPath: r'$.url',
      episodePage: episodePage,
      play: play,
    ),
    antiCrawlerConfig: AntiCrawlerConfig.empty(),
  );
}

Future<void> _pump(
  WidgetTester tester,
  Plugin plugin, {
  PluginsController? controller,
}) async {
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: PluginEditorPage(
        plugin: plugin,
        controller: controller ?? PluginsController(),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.text('选集'));
  await tester.pumpAndSettle();
}

/// Reads the text of the editor field carrying [label].
String _textOf(WidgetTester tester, String label) {
  final field = tester.widget<EditorTextField>(
    find.byWidgetPredicate(
      (widget) => widget is EditorTextField && widget.label == label,
    ),
  );
  return field.controller.text;
}

bool _hasField(WidgetTester tester, String label) {
  return find
      .byWidgetPredicate(
        (widget) => widget is EditorTextField && widget.label == label,
      )
      .evaluate()
      .isNotEmpty;
}

/// Saving writes plugins.json through real file IO, which never completes
/// inside the fake-async zone a widget test runs in, so the write has to be
/// driven through [WidgetTester.runAsync].
Future<void> _saveAndWait(WidgetTester tester) async {
  await tester.runAsync(() async {
    await tester.tap(find.text('保存'));
    await tester.pump();
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform oldPaths;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('kazumi-editor-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    Hive.init(root.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  testWidgets('play page query box starts as an empty JSON object', (
    tester,
  ) async {
    await _pump(tester, _plugin());

    expect(tester.takeException(), isNull);
    expect(_textOf(tester, '播放页查询参数（JSON）'), '{}');
  });

  testWidgets('play page query keeps the stored parameters', (tester) async {
    await _pump(
      tester,
      _plugin(
        episodePage: ApiEpisodePageConfig(
          url: 'https://www.huazidm.com/#/anime/@source?from=@roadIndex',
          query: <String, dynamic>{'ep': '@episodeNumber'},
        ),
      ),
    );

    expect(
      _textOf(tester, '播放页查询参数（JSON）'),
      contains('"ep": "@episodeNumber"'),
    );
  });

  testWidgets('rules without a play block start with the switch off', (
    tester,
  ) async {
    await _pump(tester, _plugin());

    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
    expect(_hasField(tester, '媒体地址路径（JSONPath）'), isFalse);
  });

  testWidgets('an existing play block fills the new fields', (tester) async {
    await _pump(
      tester,
      _plugin(
        play: ApiPlayConfig(
          request: ApiRequestConfig(
            method: 'POST',
            url: 'https://www.huazidm.com/api/play/resolve',
            bodyType: ApiBodyType.json,
            body: <String, dynamic>{'url': '@episodeUrl'},
          ),
          urlPath: r'$.playUrl',
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue);
    expect(
      _textOf(tester, '播放接口地址（URL，可选）'),
      'https://www.huazidm.com/api/play/resolve',
    );
    expect(_textOf(tester, '媒体地址路径（JSONPath）'), r'$.playUrl');
    expect(_textOf(tester, '播放请求体（JSON）'), contains('@episodeUrl'));
  });

  testWidgets('enabling the switch exposes the play fields', (tester) async {
    await _pump(tester, _plugin());

    await tester.ensureVisible(find.byType(SwitchListTile));
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();

    expect(_hasField(tester, '播放接口地址（URL，可选）'), isTrue);
    expect(_textOf(tester, '媒体地址路径（JSONPath）'), ApiPlayConfig.defaultUrlPath);
  });

  testWidgets('saving without a play block keeps it absent', (tester) async {
    final controller = PluginsController();
    await tester.runAsync(() => controller.init());
    await _pump(tester, _plugin(), controller: controller);

    await _saveAndWait(tester);

    final saved = controller.pluginList.single;
    expect(saved.chapterApiConfig.play, isNull);
  });

  testWidgets('saving keeps the play block the editor loaded', (tester) async {
    final controller = PluginsController();
    await tester.runAsync(() => controller.init());
    await _pump(
      tester,
      _plugin(
        play: ApiPlayConfig(
          request: ApiRequestConfig(
            method: 'POST',
            url: 'https://www.huazidm.com/api/play/resolve',
            bodyType: ApiBodyType.json,
            body: <String, dynamic>{'url': '@episodeUrl'},
          ),
          urlPath: r'$.playUrl',
        ),
      ),
      controller: controller,
    );

    await _saveAndWait(tester);

    final play = controller.pluginList.single.chapterApiConfig.play;
    expect(play, isNotNull);
    expect(play!.request.method, 'POST');
    expect(play.request.url, 'https://www.huazidm.com/api/play/resolve');
    expect(play.request.body, <String, dynamic>{'url': '@episodeUrl'});
    expect(play.urlPath, r'$.playUrl');
  });
}
