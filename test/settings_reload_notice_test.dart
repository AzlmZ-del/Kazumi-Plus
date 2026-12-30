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

  late Box<dynamic> setting;
  setUp(() async {
    setting = Hive.box<dynamic>('setting');
    await setting.clear();
  });

  const excluded = GStorage.settingBackupExcludedKeys;
  const ordinary = {
    'themeMode': 2,
    'danmakuOpacity': 0.75,
    'searchEnhanceEnable': true,
    'defaultStartupPage': '/timeline',
  };

  const shieldKeys = {
    'danmakuShieldSyncDeviceId',
    'danmakuShieldSyncState',
    'danmakuShieldSyncCorruptState',
  };

  Future<String> legacyBackup() async {
    final box = await Hive.openBox('legacySettings', path: dir.path);
    await box.putAll({
      'bangumiAccessToken': 'foreign-token',
      'webDavPasswd': 'foreign-password',
      'historySyncDeviceId': 'foreign-device',
      'historySyncSequence': 12,
      'historySyncSnapshotInitialized': true,
      for (final key in shieldKeys) key: 'foreign-$key',
      'useDynamicColor': false,
    });
    await box.close();
    return '${dir.path}/legacysettings.hive';
  }

  final local = <String, Object>{
    for (final key in excluded) key: 'local-$key',
  };
  local['historySyncSequence'] = 900;
  local['historySyncSnapshotInitialized'] = true;

  test('backup protects credentials and local sync state', () {
    expect(
      excluded,
      containsAll([
        'bangumiAccessToken',
        'bangumiWebCookie',
        'bangumiWebEmail',
        'bangumiWebPassword',
        'webDavURL',
        'webDavUsername',
        'webDavPasswd',
        'historySyncDeviceId',
        'historySyncSequence',
        'historySyncSnapshotInitialized',
        ...shieldKeys,
      ]),
    );
    for (final key in ordinary.keys) {
      expect(excluded, isNot(contains(key)));
    }
  });

  test('only ordinary settings round-trip through the exported file', () async {
    await setting.putAll({...ordinary, ...local});
    final file = '${dir.path}/filtered.hive';
    await GStorage.exportSettingsBox(file);
    final backup = await Hive.openBox('filtered', path: dir.path);
    try {
      expect(backup.toMap(), ordinary);
    } finally {
      await backup.close();
    }
    await setting.clear();
    await setting.putAll({'themeMode': 1, 'staleKey': true});
    expect(await GStorage.restoreSettingsBox(file), ordinary.length);
    expect(setting.toMap(), ordinary);
  });

  test('empty backup clears ordinary settings and preserves local keys', () async {
    final file = '${dir.path}/empty.hive';
    await GStorage.exportSettingsBox(file);
    await setting.putAll({...ordinary, ...local});
    expect(await GStorage.restoreSettingsBox(file), 0);
    expect(setting.toMap(), local);
  });

  test('old settings backup leaves shield sync metadata untouched', () async {
    final file = await legacyBackup();
    final shield = {for (final key in shieldKeys) key: 'local-$key'};
    await setting.putAll(shield);
    final events = <BoxEvent>[];
    final sub = setting.watch().listen(events.add);
    addTearDown(sub.cancel);

    expect(await GStorage.restoreSettingsBox(file), 1);
    await pumpEventQueue();
    expect(setting.toMap(), {...shield, 'useDynamicColor': false});
    expect(events.where((event) => shieldKeys.contains(event.key)), isEmpty);
  });

  test('old backup preserves local state during concurrent history appends', () async {
    final file = await legacyBackup();
    await GStorage.putSetting(SettingsKeys.historySyncDeviceId, 'local-device');
    await GStorage.putSetting(SettingsKeys.historySyncSequence, 900);
    await GStorage.putSetting(SettingsKeys.historySyncSnapshotInitialized, false);
    await GStorage.putSetting(SettingsKeys.useDynamicColor, true);
    await setting.putAll({
      'bangumiAccessToken': 'local-token',
      'webDavPasswd': 'local-password',
      'obsolete-fixture-key': 2,
    });
    final service = HistorySyncService.forTesting(dir);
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
      expect(setting.get('bangumiAccessToken'), 'local-token');
      expect(setting.get('webDavPasswd'), 'local-password');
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
    await GStorage.restoreSettingsBox(file);
    expect(setting.toMap(), {'useDynamicColor': false});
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
