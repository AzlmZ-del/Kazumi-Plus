import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/plugins/plugins.dart';

/// Route arguments for '/video/'. Entry points hand playback context over
/// through the route instead of pre-filling a shared controller, which lets
/// [VideoPageController] live and die with the route.
sealed class VideoPlaybackArgs {
  const VideoPlaybackArgs({required this.bangumiItem});

  final BangumiItem bangumiItem;
}

class OnlineVideoPlaybackArgs extends VideoPlaybackArgs {
  const OnlineVideoPlaybackArgs({
    required super.bangumiItem,
    required this.plugin,
    required this.title,
    required this.src,
    required this.roads,
    this.initialEpisode = 1,
    this.initialRoad = 0,
    this.pinInitialEpisode = false,
  });

  final Plugin plugin;
  final String title;
  final String src;
  final List<Road> roads;

  /// One-based episode number for jumping directly to an episode during rule test playback.
  final int initialEpisode;

  /// Zero-based road index.
  final int initialRoad;

  /// When true, [initialEpisode]/[initialRoad] are explicit and must not be overridden by watch history.
  /// Regular entry points use the defaults and continue to resume from watch history.
  final bool pinInitialEpisode;
}

class OfflineVideoPlaybackArgs extends VideoPlaybackArgs {
  const OfflineVideoPlaybackArgs({
    required super.bangumiItem,
    required this.pluginName,
    required this.episodeNumber,
    this.taskNumber,
    required this.road,
    required this.downloadedEpisodes,
  });

  final String pluginName;
  final int episodeNumber;
  final int? taskNumber;
  final int road;
  final List<DownloadEpisode> downloadedEpisodes;
}
