import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:scrollview_observer/scrollview_observer.dart';

import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/video/video_controller.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/utils/episode_url.dart';

class DownloadEpisodeSheet extends StatefulWidget {
  final int road;
  final VideoPageController? videoPageController;
  final BangumiItem? bangumiItem;
  final Plugin? plugin;
  final List<Road>? roads;
  final DownloadController? controller;

  const DownloadEpisodeSheet({
    super.key,
    required this.road,
    this.videoPageController,
    this.bangumiItem,
    this.plugin,
    this.roads,
    this.controller,
  }) : assert(
         videoPageController != null ||
             (bangumiItem != null &&
                 plugin != null &&
                 roads != null &&
                 controller != null),
       );

  @override
  State<DownloadEpisodeSheet> createState() => _DownloadEpisodeSheetState();
}

class _DownloadEpisodeSheetState extends State<DownloadEpisodeSheet> {
  VideoPageController? get videoPageController => widget.videoPageController;
  BangumiItem get bangumiItem =>
      widget.bangumiItem ?? widget.videoPageController!.bangumiItem;
  Plugin get plugin =>
      widget.plugin ?? widget.videoPageController!.currentPlugin;
  List<Road> get roads => widget.roads ?? widget.videoPageController!.roadList;
  DownloadController get downloadController =>
      widget.controller ?? inject<DownloadController>();
  final GridObserverController _observerController = GridObserverController();

  final Set<int> _selectedEpisodes = {};
  bool _didJumpToPlayingEpisode = false;
  bool _submitting = false;
  String? _error;
  late int _road;

  @override
  void initState() {
    super.initState();
    _road = roads.isEmpty ? 0 : widget.road.clamp(0, roads.length - 1);
  }

  Road? get currentRoadData {
    if (roads.isEmpty || _road < 0 || _road >= roads.length) return null;
    final selectedRoad = roads[_road];
    if (selectedRoad.data.length != selectedRoad.identifier.length ||
        selectedRoad.data.any((url) => url.trim().isEmpty)) {
      return null;
    }
    return selectedRoad;
  }

  int get episodeCount => currentRoadData?.data.length ?? 0;

  Set<String> _collectExistingUrls() {
    final record = downloadController.getRecord(bangumiItem.id, plugin.name);
    return {
      for (final episode in record?.episodes.values ?? <DownloadEpisode>[])
        if (episode.episodePageUrl.isNotEmpty)
          episodeUrlKey(episode.episodePageUrl),
    };
  }

  @override
  Widget build(BuildContext context) {
    final existingUrls = _collectExistingUrls();
    final road = currentRoadData;
    final selectableEpisodes = <int>[];
    final claimedUrls = <String>{...existingUrls};
    if (road != null) {
      for (var index = 0; index < road.data.length; index++) {
        if (claimedUrls.add(episodeUrlKey(road.data[index]))) {
          selectableEpisodes.add(index + 1);
        }
      }
    }
    final existingCount = road == null
        ? 0
        : road.data
              .where((url) => existingUrls.contains(episodeUrlKey(url)))
              .length;
    final selectedEpisodes = _selectedEpisodes.intersection(
      selectableEpisodes.toSet(),
    );
    final allSelected =
        selectableEpisodes.isNotEmpty &&
        selectableEpisodes.every(selectedEpisodes.contains);

    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final minSize = (240 * math.max(1.0, textScale) / constraints.maxHeight)
            .clamp(0.3, 1.0);
        final initialSize = math.max(
          MediaQuery.sizeOf(context).height < 600 ? 0.9 : 0.6,
          minSize,
        );
        return DraggableScrollableSheet(
          initialChildSize: initialSize,
          minChildSize: initialSize,
          maxChildSize: math.max(0.9, minSize),
          shouldCloseOnMinExtent: false,
          expand: false,
          builder: (context, scrollController) {
            _observerController.controller = scrollController;
            if (!_didJumpToPlayingEpisode && videoPageController != null) {
              _didJumpToPlayingEpisode = true;
              WidgetsBinding.instance.addPostFrameCallback((_) async {
                await Future<void>.delayed(Duration.zero);
                final playbackEpisode = videoPageController?.playbackEpisode;
                if (!mounted ||
                    playbackEpisode == null ||
                    playbackEpisode.road != _road ||
                    episodeCount == 0 ||
                    !scrollController.hasClients)
                  return;
                await _observerController.jumpTo(
                  index: (playbackEpisode.episode - 1).clamp(
                    0,
                    episodeCount - 1,
                  ),
                  isFixedHeight: true,
                );
              });
            }
            return Column(
              children: [
                MaterialBottomSheetHeader(
                  title: '下载选集',
                  description:
                      '${plugin.name} · 共 $episodeCount 集' +
                      (existingCount > 0 ? ' · 已有任务 $existingCount 集' : ''),
                  onClose: _submitting
                      ? null
                      : () => Navigator.of(context).pop(),
                ),
                if (roads.length > 1)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                    child: DropdownButtonFormField<int>(
                      initialValue: _road,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: '下载线路'),
                      items: [
                        for (var i = 0; i < roads.length; i++)
                          DropdownMenuItem(
                            value: i,
                            child: Text(
                              roads[i].name.isEmpty
                                  ? '线路 ${i + 1}'
                                  : roads[i].name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: _submitting
                          ? null
                          : (value) {
                              if (value == null) return;
                              setState(() {
                                _road = value;
                                _selectedEpisodes.clear();
                              });
                            },
                    ),
                  ),
                if (episodeCount == 0)
                  const Expanded(child: Center(child: Text('该来源没有可用集数')))
                else
                  Expanded(
                    child: GridViewObserver(
                      controller: _observerController,
                      child: GridView.builder(
                        controller: scrollController,
                        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 160,
                              crossAxisSpacing: 8,
                              mainAxisSpacing: 8,
                              mainAxisExtent: 56,
                            ),
                        itemCount: episodeCount,
                        itemBuilder: (context, index) {
                          final number = index + 1;
                          final isExisting = !selectableEpisodes.contains(
                            number,
                          );
                          return _EpisodeTile(
                            identifier: road!.identifier[index],
                            isDownloaded: isExisting,
                            isSelected: _selectedEpisodes.contains(number),
                            onTap: isExisting || _submitting
                                ? null
                                : () => setState(() {
                                    if (!_selectedEpisodes.add(number)) {
                                      _selectedEpisodes.remove(number);
                                    }
                                  }),
                          );
                        },
                      ),
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                  child: SafeArea(
                    top: false,
                    child: Row(
                      children: [
                        TextButton(
                          onPressed: selectableEpisodes.isEmpty || _submitting
                              ? null
                              : () => setState(() {
                                  _selectedEpisodes.clear();
                                  if (!allSelected)
                                    _selectedEpisodes.addAll(
                                      selectableEpisodes,
                                    );
                                }),
                          child: Text(allSelected ? '取消全选' : '全选'),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _selectedEpisodes.isEmpty || _submitting
                                ? null
                                : _startBatchDownload,
                            icon: _submitting
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.download_rounded),
                            label: Text(
                              _submitting
                                  ? '正在添加…'
                                  : _selectedEpisodes.isEmpty
                                  ? '选择集数'
                                  : '下载 ${_selectedEpisodes.length} 集',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _startBatchDownload() async {
    if (_selectedEpisodes.isEmpty || _submitting) return;
    final road = currentRoadData;
    if (road == null) return;
    final selected = _selectedEpisodes.toList()..sort();
    final reservedUrls = _collectExistingUrls();
    final selectedRoad = _road;
    setState(() {
      _submitting = true;
      _error = null;
    });
    var added = 0;
    try {
      for (final episodeNumber in selected) {
        if (!mounted) return;
        final url = road.data[episodeNumber - 1];
        if (!reservedUrls.add(episodeUrlKey(url))) {
          _selectedEpisodes.remove(episodeNumber);
          continue;
        }
        await downloadController.startDownload(
          bangumiId: bangumiItem.id,
          bangumiName: bangumiItem.nameCn.isNotEmpty
              ? bangumiItem.nameCn
              : bangumiItem.name,
          bangumiCover: bangumiItem.images['large'] ?? '',
          pluginName: plugin.name,
          episodeNumber: episodeNumber,
          episodeName: road.identifier[episodeNumber - 1],
          road: selectedRoad,
          episodePageUrl: url,
          playVariables: road.episodeVariables.length == road.data.length
              ? road.episodeVariables[episodeNumber - 1]
              : const <String, Object?>{},
        );
        _selectedEpisodes.remove(episodeNumber);
        added++;
      }
      if (!mounted) return;
      setState(() => _submitting = false);
      if (ModalRoute.of(context)?.isCurrent == true)
        Navigator.of(context).pop();
      KazumiDialog.showToast(message: '已添加 $added 集到下载队列，可在下载管理中查看');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '已添加 $added 集，其余添加失败，请重试：$error';
      });
    }
  }
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.identifier,
    required this.isDownloaded,
    required this.isSelected,
    this.onTap,
  });

  final String identifier;
  final bool isDownloaded;
  final bool isSelected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final backgroundColor = isDownloaded
        ? colorScheme.surfaceContainerLow
        : isSelected
        ? colorScheme.secondaryContainer
        : colorScheme.surfaceContainerLow;
    final foregroundColor = isDownloaded
        ? colorScheme.outline
        : isSelected
        ? colorScheme.onSecondaryContainer
        : colorScheme.onSurface;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOutCubic,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(isSelected ? 28 : 16),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(isSelected ? 28 : 16),
          onTap: onTap,
          child: Stack(
            children: [
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    identifier,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyMedium?.copyWith(color: foregroundColor),
                  ),
                ),
              ),
              if (isDownloaded)
                Positioned(
                  top: 4,
                  right: 4,
                  child: Icon(
                    Icons.download_done_rounded,
                    size: 14,
                    color: colorScheme.outline,
                  ),
                )
              else
                Positioned(
                  top: 8,
                  right: 8,
                  child: AnimatedScale(
                    scale: isSelected ? 1 : 0,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeInOutCubic,
                    child: Icon(
                      Icons.check_circle_rounded,
                      size: 14,
                      color: colorScheme.onSecondaryContainer,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
