import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/dialog/destructive_confirm_dialog.dart';
import 'package:kazumi/bean/dialog/dialog.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/services/backup/local_backup_items.dart';
import 'package:kazumi/services/backup/local_backup_service.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';

/// The local backup path card on the multi-device sync page: picks and shows the directory.
///
/// The path can be typed in full or filled in by the OS picker behind "Select directory";
/// both end up in the same `LocalBackupService` flow (create dir + trial write + save setting),
/// so a bad path is rejected right at "Save" instead of at backup time.
///
/// Mirrors the sync server card split: this card only settles where to back up;
/// what and when to back up live in the local backup card below.
class LocalBackupDirectoryCard extends StatefulWidget {
  const LocalBackupDirectoryCard({super.key, required this.onDirectoryChanged});

  /// Notifies the parent to rebuild after the directory changes: the local backup card below relies on it for button states.
  final VoidCallback onDirectoryChanged;

  @override
  State<LocalBackupDirectoryCard> createState() =>
      _LocalBackupDirectoryCardState();
}

class _LocalBackupDirectoryCardState extends State<LocalBackupDirectoryCard> {
  /// Height of the input and action buttons, same as `_fieldHeight` on the sync server card.
  static const double _fieldHeight = 48;

  /// Horizontal inset of the action buttons, aligning with the card's `Divider(indent: 16)`
  /// and matching `_buttonInset` on the sync server card.
  static const double _buttonInset = 16;

  final LocalBackupService _service = inject<LocalBackupService>();

  /// Directory input content; typed by hand or filled in by the OS picker.
  final TextEditingController _pathController = TextEditingController();

  /// Input focus; while focused, external changes no longer overwrite the text mid-typing.
  final FocusNode _pathFocus = FocusNode();

  /// Last directory synced with the service, used to detect changes made elsewhere.
  String _syncedDirectory = '';

  /// Expand state; null falls back to `initiallyExpanded` (expanded when no directory is set).
  bool? _expanded;

  /// The native directory picker is in the foreground.
  bool _selecting = false;

  /// Persisting a hand-typed path (create dir + trial write).
  bool _saving = false;

  bool get _busy => _selecting || _saving;

  final ExpansibleController _tileController = ExpansibleController();

  @override
  void initState() {
    super.initState();
    _syncedDirectory = _service.directory;
    _pathController.text = _syncedDirectory;
    // Re-sync on blur: `_scheduleDirectorySync` skips while focused, so external
    // changes (a directory picked in the card below) apply only after the user leaves.
    _pathFocus.addListener(_onFocusChanged);
  }

  void _onFocusChanged() {
    if (_pathFocus.hasFocus) return;
    final current = _service.directory;
    if (current == _syncedDirectory) return;
    _syncedDirectory = current;
    _pathController.text = current;
  }

  @override
  void dispose() {
    _tileController.dispose();
    _pathFocus.removeListener(_onFocusChanged);
    _pathFocus.dispose();
    _pathController.dispose();
    super.dispose();
  }

  /// Defer the controller update to after the frame: notifying `EditableText` during build would setState mid-build.
  void _scheduleDirectorySync() {
    final current = _service.directory;
    if (current == _syncedDirectory) return;
    if (_pathFocus.hasFocus) return;
    // Detect the first directory via "previously empty": `_expanded` stops being null
    // after manual toggling, so relying on it would collapse wrongly on page re-entry.
    final wasEmpty = _syncedDirectory.isEmpty;
    _syncedDirectory = current;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _pathController.text = current;
      if (wasEmpty && current.isNotEmpty) {
        _tileController.collapse();
        setState(() => _expanded = false);
      }
    });
  }

  /// Collapse after a directory is picked: this area is for changing directories, same habit as the sync server card.
  void _collapseAfterSaved() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _tileController.collapse();
      setState(() => _expanded = false);
    });
  }

  Future<void> _select() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _selecting = true);
    try {
      final selected = await _service.selectDirectory();
      if (!mounted) return;
      if (selected == null) return; // User cancelled: not a failure, no toast.
      _pathController.text = selected;
      _syncedDirectory = selected;
      KazumiDialog.showToast(message: '备份目录已更新');
      widget.onDirectoryChanged();
      _collapseAfterSaved();
    } catch (e) {
      KazumiLogger().w('LocalBackup: select directory failed', error: e);
      if (!mounted) return;
      KazumiDialog.showToast(message: '$e');
    } finally {
      if (mounted) setState(() => _selecting = false);
    }
  }

  /// Persists a hand-typed path; differs from [_select] only in the path source.
  ///
  /// An empty input clears the configured backup path, after a confirmation: clearing makes
  /// the backup button run the picker flow again, costlier than a mistaken save.
  Future<void> _save() async {
    if (_busy) return;
    if (_pathController.text.trim().isEmpty) {
      await _clearDirectory();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _saving = true);
    try {
      final saved = await _service.setDirectory(_pathController.text);
      if (!mounted) return;
      _pathController.text = saved;
      _syncedDirectory = saved;
      KazumiDialog.showToast(message: '备份目录已更新');
      widget.onDirectoryChanged();
      _collapseAfterSaved();
    } catch (e) {
      KazumiLogger().w('LocalBackup: save directory failed', error: e);
      if (!mounted) return;
      KazumiDialog.showToast(message: '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Clears only the path, not the master switch: whether to auto back up and where are separate.
  Future<void> _clearDirectory() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    if (_service.directory.isEmpty) {
      _pathController.clear();
      KazumiDialog.showToast(message: '当前没有设置备份目录');
      return;
    }
    final confirmed = await KazumiDialog.show<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.folder_off_rounded),
        title: const Text('清除备份路径？'),
        content: const Text('清除后需要重新选择目录才能备份。已经备份的文件不会被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清除路径'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _saving = true);
    try {
      await _service.resetDirectory();
      if (!mounted) return;
      _pathController.clear();
      _syncedDirectory = '';
      KazumiDialog.showToast(message: '备份路径已清除');
      widget.onDirectoryChanged();
    } catch (e) {
      KazumiLogger().w('LocalBackup: clear directory failed', error: e);
      if (!mounted) return;
      KazumiDialog.showToast(message: '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    _scheduleDirectorySync();
    final colors = Theme.of(context).colorScheme;
    final directory = _service.directory;
    final configured = directory.isNotEmpty;
    final expanded = _expanded ?? !configured;

    return TonalCard(
      child: ExpansionTile(
        controller: _tileController,
        initiallyExpanded: !configured,
        maintainState: true,
        shape: const Border(),
        collapsedShape: const Border(),
        minTileHeight: kSyncCardTileHeight,
        tilePadding: const EdgeInsets.symmetric(horizontal: 20),
        childrenPadding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        leading: Icon(Icons.folder_rounded, color: colors.onSurfaceVariant),
        title: const SyncCardTitle('本地备份路径'),
        subtitle: SyncCardSubtitle(configured ? directory : '尚未选择备份目录'),
        trailing: SyncExpandChevron(expanded: expanded),
        onExpansionChanged: (value) => setState(() => _expanded = value),
        children: [
          Column(
            spacing: 20,
            children: [
              // Same as the sync server card: full-width input, fixed 48 height, M3 outline.
              // The path can be typed directly or filled in via the button below.
              SizedBox(
                height: _fieldHeight,
                child: TextField(
                  controller: _pathController,
                  focusNode: _pathFocus,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _save(),
                  style: Theme.of(context).textTheme.bodyMedium,
                  decoration: const InputDecoration(
                    labelText: '备份目录',
                    hintText: '点下方按钮选择，或直接填写完整路径',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              // Two equal halves split the row, with a 16dp inset aligning with the
              // card divider and buttons using the shared action style.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: _buttonInset),
                child: Row(
                  children: [
                    Expanded(
                      child: StateActionButton.tonal(
                        onPressed: _busy ? null : _save,
                        text: '保存目录',
                        icon: Icons.check_rounded,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: StateActionButton.tonal(
                        onPressed: _busy ? null : _select,
                        text: '选择目录',
                        icon: Icons.folder_open_rounded,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The local backup card on the multi-device sync page: master switch + four content toggles + backup/restore.
///
/// Structured like the WebDAV card: master switch in the header, backup contents in the
/// expanded area, then the action buttons. Only difference: the master switch controls
/// local backup, and with no network involved the sole prerequisite is a chosen directory.
class LocalBackupSettingsCard extends StatefulWidget {
  const LocalBackupSettingsCard({
    super.key,
    this.onDirectoryChanged,
    this.onRestored,
  });

  /// Notifies the page to rebuild the local backup path card above after this card
  /// picks a directory (backup without one picks first), filling the new path back in.
  final VoidCallback? onDirectoryChanged;

  /// Called after a successful local restore: server address/account come from storage, so the page must reload.
  final VoidCallback? onRestored;

  @override
  State<LocalBackupSettingsCard> createState() =>
      _LocalBackupSettingsCardState();
}

class _LocalBackupSettingsCardState extends State<LocalBackupSettingsCard> {
  /// Horizontal inset of the action buttons, aligning with the card's `Divider(indent: 16)`.
  static const double _buttonInset = 16;

  final LocalBackupService _service = inject<LocalBackupService>();

  /// Expand state; collapsed on entry when the master switch is on (like the WebDAV card),
  /// expanded on entry when off so the two manual buttons stay visible.
  late bool _expanded;

  /// Toggling must expand/collapse in sync, so keep an `ExpansionTile` controller.
  final ExpansibleController _tileController = ExpansibleController();

  /// Running action: `'backup'` / `'restore'` / `'other'` / null.
  ///
  /// `'other'` is a page-level action without its own button (e.g. the master switch); all buttons go busy.
  String? _busyAction;

  bool get _busy => _busyAction != null;

  @override
  void initState() {
    super.initState();
    _expanded = !_service.enabled;
  }

  @override
  void dispose() {
    _tileController.dispose();
    super.dispose();
  }

  Future<void> _run({
    required String busyKey,
    required String startMessage,
    required String successPrefix,
    required Future<String> Function() action,
  }) async {
    if (_busy) return;
    setState(() => _busyAction = busyKey);
    KazumiDialog.showToast(message: startMessage);
    try {
      final items = await action();
      if (!mounted) return;
      KazumiDialog.showToast(message: '$successPrefix：$items');
    } catch (e) {
      KazumiLogger().w('LocalBackup: $busyKey failed', error: e);
      if (!mounted) return;
      KazumiDialog.showToast(message: '$e');
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  /// Ignores the master switch, which only governs auto backup after changes.
  ///
  /// Pick a directory before checking contents: without one the master switch is disabled
  /// and content toggles hidden, leaving the user with nothing to click.
  Future<void> _backup() async {
    if (_busy) return;
    if (_service.directory.isEmpty) {
      final selected = await _pickAndSaveDirectory();
      if (selected == null) return;
    }
    if (!_service.hasSelection) {
      KazumiDialog.showToast(message: '请开启本地备份并选择要备份的内容');
      return;
    }
    await _run(
      busyKey: 'backup',
      startMessage: '正在备份到本地…',
      successPrefix: '已备份',
      action: _service.backup,
    );
  }

  /// Restores everything when the master switch is off (or nothing is selected), since
  /// those toggles are hidden. A one-off directory pick is not persisted.
  Future<void> _restore() async {
    if (_busy) return;
    var source = _service.directory;
    if (source.isEmpty) {
      final selected = await _service.pickDirectoryOnce();
      if (!mounted || selected == null || selected.isEmpty) return;
      source = selected;
    }
    final restoreAll = !_service.enabled || !_service.hasSelection;
    final items = [
      for (final item in localBackupItems)
        if (restoreAll || _service.isSelected(item)) item,
    ];
    final sections = items.map((item) => item.section).toSet();
    final confirm = await showDestructiveConfirmDialog(
      context,
      icon: Icons.settings_backup_restore_rounded,
      title: restoreAll ? '恢复全部内容？' : '恢复已选内容？',
      message: [
        '备份目录：$source',
        '恢复范围：${items.map((item) => item.title).join('、')}',
        if (sections.contains(LocalBackupSection.collect))
          '收藏以备份列表为基础合并，本机未记录变更的收藏可能被替换。',
        if (sections.contains(LocalBackupSection.credentials))
          '备份中的账号凭据将覆盖本机对应内容。',
        if (sections.contains(LocalBackupSection.settings))
          '应用设置将按备份替换，备份中没有的设置将恢复为默认值。',
      ].join('\n\n'),
      confirmLabel: '确认恢复',
    );
    if (!confirm || !mounted) return;
    await _run(
      busyKey: 'restore',
      startMessage: '正在从本地恢复…',
      successPrefix: '已恢复',
      action: () async {
        final result = await _service.restore(
          sourceDirectory: source,
          sections: sections,
        );
        // Only this card rebuilds here; server address and account come from storage, so reload the page.
        widget.onRestored?.call();
        return result.detail;
      },
    );
  }

  /// Backup without a directory: open the picker and save the choice as the backup path.
  Future<String?> _pickAndSaveDirectory() async {
    try {
      final selected = await _service.selectDirectory();
      if (!mounted || selected == null) return null;
      widget.onDirectoryChanged?.call();
      setState(() {});
      return selected;
    } catch (e) {
      KazumiLogger().w('LocalBackup: pick directory failed', error: e);
      if (mounted) KazumiDialog.showToast(message: '$e');
      return null;
    }
  }

  Future<void> _toggle(SettingKey<bool> key, bool value) async {
    await GStorage.putSetting(key, value);
    if (mounted) setState(() {});
  }

  /// Toggling always expands (never collapses), otherwise the two manual buttons hide.
  ///
  /// Same as the WebDAV card: `_expanded` is updated only by `onExpansionChanged`, so
  /// drive the controller here to avoid two competing assignments.
  Future<void> _toggleEnabled(bool value) async {
    if (_busy) return;
    _tileController.expand();
    setState(() => _busyAction = 'other');
    try {
      await _service.setEnabled(value);
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  /// Builds one content toggle from the declaration table, shared by UI and service.
  Widget _buildItemTile(LocalBackupItem item) => SettingsTile.switchTile(
    title: Text(item.title),
    description: Text(item.description),
    initialValue: _service.isSelected(item),
    enabled: !_busy,
    onToggle: (value) => _toggle(item.localKey, value ?? !_service.isSelected(item)),
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final secondary = colors.onSurfaceVariant;
    final configured = _service.directory.isNotEmpty;
    final enabled = _service.enabled;
    final followWebDav = _service.followWebDav;
    // Dim the header without a directory; the manual buttons stay enabled and prompt for one.
    final dimmed = colors.onSurface.withValues(alpha: 0.38);
    final foreground = configured ? colors.onSurface : dimmed;
    final subtitleColor = configured ? secondary : dimmed;
    final subtitle = configured
        ? (enabled
              ? (followWebDav ? '已开启，备份选项跟随 WebDAV' : '已开启，请选择要备份内容')
              : '未开启，可用下方按钮手动备份或恢复')
        : '请先选择备份目录';
    // Manual buttons ignore the master switch and directory, and only disable while an action runs.
    final canAct = !_busy;

    return TonalCard(
      child: ExpansionTile(
        controller: _tileController,
        initiallyExpanded: _expanded,
        maintainState: true,
        shape: const Border(),
        collapsedShape: const Border(),
        minTileHeight: kSyncCardTileHeight,
        tilePadding: const EdgeInsets.symmetric(horizontal: 20),
        childrenPadding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        leading: Icon(
          Icons.settings_backup_restore_rounded,
          color: subtitleColor,
        ),
        title: SyncCardTitle('启用本地备份', color: foreground),
        subtitle: SyncCardSubtitle(subtitle, color: subtitleColor),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Collapsing is allowed during backup: it only hides the content area.
            // The switch itself is still gated by `_busy`.
            Switch(
              value: enabled,
              onChanged: configured && !_busy ? _toggleEnabled : null,
              padding: EdgeInsets.zero,
            ),
            SyncExpandChevron(expanded: _expanded, color: subtitleColor),
          ],
        ),
        onExpansionChanged: (value) => setState(() => _expanded = value),
        children: [
          // Same rhythm as the WebDAV card: a divider right below the header switch.
          const Divider(height: 1, indent: 16, endIndent: 16),
          // Content toggles appear only when the master switch is on: otherwise they are
          // all disabled, so hide the whole block and keep the two manual buttons.
          if (enabled) ...[
            // Sits above the divider: it is a selector, not a content item.
            SettingsTile.switchTile(
              title: const Text('跟随同步'),
              description: const Text('让备份选项跟随 WebDAV'),
              initialValue: followWebDav,
              enabled: !_busy,
              onToggle: (value) =>
                  _toggle(SettingsKeys.localBackupFollowWebDav, value ?? !followWebDav),
            ),
            // Items governed by "follow sync": when following the cloud the WebDAV card
            // decides them, so hide the block and its divider to avoid a dangling line.
            if (!followWebDav) ...[
              const Divider(height: 1, indent: 16, endIndent: 16),
              for (final item in localBackupItems)
                if (item.followsWebDav) _buildItemTile(item),
            ],
            // Non-following items (currently only app settings) always show: local-only,
            // hiding them would keep them active with no way to turn them off.
            for (final item in localBackupItems)
              if (!item.followsWebDav) ...[
                const Divider(height: 1, indent: 16, endIndent: 16),
                _buildItemTile(item),
              ],
          ],
          // Button area is always present: manual backup/restore ignore the master switch and prompt for a directory.
          Padding(
            // 16dp inset on top of childrenPadding's 12dp, aligning with the card's
            // `Divider(indent: 16, endIndent: 16)`; 10dp top gap separates the toggle list.
            padding: const EdgeInsets.symmetric(horizontal: _buttonInset),
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [
                  SyncActionButton(
                    onPressed: canAct ? _backup : null,
                    text: _busyAction == 'backup' || _busyAction == 'other'
                        ? '请稍候…'
                        : '立即备份到本地',
                    icon: Icons.save_alt_rounded,
                  ),
                  SyncActionButton(
                    onPressed: canAct ? _restore : null,
                    text: _busyAction == 'restore' || _busyAction == 'other'
                        ? '请稍候…'
                        : '从本地恢复数据',
                    icon: Icons.settings_backup_restore_rounded,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
