import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/utils/file_system.dart';
import 'package:path/path.dart' as path;

/// iOS can move an app's data container on update. Download files move with it,
/// but the absolute paths stored in Hive still point to the old container.
/// iOS has no custom download directory, so restore all started episodes under
/// the current default directory before any playback, resume or deletion.
Future<void> rebaseIosDownloadPaths(
  Box<DownloadRecord> downloads, {
  Future<String> Function() downloadDirectory = getDefaultDownloadDirectory,
}) async {
  try {
    await _rebaseDownloadPaths(downloads, await downloadDirectory());
  } catch (error, stackTrace) {
    // Existing boxes remain usable even if migration cannot be persisted (for
    // example on a full disk). Retry from the saved records on the next launch.
    KazumiLogger().e(
      'DownloadStorage: iOS download path migration failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

Future<void> _rebaseDownloadPaths(
  Box<DownloadRecord> downloads,
  String downloadBase,
) async {
  var changed = false;
  for (final key in downloads.keys.toList()) {
    final record = downloads.get(key);
    if (record == null) continue;

    var recordChanged = false;
    for (final entry in record.episodes.entries) {
      final episode = entry.value;
      if (episode.downloadDirectory.isEmpty && episode.localM3u8Path.isEmpty) {
        continue;
      }

      final recordedDirectory = episode.downloadDirectory.isNotEmpty
          ? episode.downloadDirectory
          : path.dirname(episode.localM3u8Path);
      final parts = path.split(path.normalize(recordedDirectory));
      final rootIndex = parts.indexOf('downloads');
      // Only the container prefix changes; retain persisted names and slots.
      final relativeParts = rootIndex >= 0 && rootIndex + 1 < parts.length
          ? parts.sublist(rootIndex + 1)
          : episode.downloadFileStem.isEmpty
          ? ['${record.bangumiId}_${record.pluginName}', '${entry.key}']
          : path.extension(episode.localM3u8Path).toLowerCase() == '.m3u8'
          ? parts.sublist(parts.length > 1 ? parts.length - 2 : 0)
          : [path.basename(recordedDirectory)];
      final directory = path.joinAll([downloadBase, ...relativeParts]);
      final videoPath = episode.localM3u8Path.isEmpty
          ? ''
          : path.join(directory, path.basename(episode.localM3u8Path));
      if (episode.downloadDirectory == directory &&
          episode.localM3u8Path == videoPath) {
        continue;
      }

      episode.downloadDirectory = directory;
      episode.localM3u8Path = videoPath;
      recordChanged = true;
    }

    if (recordChanged) {
      await downloads.put(key, record);
      changed = true;
    }
  }
  if (changed) await downloads.flush();
}
