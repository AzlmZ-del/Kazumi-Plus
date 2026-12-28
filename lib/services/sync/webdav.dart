import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;
import 'package:path_provider/path_provider.dart';
import 'package:kazumi/bean/dialog/dialog.dart';
import 'package:kazumi/modules/history/history_sync.dart';
import 'package:kazumi/modules/danmaku/danmaku_shield_sync.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/collect/collect_change_module.dart';
import 'package:kazumi/services/sync/history_sync_service.dart';
import 'package:kazumi/services/sync/webdav_remote_file_commit.dart';
import 'package:kazumi/services/security/credential_cipher.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:kazumi/utils/async_single_flight.dart';

class WebDav {
  static const String _syncRootPath = '/kazumiSync';
  static const String _historyRootPath = '$_syncRootPath/history';
  static const String _historyChangesPath = '$_historyRootPath/changes';
  static const String _historySnapshotPath = '$_historyRootPath/snapshot.json';
  static const String _danmakuShieldPath = '$_syncRootPath/danmakuShield';
  static const String _credentialsPath = '$_syncRootPath/credentials.json';

  late String webDavURL;
  late String webDavUsername;
  late String webDavPassword;
  late Directory webDavLocalTempDirectory;
  late webdav.Client client;

  bool initialized = false;
  static const Duration _staleRunDirectoryAge = Duration(hours: 24);

  final AsyncSingleFlight<void> _historySyncSingleFlight =
      AsyncSingleFlight<void>();
  final AsyncSerialQueue _webDavOperationQueue = AsyncSerialQueue();
  final WebDavRemoteFileCommitter _remoteFileCommitter =
      const WebDavRemoteFileCommitter();

  bool get isHistorySyncing => _historySyncSingleFlight.isRunning;

  /// Whether a connection test is running.
  /// Kept in the service so navigation preserves the busy state.
  bool _isPinging = false;
  bool get isPinging => _isPinging;

  /// Last connection-test error, cleared on success for retry feedback.
  String? _lastPingError;
  String? get lastPingError => _lastPingError;

  /// Tests the saved configuration without changing form drafts.
  /// Initializes the connection if needed; both paths maintain the busy state.
  Future<void> testConnection() async {
    if (_isPinging) return;
    _isPinging = true;
    try {
      if (!initialized) {
        await init();
      } else {
        await ping();
      }
      _lastPingError = null;
    } catch (e) {
      _lastPingError = e.toString();
      rethrow;
    } finally {
      _isPinging = false;
    }
  }

  WebDav._internal();
  static final WebDav _instance = WebDav._internal();
  factory WebDav() => _instance;

  Future<void> init() => _runWebDavExclusive(_init);

  /// Resets in-memory connection state after restoring credentials.
  /// Updates connection indicators without changing stored settings.
  void markDisconnected() {
    initialized = false;
    _lastPingError = null;
    _isPinging = false;
  }

  Future<void> _init() async {
    initialized = false;
    var directory = await getApplicationSupportDirectory();
    webDavLocalTempDirectory = Directory('${directory.path}/webdavTemp');
    webDavURL = GStorage.getSetting(SettingsKeys.webDavURL);
    webDavUsername = GStorage.getSetting(SettingsKeys.webDavUsername);
    webDavPassword = GStorage.getSetting(SettingsKeys.webDavPassword);
    if (webDavURL.isEmpty) {
      throw Exception('请先填写WebDAV URL');
    }
    client = webdav.newClient(
      webDavURL,
      user: webDavUsername,
      password: webDavPassword,
      debug: false,
    );
    client.setHeaders({'accept-charset': 'utf-8'});
    client.c.options.contentType = 'application/octet-stream';
    // WdDio sets validateStatus to always true, so 401 responses enter onResponse.
    client.c.interceptors.add(
      InterceptorsWrapper(
        onResponse: (response, handler) {
          normalizeWebDavAuthenticateHeaders(response.headers);
          handler.next(response);
        },
      ),
    );
    try {
      await client.ping();
      await _ensureRemoteDirectory(_syncRootPath);
      await _ensureLocalTempDirectory();
      initialized = true;
      // Clear stale retry feedback after connecting with the saved configuration.
      _lastPingError = null;
      KazumiLogger().i('WebDav: webDav backup directory ready');
    } catch (e) {
      KazumiLogger().e('WebDav: WebDAV ping failed', error: e);
      _lastPingError = e.toString();
      rethrow;
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (enabled && !initialized) await init();
    // Keep content preferences when disabling sync. Reset connection state
    // so callers cannot reuse a stale connected indicator. In-flight operations
    // are not cancelled; guarded queued operations recheck their switches.
    if (!enabled) initialized = false;
    await GStorage.putSetting(SettingsKeys.webDavEnable, enabled);
  }

  Future<T> _runWebDavExclusive<T>(Future<T> Function() action) {
    return _webDavOperationQueue.run(action);
  }

  bool get isDanmakuShieldSyncEnabled =>
      GStorage.getSetting(SettingsKeys.webDavEnable) &&
      GStorage.getSetting(SettingsKeys.webDavEnableDanmakuShield);

  Future<void> syncDanmakuShield({
    required String deviceId,
    required Future<DanmakuShieldSyncState> Function(DanmakuShieldSyncState)
    merge,
  }) {
    // Queue every request: an edit during an upload needs another pass.
    return _runWebDavExclusive(() async {
      if (!isDanmakuShieldSyncEnabled) return;
      if (!initialized) await _init();
      await _ensureLocalTempDirectory();
      await _ensureRemoteDirectory(_danmakuShieldPath);
      final runDirectory = await webDavLocalTempDirectory.createTemp(
        'danmaku-shield-sync-',
      );
      try {
        var remote = DanmakuShieldSyncState();
        final entries = await client.readDir(_danmakuShieldPath);
        var index = 0;
        for (final entry in entries) {
          final name = entry.name ?? '';
          if (entry.isDir == true ||
              !RegExp(r'^[0-9a-f]{32}\.json$').hasMatch(name)) {
            continue;
          }
          final file = File('${runDirectory.path}/remote-${index++}.json');
          await client.read2File('$_danmakuShieldPath/$name', file.path);
          remote = remote.merge(
            DanmakuShieldSyncState.decode(await file.readAsString()),
          );
        }
        if (!isDanmakuShieldSyncEnabled) return;
        final merged = await merge(remote);
        final upload = File('${runDirectory.path}/local.json');
        await upload.writeAsString(merged.encode(), flush: true);
        // Per-device files prevent simultaneous uploads from losing edits.
        final destination = '$_danmakuShieldPath/$deviceId.json';
        await _publishRemoteFile(
          sourceFilePath: upload.path,
          destinationPath: destination,
          temporaryPath: '$destination.cache',
        );
      } finally {
        try {
          await runDirectory.delete(recursive: true);
        } catch (e) {
          KazumiLogger().w(
            'WebDav: failed to clean danmaku shield sync files',
            error: e,
          );
        }
      }
    });
  }

  Future<void> _updateBox(String boxName) async {
    var directory = await getApplicationSupportDirectory();
    final localFilePath = '${directory.path}/hive/$boxName.hive';
    final tempFilePath = '${webDavLocalTempDirectory.path}/$boxName.tmp';
    final webDavPath = '$_syncRootPath/$boxName.tmp';
    await File(localFilePath).copy(tempFilePath);
    await _publishRemoteFile(
      sourceFilePath: tempFilePath,
      destinationPath: webDavPath,
      temporaryPath: '$webDavPath.cache',
    );
    try {
      await File(tempFilePath).delete();
    } catch (_) {}
  }

  /// Credential keys included in account backups.
  /// Stored locally in the Hive settings box. WebDAV connection settings
  /// must still be entered on a new device before downloading its backup.
  static const List<SettingKey<String>> _credentialKeys = [
    SettingsKeys.bangumiAccessToken,
    SettingsKeys.bangumiWebCookie,
    SettingsKeys.bangumiWebEmail,
    SettingsKeys.bangumiWebPassword,
    SettingsKeys.webDavURL,
    SettingsKeys.webDavUsername,
    SettingsKeys.webDavPassword,
  ];

  /// Whether any credential is available for backup.
  /// Manual backup reports an error instead of uploading an empty snapshot.
  bool get hasAnyCredential =>
      _credentialKeys.any((key) => GStorage.getSetting(key).trim().isNotEmpty);

  /// Credential keys shared by cloud and local backups.
  static List<SettingKey<String>> get credentialKeys => _credentialKeys;

  /// Automatically backs up credentials after token, web login, or server saves.
  /// Requires both the master and credential switches and nonempty credentials.
  /// Callers do not await completion; failures report feedback without
  /// invalidating the successful local save.
  Future<void> autoBackupCredentialsAfterSave() async {
    if (!isCredentialSyncEnabled) return;
    if (!hasAnyCredential) return;
    try {
      await uploadCredentials();
    } catch (e) {
      KazumiLogger().w('WebDAV auto credential backup failed', error: e);
      KazumiDialog.showToast(message: '自动备份账号信息失败，请检查网络或服务器配置');
    }
  }

  /// Whether both switches allow cloud credential operations.
  bool get isCredentialSyncEnabled =>
      GStorage.getSetting(SettingsKeys.webDavEnable) &&
      GStorage.getSetting(SettingsKeys.webDavEnableCredentials);

  /// Uploads an encrypted snapshot; returns false if disabled before publishing.
  Future<bool> uploadCredentials() {
    return _runWebDavExclusive(() async {
      if (!isCredentialSyncEnabled) return false;
      if (!initialized) await _init();
      if (!isCredentialSyncEnabled) return false;
      await _ensureRemoteDirectory(_syncRootPath);
      if (!isCredentialSyncEnabled) return false;
      final payload = <String, Object?>{
        'version': 1,
        'backupAt': DateTime.now().toIso8601String(),
        'credentials': {
          for (final key in _credentialKeys)
            if (GStorage.getSetting(key).trim().isNotEmpty)
              key.name: GStorage.getSetting(key),
        },
      };
      final credentialsMap = payload['credentials'] as Map<String, Object?>;
      final envelope = <String, Object?>{
        'version': 2,
        'cipher': 'aes-256-gcm',
        'data': CredentialCipher.encryptToBase64(jsonEncode(payload)),
      };
      final runFile = File('${webDavLocalTempDirectory.path}/credentials.json');
      await runFile.writeAsString(jsonEncode(envelope), flush: true);
      if (!isCredentialSyncEnabled) {
        await runFile.delete();
        return false;
      }
      await _publishRemoteFile(
        sourceFilePath: runFile.path,
        destinationPath: _credentialsPath,
        temporaryPath: '$_credentialsPath.cache',
      );
      try {
        await runFile.delete();
      } catch (_) {}
      KazumiLogger().i(
        'WebDav: credentials uploaded. keys=${credentialsMap.length}',
      );
      return true;
    });
  }

  /// Removes the cloud backup when no local credentials remain.
  /// A missing remote backup is ignored.
  Future<void> removeCredentials() {
    return _runWebDavExclusive(() async {
      if (!isCredentialSyncEnabled) return;
      if (!initialized) await _init();
      if (!isCredentialSyncEnabled) return;
      if (!await _remoteEntryExists(_credentialsPath)) {
        return;
      }
      if (!isCredentialSyncEnabled) return;
      await client.remove(_credentialsPath);
      KazumiLogger().i('WebDav: credentials backup removed from cloud');
    });
  }

  /// Refreshes the cloud backup after web logout.
  /// Uploads remaining credentials or removes the backup if none remain.
  /// Requires both switches; failures do not block local logout.
  Future<void> syncCredentialsAfterLogout() => _syncCredentialsAfterAuthChange(
    logTag: 'logout',
    failureMessage: '本地已退出，但云端备份未能更新，请检查网络或服务器配置',
  );

  /// Refreshes the cloud backup after clearing an expired cookie.
  /// Uses the logout policy but preserves saved account credentials
  /// and reports expiration-specific feedback.
  Future<void> syncCredentialsAfterCookieExpired() =>
      _syncCredentialsAfterAuthChange(
        logTag: 'cookie expired',
        failureMessage: '已清理过期 Cookie，但云端备份未能更新，请检查网络或服务器配置',
      );

  /// Updates cloud credentials after logout or cookie expiration.
  /// Requires both switches; queued upload and removal recheck them.
  /// Failures report feedback without undoing local credential cleanup.
  Future<void> _syncCredentialsAfterAuthChange({
    required String logTag,
    required String failureMessage,
  }) async {
    if (!isCredentialSyncEnabled) return;
    try {
      if (hasAnyCredential) {
        await uploadCredentials();
      } else {
        await removeCredentials();
      }
    } catch (e) {
      KazumiLogger().w(
        'WebDAV credential cleanup after $logTag failed',
        error: e,
      );
      KazumiDialog.showToast(message: failureMessage);
    }
  }

  /// Downloads and decrypts a v2 AES credential envelope.
  /// Only keys present in the backup are restored; plaintext backups are rejected.
  /// Does not log in or validate credentials. Missing or invalid backups fail
  /// for the caller to report; normal session logic validates restored values.
  Future<void> restoreCredentials() {
    return _runWebDavExclusive(() async {
      await _ensureRemoteDirectory(_syncRootPath);
      if (!await _remoteEntryExists(_credentialsPath)) {
        throw Exception('云端还没有账号信息备份');
      }
      final runFile = File('${webDavLocalTempDirectory.path}/credentials.json');
      if (await runFile.exists()) {
        await runFile.delete();
      }
      await client.read2File(_credentialsPath, runFile.path);
      final decoded =
          jsonDecode(await runFile.readAsString()) as Map<String, dynamic>;
      final cipher = decoded['cipher'];
      final data = decoded['data'];
      if (cipher is! String || cipher.isEmpty || data is! String) {
        throw Exception('备份文件格式不正确');
      }
      final inner =
          jsonDecode(CredentialCipher.decryptFromBase64(data))
              as Map<String, dynamic>;
      final credentials = inner['credentials'];
      if (credentials is! Map<String, dynamic>) {
        throw Exception('备份文件格式不正确');
      }
      final byName = {for (final key in _credentialKeys) key.name: key};
      var restored = 0;
      for (final entry in credentials.entries) {
        final key = byName[entry.key];
        final value = entry.value;
        if (key == null || value is! String) continue;
        await GStorage.putSetting(key, value);
        restored++;
      }
      try {
        await runFile.delete();
      } catch (_) {}
      KazumiLogger().i('WebDav: credentials restored. keys=$restored');
    });
  }

  Future<void> syncHistory() {
    return _historySyncSingleFlight.run(() async {
      try {
        await _runWebDavExclusive(_syncHistory);
      } catch (e) {
        KazumiLogger().e('WebDav: history sync failed', error: e);
        rethrow;
      }
    });
  }

  Future<void> updateCollectibles() async {
    try {
      await _runWebDavExclusive(() async {
        await _updateBox('collectibles');
        if (GStorage.collectChanges.isNotEmpty) {
          await _updateBox('collectchanges');
        }
      });
    } catch (e) {
      KazumiLogger().e('WebDav: update collectibles failed', error: e);
      rethrow;
    }
  }

  Future<void> _downloadBox(String boxName) async {
    String fileName = '$boxName.tmp';
    final existingFile = File('${webDavLocalTempDirectory.path}/$fileName');
    if (await existingFile.exists()) {
      await existingFile.delete();
    }
    await client.read2File('$_syncRootPath/$fileName', existingFile.path);
  }

  Future<void> syncCollectibles() async {
    return _runWebDavExclusive(_syncCollectibles);
  }

  Future<void> _syncCollectibles() async {
    // Ensure the temporary directory exists before a manual collection sync.
    await _ensureLocalTempDirectory();
    List<CollectedBangumi> remoteCollectibles = [];
    List<CollectedBangumiChange> remoteChanges = [];

    final files = await client.readDir(_syncRootPath);
    final collectiblesExists = files.any(
      (file) => file.name == 'collectibles.tmp',
    );
    final changesExists = files.any(
      (file) => file.name == 'collectchanges.tmp',
    );
    if (!collectiblesExists && !changesExists) {
      await _updateBox('collectibles');
      if (GStorage.collectChanges.isNotEmpty) {
        await _updateBox('collectchanges');
      }
      return;
    }

    List<Future<void>> downloadFutures = [];
    if (collectiblesExists) {
      downloadFutures.add(
        _downloadBox('collectibles').catchError((e) {
          KazumiLogger().e('WebDav: download collectibles failed', error: e);
          throw Exception('WebDav: download collectibles failed');
        }),
      );
    }
    if (changesExists) {
      downloadFutures.add(
        _downloadBox('collectchanges').catchError((e) {
          KazumiLogger().e('WebDav: download collectchanges failed', error: e);
          throw Exception('WebDav: download collectchanges failed');
        }),
      );
    }
    if (downloadFutures.isNotEmpty) {
      await Future.wait(downloadFutures);
    }
    try {
      if (collectiblesExists) {
        remoteCollectibles = await GStorage.getCollectiblesFromFile(
          '${webDavLocalTempDirectory.path}/collectibles.tmp',
        );
      }
      if (changesExists) {
        remoteChanges = await GStorage.getCollectChangesFromFile(
          '${webDavLocalTempDirectory.path}/collectchanges.tmp',
        );
      }
    } catch (e) {
      KazumiLogger().e('WebDav: get collectibles failed', error: e);
      throw Exception('WebDav: get collectibles from file failed');
    }
    if (remoteChanges.isNotEmpty || remoteCollectibles.isNotEmpty) {
      await GStorage.patchCollectibles(remoteCollectibles, remoteChanges);
    }
    await _updateBox('collectibles');
    if (GStorage.collectChanges.isNotEmpty) {
      await _updateBox('collectchanges');
    }
  }

  Future<void> _syncHistory() async {
    await _ensureHistoryStorage();
    final historySync = HistorySyncService();
    final deviceId = await historySync.getDeviceId();
    final runDirectory = await _createHistorySyncRunDirectory();

    try {
      final downloads = await _downloadHistorySyncFiles(
        runDirectory: runDirectory,
        deviceId: deviceId,
      );
      final snapshotReadResult = await _readRemoteHistorySnapshot(
        historySync,
        downloads.snapshotFile,
      );
      var remoteSnapshot = snapshotReadResult.snapshot;
      var importedLegacyHistory = false;

      if (_isEmptyHistorySnapshot(remoteSnapshot) &&
          downloads.eventFiles.isEmpty) {
        importedLegacyHistory = await _tryImportLegacyHistory(runDirectory);
        if (importedLegacyHistory) {
          remoteSnapshot = await historySync.buildSnapshotFromLocal();
        }
      }

      final snapshotInitialized = GStorage.getSetting(
        SettingsKeys.historySyncSnapshotInitialized,
      );
      final localBatch = await historySync.prepareLocalLogs(
        runDirectory: runDirectory,
        forceCheckpoint:
            snapshotInitialized != true ||
            snapshotReadResult.needsRepair ||
            downloads.currentDeviceLogOversized ||
            importedLegacyHistory,
      );
      final mergedRemoteSnapshot = await _mergeRemoteHistoryEventFiles(
        historySync: historySync,
        snapshot: remoteSnapshot,
        eventFiles: downloads.eventFiles,
      );
      // Salvage interrupted local writes; reject malformed remote files as a whole.
      final mergedFromFiles = await historySync.mergeEventFiles(
        snapshot: mergedRemoteSnapshot,
        eventFiles: localBatch.files,
        inMemoryEvents: await historySync.buildLocalStateEvents(),
        tolerateMalformedLines: true,
      );

      final mergedSnapshot = await historySync.reconcileAndApplySnapshot(
        mergedFromFiles,
      );

      if (localBatch.shouldCheckpoint) {
        final snapshotFile = File(
          '${runDirectory.path}${Platform.pathSeparator}snapshot.json',
        );
        await historySync.writeSnapshotFile(mergedSnapshot, snapshotFile);
        await _publishHistorySnapshot(
          snapshotFile: snapshotFile,
          deviceId: deviceId,
        );
        await historySync.completeCheckpoint(localBatch);
        await _removeDeviceHistoryChanges(deviceId);
        await GStorage.putSetting(
          SettingsKeys.historySyncSnapshotInitialized,
          true,
        );
      } else {
        final uploadFile = await historySync.copyActiveLogForUpload(
          runDirectory,
        );
        if (uploadFile != null) {
          await _publishDeviceHistoryChanges(
            sourceFile: uploadFile,
            deviceId: deviceId,
          );
        }
      }
    } finally {
      try {
        if (await runDirectory.exists()) {
          await runDirectory.delete(recursive: true);
        }
      } catch (e) {
        KazumiLogger().w(
          'WebDav: failed to clean history sync temp directory',
          error: e,
        );
      }
    }
  }

  bool _isEmptyHistorySnapshot(HistorySyncSnapshot snapshot) {
    return snapshot.histories.isEmpty &&
        snapshot.itemVersions.isEmpty &&
        snapshot.progressVersions.isEmpty &&
        snapshot.deletedVersions.isEmpty &&
        snapshot.clearVersion == null;
  }

  Future<_HistorySnapshotReadResult> _readRemoteHistorySnapshot(
    HistorySyncService historySync,
    File? snapshotFile,
  ) async {
    if (snapshotFile == null) {
      return _HistorySnapshotReadResult(
        snapshot: HistorySyncSnapshot.empty(),
        needsRepair: false,
      );
    }

    try {
      return _HistorySnapshotReadResult(
        snapshot: await historySync.readSnapshotFile(snapshotFile),
        needsRepair: false,
      );
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'WebDav: invalid history snapshot, rebuilding from event logs',
        error: e,
        stackTrace: stackTrace,
      );
      return _HistorySnapshotReadResult(
        snapshot: HistorySyncSnapshot.empty(),
        needsRepair: true,
      );
    }
  }

  Future<HistorySyncSnapshot> _mergeRemoteHistoryEventFiles({
    required HistorySyncService historySync,
    required HistorySyncSnapshot snapshot,
    required List<_DownloadedHistoryEventFile> eventFiles,
  }) async {
    final eventFilesByPath = {
      for (final eventFile in eventFiles)
        eventFile.localFile.path: eventFile.remoteName,
    };
    return historySync.mergeRemoteEventFiles(
      snapshot: snapshot,
      eventFiles: eventFiles.map((eventFile) => eventFile.localFile),
      onInvalidFile: (file, error, stackTrace) async {
        final remoteName = eventFilesByPath[file.path]!;
        KazumiLogger().w(
          'WebDav: invalid remote history event log $remoteName, skipping',
          error: error,
          stackTrace: stackTrace,
        );
        await _quarantineRemoteHistoryEventFile(remoteName);
      },
    );
  }

  Future<Directory> _createHistorySyncRunDirectory() async {
    await _cleanupStaleHistorySyncRunDirectories();
    return webDavLocalTempDirectory.createTemp('history-sync-run-');
  }

  Future<void> _cleanupStaleHistorySyncRunDirectories() async {
    await _ensureLocalTempDirectory();
    final staleBefore = DateTime.now().subtract(_staleRunDirectoryAge);
    await for (final entity in webDavLocalTempDirectory.list(
      followLinks: false,
    )) {
      if (entity is! Directory) {
        continue;
      }
      final name = entity.path.split(Platform.pathSeparator).last;
      if (!name.startsWith('history-sync-run-')) {
        continue;
      }
      try {
        final stat = await entity.stat();
        // A recent directory may belong to another running Kazumi process.
        if (stat.modified.isAfter(staleBefore)) {
          continue;
        }
        await entity.delete(recursive: true);
      } catch (e) {
        KazumiLogger().w(
          'WebDav: failed to remove stale history sync directory $name',
          error: e,
        );
      }
    }
  }

  Future<_HistorySyncDownloads> _downloadHistorySyncFiles({
    required Directory runDirectory,
    required String deviceId,
  }) async {
    File? snapshotFile;
    final historyEntries = await client.readDir(_historyRootPath);
    final hasSnapshot = historyEntries.any(
      (file) => file.name == 'snapshot.json',
    );
    if (hasSnapshot) {
      snapshotFile = File(
        '${runDirectory.path}${Platform.pathSeparator}remote-snapshot.json',
      );
      await client.read2File(_historySnapshotPath, snapshotFile.path);
    }

    final eventFiles = <_DownloadedHistoryEventFile>[];
    var currentDeviceLogOversized = false;
    final changeEntries = await client.readDir(_historyChangesPath);
    var index = 0;
    for (final entry in changeEntries) {
      final name = entry.name ?? '';
      if (!name.endsWith('.jsonl') || entry.size == 0) {
        continue;
      }
      final localFile = File(
        '${runDirectory.path}${Platform.pathSeparator}'
        'remote-events-${index++}.jsonl',
      );
      await client.read2File('$_historyChangesPath/$name', localFile.path);
      if (name == '$deviceId.jsonl' &&
          await localFile.length() >
              HistorySyncService.checkpointLogThresholdBytes) {
        currentDeviceLogOversized = true;
      }
      eventFiles.add(
        _DownloadedHistoryEventFile(remoteName: name, localFile: localFile),
      );
    }

    return _HistorySyncDownloads(
      snapshotFile: snapshotFile,
      eventFiles: eventFiles,
      currentDeviceLogOversized: currentDeviceLogOversized,
    );
  }

  Future<void> _publishHistorySnapshot({
    required File snapshotFile,
    required String deviceId,
  }) {
    return _publishRemoteFile(
      sourceFilePath: snapshotFile.path,
      destinationPath: _historySnapshotPath,
      temporaryPath: '$_historySnapshotPath.$deviceId.cache',
    );
  }

  Future<void> _publishDeviceHistoryChanges({
    required File sourceFile,
    required String deviceId,
  }) {
    final destinationPath = '$_historyChangesPath/$deviceId.jsonl';
    return _publishRemoteFile(
      sourceFilePath: sourceFile.path,
      destinationPath: destinationPath,
      temporaryPath: '$destinationPath.cache',
    );
  }

  Future<void> _publishRemoteFile({
    required String sourceFilePath,
    required String destinationPath,
    required String temporaryPath,
  }) async {
    await _remoteFileCommitter.replaceFile(
      sourceFilePath: sourceFilePath,
      temporaryPath: temporaryPath,
      destinationPath: destinationPath,
      remove: (path) => client.remove(path),
      uploadFromFile: (sourceFilePath, remotePath) =>
          client.writeFromFile(sourceFilePath, remotePath),
      rename: (sourcePath, targetPath) =>
          client.rename(sourcePath, targetPath, true),
      exists: _remoteEntryExists,
    );
  }

  Future<void> _removeDeviceHistoryChanges(String deviceId) async {
    final remotePath = '$_historyChangesPath/$deviceId.jsonl';
    try {
      await client.remove(remotePath);
    } catch (e) {
      KazumiLogger().w(
        'WebDav: failed to remove checkpointed device history log',
        error: e,
      );
    }
  }

  Future<void> _quarantineRemoteHistoryEventFile(String remoteName) {
    final sourcePath = '$_historyChangesPath/$remoteName';
    final quarantinePath =
        '$sourcePath.invalid.'
        '${DateTime.now().millisecondsSinceEpoch}';
    return _quarantineRemoteFile(
      sourcePath: sourcePath,
      quarantinePath: quarantinePath,
      description: 'history event log $remoteName',
    );
  }

  Future<void> _ensureHistoryStorage() async {
    await _ensureLocalTempDirectory();
    await _ensureRemoteDirectory(_syncRootPath);
    await _ensureRemoteDirectory(_historyRootPath);
    await _ensureRemoteDirectory(_historyChangesPath);
  }

  Future<void> _ensureLocalTempDirectory() async {
    if (!await webDavLocalTempDirectory.exists()) {
      await webDavLocalTempDirectory.create(recursive: true);
    }
  }

  Future<void> _ensureRemoteDirectory(String path) async {
    try {
      await client.mkdir(path);
    } catch (e) {
      if (!await _remoteEntryExists(path)) {
        rethrow;
      }
    }
  }

  Future<bool> _remoteEntryExists(String path) async {
    final normalized = path.endsWith('/') && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;
    final index = normalized.lastIndexOf('/');
    final parent = index <= 0 ? '/' : normalized.substring(0, index);
    final name = normalized.substring(index + 1);
    try {
      final files = await client.readDir(parent);
      return files.any((file) => file.name == name);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _tryImportLegacyHistory(Directory runDirectory) async {
    final syncEntries = await client.readDir(_syncRootPath);
    if (!syncEntries.any((file) => file.name == 'histories.tmp')) {
      return false;
    }

    const fileName = 'histories.tmp';
    final existingFile = File(
      '${runDirectory.path}${Platform.pathSeparator}$fileName',
    );
    try {
      await client.read2File('$_syncRootPath/$fileName', existingFile.path);
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'WebDav: failed to download legacy history backup, skipping import',
        error: e,
        stackTrace: stackTrace,
      );
      return false;
    }

    try {
      await GStorage.patchHistory(existingFile.path);
      KazumiLogger().i('WebDav: imported legacy history backup');
      return true;
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'WebDav: invalid legacy history backup, skipping import',
        error: e,
        stackTrace: stackTrace,
      );
      await _quarantineLegacyHistoryBackup();
      return false;
    }
  }

  Future<void> _quarantineLegacyHistoryBackup() async {
    final quarantinePath =
        '$_syncRootPath/histories.invalid.'
        '${DateTime.now().millisecondsSinceEpoch}.tmp';
    await _quarantineRemoteFile(
      sourcePath: '$_syncRootPath/histories.tmp',
      quarantinePath: quarantinePath,
      description: 'legacy history backup',
    );
  }

  Future<void> _quarantineRemoteFile({
    required String sourcePath,
    required String quarantinePath,
    required String description,
  }) async {
    try {
      await client.rename(sourcePath, quarantinePath, false);
      KazumiLogger().w('WebDav: moved invalid $description to $quarantinePath');
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'WebDav: failed to quarantine invalid $description',
        error: e,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> ping() async {
    try {
      await client.ping();
    } catch (e) {
      KazumiLogger().e('WebDav: WebDav ping failed', error: e);
      rethrow;
    }
  }
}

class _HistorySyncDownloads {
  const _HistorySyncDownloads({
    required this.snapshotFile,
    required this.eventFiles,
    required this.currentDeviceLogOversized,
  });

  final File? snapshotFile;
  final List<_DownloadedHistoryEventFile> eventFiles;
  final bool currentDeviceLogOversized;
}

class _DownloadedHistoryEventFile {
  const _DownloadedHistoryEventFile({
    required this.remoteName,
    required this.localFile,
  });

  final String remoteName;
  final File localFile;
}

class _HistorySnapshotReadResult {
  const _HistorySnapshotReadResult({
    required this.snapshot,
    required this.needsRepair,
  });

  final HistorySyncSnapshot snapshot;
  final bool needsRepair;
}

final RegExp _digestAlgorithmPattern = RegExp(
  r'(?:^|,|\s)algorithm\s*=\s*"?([^",\s]+)"?',
  caseSensitive: false,
);

bool _hasAuthScheme(String header, String scheme) {
  final lower = header.trimLeft().toLowerCase();
  return lower == scheme ||
      lower.startsWith('$scheme ') ||
      lower.startsWith('$scheme\t');
}

bool _isSupportedDigestChallenge(String header) {
  if (!_hasAuthScheme(header, 'digest')) return false;
  final algorithm = _digestAlgorithmPattern.firstMatch(header)?.group(1);
  // webdav_client only implements MD5 and MD5-sess digest hashing.
  return algorithm == null || algorithm == 'MD5' || algorithm == 'MD5-sess';
}

// Pick one challenge for Dio Headers.value instead of comma-joining, which
// lets a trailing realm overwrite the Digest realm in webdav_client. Only
// multi-header responses are collapsed; single-line folded headers stay as-is.
String _selectWebDavAuthenticateHeader(List<String> values) {
  for (final value in values) {
    if (_isSupportedDigestChallenge(value)) return value;
  }
  for (final value in values) {
    if (_hasAuthScheme(value, 'basic')) return value;
  }
  for (final value in values) {
    if (_hasAuthScheme(value, 'digest')) return value;
  }
  return values.first;
}

void normalizeWebDavAuthenticateHeaders(Headers headers) {
  final values = headers[Headers.wwwAuthenticateHeader];
  if (values == null || values.length <= 1) return;
  headers.set(
    Headers.wwwAuthenticateHeader,
    _selectWebDavAuthenticateHeader(values),
  );
}
