import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/widget/bangumi_mirror_error_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/modules/bangumi/bangumi_data_snapshot.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/timeline_snapshot.dart';
import 'package:kazumi/modules/collect/collect_type.dart';
import 'package:kazumi/pages/timeline/timeline_controller.dart';
import 'package:kazumi/pages/timeline/timeline_page.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/anime_schedule/timeline_snapshot_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Collect implements ICollectRepository {
  @override
  Set<int> getBangumiIdsByType(CollectType type) => {};
  @override
  Set<int> getBangumiIdsByTypes(List<CollectType> types) => {};
  @override
  bool getTimelineNotShowAbandonedBangumis() => false;
  @override
  bool getTimelineNotShowWatchedBangumis() => false;
  @override
  bool getTimelineOnlyShowWatchingBangumis() => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BangumiItem _item(int id, DateTime today) => BangumiItem(
  id: id,
  type: 2,
  name: '番剧$id',
  nameCn: '番剧$id',
  summary: '',
  airDate: localDateKey(today),
  airWeekday: today.weekday,
  rank: 5,
  images: const {},
  tags: const [],
  alias: const [],
  ratingScore: 8.1,
  votes: 100 - id,
  votesCount: const [],
  info: '',
);

class _Fixture {
  final today = DateTime.now();
  DateTime now = DateTime.now();
  int calendarCalls = 0;
  final labelCalls = <int>[];
  late Future<List<List<BangumiItem>>> Function(DateTime) calendar =
      (_) async => days();
  late Future<BangumiDataSnapshot?> Function() platforms = () async =>
      BangumiDataSnapshot(fetchedAt: now, items: const [], sites: const {});
  Future<Map<String, String>?> Function(int) labels = (_) async => {};
  String? Function(int, DateTime) fallback = (_, _) => null;

  List<List<BangumiItem>> days([List<int> ids = const [1]]) => List.generate(
    7,
    (day) => day == today.weekday - 1
        ? ids.map((id) => _item(id, today)).toList()
        : [],
  );

  late final snapshots = TimelineSnapshotService(
    now: () => now,
    source: () => 'test',
    loadCalendar: (season) {
      calendarCalls++;
      return calendar(season);
    },
    loadPlatforms: () => platforms(),
    loadLabels: (id) {
      labelCalls.add(id);
      return labels(id);
    },
    fallbackLabel: (id, day) => fallback(id, day),
    buildWeek: (_, _) => {},
  );
  late final controller = TimelineController(_Collect(), snapshots: snapshots);
}

Future<void> _mount(
  WidgetTester tester,
  _Fixture fixture, {
  Size size = const Size(1100, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: TimelinePage(controller: fixture.controller),
    ),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform originalPaths;
  setUpAll(() async {
    root = await Directory('tmp').absolute.createTemp('timeline-page-loading-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    Hive.init(root.path);
    await GStorage.init();
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'direct');
  });
  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await root.delete(recursive: true);
  });

  test('old season failure cannot clear the newer controller result', () async {
    final fixture = _Fixture();
    final oldCalendar = Completer<List<List<BangumiItem>>>();
    final selected = DateTime(fixture.now.year - 1, 4);
    fixture.calendar = (season) => season.year == selected.year
        ? Future.value(fixture.days([2]))
        : oldCalendar.future;
    final old = fixture.controller.loadSeason(fixture.now);
    await Future<void>.delayed(Duration.zero);
    expect(fixture.controller.isLoading, isTrue);
    await fixture.controller.loadSeason(selected);
    final current = fixture.controller.snapshot;
    expect(current, isNotNull);
    expect(fixture.controller.selectedDate, selected);
    expect(
      fixture.controller.bangumiCalendar.expand((day) => day).single.id,
      2,
    );

    oldCalendar.completeError(StateError('old season failed'));
    await old;

    expect(fixture.controller.snapshot, same(current));
    expect(fixture.controller.selectedDate, selected);
    expect(
      fixture.controller.bangumiCalendar.expand((day) => day).single.id,
      2,
    );
    expect(fixture.controller.loadError, isNull);
    expect(fixture.controller.isTimeOut, isFalse);
    expect(fixture.controller.isLoading, isFalse);
    expect(fixture.calendarCalls, 2);
  });

  testWidgets('fresh installation keeps loading until every chapter is ready', (
    tester,
  ) async {
    final fixture = _Fixture();
    final responses = <int, Completer<Map<String, String>?>>{};
    fixture.calendar = (_) async => fixture.days([1, 2]);
    fixture.labels = (id) => (responses[id] = Completer()).future;
    fixture.fallback = (id, _) => '第 $id 话 · 已准备';
    await _mount(tester, fixture);

    expect(find.byType(LoadingIndicator), findsOneWidget);
    expect(find.text('番剧1'), findsNothing);
    expect(fixture.labelCalls, [1, 2]);
    responses[1]!.complete({});
    await tester.pump();
    expect(find.byType(LoadingIndicator), findsOneWidget);
    expect(find.text('番剧1'), findsNothing);
    responses[2]!.complete({});
    await tester.pumpAndSettle();

    expect(find.byType(LoadingIndicator), findsNothing);
    expect(find.text('番剧1'), findsOneWidget);
    expect(find.text('番剧2'), findsOneWidget);
    expect(find.text('第 1 话 · 已准备'), findsOneWidget);
    expect(find.text('第 2 话 · 已准备'), findsOneWidget);
    expect(fixture.calendarCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'null cover survives parsing, snapshot persistence and page rendering',
    (tester) async {
      final fixture = _Fixture();
      final item = BangumiItem.fromJson({
        'id': 1,
        'name': '无封面番剧',
        'date': localDateKey(fixture.today),
        'rating': <String, dynamic>{},
        'image': null,
      });
      fixture.calendar = (_) async => List.generate(
        7,
        (day) => day == fixture.today.weekday - 1 ? [item] : <BangumiItem>[],
      );
      await _mount(tester, fixture);
      await tester.pumpAndSettle();

      expect(find.text('无封面番剧'), findsOneWidget);
      expect(find.byIcon(Icons.movie_outlined), findsOneWidget);
      expect(find.text('时间表数据处理失败'), findsNothing);
      expect(fixture.controller.isTimeOut, isFalse);
      final snapshot = fixture.controller.snapshot!;
      expect(snapshot.complete, isTrue);
      final restored = TimelineSnapshot.decode(snapshot.encode());
      expect(restored, isNotNull);
      expect(
        restored!.calendar.expand((day) => day).single.images['large'],
        '',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('warmUp already in progress is reused when the page opens', (
    tester,
  ) async {
    final fixture = _Fixture();
    final response = Completer<List<List<BangumiItem>>>();
    fixture.calendar = (_) => response.future;
    final warmUp = fixture.snapshots.warmUp();
    await _mount(tester, fixture);

    expect(find.byType(LoadingIndicator), findsOneWidget);
    expect(fixture.calendarCalls, 1);
    response.complete(fixture.days());
    await tester.pumpAndSettle();
    await warmUp;
    expect(find.text('番剧1'), findsOneWidget);
    expect(fixture.calendarCalls, 1);
    expect(fixture.labelCalls, [1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('retained incomplete snapshot stays visible while reloading', (
    tester,
  ) async {
    final fixture = _Fixture()..labels = (_) async => null;
    await _mount(tester, fixture);
    await tester.pumpAndSettle();
    expect(find.text('番剧1'), findsOneWidget);
    expect(fixture.controller.snapshot, isNotNull);
    expect(fixture.snapshots.cached(fixture.now), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    final response = Completer<List<List<BangumiItem>>>();
    fixture.calendar = (_) => response.future;
    await _mount(tester, fixture);

    expect(find.byType(LoadingIndicator), findsNothing);
    expect(find.text('番剧1'), findsOneWidget);
    expect(tester.takeException(), isNull);

    response.complete(fixture.days([2]));
    await tester.pumpAndSettle();
    expect(find.text('番剧1'), findsNothing);
    expect(find.text('番剧2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [420.0, 1100.0]) {
    testWidgets('cached season resets day and header offsets at width $width', (
      tester,
    ) async {
      final fixture = _Fixture();
      final previous = DateTime(fixture.today.year - 1);
      fixture.calendar = (_) async => fixture.days(List.generate(16, (i) => i + 1));
      final cached = await fixture.snapshots.load(previous);
      await _mount(tester, fixture, size: Size(width, 900));
      await tester.pumpAndSettle();

      final compact = width < 600;
      final bar = tester.widget<AppBar>(find.byType(AppBar));
      expect(bar.bottom != null, compact);
      final day = find.byKey(PageStorageKey('timeline-day-${fixture.today.weekday - 1}'));
      ScrollPosition dayPosition() => tester.state<ScrollableState>(
        find.descendant(of: day, matching: find.byType(Scrollable)).first,
      ).position;
      final tabs = find.byType(TabBar);
      final top = tester.getTopLeft(tabs).dy;
      final picker = find.byTooltip('切换放送季度');
      final open = tester.widget<InkWell>(
        find.descendant(of: picker, matching: find.byType(InkWell)),
      ).onTap!;
      await tester.drag(day, const Offset(0, -420));
      await tester.pumpAndSettle();
      expect(dayPosition().pixels, greaterThan(0));
      if (compact) {
        expect(tester.getTopLeft(tabs).dy, top);
        await tester.tap(picker);
      } else {
        expect(tester.getTopLeft(tabs).dy, lessThan(top));
        // The wide picker is offscreen while the week bar is pinned.
        open();
      }
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '冬季').at(1));
      await tester.pumpAndSettle();

      expect(fixture.controller.snapshot, same(cached));
      expect(fixture.calendarCalls, 2);
      expect(dayPosition().pixels, 0);
      expect(tester.getTopLeft(tabs).dy, top);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('fresh preloaded cache appears without another request', (
    tester,
  ) async {
    final fixture = _Fixture();
    final snapshot = await fixture.snapshots.load(fixture.now);
    fixture.calendar = (_) async => throw StateError('must use cache');
    await _mount(tester, fixture);

    expect(find.byType(LoadingIndicator), findsNothing);
    expect(find.text('番剧1'), findsOneWidget);
    expect(fixture.controller.snapshot, same(snapshot));
    expect(fixture.calendarCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('controller consumers cannot mutate the stored snapshot', (
    tester,
  ) async {
    final fixture = _Fixture();
    final snapshot = await fixture.snapshots.load(fixture.now);
    final encoded = snapshot.encode();
    await _mount(tester, fixture);
    final item = fixture.controller.bangumiCalendar.expand((day) => day).single;
    item.nameCn = '详情页刷新后的标题';
    item.ratingScore = 1;

    expect(snapshot.encode(), encoded);
    expect(
      fixture.snapshots
          .cached(fixture.now)!
          .calendar
          .expand((day) => day)
          .single
          .nameCn,
      '番剧1',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('stale cache stays visible while background refresh is pending', (
    tester,
  ) async {
    final fixture = _Fixture();
    fixture.now = fixture.today.subtract(const Duration(days: 1));
    final cached = await fixture.snapshots.load(fixture.today);
    fixture.now = fixture.today;
    final response = Completer<List<List<BangumiItem>>>();
    fixture.calendar = (_) => response.future;
    await _mount(tester, fixture);

    expect(find.byType(LoadingIndicator), findsNothing);
    expect(find.text('番剧1'), findsOneWidget);
    expect(find.textContaining('显示缓存时间表'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(response.isCompleted, isFalse);
    expect(fixture.controller.snapshot, same(cached));
    expect(fixture.calendarCalls, 2);
    response.complete(fixture.days([2]));
    await tester.pumpAndSettle();

    expect(find.text('番剧1'), findsNothing);
    expect(find.text('番剧2'), findsOneWidget);
    expect(find.textContaining('显示缓存时间表'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed supplements retain the list without diagnostic UI', (
    tester,
  ) async {
    final fixture = _Fixture();
    fixture.labels = (_) async => null;
    fixture.platforms = () async => null;
    await _mount(tester, fixture);
    await tester.pumpAndSettle();

    expect(find.text('番剧1'), findsOneWidget);
    expect(find.textContaining('暂时无法获取'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(find.text('本集信息待公布'), findsOneWidget);
    expect(find.text('平台时间未确认'), findsOneWidget);
    expect(find.byType(BangumiMirrorErrorWidget), findsNothing);
    expect(fixture.snapshots.cached(fixture.now), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'confirmed empty supplements show unpublished rather than failure',
    (tester) async {
      final fixture = _Fixture();
      await _mount(tester, fixture);
      await tester.pumpAndSettle();

      expect(find.text('番剧1'), findsOneWidget);
      expect(find.text('本集信息待公布'), findsOneWidget);
      expect(find.text('平台时间未确认'), findsOneWidget);
      expect(find.textContaining('暂时无法获取'), findsNothing);
      expect(fixture.controller.snapshot!.complete, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('valid empty calendar shows the empty state without an error', (
    tester,
  ) async {
    final fixture = _Fixture();
    fixture.calendar = (_) async => fixture.days([]);
    await _mount(tester, fixture);
    await tester.pumpAndSettle();

    expect(find.text('这一天暂无放送'), findsOneWidget);
    expect(find.byType(LoadingIndicator), findsNothing);
    expect(find.byType(BangumiMirrorErrorWidget), findsNothing);
    expect(find.text('时间表数据处理失败'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('calendar network failure exposes network guidance and retry', (
    tester,
  ) async {
    final fixture = _Fixture();
    fixture.calendar = (_) async => throw const NetworkException(
      type: NetworkExceptionType.connectionError,
      message: 'offline',
    );
    await _mount(tester, fixture);
    await tester.pumpAndSettle();

    expect(find.byType(BangumiMirrorErrorWidget), findsOneWidget);
    expect(find.text('暂时无法加载番剧'), findsOneWidget);
    expect(find.text('加速设置'), findsOneWidget);
    expect(find.text('时间表数据处理失败'), findsNothing);
    expect(find.text('这一天暂无放送'), findsNothing);
    fixture.calendar = (_) async => fixture.days();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('番剧1'), findsOneWidget);
    expect(find.byType(BangumiMirrorErrorWidget), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'malformed calendar uses the original failure surface without diagnostics',
    (tester) async {
      final fixture = _Fixture()..calendar = (_) async => [];
      await _mount(tester, fixture);
      await tester.pumpAndSettle();

      expect(find.text('时间表数据处理失败'), findsNothing);
      expect(find.text('请重试；详细原因已记录到错误日志。'), findsNothing);
      expect(find.byType(BangumiMirrorErrorWidget), findsOneWidget);
      expect(find.text('这一天暂无放送'), findsNothing);
      expect(fixture.controller.loadError, isA<FormatException>());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late completion after disposal never updates the disposed page',
    (tester) async {
      final fixture = _Fixture();
      final response = Completer<Map<String, String>?>();
      fixture.labels = (_) => response.future;
      await _mount(tester, fixture);
      expect(find.byType(LoadingIndicator), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      response.complete({});
      await tester.pump();
      await tester.pump();

      expect(find.byType(TimelinePage), findsNothing);
      expect(fixture.snapshots.cached(fixture.now), isNotNull);
      expect(tester.takeException(), isNull);
    },
  );
}
