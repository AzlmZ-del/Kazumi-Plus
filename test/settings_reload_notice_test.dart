import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/history_sync_service.dart';
import 'package:kazumi/modules/history/history_sync.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory dir;
  late PathProviderPlatform original;

  setUpAll(() async {
    Logger.level = Level.off;
    final root = await Directory('tmp').create(recursive: true);
    dir = await root.createTemp('kazumi_settings_reload_');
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

  Future<String> legacyBackup() async {
    final legacyDir = await Directory('${dir.path}/legacy').create();
    final box = await Hive.openBox('legacySettings', path: legacyDir.path);
    await box.putAll({
      'historySyncDeviceId': 'foreign-device',
      'historySyncSequence': 12,
      'historySyncSnapshotInitialized': true,
      'useDynamicColor': false,
    });
    await box.flush();
    await box.close();
    return '${legacyDir.path}/legacysettings.hive';
  }

  test('production export omits installation-local history sync state', () async {
    await GStorage.putSetting(SettingsKeys.historySyncDeviceId, 'local-device');
    await GStorage.putSetting(SettingsKeys.historySyncSequence, 900);
    await GStorage.putSetting(SettingsKeys.historySyncSnapshotInitialized, true);
    await GStorage.putSetting(SettingsKeys.useDynamicColor, false);
    final file = '${dir.path}/filtered.hive';
    await GStorage.exportSettingsBox(file);
    final readDir = await Directory('${dir.path}/read-export').create();
    await File(file).copy('${readDir.path}/readexport.hive');
    final backup = await Hive.openBox('readExport', path: readDir.path);
    try {
      for (final key in ['historySyncDeviceId', 'historySyncSequence',
        'historySyncSnapshotInitialized']) {
        expect(backup.containsKey(key), isFalse);
      }
      expect(backup.get('useDynamicColor'), isFalse);
    } finally {
      await backup.close();
    }
  });

  test('old backup preserves local state during concurrent history appends', () async {
    final file = await legacyBackup();
    await GStorage.putSetting(SettingsKeys.historySyncDeviceId, 'local-device');
    await GStorage.putSetting(SettingsKeys.historySyncSequence, 900);
    await GStorage.putSetting(SettingsKeys.historySyncSnapshotInitialized, false);
    await GStorage.putSetting(SettingsKeys.useDynamicColor, true);
    await Hive.box<dynamic>('setting').put('obsolete-fixture-key', 2);
    final service = HistorySyncService.forTesting(dir);
    final setting = Hive.box<dynamic>('setting');
    final protected = {'historySyncDeviceId', 'historySyncSequence',
      'historySyncSnapshotInitialized'};
    final events = <BoxEvent>[];
    final sub = setting.watch().listen(events.add);
    try {
      await Future.wait([
        GStorage.restoreSettingsBox(file),
        ...List.generate(20, (_) => service.appendClearAll()),
      ]);
      await pumpEventQueue();
      expect(GStorage.getSetting(SettingsKeys.historySyncDeviceId), 'local-device');
      expect(GStorage.getSetting(SettingsKeys.historySyncSequence), 920);
      expect(GStorage.getSetting(SettingsKeys.historySyncSnapshotInitialized), isFalse);
      expect(GStorage.getSetting(SettingsKeys.useDynamicColor), isFalse);
      expect(setting.containsKey('obsolete-fixture-key'), isFalse);
      expect(events.where((e) => protected.contains(e.key) && e.deleted), isEmpty);
      expect(events.where((e) => e.key == 'historySyncDeviceId'), isEmpty);
      expect(events.where((e) => e.key == 'historySyncSnapshotInitialized'), isEmpty);
      final changes = HistorySyncCodec.eventsFromJsonLines(
        await (await service.localChangeLogFile()).readAsString());
      expect(changes, hasLength(20));
      expect(changes.every((e) => e.deviceId == 'local-device'), isTrue);
      expect(changes.map((e) => e.seq).toList()..sort(), List.generate(20, (i) => 901 + i));
      await GStorage.restoreSettingsBox(file);
      await service.appendClearAll();
      expect(GStorage.getSetting(SettingsKeys.historySyncSequence), 921);
    } finally {
      await sub.cancel();
    }
  });

  test('fresh install ignores old device identity and generates its own', () async {
    final file = await legacyBackup();
    final setting = Hive.box<dynamic>('setting');
    await setting.deleteAll(['historySyncDeviceId', 'historySyncSequence',
      'historySyncSnapshotInitialized']);
    await GStorage.restoreSettingsBox(file);
    expect(GStorage.getSetting(SettingsKeys.historySyncDeviceId), isEmpty);
    expect(GStorage.getSetting(SettingsKeys.historySyncSequence), 0);
    expect(GStorage.getSetting(SettingsKeys.historySyncSnapshotInitialized), isFalse);
    final id = await HistorySyncService.forTesting(dir).getDeviceId();
    expect(id, isNotEmpty);
    expect(id, isNot('foreign-device'));
    await GStorage.restoreSettingsBox(file);
    expect(GStorage.getSetting(SettingsKeys.historySyncDeviceId), id);
  });

  test('restoring the settings box notifies subscribers', () async {
    // Export a backup with an observable setting.
    await GStorage.putSetting(SettingsKeys.useDynamicColor, false);
    final file = '${dir.path}/kazumi-settings.hive';
    await GStorage.exportSettingsBox(file);

    // Change the local value so restore must replace it with the backup value.
    await GStorage.putSetting(SettingsKeys.useDynamicColor, true);

    final seen = <void>[];
    final sub = GStorage.settingsReloaded.listen(seen.add);
    addTearDown(sub.cancel);

    await GStorage.restoreSettingsBox(file);
    // Yield to the event queue for asynchronous broadcast delivery.
    await pumpEventQueue();

    // Restore must notify the UI once so changes apply without a restart.
    expect(seen, hasLength(1));
    expect(GStorage.getSetting(SettingsKeys.useDynamicColor), isFalse);
  });

  test(
    'notice carries no per-key filtering so bulk restore is covered',
    () async {
      final file = '${dir.path}/kazumi-settings2.hive';
      await GStorage.exportSettingsBox(file);

      var count = 0;
      final sub = GStorage.settingsReloaded.listen((_) => count++);
      addTearDown(sub.cancel);

      await GStorage.restoreSettingsBox(file);
      await GStorage.restoreSettingsBox(file);
      await pumpEventQueue();

      expect(count, 2);
    },
  );
}
