import 'dart:io';

import 'package:flutter/material.dart';

import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/services/download/download_directory_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/file_system.dart';

class DownloadSettingsPage extends StatefulWidget {
  const DownloadSettingsPage({super.key});

  @override
  State<DownloadSettingsPage> createState() => _DownloadSettingsPageState();
}

class _DownloadSettingsPageState extends State<DownloadSettingsPage> {
  final _directoryService = DownloadDirectoryService();
  final _parallelEpisodes = ValueNotifier<double>(1);
  final _parallelSegments = ValueNotifier<double>(1);
  late bool downloadDanmaku;
  String downloadDirectory = '';
  String defaultDownloadDirectory = '';
  bool isSelectingDirectory = false;

  @override
  void initState() {
    super.initState();
    _parallelEpisodes.value =
        GStorage.getSetting(SettingsKeys.downloadParallelEpisodes).toDouble();
    _parallelSegments.value =
        GStorage.getSetting(SettingsKeys.downloadParallelSegments).toDouble();
    downloadDanmaku = GStorage.getSetting(SettingsKeys.downloadDanmaku);
    downloadDirectory = _directoryService.customDirectory;
    _loadDefaultDownloadDirectory();
  }

  @override
  void dispose() {
    _parallelEpisodes.dispose();
    _parallelSegments.dispose();
    super.dispose();
  }

  bool get _hasCustomDirectory => downloadDirectory.isNotEmpty;

  String get _effectiveDownloadDirectory =>
      _hasCustomDirectory ? downloadDirectory : defaultDownloadDirectory;

  Future<void> _loadDefaultDownloadDirectory() async {
    final directory = await getDefaultDownloadDirectory();
    if (!mounted) return;
    setState(() {
      defaultDownloadDirectory = directory;
    });
  }

  Future<void> _selectDownloadDirectory() async {
    if (isSelectingDirectory) return;

    setState(() => isSelectingDirectory = true);
    try {
      final selectedPath = await _directoryService.selectDirectory();
      if (selectedPath == null) return;
      if (mounted) {
        setState(() => downloadDirectory = selectedPath);
      }
      KazumiDialog.showToast(message: '下载位置已更新，仅对新下载生效');
    } on DownloadDirectoryException catch (e) {
      KazumiDialog.showToast(message: e.message);
    } on FileSystemException catch (e) {
      KazumiDialog.showToast(message: '无法写入该目录: ${e.message}');
    } catch (e) {
      KazumiDialog.showToast(message: '选择下载位置失败: $e');
    } finally {
      if (mounted) {
        setState(() => isSelectingDirectory = false);
      }
    }
  }

  Future<void> _resetDownloadDirectory() async {
    await _directoryService.resetDirectory();
    if (mounted) {
      setState(() => downloadDirectory = '');
    }
    KazumiDialog.showToast(message: '已恢复默认下载位置，仅对新下载生效');
  }

  Future<void> _editParallelSegments() async {
    final formKey = GlobalKey<FormState>();
    var input = _parallelSegments.value.round().toString();
    final result = await KazumiDialog.show<int>(
      context: context,
      builder: (dialogContext) {
        void submit() {
          if (formKey.currentState!.validate()) {
            Navigator.of(dialogContext).pop(int.parse(input.trim()));
          }
        }

        return AlertDialog(
          title: const Text('分片并发数'),
          content: Form(
            key: formKey,
            child: TextFormField(
              initialValue: input,
              autofocus: true,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(labelText: '并发数（1–128）'),
              onChanged: (value) => input = value,
              validator: (value) {
                final count = int.tryParse(value?.trim() ?? '');
                return count == null || count < 1 || count > 128
                    ? '请输入 1–128 的整数'
                    : null;
              },
              onFieldSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            TextButton(onPressed: submit, child: const Text('确定')),
          ],
        );
      },
    );
    if (!mounted || result == null) return;
    _parallelSegments.value = result.toDouble();
    await GStorage.putSetting(SettingsKeys.downloadParallelSegments, result);
  }

  @override
  Widget build(BuildContext context) {
    return SettingsListPage(title: '下载', sections: [
      SettingsSection(
        tiles: [
          ValueListenableBuilder<double>(
            valueListenable: _parallelEpisodes,
            builder: (context, value, _) => SettingsSliderTile(
              title: const Text('同时下载集数'),
              description: const Text('并行下载的剧集数量'),
              value: value,
              min: 1,
              max: 10,
              divisions: 9,
              smoothSteps: true,
              valueLabel: '${value.round()} 集',
              valueLabelWidthReference: '10 集',
              onChanged: (value) => _parallelEpisodes.value = value,
              onChangeEnd: (value) => GStorage.putSetting(
                SettingsKeys.downloadParallelEpisodes,
                value.round(),
              ),
            ),
          ),
          ValueListenableBuilder<double>(
            valueListenable: _parallelSegments,
            builder: (context, value, _) => SettingsSliderTile(
              title: const Text('分片并发数'),
              description: const Text('每集同时下载的分片数量，点击数值可输入至 128'),
              value: value.clamp(1, 16).toDouble(),
              min: 1,
              max: 16,
              divisions: 15,
              smoothSteps: true,
              valueLabel: '${value.round()} 个',
              valueLabelWidthReference: '128 个',
              onValueLabelTap: _editParallelSegments,
              onChanged: (value) => _parallelSegments.value = value,
              onChangeEnd: (value) => GStorage.putSetting(
                SettingsKeys.downloadParallelSegments,
                value.round(),
              ),
            ),
          ),
        ],
        bottomInfo: const Text('并发过高可能被服务器限制，修改后对新下载生效'),
      ),
      SettingsSection(
        title: const Text('保存'),
        tiles: [
          SettingsTile(
            title: const Text('下载位置'),
            description: Text(
              _effectiveDownloadDirectory.isEmpty
                  ? '正在读取默认位置…'
                  : _effectiveDownloadDirectory,
            ),
            trailing: isSelectingDirectory
                ? const LoadingIndicator(size: 24)
                : _hasCustomDirectory
                    ? IconButton(
                        tooltip: '恢复默认',
                        icon: const Icon(Icons.restore_rounded),
                        onPressed: _resetDownloadDirectory,
                      )
                    : const Icon(Icons.chevron_right_rounded),
            onPressed: (_) => _selectDownloadDirectory(),
          ),
          SettingsTile.switchTile(
            onToggle: (value) {
              setState(() => downloadDanmaku = value ?? !downloadDanmaku);
              GStorage.putSetting(
                  SettingsKeys.downloadDanmaku, downloadDanmaku);
            },
            title: const Text('同时缓存弹幕'),
            initialValue: downloadDanmaku,
          ),
        ],
      ),
    ]);
  }
}
