import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/settings/player_settings.dart';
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
    dir = await Directory('tmp').createTemp('player-slider-');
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

  final cases = [
    ('默认倍速', SettingsKeys.defaultPlaySpeed, 1.0, 2.25, 2.25, 11),
    ('长按倍速', SettingsKeys.defaultShortcutForwardPlaySpeed, 2.0, 2.75, 2.75, 7),
    ('方向键跳转', SettingsKeys.arrowKeySkipTime, 5, 12.0, 12, 15),
    (
      '控制栏消失时间',
      SettingsKeys.playerControllerLayerDisappearTime,
      3000,
      4.5,
      4500,
      18,
    ),
  ];
  for (final scale in [1.0, 1.5]) {
    for (final (title, key, initial, _, _, divisions) in cases) {
      testWidgets(
        '$title keeps layout stable across all steps at scale $scale',
        (tester) async {
          tester.view.physicalSize = const Size(390, 1000);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.runAsync(() => GStorage.putSetting(key, initial));
          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: const PlayerSettingsPage(),
            ),
          );
          await tester.scrollUntilVisible(
            find.text(title),
            400,
            scrollable: find.byType(Scrollable).first,
          );
          final tile = find.ancestor(
            of: find.text(title),
            matching: find.byType(SettingsSliderTile),
          );
          final slider = find.descendant(
            of: tile,
            matching: find.byType(Slider),
          );
          final original = tester.widget<Slider>(slider);
          final tileSize = tester.getSize(tile);
          final titleSize = tester.getSize(find.text(title));
          final description = tester
              .widget<SettingsSliderTile>(tile)
              .description;
          final descriptionSize = description == null
              ? null
              : tester.getSize(find.byWidget(description));
          final label = tester.widget<SettingsSliderTile>(tile).valueLabel;
          final labelSize = tester.getSize(
            find.descendant(of: tile, matching: find.text(label)),
          );
          final sliderOffset =
              tester.getTopLeft(slider) - tester.getTopLeft(tile);
          tester.widget<Slider>(slider).onChangeStart!(original.value);
          await tester.pump();
          for (var i = 0; i <= divisions; i++) {
            final value =
                original.min + (original.max - original.min) * i / divisions;
            tester.widget<Slider>(slider).onChanged!(value);
            await tester.pump();
            expect(tester.getSize(tile), tileSize, reason: '$title at $value');
            expect(tester.getSize(find.text(title)), titleSize);
            final current = tester.widget<SettingsSliderTile>(tile);
            if (current.description != null) {
              expect(
                tester.getSize(find.byWidget(current.description!)),
                descriptionSize,
              );
            }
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
        },
      );
    }
  }

  for (final (title, key, initial, target, saved, divisions) in cases) {
    testWidgets('$title previews locally and saves once on release', (
      tester,
    ) async {
      await tester.runAsync(() => GStorage.putSetting(key, initial));
      await tester.pumpWidget(const MaterialApp(home: PlayerSettingsPage()));
      await tester.scrollUntilVisible(
        find.text(title),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      final tile = find.ancestor(
        of: find.text(title),
        matching: find.byType(SettingsSliderTile),
      );
      final slider = find.descendant(of: tile, matching: find.byType(Slider));
      final titleWidget = tester.widget(find.text('播放参数'));
      final writes = <void>[];
      final subscription = GStorage.watchSettings([key]).listen(writes.add);
      addTearDown(subscription.cancel);
      tester.widget<Slider>(slider).onChangeStart!(initial.toDouble());
      await tester.pump();
      final dragValue = target + .09;
      await tester.runAsync(() async {
        tester.widget<Slider>(slider).onChanged!(dragValue);
        await Future<void>.delayed(Duration.zero);
        await Hive.box('setting').flush();
      });
      await tester.pump();
      expect(tester.widget<Slider>(slider).value, dragValue);
      expect(tester.widget<Slider>(slider).divisions, isNull);
      expect(identical(tester.widget(find.text('播放参数')), titleWidget), isTrue);
      expect(writes, isEmpty);
      expect(GStorage.getSetting(key), initial);
      await tester.runAsync(() async {
        tester.widget<Slider>(slider).onChangeEnd!(dragValue);
        await Hive.box('setting').flush();
      });
      await tester.pumpAndSettle();
      expect(writes, hasLength(1));
      expect(GStorage.getSetting(key), saved);
      expect(tester.widget<Slider>(slider).divisions, divisions);
      expect(tester.widget<Slider>(slider).value, target);
      expect(tester.takeException(), isNull);
    });
  }
}
