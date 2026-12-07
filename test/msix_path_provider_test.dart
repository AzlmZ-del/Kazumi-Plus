import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/platform/msix_path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:win32/win32.dart';

class _TestMsixPathProvider extends MsixPathProvider {
  _TestMsixPathProvider(this.roaming, this.local) : super('Test.Package_family');

  String roaming;
  String local;
  int roamingCalls = 0;
  String? subsequentRoaming;

  @override
  Future<String> getPath(String folderID) async {
    if (folderID == FOLDERID_RoamingAppData) {
      roamingCalls++;
      return roamingCalls > 1 && subsequentRoaming != null
          ? subsequentRoaming!
          : roaming;
    }
    if (folderID == FOLDERID_LocalAppData) return local;
    throw StateError('Unexpected known folder: $folderID');
  }
}

void main() {
  test('registration leaves an unpackaged process provider unchanged', () {
    final original = PathProviderPlatform.instance;
    addTearDown(() => PathProviderPlatform.instance = original);
    registerMsixPathProvider();
    expect(PathProviderPlatform.instance, same(original));
  });

  group('MSIX application support paths', () {
    late Directory root;
    late _TestMsixPathProvider provider;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('kazumi-msix-path-');
      provider = _TestMsixPathProvider(
        p.join(root.path, 'Roaming'),
        p.join(root.path, 'Local'),
      );
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    test('uses the physical package directory only when it exists', () async {
      final virtual = (await provider.getApplicationSupportPath())!;
      expect(p.isWithin(provider.roaming, virtual), isTrue);
      final physical = p.join(provider.local, 'Packages',
          provider.packageFamilyName, 'LocalCache', 'Roaming',
          p.relative(virtual, from: provider.roaming));
      await Directory(physical).create(recursive: true);
      final marker = File(p.join(physical, 'existing-data'));
      await marker.writeAsString('keep');

      expect(await provider.getApplicationSupportPath(), physical);
      expect(await marker.readAsString(), 'keep');
      expect(Directory(virtual).existsSync(), isTrue);
    });

    test('retains the original path without a redirected directory', () async {
      final virtual = await provider.getApplicationSupportPath();
      expect(await provider.getApplicationSupportPath(), virtual);
      expect(Directory(p.join(provider.local, 'Packages')).existsSync(), isFalse);
    });

    test('does not map a path outside the reported roaming folder', () async {
      provider.subsequentRoaming = p.join(root.path, 'OtherRoaming');
      final virtual = await provider.getApplicationSupportPath();
      expect(p.isWithin(provider.roaming, virtual!), isTrue);
      expect(p.isWithin(provider.subsequentRoaming!, virtual), isFalse);
    });
  }, skip: !Platform.isWindows);
}
