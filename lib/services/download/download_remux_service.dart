import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:kazumi/modules/download/download_module.dart';

enum DownloadRemuxStage { queued, remuxing, validating, saving }

abstract class DownloadRemuxEngine {
  bool get supported;
  Future<void> remux(
    String id,
    String input,
    String output, {
    required void Function(double progress) onProgress,
    void Function(int done, int total)? onSegments,
    void Function(DownloadRemuxStage stage)? onStage,
  });
  Future<void> cancel(String id);
}

class AndroidDownloadRemuxEngine implements DownloadRemuxEngine {
  AndroidDownloadRemuxEngine() {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'progress' && call.arguments is Map) {
        final arguments = call.arguments as Map;
        final id = arguments['id'];
        final progress = arguments['progress'];
        if (id is String && progress is num && progress.isFinite) {
          _progressCallbacks[id]?.call(
            progress.toDouble().clamp(0.0, 1.0).toDouble(),
          );
        }
        return null;
      }
      if (call.method == 'segments' && call.arguments is Map) {
        final arguments = call.arguments as Map;
        final id = arguments['id'];
        final done = arguments['done'];
        final total = arguments['total'];
        if (id is String &&
            done is int &&
            total is int &&
            done >= 0 &&
            total >= 0 &&
            done <= total) {
          _segmentCallbacks[id]?.call(done, total);
        }
        return null;
      }
      if (call.method == 'stage' && call.arguments is Map) {
        final arguments = call.arguments as Map;
        final id = arguments['id'];
        final stage = arguments['stage'];
        if (id is String && stage is String) {
          for (final value in DownloadRemuxStage.values) {
            if (value.name == stage) _stageCallbacks[id]?.call(value);
          }
        }
        return null;
      }
      throw MissingPluginException('Unknown remux callback: ${call.method}');
    });
  }
  static const channel = MethodChannel('com.predidit.kazumi/download_remux');
  final Map<String, void Function(double)> _progressCallbacks = {};
  final Map<String, void Function(int, int)> _segmentCallbacks = {};
  final Map<String, void Function(DownloadRemuxStage)> _stageCallbacks = {};
  @override
  bool get supported => Platform.isAndroid;
  @override
  Future<void> remux(
    String id,
    String input,
    String output, {
    required void Function(double progress) onProgress,
    void Function(int done, int total)? onSegments,
    void Function(DownloadRemuxStage stage)? onStage,
  }) async {
    _progressCallbacks[id] = onProgress;
    if (onSegments != null) _segmentCallbacks[id] = onSegments;
    if (onStage != null) _stageCallbacks[id] = onStage;
    try {
      await channel.invokeMethod<Object?>('remux', {
        'id': id,
        'input': input,
        'output': output,
      });
    } finally {
      _progressCallbacks.remove(id);
      _segmentCallbacks.remove(id);
      _stageCallbacks.remove(id);
    }
  }

  @override
  Future<void> cancel(String id) async {
    await channel.invokeMethod<Object?>('cancel', {'id': id});
  }
}

class DownloadRemuxCancelled implements Exception {
  DownloadRemuxCancelled({this.restored = false});
  final bool restored;
  static const message = 'MP4 转换已取消，原切片已保留';
}

class DownloadRemuxJob {
  DownloadRemuxJob(this.id);
  final String id;
  bool cancelled = false;
  bool _committed = false;
}

class DownloadRemuxService {
  DownloadRemuxService(this.engine);
  final DownloadRemuxEngine engine;
  bool get supported => engine.supported;
  Future<void> cancel(DownloadRemuxJob job) async {
    if (job._committed) return;
    job.cancelled = true;
    await engine.cancel(job.id);
  }

  Future<void> convert({
    required DownloadRemuxJob job,
    required DownloadEpisode episode,
    required String stem,
    required Future<void> Function(DownloadEpisode) persist,
    bool Function(String stem)? reserveStem,
    void Function(double progress)? onProgress,
    void Function(int done, int total)? onSegments,
    void Function(DownloadRemuxStage stage)? onStage,
  }) async {
    final input = File(episode.localM3u8Path).absolute;
    final source = input.parent;
    if (!supported || path.extension(input.path).toLowerCase() != '.m3u8') {
      return;
    }
    if (!await input.exists()) throw const FileSystemException('本地播放列表不存在');
    // A dedicated episode folder owns the TS assets; never remove its siblings.
    final target = source.parent;
    final temporary = File(
      path.join(target.path, '.$stem.${job.id}.partial.mp4'),
    );
    if (await temporary.exists()) {
      throw const FileSystemException('转换临时文件已存在');
    }
    var ownsTemporary = false;
    final created = <File>[];
    var persistAttempted = false;
    final oldPath = episode.localM3u8Path;
    final oldDirectory = episode.downloadDirectory;
    final oldStem = episode.downloadFileStem;
    final oldBytes = episode.totalBytes;
    final oldProgress = episode.progressPercent;
    try {
      if (job.cancelled) throw DownloadRemuxCancelled();
      await engine.remux(
        job.id,
        input.path,
        temporary.path,
        onProgress: (progress) {
          if (!job.cancelled) onProgress?.call(progress);
        },
        onSegments: (done, total) {
          if (!job.cancelled) onSegments?.call(done, total);
        },
        onStage: (stage) {
          if (!job.cancelled) onStage?.call(stage);
        },
      );
      // Native owns partial files until it returns a validated output.
      ownsTemporary = true;
      if (job.cancelled) throw DownloadRemuxCancelled();
      final bytes = await temporary.length();
      if (bytes == 0) throw const FileSystemException('转换未生成有效 MP4');
      onStage?.call(DownloadRemuxStage.saving);
      var actualStem = stem;
      var suffix = 2;
      late File output;
      late File destination;
      while (true) {
        if (job.cancelled) throw DownloadRemuxCancelled();
        output = File(path.join(target.path, '$actualStem.mp4'));
        destination = File(path.join(target.path, '$actualStem.danmaku.json'));
        if (!await output.exists() &&
            !await File('${output.path}.tmp').exists() &&
            !await destination.exists() &&
            (reserveStem?.call(actualStem) ?? true)) {
          break;
        }
        actualStem = '${stem}_${suffix++}';
      }
      await output.create(exclusive: true);
      created.add(output);
      await temporary.rename(output.path);
      ownsTemporary = false;
      for (final cacheName in {
        if (oldStem.isNotEmpty) '$oldStem.danmaku.json',
        'danmaku.json',
      }) {
        final cache = File(path.join(source.path, cacheName));
        if (await cache.exists()) {
          await destination.create(exclusive: true);
          created.add(destination);
          await cache.copy(destination.path);
          break;
        }
      }
      if (job.cancelled) throw DownloadRemuxCancelled();
      episode.localM3u8Path = output.path;
      episode.downloadDirectory = target.path;
      episode.downloadFileStem = actualStem;
      episode.totalBytes = bytes;
      episode.progressPercent = 1;
      episode.status = DownloadStatus.completed;
      episode.errorMessage = '';
      persistAttempted = true;
      await persist(episode);
      if (job.cancelled) throw DownloadRemuxCancelled();
      job._committed = true;
    } catch (error) {
      episode.localM3u8Path = oldPath;
      episode.downloadDirectory = oldDirectory;
      episode.downloadFileStem = oldStem;
      episode.totalBytes = oldBytes;
      episode.progressPercent = oldProgress;
      if (ownsTemporary && await temporary.exists()) await temporary.delete();
      // A failed flush can leave either path on disk. Delete only after restoring HLS.
      if (persistAttempted) {
        if (error is! DownloadRemuxCancelled || !job.cancelled) rethrow;
        episode.progressPercent = 1;
        episode.errorMessage = DownloadRemuxCancelled.message;
        await persist(episode);
      }
      for (final file in created) {
        if (await file.exists()) await file.delete();
      }
      if (persistAttempted) throw DownloadRemuxCancelled(restored: true);
      rethrow;
    }
    // Cleanup is best-effort after durable commit, never a reason to roll back MP4.
    try {
      await for (final entity in source.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = path.basename(entity.path);
        if (entity.path == input.path ||
            RegExp(r'^seg_\d+\.ts(?:\.tmp)?$').hasMatch(name) ||
            RegExp(r'^key_\d+\.key$').hasMatch(name) ||
            name == 'danmaku.json' ||
            (oldStem.isNotEmpty && name == '$oldStem.danmaku.json')) {
          await entity.delete();
        }
      }
      await source.delete();
    } on FileSystemException {
      // A remaining unrelated file or failed cleanup must not invalidate playback.
    }
  }
}
