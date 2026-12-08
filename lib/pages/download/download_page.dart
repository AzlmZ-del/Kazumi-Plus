import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/download/download_episode_sheet.dart';
import 'package:kazumi/pages/download/download_widgets.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart'
    show RuleCancelToken;
import 'package:kazumi/utils/format.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';

class _DownloadSearchResultsSheet extends StatelessWidget {
  const _DownloadSearchResultsSheet({
    required this.sourceName,
    required this.results,
    required this.onSelect,
  });

  final String sourceName;
  final List<SearchItem> results;
  final ValueChanged<SearchItem> onSelect;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          MaterialBottomSheetHeader(
            title: '选择番剧',
            description: '来源：$sourceName · ${results.length} 个结果',
            onClose: () => Navigator.of(context).pop(),
          ),
          Expanded(
            child: ListView.separated(
              itemCount: results.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final result = results[index];
                return ListTile(
                  title: Text(
                    result.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => onSelect(result),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class DownloadPage extends StatefulWidget {
  const DownloadPage({
    super.key,
    required this.controller,
    this.pluginsController,
  });

  final DownloadController controller;
  final PluginsController? pluginsController;

  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage> with KazumiDialogOwner {
  DownloadController get downloadController => widget.controller;

  // Keep expansion state across controller snapshot replacements.
  final Map<String, bool> _expanded = {};

  @override
  void initState() {
    super.initState();
    downloadController.refreshRecords();
  }

  bool _isExpanded(String recordKey, DownloadRecord record) {
    return _expanded.putIfAbsent(
      recordKey,
      () => record.episodes.values.any(
        (e) => e.status != DownloadStatus.completed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: SysAppBar(
        title: Text(
          '下载管理',
          style: Theme.of(
            context,
          ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
      ),
      body: Observer(
        builder: (context) {
          final recordKeys = downloadController.recordKeys.toList();
          _expanded.removeWhere((key, _) => !recordKeys.contains(key));
          if (recordKeys.isEmpty) {
            return const GeneralEmptyState(
              icon: Icons.download_rounded,
              title: '还没有下载记录',
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: recordKeys.length,
            itemBuilder: (context, index) {
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1000),
                  child: _buildRecordCard(recordKeys[index]),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildRecordCard(String recordKey) {
    return Observer(
      builder: (context) {
        final record = downloadController.getRecordSnapshot(recordKey);
        if (record == null) {
          return const SizedBox.shrink();
        }

        var totalSpeed = 0.0;
        for (final e in record.episodes.values) {
          if (e.status == DownloadStatus.downloading) {
            totalSpeed += downloadController.getSpeed(
              record.bangumiId,
              record.pluginName,
              e.taskNumber,
            );
          }
        }
        final expanded = _isExpanded(recordKey, record);

        return DownloadRecordCard(
          record: record,
          expanded: expanded,
          onToggle: () {
            setState(() => _expanded[recordKey] = !expanded);
          },
          onResumeAll: () {
            downloadController.resumeAllDownloads(
              record.bangumiId,
              record.pluginName,
            );
            KazumiDialog.showToast(message: '已开始恢复下载');
          },
          onDeleteAll: () => _confirmDeleteRecord(record),
          onAddEpisodes: () => _openAddEpisodes(record),
          onOpenDetails: () => _openBangumiDetails(record),
          onOpenPlugin: () => _openPluginEditor(record.pluginName),
          totalSpeed: totalSpeed,
          episodeTileBuilder: () {
            final episodes = record.episodes.values.toList()
              ..sort((a, b) => a.episodeNumber.compareTo(b.episodeNumber));
            return episodes.map((ep) => _buildEpisodeTile(record, ep)).toList();
          },
        );
      },
    );
  }

  /// Both pushes stack on this page, so the system back gesture returns here.
  void _openBangumiDetails(DownloadRecord record) {
    context.pushNamed(
      '/info/',
      arguments: BangumiItem(
        id: record.bangumiId,
        type: 2,
        name: record.bangumiName,
        nameCn: record.bangumiName,
        summary: '',
        airDate: '',
        airWeekday: 0,
        rank: 0,
        images: {'large': record.bangumiCover},
        tags: [],
        alias: [],
        ratingScore: 0.0,
        votes: 0,
        votesCount: [],
        info: '',
      ),
    );
  }

  void _openPluginEditor(String pluginName) {
    final pluginsController =
        widget.pluginsController ?? inject<PluginsController>();
    final plugin = pluginsController.pluginList
        .where((plugin) => plugin.name == pluginName)
        .firstOrNull;
    if (plugin == null) {
      KazumiDialog.showToast(message: '来源「$pluginName」当前不可用，请检查规则');
      return;
    }
    context.pushNamed('/settings/plugin/editor', arguments: plugin);
  }

  /// Returns the only candidate, or the one whose title matches the record, so
  /// the episode picker opens without a redundant "choose the bangumi" step.
  static SearchItem? _autoSelectSearchResult(
    List<SearchItem> results,
    String bangumiName,
  ) {
    if (results.length == 1) return results.first;
    final target = bangumiName.trim();
    if (target.isEmpty) return null;
    final matches = results
        .where((item) => item.name.trim() == target)
        .toList();
    return matches.length == 1 ? matches.first : null;
  }

  Future<void> _openAddEpisodes(DownloadRecord record) async {
    if (dialogs.isRunning) return;
    final source = (widget.pluginsController ?? inject<PluginsController>())
        .pluginList
        .where((plugin) => plugin.name == record.pluginName)
        .firstOrNull;
    if (source == null) {
      KazumiDialog.showToast(message: '来源「${record.pluginName}」当前不可用，请检查规则');
      return;
    }
    await dialogs.run(
      (task) async {
        final searchToken = RuleCancelToken();
        final response = await task.loading(
          message: '正在检索「${record.bangumiName}」',
          onCancel: searchToken.cancel,
          action: () => source.queryBangumi(
            record.bangumiName.trim(),
            shouldRethrow: true,
            cancelToken: searchToken,
          ),
        );
        final seen = <String>{};
        final results = response.data
            .where((item) => item.src.trim().isNotEmpty && seen.add(item.src))
            .toList();
        if (results.isEmpty) throw StateError('该来源没有找到番剧，请检查番剧名称或来源');
        final selected =
            _autoSelectSearchResult(results, record.bangumiName) ??
            await task.showSheet<SearchItem>(
              maxHeightFactor: 0.8,
              builder: (context) => _DownloadSearchResultsSheet(
                sourceName: source.name,
                results: results,
                onSelect: (item) => Navigator.of(context).pop(item),
              ),
            );
        final chapterToken = RuleCancelToken();
        final roads = await task.loading(
          message: '正在读取下载集数',
          onCancel: chapterToken.cancel,
          action: () =>
              source.queryChapterRoads(selected.src, cancelToken: chapterToken),
        );
        final firstRoad = roads.indexWhere(
          (road) =>
              road.data.isNotEmpty &&
              road.data.length == road.identifier.length &&
              road.data.every((url) => url.trim().isNotEmpty),
        );
        if (firstRoad < 0) throw StateError('该来源没有可下载的集数');
        task.withContext((context) {
          showAdaptiveBottomSheet<void>(
            context: context,
            maxHeightFactor: 0.95,
            enableDrag: false,
            showDragHandle: true,
            builder: (_) => DownloadEpisodeSheet(
              road: firstRoad,
              bangumiItem: BangumiItem(
                id: record.bangumiId,
                type: 2,
                name: record.bangumiName,
                nameCn: record.bangumiName,
                summary: '',
                airDate: '',
                airWeekday: 0,
                rank: 0,
                images: {'large': record.bangumiCover},
                tags: [],
                alias: [],
                ratingScore: 0,
                votes: 0,
                votesCount: [],
                info: '',
              ),
              plugin: source,
              roads: roads,
              controller: downloadController,
            ),
          );
        });
      },
      onError: (error, stackTrace) {
        KazumiLogger().w(
          'DownloadPage: cannot add episodes from source',
          error: error,
        );
        final message = error is CaptchaRequiredException
            ? '来源需要网站验证，请先到番剧详情的来源列表完成验证后重试'
            : error is StateError
            ? error.message.toString()
            : '读取来源失败，请稍后重试';
        KazumiDialog.showToast(message: message);
      },
    );
  }

  Widget _buildEpisodeTile(DownloadRecord record, DownloadEpisode episode) {
    return DownloadEpisodeTile(
      episode: episode,
      statusText: _getStatusText(record, episode),
      detailText: _getDetailText(record, episode),
      actions: _getActionButtons(record, episode),
      onPlay: episode.status == DownloadStatus.completed
          ? () => _playEpisode(record, episode)
          : null,
    );
  }

  /// Second line of the episode row, kept short so a narrow screen stays tidy.
  String? _getDetailText(DownloadRecord record, DownloadEpisode episode) {
    switch (episode.status) {
      case DownloadStatus.downloading:
        final parts = <String>[
          '${episode.downloadedSegments}/${episode.totalSegments} 分片',
          if (episode.totalBytes > 0) '${formatBytes(episode.totalBytes)} 已下载',
        ];
        final speed = downloadController.getSpeed(
          record.bangumiId,
          record.pluginName,
          episode.taskNumber,
        );
        if (speed > 0) parts.add(formatSpeed(speed));
        return parts.join(' · ');
      case DownloadStatus.converting:
        final segments = downloadController.getRemuxSegments(
          record.bangumiId,
          record.pluginName,
          episode.taskNumber,
        );
        if (segments == null) return null;
        if (segments.$1 >= segments.$2) return '转换完毕，正在删除分片';
        return '分片 · ${segments.$1}/${segments.$2}';
      default:
        return null;
    }
  }

  String _getStatusText(DownloadRecord record, DownloadEpisode episode) {
    switch (episode.status) {
      case DownloadStatus.completed:
        return episode.errorMessage.isNotEmpty
            ? '已下载 · ${episode.errorMessage}'
            : '已完成 · ${formatBytes(episode.totalBytes)}';
      case DownloadStatus.converting:
        return '${(episode.progressPercent * 100).toStringAsFixed(0)}% · 转换 MP4（保留弹幕）';
      case DownloadStatus.downloading:
        return '${(episode.progressPercent * 100).toStringAsFixed(0)}%';
      case DownloadStatus.failed:
        return episode.errorMessage.isNotEmpty ? episode.errorMessage : '下载失败';
      case DownloadStatus.paused:
        return '已暂停 · ${(episode.progressPercent * 100).toStringAsFixed(0)}%';
      case DownloadStatus.pending:
        return '排队中';
      case DownloadStatus.resolving:
        return '正在解析视频源';
      default:
        return '';
    }
  }

  List<Widget> _getActionButtons(
    DownloadRecord record,
    DownloadEpisode episode,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final buttons = <Widget>[];

    IconButton action(
      IconData icon,
      String tooltip,
      VoidCallback onPressed, {
      Color? color,
      bool emphasized = false,
    }) => IconButton(
      icon: Icon(icon, size: 19, color: color),
      onPressed: onPressed,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        backgroundColor: emphasized
            ? colorScheme.primaryContainer.withValues(alpha: 0.65)
            : null,
        foregroundColor: emphasized
            ? colorScheme.primary
            : colorScheme.onSurfaceVariant,
        highlightColor: colorScheme.surfaceContainerHighest,
      ),
    );

    switch (episode.status) {
      case DownloadStatus.completed:
        buttons.add(
          action(
            Icons.play_arrow_rounded,
            '播放',
            () => _playEpisode(record, episode),
            emphasized: true,
          ),
        );
        break;
      case DownloadStatus.downloading:
        buttons.add(
          action(
            Icons.pause_rounded,
            '暂停',
            () => downloadController.pauseDownload(
              record.bangumiId,
              record.pluginName,
              episode.taskNumber,
            ),
          ),
        );
        break;
      case DownloadStatus.paused:
        buttons.add(
          action(
            Icons.play_arrow_rounded,
            '继续',
            () => downloadController.retryDownload(
              bangumiId: record.bangumiId,
              pluginName: record.pluginName,
              episodeNumber: episode.taskNumber,
            ),
            emphasized: true,
          ),
        );
        break;
      case DownloadStatus.failed:
        buttons.add(
          action(
            Icons.refresh_rounded,
            '重试',
            () => downloadController.retryDownload(
              bangumiId: record.bangumiId,
              pluginName: record.pluginName,
              episodeNumber: episode.taskNumber,
            ),
            emphasized: true,
          ),
        );
        break;
      case DownloadStatus.pending:
        buttons.add(
          action(
            Icons.vertical_align_top_rounded,
            '优先下载',
            () {
              downloadController.priorityDownload(
                bangumiId: record.bangumiId,
                pluginName: record.pluginName,
                episodeNumber: episode.taskNumber,
              );
              KazumiDialog.showToast(message: '已插队优先下载');
            },
            emphasized: true,
          ),
        );
        break;
      default:
        break;
    }

    if (episode.status == DownloadStatus.completed &&
        downloadController.supportsMp4Conversion &&
        episode.localM3u8Path.toLowerCase().endsWith('.m3u8')) {
      buttons.add(
        action(
          Icons.video_file_outlined,
          '转为 MP4（保留弹幕）',
          () => _convertEpisode(record, episode),
        ),
      );
    }
    if (episode.status == DownloadStatus.converting) {
      buttons.add(
        action(
          Icons.close_rounded,
          '取消转换，保留原切片',
          () => downloadController.cancelMp4Conversion(
            record.bangumiId,
            record.pluginName,
            episode.taskNumber,
          ),
        ),
      );
    }
    buttons.add(
      action(
        Icons.delete_outline_rounded,
        '删除',
        () => _confirmDeleteEpisode(record, episode),
      ),
    );

    return buttons;
  }

  Future<void> _convertEpisode(
    DownloadRecord record,
    DownloadEpisode episode,
  ) async {
    KazumiDialog.showToast(message: '正在转换为 MP4…');
    try {
      await downloadController.convertToMp4(
        record.bangumiId,
        record.pluginName,
        episode.taskNumber,
      );
      if (!mounted) return;
      final current = downloadController
          .getRecordSnapshot(record.key)
          ?.episodes[episode.taskNumber];
      if (current?.localM3u8Path.toLowerCase().endsWith('.mp4') == true) {
        KazumiDialog.showToast(message: 'MP4 转换完成，弹幕缓存已保留');
      } else {
        KazumiDialog.showToast(
          message: current?.errorMessage.isNotEmpty == true
              ? current!.errorMessage
              : '转换没有启动，请刷新下载列表后重试',
          duration: const Duration(seconds: 5),
        );
      }
    } catch (error) {
      if (!mounted) return;
      KazumiDialog.showToast(
        message: error.toString().replaceFirst(RegExp(r'^Bad state: '), ''),
        duration: const Duration(seconds: 5),
      );
    }
  }

  void _playEpisode(DownloadRecord record, DownloadEpisode episode) {
    final localPath = downloadController.getLocalVideoPath(
      record.bangumiId,
      record.pluginName,
      episode.taskNumber,
    );
    if (localPath == null) {
      KazumiDialog.showToast(message: '本地文件不存在');
      return;
    }

    final bangumiItem = BangumiItem(
      id: record.bangumiId,
      type: 2,
      name: record.bangumiName,
      nameCn: record.bangumiName,
      summary: '',
      airDate: '',
      airWeekday: 0,
      rank: 0,
      images: {'large': record.bangumiCover},
      tags: [],
      alias: [],
      ratingScore: 0.0,
      votes: 0,
      votesCount: [],
      info: '',
    );

    final downloadedEpisodes = downloadController.getCompletedEpisodes(
      record.bangumiId,
      record.pluginName,
    );

    context.pushNamed(
      '/video/',
      arguments: OfflineVideoPlaybackArgs(
        bangumiItem: bangumiItem,
        pluginName: record.pluginName,
        episodeNumber: episode.episodeNumber,
        taskNumber: episode.taskNumber,
        road: episode.road,
        downloadedEpisodes: downloadedEpisodes,
      ),
    );
  }

  void _confirmDeleteEpisode(DownloadRecord record, DownloadEpisode episode) {
    KazumiDialog.show(
      builder: (context) => AlertDialog(
        title: const Text('删除下载'),
        content: Text(
          '确定要删除「${episode.episodeName.isNotEmpty ? episode.episodeName : '第${episode.episodeNumber}集'}」的下载文件吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => KazumiDialog.dismiss(),
            child: Text(
              '取消',
              style: TextStyle(color: Theme.of(context).colorScheme.outline),
            ),
          ),
          TextButton(
            onPressed: () async {
              KazumiDialog.dismiss();
              await _deleteDownload(
                () => downloadController.deleteEpisode(
                  record.bangumiId,
                  record.pluginName,
                  episode.taskNumber,
                ),
              );
            },
            child: Text(
              '删除',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteRecord(DownloadRecord record) {
    KazumiDialog.show(
      builder: (context) => AlertDialog(
        title: const Text('删除全部下载'),
        content: Text('确定要删除「${record.bangumiName}」的所有下载文件吗？'),
        actions: [
          TextButton(
            onPressed: () => KazumiDialog.dismiss(),
            child: Text(
              '取消',
              style: TextStyle(color: Theme.of(context).colorScheme.outline),
            ),
          ),
          TextButton(
            onPressed: () async {
              KazumiDialog.dismiss();
              await _deleteDownload(
                () => downloadController.deleteRecord(
                  record.bangumiId,
                  record.pluginName,
                ),
              );
            },
            child: Text(
              '删除',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteDownload(Future<void> Function() delete) async {
    try {
      await delete();
    } catch (e) {
      KazumiLogger().w('DownloadPage: failed to delete download', error: e);
      if (!mounted) return;
      KazumiDialog.show(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('删除失败'),
          content: const Text('删除下载文件失败，请稍后重试'),
          actions: [
            TextButton(
              onPressed: () => KazumiDialog.dismiss(context: context),
              child: const Text('确定'),
            ),
          ],
        ),
      );
    }
  }
}
