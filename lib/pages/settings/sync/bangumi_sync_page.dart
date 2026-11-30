import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:kazumi/bean/dialog/dialog.dart';
import 'package:kazumi/bean/dialog/kazumi_toast.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/bangumi/sync_priority.dart';
import 'package:kazumi/pages/settings/sync/bangumi_web_login_card.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/services/backup/local_backup_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/bangumi_sync_service.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:kazumi/services/logging/logger.dart';

enum _BangumiAction { verify, connect, sync }

class BangumiSyncPage extends StatefulWidget {
  const BangumiSyncPage({super.key});

  @override
  State<BangumiSyncPage> createState() => _BangumiSyncPageState();
}

class _BangumiSyncPageState extends State<BangumiSyncPage> {
  /// Match the 48dp input height used by the web login card.
  static const double _tokenFieldHeight = 48;

  /// Match the 16dp divider inset and `_buttonInset` in the web login card.
  static const double _buttonInset = 16;

  final _tokenController = TextEditingController();
  final _bangumi = BangumiSyncService();
  bool _passwordVisible = false;
  _BangumiAction? _action;
  String? _tokenError;
  String? _message;
  bool _failed = false;

  /// Nullable expansion overrides keep the arrows in sync while preserving
  /// the `initiallyExpanded` defaults.
  bool? _accountExpanded;
  bool? _prefsExpanded;

  /// Collapse through the controller after saving; changing `_accountExpanded`
  /// alone rotates the arrow without collapsing the `ExpansionTile`.
  final ExpansibleController _accountController = ExpansibleController();

  /// Expanding the sync card reveals the immediate sync action.
  bool _autoExpanded = false;

  bool get _busy => _action != null || _bangumi.isConnecting;

  @override
  void initState() {
    super.initState();
    _tokenController.text = GStorage.getSetting(
      SettingsKeys.bangumiAccessToken,
    );
  }

  @override
  void dispose() {
    _accountController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _saveToken() async {
    if (_busy) return;
    if (_tokenController.text.trim().isEmpty) {
      setState(() => _tokenError = '请填写 Access Token');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _action = _BangumiAction.verify;
      _tokenError = null;
      _message = null;
      _failed = false;
    });
    try {
      await _bangumi.saveToken(_tokenController.text);
      if (mounted) {
        _tokenController.text = GStorage.getSetting(
          SettingsKeys.bangumiAccessToken,
        );
      }
      // Back up verified credentials when enabled without delaying panel collapse.
      // The service reports any upload failure.
      unawaited(WebDav().autoBackupCredentialsAfterSave());
      unawaited(inject<LocalBackupService>().autoBackupCredentialsAfterSave());
      // Defer collapse until the frame ends so toast or state rebuilds
      // do not reopen the configured panel.
      if (mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _accountController.collapse();
          setState(() => _accountExpanded = false);
        });
      }
    } catch (e) {
      if (mounted) {
        _tokenError = '${BangumiSyncService.describeError(e)}。修改未保存';
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _connect(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _action = _BangumiAction.connect;
      _message = null;
      _failed = false;
    });
    try {
      await action();
    } catch (e) {
      _message = BangumiSyncService.describeError(e);
      _failed = true;
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _getToken() async {
    bool opened;
    try {
      opened = await launchUrl(
        Uri.parse('https://next.bgm.tv/demo/access-token'),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      setState(() => _tokenError = '无法打开浏览器，请稍后重试');
    }
  }

  /// Match the WebDAV sync toasts for start, success, and failure.
  /// Update one progress toast in place to avoid flicker, then show the result
  /// before dismissing it.
  Future<void> _sync() async {
    if (_busy) return;
    if (_tokenController.text.trim() !=
        GStorage.getSetting(SettingsKeys.bangumiAccessToken).trim()) {
      setState(() {
        _failed = true;
        _message = '账号信息已修改，请先验证并保存。';
      });
      return;
    }
    setState(() {
      _action = _BangumiAction.sync;
      _failed = false;
      _message = null;
    });
    KazumiDialog.showToast(message: '正在连接 Bangumi…');
    // Wait for the first progress callback before displaying the persistent toast.
    UpdatableKazumiToast? progressToast;
    try {
      await _bangumi.syncCollectibles(
        onProgress: (message, current, total) {
          progressToast ??= KazumiDialog.showPersistentToast(
            message: total > 0 ? '$message（$current/$total）' : message,
          );
          progressToast?.update(
            total > 0 ? '$message（$current/$total）' : message,
          );
        },
      );
      progressToast?.dismiss();
      progressToast = null;
      KazumiDialog.showToast(
        message: _bangumi.usingWebSession
            ? '追番状态已通过网页登录同步'
            : '追番状态已通过 Token 同步',
      );
    } catch (e) {
      KazumiLogger().w('Bangumi settings sync failed', error: e);
      progressToast?.dismiss();
      progressToast = null;
      KazumiDialog.showToast(message: BangumiSyncService.describeError(e));
    } finally {
      progressToast?.dismiss();
      if (mounted) setState(() => _action = null);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _bangumi,
    builder: (context, _) {
      final tokenConfigured = GStorage.getSetting(
        SettingsKeys.bangumiAccessToken,
      ).trim().isNotEmpty;
      final configured = _bangumi.hasSyncCredentials;
      final enabled = GStorage.getSetting(SettingsKeys.bangumiSyncEnable);
      final priority = BangumiSyncPriority.fromValue(
        GStorage.getSetting(SettingsKeys.bangumiSyncPriority),
      );
      final showToast = GStorage.getSetting(
        SettingsKeys.bangumiImmediateSyncToastEnable,
      );
      // Keep persistent feedback for connection errors and the service lastError;
      // `_sync` reports its progress and outcome through toasts.
      final message =
          _message ?? (_tokenError == null ? _bangumi.lastError : null);
      return PopScope(
        canPop: !_busy,
        child: SettingsDetailScaffold(
          title: const Text('追番同步'),
          body: SyncPageBody(
            maxWidth: 720,
            spacing: 15,
            children: [
              const SyncPageIntro(
                icon: Icons.bookmarks_rounded,
                title: 'Bangumi',
                description: '同步想看、在看、看过等追番状态。',
              ),
              _accountCard(tokenConfigured),
              // Keep connection and authorization errors directly below the account card.
              if (message != null)
                SyncFeedback(
                  message: message,
                  error: _failed || _bangumi.lastError != null,
                ),
              const BangumiWebLoginCard(),
              _syncControls(configured, enabled),
              TonalCard(
                elevation: kSyncCardElevation,
                child: ExpansionTile(
                  shape: const Border(),
                  collapsedShape: const Border(),
                  leading: const Icon(Icons.tune_rounded),
                  title: const SyncCardTitle('同步偏好'),
                  subtitle: SyncCardSubtitle('状态冲突时：${priority.label}'),
                  trailing: SyncExpandChevron(
                    expanded: _prefsExpanded ?? false,
                  ),
                  onExpansionChanged: (value) =>
                      setState(() => _prefsExpanded = value),
                  minTileHeight: kSyncCardTileHeight,
                  tilePadding: const EdgeInsets.symmetric(horizontal: 20),
                  // `childrenPadding` provides consistent spacing across all six cards.
                  // Retain the native inner padding of `RadioListTile`.
                  childrenPadding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                  children: [
                    // Match the divider below the WebDAV card header.
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    RadioGroup<BangumiSyncPriority>(
                      groupValue: priority,
                      onChanged: (value) async {
                        if (value == null || _busy) return;
                        await GStorage.putSetting(
                          SettingsKeys.bangumiSyncPriority,
                          value.value,
                        );
                        if (mounted) setState(() {});
                      },
                      child: Column(
                        children: [
                          for (final option in BangumiSyncPriority.values)
                            RadioListTile<BangumiSyncPriority>(
                              // Use dense padding to align radio rows with switch rows.
                              // Restore bodyLarge (16sp) because dense defaults titles to bodyMedium (14sp).
                              dense: true,
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              value: option,
                              enabled: !_busy,
                              title: Text(switch (option) {
                                BangumiSyncPriority.localFirst => '以本机为准',
                                BangumiSyncPriority.bangumiFirst =>
                                  '以 Bangumi 为准',
                                BangumiSyncPriority.timeFirst => '保留最近更新',
                              }, style: Theme.of(context).textTheme.bodyLarge),
                              subtitle: Text(
                                switch (option) {
                                  BangumiSyncPriority.localFirst =>
                                    '用本机状态更新 Bangumi',
                                  BangumiSyncPriority.bangumiFirst =>
                                    '用 Bangumi 状态更新本机',
                                  BangumiSyncPriority.timeFirst =>
                                    '网页同步按日期比较，同一天以本机为准',
                                },
                                // Match header subtitles at 12sp in gray instead of the ListTile 14sp default.
                                style: syncSwitchSubtitleStyle(context),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SettingsTile.switchTile(
                      title: const Text('同步结果提示'),
                      description: const Text('修改追番状态后显示同步结果'),
                      enabled: !_busy,
                      initialValue: showToast,
                      onToggle: (value) async {
                        await GStorage.putSetting(
                          SettingsKeys.bangumiImmediateSyncToastEnable,
                          value ?? false,
                        );
                        if (mounted) setState(() {});
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  /// Match the other `TonalCard` and `ExpansionTile` headers at 72dp;
  /// the header switch controls sync, and expanding reveals the sync action.
  Widget _syncControls(bool configured, bool enabled) => TonalCard(
    elevation: kSyncCardElevation,
    child: ExpansionTile(
      shape: const Border(),
      collapsedShape: const Border(),
      maintainState: true,
      leading: const Icon(Icons.sync_rounded),
      title: const SyncCardTitle('自动同步追番'),
      subtitle: SyncCardSubtitle(
        configured
            ? '修改追番状态时同步到 Bangumi'
            : enabled
            ? '凭据已移除，可关闭开关'
            : '请先配置 Token 或网页登录',
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Switch(
            value: enabled,
            onChanged: (configured || enabled) && !_busy
                ? (value) => _connect(() => _bangumi.setEnabled(value))
                : null,
            padding: EdgeInsets.zero,
          ),
          SyncExpandChevron(expanded: _autoExpanded),
        ],
      ),
      onExpansionChanged: (value) => setState(() => _autoExpanded = value),
      // Extra vertical padding would increase the shared 72dp header height to 80dp.
      minTileHeight: kSyncCardTileHeight,
      tilePadding: const EdgeInsets.symmetric(horizontal: 20),
      // Match the 12dp expanded-content padding used by the other cards.
      childrenPadding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      // Stretch the content to full width so the fixed-width `SyncActionButton`
      // stays left aligned instead of following the centered ExpansionTile default.
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Align with `Divider(indent: 16)` inside the 12dp content padding;
        // `SyncActionButton` keeps its height at 40dp.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: _buttonInset),
          child: SyncActionButton(
            onPressed: enabled && configured && !_busy ? _sync : null,
            text: _action == _BangumiAction.sync
                ? '正在同步追番…'
                : '立即同步追番',
            icon: Icons.sync_rounded,
          ),
        ),
      ],
    ),
  );

  Widget _accountSubtitle(bool configured) {
    final connecting =
        _action == _BangumiAction.connect || _bangumi.isConnecting;
    final label = connecting
        ? '正在连接…'
        : _bangumi.initialized
        ? _bangumi.username
        : configured
        ? _bangumi.usingWebSession
              ? 'Token 无效或已过期，当前使用网页登录'
              : _bangumi.lastError != null
              ? 'Token 待重新验证'
              : '已保存 Token，待验证'
        : '使用 Access Token 授权';
    if (!configured || connecting) {
      return SyncCardSubtitle(label);
    }
    final colors = Theme.of(context).colorScheme;
    final dotColor = _bangumi.initialized
        ? Colors.green
        : _bangumi.usingWebSession || _bangumi.lastError != null
        ? colors.error
        : colors.outline;
    return Semantics(
      label: _bangumi.initialized ? '已连接，$label' : label,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // UID glyphs sit higher than the CJK connection-status text.
          Transform.translate(
            offset: Offset(
              0,
              MediaQuery.textScalerOf(
                context,
              ).scale(_bangumi.initialized ? 1.0 : 1.6),
            ),
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(child: SyncCardSubtitle(label)),
        ],
      ),
    );
  }

  Widget _accountCard(bool configured) => TonalCard(
    elevation: kSyncCardElevation,
    child: ExpansionTile(
      controller: _accountController,
      initiallyExpanded: !configured,
      maintainState: true,
      shape: const Border(),
      collapsedShape: const Border(),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Show the connection test beside the arrow only when a token is saved.
          if (configured) ...[_testConnectButton(), const SizedBox(width: 2)],
          SyncExpandChevron(expanded: _accountExpanded ?? !configured),
        ],
      ),
      onExpansionChanged: (value) => setState(() => _accountExpanded = value),
      // Extra vertical padding would increase the shared 72dp header height to 80dp.
      minTileHeight: kSyncCardTileHeight,
      tilePadding: const EdgeInsets.symmetric(horizontal: 20),
      // Match the 12dp expanded-content padding used by the other cards.
      childrenPadding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      leading: const Icon(Icons.account_circle_outlined),
      title: SyncCardTitle(configured ? 'Bangumi 账号' : '连接 Bangumi 账号'),
      subtitle: _accountSubtitle(configured),
      children: [
        // `childrenPadding` supplies the top gap; match the 48dp web login fields.
        // Keep errors and hints outside the field because errorText increases its
        // height; enforce the fixed height only when there is no error.
        SizedBox(
          height: _tokenFieldHeight,
          child: TextField(
            controller: _tokenController,
            enabled: !_busy,
            obscureText: !_passwordVisible,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) => setState(() {
              _tokenError = null;
            }),
            onSubmitted: (_) => _saveToken(),
            decoration: InputDecoration(
              labelText: 'Access Token',
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _passwordVisible ? '隐藏授权码' : '显示授权码',
                onPressed: () =>
                    setState(() => _passwordVisible = !_passwordVisible),
                // Display the current visibility state: a crossed-out eye for hidden text,
                // and an open eye for visible text.
                icon: Icon(
                  _passwordVisible
                      ? Icons.visibility_rounded
                      : Icons.visibility_off_rounded,
                ),
              ),
            ),
          ),
        ),
        // Reserve the text below the field for errors; the save button already shows
        // verification progress through its label and disabled state.
        if (_tokenError != null) ...[
          const SizedBox(height: 6),
          Text(
            _tokenError!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
            maxLines: 5,
          ),
        ],
        const SizedBox(height: 12),
        // Match the web login divider by applying `_buttonInset` (16dp)
        // inside the 12dp content padding.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: _buttonInset),
          // Match the web login actions with equal widths and `kSyncBundledButtonHeight`.
          // Use `Expanded` and `SizedBox` because FilledButton `_InputPadding` relaxes
          // stretch constraints; the unfilled `TextButton.icon` still needs half the row.
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: kSyncBundledButtonHeight,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _getToken,
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: const Text('获取授权码'),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: kSyncBundledButtonHeight,
                  child: StateActionButton.tonal(
                    onPressed: _busy ? null : _saveToken,
                    text: _action == _BangumiAction.verify
                        ? '正在验证…'
                        : '验证并保存',
                    icon: Icons.check_rounded,
                    style: syncBundledButtonStyle(context),
                  ),
                ),
              ),
            ],
          ),
        ),
        // The header contains the connection test, so no separate status row is needed.
      ],
    ),
  );

  /// Keep the tonal connection action at 28dp high with 8dp horizontal padding
  /// and 12sp text so it fits within the 72dp card header.
  Widget _testConnectButton() {
    final label = _action == _BangumiAction.connect || _bangumi.isConnecting
        ? '连接中…'
        : _bangumi.lastError != null
        ? '重试连接'
        : '测试连接';
    return SizedBox(
      height: 28,
      child: StateActionButton.tonal(
        onPressed: _busy ? null : () => _connect(_bangumi.ping),
        text: label,
        style: syncHeaderButtonStyle(context),
      ),
    );
  }
}
