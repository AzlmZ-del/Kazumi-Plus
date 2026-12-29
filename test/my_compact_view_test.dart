import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/my/watch_stats.dart';
import 'package:kazumi/pages/my/my_compact_view.dart';
import 'package:kazumi/pages/my/my_space_view.dart';

void main() {
  testWidgets('compact page shows weekly activity without a network entry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final today = DateTime(2026, 12, 24);
    final week = List.generate(7, (index) {
      final date = DateTime(today.year, today.month, today.day - 6 + index);
      return (date: date, episodes: index == 3 ? 2 : (index == 6 ? 3 : 0));
    });
    final opened = <MyDestination>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MyCompactView(
            stats: WatchStats(
              watchedBangumiCount: 2,
              watchedEpisodeCount: 5,
              downloadTaskCount: 4,
              week: week,
            ),
            ruleCount: 3,
            onOpen: opened.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('5'), findsOneWidget);
    expect(find.text('集'), findsOneWidget);
    expect(find.text('2 部番剧 · 5 集'), findsOneWidget);
    expect(find.text('4 集'), findsOneWidget);
    expect(find.text('3 条'), findsOneWidget);
    expect(find.text('网络'), findsNothing);

    await tester.tap(find.text('同步'));
    await tester.pumpAndSettle();
    expect(opened, [MyDestination.sync]);
    expect(tester.takeException(), isNull);
  });
}
