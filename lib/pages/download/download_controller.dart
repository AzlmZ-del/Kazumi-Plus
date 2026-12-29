import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:crypto/crypto.dart';
import 'package:kazumi/request/apis/danmaku_api.dart';
import 'package:path/path.dart' as path;
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/danmaku/danmaku_module.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/services/download/background_download_service.dart';
import 'package:kazumi/services/download/download_remux_service.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/utils/format.dart';
import 'package:kazumi/utils/episode_url.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/video_source/services.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:mobx/mobx.dart';

part 'download_controller.g.dart';

class DownloadController = _DownloadController with _$DownloadController;

abstract class _DownloadController with Store {
  _DownloadController(
    this._repository,
    this._downloadManager,
    this._pluginsController, {
    DownloadRemuxService? remuxService,
  }) : _remuxService =
           remuxService ?? DownloadRemuxService(AndroidDownloadRemuxEngine());

  final DownloadRemuxService _remuxService;
  final _remuxQueue = AsyncSerialQueue();
  final Map<String, ({DownloadRemuxJob job, Future<void> future})> _remuxJobs =
      {};
  final Map<String, (int, int)> _remuxSegments = {};
  final Map<String, DownloadRemuxStage> _remuxStages = {};

  final IDownloadRepository _repository;
  final IDownloadManager _downloadManager;
  final PluginsController _pluginsController;
  final _backgroundService = BackgroundDownloadService();
  final _resolverPool = VideoSourceResolverPool();
  final _addDownloadQueue = AsyncSerialQueue();

  @observable
  ObservableList<DownloadRecord> records = ObservableList<DownloadRecord>();
  final ObservableList<String> recordKeys = ObservableList<String>();
  final ObservableMap<String, DownloadRecord> recordByKey =
      ObservableMap<String, DownloadRecord>();

  final List<_ResolveRequest> _resolveQueue = [];
  final Map<String, VideoSourceResolverLease> _activeResolveLeases = {};
  bool _isBackgroundServiceInitialized = false;

  Future<void> init() async {
    _replaceRecords(_repository.getAllRecords());

    // Reset any incomplete states to 'paused' on startup
    // This includes 'pending' because the in-memory queue is lost on restart
    var resetIncompleteRecords = false;
    for (final record in records) {
      bool changed = false;
      for (final entry in record.episodes.entries) {
        if (entry.value.status == DownloadStatus.converting) {
          entry.value.status = DownloadStatus.completed;
          entry.value.errorMessage = '上次 MP4 转换中断，原切片已保留，可重试转换';
          changed = true;
        }
        if (entry.value.status == DownloadStatus.downloading ||
            entry.value.status == DownloadStatus.resolving ||
            entry.value.status == DownloadStatus.pending) {
          entry.value.status = DownloadStatus.paused;
          changed = true;
        }
      }
      if (changed) {
        resetIncompleteRecords = true;
        await _repository.putRecord(record);
      }
    }
    if (resetIncompleteRecords) {
      _replaceRecords(_repository.getAllRecords());
    }

    // Migrate legacy Hive danmakuData to separate files to avoid OOM during Hive compaction.
    await _migrateDanmakuDataToFiles();

    _downloadManager.onProgress = _onDownloadProgress;
    await _initBackgroundService();
  }

  /// Migrates danmaku data to separate files on startup and clears the legacy Hive fields.
  Future<void> _migrateDanmakuDataToFiles() async {
    int migratedCount = 0;
    for (final record in records) {
      bool recordChanged = false;
      for (final entry in record.episodes.entries) {
        final episode = entry.value;
        if (episode.danmakuData.isEmpty || episode.downloadDirectory.isEmpty) {
          continue;
        }
        try {
          // danmakuData is already a JSON array, so embed it directly in the new format.
          // Avoid the overhead of jsonDecode, creating N DanmakuEntry objects, toJson, and jsonEncode.
          final file = File(
            _danmakuFilePath(
              episode.downloadDirectory,
              fileStem: episode.downloadFileStem,
            ),
          );
          await file.writeAsString(
            '{"danDanBangumiID":${episode.danDanBangumiID},"danmakus":${episode.danmakuData}}',
          );
          episode.danmakuData = '';
          recordChanged = true;
          migratedCount++;
        } catch (e) {
          KazumiLogger().w(
            'DownloadController: danmaku migration failed for episode ${entry.key}',
            error: e,
          );
        }
      }
      if (recordChanged) {
        await _repository.putRecord(record);
      }
    }
    if (migratedCount > 0) {
      KazumiLogger().i(
        'DownloadController: migrated danmaku data for $migratedCount episodes',
      );
    }
  }

  Future<void> _initBackgroundService() async {
    if (!_backgroundService.isSupported) return;
    if (_isBackgroundServiceInitialized) return;

    await _backgroundService.init();
    _backgroundService.onPauseAll = pauseAllDownloads;
    _backgroundService.addTaskDataCallback(_onTaskData);
    _isBackgroundServiceInitialized = true;
  }

  void _onTaskData(Object data) {
    if (data is Map) {
      final action = data['action'];
      if (action == 'button_pressed') {
        _backgroundService.handleNotificationAction(data['id'] as String);
      } else if (action == 'navigate_to_download') {
        _backgroundService.handleNavigateToDownload();
      }
    }
  }

  final Map<String, double> _speeds = {};
  final _backgroundNotificationUpdater = _LatestAsyncRunner();
  DateTime _lastUiUpdateTime = DateTime.now();
  static const _uiUpdateInterval = Duration(milliseconds: 500);

  void _onDownloadProgress(
    String recordKey,
    int episodeNumber,
    DownloadEpisode episode,
    double speed,
  ) {
    final record = _repository.getRecord(recordKey);
    if (record == null || !record.episodes.containsKey(episodeNumber)) {
      return;
    }
    if (episode.status == DownloadStatus.completed &&
        _remuxService.supported &&
        path.extension(episode.localM3u8Path).toLowerCase() == '.m3u8') {
      unawaited(_convertDownloadedHls(record, episodeNumber, episode));
      return;
    }
    _repository.updateEpisode(recordKey, episodeNumber, episode);

    // Download directories are created only when downloading starts; cache danmaku on completion for queued or resumed episodes.
    if (episode.status == DownloadStatus.completed &&
        GStorage.getSetting(SettingsKeys.downloadDanmaku)) {
      _fetchAndCacheDanmakuAsync(record.bangumiId, episode);
    }

    final key = '${recordKey}_$episodeNumber';

    final isFinalState =
        episode.status == DownloadStatus.completed ||
        episode.status == DownloadStatus.failed ||
        episode.status == DownloadStatus.paused;
    if (isFinalState) {
      _speeds.remove(key);
    } else {
      _speeds[key] = speed;
    }

    final now = DateTime.now();
    if (isFinalState ||
        now.difference(_lastUiUpdateTime) >= _uiUpdateInterval) {
      _lastUiUpdateTime = now;
      _refreshRecord(recordKey);
      _queueBackgroundNotificationUpdate();
    }
  }

  void _queueBackgroundNotificationUpdate() {
    _backgroundNotificationUpdater.schedule(() async {
      try {
        await _updateBackgroundNotification();
      } catch (e) {
        KazumiLogger().w(
          'DownloadController: background notification update failed',
          error: e,
        );
      }
    });
  }

  Future<void> _updateBackgroundNotification() async {
    if (!_backgroundService.isRunning) return;

    final stats = _getDownloadStats();
    if (!stats.hasWork) {
      await _backgroundService.stopService();
      return;
    }

    var totalSpeed = 0.0;
    for (final key in stats.activeKeys) {
      totalSpeed += _speeds[key] ?? 0;
    }

    await _backgroundService.updateProgress(
      activeCount: stats.activeCount,
      totalCount: stats.totalCount,
      overallProgress: stats.overallProgress,
      speedText: formatSpeed(totalSpeed),
    );
  }

  Future<void> _startBackgroundServiceIfNeeded() async {
    if (!_backgroundService.isSupported || _backgroundService.isRunning) return;

    final started = await _backgroundService.startService();
    if (started) {
      KazumiLogger().i('DownloadController: background service started');
    }
  }

  _DownloadStats _getDownloadStats() {
    var activeCount = 0;
    var pendingCount = 0;
    var totalCount = 0;
    var totalProgress = 0.0;
    final activeKeys = <String>{};

    for (final record in _repository.getAllRecords()) {
      for (final entry in record.episodes.entries) {
        final episode = entry.value;
        if (episode.status == DownloadStatus.downloading ||
            episode.status == DownloadStatus.converting) {
          activeCount++;
          totalCount++;
          totalProgress += episode.progressPercent;
          activeKeys.add('${record.key}_${entry.key}');
        } else if (episode.status == DownloadStatus.resolving ||
            episode.status == DownloadStatus.pending) {
          pendingCount++;
          totalCount++;
        }
      }
    }

    return _DownloadStats(
      activeCount: activeCount,
      pendingCount: pendingCount,
      totalCount: totalCount,
      overallProgress: totalCount > 0 ? totalProgress / totalCount : 0.0,
      activeKeys: activeKeys,
    );
  }

  double getSpeed(int bangumiId, String pluginName, int episodeNumber) {
    final key = '${pluginName}_${bangumiId}_$episodeNumber';
    return _speeds[key] ?? 0.0;
  }

  /// Segments remuxed so far, or null while no conversion is running.
  (int, int)? getRemuxSegments(
    int bangumiId,
    String pluginName,
    int episodeNumber,
  ) =>
      _remuxSegments[_resolveTaskKey(
        '${pluginName}_$bangumiId',
        episodeNumber,
      )];

  DownloadRemuxStage? getRemuxStage(int bangumiId, String pluginName, int taskNumber) =>
      _remuxStages[_resolveTaskKey('${pluginName}_$bangumiId', taskNumber)];

  @action
  void refreshRecords() {
    _replaceRecords(_repository.getAllRecords());
  }

  void _replaceRecords(List<DownloadRecord> nextRecords) {
    runInAction(() {
      records
        ..clear()
        ..addAll(nextRecords.map(_cloneRecord));

      recordKeys
        ..clear()
        ..addAll(nextRecords.map((record) => record.key));

      recordByKey
        ..clear()
        ..addEntries(
          nextRecords.map(
            (record) => MapEntry(record.key, _cloneRecord(record)),
          ),
        );
    });
  }

  void _refreshRecord(String recordKey) {
    final record = _repository.getRecord(recordKey);
    runInAction(() {
      if (record == null || record.episodes.isEmpty) {
        recordByKey.remove(recordKey);
        recordKeys.remove(recordKey);
        records.removeWhere((item) => item.key == recordKey);
        return;
      }

      final snapshot = _cloneRecord(record);
      recordByKey[recordKey] = snapshot;
      final keyIndex = recordKeys.indexOf(recordKey);
      if (keyIndex == -1) {
        recordKeys.add(recordKey);
      }

      final recordIndex = records.indexWhere((item) => item.key == recordKey);
      if (recordIndex == -1) {
        records.add(_cloneRecord(record));
      } else {
        records[recordIndex] = _cloneRecord(record);
      }
    });
  }

  DownloadRecord? getRecordSnapshot(String recordKey) => recordByKey[recordKey];

  DownloadRecord _cloneRecord(DownloadRecord record) {
    return DownloadRecord(
      record.bangumiId,
      record.bangumiName,
      record.bangumiCover,
      record.pluginName,
      record.episodes.map(
        (episodeNumber, episode) =>
            MapEntry(episodeNumber, _cloneEpisode(episode)),
      ),
      record.createdAt,
    );
  }

  DownloadEpisode _cloneEpisode(DownloadEpisode episode) {
    return DownloadEpisode(
      episode.episodeNumber,
      episode.episodeName,
      episode.road,
      episode.status,
      episode.progressPercent,
      episode.totalSegments,
      episode.downloadedSegments,
      episode.localM3u8Path,
      episode.downloadDirectory,
      episode.networkM3u8Url,
      episode.completedAt,
      episode.errorMessage,
      episode.totalBytes,
      episode.episodePageUrl,
      storageSlot: episode.storageSlot,
      playVariables: Map<String, Object?>.from(episode.playVariables),
      danmakuData: episode.danmakuData,
      danDanBangumiID: episode.danDanBangumiID,
      downloadFileStem: episode.downloadFileStem,
    );
  }

  Plugin? _findPlugin(String pluginName) {
    for (final plugin in _pluginsController.pluginList) {
      if (plugin.name == pluginName) return plugin;
    }
    return null;
  }

  DownloadRecord? getRecord(int bangumiId, String pluginName) {
    return _repository.getRecordByBangumiId(bangumiId, pluginName);
  }

  DownloadEpisode? getEpisode(
    int bangumiId,
    String pluginName,
    int episodeNumber,
  ) {
    return _repository.getEpisode(bangumiId, pluginName, episodeNumber);
  }

  DownloadEpisode? getEpisodeByUrl(
    int bangumiId,
    String pluginName,
    String episodePageUrl,
  ) {
    return _repository.getEpisodeByUrl(bangumiId, pluginName, episodePageUrl);
  }

  String? getLocalVideoPath(int bangumiId, String pluginName, int taskNumber) {
    final episode = _repository.getEpisode(bangumiId, pluginName, taskNumber);
    return _downloadManager.getLocalVideoPath(episode);
  }

  List<DownloadEpisode> getCompletedEpisodes(int bangumiId, String pluginName) {
    return _repository.getCompletedEpisodes(bangumiId, pluginName);
  }

  String _danmakuFilePath(String downloadDirectory, {String fileStem = ''}) {
    final fileName = fileStem.isEmpty
        ? 'danmaku.json'
        : '$fileStem.danmaku.json';
    return path.join(downloadDirectory, fileName);
  }

  /// Reads danmaku data from a file.
  /// Supports the new wrapper containing danDanBangumiID and the legacy plain-array format.
  Future<({List<DanmakuEntry> danmakus, int danDanBangumiID})?>
  _readDanmakuFromFile(String downloadDirectory, {String fileStem = ''}) async {
    if (downloadDirectory.isEmpty) return null;
    final file = File(_danmakuFilePath(downloadDirectory, fileStem: fileStem));
    if (!await file.exists()) return null;
    try {
      final content = await file.readAsString();
      final decoded = jsonDecode(content);
      if (decoded is List) {
        // Legacy format: a plain danmaku array.
        final danmakus = decoded
            .map((json) => DanmakuEntry.fromJson(json))
            .toList();
        return (danmakus: danmakus, danDanBangumiID: 0);
      } else if (decoded is Map<String, dynamic>) {
        // New format: a wrapper containing danDanBangumiID.
        final danDanBangumiID = decoded['danDanBangumiID'] as int? ?? 0;
        final List<dynamic> jsonList = decoded['danmakus'] as List? ?? [];
        final danmakus = jsonList
            .map((json) => DanmakuEntry.fromJson(json))
            .toList();
        return (danmakus: danmakus, danDanBangumiID: danDanBangumiID);
      }
      return null;
    } catch (e) {
      KazumiLogger().w(
        'DownloadController: failed to read danmaku file',
        error: e,
      );
      return null;
    }
  }

  /// Writes danmaku data to a file in the new format, including danDanBangumiID.
  Future<void> _writeDanmakuToFile(
    String downloadDirectory,
    List<DanmakuEntry> danmakus,
    int danDanBangumiID, {
    String fileStem = '',
  }) async {
    if (downloadDirectory.isEmpty) return;
    final file = File(_danmakuFilePath(downloadDirectory, fileStem: fileStem));
    final wrapper = {
      'danDanBangumiID': danDanBangumiID,
      'danmakus': danmakus.map((d) => d.toJson()).toList(),
    };
    await file.writeAsString(jsonEncode(wrapper));
  }

  Future<List<DanmakuEntry>?> getCachedDanmakus(
    int bangumiId,
    String pluginName,
    int taskNumber,
  ) async {
    final episode = _repository.getEpisode(bangumiId, pluginName, taskNumber);
    if (episode == null) return null;

    final fromFile = await _readDanmakuFromFile(
      episode.downloadDirectory,
      fileStem: episode.downloadFileStem,
    );
    if (fromFile != null && fromFile.danmakus.isNotEmpty) {
      return fromFile.danmakus;
    }

    return null;
  }

  Future<void> updateCachedDanmakus(
    int bangumiId,
    String pluginName,
    int taskNumber,
    List<DanmakuEntry> danmakus,
    int danDanBangumiID,
  ) async {
    final recordKey = '${pluginName}_$bangumiId';
    final record = _repository.getRecord(recordKey);
    if (record == null) return;
    final episode = record.episodes[taskNumber];
    if (episode == null) return;

    try {
      // Write to a separate file instead of Hive.
      await _writeDanmakuToFile(
        episode.downloadDirectory,
        danmakus,
        danDanBangumiID,
        fileStem: episode.downloadFileStem,
      );
      // Keep large danmaku payloads out of Hive.
      if (episode.danmakuData.isNotEmpty) {
        episode.danmakuData = '';
        await _repository.updateEpisode(recordKey, taskNumber, episode);
      }
      KazumiLogger().i(
        'DownloadController: updated cached danmakus for episode ${episode.episodeNumber}',
      );
    } catch (e) {
      KazumiLogger().w(
        'DownloadController: failed to update cached danmaku',
        error: e,
      );
    }
  }

  // The serial conversion queue can only have one unpublished output name.
  ({String directory, String stem})? _remuxReservation;

  Set<String> _usedDownloadStems(String directory, {DownloadEpisode? except}) => {
    for (final record in _repository.getAllRecords())
      if (downloadBangumiDirectoryName(record.bangumiName).toLowerCase() == directory)
        for (final episode in record.episodes.values)
          if (!identical(episode, except) && episode.downloadFileStem.isNotEmpty)
            episode.downloadFileStem.toLowerCase(),
  };

  Future<void> startDownload({
    required int bangumiId,
    required String bangumiName,
    required String bangumiCover,
    required String pluginName,
    required int episodeNumber,
    required String episodeName,
    required int road,
    required String episodePageUrl,
    Map<String, Object?> playVariables = const <String, Object?>{},
  }) {
    return _addDownloadQueue.run(() async {
      final recordKey = '${pluginName}_$bangumiId';

      final record =
          _repository.getRecord(recordKey) ??
          DownloadRecord(
            bangumiId,
            bangumiName,
            bangumiCover,
            pluginName,
            {},
            DateTime.now(),
          );

      if (episodePageUrl.isNotEmpty) {
        final urlKey = episodeUrlKey(episodePageUrl);
        for (final entry in record.episodes.entries) {
          if (episodeUrlKey(entry.value.episodePageUrl) == urlKey) {
            final status = entry.value.status;
            if (status == DownloadStatus.paused || status == DownloadStatus.failed) {
              return retryDownload(
                bangumiId: bangumiId,
                pluginName: pluginName,
                episodeNumber: entry.key,
              );
            }
            KazumiLogger().i(
              'DownloadController: episode URL already exists at position ${entry.key}, skipping',
            );
            return;
          }
        }
      }

      var slot = episodeNumber;
      if (record.episodes.containsKey(slot)) {
        slot = 1;
        while (record.episodes.containsKey(slot)) {
          slot++;
        }
      }

      final episode = DownloadEpisode(
        episodeNumber,
        episodeName,
        road,
        DownloadStatus.resolving,
        0.0,
        0,
        0,
        '',
        '',
        '',
        null,
        '',
        0,
        episodePageUrl,
        storageSlot: slot == episodeNumber ? null : slot,
        playVariables: Map<String, Object?>.from(playVariables),
      );
      final directoryName = downloadBangumiDirectoryName(
        record.bangumiName,
      ).toLowerCase();
      final usedStems = _usedDownloadStems(directoryName);
      if (_remuxReservation?.directory == directoryName) {
        usedStems.add(_remuxReservation!.stem);
      }
      final baseStem = downloadFileStem(episode);
      var fileStem = baseStem;
      if (usedStems.contains(fileStem.toLowerCase())) {
        final identity = jsonEncode([recordKey, episodePageUrl, road, slot]);
        final suffix = sha256
            .convert(utf8.encode(identity))
            .toString()
            .substring(0, 8);
        fileStem = '${baseStem}_$suffix';
        var attempt = 2;
        while (usedStems.contains(fileStem.toLowerCase())) {
          fileStem = '${baseStem}_${suffix}_${attempt++}';
        }
      }
      episode.downloadFileStem = fileStem;

      record.episodes[slot] = episode;
      await _repository.putRecord(record);
      refreshRecords();

      _resolveQueue.add(
        _ResolveRequest(
          recordKey: recordKey,
          bangumiId: bangumiId,
          pluginName: pluginName,
          episodeNumber: slot,
          episodePageUrl: episodePageUrl,
          playVariables: episode.playVariables,
        ),
      );
      _processResolveQueue();
    });
  }

  void _processResolveQueue() {
    if (_resolveQueue.isEmpty) return;

    _resolverPool.resize(
      GStorage.getSetting(SettingsKeys.downloadParallelEpisodes),
    );

    var index = 0;
    while (index < _resolveQueue.length) {
      final request = _resolveQueue[index];
      final key = _resolveTaskKey(request.recordKey, request.episodeNumber);

      if (_activeResolveLeases.containsKey(key)) {
        index++;
        continue;
      }

      final lease = _resolverPool.tryAcquire(key);
      if (lease == null) return;

      _resolveQueue.removeAt(index);
      _activeResolveLeases[key] = lease;
      unawaited(_resolveAndEnqueue(request, lease));
    }
  }

  Future<void> _resolveAndEnqueue(
    _ResolveRequest request,
    VideoSourceResolverLease lease,
  ) async {
    final key = _resolveTaskKey(request.recordKey, request.episodeNumber);
    var wasCancelled = false;

    try {
      final plugin = _findPlugin(request.pluginName);
      if (plugin == null) {
        _failEpisode(
          request.recordKey,
          request.episodeNumber,
          '找不到插件 ${request.pluginName}',
        );
        return;
      }

      final record = _repository.getRecord(request.recordKey);
      if (record == null) return;
      final episode = record.episodes[request.episodeNumber];
      if (episode == null) return;

      if (episode.status != DownloadStatus.resolving) return;

      final fullUrl = plugin.buildFullUrl(request.episodePageUrl);

      KazumiLogger().i(
        'DownloadController: resolving video URL for episode ${request.episodeNumber} from $fullUrl',
      );

      String? m3u8Url;
      if (plugin.hasPlayApi) {
        // The media URL comes from an authenticated API and is unavailable to the webview.
        try {
          if (lease.isCancelled) {
            throw const VideoSourceCancelledException();
          }
          m3u8Url = await plugin.resolvePlayUrl(
            plugin.buildPlayResourceUrl(request.episodePageUrl),
            playVariables: request.playVariables,
          );
        } catch (e) {
          if (lease.isCancelled) {
            wasCancelled = true;
          } else {
            KazumiLogger().e(
              'DownloadController: play api resolution failed',
              error: e,
            );
          }
        }
      } else {
        try {
          if (lease.isCancelled) {
            throw const VideoSourceCancelledException();
          }
          final source = await lease.resolve(
            fullUrl,
            useLegacyParser: plugin.useLegacyParser,
            timeout: const Duration(seconds: 30),
            userAgent: plugin.userAgent,
          );
          m3u8Url = source.url;
        } on VideoSourceTimeoutException {
          if (lease.isCancelled) {
            wasCancelled = true;
          } else {
            KazumiLogger().w(
              'DownloadController: WebView resolution timed out',
            );
          }
        } on VideoSourceCancelledException {
          wasCancelled = true;
          KazumiLogger().i('DownloadController: WebView resolution cancelled');
        } catch (e) {
          if (lease.isCancelled) {
            wasCancelled = true;
          } else {
            lease.retire();
            KazumiLogger().e(
              'DownloadController: WebView resolution failed',
              error: e,
            );
          }
        }
      }

      if (wasCancelled || lease.isCancelled) {
        return;
      }

      if (m3u8Url == null || m3u8Url.isEmpty) {
        _failEpisode(request.recordKey, request.episodeNumber, '解析视频源超时');
        return;
      }

      KazumiLogger().i(
        'DownloadController: resolved M3U8 URL for episode ${request.episodeNumber}: $m3u8Url',
      );

      final freshRecord = _repository.getRecord(request.recordKey);
      if (freshRecord == null) return;
      final freshEpisode = freshRecord.episodes[request.episodeNumber];
      if (freshEpisode == null) return;

      if (freshEpisode.status != DownloadStatus.resolving) return;

      // Local sniffed playlists are single-use, so retries resolve again.
      freshEpisode.networkM3u8Url = path.isAbsolute(m3u8Url) ? '' : m3u8Url;
      freshEpisode.status = DownloadStatus.downloading;
      await _repository.updateEpisode(
        request.recordKey,
        request.episodeNumber,
        freshEpisode,
      );
      _refreshRecord(request.recordKey);

      await _startBackgroundServiceIfNeeded();

      final httpHeaders = plugin.buildHttpHeaders();
      bool adBlockerEnabled =
          _repository.getForceAdBlocker() || plugin.adBlocker;

      await _enqueue(
        DownloadRequest(
          recordKey: request.recordKey,
          bangumiId: request.bangumiId,
          bangumiName: freshRecord.bangumiName,
          pluginName: request.pluginName,
          episodeNumber: request.episodeNumber,
          m3u8Url: m3u8Url,
          httpHeaders: httpHeaders,
          adBlockerEnabled: adBlockerEnabled,
          episode: freshEpisode,
        ),
      );
    } finally {
      _releaseResolveLease(key, lease);
    }
  }

  /// Also publishes the pending status set while every slot is taken.
  Future<void> _enqueue(DownloadRequest request) async {
    await _downloadManager.enqueue(request);
    _refreshRecord(request.recordKey);
  }

  void _releaseResolveLease(String key, VideoSourceResolverLease lease) {
    if (_activeResolveLeases[key] == lease) {
      _activeResolveLeases.remove(key);
    }
    _resolverPool.release(lease);
    _processResolveQueue();
  }

  String _resolveTaskKey(String recordKey, int episodeNumber) =>
      '${recordKey.length}:$recordKey:$episodeNumber';

  bool _resolveTaskKeyBelongsToRecord(String key, String recordKey) =>
      key.startsWith('${recordKey.length}:$recordKey:');

  void _cancelResolve(String recordKey, int episodeNumber) {
    final key = _resolveTaskKey(recordKey, episodeNumber);
    _resolveQueue.removeWhere(
      (r) => r.recordKey == recordKey && r.episodeNumber == episodeNumber,
    );
    _activeResolveLeases.remove(key)?.cancel();
    _resolverPool.cancel(key);
  }

  void _cancelResolveRecord(String recordKey) {
    _resolveQueue.removeWhere((r) => r.recordKey == recordKey);
    final activeKeys = _activeResolveLeases.keys
        .where((key) => _resolveTaskKeyBelongsToRecord(key, recordKey))
        .toList();
    for (final key in activeKeys) {
      _activeResolveLeases.remove(key)?.cancel();
      _resolverPool.cancel(key);
    }
  }

  void _cancelAllResolves() {
    _resolveQueue.clear();
    for (final lease in _activeResolveLeases.values.toList()) {
      lease.cancel();
    }
    _activeResolveLeases.clear();
    _resolverPool.cancelAll();
  }

  void _fetchAndCacheDanmakuAsync(int bangumiId, DownloadEpisode episode) {
    final episodeNumber = episode.episodeNumber;
    Future(() async {
      try {
        KazumiLogger().i(
          'DownloadController: fetching danmaku for episode $episodeNumber (async)',
        );

        final danDanBangumiID =
            await DanmakuApi.getDanDanBangumiIDByBgmBangumiID(bangumiId);
        if (danDanBangumiID == 0) {
          KazumiLogger().w(
            'DownloadController: failed to get DanDan bangumiID for $bangumiId',
          );
          return;
        }

        final danmakus = await DanmakuApi.getDanDanmaku(
          danDanBangumiID,
          episodeNumber,
        );
        if (danmakus.isEmpty) {
          KazumiLogger().i(
            'DownloadController: no danmaku found for episode $episodeNumber',
          );
          return;
        }

        await _writeDanmakuToFile(
          episode.downloadDirectory,
          danmakus,
          danDanBangumiID,
          fileStem: episode.downloadFileStem,
        );

        KazumiLogger().i(
          'DownloadController: cached ${danmakus.length} danmakus for episode $episodeNumber',
        );
      } catch (e) {
        // Danmaku lookup failures do not affect the download.
        KazumiLogger().w(
          'DownloadController: failed to fetch danmaku',
          error: e,
        );
      }
    });
  }

  void _failEpisode(String recordKey, int episodeNumber, String message) {
    final record = _repository.getRecord(recordKey);
    if (record == null) return;
    final episode = record.episodes[episodeNumber];
    if (episode == null) return;
    episode.status = DownloadStatus.failed;
    episode.errorMessage = message;
    _repository.updateEpisode(recordKey, episodeNumber, episode);
    _refreshRecord(recordKey);
    KazumiLogger().w(
      'DownloadController: episode $episodeNumber failed: $message',
    );
  }

  Future<void> _convertDownloadedHls(
    DownloadRecord record,
    int taskNumber,
    DownloadEpisode episode,
  ) async {
    try {
      await _repository.updateEpisode(record.key, taskNumber, episode);
      await convertToMp4(record.bangumiId, record.pluginName, taskNumber);
    } catch (error) {
      KazumiLogger().w('DownloadController: cannot start remux', error: error);
      _refreshRecord(record.key);
    }
  }

  bool get supportsMp4Conversion => _remuxService.supported;

  void _updateRemuxStage(
    String recordKey,
    int taskNumber,
    DownloadRemuxJob job,
    DownloadRemuxStage stage,
  ) {
    final key = _resolveTaskKey(recordKey, taskNumber);
    if (job.cancelled || !identical(_remuxJobs[key]?.job, job)) return;
    if (_remuxStages[key] == stage) return;
    _remuxStages[key] = stage;
    _refreshRecord(recordKey);
  }

  void _updateRemuxProgress(
    String recordKey,
    int taskNumber,
    DownloadEpisode episode,
    DownloadRemuxJob job,
    double progress,
  ) {
    final key = _resolveTaskKey(recordKey, taskNumber);
    if (job.cancelled ||
        !identical(_remuxJobs[key]?.job, job) ||
        episode.status != DownloadStatus.converting) {
      return;
    }
    final value = progress.clamp(0.0, 0.99).toDouble();
    if (value <= episode.progressPercent) return;
    episode.progressPercent = value;
    _refreshRecord(recordKey);
  }

  void _updateRemuxSegments(
    String recordKey,
    int taskNumber,
    DownloadEpisode episode,
    DownloadRemuxJob job,
    int done,
    int total,
  ) {
    final key = _resolveTaskKey(recordKey, taskNumber);
    if (job.cancelled ||
        !identical(_remuxJobs[key]?.job, job) ||
        episode.status != DownloadStatus.converting) {
      return;
    }
    if (done == 0 && total == 0) return;
    if (done < 0 || total < 1 || done > total) return;
    // The native side reports per segment; a jump would mean it batched them.
    final previous = _remuxSegments[key];
    if (previous != null && done < previous.$1) return;
    if (previous != null && previous.$2 != total) return;
    _remuxSegments[key] = (done, total);
    _refreshRecord(recordKey);
  }

  Future<void> convertToMp4(int bangumiId, String pluginName, int taskNumber) {
    final recordKey = '${pluginName}_$bangumiId';
    final key = _resolveTaskKey(recordKey, taskNumber);
    final running = _remuxJobs[key];
    if (running != null) return running.future;
    final episode = _repository.getEpisode(bangumiId, pluginName, taskNumber);
    if (!_remuxService.supported) {
      return Future.error(StateError('此设备不支持 MP4 转换'));
    }
    if (episode == null) {
      return Future.error(StateError('找不到对应下载任务，请刷新下载列表后重试'));
    }
    if (episode.status != DownloadStatus.completed) {
      final reason = switch (episode.status) {
        DownloadStatus.pending => '下载仍在排队',
        DownloadStatus.resolving => '正在解析视频源',
        DownloadStatus.downloading => '下载尚未完成',
        DownloadStatus.paused => '下载已暂停，请恢复并等待完成',
        DownloadStatus.failed => '下载失败，请先重试下载',
        DownloadStatus.converting => '该剧集已在转换',
        _ => '当前下载状态不支持转换',
      };
      return Future.error(StateError('无法转换为 MP4：$reason'));
    }
    if (path.extension(episode.localM3u8Path).toLowerCase() != '.m3u8') {
      return Future.error(StateError('本地播放列表无效，无法转换'));
    }
    final job = DownloadRemuxJob(
      'r${DateTime.now().microsecondsSinceEpoch}_${taskNumber.abs()}',
    );
    final done = Completer<void>();
    _remuxJobs[key] = (job: job, future: done.future);
    _remuxStages[key] = DownloadRemuxStage.queued;
    episode.status = DownloadStatus.converting;
    episode.progressPercent = 0;
    episode.errorMessage = '';
    _refreshRecord(recordKey);
    unawaited(
      _remuxQueue.run(() async {
        try {
          await _repository.updateEpisode(recordKey, taskNumber, episode);
          if (job.cancelled) throw DownloadRemuxCancelled();
          _updateRemuxStage(recordKey, taskNumber, job, DownloadRemuxStage.remuxing);
          await _startBackgroundServiceIfNeeded();
          final record = _repository.getRecord(recordKey);
          if (record == null) throw DownloadRemuxCancelled();
          final directory = downloadBangumiDirectoryName(record.bangumiName).toLowerCase();
          await _remuxService.convert(
            job: job,
            episode: episode,
            stem: episode.downloadFileStem.isEmpty
                ? downloadFileStem(episode)
                : episode.downloadFileStem,
            reserveStem: (stem) {
              final name = stem.toLowerCase();
              if (_usedDownloadStems(directory, except: episode).contains(name)) {
                return false;
              }
              _remuxReservation = (directory: directory, stem: name);
              return true;
            },
            onStage: (stage) => _updateRemuxStage(recordKey, taskNumber, job, stage),
            onProgress: (progress) => _updateRemuxProgress(
              recordKey,
              taskNumber,
              episode,
              job,
              progress,
            ),
            onSegments: (done, total) => _updateRemuxSegments(
              recordKey,
              taskNumber,
              episode,
              job,
              done,
              total,
            ),
            persist: (converted) async {
              // Force a durable path write; progress caching alone is insufficient.
              final record = _repository.getRecord(recordKey);
              if (record == null ||
                  !identical(record.episodes[taskNumber], converted)) {
                throw DownloadRemuxCancelled();
              }
              await _repository.putRecord(record);
              if (!job.cancelled) _refreshRecord(recordKey);
            },
          );
        } catch (error) {
          if (error is DownloadRemuxCancelled && error.restored) return;
          episode.status = DownloadStatus.completed;
          episode.progressPercent = 1;
          final reason = error is PlatformException
              ? error.message ?? error.code
              : error.toString().replaceFirst(RegExp(r'^(Exception: |Bad state: )'), '');
          episode.errorMessage = job.cancelled
              ? DownloadRemuxCancelled.message
              : 'MP4 转换失败（原切片已保留）：$reason';
          try {
            final record = _repository.getRecord(recordKey);
            if (record != null && identical(record.episodes[taskNumber], episode)) {
              await _repository.putRecord(record);
            }
          } catch (persistError) {
            KazumiLogger().w(
              'DownloadController: cannot persist remux fallback',
              error: persistError,
            );
          }
          KazumiLogger().w(
            'DownloadController: remux retained HLS',
            error: error,
          );
        } finally {
          _remuxReservation = null;
          _remuxJobs.remove(key);
          _remuxSegments.remove(key);
          _remuxStages.remove(key);
          _refreshRecord(recordKey);
          try {
            if (!job.cancelled &&
                GStorage.getSetting(SettingsKeys.downloadDanmaku) &&
                !await File(
                  _danmakuFilePath(
                    episode.downloadDirectory,
                    fileStem: episode.downloadFileStem,
                  ),
                ).exists()) {
              _fetchAndCacheDanmakuAsync(bangumiId, episode);
            }
          } catch (error) {
            KazumiLogger().w(
              'DownloadController: remux cache check failed',
              error: error,
            );
          } finally {
            _queueBackgroundNotificationUpdate();
            done.complete();
          }
        }
      }),
    );
    return done.future;
  }

  Future<void> cancelMp4Conversion(
    int bangumiId,
    String pluginName,
    int taskNumber,
  ) async {
    final running =
        _remuxJobs[_resolveTaskKey('${pluginName}_$bangumiId', taskNumber)];
    if (running == null) return;
    try {
      await _remuxService.cancel(running.job);
    } catch (error) {
      KazumiLogger().w('DownloadController: remux cancel failed', error: error);
    }
    await running.future;
  }

  Future<void> pauseDownload(
    int bangumiId,
    String pluginName,
    int episodeNumber,
  ) async {
    final recordKey = '${pluginName}_$bangumiId';
    _downloadManager.pause(recordKey, episodeNumber);
    _cancelResolve(recordKey, episodeNumber);

    final record = _repository.getRecord(recordKey);
    if (record != null) {
      final episode = record.episodes[episodeNumber];
      if (episode != null) {
        episode.status = DownloadStatus.paused;
        await _repository.updateEpisode(recordKey, episodeNumber, episode);
        _refreshRecord(recordKey);
        _queueBackgroundNotificationUpdate();
      }
    }
  }

  Future<void> toggleRecordDownloads(DownloadRecord record) async {
    if (!record.episodes.values.any((e) => DownloadStatus.isActive(e.status))) {
      return resumeAllDownloads(record.bangumiId, record.pluginName);
    }
    _cancelResolveRecord(record.key);
    await _pauseRecords([?_repository.getRecord(record.key)]);
    _queueBackgroundNotificationUpdate();
  }

  Future<void> pauseAllDownloads() async {
    KazumiLogger().i('DownloadController: pausing all downloads');

    _cancelAllResolves();
    await _pauseRecords(_repository.getAllRecords());
    for (final running in _remuxJobs.values.toList()) {
      try {
        await _remuxService.cancel(running.job);
      } catch (_) {}
      await running.future;
    }

    await _backgroundService.stopService();
  }

  Future<void> _pauseRecords(List<DownloadRecord> records) async {
    final active = [
      for (final record in records)
        for (final MapEntry(key: number, value: episode)
            in record.episodes.entries)
          if (DownloadStatus.isActive(episode.status))
            (record.key, number, episode),
    ];
    // Stop every task first, so that none starts in a slot another one frees.
    for (final (recordKey, number, _) in active) {
      _downloadManager.pause(recordKey, number);
    }
    for (final (recordKey, number, episode) in active) {
      episode.status = DownloadStatus.paused;
      await _repository.updateEpisode(recordKey, number, episode);
    }
    refreshRecords();
  }

  Future<void> retryDownload({
    required int bangumiId,
    required String pluginName,
    required int episodeNumber,
  }) async {
    final recordKey = '${pluginName}_$bangumiId';
    final record = _repository.getRecord(recordKey);
    if (record == null) return;
    final episode = record.episodes[episodeNumber];
    if (episode == null) return;

    final plugin = _findPlugin(pluginName);
    if (plugin == null) {
      _failEpisode(recordKey, episodeNumber, '找不到插件 $pluginName');
      return;
    }

    if (episode.networkM3u8Url.isNotEmpty) {
      episode.status = DownloadStatus.downloading;
      episode.errorMessage = '';
      episode.progressPercent = 0.0;
      episode.downloadedSegments = 0;
      await _repository.updateEpisode(recordKey, episodeNumber, episode);
      _refreshRecord(recordKey);

      await _startBackgroundServiceIfNeeded();

      final httpHeaders = plugin.buildHttpHeaders();
      bool adBlockerEnabled =
          _repository.getForceAdBlocker() || plugin.adBlocker;

      await _enqueue(
        DownloadRequest(
          recordKey: recordKey,
          bangumiId: bangumiId,
          bangumiName: record.bangumiName,
          pluginName: pluginName,
          episodeNumber: episodeNumber,
          m3u8Url: episode.networkM3u8Url,
          httpHeaders: httpHeaders,
          adBlockerEnabled: adBlockerEnabled,
          episode: episode,
        ),
      );
    } else {
      _cancelResolve(recordKey, episodeNumber);
      episode.status = DownloadStatus.resolving;
      episode.errorMessage = '';
      episode.progressPercent = 0.0;
      episode.downloadedSegments = 0;
      await _repository.updateEpisode(recordKey, episodeNumber, episode);
      _refreshRecord(recordKey);

      _resolveQueue.add(
        _ResolveRequest(
          recordKey: recordKey,
          bangumiId: bangumiId,
          pluginName: pluginName,
          episodeNumber: episodeNumber,
          episodePageUrl: episode.episodePageUrl,
          playVariables: episode.playVariables,
        ),
      );
      _processResolveQueue();
    }
  }

  Future<void> deleteRecord(int bangumiId, String pluginName) async {
    final recordKey = '${pluginName}_$bangumiId';
    final record = _repository.getRecord(recordKey);
    final episodes = <int, DownloadEpisode>{...?record?.episodes};
    _cancelResolveRecord(recordKey);
    await _stopEpisodes(recordKey, episodes);
    try {
      await _downloadManager.deleteRecordFiles(
        bangumiId,
        pluginName,
        record: _repository.getRecord(recordKey),
      );
      await _repository.deleteRecord(recordKey);
    } finally {
      _refreshRecord(recordKey);
      _queueBackgroundNotificationUpdate();
    }
  }

  Future<void> deleteEpisode(
    int bangumiId,
    String pluginName,
    int episodeNumber,
  ) async {
    final recordKey = '${pluginName}_$bangumiId';
    final episode = _repository.getEpisode(
      bangumiId,
      pluginName,
      episodeNumber,
    );
    _cancelResolve(recordKey, episodeNumber);
    await _stopEpisodes(recordKey, {episodeNumber: ?episode});
    try {
      await _downloadManager.deleteEpisodeFiles(
        bangumiId,
        _repository.getRecord(recordKey)?.bangumiName ?? '',
        pluginName,
        episodeNumber,
        episode: _repository.getEpisode(bangumiId, pluginName, episodeNumber),
      );
      await _repository.deleteEpisode(recordKey, episodeNumber);
    } finally {
      _refreshRecord(recordKey);
      _queueBackgroundNotificationUpdate();
    }
  }

  /// Stops downloads before their files are deleted. Active episodes are
  /// persisted as paused first, so a failed deletion leaves them resumable.
  Future<void> _stopEpisodes(
    String recordKey,
    Map<int, DownloadEpisode> episodes,
  ) async {
    for (final episodeNumber in episodes.keys) {
      final running = _remuxJobs[_resolveTaskKey(recordKey, episodeNumber)];
      if (running != null) {
        try {
          await _remuxService.cancel(running.job);
        } catch (_) {}
        await running.future;
      }
      _downloadManager.cancel(recordKey, episodeNumber);
      _speeds.remove('${recordKey}_$episodeNumber');
    }
    for (final entry in episodes.entries) {
      final episode = entry.value;
      if (episode.status == DownloadStatus.downloading ||
          episode.status == DownloadStatus.resolving ||
          episode.status == DownloadStatus.pending) {
        episode.status = DownloadStatus.paused;
        await _repository.updateEpisode(recordKey, entry.key, episode);
      }
    }
  }

  Future<void> priorityDownload({
    required int bangumiId,
    required String pluginName,
    required int episodeNumber,
  }) async {
    final recordKey = '${pluginName}_$bangumiId';
    final record = _repository.getRecord(recordKey);
    if (record == null) return;
    final episode = record.episodes[episodeNumber];
    if (episode == null) return;

    final plugin = _findPlugin(pluginName);
    if (plugin == null) {
      _failEpisode(recordKey, episodeNumber, '找不到插件 $pluginName');
      return;
    }

    _cancelResolve(recordKey, episodeNumber);

    if (episode.networkM3u8Url.isNotEmpty) {
      episode.status = DownloadStatus.downloading;
      episode.errorMessage = '';
      await _repository.updateEpisode(recordKey, episodeNumber, episode);
      _refreshRecord(recordKey);

      await _startBackgroundServiceIfNeeded();

      final httpHeaders = plugin.buildHttpHeaders();
      bool adBlockerEnabled =
          _repository.getForceAdBlocker() || plugin.adBlocker;

      await _downloadManager.enqueuePriority(
        DownloadRequest(
          recordKey: recordKey,
          bangumiId: bangumiId,
          bangumiName: record.bangumiName,
          pluginName: pluginName,
          episodeNumber: episodeNumber,
          m3u8Url: episode.networkM3u8Url,
          httpHeaders: httpHeaders,
          adBlockerEnabled: adBlockerEnabled,
          episode: episode,
        ),
      );
    } else {
      episode.status = DownloadStatus.resolving;
      episode.errorMessage = '';
      await _repository.updateEpisode(recordKey, episodeNumber, episode);
      _refreshRecord(recordKey);

      _resolveQueue.insert(
        0,
        _ResolveRequest(
          recordKey: recordKey,
          bangumiId: bangumiId,
          pluginName: pluginName,
          episodeNumber: episodeNumber,
          episodePageUrl: episode.episodePageUrl,
          playVariables: episode.playVariables,
        ),
      );
      _processResolveQueue();
    }
  }

  Future<void> resumeAllDownloads(int bangumiId, String pluginName) async {
    final recordKey = '${pluginName}_$bangumiId';
    final record = _repository.getRecord(recordKey);
    if (record == null) return;

    final incompleteEpisodes =
        record.episodes.entries
            .where(
              (e) =>
                  e.value.status == DownloadStatus.paused ||
                  e.value.status == DownloadStatus.failed ||
                  e.value.status == DownloadStatus.pending,
            )
            .toList()
          ..sort((a, b) => a.key.compareTo(b.key));

    for (final entry in incompleteEpisodes) {
      await retryDownload(
        bangumiId: bangumiId,
        pluginName: pluginName,
        episodeNumber: entry.key,
      );
    }

    if (incompleteEpisodes.isNotEmpty) {
      KazumiLogger().i(
        'DownloadController: resumed ${incompleteEpisodes.length} downloads for $recordKey',
      );
    }
  }

  int completedCount(DownloadRecord record) {
    return record.episodes.values
        .where((e) => e.status == DownloadStatus.completed)
        .length;
  }
}

class _ResolveRequest {
  final String recordKey;
  final int bangumiId;
  final String pluginName;
  final int episodeNumber;
  final String episodePageUrl;
  final Map<String, Object?> playVariables;

  _ResolveRequest({
    required this.recordKey,
    required this.bangumiId,
    required this.pluginName,
    required this.episodeNumber,
    required this.episodePageUrl,
    required this.playVariables,
  });
}

class _DownloadStats {
  final int activeCount;
  final int pendingCount;
  final int totalCount;
  final double overallProgress;
  final Set<String> activeKeys;

  const _DownloadStats({
    required this.activeCount,
    required this.pendingCount,
    required this.totalCount,
    required this.overallProgress,
    required this.activeKeys,
  });

  bool get hasWork => activeCount > 0 || pendingCount > 0;
}

class _LatestAsyncRunner {
  bool _isRunning = false;
  bool _needsRun = false;

  void schedule(Future<void> Function() task) {
    if (_isRunning) {
      _needsRun = true;
      return;
    }
    unawaited(_run(task));
  }

  Future<void> _run(Future<void> Function() task) async {
    _isRunning = true;
    try {
      do {
        _needsRun = false;
        await task();
      } while (_needsRun);
    } finally {
      _isRunning = false;
    }
  }
}
