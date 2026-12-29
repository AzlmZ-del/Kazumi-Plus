import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/search/search_controller.dart';
import 'package:kazumi/pages/search/search_page.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/modules/search/search_history_module.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/search_parser.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Collect implements ICollectRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _History implements ISearchHistoryRepository {
  @override
  List<SearchHistory> getAllHistories() => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controller extends SearchPageController {
  _Controller() : super(_Collect(), _History());
  String? submitted;
  @override
  Future<void> searchBangumi(String input, {String type = 'add'}) async {
    submitted = input;
  }
}

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Object? airDates(SearchDateRange? range) {
    final params = BangumiApi.buildBangumiSearchParams('', dateRange: range);
    return (params['filter'] as Map)['air_date'];
  }

  for (final (start, end, exclusiveEnd) in [
    ('2026-01-01', '2026-01-01', '2026-01-02'),
    ('2026-01-01', '2026-01-03', '2026-01-04'),
    ('2026-01-30', '2026-01-31', '2026-02-01'),
    ('2026-12-30', '2026-12-31', '2027-01-01'),
    ('2024-02-28', '2024-02-29', '2024-03-01'),
    ('2026-02-27', '2026-02-28', '2026-03-01'),
  ]) {
    test('custom dates include $end without changing display dates', () {
      final range = SearchDateRange(start: start, end: end);
      final query = SearchParser.fromFilterState(
        SearchFilterState(dateRange: range),
      );
      var current = query;
      for (var round = 0; round < 3; round++) {
        final parsed = SearchParser(current).toFilterState();
        expect(parsed.dateRange, range);
        final effective = parsed.effectiveDateRange!;
        expect(effective.start, start);
        expect(effective.end, exclusiveEnd);
        expect(airDates(effective), ['>=$start', '<$exclusiveEnd']);
        expect(parsed.dateRange!.end, end);
        current = SearchParser.fromFilterState(parsed);
        expect(current, query);
      }
    });
  }

  test('season ranges already have exclusive ends', () {
    for (final season in ['2026Q1', '2026Q2', '2026Q3', '2026Q4']) {
      final expected = SearchParser.seasonToDateRange(season)!;
      final range = SearchFilterState(season: season).effectiveDateRange;
      expect(range, expected);
      expect(airDates(range), ['>=${expected.start}', '<${expected.end}']);
    }
  });

  test('API builder keeps explicit exclusive bounds unchanged', () {
    const range = SearchDateRange(start: '2026-01-01', end: '2026-04-01');
    expect(airDates(range), ['>=2026-01-01', '<2026-04-01']);
  });

  test('absent or unparseable dates are left alone', () {
    expect(const SearchFilterState().effectiveDateRange, isNull);
    const invalid = SearchDateRange(start: '', end: 'invalid');
    expect(
      const SearchFilterState(dateRange: invalid).effectiveDateRange,
      invalid,
    );
  });

  late Directory directory;
  late PathProviderPlatform original;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('kazumi-r16-widget-');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });
  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = original;
    await directory.delete(recursive: true);
  });

  testWidgets('custom picker saves inclusive dates and reopens without drift', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _Controller();
    await tester.pumpWidget(
      MaterialApp(home: SearchPage(controller: controller)),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    const query = 'date:2026-01-01..2026-01-03';
    final range = DateTimeRange(
      start: DateTime(2026, 1, 1),
      end: DateTime(2026, 1, 3),
    );
    Future<void> openPicker() async {
      final custom = find.byTooltip('自定义日期');
      await tester.ensureVisible(custom);
      await tester.tap(custom);
      await tester.pumpAndSettle();
      final picker = tester.widget<DateRangePickerDialog>(
        find.byType(DateRangePickerDialog),
      );
      expect(picker.initialDateRange, range);
    }

    final input = find.descendant(
      of: find.byType(SearchBar), matching: find.byType(TextField),
    );
    await tester.enterText(input, query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    for (var round = 0; round < 2; round++) {
      await openPicker();
      Navigator.of(
        tester.element(find.byType(DateRangePickerDialog)),
      ).pop(range);
      await tester.pumpAndSettle();
      expect(find.textContaining('2026-01-01 至 2026-01-03'), findsWidgets);
    }
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(controller.submitted, query);
    final state = SearchParser(controller.submitted!).toFilterState();
    expect(state.dateRange!.end, '2026-01-03');
    expect(state.effectiveDateRange!.end, '2026-01-04');
    await tester.enterText(input, controller.submitted!);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await openPicker();
    Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
