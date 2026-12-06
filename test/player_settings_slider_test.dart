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
      await tester.runAsync(() async {
        tester.widget<Slider>(slider).onChanged!(target);
        await Future<void>.delayed(Duration.zero);
        await Hive.box('setting').flush();
      });
      await tester.pump();
      expect(tester.widget<Slider>(slider).value, target);
      expect(tester.widget<Slider>(slider).divisions, divisions);
      expect(identical(tester.widget(find.text('播放参数')), titleWidget), isTrue);
      expect(writes, isEmpty);
      expect(GStorage.getSetting(key), initial);
      await tester.runAsync(() async {
        tester.widget<Slider>(slider).onChangeEnd!(target);
        await Hive.box('setting').flush();
      });
      await tester.pumpAndSettle();
      expect(writes, hasLength(1));
      expect(GStorage.getSetting(key), saved);
      expect(tester.takeException(), isNull);
    });
  }
}
