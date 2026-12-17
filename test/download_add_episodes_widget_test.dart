import 'dart:io';
import 'package:hive_ce/hive.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobx/mobx.dart';
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/dialog.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/download/download_page.dart';
import 'package:kazumi/pages/download/download_episode_sheet.dart';
import 'package:kazumi/pages/video/video_controller.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';

class _Source implements Plugin {
  _Source({List<String>? firstRoad, List<SearchItem>? results})
    : firstRoad = firstRoad ?? const ['/old', '/new'],
      results =
          results ??
          [
            SearchItem(name: 'Anime 第二季', src: '/season2'),
            SearchItem(name: '重复结果', src: '/season2'),
            SearchItem(name: 'Anime 剧场版', src: '/movie'),
          ];

  @override
  String name = 'source';
  int searches = 0;
  String? chapterSource;
  final List<String> firstRoad;
  final List<SearchItem> results;
  @override
  Future<PluginSearchResponse> queryBangumi(
    String keyword, {
    bool shouldRethrow = false,
    RuleCancelToken? cancelToken,
  }) async {
    expect(keyword, 'Anime');
    searches++;
    return PluginSearchResponse(pluginName: name, data: results);
  }

  @override
  Future<List<Road>> queryChapterRoads(
    String source, {
    RuleCancelToken? cancelToken,
  }) async {
    chapterSource = source;
    return [
      Road(
        name: '线路A',
        data: firstRoad,
        identifier: [
          for (var index = 0; index < firstRoad.length; index++)
            index == 0
                ? '已有集'
                : index == 1
                ? '新集'
                : '第${index + 1}集',
        ],
        episodeVariables: [
          for (var index = 0; index < firstRoad.length; index++)
            <String, Object?>{'contentKey': 100 + index},
        ],
      ),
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
    Map<String, Object?> playVariables = const <String, Object?>{},
  }) async {
    expect(bangumiId, 7);
    expect(pluginName, 'source');
    if (episodePageUrl == '/new') {
      expect(playVariables, {'contentKey': 101});
    }
    added.add(episodePageUrl);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _VideoPickerController implements VideoPageController {
  @override
  final bangumiItem = BangumiItem(
    id: 7,
    type: 2,
    name: 'Anime',
    nameCn: 'Anime',
    summary: '',
    airDate: '',
    airWeekday: 0,
    rank: 0,
    images: const {},
    tags: const [],
    alias: const [],
    ratingScore: 0,
    votes: 0,
    votesCount: const [],
    info: '',
  );

  @override
  final Plugin currentPlugin = _Source();

  @override
  final roadList = ObservableList<Road>.of([
    Road(
      name: '线路A',
      data: [for (var number = 1; number <= 60; number++) '/episode/$number'],
      identifier: [for (var number = 1; number <= 60; number++) '第$number集'],
    ),
    Road(name: '线路B', data: ['/other'], identifier: ['另一线路集']),
  ]);

  @override
  final selectedEpisode = const VideoEpisodeSelection(episode: 2, road: 0);

  @override
  final playbackEpisode = const VideoEpisodeSelection(episode: 40, road: 0);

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
  for (final size in [const Size(393, 852), const Size(852, 393)]) {
    testWidgets('playback picker keeps selection and scrolls at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final video = _VideoPickerController();
      final downloads = _Downloads();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAdaptiveBottomSheet<void>(
                  context: context,
                  maxHeightFactor: 0.95,
                  enableDrag: false,
                  showDragHandle: true,
                  builder: (_) => DownloadEpisodeSheet(
                    road: 0,
                    videoPageController: video,
                    controller: downloads,
                  ),
                ),
                child: const Text('打开下载选集'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开下载选集'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final grid = find.byType(GridView);
      final scrollable = find.descendant(
        of: grid,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.pixels, greaterThan(0));
      expect(find.text('第40集').hitTestable(), findsOneWidget);
      await tester.tap(find.text('第40集'));
      await tester.pump();
      expect(find.text('下载 1 集').hitTestable(), findsOneWidget);
      final picker = find.byType(DownloadEpisodeSheet);
      final height = tester.getSize(picker).height;
      await tester.fling(find.text('下载选集'), const Offset(0, 120), 1200);
      await tester.pumpAndSettle();
      expect(picker, findsOneWidget);
      expect(tester.getSize(picker).height, closeTo(height, 1));
      await tester.fling(grid, const Offset(0, 2000), 2500);
      await tester.pumpAndSettle();
      expect(picker, findsOneWidget);
      expect(find.text('下载 1 集'), findsOneWidget);
      await tester.tap(find.text('下载 1 集'));
      await tester.pumpAndSettle();
      expect(downloads.added, ['/episode/40']);
      expect(picker, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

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
    'card menu opens the episode picker without a bangumi choice step',
    (tester) async {
      final source = _Source(
        firstRoad: [
          '/old',
          '/new',
          for (var number = 3; number <= 60; number++) '/episode/$number',
        ],
        results: [SearchItem(name: 'Anime 第二季', src: '/season2')],
      );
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
      expect(find.text('选择番剧'), findsNothing);
      expect(source.chapterSource, '/season2');
      expect(find.text('下载选集'), findsOneWidget);
      await tester.tap(find.text('新集'));
      await tester.pump();
      final picker = find.byType(DownloadEpisodeSheet);
      final initialSize = tester.getSize(picker);
      await tester.fling(find.byType(GridView), const Offset(0, 180), 1200);
      await tester.pumpAndSettle();
      expect(picker, findsOneWidget);
      expect(tester.getSize(picker).height, closeTo(initialSize.height, 1));
      expect(find.text('下载 1 集'), findsOneWidget);
      await tester.fling(find.text('下载选集'), const Offset(0, 120), 1200);
      await tester.pumpAndSettle();
      expect(picker, findsOneWidget);
      expect(tester.getSize(picker).height, closeTo(initialSize.height, 1));
      expect(find.text('下载 1 集'), findsOneWidget);
      final scrollable = find.descendant(
        of: find.byType(GridView),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('第60集'),
        300,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      final position = tester.state<ScrollableState>(scrollable).position;
      final scrolledOffset = position.pixels;
      expect(scrolledOffset, greaterThan(0));
      await tester.drag(find.byType(GridView), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(position.pixels, lessThan(scrolledOffset));
      expect(picker, findsOneWidget);
      expect(find.text('下载 1 集'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(picker, findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('exact title match among several results skips the choice step', (
    tester,
  ) async {
    final source = _Source(
      results: [
        SearchItem(name: 'Anime', src: '/exact'),
        SearchItem(name: 'Anime 剧场版', src: '/movie'),
      ],
    );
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
    expect(find.text('选择番剧'), findsNothing);
    expect(source.chapterSource, '/exact');
    expect(find.text('下载选集'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('ambiguous search results still ask which bangumi to use', (
    tester,
  ) async {
    final source = _Source(
      results: [
        SearchItem(name: 'Anime 第二季', src: '/season2'),
        SearchItem(name: 'Anime 剧场版', src: '/movie'),
      ],
    );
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
    expect(find.text('选择番剧'), findsOneWidget);
    expect(find.text('下载选集'), findsNothing);
    await tester.tap(find.text('Anime 剧场版'));
    await tester.pumpAndSettle();
    expect(source.chapterSource, '/movie');
    expect(find.text('下载选集'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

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
