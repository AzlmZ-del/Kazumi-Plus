import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/bangumi_sync_service.dart';
import 'package:kazumi/services/sync/bangumi_web_session.dart';
import 'package:kazumi/services/sync/webdav.dart';

enum _SyncStatus {
  connected('校验通过', Icons.check_circle_outline_rounded),
  error('校验失败', Icons.error_outline_rounded),
  checking('检测中', Icons.sync_rounded),
  unchecked('尚未校验', Icons.link_off_rounded),
  unconfigured('未配置', Icons.link_off_rounded);

  const _SyncStatus(this.label, this.icon);

  final String label;
  final IconData icon;
}

class SyncSettingsPage extends StatefulWidget {
  const SyncSettingsPage({super.key});

  @override
  State<SyncSettingsPage> createState() => _SyncSettingsPageState();
}

class _SyncSettingsPageState extends State<SyncSettingsPage> {
  final _webSession = BangumiWebSession();
  late final StreamSubscription<void> _settingsChanges;

  @override
  void initState() {
    super.initState();
    _settingsChanges = GStorage.watchSettings([
      SettingsKeys.bangumiAccessToken,
      SettingsKeys.bangumiWebCookie,
      SettingsKeys.bangumiWebValidatedAt,
      SettingsKeys.bangumiWebValidatedOk,
      SettingsKeys.bangumiWebValidateIntervalHours,
      SettingsKeys.webDavURL,
      SettingsKeys.webDavUsername,
      SettingsKeys.webDavPassword,
      SettingsKeys.localBackupDirectory,
    ]).listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_settingsChanges.cancel());
    super.dispose();
  }

  static _SyncStatus _status({
    required bool configured,
    bool checking = false,
    bool? valid,
  }) {
    if (!configured) return _SyncStatus.unconfigured;
    if (checking) return _SyncStatus.checking;
    return switch (valid) {
      true => _SyncStatus.connected,
      false => _SyncStatus.error,
      null => _SyncStatus.unchecked,
    };
  }

  Future<void> _open(String route) async {
    await context.pushNamed(route);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => SettingsDetailScaffold(
        title: const Text('同步设置'),
        body: ListenableBuilder(
          listenable: BangumiSyncService(),
          builder: (context, _) {
            final bangumi = BangumiSyncService();
            final tokenValidation = bangumi.tokenValidation;
            final webValidation = bangumi.webValidation;
            final webDav = WebDav();
            final webDavConnected = webDav.initialized &&
                webDav.webDavURL.trim() ==
                    GStorage.getSetting(SettingsKeys.webDavURL).trim() &&
                webDav.webDavUsername ==
                    GStorage.getSetting(SettingsKeys.webDavUsername) &&
                webDav.webDavPassword ==
                    GStorage.getSetting(SettingsKeys.webDavPassword);
            final hasToken = GStorage.getSetting(
              SettingsKeys.bangumiAccessToken,
            ).trim().isNotEmpty;
            final hasWebSession = GStorage.getSetting(
              SettingsKeys.bangumiWebCookie,
            ).trim().isNotEmpty;
            final hasCredentials = hasToken || hasWebSession;
            final hasServer =
                GStorage.getSetting(SettingsKeys.webDavURL).trim().isNotEmpty;
            final localBackupEnabled = GStorage.getSetting(
              SettingsKeys.localBackupDirectory,
            ).trim().isNotEmpty;
            final colors = Theme.of(context).colorScheme;
            final cards = [
              _SyncServiceCard(
                title: '追番同步',
                service: 'Bangumi',
                description: '与 Bangumi 保持相同的追番状态。',
                content: '删除 · 想看 · 在看 · 看过 · 搁置 · 抛弃',
                icon: Icons.bookmarks_rounded,
                color: colors.secondaryContainer,
                onColor: colors.onSecondaryContainer,
                statuses: [
                  _SyncStatusChip(
                    label: '凭据',
                    status: _status(
                      configured: hasToken,
                      checking: bangumi.isCheckingToken,
                      valid: tokenValidation?.valid,
                    ),
                    message: tokenValidation?.error,
                  ),
                  _SyncStatusChip(
                    label: '网页',
                    status: _status(
                      configured: hasWebSession,
                      checking: bangumi.isCheckingWebSession,
                      valid: webValidation?.valid ?? _webSession.cachedValidation,
                    ),
                    message: webValidation?.error,
                  ),
                ],
                action: hasCredentials ? '管理追番同步' : '连接 Bangumi',
                onPressed: () => _open('/settings/bangumi/'),
              ),
              _SyncServiceCard(
                title: '多设备同步',
                service: 'WebDAV',
                description: '通过自己的云盘，在其他设备接着看。',
                content: '观看记录 · 收藏列表 · 弹幕屏蔽词',
                icon: Icons.devices_rounded,
                color: colors.tertiaryContainer,
                onColor: colors.onTertiaryContainer,
                statuses: [
                  _SyncStatusChip(
                    label: '网络',
                    status: _status(
                      configured: hasServer,
                      checking: webDav.isPinging,
                      valid: webDav.lastPingError != null
                          ? false
                          : webDavConnected
                              ? true
                              : null,
                    ),
                    message: webDav.lastPingError,
                  ),
                  _SyncStatusChip(
                    label: '本地',
                    status: localBackupEnabled
                        ? _SyncStatus.connected
                        : _SyncStatus.unconfigured,
                    message: localBackupEnabled
                        ? '已填写本地保存路径'
                        : '尚未填写本地保存路径',
                  ),
                ],
                action: hasServer ? '管理多设备同步' : '设置 WebDAV',
                onPressed: () => _open('/settings/webdav/'),
              ),
            ];
            return SyncPageBody(
              children: [
                const SyncPageIntro(
                  icon: Icons.sync_rounded,
                  title: '让追番保持同步',
                  description: 'Bangumi 与 WebDAV 可单独或同时启用',
                ),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final largeText =
                        MediaQuery.textScalerOf(context).scale(16) > 22;
                    if (constraints.maxWidth >= 680 && !largeText) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: cards[0]),
                          const SizedBox(width: 16),
                          Expanded(child: cards[1]),
                        ],
                      );
                    }
                    return Column(spacing: 16, children: cards);
                  },
                ),
              ],
            );
          },
        ),
      );
}

class _SyncServiceCard extends StatelessWidget {
  const _SyncServiceCard({
    required this.title,
    required this.service,
    required this.description,
    required this.content,
    required this.icon,
    required this.color,
    required this.onColor,
    required this.statuses,
    required this.action,
    required this.onPressed,
  });

  final String title;
  final String service;
  final String description;
  final String content;
  final IconData icon;
  final Color color;
  final Color onColor;
  final List<Widget> statuses;
  final String action;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(28),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              StateIconBadge(
                icon: icon,
                size: 56,
                iconSize: 26,
                backgroundColor: color,
                foregroundColor: onColor,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    spacing: 6,
                    children: statuses,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Text(service,
              style: theme.textTheme.labelLarge
                  ?.copyWith(color: theme.colorScheme.primary)),
          const SizedBox(height: 6),
          Semantics(
            header: true,
            child: Text(title,
                style: theme.textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 8),
          Text(description, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 16),
          Text(content,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: 24),
          StateActionButton.tonal(
            onPressed: onPressed,
            text: action,
            icon: Icons.arrow_forward_rounded,
          ),
        ],
      ),
    );
  }
}

class _SyncStatusChip extends StatelessWidget {
  const _SyncStatusChip({
    required this.label,
    required this.status,
    this.message,
  });

  final String label;
  final _SyncStatus status;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (background, foreground) = switch (status) {
      _SyncStatus.connected => (
          colors.primaryContainer,
          colors.onPrimaryContainer
        ),
      _SyncStatus.error => (colors.errorContainer, colors.onErrorContainer),
      _ => (colors.surfaceContainerHighest, colors.onSurfaceVariant),
    };
    final description = message ?? '$label：${status.label}';
    final textStyle =
        Theme.of(context).textTheme.labelMedium?.copyWith(color: foreground);
    final labelText = TextPainter(
      text: TextSpan(text: '凭据', style: textStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    // Measure one shared label so all four badges stay equally narrow.
    final width = labelText.width.ceilToDouble() + 16 + 6 + 16;
    labelText.dispose();
    return Tooltip(
      message: description,
      excludeFromSemantics: true,
      child: Semantics(
        label: description,
        excludeSemantics: true,
        child: Container(
          width: width,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (status == _SyncStatus.checking)
                SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: foreground,
                  ),
                )
              else
                Icon(status.icon, size: 16, color: foreground),
              const SizedBox(width: 6),
              Flexible(
                child: Text(label, textAlign: TextAlign.center, style: textStyle),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
