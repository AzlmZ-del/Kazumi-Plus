import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/download/download_remux_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:logger/logger.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _Engine implements DownloadRemuxEngine {
  final Map<String, void Function(double)> progressCallbacks = {};
  final Map<String, void Function(int, int)> segmentCallbacks = {};
  final started = Completer<void>();
  Completer<void>? gate;
  final List<Completer<void>> callGates = [];
  Completer<void>? secondStarted;
  bool fail = false;
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<void> cancel(String id) async {
    if (gate != null && !gate!.isCompleted) gate!.complete();
  }

  @override
  Future<void> remux(
    String id,
    String input,
    String output, {
    void Function(double progress)? onProgress,
    void Function(int done, int total)? onSegments,
  }) async {
    calls++;
    if (onProgress != null) progressCallbacks[id] = onProgress;
    if (onSegments != null) segmentCallbacks[id] = onSegments;
    if (calls == 2 && secondStarted != null && !secondStarted!.isCompleted) {
      secondStarted!.complete();
    }
    if (!started.isCompleted) started.complete();
    if (calls <= callGates.length) await callGates[calls - 1].future;
    await gate?.future;
    if (fail) throw StateError('bad media');
    await File(output).writeAsString('validated-mp4');
  }
}

class _Manager implements IDownloadManager {
  @override
  ProgressCallback? onProgress;
  @override
  void cancel(String key, int slot) {}
  @override
  Future<void> deleteEpisodeFiles(
    int id,
    String name,
    String plugin,
    int slot, {
    DownloadEpisode? episode,
  }) async {
    final dir = Directory(episode!.downloadDirectory);
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  @override
  String? getLocalVideoPath(DownloadEpisode? episode) =>
      episode?.status == DownloadStatus.completed
      ? episode?.localM3u8Path
      : null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform oldPaths;
  setUpAll(() async {
    Logger.level = Level.off;
    root = await Directory.systemTemp.createTemp('kazumi-remux-controller-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    Hive.init(root.path);
    await GStorage.init();
    await GStorage.putSetting(SettingsKeys.downloadDanmaku, false);
  });
  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  Future<({DownloadRecord record, DownloadEpisode episode, Directory dir})>
  fixture() async {
    final base = await root.createTemp('series-');
    final dir = await Directory(
      path.join(base.path, 'Anime', '01'),
    ).create(recursive: true);
    final playlist = await File(
      path.join(dir.path, 'playlist.m3u8'),
    ).writeAsString('#EXTM3U');
    await File(path.join(dir.path, 'seg_00000.ts')).writeAsString('ts');
    await File(path.join(dir.path, '01.danmaku.json')).writeAsString(
      '{"danDanBangumiID":1,"danmakus":[{"m":"测试弹幕","p":"1.0,1,16777215,local"}]}',
    );
    final episode = DownloadEpisode(
      1,
      '01',
      0,
      DownloadStatus.completed,
      1,
      1,
      1,
      playlist.path,
      dir.path,
      '',
      DateTime(2026),
      '',
      2,
      '/season2/1',
      storageSlot: 9,
      downloadFileStem: '01',
      danDanBangumiID: 1,
    );
    final record = DownloadRecord(1, 'Anime', '', 'source', {
      9: episode,
    }, DateTime(2026));
    await GStorage.downloads.clear();
    await GStorage.downloads.put(record.key, record);
    return (record: record, episode: episode, dir: dir);
  }

  test(
    'download completion automatically commits playable MP4 and cached danmaku',
    () async {
      final f = await fixture();
      final repo = DownloadRepository();
      final manager = _Manager();
      final engine = _Engine()..gate = Completer<void>();
      final controller = DownloadController(
        repo,
        manager,
        PluginsController(),
        remuxService: DownloadRemuxService(engine),
      );
      await controller.init();
      manager.onProgress!(f.record.key, 9, f.episode, 0);
      await engine.started.future;
      expect(
        controller.getRecordSnapshot(f.record.key)!.episodes[9]!.status,
        DownloadStatus.converting,
      );
      final startedKey = engine.progressCallbacks.keys.single;
      engine.progressCallbacks[startedKey]!(0.42);
      expect(
        controller
            .getRecordSnapshot(f.record.key)!
            .episodes[9]!
            .progressPercent,
        0.42,
      );
      expect(
        controller.getRecordSnapshot(f.record.key)!.episodes[9]!.status,
        DownloadStatus.converting,
      );
      expect(
        GStorage.downloads.get(f.record.key)!.episodes[9]!.localM3u8Path,
        f.episode.localM3u8Path,
      );
      final done = controller.convertToMp4(1, 'source', 9);
      engine.gate!.complete();
      await done;
      expect(engine.calls, 1);
      final saved = GStorage.downloads.get(f.record.key)!.episodes[9]!;
      expect(saved.status, DownloadStatus.completed);
      expect(saved.taskNumber, 9);
      expect(saved.episodePageUrl, '/season2/1');
      expect(controller.getLocalVideoPath(1, 'source', 9), saved.localM3u8Path);
      expect(saved.localM3u8Path.endsWith('.mp4'), isTrue);
      expect(
        await File(
          path.join(saved.downloadDirectory, '01.danmaku.json'),
        ).readAsString(),
        contains('danDanBangumiID'),
      );
      expect(
        (await controller.getCachedDanmakus(1, 'source', 9))!.single.message,
        '测试弹幕',
      );
      expect(await f.dir.exists(), isFalse);
      expect(controller.getCompletedEpisodes(1, 'source').single.taskNumber, 9);
    },
  );

  test('conversion progress is isolated per episode task', () async {
    final f = await fixture();
    final engine = _Engine()
      ..callGates.addAll([Completer<void>(), Completer<void>()])
      ..secondStarted = Completer<void>();
    final repo = DownloadRepository();
    final controller = DownloadController(
      repo,
      _Manager(),
      PluginsController(),
      remuxService: DownloadRemuxService(engine),
    );
    final secondPlaylist = await File(
      path.join(f.dir.path, 'playlist2.m3u8'),
    ).writeAsString('#EXTM3U');
    final second = DownloadEpisode(
      2,
      '02',
      0,
      DownloadStatus.completed,
      1,
      1,
      1,
      secondPlaylist.path,
      f.dir.path,
      '',
      DateTime(2026),
      '',
      2,
      '/season2/2',
      storageSlot: 10,
      downloadFileStem: '02',
    );
    f.record.episodes[10] = second;
    await GStorage.downloads.put(f.record.key, f.record);

    final firstFuture = controller.convertToMp4(1, 'source', 9);
    await engine.started.future;
    final firstJobId = engine.progressCallbacks.keys.single;
    final secondFuture = controller.convertToMp4(1, 'source', 10);

    engine.progressCallbacks[firstJobId]!(0.36);
    final snapshot = controller.getRecordSnapshot(f.record.key)!;
    expect(snapshot.episodes[9]!.progressPercent, 0.36);
    expect(snapshot.episodes[10]!.progressPercent, 0);

    engine.callGates[0].complete();
    await firstFuture;
    await engine.secondStarted!.future;
    expect(engine.progressCallbacks.length, 2);
    expect(
      controller.getRecordSnapshot(f.record.key)!.episodes[9]!.progressPercent,
      1,
    );

    final secondJobId = engine.progressCallbacks.keys.singleWhere(
      (id) => id != firstJobId,
    );
    engine.progressCallbacks[secondJobId]!(0.72);
    final updated = controller.getRecordSnapshot(f.record.key)!;
    expect(updated.episodes[9]!.progressPercent, 1);
    expect(updated.episodes[10]!.progressPercent, 0.72);

    engine.callGates[1].complete();
    await secondFuture;
    final complete = controller.getRecordSnapshot(f.record.key)!;
    expect(complete.episodes[9]!.status, DownloadStatus.completed);
    expect(complete.episodes[10]!.status, DownloadStatus.completed);
  });

  test(
    'deleting a converting task cancels and waits before deleting source',
    () async {
      final f = await fixture();
      final engine = _Engine()..gate = Completer<void>();
      final repo = DownloadRepository();
      final controller = DownloadController(
        repo,
        _Manager(),
        PluginsController(),
        remuxService: DownloadRemuxService(engine),
      );
      final convert = controller.convertToMp4(1, 'source', 9);
      await engine.started.future;
      final progress = engine.progressCallbacks.values.single;
      await controller.deleteEpisode(1, 'source', 9);
      progress(0.9);
      await convert;
      expect(repo.getRecord(f.record.key), isNull);
      expect(await f.dir.exists(), isFalse);
      expect(
        await File(path.join(f.dir.parent.path, '01.mp4')).exists(),
        isFalse,
      );
    },
  );
  test(
    'failed conversion remains locally playable and retries without network',
    () async {
      final f = await fixture();
      final engine = _Engine()
        ..fail = true
        ..gate = Completer<void>();
      final repo = DownloadRepository();
      final controller = DownloadController(
        repo,
        _Manager(),
        PluginsController(),
        remuxService: DownloadRemuxService(engine),
      );
      final converting = controller.convertToMp4(1, 'source', 9);
      await engine.started.future;
      engine.progressCallbacks.values.single(0.47);
      engine.gate!.complete();
      await converting;
      expect(
        repo.getEpisode(1, 'source', 9)!.localM3u8Path,
        f.episode.localM3u8Path,
      );
      expect(repo.getEpisode(1, 'source', 9)!.status, DownloadStatus.completed);
      expect(repo.getEpisode(1, 'source', 9)!.progressPercent, 1);
      expect(
        repo.getEpisode(1, 'source', 9)!.errorMessage,
        contains('bad media'),
      );
      engine.fail = false;
      await controller.convertToMp4(1, 'source', 9);
      expect(
        repo.getEpisode(1, 'source', 9)!.localM3u8Path.endsWith('.mp4'),
        isTrue,
      );
    },
  );

  test(
    'manual conversion reports a clear reason when download is not complete',
    () async {
      final f = await fixture();
      final repo = DownloadRepository();
      final controller = DownloadController(
        repo,
        _Manager(),
        PluginsController(),
        remuxService: DownloadRemuxService(_Engine()),
      );
      final episode = repo.getEpisode(1, 'source', 9)!
        ..status = DownloadStatus.downloading;
      await expectLater(
        controller.convertToMp4(1, 'source', 9),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('下载尚未完成'),
          ),
        ),
      );
      expect(episode.status, DownloadStatus.downloading);
      expect(await File(f.episode.localM3u8Path).exists(), isTrue);
    },
  );

  test(
    'conversion exposes remuxed segment counts and clears them at the end',
    () async {
      await fixture();
      final repo = DownloadRepository();
      final engine = _Engine()..gate = Completer<void>();
      final controller = DownloadController(
        repo,
        _Manager(),
        PluginsController(),
        remuxService: DownloadRemuxService(engine),
      );
      final converting = controller.convertToMp4(1, 'source', 9);
      await engine.started.future;
      final segments = engine.segmentCallbacks.values.single;
      expect(controller.getRemuxSegments(1, 'source', 9), isNull);

      segments(0, 12);
      expect(controller.getRemuxSegments(1, 'source', 9), (0, 12));
      segments(5, 12);
      expect(controller.getRemuxSegments(1, 'source', 9), (5, 12));
      // Out-of-range reports must not reach the UI.
      segments(13, 12);
      expect(controller.getRemuxSegments(1, 'source', 9), (5, 12));
      // A backwards or resized report would break the per-segment countdown.
      segments(3, 12);
      expect(controller.getRemuxSegments(1, 'source', 9), (5, 12));
      segments(6, 11);
      expect(controller.getRemuxSegments(1, 'source', 9), (5, 12));
      segments(6, 12);
      expect(controller.getRemuxSegments(1, 'source', 9), (6, 12));
      segments(12, 12);
      expect(controller.getRemuxSegments(1, 'source', 9), (12, 12));

      engine.gate!.complete();
      await converting;
      expect(controller.getRemuxSegments(1, 'source', 9), isNull);
    },
  );

  test('restart restores interrupted conversion to playable HLS', () async {
    final f = await fixture();
    f.episode.status = DownloadStatus.converting;
    await GStorage.downloads.put(f.record.key, f.record);
    final repo = DownloadRepository();
    final controller = DownloadController(
      repo,
      _Manager(),
      PluginsController(),
      remuxService: DownloadRemuxService(_Engine()),
    );
    await controller.init();
    final saved = repo.getEpisode(1, 'source', 9)!;
    expect(saved.status, DownloadStatus.completed);
    expect(saved.errorMessage, contains('中断'));
    expect(await File(saved.localM3u8Path).exists(), isTrue);
  });
}
