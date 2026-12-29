import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/settings/smooth_stepped_slider.dart';
import 'package:kazumi/pages/settings/download_settings.dart';
import 'package:kazumi/pages/settings/player_settings.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

Future<void> _pumpPage(
  WidgetTester tester,
  Widget page, {
  double? scale,
}) async {
  if (scale != null) {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }
  await tester.pumpWidget(
    MaterialApp(
      builder: scale == null
          ? null
          : (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
      home: page,
    ),
  );
  if (page is DownloadSettingsPage) {
    await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }
}

Finder _tile(String title) => find.ancestor(
  of: find.text(title),
  matching: find.byType(SettingsSliderTile),
);

Future<void> _release(WidgetTester tester, Finder slider, double value) async {
  await tester.runAsync(() async {
    tester.widget<Slider>(slider).onChangeEnd!(value);
    await Hive.box('setting').flush();
  });
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late PathProviderPlatform original;
  setUpAll(() async {
    dir = await Directory('tmp').createTemp('settings-slider-');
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

  for (final (page, cases) in [
    (
      const PlayerSettingsPage(),
      [
        ('默认倍速', SettingsKeys.defaultPlaySpeed, 1.0, 2.34, 2.25, 2.25, 11),
        (
          '长按倍速',
          SettingsKeys.defaultShortcutForwardPlaySpeed,
          2.0,
          2.84,
          2.75,
          2.75,
          7,
        ),
        ('方向键跳转', SettingsKeys.arrowKeySkipTime, 5, 12.09, 12.0, 12, 15),
        (
          '控制栏停留时间',
          SettingsKeys.playerControllerLayerDisappearTime,
          3000,
          4.59,
          4.5,
          4500,
          18,
        ),
      ],
    ),
    (
      const DownloadSettingsPage(),
      [
        ('同时下载集数', SettingsKeys.downloadParallelEpisodes, 1, 9.8, 10.0, 10, 9),
        ('分片并发数', SettingsKeys.downloadParallelSegments, 1, 15.8, 16.0, 16, 15),
      ],
    ),
  ]) {
    for (final (title, key, initial, drag, snapped, saved, divisions)
        in cases) {
      final tile = _tile(title);
      final slider = find.descendant(of: tile, matching: find.byType(Slider));
      Future<void> open(WidgetTester tester, {double? scale}) async {
        await tester.runAsync(() => GStorage.putSetting(key, initial));
        await _pumpPage(tester, page, scale: scale);
        if (page is PlayerSettingsPage) {
          await tester.scrollUntilVisible(
            find.text(title),
            400,
            scrollable: find.byType(Scrollable).first,
          );
        }
      }

      for (final scale in [1.0, 1.5]) {
        testWidgets(
          '$title keeps layout stable across all steps at scale $scale',
          (tester) async {
            await open(tester, scale: scale);
            final original = tester.widget<Slider>(slider);
            if (page is DownloadSettingsPage) {
              expect(
                tester.widget<SettingsSliderTile>(tile).description,
                isNotNull,
              );
              expect(original.min, 1);
              expect(original.max, snapped);
            }
            Record layout() {
              final current = tester.widget<SettingsSliderTile>(tile);
              final description = current.description;
              return (
                tile: tester.getSize(tile),
                title: tester.getSize(find.text(title)),
                description: description == null
                    ? null
                    : tester.getSize(find.byWidget(description)),
                label: tester.getSize(
                  find.descendant(
                    of: tile,
                    matching: find.text(current.valueLabel),
                  ),
                ),
                slider: tester.getTopLeft(slider) - tester.getTopLeft(tile),
              );
            }

            final before = layout();
            original.onChangeStart!(original.value);
            await tester.pump();
            for (var i = 0; i <= divisions; i++) {
              final value =
                  original.min + (original.max - original.min) * i / divisions;
              tester.widget<Slider>(slider).onChanged!(value);
              await tester.pump();
              expect(layout(), before, reason: '$title at $value');
              expect(tester.takeException(), isNull);
            }
          },
        );
      }

      testWidgets('$title previews locally and saves once on release', (
        tester,
      ) async {
        await open(tester);
        expect(
          find.descendant(of: tile, matching: find.byType(SmoothSteppedSlider)),
          findsOneWidget,
        );
        final section = find.ancestor(
          of: tile,
          matching: find.byType(SettingsSection),
        );
        final originalSection = tester.widget(section);
        final writes = <void>[];
        final subscription = GStorage.watchSettings([key]).listen(writes.add);
        addTearDown(subscription.cancel);
        final original = tester.widget<Slider>(slider);
        original.onChangeStart!(original.value);
        await tester.pump();
        await tester.runAsync(() async {
          tester.widget<Slider>(slider).onChanged!(drag);
          await Future<void>.delayed(Duration.zero);
          await Hive.box('setting').flush();
        });
        await tester.pump();
        expect(tester.widget<Slider>(slider).divisions, isNull);
        expect(tester.widget<Slider>(slider).value, drag);
        expect(tester.widget(section), same(originalSection));
        expect(writes, isEmpty);
        expect(GStorage.getSetting(key), initial);
        await _release(tester, slider, drag);
        expect(writes, hasLength(1));
        expect(GStorage.getSetting(key), saved);
        expect(tester.widget<Slider>(slider).value, snapped);
        expect(tester.widget<Slider>(slider).divisions, divisions);
        expect(tester.takeException(), isNull);
      });
    }
  }

  const segments = SettingsKeys.downloadParallelSegments;
  final segmentTile = _tile('分片并发数');
  final field = find.byType(TextFormField);
  Future<({Size tile, Size label})> openSegmentInput(
    WidgetTester tester,
  ) async {
    await tester.runAsync(() => GStorage.putSetting(segments, 8));
    await _pumpPage(tester, const DownloadSettingsPage());
    final label = find.text('8 个');
    final sizes = (
      tile: tester.getSize(segmentTile),
      label: tester.getSize(label),
    );
    await tester.runAsync(() => tester.tap(label));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.widget<TextFormField>(field).initialValue, '8');
    return sizes;
  }

  for (final count in [1, 128]) {
    testWidgets(
      'segment label accepts $count and restores it after reopening',
      (tester) async {
        final before = await openSegmentInput(tester);
        await tester.enterText(field, '$count');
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
        expect(GStorage.getSetting(segments), count);
        expect(find.text('$count 个'), findsOneWidget);
        expect(tester.getSize(segmentTile), before.tile);
        expect(tester.getSize(find.text('$count 个')), before.label);
        await tester.pumpWidget(const SizedBox());
        await _pumpPage(tester, const DownloadSettingsPage());
        expect(find.text('$count 个'), findsOneWidget);
        final slider = find.descendant(
          of: segmentTile,
          matching: find.byType(Slider),
        );
        expect(tester.widget<Slider>(slider).max, 16);
        expect(
          tester.widget<Slider>(slider).value,
          count.clamp(1, 16).toDouble(),
        );
        expect(GStorage.getSetting(segments), count);
        if (count > 16) {
          tester.widget<Slider>(slider).onChangeStart!(16);
          await tester.pump();
          tester.widget<Slider>(slider).onChanged!(14.8);
          await tester.pump();
          await _release(tester, slider, 14.8);
          expect(GStorage.getSetting(segments), 15);
          expect(find.text('15 个'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'segment input rejects invalid values and cancellation preserves the setting',
    (tester) async {
      await openSegmentInput(tester);
      for (final input in ['', '0', '-1', '129', '1.5', 'abc']) {
        await tester.enterText(field, input);
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(find.text('请输入 1–128 的整数'), findsOneWidget);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(GStorage.getSetting(segments), 8);
      }
      await tester.enterText(field, '64');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(GStorage.getSetting(segments), 8);
      expect(find.text('8 个'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
