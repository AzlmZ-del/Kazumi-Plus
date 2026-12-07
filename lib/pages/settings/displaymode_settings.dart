import 'package:flutter/material.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';

import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/services/storage/storage.dart';

class SetDisplayMode extends StatefulWidget {
  const SetDisplayMode({super.key});

  @override
  State<SetDisplayMode> createState() => _SetDisplayModeState();
}

class _SetDisplayModeState extends State<SetDisplayMode> {
  List<DisplayMode> modes = <DisplayMode>[];
  DisplayMode? active;
  DisplayMode? preferred;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({DisplayMode? selectedMode}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final available = selectedMode == null
          ? await FlutterDisplayMode.supported
          : modes;
      if (!mounted) return;
      final saved = GStorage.getSetting(SettingsKeys.displayMode);
      final selected =
          selectedMode ??
          available.firstWhere(
            (mode) => mode.toString() == saved,
            orElse: () => DisplayMode.auto,
          );
      // Read back only after applying the mode, so stale reads cannot overwrite it.
      await FlutterDisplayMode.setPreferredMode(selected);
      if (!mounted) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      final nextPreferred = await FlutterDisplayMode.preferred;
      if (!mounted) return;
      final nextActive = await FlutterDisplayMode.active;
      if (!mounted) return;
      await GStorage.putSetting(
        SettingsKeys.displayMode,
        nextPreferred.toString(),
      );
      if (!mounted) return;
      modes = available;
      preferred = nextPreferred;
      active = nextActive;
    } catch (_) {
      if (mounted) _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsDetailScaffold(
      title: const Text('屏幕帧率设置'),
      body: _loading
          ? const LoadingIndicator()
          : _failed
          ? GeneralErrorWidget(
              title: '无法加载屏幕帧率设置',
              errMsg: '请重试，或返回后重新打开此页面。',
              onRetry: () => _load(),
            )
          : SettingsList(
              sections: [
                SettingsRadioSection<DisplayMode>(
                  title: const Text('没有生效? 重启app试试'),
                  groupValue: preferred,
                  onChanged: (DisplayMode? newMode) {
                    if (newMode != null) _load(selectedMode: newMode);
                  },
                  tiles: modes
                      .map(
                        (e) => SettingsTile<DisplayMode>.radioTile(
                          radioValue: e,
                          title: e == DisplayMode.auto
                              ? const Text('自动')
                              : Text('$e${e == active ? "  [系统]" : ""}'),
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
    );
  }
}
