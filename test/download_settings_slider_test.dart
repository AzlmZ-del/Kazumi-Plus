import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/settings/smooth_stepped_slider.dart';
import 'package:kazumi/pages/settings/download_settings.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late PathProviderPlatform original;
  setUpAll(() async {
    dir = await Directory('tmp').createTemp('download-slider-');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(dir.path);
    Hive.init(dir.path);
    await GStorage.init();
  });
  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = original;
    await dir.delete(recursive: true);
  });

  for (final scale in [1.0, 1.5]) {
    for (final (title, key, max) in [
      ('同时下载集数', SettingsKeys.downloadParallelEpisodes, 10),
      ('分片并发数', SettingsKeys.downloadParallelSegments, 16),
    ]) {
      testWidgets('$title keeps layout stable at scale $scale', (tester) async {
        tester.view.physicalSize = const Size(390, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() => GStorage.putSetting(key, 1));
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const DownloadSettingsPage(),
          ),
        );
        await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        final tile = find.ancestor(
          of: find.text(title),
          matching: find.byType(SettingsSliderTile),
        );
        final slider = find.descendant(of: tile, matching: find.byType(Slider));
        final original = tester.widget<SettingsSliderTile>(tile);
        final tileSize = tester.getSize(tile);
        final descriptionSize = tester.getSize(
          find.byWidget(original.description!),
        );
        final labelSize = tester.getSize(
          find.descendant(of: tile, matching: find.text(original.valueLabel)),
        );
        final sliderOffset =
            tester.getTopLeft(slider) - tester.getTopLeft(tile);
        tester.widget<Slider>(slider).onChangeStart!(1);
        await tester.pump();
        for (var value = 1; value <= max; value++) {
          tester.widget<Slider>(slider).onChanged!(value.toDouble());
          await tester.pump();
          final current = tester.widget<SettingsSliderTile>(tile);
          expect(tester.getSize(tile), tileSize);
          expect(
            tester.getSize(find.byWidget(current.description!)),
            descriptionSize,
          );
          expect(
            tester.getSize(
              find.descendant(
                of: tile,
                matching: find.text(current.valueLabel),
              ),
            ),
            labelSize,
          );
          expect(
            tester.getTopLeft(slider) - tester.getTopLeft(tile),
            sliderOffset,
          );
          expect(tester.takeException(), isNull);
        }
      });
    }
  }

  for (final count in [1, 128]) {
    testWidgets(
      'segment label accepts $count and restores it after reopening',
      (tester) async {
        await tester.runAsync(
          () => GStorage.putSetting(SettingsKeys.downloadParallelSegments, 8),
        );
        await tester.pumpWidget(
          const MaterialApp(home: DownloadSettingsPage()),
        );
        await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        final segmentTile = find.ancestor(
          of: find.text('分片并发数'),
          matching: find.byType(SettingsSliderTile),
        );
        final originalTileSize = tester.getSize(segmentTile);
        final originalLabelSize = tester.getSize(find.text('8 个'));
        await tester.runAsync(() => tester.tap(find.text('8 个')));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          tester.widget<TextFormField>(find.byType(TextFormField)).initialValue,
          '8',
        );
        await tester.enterText(find.byType(TextFormField), '$count');
        await tester.runAsync(() async {
          await tester.tap(find.text('确定'));
          await Future<void>.delayed(Duration.zero);
          await Hive.box('setting').flush();
        });
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();
        expect(
          GStorage.getSetting(SettingsKeys.downloadParallelSegments),
          count,
        );
        expect(find.text('$count 个'), findsOneWidget);
        expect(tester.getSize(segmentTile), originalTileSize);
        expect(tester.getSize(find.text('$count 个')), originalLabelSize);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          const MaterialApp(home: DownloadSettingsPage()),
        );
        await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        expect(find.text('$count 个'), findsOneWidget);
        final tile = find.ancestor(
          of: find.text('分片并发数'),
          matching: find.byType(SettingsSliderTile),
        );
        final slider = find.descendant(of: tile, matching: find.byType(Slider));
        expect(tester.widget<Slider>(slider).max, 16);
        expect(
          tester.widget<Slider>(slider).value,
          count.clamp(1, 16).toDouble(),
        );
        expect(
          GStorage.getSetting(SettingsKeys.downloadParallelSegments),
          count,
        );
        if (count > 16) {
          tester.widget<Slider>(slider).onChangeStart!(16);
          await tester.pump();
          tester.widget<Slider>(slider).onChanged!(14.8);
          await tester.pump();
          await tester.runAsync(() async {
            tester.widget<Slider>(slider).onChangeEnd!(14.8);
            await Hive.box('setting').flush();
          });
          await tester.pumpAndSettle();
          expect(
            GStorage.getSetting(SettingsKeys.downloadParallelSegments),
            15,
          );
          expect(find.text('15 个'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'segment input rejects invalid values and cancellation preserves the setting',
    (tester) async {
      await tester.runAsync(
        () => GStorage.putSetting(SettingsKeys.downloadParallelSegments, 8),
      );
      await tester.pumpWidget(const MaterialApp(home: DownloadSettingsPage()));
      await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('8 个')));
      await tester.pumpAndSettle();
      for (final input in ['', '0', '-1', '129', '1.5', 'abc']) {
        await tester.enterText(find.byType(TextFormField), input);
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(find.text('请输入 1–128 的整数'), findsOneWidget);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(GStorage.getSetting(SettingsKeys.downloadParallelSegments), 8);
      }
      await tester.enterText(find.byType(TextFormField), '64');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(GStorage.getSetting(SettingsKeys.downloadParallelSegments), 8);
      expect(find.text('8 个'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final (title, key, target, saved, divisions) in [
    ('同时下载集数', SettingsKeys.downloadParallelEpisodes, 9.8, 10, 9),
    ('分片并发数', SettingsKeys.downloadParallelSegments, 15.8, 16, 15),
  ]) {
    testWidgets('$title previews continuously and saves one snapped integer', (
      tester,
    ) async {
      await tester.runAsync(() => GStorage.putSetting(key, 1));
      await tester.pumpWidget(const MaterialApp(home: DownloadSettingsPage()));
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pumpAndSettle();
      final tile = find.ancestor(
        of: find.text(title),
        matching: find.byType(SettingsSliderTile),
      );
      final slider = find.descendant(of: tile, matching: find.byType(Slider));
      expect(
        find.descendant(of: tile, matching: find.byType(SmoothSteppedSlider)),
        findsOneWidget,
      );
      final heading = tester.widget(find.text('并发设置'));
      final writes = <void>[];
      final subscription = GStorage.watchSettings([key]).listen(writes.add);
      addTearDown(subscription.cancel);
      tester.widget<Slider>(slider).onChangeStart!(1);
      await tester.pump();
      tester.widget<Slider>(slider).onChanged!(target);
      await tester.pump();
      expect(tester.widget<Slider>(slider).divisions, isNull);
      expect(tester.widget<Slider>(slider).value, target);
      expect(identical(tester.widget(find.text('并发设置')), heading), isTrue);
      expect(writes, isEmpty);
      expect(GStorage.getSetting(key), 1);
      await tester.runAsync(() async {
        tester.widget<Slider>(slider).onChangeEnd!(target);
        await Hive.box('setting').flush();
      });
      await tester.pumpAndSettle();
      expect(writes, hasLength(1));
      expect(GStorage.getSetting(key), saved);
      expect(tester.widget<Slider>(slider).value, saved.toDouble());
      expect(tester.widget<Slider>(slider).divisions, divisions);
      expect(tester.takeException(), isNull);
    });
  }
}
