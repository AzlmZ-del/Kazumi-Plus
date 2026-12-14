import 'dart:async';
import 'dart:io';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/card/bangumi_info_card.dart';
import 'package:kazumi/bean/card/bangumi_rating_chart.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/info/info_controller.dart';
import 'package:kazumi/pages/info/info_page.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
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

class _InfoController extends InfoController {
  _InfoController(super.collectController);

  final response = Completer<BangumiItem>();
  final refreshRequests = <int>[];
  final loadingRequests = <({int id, String type})>[];

  @override
  Future<void> refreshBangumiInfoByID(int id) async {
    refreshRequests.add(id);
    bangumiItem = await response.future;
  }

  @override
  Future<void> queryBangumiInfoByID(int id, {String type = 'init'}) async {
    loadingRequests.add((id: id, type: type));
    isLoading = true;
    try {
      bangumiItem = await response.future;
    } finally {
      isLoading = false;
    }
  }
}

BangumiItem _item({
  bool complete = true,
  double score = 7.0,
  int? countLength,
}) => BangumiItem(
  id: 123,
  type: 2,
  name: 'Cached anime',
  nameCn: '缓存番剧',
  summary: complete ? '番剧简介' : '',
  airDate: '2026-01-01',
  airWeekday: 4,
  rank: 100,
  images: {'large': '', 'common': '', 'medium': '', 'small': '', 'grid': ''},
  tags: [],
  alias: [],
  ratingScore: score,
  votes: countLength != null ? countLength * 10 : (complete ? 100 : 0),
  votesCount: List.filled(countLength ?? (complete ? 10 : 0), 10),
  info: '',
);

void main() {
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late CollectController collectController;

  setUpAll(() async {
    Logger.level = Level.off;
    await Directory('tmp').create(recursive: true);
    directory = await Directory('tmp').createTemp('info_refresh_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.absolute.path);
    Hive.init(directory.absolute.path);
    await GStorage.init();
  });

  setUp(() {
    collectController = CollectController(CollectCrudRepository());
    bootstrapModule(
      createModule(
        register: (c) {
          c.addInstance<CollectController>(collectController);
        },
      ),
    );
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    expect(
      directory.absolute.path.startsWith(Directory('tmp').absolute.path),
      isTrue,
    );
    await directory.delete(recursive: true);
  });

  Future<void> openPage(
    WidgetTester tester,
    BangumiItem item,
    _InfoController controller,
  ) => tester.pumpWidget(
    MaterialApp(
      home: InfoPage(
        inputBangumiItem: item,
        infoController: controller,
        pluginsController: PluginsController(),
      ),
    ),
  );

  Future<void> openCard(
    WidgetTester tester,
    BangumiItem item, {
    int? personalRating,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BangumiInfoCardV(
            bangumiItem: item,
            personalRating: personalRating,
            isLoading: false,
            showRating: true,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  BangumiInfoCardV card(WidgetTester tester) =>
      tester.widget<BangumiInfoCardV>(find.byType(BangumiInfoCardV));

  for (final entry in {
    '2026-10-03': '2026-10-03（周六）',
    '2026-10-04': '2026-10-04（周日）',
    '2026-10-05': '2026-10-05（周一）',
    '2026-02-30': '2026-02-30',
    '2026-10': '2026-10',
    '': '2000-11-11',
  }.entries) {
    testWidgets(
      'air date displays weekday only for a complete valid date: ${entry.key}',
      (tester) async {
        final item = _item()..airDate = entry.key;
        await openCard(tester, item);
        expect(find.text(entry.value), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final length in [0, 9, 10]) {
    testWidgets('pads $length vote buckets and highlights personal rating', (
      tester,
    ) async {
      final theme = ThemeData();
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 220,
              child: BangumiRatingChart(
                bangumiItem: _item(countLength: length),
                personalRating: 8,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final data = tester.widget<BarChart>(find.byType(BarChart)).data;
      expect(data.barGroups, hasLength(10));
      for (var i = 0; i < 10; i++) {
        final rod = data.barGroups[i].barRods.single;
        expect(rod.toY, i < length ? 10 : 0);
        expect(
          rod.color,
          i == 7 ? theme.colorScheme.tertiary : theme.disabledColor,
        );
      }
      expect(find.text('8★'), findsOneWidget);
      final tooltip = data.barTouchData.touchTooltipData.getTooltipItem(
        data.barGroups.last,
        9,
        data.barGroups.last.barRods.single,
        0,
      );
      expect(tooltip?.text, length == 10 ? '10.0% (10人)' : '0.0% (0人)');
      expect(tester.takeException(), isNull);
    });

    for (final width in [400.0, 900.0]) {
      testWidgets('renders $length vote buckets in a $width dp info card', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final item = _item(countLength: length);
        await openCard(tester, item, personalRating: 8);
        if (width < 600) {
          await tester.tap(find.text('${item.votes} 人评分:'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(find.byType(BangumiRatingChart), findsOneWidget);
        expect(find.byType(BarChart), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('refreshes complete cache silently and renders the response', (
    tester,
  ) async {
    final cached = _item();
    final controller = _InfoController(collectController);
    await openPage(tester, cached, controller);

    expect(controller.refreshRequests, [cached.id]);
    expect(controller.loadingRequests, isEmpty);
    expect(card(tester).isLoading, isFalse);
    expect(card(tester).bangumiItem, same(cached));

    final updated = _item(score: 8.2);
    controller.response.complete(updated);
    await tester.pump();

    expect(card(tester).isLoading, isFalse);
    expect(card(tester).bangumiItem, same(updated));
    expect(card(tester).bangumiItem.ratingScore, 8.2);
    expect(controller.refreshRequests, hasLength(1));
  });

  testWidgets('loads incomplete cache with a skeleton until metadata arrives', (
    tester,
  ) async {
    final cached = _item(complete: false);
    final controller = _InfoController(collectController);
    await openPage(tester, cached, controller);

    expect(controller.refreshRequests, isEmpty);
    expect(controller.loadingRequests, [(id: cached.id, type: 'attach')]);
    expect(card(tester).isLoading, isTrue);

    final updated = _item(score: 8.2);
    controller.response.complete(updated);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    expect(card(tester).isLoading, isFalse);
    expect(card(tester).bangumiItem, same(updated));
  });

  testWidgets('keeps cached details visible when background refresh fails', (
    tester,
  ) async {
    final cached = _item();
    final controller = _InfoController(collectController);
    await openPage(tester, cached, controller);
    controller.response.completeError(StateError('offline'));
    await tester.pump();

    expect(card(tester).isLoading, isFalse);
    expect(card(tester).bangumiItem, same(cached));
    expect(tester.takeException(), isNull);
  });

  testWidgets('ignores page repaint after leaving during a refresh', (
    tester,
  ) async {
    final controller = _InfoController(collectController);
    await openPage(tester, _item(), controller);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.response.complete(_item(score: 8.2));
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}
