import 'dart:convert';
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
import 'package:kazumi/services/plugin/plugin_credentials_store.dart';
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
      request: ApiRequestConfig(
        url: 'https://www.huazidm.com/api/videos/@source',
      ),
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

Plugin _protobufHttpPlugin() {
  final input = _plugin(play: _playConfig()).toJson();
  input['api'] = '10';
  input['protobufHttp'] = {
    'descriptor': 'CgA=',
    'handshakeUrl': 'https://example.com/handshake',
    'appVersion': 'test-version',
    'serverPublicKeys': ['public-pin-fixture'],
    'handshakeContext': 'fixture-handshake',
    'sessionContext': 'fixture-session',
    'requestContext': 'fixture-request',
    'responseContext': 'fixture-response',
  };
  final plugin = Plugin.fromJson(input);
  final requests = [
    plugin.searchApiConfig.request,
    plugin.chapterApiConfig.request,
    plugin.chapterApiConfig.play!.request,
  ];
  final bodies = <Map<String, dynamic>>[
    {'kw': '@keyword', 'page': 1},
    {'id': '@source', 'isSearch': true},
    {'apiId': 1, 'url': '@episodeUrl'},
  ];
  for (var i = 0; i < requests.length; i++) {
    requests[i]
      ..method = 'POST'
      ..bodyType = ApiBodyType.protobufHttp
      ..protoMethod = '/fixture.v1.Catalog/${['Search', 'Detail', 'Parse'][i]}'
      ..module = 17
      ..action = [29, 31, 37][i]
      ..body = bodies[i];
  }
  return plugin;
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
  Plugin? plugin,
}) async {
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: PluginEditorPage(
        plugin:
            plugin ??
            (_plugin(play: play, episodePage: episodePage)..auth = auth),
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
  final plugin = _plugin(play: play)..auth = auth;
  await _pump(tester, section: '选集', plugin: plugin, controller: controller);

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

Future<void> _type(WidgetTester tester, String label, String text) async {
  _editorField(tester, label).controller.text = text;
  await tester.pumpAndSettle();
}

/// One logical line that is far wider than the phone.
const wideLine =
    '{"X-App-Name": "cyc_web", "X-Time-Zone": "Asia/Shanghai", '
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

    await _type(
      tester,
      '搜索请求头（JSON）',
      '{\n${List.generate(8, (i) => '"k$i": $i').join(',\n')}\n}',
    );
    final tenLines = _heightOf(tester, '搜索请求头（JSON）');

    await _type(
      tester,
      '搜索请求头（JSON）',
      '{\n${List.generate(40, (i) => '"k$i": $i').join(',\n')}\n}',
    );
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

    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    expect(_field('媒体地址路径（JSONPath）'), findsNothing);
  });

  testWidgets('an existing play block fills the new fields', (tester) async {
    await _pump(tester, section: '选集', play: _playConfig());

    expect(tester.takeException(), isNull);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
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

  for (final edit in ['none', 'ordinary field', 'request bodies']) {
    testWidgets(
      'saving loaded protobuf HTTP rule preserves protocol after $edit',
      (tester) async {
        final loaded = _protobufHttpPlugin();
        final originalRequests = [
          loaded.searchApiConfig.request.toJson(),
          loaded.chapterApiConfig.request.toJson(),
          loaded.chapterApiConfig.play!.request.toJson(),
        ];
        final controller = PluginsController();
        await tester.runAsync(() => controller.init());
        await _pump(tester, plugin: loaded, controller: controller);
        expect(tester.takeException(), isNull);
        expect(
          jsonDecode(_textOf(tester, '搜索请求体（JSON）')),
          loaded.searchApiConfig.request.body,
        );
        if (edit == 'request bodies') {
          await _type(tester, '搜索请求体（JSON）', '{"kw":"@keyword","page":2}');
        }
        await tester.tap(find.text('选集'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          jsonDecode(_textOf(tester, '选集请求体（JSON）')),
          loaded.chapterApiConfig.request.body,
        );
        expect(
          jsonDecode(_textOf(tester, '播放请求体（JSON）')),
          loaded.chapterApiConfig.play!.request.body,
        );
        if (edit == 'request bodies') {
          await _type(
            tester,
            '选集请求体（JSON）',
            '{"id":"@source","isSearch":false}',
          );
          await _type(tester, '播放请求体（JSON）', '{"apiId":2,"url":"@episodeUrl"}');
        }
        if (edit == 'ordinary field') {
          await tester.tap(find.text('基本'));
          await tester.pumpAndSettle();
          await _type(tester, '规则版本', '2.0');
        }
        await tester.runAsync(() async {
          await tester.tap(find.text('保存'));
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await tester.pump();
        expect(tester.takeException(), isNull);
        final saved = controller.pluginList.single;
        expect(saved.protobufHttp!.toJson(), loaded.protobufHttp!.toJson());
        expect(saved.api, '10');
        if (edit == 'ordinary field') expect(saved.version, '2.0');
        final savedRequests = [
          saved.searchApiConfig.request.toJson(),
          saved.chapterApiConfig.request.toJson(),
          saved.chapterApiConfig.play!.request.toJson(),
        ];
        final expectedBodies = [
          {'kw': '@keyword', 'page': 2},
          {'id': '@source', 'isSearch': false},
          {'apiId': 2, 'url': '@episodeUrl'},
        ];
        for (var i = 0; i < savedRequests.length; i++) {
          expect(savedRequests[i], {
            ...originalRequests[i],
            if (edit == 'request bodies') 'body': expectedBodies[i],
          });
        }
      },
    );
  }

  testWidgets('protobuf HTTP rules validate play variable paths before save', (
    tester,
  ) async {
    final plugin = _protobufHttpPlugin()
      ..chapterApiConfig.play = _playConfig()
      ..chapterApiConfig.play!.variables = {'contentKey': 'not-a-json-path'};
    final controller = PluginsController();
    await tester.runAsync(() => controller.init());
    await _pump(tester, section: '选集', plugin: plugin, controller: controller);
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.textContaining('JSONPath 必须以'), findsOneWidget);
  });

  testWidgets('manual auth saves a paired token locally, not in the rule', (
    tester,
  ) async {
    final controller = PluginsController();
    await tester.runAsync(() => controller.init());
    await _pump(tester, section: '登录', controller: controller);
    await _enableSwitch(tester);
    final manualMode = find.text('手动填写');
    await tester.ensureVisible(manualMode);
    await tester.tap(manualMode);
    await tester.pumpAndSettle();
    expect(find.byType(SegmentedButton<bool>), findsOneWidget);
    expect(find.text('访问令牌（accessToken）'), findsOneWidget);
    expect(find.text('刷新令牌（refreshToken）'), findsOneWidget);
    expect(_field('令牌路径（JSONPath）'), findsNothing);
    expect(find.text('请求头设置'), findsOneWidget);
    expect(find.text('令牌刷新（必填）'), findsOneWidget);
    expect(find.text('刷新响应读取位置'), findsOneWidget);
    expect(_field('刷新接口地址（可选）'), findsNothing);
    expect(_field('刷新接口地址（URL，必填）'), findsOneWidget);
    expect(
      _textOf(tester, '新访问令牌路径（JSONPath）'),
      ApiAuthConfig.defaultTokenPath,
    );
    expect(_field('新刷新令牌路径（JSONPath，可选）'), findsOneWidget);
    final accessField = find.ancestor(
      of: find.text('访问令牌（accessToken）'),
      matching: find.byType(TextField),
    ).first;
    final refreshField = find.ancestor(
      of: find.text('刷新令牌（refreshToken）'),
      matching: find.byType(TextField),
    ).first;
    await tester.ensureVisible(accessField);
    await tester.enterText(accessField, 'access-fixture');
    await tester.enterText(refreshField, 'refresh-fixture');
    await _type(tester, '刷新请求头（JSON）', '{invalid');
    await tester.runAsync(() async {
      await tester.tap(find.text('保存令牌'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(
      PluginCredentialsStore.instance.tokenFor('huazidm'),
      'access-fixture',
    );
    expect(
      PluginCredentialsStore.instance.refreshTokenFor('huazidm'),
      'refresh-fixture',
    );
    expect(tester.widget<TextField>(accessField).controller!.text, isEmpty);
    expect(tester.widget<TextField>(refreshField).controller!.text, isEmpty);
    expect(find.text('令牌已保存到本机，刷新接口尚未验证'), findsOneWidget);
    expect(
      tester.widget<TextField>(accessField).decoration!.hintText,
      '已保存；两个输入框同时留空可保留原值',
    );
    expect(
      tester.widget<TextField>(refreshField).decoration!.hintText,
      '已保存；更新时请同时填写两个令牌',
    );
    await _type(tester, '刷新请求头（JSON）', '{}');
    await tester.runAsync(() async {
      await tester.tap(find.text('保存').last);
      await tester.pump();
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('手动填写令牌需要配置刷新接口'), findsOneWidget);
    await _type(tester, '刷新接口地址（URL，必填）', 'https://example.org/refresh');
    await tester.runAsync(() async {
      await tester.tap(find.text('保存').last);
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    expect(controller.pluginList.single.auth!.login.url, isEmpty);
    expect(
      jsonEncode(controller.pluginList.single.auth!.toJson()),
      isNot(contains('access-fixture')),
    );
    expect(
      jsonEncode(controller.pluginList.single.auth!.toJson()),
      isNot(contains('refresh-fixture')),
    );
  });

  for (final paths in [
    (name: 'legacy fallback', initial: '', expected: r'$.session.access'),
    (
      name: 'explicit refresh path',
      initial: r'$.renew.access',
      expected: r'$.renew.access',
    ),
    (name: 'edited refresh path', initial: '', expected: r'$.updated.access'),
  ]) {
    testWidgets('manual auth preserves ${paths.name}', (tester) async {
      final controller = PluginsController();
      await tester.runAsync(() async {
        await controller.init();
        await PluginCredentialsStore.instance.saveTokens(
          'huazidm',
          token: 'path-access-fixture',
          refreshToken: 'path-refresh-fixture',
        );
      });
      await _pump(
        tester,
        section: '登录',
        controller: controller,
        auth: ApiAuthConfig(
          refresh: ApiRequestConfig(
            method: 'POST',
            url: 'https://example.org/refresh',
          ),
          tokenPath: r'$.session.access',
          refreshAccessTokenPath: paths.initial,
          tokenPrefix: 'Bearer ',
        ),
      );
      expect(_field('令牌路径（JSONPath）'), findsNothing);
      expect(
        _textOf(tester, '新访问令牌路径（JSONPath）'),
        paths.initial.isEmpty ? r'$.session.access' : paths.initial,
      );
      expect(
        find.text('本机已保存两个令牌；同时留空保留原值，更新时需成对填写。'),
        findsOneWidget,
      );
      if (paths.name == 'edited refresh path') {
        await _type(tester, '新访问令牌路径（JSONPath）', '');
        await tester.tap(find.text('保存').last);
        await tester.pumpAndSettle();
        expect(find.textContaining('请填写新访问令牌路径'), findsOneWidget);
      }
      await _type(tester, '新访问令牌路径（JSONPath）', paths.expected);
      await _type(tester, '新刷新令牌路径（JSONPath，可选）', '');
      await tester.runAsync(() async {
        await tester.tap(find.text('保存').last);
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump();
      final saved = controller.pluginList.single.auth!;
      expect(saved.tokenPath, r'$.session.access');
      expect(saved.refreshAccessTokenPath, paths.expected);
      expect(saved.refreshTokenPath, '');
      expect(saved.tokenPrefix, 'Bearer ');
      expect(saved.login.url, isEmpty);
    });
  }

  testWidgets('account auth retains login paths and optional refresh labels', (
    tester,
  ) async {
    await _pump(
      tester,
      section: '登录',
      auth: ApiAuthConfig(
        login: ApiRequestConfig(url: 'https://example.org/login'),
      ),
    );
    expect(_field('令牌路径（JSONPath）'), findsOneWidget);
    expect(_field('刷新接口地址（可选）'), findsOneWidget);
    expect(find.text('令牌刷新（可选）'), findsOneWidget);
    expect(_field('刷新访问令牌路径（JSONPath）'), findsOneWidget);
    expect(_field('刷新令牌路径（JSONPath）'), findsOneWidget);
    expect(_field('新访问令牌路径（JSONPath）'), findsNothing);
  });

  testWidgets('saving preserves the separator after Bearer', (tester) async {
    final saved = await _saveRule(
      tester,
      auth: ApiAuthConfig(
        login: ApiRequestConfig(
          method: 'POST',
          url: 'https://example.com/login',
        ),
        tokenPrefix: 'Bearer ',
      ),
    );
    expect(saved.auth?.tokenPrefix, 'Bearer ');
  });

  testWidgets('saving preserves an empty optional refresh token path', (
    tester,
  ) async {
    final saved = await _saveRule(
      tester,
      auth: ApiAuthConfig(
        login: ApiRequestConfig(
          method: 'POST',
          url: 'https://example.com/auth/login',
          bodyType: ApiBodyType.json,
          body: {'username': '@username', 'password': '@password'},
        ),
        refresh: ApiRequestConfig(
          method: 'POST',
          url: 'https://example.com/auth/refresh',
          bodyType: ApiBodyType.json,
          body: {'refresh_token': '@refreshToken'},
        ),
        tokenPath: r'$.access_token',
        refreshTokenPath: '',
      ),
    );
    expect(saved.auth?.refreshTokenPath, '');
    expect(saved.auth?.canRefresh, isTrue);
  });

  testWidgets('saving preserves the token refresh configuration', (
    tester,
  ) async {
    final refresh = ApiRequestConfig(
      method: 'POST',
      url: 'https://example.com/auth/refresh',
      headers: {'apikey': 'public-key'},
      bodyType: ApiBodyType.json,
      body: {'refresh_token': '@refreshToken'},
    );
    final saved = await _saveRule(
      tester,
      auth: ApiAuthConfig(
        login: ApiRequestConfig(
          method: 'POST',
          url: 'https://example.com/auth/login',
          bodyType: ApiBodyType.json,
          body: {'email': '@username', 'password': '@password'},
        ),
        refresh: refresh,
        tokenPath: r'$.access_token',
        refreshTokenPath: r'$.refresh_token',
        tokenPrefix: 'Bearer ',
      ),
    );
    expect(saved.auth?.toJson(), {
      'login': {
        'method': 'POST',
        'url': 'https://example.com/auth/login',
        'bodyType': 'json',
        'body': {'email': '@username', 'password': '@password'},
      },
      'refresh': {
        'method': 'POST',
        'url': 'https://example.com/auth/refresh',
        'headers': {'apikey': 'public-key'},
        'bodyType': 'json',
        'body': {'refresh_token': '@refreshToken'},
      },
      'tokenPath': r'$.access_token',
      'refreshTokenPath': r'$.refresh_token',
      'tokenPrefix': 'Bearer ',
    });
    expect(saved.auth?.canRefresh, isTrue);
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

  testWidgets('saving keeps typed play variables and request template', (
    tester,
  ) async {
    final saved = await _saveRule(
      tester,
      play: ApiPlayConfig(
        request: ApiRequestConfig(
          method: 'POST',
          url: 'https://www.huazidm.com/api/play/issue',
          bodyType: ApiBodyType.json,
          body: {'content': '@contentKey', 'stream': '@streamKey'},
        ),
        urlPath: r'$.url',
        variables: {
          'contentKey': r'$.episode.media.numericKey',
          'streamKey': r'$.road.key',
        },
      ),
    );
    final chapter = saved.chapterApiConfig;
    expect(chapter.play!.variables, {
      'contentKey': r'$.episode.media.numericKey',
      'streamKey': r'$.road.key',
    });
    expect(chapter.play!.request.body, {
      'content': '@contentKey',
      'stream': '@streamKey',
    });
  });
}
