import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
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
  test('refreshes stale shader assets and leaves current files untouched', () async {
    Logger.level = Level.off;
    final root = await Directory.systemTemp.createTemp('kazumi-shader-assets-');
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(root.path);
    try {
      final output = await Directory(p.join(root.path, 'anime_shaders')).create();
      const name = 'Anime4K_Restore_CNN_M_Compute.glsl';
      final stale = File(p.join(output.path, name));
      await stale.writeAsString('obsolete shader');
      final custom = File(p.join(output.path, 'user-custom.glsl'));
      await custom.writeAsString('keep custom');
      final service = ShaderAssetService();
      await service.copyShadersToExternalDirectory();
      final data = await rootBundle.load('assets/shaders/$name');
      expect(await stale.readAsBytes(), data.buffer.asUint8List(
          data.offsetInBytes, data.lengthInBytes));
      expect(await custom.readAsString(), 'keep custom');
      final oldTime = DateTime(2020);
      await stale.setLastModified(oldTime);
      final modified = await stale.lastModified();
      await service.copyShadersToExternalDirectory();
      expect(await stale.lastModified(), modified);
      for (final size in ['S', 'M', 'VL']) {
        expect(File(p.join(output.path, 'Anime4K_Restore_CNN_${size}_Compute.glsl'))
            .existsSync(), isTrue);
        final mobileName = 'Anime4K_Restore_CNN_${size}_Compute_Mobile.glsl';
        final bundled = await rootBundle.load('assets/shaders/$mobileName');
        expect(await File(p.join(output.path, mobileName)).readAsBytes(),
            bundled.buffer.asUint8List(bundled.offsetInBytes, bundled.lengthInBytes));
      }
    } finally {
      PathProviderPlatform.instance = original;
      await root.delete(recursive: true);
    }
  });
}
