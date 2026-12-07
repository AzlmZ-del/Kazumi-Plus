import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/search/search_controller.dart';
import 'package:kazumi/pages/search/search_page.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/modules/search/search_history_module.dart';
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
    await tester.enterText(
      find.byType(TextField).first,
      'date:2026-01-01..2026-01-03',
    );
    await tester.tap(find.text('按条件查找'));
    await tester.pumpAndSettle();
    for (var round = 0; round < 2; round++) {
      final custom = find.text('自定义日期');
      await tester.ensureVisible(custom);
      await tester.tap(custom);
      await tester.pumpAndSettle();
      final picker = tester.widget<DateRangePickerDialog>(
        find.byType(DateRangePickerDialog),
      );
      expect(picker.initialDateRange!.start, DateTime(2026, 1, 1));
      expect(picker.initialDateRange!.end, DateTime(2026, 1, 3));
      Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop(
        DateTimeRange(start: DateTime(2026, 1, 1), end: DateTime(2026, 1, 3)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('2026-01-01 至 2026-01-03'), findsWidgets);
    }
    await tester.tap(find.text('查看结果'));
    await tester.pumpAndSettle();
    expect(controller.submitted, 'date:2026-01-01..2026-01-03');
    final state = SearchParser(controller.submitted!).toFilterState();
    expect(state.dateRange!.end, '2026-01-03');
    expect(state.effectiveDateRange!.end, '2026-01-04');
    await tester.tap(find.byTooltip('筛选番剧'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('自定义日期'));
    await tester.tap(find.text('自定义日期'));
    await tester.pumpAndSettle();
    final picker = tester.widget<DateRangePickerDialog>(
      find.byType(DateRangePickerDialog),
    );
    expect(picker.initialDateRange!.end, DateTime(2026, 1, 3));
    Navigator.of(tester.element(find.byType(DateRangePickerDialog))).pop();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
