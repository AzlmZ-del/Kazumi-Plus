import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/settings/sync/bangumi_web_login_card.dart';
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
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    final root = await Directory('tmp').create(recursive: true);
    dir = await root.createTemp('web-login-slider-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(dir.path);
    Hive.init(dir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await dir.delete(recursive: true);
  });

  setUp(() async {
    await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
    await GStorage.putSetting(
      SettingsKeys.bangumiWebValidatedAt,
      DateTime.now().millisecondsSinceEpoch,
    );
    await GStorage.putSetting(SettingsKeys.bangumiWebValidatedOk, true);
    await GStorage.putSetting(SettingsKeys.bangumiWebValidateIntervalHours, 6);
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
  });

  for (final scale in [1.0, 1.5]) {
    testWidgets('interval label keeps layout stable at text scale $scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const Scaffold(
            body: SingleChildScrollView(child: BangumiWebLoginCard()),
          ),
        ),
      );
      await tester.tap(find.text('网页登录'));
      await tester.pumpAndSettle();
      final sliderFinder = find.byType(Slider);
      tester.widget<Slider>(sliderFinder).onChanged!(1);
      await tester.pump();
      final description = find.text('进页面时检查登录状态的间隔，超过就重新校验');
      final descriptionRect = tester.getRect(description);
      final tileSize = tester.getSize(find.byType(SettingsSliderTile));
      final labelSize = tester.getSize(find.text('1 小时'));
      for (final hours in [9.0, 10.0, 24.0, 1.0]) {
        tester.widget<Slider>(sliderFinder).onChanged!(hours);
        await tester.pump();
        expect(tester.getRect(description), descriptionRect);
        expect(tester.getSize(find.byType(SettingsSliderTile)), tileSize);
        expect(tester.takeException(), isNull);
      }
      expect(tester.getSize(find.text('1 小时')), labelSize);
    });
  }

  testWidgets(
    'interval paints ticks on a phone-width track while idle and dragging',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            sliderTheme: const SliderThemeData(
              // ignore: deprecated_member_use
              year2023: false,
              activeTickMarkColor: Colors.red,
              inactiveTickMarkColor: Colors.red,
            ),
          ),
          home: const Scaffold(
            body: RepaintBoundary(
              key: ValueKey('ticks-capture'),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 24),
                child: SingleChildScrollView(child: BangumiWebLoginCard()),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('网页登录'));
      await tester.pumpAndSettle();
      final slider = find.byType(Slider);
      await tester.ensureVisible(slider);
      await tester.pumpAndSettle();
      Future<void> expectVisibleTicks() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('ticks-capture')),
        );
        final y = boundary.globalToLocal(tester.getCenter(slider)).dy.floor();
        final count = await tester.runAsync(() async {
          final image = await boundary.toImage();
          final data = (await image.toByteData())!;
          var runs = 0;
          var previous = false;
          for (var x = 0; x < image.width; x++) {
            final offset = (y * image.width + x) * 4;
            final red =
                data.getUint8(offset) > 200 &&
                data.getUint8(offset + 1) < 100 &&
                data.getUint8(offset + 2) < 100;
            if (red && !previous) runs++;
            previous = red;
          }
          image.dispose();
          return runs;
        });
        expect(count, greaterThanOrEqualTo(22));
      }

      await expectVisibleTicks();
      final rect = tester.getRect(slider);
      final gesture = await tester.startGesture(rect.center);
      await tester.pump();
      await gesture.moveTo(Offset(rect.left + rect.width * .7, rect.center.dy));
      await tester.pump();
      await expectVisibleTicks();
      await tester.runAsync(() async {
        await gesture.up();
        await Hive.box('setting').flush();
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('interval tracks the pointer and persists only on release', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: BangumiWebLoginCard()),
        ),
      ),
    );
    await tester.tap(find.text('网页登录'));
    await tester.pumpAndSettle();

    final sliderFinder = find.byType(Slider);
    final cardHeader = tester.widget(find.text('网页登录'));
    final writes = <void>[];
    final subscription = GStorage.watchSettings([
      SettingsKeys.bangumiWebValidateIntervalHours,
    ]).listen(writes.add);
    addTearDown(subscription.cancel);

    await tester.ensureVisible(sliderFinder);
    final rect = tester.getRect(sliderFinder);
    final gesture = await tester.startGesture(
      Offset(rect.left + rect.width * 5 / 23, rect.center.dy),
    );
    await tester.pump();
    await gesture.moveTo(Offset(rect.left + rect.width * .7, rect.center.dy));
    await tester.pump();
    final slider = tester.widget<Slider>(sliderFinder);
    expect(slider.divisions, isNull);
    expect(slider.value, closeTo(1 + 23 * .7, .1));
    expect(find.text('${slider.value.round()} 小时'), findsOneWidget);
    expect(identical(tester.widget(find.text('网页登录')), cardHeader), isTrue);
    expect(writes, isEmpty);
    expect(
      GStorage.getSetting(SettingsKeys.bangumiWebValidateIntervalHours),
      6,
    );

    await gesture.moveTo(Offset(rect.right - rect.width * .1, rect.center.dy));
    await tester.pump();
    expect(tester.widget<Slider>(sliderFinder).value, closeTo(21.7, .1));
    expect(writes, isEmpty);
    final finalHours = tester.widget<Slider>(sliderFinder).value.round();

    await tester.runAsync(() async {
      await gesture.up();
      await Hive.box('setting').flush();
    });
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    expect(
      GStorage.getSetting(SettingsKeys.bangumiWebValidateIntervalHours),
      finalHours,
    );
    expect(tester.widget<Slider>(sliderFinder).value, finalHours.toDouble());
    expect(tester.widget<Slider>(sliderFinder).divisions, 23);

    await tester.runAsync(() async {
      await GStorage.putSetting(
        SettingsKeys.bangumiWebValidateIntervalHours,
        1,
      );
      GStorage.notifySettingsReloaded();
    });
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(sliderFinder).value, 1);
    expect(find.text('1 小时'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
