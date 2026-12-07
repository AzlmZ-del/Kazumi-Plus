import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/pages/settings/displaymode_settings.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_display_mode');
  const auto = {'id': 0, 'width': 0, 'height': 0, 'refreshRate': 0.0};
  const low = {'id': 1, 'width': 1080, 'height': 2400, 'refreshRate': 60.0};
  const high = {'id': 2, 'width': 1080, 'height': 2400, 'refreshRate': 120.0};
  const savedHigh = '#2 1080x2400 @ 120Hz';
  late Directory root;
  late PathProviderPlatform originalPaths;
  late List<String> calls;
  late Map<String, Object> nativePreferred;
  String? failMethod;
  Completer<void>? gate;
  String? gateMethod;

  setUpAll(() async {
    originalPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('kazumi-display-r17-');
    PathProviderPlatform.instance = _Paths(root.path);
    Hive.init(root.path);
    await GStorage.init();
  });
  setUp(() async {
    calls = [];
    nativePreferred = auto;
    failMethod = null;
    gate = null;
    gateMethod = null;
    await GStorage.putSetting(SettingsKeys.displayMode, savedHigh);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == gateMethod) await gate!.future;
          if (call.method == failMethod) {
            throw PlatformException(code: 'synthetic-failure');
          }
          switch (call.method) {
            case 'getSupportedModes':
              return [low, high];
            case 'setPreferredMode':
              nativePreferred = switch ((call.arguments as Map)['mode']) {
                2 => high,
                1 => low,
                _ => auto,
              };
              return null;
            case 'getPreferredMode':
              return nativePreferred;
            case 'getActiveMode':
              return low;
          }
          throw StateError('Unexpected method ${call.method}');
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await root.delete(recursive: true);
  });

  Future<void> drain(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump();
  }

  Future<void> open(WidgetTester tester) async {
    await tester.runAsync(
      () => tester.pumpWidget(const MaterialApp(home: SetDisplayMode())),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await drain(tester);
  }

  SettingsRadioSection<DisplayMode> section(WidgetTester tester) =>
      tester.widget(
        find.byWidgetPredicate((w) => w is SettingsRadioSection<DisplayMode>),
      );

  testWidgets(
    'restores saved mode before reading or persisting native preference',
    (tester) async {
      gateMethod = 'setPreferredMode';
      gate = Completer<void>();
      await open(tester);
      expect(calls, ['getSupportedModes', 'setPreferredMode']);
      expect(find.byType(LoadingIndicator), findsOneWidget);
      expect(GStorage.getSetting(SettingsKeys.displayMode), savedHigh);
      await tester.runAsync(() async {
        gate!.complete();
      });
      await drain(tester);
      expect(calls, [
        'getSupportedModes',
        'setPreferredMode',
        'getPreferredMode',
        'getActiveMode',
      ]);
      expect(section(tester).groupValue!.id, 2);
      expect(GStorage.getSetting(SettingsKeys.displayMode), savedHigh);
      expect(tester.takeException(), isNull);
    },
  );

  for (final saved in <String?>[null, '#99 1440x3200 @ 120Hz']) {
    testWidgets(
      'missing or unsupported stored mode falls back to auto ($saved)',
      (tester) async {
        await tester.runAsync(
          () => GStorage.putSetting(SettingsKeys.displayMode, saved),
        );
        await open(tester);
        expect(section(tester).groupValue, DisplayMode.auto);
        expect(nativePreferred['id'], 0);
        expect(
          GStorage.getSetting(SettingsKeys.displayMode),
          DisplayMode.auto.toString(),
        );
        expect(find.text('自动'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final method in [
    'getSupportedModes',
    'setPreferredMode',
    'getPreferredMode',
    'getActiveMode',
  ]) {
    testWidgets('$method failure preserves storage and can retry', (
      tester,
    ) async {
      failMethod = method;
      await open(tester);
      expect(find.byType(GeneralErrorWidget), findsOneWidget);
      expect(find.byType(LoadingIndicator), findsNothing);
      expect(GStorage.getSetting(SettingsKeys.displayMode), savedHigh);
      expect(tester.takeException(), isNull);
      failMethod = null;
      await tester.runAsync(() async {
        tester
            .widget<GeneralErrorWidget>(find.byType(GeneralErrorWidget))
            .onRetry!();
      });
      await drain(tester);
      expect(find.byType(GeneralErrorWidget), findsNothing);
      expect(section(tester).groupValue!.id, 2);
      expect(GStorage.getSetting(SettingsKeys.displayMode), savedHigh);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'manual selection serializes reads and rejects duplicate callbacks',
    (tester) async {
      await open(tester);
      final callback = section(tester).onChanged;
      calls.clear();
      gateMethod = 'setPreferredMode';
      gate = Completer<void>();
      await tester.runAsync(() async {
        callback(
          const DisplayMode(id: 1, width: 1080, height: 2400, refreshRate: 60),
        );
        callback(DisplayMode.auto);
      });
      await tester.pump();
      expect(calls, ['setPreferredMode']);
      expect(GStorage.getSetting(SettingsKeys.displayMode), savedHigh);
      await tester.runAsync(() async {
        gate!.complete();
      });
      await drain(tester);
      expect(calls, ['setPreferredMode', 'getPreferredMode', 'getActiveMode']);
      expect(section(tester).groupValue!.id, 1);
      expect(
        GStorage.getSetting(SettingsKeys.displayMode),
        '#1 1080x2400 @ 60Hz',
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final method in [
    'getSupportedModes',
    'setPreferredMode',
    'getPreferredMode',
    'getActiveMode',
  ]) {
    testWidgets(
      'leaving during $method prevents later persistence and UI updates',
      (tester) async {
        gateMethod = method;
        gate = Completer<void>();
        await open(tester);
        expect(calls.last, method);
        await tester.pumpWidget(const SizedBox.shrink());
        final count = calls.length;
        await tester.runAsync(() async {
          gate!.complete();
        });
        await drain(tester);
        expect(calls, hasLength(count));
        expect(GStorage.getSetting(SettingsKeys.displayMode), savedHigh);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
