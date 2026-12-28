import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';
import 'package:kazumi/pages/player/super_resolution_dialog.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.directory);
  final String directory;

  @override
  Future<String?> getApplicationSupportPath() async => directory;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('stored shader values preserve compatibility and reject unknown values', () {
    expect(SuperResolutionMode.fromStorageValue(-1), SuperResolutionMode.off);
    expect(
      SuperResolutionMode.fromStorageValue(4),
      SuperResolutionMode.sharpen,
    );
    for (final mode in SuperResolutionMode.values) {
      expect(SuperResolutionMode.fromStorageValue(mode.storageValue), mode);
    }
    expect(SuperResolutionShader.fromStorageValue(1), SuperResolutionShader.fragment);
    expect(SuperResolutionShader.fromStorageValue(-1), SuperResolutionShader.fragment);
    expect(SuperResolutionShader.fromStorageValue(2),
        Platform.isWindows || Platform.isLinux || Platform.isAndroid
            ? SuperResolutionShader.compute
            : SuperResolutionShader.fragment);
  });

  test('both compute chains reference complete bundled shader assets', () {
    for (final chain in [
      mpvAnime4KShadersCompute, mpvAnime4KShadersLiteCompute,
      mpvAnime4KShadersComputeMobile, mpvAnime4KShadersLiteComputeMobile,
    ]) {
      expect(chain.first, 'Anime4K_Clamp_Highlights.glsl');
      for (final name in chain) {
        final file = File('assets/shaders/$name');
        expect(file.existsSync(), isTrue, reason: name);
        if (name.contains('_Compute')) {
          expect(file.readAsStringSync(), contains('//!COMPUTE'));
        }
      }
    }
    expect(mpvAnime4KShadersComputeMobile,
        contains('Anime4K_Restore_CNN_VL_Compute_Mobile.glsl'));
    expect(mpvAnime4KShadersLiteComputeMobile, containsAll([
      'Anime4K_Restore_CNN_M_Compute_Mobile.glsl',
      'Anime4K_Restore_CNN_S_Compute_Mobile.glsl',
    ]));
    expect(mpvAnime4KShadersCompute, contains('Anime4K_Restore_CNN_VL_Compute.glsl'));
    expect(mpvAnime4KShadersLiteCompute, containsAll([
      'Anime4K_Restore_CNN_M_Compute.glsl', 'Anime4K_Restore_CNN_S_Compute.glsl',
    ]));
  });

  test(
    'restore-only mode uses only the bundled S shader for every shader type',
    () {
      final chains = {
        'Anime4K_Restore_CNN_S.glsl': mpvAnime4KShadersSharpen,
        'Anime4K_Restore_CNN_S_Compute.glsl': mpvAnime4KShadersSharpenCompute,
        'Anime4K_Restore_CNN_S_Compute_Mobile.glsl':
            mpvAnime4KShadersSharpenComputeMobile,
      };
      for (final entry in chains.entries) {
        expect(entry.value, [entry.key]);
        final file = File('assets/shaders/${entry.key}');
        expect(file.existsSync(), isTrue, reason: entry.key);
        if (entry.key.contains('_Compute')) {
          expect(file.readAsStringSync(), contains('//!COMPUTE'));
        }
      }
    },
  );

  test('refreshes stale shader assets and leaves current files untouched', () async {
    final root = await Directory.systemTemp.createTemp('kazumi-shader-assets-');
    final previousLevel = Logger.level;
    final original = PathProviderPlatform.instance;
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      Logger.level = previousLevel;
      await root.delete(recursive: true);
    });
    Logger.level = Level.off;
    PathProviderPlatform.instance = _TestPaths(root.path);
    final output = await Directory(p.join(root.path, 'anime_shaders')).create();
    File shader(String name) => File(p.join(output.path, name));
    final stale = shader('Anime4K_Restore_CNN_M_Compute.glsl');
    final custom = shader('user-custom.glsl');
    await stale.writeAsString('obsolete shader');
    await custom.writeAsString('keep custom');
    final service = ShaderAssetService();
    await service.copyShadersToExternalDirectory();
    expect(await custom.readAsString(), 'keep custom');
    for (final size in ['S', 'M', 'VL']) {
      for (final suffix in ['', '_Mobile']) {
        final name = 'Anime4K_Restore_CNN_${size}_Compute$suffix.glsl';
        final bundled = await rootBundle.load('assets/shaders/$name');
        expect(await shader(name).readAsBytes(),
            bundled.buffer.asUint8List(bundled.offsetInBytes, bundled.lengthInBytes),
            reason: name);
      }
    }
    await stale.setLastModified(DateTime(2020));
    final modified = await stale.lastModified();
    await service.copyShadersToExternalDirectory();
    expect(await stale.lastModified(), modified);
  });

  Future<void> openDialog(WidgetTester tester,
      {required ValueChanged<SuperResolutionSelection?> result,
      SuperResolutionMode mode = SuperResolutionMode.off}) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Scaffold(body: TextButton(onPressed: () async {
        result(await showDialog<SuperResolutionSelection>(context: context,
            builder: (_) => SuperResolutionDialog(
                mode: mode,
                shader: SuperResolutionShader.fragment)));
      }, child: const Text('open')));
    })));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('apply returns both selections and warns for quality mode', (tester) async {
    SuperResolutionSelection? selection;
    await openDialog(tester, result: (value) => selection = value);
    expect(find.text('图形性能不足时可能卡顿'), findsNothing);
    await tester.tap(find.text('质量档'));
    await tester.pumpAndSettle();
    expect(find.text('图形性能不足时可能卡顿'), findsOneWidget);
    if (SuperResolutionShader.selectable) {
      await tester.tap(find.text('计算着色器'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(selection, (SuperResolutionMode.quality,
        SuperResolutionShader.selectable
            ? SuperResolutionShader.compute
            : SuperResolutionShader.fragment));
    expect(tester.takeException(), isNull);
  });

  testWidgets('quality warning remains visible for an existing quality selection', (tester) async {
    await openDialog(tester, mode: SuperResolutionMode.quality, result: (_) {});
    expect(find.text('图形性能不足时可能卡顿'), findsOneWidget);
    await tester.tap(find.text('效率档'));
    await tester.pumpAndSettle();
    expect(find.text('图形性能不足时可能卡顿'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  for (final width in [599.0, 600.0, 850.0]) {
    testWidgets('compact layout switches groups at width boundary ($width)', (tester) async {
      tester.view.physicalSize = Size(width, 390);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await openDialog(tester, result: (_) {});
      if (SuperResolutionShader.selectable) {
        final mode = tester.getTopLeft(find.text('档位'));
        final shader = tester.getTopLeft(find.text('着色器'));
        final sideBySide = width >= LayoutBreakpoint.compact['width']!;
        expect((mode.dy - shader.dy).abs() < 1, sideBySide);
        if (sideBySide) expect(shader.dx, greaterThan(mode.dx));
      }
      await tester.ensureVisible(find.text('应用'));
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('cancel discards edited choices', (tester) async {
    var completed = false;
    SuperResolutionSelection? selection;
    await openDialog(tester, result: (value) {
      completed = true;
      selection = value;
    });
    await tester.tap(find.text('效率档'));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(completed, isTrue);
    expect(selection, isNull);
  });

  for (final height in [390.0, 479.0, 480.0, 700.0]) {
    testWidgets('dialog adapts at the compact height boundary ($height)', (tester) async {
      tester.view.physicalSize = Size(850, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await openDialog(tester, result: (_) {});
      final compact = height < LayoutBreakpoint.compact['height']!;
      expect(find.byIcon(Icons.auto_awesome_rounded),
          compact ? findsNothing : findsOneWidget);
      final title = tester.widget<Text>(find.text('超分辨率'));
      expect(title.textAlign, compact ? TextAlign.start : TextAlign.center);
      final apply = find.text('应用');
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pumpAndSettle();
      expect(find.byType(SuperResolutionDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('dialog and rich help fit a narrow window', (tester) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await openDialog(tester, result: (_) {});
    await tester.tap(find.byIcon(Icons.help_outline_rounded).first);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });
}
