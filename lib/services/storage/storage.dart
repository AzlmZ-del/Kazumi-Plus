import 'dart:async';
import 'dart:io';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:path_provider/path_provider.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/hive_registrar.g.dart';
import 'package:kazumi/modules/history/history_module.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/collect/collect_change_module.dart';
import 'package:kazumi/modules/collect/collect_sync_merger.dart';
import 'package:kazumi/modules/search/search_history_module.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/services/storage/history_storage_coordinator.dart';
import 'package:kazumi/services/storage/bangumi_interest_store.dart';
import 'package:kazumi/services/download/download_path_migration.dart';

import 'package:kazumi/services/storage/settings_keys.dart';
export 'package:kazumi/services/storage/settings_keys.dart';

class GStorage {
  /// Don't use favorites box, it's replaced by collectibles.
  static late Box<BangumiItem> favorites;
  static late Box<CollectedBangumi> collectibles;
  static late Box<History> histories;
  static late Box<CollectedBangumiChange> collectChanges;
  static late Box<String> shieldList;
  static late final Box<dynamic> _setting;
  static late Box<SearchHistory> searchHistory;
  static late Box<DownloadRecord> downloads;

  /// Hive directory path, initialized during init()
  static String? _hivePath;

  /// Queue to serialize write operations
  static Future<void> _collectChangesWriteQueue = Future.value();

  /// Notifies subscribers of collection changes through `appendCollectChange`,
  /// including changes fetched from Bangumi, without hooks at every call site.
  /// Keep callbacks lightweight and fire-and-forget; subscribers queue heavy work.
  static void Function()? onCollectChanged;

  /// Next ID
  static int _nextCollectChangeId = 0;

  /// Flag to indicate if the next ID has initialized
  static bool _collectChangeIdInitialized = false;

  /// Ensure collect-related write sequentially
  static Future<T> _runCollectChangesWriteExclusive<T>(
    Future<T> Function() action,
  ) {
    final completer = Completer<T>();
    final previousWrite = _collectChangesWriteQueue;

    _collectChangesWriteQueue = (() async {
      try {
        await previousWrite;
      } catch (_) {}

      try {
        completer.complete(await action());
      } catch (e, stackTrace) {
        completer.completeError(e, stackTrace);
      }
    })();

    return completer.future;
  }

  /// init id generator
  static void _initializeNextCollectChangeIdLocked() {
    if (_collectChangeIdInitialized) {
      return;
    }

    var maxExistingId = 0;
    for (final change in collectChanges.values) {
      if (change.id > maxExistingId) {
        maxExistingId = change.id;
      }
    }

    _nextCollectChangeId = maxExistingId;
    _collectChangeIdInitialized = true;
  }

  /// Generate id for collect change
  static int _generateCollectChangeIdLocked() {
    _initializeNextCollectChangeIdLocked();

    final currentSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // Ensure ID is greater than any existing ID, or equal to current timestamp.
    var nextId = _nextCollectChangeId < currentSeconds
        ? currentSeconds
        : _nextCollectChangeId + 1;
    while (collectChanges.containsKey(nextId)) {
      nextId++;
    }
    _nextCollectChangeId = nextId;
    return nextId;
  }

  /// Append a new collect change
  static Future<CollectedBangumiChange> appendCollectChange({
    required int bangumiId,
    required int action,
    required int type,
    int? timestamp,
  }) {
    return _runCollectChangesWriteExclusive(() async {
      final change = CollectedBangumiChange(
        _generateCollectChangeIdLocked(),
        bangumiId,
        action,
        type,
        timestamp ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000),
        eventId: CollectedBangumiChange.generateEventId(),
      );
      await collectChanges.put(change.syncKey, change);
      await collectChanges.flush();
      _notifyCollectChanged();
      return change;
    });
  }

  /// Notifies subscribers without letting callback failures affect writes.
  static void _notifyCollectChanged() {
    try {
      onCollectChanged?.call();
    } catch (e) {
      KazumiLogger().w('GStorage: collect change listener failed', error: e);
    }
  }

  /// Put a collectible using the same write queue
  static Future<void> putCollectible(CollectedBangumi collectible) {
    return _runCollectChangesWriteExclusive(() async {
      await collectibles.put(collectible.bangumiItem.id, collectible);
      await collectibles.flush();
    });
  }

  /// Delete a collectible using the shared collect write queue.
  static Future<void> deleteCollectible(int bangumiId) {
    return _runCollectChangesWriteExclusive(() async {
      await collectibles.delete(bangumiId);
      await collectibles.flush();
    });
  }

  static Future init() async {
    _hivePath = '${(await getApplicationSupportDirectory()).path}/hive';

    Hive.registerAdapters();

    // Open each box with automatic recovery on corruption
    favorites = await _openBoxSafe<BangumiItem>('favorites');
    collectibles = await _openBoxSafe<CollectedBangumi>('collectibles');
    histories = await _openBoxSafe<History>('histories');
    _setting = await _openBoxSafe<dynamic>('setting');
    collectChanges = await _openBoxSafe<CollectedBangumiChange>(
      'collectchanges',
    );
    shieldList = await _openBoxSafe<String>('shieldList');
    searchHistory = await _openBoxSafe<SearchHistory>('searchHistory');
    downloads = await _openBoxSafe<DownloadRecord>('downloads');
    BangumiInterestStore.instance.initialize(
      await _openBoxSafe<Map>('bangumiInterests'),
      enabled: () => getSetting(SettingsKeys.bangumiSyncEnable),
    );
    if (Platform.isIOS) {
      await rebaseIosDownloadPaths(downloads);
    }
  }

  /// Open a Hive box with automatic recovery on corruption.
  /// If the box is corrupted, delete it and create a new empty one.
  static Future<Box<T>> _openBoxSafe<T>(String boxName) async {
    try {
      return await Hive.openBox<T>(boxName);
    } catch (e) {
      KazumiLogger().e(
        'GStorage: Box "$boxName" corrupted, attempting recovery',
        error: e,
      );

      // Delete the corrupted box files
      await _deleteBoxFiles(boxName);

      // Try to open again (will create a new empty box)
      try {
        final box = await Hive.openBox<T>(boxName);
        KazumiLogger().i(
          'GStorage: Box "$boxName" recovered successfully (data lost)',
        );
        return box;
      } catch (e2) {
        KazumiLogger().e(
          'GStorage: Failed to recover box "$boxName"',
          error: e2,
        );
        rethrow;
      }
    }
  }

  /// Delete Hive box files for a given box name
  static Future<void> _deleteBoxFiles(String boxName) async {
    if (_hivePath == null) return;

    final boxFile = File('$_hivePath/$boxName.hive');
    final lockFile = File('$_hivePath/$boxName.lock');

    try {
      if (await boxFile.exists()) {
        await boxFile.delete();
        KazumiLogger().i('GStorage: Deleted corrupted box file: $boxName.hive');
      }
      if (await lockFile.exists()) {
        await lockFile.delete();
        KazumiLogger().i('GStorage: Deleted lock file: $boxName.lock');
      }
    } catch (e) {
      KazumiLogger().e(
        'GStorage: Failed to delete box files for "$boxName"',
        error: e,
      );
    }
  }

  static Future<void> backupBox(String boxName, String backupFilePath) async {
    final appDocumentDir = await getApplicationSupportDirectory();
    final hiveBoxFile = File('${appDocumentDir.path}/hive/$boxName.hive');
    if (await hiveBoxFile.exists()) {
      await hiveBoxFile.copy(backupFilePath);
      KazumiLogger().i('GStorage: backup success: $backupFilePath');
    } else {
      KazumiLogger().w('GStorage: Hive box does not exist: $boxName');
    }
  }

  static Future<void> patchHistory(String backupFilePath) async {
    final backupFile = File(backupFilePath);
    final backupContent = await backupFile.readAsBytes();
    final tempBox = await Hive.openBox('tempHistoryBox', bytes: backupContent);
    try {
      final tempBoxItems = tempBox.toMap().entries;
      await HistoryStorageCoordinator().run(() async {
        for (final tempBoxItem in tempBoxItems) {
          final tempHistory = tempBoxItem.value as History;
          tempHistory.entryKind = HistoryEntryKind.normalize(
            tempHistory.entryKind,
          );
          final targetKey = tempHistory.key;
          final existing = histories.get(targetKey);
          if (existing == null ||
              existing.lastWatchTime.isBefore(tempHistory.lastWatchTime)) {
            await histories.put(targetKey, tempHistory);
          }
        }
      });
    } finally {
      await tempBox.close();
    }
  }

  static Future<List<CollectedBangumi>> getCollectiblesFromFile(
    String backupFilePath,
  ) async {
    final backupFile = File(backupFilePath);
    final backupContent = await backupFile.readAsBytes();
    final tempBox = await Hive.openBox(
      'tempCollectiblesBox',
      bytes: backupContent,
    );
    final tempBoxItems = tempBox.toMap().entries;
    KazumiLogger().i(
      'WebDav: get collectibles from file. tempCollectiblesBox length ${tempBoxItems.length}',
    );

    final List<CollectedBangumi> collectibles = [];
    for (var tempBoxItem in tempBoxItems) {
      collectibles.add(tempBoxItem.value);
    }
    await tempBox.close();
    return collectibles;
  }

  static Future<List<CollectedBangumiChange>> getCollectChangesFromFile(
    String backupFilePath,
  ) async {
    final backupFile = File(backupFilePath);
    final backupContent = await backupFile.readAsBytes();
    final tempBox = await Hive.openBox(
      'tempCollectChangesBox',
      bytes: backupContent,
    );
    final tempBoxItems = tempBox.toMap().entries;
    KazumiLogger().i(
      'WebDav: get collectChanges from file. tempCollectChangesBox length ${tempBoxItems.length}',
    );

    final List<CollectedBangumiChange> collectChanges = [];
    for (var tempBoxItem in tempBoxItems) {
      collectChanges.add(tempBoxItem.value);
    }
    await tempBox.close();
    return collectChanges;
  }

  static Future<void> patchCollectibles(
    List<CollectedBangumi> remoteCollectibles,
    List<CollectedBangumiChange> remoteChanges,
  ) async {
    await _runCollectChangesWriteExclusive(() async {
      final mergeResult = CollectSyncMerger.mergeWebDav(
        localCollectibles: collectibles.values.toList(),
        localChanges: collectChanges.values.toList(),
        remoteCollectibles: remoteCollectibles,
        remoteChanges: remoteChanges,
      );

      // Update local storage
      await collectibles.clear();
      for (var collect in mergeResult.collectibles) {
        await collectibles.put(collect.bangumiItem.id, collect);
      }
      await collectibles.flush();

      await collectChanges.clear();
      for (var change in mergeResult.changes) {
        await collectChanges.put(change.syncKey, change);
      }
      await collectChanges.flush();

      _collectChangeIdInitialized = false;
      _initializeNextCollectChangeIdLocked();
    });
  }

  static T getSetting<T>(
    SettingKey<T> key, {
    SettingContext context = const SettingContext(),
  }) {
    final defaultValue = key.resolveDefault(context);
    final storedValue = _setting.get(key.name);
    if (storedValue is T) {
      return storedValue;
    }
    return defaultValue;
  }

  static Future<void> putSetting<T>(SettingKey<T> key, T value) async {
    await _setting.put(key.name, value);
  }

  static Stream<void> watchSettings(Iterable<SettingKey<Object?>> keys) {
    final names = keys.map((key) => key.name).toSet();
    return _setting
        .watch()
        .where((event) => names.contains(event.key))
        .map((_) {});
  }

  /// Signals a full settings replacement, currently only during local restore.
  /// Subscribers must reload all settings: per-key listeners cannot track
  /// the bulk replacement performed by clear + putAll.
  static final _settingsReloaded = StreamController<void>.broadcast();

  static Stream<void> get settingsReloaded => _settingsReloaded.stream;

  /// Notifies subscribers to reload after a full settings replacement.
  static void notifySettingsReloaded() {
    if (!_settingsReloaded.isClosed) {
      _settingsReloaded.add(null);
    }
  }

  static List<String> getStringListSettingByName(
    String key, {
    List<String> defaultValue = const [],
  }) {
    final storedValue = _setting.get(key);
    if (storedValue is List) {
      return storedValue.whereType<String>().toList();
    }
    return defaultValue;
  }

  static Future<void> putStringListSettingByName(
    String key,
    List<String> value,
  ) async {
    await _setting.put(key, value);
  }

  static Future<void> resetSettings(Iterable<SettingKey<Object?>> keys) async {
    await _setting.deleteAll(keys.map((key) => key.name));
    await _setting.flush();
  }

  static Future<void> resetPlayerSettings() async {
    await resetSettings(SettingsKeys.byGroup(SettingGroup.player));
  }

  /// Credentials and installation-local sync state excluded from settings backups.
  /// Passwords and tokens use the AES-encrypted credentials section instead.
  static const Set<String> settingBackupExcludedKeys = {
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
    'danmakuShieldSyncDeviceId',
    'danmakuShieldSyncState',
    'danmakuShieldSyncCorruptState',
  };

  /// Hive uses lowercase box names for .hive files; see [_boxFilePath].
  static const String _settingsExportBoxName = 'kazumiSettingsExport';

  static const String _settingsRestoreBoxName = 'kazumiSettingsRestore';

  static String _boxFilePath(String dirPath, String boxName) =>
      '$dirPath/${boxName.toLowerCase()}.hive';

  /// Exports the settings box to [filePath].
  /// Copy entries into a temporary box before copying its file; the open,
  /// append-only main box may still contain unflushed writes.
  static Future<void> exportSettingsBox(
    String filePath, {
    Set<String> excludedKeys = settingBackupExcludedKeys,
  }) async {
    await _setting.flush();
    final entries = <dynamic, dynamic>{
      for (final entry in _setting.toMap().entries)
        if (!excludedKeys.contains(entry.key)) entry.key: entry.value,
    };
    final tempDir = await _settingsTempDir();
    try {
      final tempBox = await Hive.openBox(
        _settingsExportBoxName,
        path: tempDir.path,
      );
      try {
        await tempBox.putAll(entries);
        await tempBox.flush();
      } finally {
        await tempBox.close();
      }
      await File(
        _boxFilePath(tempDir.path, _settingsExportBoxName),
      ).copy(filePath);
    } finally {
      await _deleteQuietly(tempDir);
    }
    KazumiLogger().i(
      'GStorage: settings exported. keys=${entries.length} -> $filePath',
    );
  }

  /// Replaces settings from [filePath] and returns the backup entry count.
  /// Keys absent from the backup are removed, except [excludedKeys], which
  /// remain untouched so credentials and installation-local sync state survive.
  /// Read the backup before replacing unprotected settings.
  static Future<int> restoreSettingsBox(
    String filePath, {
    Set<String> excludedKeys = settingBackupExcludedKeys,
  }) async {
    final backupFile = File(filePath);
    if (!await backupFile.exists()) {
      throw const FileSystemException('设置备份文件不存在');
    }
    final tempDir = await _settingsTempDir();
    final Map<dynamic, dynamic> entries;
    try {
      // Hive opens boxes by directory and lowercase name; use this fixed filename.
      await backupFile.copy(
        _boxFilePath(tempDir.path, _settingsRestoreBoxName),
      );
      final tempBox = await Hive.openBox(
        _settingsRestoreBoxName,
        path: tempDir.path,
      );
      try {
        entries = {
          for (final entry in tempBox.toMap().entries)
            if (!excludedKeys.contains(entry.key)) entry.key: entry.value,
        };
      } finally {
        await tempBox.close();
      }
    } finally {
      await _deleteQuietly(tempDir);
    }
    // Leave protected keys untouched, including concurrent sync sequence updates.
    final replacedKeys = _setting.keys
        .where((key) => !excludedKeys.contains(key))
        .toList();
    await _setting.deleteAll(replacedKeys);
    if (entries.isNotEmpty) {
      await _setting.putAll(entries);
    }
    await _setting.flush();
    KazumiLogger().i(
      'GStorage: settings restored. keys=${entries.length} total=${_setting.length}',
    );
    // Reload UI settings after bulk replacement bypasses per-key listeners.
    notifySettingsReloaded();
    return entries.length;
  }

  /// Replaces unprotected settings while retaining local credentials and sync state.
  /// Kept pure for testing without the app-initialized `_setting` box.
  static Map<dynamic, dynamic> mergeSettingsForRestore({
    required Map<dynamic, dynamic> current,
    required Map<dynamic, dynamic> backup,
    Set<String> excludedKeys = settingBackupExcludedKeys,
  }) {
    return <dynamic, dynamic>{
      for (final key in excludedKeys)
        if (current.containsKey(key)) key: current[key],
      for (final entry in backup.entries)
        if (!excludedKeys.contains(entry.key)) entry.key: entry.value,
    };
  }

  /// Isolates temporary boxes by directory and uses system temp to avoid sandbox limits.
  static Future<Directory> _settingsTempDir() =>
      Directory.systemTemp.createTemp('kazumi-settings-');

  /// Logs cleanup failures without failing the backup.
  static Future<void> _deleteQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      KazumiLogger().w('GStorage: failed to remove temp dir', error: e);
    }
  }

  static Future<void> resetDanmakuSettings() async {
    await resetSettings(SettingsKeys.byGroup(SettingGroup.danmaku));
  }

  GStorage._();
}
