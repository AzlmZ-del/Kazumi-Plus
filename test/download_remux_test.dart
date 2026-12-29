import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/services/download/download_remux_service.dart';
import 'package:path/path.dart' as path;

class _Engine implements DownloadRemuxEngine {
  bool fail = false;
  bool cancelDuring = false;
  DownloadRemuxJob? job;
  void Function(double progress)? onProgress;
  @override
  bool get supported => true;
  @override
  Future<void> cancel(String id) async {}
  @override
  Future<void> remux(
    String id,
    String input,
    String output, {
    void Function(double progress)? onProgress,
    void Function(int done, int total)? onSegments,
    void Function(DownloadRemuxStage stage)? onStage,
  }) async {
    this.onProgress = onProgress;
    if (fail) {
      await File(output).writeAsString('other writer');
      throw StateError('output already exists');
    }
    await File(output).writeAsBytes([0, 0, 0, 24, 102, 116, 121, 112]);
    if (cancelDuring) job!.cancelled = true;
  }
}

void main() {
  late Directory root;
  late Directory episodeDir;
  late DownloadEpisode episode;
  late _Engine engine;
  late DownloadRemuxJob job;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('kazumi-remux-test-');
    episodeDir = await Directory(
      path.join(root.path, 'Anime', '第01集'),
    ).create(recursive: true);
    final playlist = await File(
      path.join(episodeDir.path, 'playlist.m3u8'),
    ).writeAsString('#EXTM3U\n');
    await File(
      path.join(episodeDir.path, 'seg_00000.ts'),
    ).writeAsString('source');
    await File(
      path.join(episodeDir.path, '第01集.danmaku.json'),
    ).writeAsString('{"danmakus":[]}');
    episode = DownloadEpisode(
      1,
      '第01集',
      0,
      DownloadStatus.converting,
      1,
      1,
      1,
      playlist.path,
      episodeDir.path,
      '',
      DateTime(2026),
      '',
      6,
      '/season2/1',
      storageSlot: -1,
      downloadFileStem: '第01集',
      danDanBangumiID: 123,
    );
    engine = _Engine();
    job = DownloadRemuxJob('test');
    engine.job = job;
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  test(
    'commits MP4 path and cache before deleting only owned HLS files',
    () async {
      final unrelated = await File(
        path.join(episodeDir.path, 'notes.txt'),
      ).writeAsString('keep');
      var persisted = false;
      await DownloadRemuxService(engine).convert(
        job: job,
        episode: episode,
        stem: '第01集',
        onProgress: (progress) => episode.progressPercent = progress,
        persist: (value) async {
          expect(await File(value.localM3u8Path).exists(), isTrue);
          expect(
            await File(
              path.join(
                value.downloadDirectory,
                '${value.downloadFileStem}.danmaku.json',
              ),
            ).exists(),
            isTrue,
          );
          expect(
            await File(path.join(episodeDir.path, 'seg_00000.ts')).exists(),
            isTrue,
          );
          persisted = true;
        },
      );
      expect(persisted, isTrue);
      expect(
        episode.localM3u8Path,
        path.join(episodeDir.parent.path, '第01集.mp4'),
      );
      expect(episode.taskNumber, -1);
      expect(episode.episodeNumber, 1);
      expect(episode.episodePageUrl, '/season2/1');
      expect(episode.danDanBangumiID, 123);
      expect(
        await File(path.join(episodeDir.path, 'seg_00000.ts')).exists(),
        isFalse,
      );
      expect(await unrelated.exists(), isTrue);
    },
  );

  for (final mode in ['native failure', 'persist failure', 'cancel']) {
    test('$mode retains HLS and rolls back media/cache', () async {
      final original = episode.localM3u8Path;
      episode.progressPercent = 1;
      engine.fail = mode == 'native failure';
      engine.cancelDuring = mode == 'cancel';
      await expectLater(
        DownloadRemuxService(engine).convert(
          job: job,
          episode: episode,
          stem: '第01集',
          onProgress: (progress) => episode.progressPercent = progress,
          persist: (_) async {
            if (mode == 'persist failure') throw StateError('disk full');
          },
        ),
        throwsA(anything),
      );
      final temporary = File(
        path.join(episodeDir.parent.path, '.第01集.test.partial.mp4'),
      );
      if (mode == 'native failure') {
        expect(await temporary.readAsString(), 'other writer');
      } else {
        expect(await temporary.exists(), isFalse);
      }
      expect(episode.localM3u8Path, original);
      expect(episode.progressPercent, 1);
      expect(await File(original).exists(), isTrue);
      expect(
        await File(path.join(episodeDir.path, 'seg_00000.ts')).exists(),
        isTrue,
      );
      expect(
        await File(path.join(episodeDir.parent.path, '第01集.mp4')).exists(),
        mode == 'persist failure',
      );
      expect(
        await File(
          path.join(episodeDir.parent.path, '第01集.danmaku.json'),
        ).exists(),
        mode == 'persist failure',
      );
    });
  }

  test('a failed HLS rollback preserves both media and cache copies', () async {
    final original = episode.localM3u8Path;
    final output = path.join(episodeDir.parent.path, '第01集.mp4');
    final writes = <String>[];
    final service = DownloadRemuxService(engine);
    await expectLater(
      service.convert(
        job: job,
        episode: episode,
        stem: '第01集',
        persist: (value) async {
          writes.add(value.localM3u8Path);
          if (writes.length == 1) {
            await service.cancel(job);
          } else {
            throw StateError('rollback failed');
          }
        },
      ),
      throwsStateError,
    );
    expect(writes, [output, original]);
    expect(episode.localM3u8Path, original);
    expect(await File(original).exists(), isTrue);
    expect(await File(output).exists(), isTrue);
    expect(await File(path.join(episodeDir.path, 'seg_00000.ts')).exists(), isTrue);
    for (final dir in [episodeDir, episodeDir.parent]) {
      final cache = File(path.join(dir.path, '第01集.danmaku.json'));
      expect(await cache.readAsString(), '{"danmakus":[]}');
    }
  });

  test('direct download temporary files reserve their output names', () async {
    final partial = await File(
      path.join(episodeDir.parent.path, '第01集.mp4.tmp'),
    ).writeAsString('downloading');
    await DownloadRemuxService(
      engine,
    ).convert(job: job, episode: episode, stem: '第01集', persist: (_) async {});
    expect(episode.downloadFileStem, '第01集_2');
    expect(await partial.readAsString(), 'downloading');
    expect(await File(path.join(episodeDir.parent.path, '第01集.mp4')).exists(), isFalse);
  });

  test(
    'orphan cache reserves its name and named cache wins over legacy cache',
    () async {
      final reserved = await File(
        path.join(episodeDir.parent.path, '第01集.danmaku.json'),
      ).writeAsString('other episode');
      await File(
        path.join(episodeDir.path, 'danmaku.json'),
      ).writeAsString('legacy');
      await DownloadRemuxService(engine).convert(
        job: job,
        episode: episode,
        stem: '第01集',
        persist: (_) async {},
      );
      expect(episode.downloadFileStem, '第01集_2');
      expect(await reserved.readAsString(), 'other episode');
      expect(
        await File(
          path.join(episodeDir.parent.path, '第01集_2.danmaku.json'),
        ).readAsString(),
        '{"danmakus":[]}',
      );
    },
  );

  test('existing MP4 remains intact and new output uses a new name', () async {
    final existing = await File(
      path.join(episodeDir.parent.path, '第01集.mp4'),
    ).writeAsString('existing');
    await DownloadRemuxService(
      engine,
    ).convert(job: job, episode: episode, stem: '第01集', persist: (_) async {});
    expect(await existing.readAsString(), 'existing');
    expect(episode.downloadFileStem, '第01集_2');
  });
}
