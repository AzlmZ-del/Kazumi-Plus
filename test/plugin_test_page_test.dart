import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/plugin_editor/plugin_test_page.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/services/plugin/api_rule_strategy.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;

  @override
  Future<String?> getApplicationCachePath() async => path;
}

class _FailingPlugin extends Plugin {
  _FailingPlugin(this.error)
    : super(
        api: '1',
        type: 'anime',
        name: 'Akianime',
        version: '1',
        muliSources: true,
        useWebview: false,
        useNativePlayer: false,
        usePost: false,
        useLegacyParser: false,
        adBlocker: false,
        directConnection: false,
        userAgent: '',
        baseUrl: 'https://example.invalid',
        searchURL: '/search',
        searchList: '//a',
        searchName: './text()',
        searchResult: './@href',
        chapterRoads: '',
        chapterResult: '',
        referer: '',
      );

  final Object error;
  int searchCount = 0;

  @override
  Future<RuleSearchTrace> traceSearch(
    String keyword, {
    RuleCancelToken? cancelToken,
  }) async {
    searchCount++;
    throw error;
  }
}

void main() {
  late Level originalLogLevel;
  late Directory directory;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    originalLogLevel = Logger.level;
    Logger.level = Level.off;
    await Directory('tmp').create(recursive: true);
    directory = await Directory('tmp').createTemp('rule_test_chinese_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.absolute.path);
    Hive.init(directory.absolute.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    Logger.level = originalLogLevel;
    expect(
      directory.absolute.path.startsWith(Directory('tmp').absolute.path),
      isTrue,
    );
    await directory.delete(recursive: true);
  });

  Future<void> startTest(WidgetTester tester, _FailingPlugin plugin) async {
    await tester.binding.setSurfaceSize(const Size(400, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: PluginTestPage(plugin: plugin)));
    await tester.enterText(find.byType(TextField), '我的');
    await tester.ensureVisible(find.text('开始测试'));
    await tester.tap(find.text('开始测试'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'shows empty search results in Chinese and still supports retry',
    (tester) async {
      final plugin = _FailingPlugin(const NoResultException('Akianime'));
      await startTest(tester, plugin);

      final message = find.text('Akianime 未搜索到结果，请更换关键词或检查搜索规则。');
      await tester.ensureVisible(message);
      expect(message, findsOneWidget);
      expect(find.textContaining('NoResultException'), findsNothing);
      expect(find.textContaining('returned no search results'), findsNothing);
      expect(plugin.searchCount, 1);

      await tester.ensureVisible(find.text('重试测试'));
      await tester.tap(find.text('重试测试'));
      await tester.pumpAndSettle();

      expect(plugin.searchCount, 2);
      expect(message, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  final request = RequestOptions(path: 'https://example.invalid/search');
  final cases = <({String name, Object error, String message, String rawText})>[
    (
      name: 'wrapped network timeout',
      error: SearchErrorException(
        'Akianime',
        cause: DioException(
          requestOptions: request,
          type: DioExceptionType.connectionTimeout,
          message: 'The request connection took longer than expected',
        ),
      ),
      message: 'Akianime 搜索失败：网络连接超时，请检查网络设置',
      rawText: 'SearchErrorException',
    ),
    (
      name: 'HTTP failure with its status code',
      error: SearchErrorException(
        'Akianime',
        cause: DioException.badResponse(
          statusCode: 503,
          requestOptions: request,
          response: Response(requestOptions: request, statusCode: 503),
        ),
      ),
      message: 'Akianime 搜索失败：服务器异常，请稍后重试！（HTTP 503）',
      rawText: 'DioException',
    ),
    (
      name: 'rejected login credentials',
      error: const RuleAuthFailedException('Akianime', badCredentials: true),
      message: 'Akianime 登录失败：账号或密码不正确，请检查登录信息。',
      rawText: 'RuleAuthFailedException',
    ),
    (
      name: 'API parsing failure with an English cause',
      error: const SearchErrorException(
        'Akianime',
        cause: ApiRuleFormatException(
          'API 响应不是有效 JSON: Unexpected character (at character 1)',
        ),
      ),
      message: 'Akianime 搜索失败：API 规则配置或响应格式有误，请检查字段映射和 JSONPath。',
      rawText: 'Unexpected character',
    ),
    (
      name: 'unknown English exception',
      error: StateError('upstream service exploded'),
      message: '规则测试失败，请检查规则配置后重试。',
      rawText: 'upstream service exploded',
    ),
  ];

  for (final scenario in cases) {
    testWidgets('renders ${scenario.name} as a Chinese error', (tester) async {
      await startTest(tester, _FailingPlugin(scenario.error));

      final message = find.text(scenario.message);
      await tester.ensureVisible(message);
      expect(message, findsOneWidget);
      expect(find.textContaining(scenario.rawText), findsNothing);
      expect(find.text('重试测试'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
