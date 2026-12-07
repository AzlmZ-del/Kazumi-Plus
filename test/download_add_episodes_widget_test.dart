import 'dart:io';
import 'package:hive_ce/hive.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobx/mobx.dart';
import 'package:kazumi/bean/dialog/dialog.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/download/download_page.dart';
import 'package:kazumi/pages/download/download_episode_sheet.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';

class _Source implements Plugin {
  _Source({List<String>? firstRoad})
      : firstRoad = firstRoad ?? const ['/old', '/new'];

  @override
  String name = 'source';
  int searches = 0;
  String? chapterSource;
  final List<String> firstRoad;
  @override
  Future<PluginSearchResponse> queryBangumi(
    String keyword, {
    bool shouldRethrow = false,
    RuleCancelToken? cancelToken,
  }) async {
    expect(keyword, 'Anime');
    searches++;
    return PluginSearchResponse(
      pluginName: name,
      data: [
        SearchItem(name: 'Anime 第二季', src: '/season2'),
        SearchItem(name: '重复结果', src: '/season2'),
      ],
    );
  }

  @override
  Future<List<Road>> queryChapterRoads(
    String source, {
    RuleCancelToken? cancelToken,
  }) async {
    chapterSource = source;
    return [
      Road(name: '线路A', data: firstRoad, identifier: ['已有集', '新集']),
      Road(name: '线路B', data: ['/other'], identifier: ['另一线路集']),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Downloads implements DownloadController {
  _Downloads({String existingUrl = '/old'}) {
    record = DownloadRecord(7, 'Anime', '', 'source', {
      4: DownloadEpisode(
        1,
        '已有集',
        0,
        DownloadStatus.paused,
        0.5,
        2,
        1,
        '',
        '',
        '',
        null,
        '',
        0,
        existingUrl,
        storageSlot: 4,
      ),
    }, DateTime(2026));
    recordKeys.add(record.key);
  }
  late DownloadRecord record;
  @override
  final recordKeys = ObservableList<String>();
  final added = <String>[];
  @override
  void refreshRecords() {}
  @override
  DownloadRecord? getRecordSnapshot(String key) => record;
  @override
  DownloadRecord? getRecord(int bangumiId, String pluginName) => record;
  @override
  Future<void> startDownload({
    required int bangumiId,
    required String bangumiName,
    required String bangumiCover,
    required String pluginName,
    required int episodeNumber,
    required String episodeName,
    required int road,
    required String episodePageUrl,
  }) async {
    expect(bangumiId, 7);
    expect(pluginName, 'source');
    added.add(episodePageUrl);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform oldPaths;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('kazumi-picker-widget-');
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
  testWidgets(
    'card menu searches its source and adds only new selected episodes',
    (tester) async {
      final source = _Source();
      final plugins = PluginsController()..pluginList.add(source);
      final downloads = _Downloads();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [KazumiDialog.observer],
          home: DownloadPage(controller: downloads, pluginsController: plugins),
        ),
      );
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加集数'));
      await tester.pumpAndSettle();
      expect(source.searches, 1);
      expect(find.text('重复结果'), findsNothing);
      await tester.tap(find.text('Anime 第二季'));
      await tester.pumpAndSettle();
      expect(source.chapterSource, '/season2');
      expect(find.text('下载选集'), findsOneWidget);
      expect(find.textContaining('已有任务 1 集'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(DownloadEpisodeSheet),
          matching: find.text('已有集'),
        ),
      );
      await tester.pump();
      expect(find.text('下载 1 集'), findsNothing);
      await tester.tap(find.text('新集'));
      await tester.pump();
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('线路B').last);
      await tester.pumpAndSettle();
      expect(find.text('选择集数'), findsOneWidget);
      expect(find.text('另一线路集'), findsOneWidget);
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('线路A').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('新集'));
      await tester.pump();
      await tester.tap(find.text('下载 1 集'));
      await tester.pumpAndSettle();
      expect(downloads.added, ['/new']);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'legacy episode without trailing slash still counts as downloaded',
    (tester) async {
      // A record saved before the URL normalization change has no trailing
      // slash; the plugin now resolves the same episode with one.
      final source = _Source(firstRoad: const ['/old/', '/new']);
      final plugins = PluginsController()..pluginList.add(source);
      final downloads = _Downloads(existingUrl: '/old');
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [KazumiDialog.observer],
          home: DownloadPage(controller: downloads, pluginsController: plugins),
        ),
      );
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加集数'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anime 第二季'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已有任务 1 集'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(DownloadEpisodeSheet),
          matching: find.text('已有集'),
        ),
      );
      await tester.pump();
      expect(find.text('下载 1 集'), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.byType(DownloadEpisodeSheet),
          matching: find.text('新集'),
        ),
      );
      await tester.pump();
      expect(find.text('下载 1 集'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
