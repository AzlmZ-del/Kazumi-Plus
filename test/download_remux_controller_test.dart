import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/download/download_detail_page.dart';
import 'package:kazumi/pages/download/download_widgets.dart';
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
  final Map<String, void Function(DownloadRemuxStage)> stageCallbacks = {};
  final started = Completer<void>();
  Completer<void>? gate;
  final List<Completer<void>> callGates = [];
  Completer<void>? secondStarted;
  bool fail = false;
  Object? failure;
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
    void Function(DownloadRemuxStage stage)? onStage,
  }) async {
    calls++;
    if (onProgress != null) progressCallbacks[id] = onProgress;
    if (onSegments != null) segmentCallbacks[id] = onSegments;
    if (onStage != null) stageCallbacks[id] = onStage;
    if (calls == 2 && secondStarted != null && !secondStarted!.isCompleted) {
      secondStarted!.complete();
    }
    if (!started.isCompleted) started.complete();
    if (calls <= callGates.length) await callGates[calls - 1].future;
    await gate?.future;
    if (failure != null) throw failure!;
    if (fail) throw StateError('bad media');
    await File(output).writeAsString('validated-mp4');
  }
}

class _SavingRepository extends DownloadRepository {
  final saving = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> putRecord(DownloadRecord record) async {
    await super.putRecord(record);
    if (record.episodes[9]!.localM3u8Path.endsWith('.mp4')) {
      saving.complete();
      await release.future;
    }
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

class _DetailController extends DownloadController {
  _DetailController(this.record)
      : super(DownloadRepository(), _Manager(), PluginsController(),
            remuxService: DownloadRemuxService(_Engine())) {
    publish();
  }

  final DownloadRecord record;
  final converted = <int>[];
  final cancelled = <int>[];
  Completer<void>? conversion;
  DownloadRemuxStage stage = DownloadRemuxStage.remuxing;

  @override
  DownloadRemuxStage? getRemuxStage(int id, String plugin, int taskNumber) => stage;

  void publish() {
    recordByKey[record.key] = DownloadRecord(
      record.bangumiId, record.bangumiName, record.bangumiCover,
      record.pluginName, Map.of(record.episodes), record.createdAt,
    );
  }

  @override
  Future<void> convertToMp4(int id, String plugin, int taskNumber) {
    converted.add(taskNumber);
    final episode = record.episodes[taskNumber]!;
    episode.status = DownloadStatus.converting;
    episode.progressPercent = 0.42;
    episode.errorMessage = '';
    conversion = Completer<void>();
    publish();
    return conversion!.future;
  }

  void complete() {
    final episode = record.episodes[9]!;
    episode.status = DownloadStatus.completed;
    episode.progressPercent = 1;
    episode.errorMessage = '';
    episode.localM3u8Path = '${episode.downloadDirectory}/01.mp4';
    publish();
    conversion!.complete();
  }

  @override
  (int, int)? getRemuxSegments(int id, String plugin, int taskNumber) => (5, 12);

  @override
  Future<void> cancelMp4Conversion(int id, String plugin, int taskNumber) async {
    cancelled.add(taskNumber);
    final episode = record.episodes[taskNumber]!;
    episode.status = DownloadStatus.completed;
    episode.progressPercent = 1;
    episode.errorMessage = 'MP4 转换已取消，原切片已保留';
    publish();
    conversion!.complete();
  }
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

  test('cancelling a pending MP4 commit restores HLS after reopening Hive', () async {
    final f = await fixture();
    final original = f.episode.localM3u8Path;
    final repo = _SavingRepository();
    final controller = DownloadController(
      repo,
      _Manager(),
      PluginsController(),
      remuxService: DownloadRemuxService(_Engine()),
    );
    final converting = controller.convertToMp4(1, 'source', 9);
    await repo.saving.future;
    expect(controller.getRemuxStage(1, 'source', 9), DownloadRemuxStage.saving);
    final cancelling = controller.cancelMp4Conversion(1, 'source', 9);
    repo.release.complete();
    await Future.wait([converting, cancelling]);

    await GStorage.downloads.close();
    GStorage.downloads = await Hive.openBox<DownloadRecord>('downloads');
    final saved = GStorage.downloads.get(f.record.key)!.episodes[9]!;
    expect(saved.localM3u8Path, original);
    expect(saved.status, DownloadStatus.completed);
    expect(saved.errorMessage, 'MP4 转换已取消，原切片已保留');
    expect(await File(original).exists(), isTrue);
    expect(await File(path.join(f.dir.path, 'seg_00000.ts')).exists(), isTrue);
    expect(await File(path.join(f.dir.path, '01.danmaku.json')).exists(), isTrue);
    for (final name in ['01.mp4', '01.danmaku.json']) {
      expect(await File(path.join(f.dir.parent.path, name)).exists(), isFalse);
    }
  });

  test('fallback names skip direct downloads before their first byte', () async {
    final f = await fixture();
    final existing = await File(
      path.join(f.dir.parent.path, '01.mp4'),
    ).writeAsString('existing');
    f.record.episodes[10] = DownloadEpisode(
      10, '01_2', 0, DownloadStatus.downloading, 0, 1, 0,
      path.join(f.dir.parent.path, '01_2.mp4'), f.dir.parent.path,
      '', null, '', 0, '/season2/10', downloadFileStem: '01_2',
    );
    await GStorage.downloads.put(f.record.key, f.record);
    final repo = DownloadRepository();
    final controller = DownloadController(
      repo,
      _Manager(),
      PluginsController(),
      remuxService: DownloadRemuxService(_Engine()),
    );
    await controller.convertToMp4(1, 'source', 9);
    expect(repo.getEpisode(1, 'source', 9)!.downloadFileStem, '01_3');
    expect(await existing.readAsString(), 'existing');
    expect(await File(f.record.episodes[10]!.localM3u8Path).exists(), isFalse);
  });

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
    expect(controller.getRemuxStage(1, 'source', 9), DownloadRemuxStage.remuxing);
    expect(controller.getRemuxStage(1, 'source', 10), DownloadRemuxStage.queued);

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
      engine.failure = PlatformException(
        code: 'REMUX_FAILED',
        message: '校验 MP4 失败：音频样本数不匹配',
      );
      await controller.convertToMp4(1, 'source', 9);
      final message = repo.getEpisode(1, 'source', 9)!.errorMessage;
      expect(message, contains('校验 MP4 失败：音频样本数不匹配'));
      expect(message, isNot(contains('PlatformException')));
      expect(repo.getEpisode(1, 'source', 9)!.localM3u8Path, f.episode.localM3u8Path);
      expect(await File(f.episode.localM3u8Path).exists(), isTrue);
      engine.failure = null;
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
      final f = await fixture();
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
      segments(0, 0);
      expect(controller.getRemuxSegments(1, 'source', 9), (12, 12));
      final stage = engine.stageCallbacks.values.single;
      engine.progressCallbacks.values.single(0.99);
      stage(DownloadRemuxStage.validating);
      expect(controller.getRemuxSegments(1, 'source', 9), (12, 12));
      expect(controller.getRemuxStage(1, 'source', 9), DownloadRemuxStage.validating);
      expect(controller.getRecordSnapshot(f.record.key)!.episodes[9]!.progressPercent, 0.99);

      engine.gate!.complete();
      await converting;
      expect(controller.getRemuxSegments(1, 'source', 9), isNull);
    },
  );

  testWidgets('detail page converts and cancels using the stored task slot', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = await tester.runAsync(fixture);
    final controller = _DetailController(f!.record);
    await tester.pumpWidget(MaterialApp(
      home: DownloadDetailPage(recordKey: f.record.key, controller: controller),
    ));
    await tester.pump();
    await tester.tap(find.byTooltip('转换为 MP4'));
    await tester.pump();
    expect(controller.converted, [9]);
    expect(find.textContaining('42% · 合并 MP4'), findsOneWidget);
    expect(find.textContaining('分片 5/12'), findsOneWidget);
    for (final entry in {
      DownloadRemuxStage.validating: '校验 MP4',
      DownloadRemuxStage.saving: '保存 MP4',
    }.entries) {
      controller.stage = entry.key;
      controller.publish();
      await tester.pump();
      expect(find.text('${entry.value} · 分片 5/12'), findsOneWidget);
    }
    controller.stage = DownloadRemuxStage.queued;
    controller.publish();
    await tester.pump();
    expect(find.text('等待转换'), findsOneWidget);
    controller.stage = DownloadRemuxStage.remuxing;
    controller.publish();
    await tester.pump();
    expect(find.byTooltip('取消转换，保留原切片'), findsOneWidget);
    expect(find.text('继续下载'), findsNothing);
    final summary = DownloadSummary(
      controller.getRecordSnapshot(f.record.key)!.episodes.values,
    );
    expect(summary.converting, 1);
    expect(summary.hasDownloadWork, isFalse);
    expect(summary.statusText, '1 集正在转换 MP4');
    await tester.tap(find.byTooltip('取消转换，保留原切片'));
    await tester.pump();
    expect(controller.cancelled, [9]);
    expect(find.textContaining('MP4 转换已取消'), findsNothing);
    expect(find.byTooltip('转换为 MP4'), findsOneWidget);
    expect(await tester.runAsync(() => File(f.episode.localM3u8Path).exists()), isTrue);

    await tester.tap(find.byTooltip('转换为 MP4'));
    await tester.pump();
    expect(controller.converted, [9, 9]);
    controller.complete();
    await tester.pump();
    expect(find.text('MP4 转换完成，弹幕缓存已保留'), findsNothing);
    expect(find.byTooltip('转换为 MP4'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });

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
