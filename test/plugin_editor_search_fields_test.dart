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

ApiPlayConfig _playConfig() => ApiPlayConfig(
      request: ApiRequestConfig(
        method: 'POST',
        url: 'https://www.huazidm.com/api/play/resolve',
        bodyType: ApiBodyType.json,
        body: <String, dynamic>{'url': '@episodeUrl'},
      ),
      urlPath: r'$.playUrl',
    );

Future<void> _pump(
  WidgetTester tester, {
  String section = '搜索',
  ApiPlayConfig? play,
  ApiEpisodePageConfig? episodePage,
  ApiAuthConfig? auth,
  PluginsController? controller,
}) async {
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: PluginEditorPage(
        plugin: _plugin(play: play, episodePage: episodePage)..auth = auth,
        controller: controller ?? PluginsController(),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.text(section));
  await tester.pumpAndSettle();
}

Future<void> _enableSwitch(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(SwitchListTile));
  await tester.tap(find.byType(SwitchListTile));
  await tester.pumpAndSettle();
}

Future<Plugin> _saveRule(
  WidgetTester tester, {
  ApiPlayConfig? play,
  ApiAuthConfig? auth,
}) async {
  final controller = PluginsController();
  await tester.runAsync(() => controller.init());
  await _pump(
    tester,
    section: '选集',
    play: play,
    auth: auth,
    controller: controller,
  );

  // Real file writes need to finish outside the widget test's fake clock.
  await tester.runAsync(() async {
    await tester.tap(find.text('保存'));
    await tester.pump();
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  await tester.pump();
  return controller.pluginList.single;
}

Finder _field(String label) => find.byWidgetPredicate(
      (widget) => widget is EditorTextField && widget.label == label,
    );

EditorTextField _editorField(WidgetTester tester, String label) =>
    tester.widget<EditorTextField>(_field(label));

String _textOf(WidgetTester tester, String label) =>
    _editorField(tester, label).controller.text;

Finder _textFieldOf(String label) =>
    find.descendant(of: _field(label), matching: find.byType(TextField));

Finder _editableOf(String label) =>
    find.descendant(of: _field(label), matching: find.byType(EditableText));

TextStyle? _styleOf(WidgetTester tester, String label) =>
    tester.widget<TextField>(_textFieldOf(label)).style;

Finder _decorationOf(String label) => find
    .descendant(of: _field(label), matching: find.byType(InputDecorator))
    .first;

double _heightOf(WidgetTester tester, String label) =>
    tester.getSize(_decorationOf(label)).height;

/// Number of distinct visual rows the text actually occupies. A logical line
/// that soft-wraps would add an extra row.
int _visualRows(WidgetTester tester, String label) {
  final state = tester.state<EditableTextState>(_editableOf(label));
  final text = state.widget.controller.text;
  final boxes = state.renderEditable.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: text.length),
  );
  return boxes.map((box) => box.top.round()).toSet().length;
}

Future<void> _type(
  WidgetTester tester,
  String label,
  String text,
) async {
  _editorField(tester, label).controller.text = text;
  await tester.pumpAndSettle();
}

/// One logical line that is far wider than the phone.
const wideLine = '{"X-App-Name": "cyc_web", "X-Time-Zone": "Asia/Shanghai", '
    '"Accept": "application/json, text/plain, */*"}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform oldPaths;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('kazumi-editor-json-');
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

  testWidgets('a wide logical line does not soft-wrap', (tester) async {
    await _pump(tester);

    await _type(tester, '搜索请求头（JSON）', wideLine);
    expect(_visualRows(tester, '搜索请求头（JSON）'), 1);

    await _type(tester, '搜索请求头（JSON）', '{\n"a": "b",\n"c": "$wideLine"\n}');
    // Four logical lines, and none of them wrapped.
    expect(_visualRows(tester, '搜索请求头（JSON）'), 4);
  });

  testWidgets('wide content scrolls sideways instead of wrapping', (
    tester,
  ) async {
    await _pump(tester);
    await _type(tester, '搜索请求头（JSON）', wideLine);

    final scrollable = find.descendant(
      of: _field('搜索请求头（JSON）'),
      matching: find.byType(SingleChildScrollView),
    );
    // The field's own horizontal viewport, not the page's vertical one.
    final position = tester
        .state<ScrollableState>(
          find.descendant(
            of: scrollable.first,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.right,
            ),
          ),
        )
        .position;

    expect(position.axisDirection, AxisDirection.right);
    expect(position.maxScrollExtent, greaterThan(0));

    final decoration = _decorationOf('搜索请求头（JSON）');
    final frame = tester.getRect(decoration);
    expect(
      frame.width,
      closeTo(tester.getSize(_field('搜索请求头（JSON）')).width, 0.5),
    );
    await tester.tapAt(frame.topLeft + const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(tester.widget<InputDecorator>(decoration).isFocused, isTrue);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    final textBefore = tester.getTopLeft(_editableOf('搜索请求头（JSON）'));
    await tester.dragFrom(
      tester.getTopLeft(scrollable.first) + const Offset(200, 8),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    expect(tester.getRect(decoration), frame);
    expect(
      tester.getTopLeft(_editableOf('搜索请求头（JSON）')).dx,
      lessThan(textBefore.dx),
    );
    expect(_visualRows(tester, '搜索请求头（JSON）'), 1);

    await tester.tapAt(frame.topLeft + const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(tester.widget<InputDecorator>(decoration).isFocused, isTrue);
    expect(tester.getRect(decoration), frame);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('short content still fills the available width', (tester) async {
    await _pump(tester);

    await _type(tester, '搜索请求头（JSON）', '{}');

    expect(
      tester.getSize(_decorationOf('搜索请求头（JSON）')).width,
      closeTo(tester.getSize(_decorationOf('搜索请求地址（URL）')).width, 0.5),
    );
    expect(
      _heightOf(tester, '搜索请求头（JSON）'),
      closeTo(_heightOf(tester, '搜索请求地址（URL）'), 0.5),
    );
  });

  testWidgets('content taller than the cap stays bounded', (tester) async {
    await _pump(tester);

    await _type(tester, '搜索请求头（JSON）', '{}');
    final oneLine = _heightOf(tester, '搜索请求头（JSON）');

    await _type(tester, '搜索请求头（JSON）',
        '{\n${List.generate(8, (i) => '"k$i": $i').join(',\n')}\n}');
    final tenLines = _heightOf(tester, '搜索请求头（JSON）');

    await _type(tester, '搜索请求头（JSON）',
        '{\n${List.generate(40, (i) => '"k$i": $i').join(',\n')}\n}');
    final manyLines = _heightOf(tester, '搜索请求头（JSON）');

    expect(tenLines, greaterThan(oneLine));
    expect(manyLines, closeTo(tenLines, 0.5));
  });

  for (final label in ['搜索请求头（JSON）', '搜索查询参数（JSON）']) {
    testWidgets('$label keeps the plain inputs typeface', (tester) async {
      await _pump(tester);
      expect(_styleOf(tester, label), isNull);
    });
  }

  for (final label in [
    '选集请求头（JSON）',
    '选集查询参数（JSON）',
    '响应变量（JSON：变量名 → JSONPath）',
    '播放页查询参数（JSON）',
  ]) {
    testWidgets('$label does not soft-wrap', (tester) async {
      await _pump(tester, section: '选集');
      await _type(tester, label, wideLine);
      expect(_visualRows(tester, label), 1);
      expect(_styleOf(tester, label), isNull);
    });
  }

  for (final (name, section, labels) in const [
    ('play API', '选集', ['播放请求头（JSON）', '播放查询参数（JSON）']),
    ('login', '登录', ['登录请求头（JSON）', '登录查询参数（JSON）', '登录请求体（JSON）']),
  ]) {
    testWidgets('the $name JSON boxes do not soft-wrap', (tester) async {
      await _pump(tester, section: section);
      await _enableSwitch(tester);

      for (final label in labels) {
        await _type(tester, label, wideLine);
        expect(_visualRows(tester, label), 1);
        expect(_styleOf(tester, label), isNull);
      }
    });
  }

  testWidgets('a stored pretty-printed value shows every line', (tester) async {
    await _pump(tester);

    const stored = '{\n  "Cookie": "b1",\n  "X-App-Name": "cyc_web"\n}';
    await _type(tester, '搜索请求头（JSON）', stored);

    expect(_visualRows(tester, '搜索请求头（JSON）'), 4);
    expect(_textOf(tester, '搜索请求头（JSON）'), stored);
  });

  testWidgets('play page query box starts as an empty JSON object', (
    tester,
  ) async {
    await _pump(tester, section: '选集');

    expect(tester.takeException(), isNull);
    expect(_textOf(tester, '播放页查询参数（JSON）'), '{}');
  });

  testWidgets('play page query keeps the stored parameters', (tester) async {
    await _pump(
      tester,
      section: '选集',
      episodePage: ApiEpisodePageConfig(
        url: 'https://www.huazidm.com/#/anime/@source?from=@roadIndex',
        query: <String, dynamic>{'ep': '@episodeNumber'},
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
    await _pump(tester, section: '选集');

    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
    expect(_field('媒体地址路径（JSONPath）'), findsNothing);
  });

  testWidgets('an existing play block fills the new fields', (tester) async {
    await _pump(tester, section: '选集', play: _playConfig());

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
    await _pump(tester, section: '选集');
    await _enableSwitch(tester);

    expect(_field('播放接口地址（URL，可选）'), findsOneWidget);
    expect(_textOf(tester, '媒体地址路径（JSONPath）'), ApiPlayConfig.defaultUrlPath);
  });

  testWidgets('saving preserves the separator after Bearer', (tester) async {
    final saved = await _saveRule(
      tester,
      auth: ApiAuthConfig(
        login: ApiRequestConfig(method: 'POST', url: 'https://example.com/login'),
        tokenPrefix: 'Bearer ',
      ),
    );
    expect(saved.auth?.tokenPrefix, 'Bearer ');
  });

  testWidgets('saving without a play block keeps it absent', (tester) async {
    final saved = await _saveRule(tester);
    expect(saved.chapterApiConfig.play, isNull);
  });

  testWidgets('saving keeps the play block the editor loaded', (tester) async {
    final saved = await _saveRule(tester, play: _playConfig());
    final play = saved.chapterApiConfig.play;
    expect(play, isNotNull);
    expect(play!.request.method, 'POST');
    expect(play.request.url, 'https://www.huazidm.com/api/play/resolve');
    expect(play.request.body, <String, dynamic>{'url': '@episodeUrl'});
    expect(play.urlPath, r'$.playUrl');
  });
}
