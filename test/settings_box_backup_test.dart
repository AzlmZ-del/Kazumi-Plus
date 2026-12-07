import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';

/// Uses a temporary settings box to reproduce export/restore without app startup.
void main() {
  setUpAll(() => Logger.level = Level.off);

  const exportBoxName = 'kazumiSettingsExport';
  const restoreBoxName = 'kazumiSettingsRestore';
  const excluded = GStorage.settingBackupExcludedKeys;

  late Directory boxDir;
  late Box<dynamic> box;

  setUp(() async {
    boxDir = await Directory.systemTemp.createTemp('kazumi-settings-test-');
    box = await Hive.openBox('setting', path: boxDir.path);
  });

  tearDown(() async {
    await box.close();
    await Hive.deleteBoxFromDisk('setting', path: boxDir.path);
    if (await boxDir.exists()) await boxDir.delete(recursive: true);
  });

  String boxPath(String dir, String name) => '$dir/${name.toLowerCase()}.hive';

  test('exported file round-trips through a fresh temp box', () async {
    await box.putAll({
      'themeMode': 2,
      'danmakuOpacity': 0.75,
      'searchEnhanceEnable': true,
      'defaultStartupPage': '/timeline',
      'webDavPasswd': 'should-not-leak',
    });

    final backup = '${boxDir.path}/kazumi-settings.hive';
    final exportDir = await Directory.systemTemp.createTemp('kazumi-exp-');
    try {
      final exportBox = await Hive.openBox(exportBoxName, path: exportDir.path);
      await exportBox.putAll({
        for (final entry in box.toMap().entries)
          if (!excluded.contains(entry.key)) entry.key: entry.value,
      });
      await exportBox.flush();
      await exportBox.close();
      await File(boxPath(exportDir.path, exportBoxName)).copy(backup);
    } finally {
      if (await exportDir.exists()) await exportDir.delete(recursive: true);
    }

    // Passwords must be excluded from the backup.
    expect(await File(backup).exists(), isTrue);

    // Simulate full replacement by clearing the box and restoring backup entries.
    final readDir = await Directory.systemTemp.createTemp('kazumi-read-');
    final Map<dynamic, dynamic> entries;
    try {
      await File(backup).copy(boxPath(readDir.path, restoreBoxName));
      final readBox = await Hive.openBox(restoreBoxName, path: readDir.path);
      try {
        entries = readBox.toMap();
      } finally {
        await readBox.close();
      }
    } finally {
      if (await readDir.exists()) await readDir.delete(recursive: true);
    }

    await box.clear();
    await box.putAll(entries);

    expect(box.get('themeMode'), 2);
    expect(box.get('danmakuOpacity'), 0.75);
    expect(box.get('searchEnhanceEnable'), isTrue);
    expect(box.get('defaultStartupPage'), '/timeline');
    expect(box.get('webDavPasswd'), isNull);
  });

  test('excluded keys cover credentials but not ordinary settings', () {
    expect(excluded, contains('bangumiAccessToken'));
    expect(excluded, contains('bangumiWebPassword'));
    expect(excluded, contains('webDavPasswd'));
    expect(excluded, isNot(contains('themeMode')));
    expect(excluded, isNot(contains('danmakuOpacity')));
  });

  test('restoring an empty snapshot clears the box', () async {
    await box.putAll({'autoPlay': true, 'themeMode': 1});
    expect(box.length, 2);

    await box.clear();
    await box.putAll({});

    expect(box.isEmpty, isTrue);
  });

  test('settings restore keeps local credentials alive', () {
    // Regression: full settings replacement erased previously restored credentials.
    final merged = GStorage.mergeSettingsForRestore(
      current: {
        'bangumiAccessToken': 'tok',
        'webDavPasswd': 'pw',
        'themeMode': 'dark',
        'staleKey': 1,
      },
      backup: {
        'themeMode': 'light',
        'danmakuOpacity': 0.5,
        // Ignore credentials even if an old backup contains them.
        'bangumiAccessToken': 'old-tok-from-backup',
      },
    );

    expect(merged['bangumiAccessToken'], 'tok', reason: '应保留本机凭据而非备份里的旧值');
    expect(merged['webDavPasswd'], 'pw');
    expect(merged['themeMode'], 'light', reason: '非凭据键应被备份覆盖');
    expect(merged['danmakuOpacity'], 0.5);
    expect(merged.containsKey('staleKey'), isFalse, reason: '备份里没有的键应被清掉');
  });

  test('old backups cannot replace or rewind local history sync state', () {
    final merged = GStorage.mergeSettingsForRestore(
      current: {
        'historySyncDeviceId': 'local-device',
        'historySyncSequence': 900,
        'historySyncSnapshotInitialized': true,
      },
      backup: {
        'historySyncDeviceId': 'backup-device',
        'historySyncSequence': 12,
        'historySyncSnapshotInitialized': false,
        'themeMode': 2,
      },
    );
    expect(merged['historySyncDeviceId'], 'local-device');
    expect(merged['historySyncSequence'], 900);
    expect(merged['historySyncSnapshotInitialized'], isTrue);
    expect(merged['themeMode'], 2);
  });

  test('new installations do not inherit history sync state from backup', () {
    final merged = GStorage.mergeSettingsForRestore(current: {}, backup: {
      'historySyncDeviceId': 'other-device',
      'historySyncSequence': 42,
      'historySyncSnapshotInitialized': true,
      'themeMode': 1,
    });
    expect(merged, {'themeMode': 1});
    expect(GStorage.settingBackupExcludedKeys, containsAll([
      'historySyncDeviceId', 'historySyncSequence',
      'historySyncSnapshotInitialized',
    ]));
  });

  test('settings restore keeps every excluded key that exists locally', () {
    final merged = GStorage.mergeSettingsForRestore(
      current: {for (final key in GStorage.settingBackupExcludedKeys) key: 'v-$key'},
      backup: {'themeMode': 'light'},
    );
    for (final key in GStorage.settingBackupExcludedKeys) {
      expect(merged[key], 'v-$key');
    }
    expect(merged['themeMode'], 'light');
  });
}
