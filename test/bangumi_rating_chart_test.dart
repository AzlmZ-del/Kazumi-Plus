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
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/services/storage/storage.dart';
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

BangumiItem _item(int countLength) => BangumiItem(
      id: 123,
      type: 2,
      name: 'Anime',
      nameCn: '测试番剧',
      summary: '简介',
      airDate: '2026-01-01',
      airWeekday: 4,
      rank: 100,
      images: {'large': ''},
      tags: [],
      alias: [],
      ratingScore: 7,
      votes: countLength * 10,
      votesCount: List.filled(countLength, 10),
      info: '',
    );

void main() {
  late Directory directory;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    directory = await Directory('tmp').createTemp('rating_chart_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.absolute.path);
    Hive.init(directory.absolute.path);
    await GStorage.init();
    final collectController = CollectController(CollectCrudRepository());
    bootstrapModule(
      createModule(register: (c) {
        c.addInstance<CollectController>(collectController);
      }),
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

  for (final length in [0, 9, 10]) {
    testWidgets('pads $length vote buckets and highlights personal rating',
        (tester) async {
      final theme = ThemeData();
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 220,
            child: BangumiRatingChart(
              bangumiItem: _item(length),
              personalRating: 8,
            ),
          ),
        ),
      ));
      await tester.pump();

      final data = tester.widget<BarChart>(find.byType(BarChart)).data;
      expect(data.barGroups, hasLength(10));
      for (var i = 0; i < 10; i++) {
        final rod = data.barGroups[i].barRods.single;
        expect(rod.toY, i < length ? 10 : 0);
        expect(rod.color,
            i == 7 ? theme.colorScheme.tertiary : theme.disabledColor);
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
      testWidgets('renders $length vote buckets in a $width dp info card',
          (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 800);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final item = _item(length);
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: BangumiInfoCardV(
              bangumiItem: item,
              personalRating: 8,
              isLoading: false,
              showRating: true,
            ),
          ),
        ));
        await tester.pump();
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
}
