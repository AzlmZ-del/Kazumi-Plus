import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_large_app_bar.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/services/plugin/plugin_credentials_store.dart';

/// Lists installed rules that declare a login flow and lets the user store an
/// account for each rule.
///
/// Credentials stay on this device in a dedicated Hive box and are sent only
/// to that rule's own login endpoint.
class RuleAccountsPage extends StatefulWidget {
  const RuleAccountsPage({super.key, required this.controller});

  final PluginsController controller;

  @override
  State<RuleAccountsPage> createState() => _RuleAccountsPageState();
}

class _RuleAccountsPageState extends State<RuleAccountsPage> {
  final PluginCredentialsStore _store = PluginCredentialsStore.instance;

  List<Plugin> get _authRules =>
      widget.controller.pluginList.where((rule) => rule.authEnabled).toList();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          const SettingsLargeAppBar(
            title: '规则账号',
            subtitle: '账号仅保存在本机，仅用于规则登录',
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            sliver: SliverToBoxAdapter(
              child: Observer(
                builder: (context) {
                  final rules = _authRules;
                  if (rules.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: GeneralEmptyState(
                        icon: Icons.key_off_rounded,
                        title: '没有需要登录的规则',
                      ),
                    );
                  }
                  return Column(
                    children: [
                      for (final rule in rules)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _AccountCard(
                            plugin: rule,
                            store: _store,
                            onChanged: () => setState(() {}),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({
    required this.plugin,
    required this.store,
    required this.onChanged,
  });

  final Plugin plugin;
  final PluginCredentialsStore store;
  final VoidCallback onChanged;

  bool get _usesSavedToken => plugin.auth?.usesSavedToken == true;
  bool get _configured => _usesSavedToken
      ? store.hasToken(plugin.name)
      : store.hasCredentials(plugin.name);

  Future<void> _editToken(BuildContext context) async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) => _TokenDialog(
        title: plugin.name,
        initialToken: store.tokenFor(plugin.name) ?? '',
      ),
    );
    if (result == null) return;
    await store.saveToken(plugin.name, result);
    onChanged();
    if (context.mounted) {
      KazumiDialog.showToast(context: context, message: '访问令牌已保存');
    }
  }

  Future<void> _edit(BuildContext context) async {
    final hadPassword = store.hasCredentials(plugin.name);
    final result = await KazumiDialog.show<_AccountResult>(
      builder: (context) => _AccountDialog(
        pluginName: plugin.name,
        initialUsername: store.usernameFor(plugin.name) ?? '',
        passwordOptional: hadPassword,
        initialPassword: hadPassword
            ? (store.passwordFor(plugin.name) ?? '')
            : '',
      ),
    );
    if (result == null) return;
    if (result.password.isEmpty) {
      // The dialog allows an empty password only when one is already stored;
      // an empty field then means "keep the current password".
      final previousUsername = store.usernameFor(plugin.name)?.trim();
      final saved = await store.saveUsername(plugin.name, result.username);
      if (!saved) return;
      if (previousUsername != result.username.trim()) {
        // A token is bound to the account that requested it, including guest tokens.
        await store.clearToken(plugin.name);
      }
    } else {
      await store.saveCredentials(
        plugin.name,
        username: result.username,
        password: result.password,
      );
      // A new password invalidates any token obtained with the old one.
      await store.clearToken(plugin.name);
    }
    onChanged();
    if (context.mounted) {
      KazumiDialog.showToast(context: context, message: '账号已保存');
    }
  }

  Future<void> _clear(BuildContext context) async {
    final confirmed = await KazumiDialog.show<bool>(
      builder: (context) => AlertDialog(
        title: const Text('清除账号'),
        content: Text('清除「${plugin.name}」的账号与缓存令牌？'),
        actions: [
          TextButton(
            onPressed: () => KazumiDialog.dismiss(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => KazumiDialog.dismiss(popWith: true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await store.clearAll(plugin.name);
    onChanged();
    if (context.mounted) {
      KazumiDialog.showToast(context: context, message: '账号已清除');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
        child: Row(
          children: [
            Icon(
              _configured ? Icons.key_rounded : Icons.key_off_rounded,
              color: _configured ? colors.primary : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    plugin.name,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _configured
                        ? (_usesSavedToken
                              ? '已保存访问令牌'
                              : '已保存账号 ${store.usernameFor(plugin.name) ?? ''}')
                        : (_usesSavedToken ? '需要访问令牌' : '需要登录'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: _configured
                          ? colors.onSurfaceVariant
                          : colors.error,
                    ),
                  ),
                ],
              ),
            ),
            if (_configured)
              IconButton(
                tooltip: _usesSavedToken ? '清除令牌' : '清除账号',
                onPressed: () => unawaited(_clear(context)),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            TextButton(
              onPressed: () => unawaited(
                _usesSavedToken ? _editToken(context) : _edit(context),
              ),
              child: Text(
                _configured
                    ? (_usesSavedToken ? '更新令牌' : '修改')
                    : (_usesSavedToken ? '设置令牌' : '设置账号'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccountResult {
  const _AccountResult({required this.username, required this.password});

  final String username;
  final String password;
}

class _TokenDialog extends StatefulWidget {
  const _TokenDialog({required this.title, required this.initialToken});
  final String title;
  final String initialToken;

  @override
  State<_TokenDialog> createState() => _TokenDialogState();
}

class _TokenDialogState extends State<_TokenDialog> {
  late final TextEditingController _token = TextEditingController(
    text: widget.initialToken,
  );
  bool _obscured = true;
  String? _error;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final value = data?.text?.trim() ?? '';
      if (!mounted) return;
      setState(() {
        _token.text = value;
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '读取剪贴板失败');
      }
    }
  }

  void _submit() {
    final value = _token.text
        .trim()
        .replaceFirst(RegExp(r'^[Bb]earer\s+'), '')
        .trim();
    if (value.isEmpty || RegExp(r'\s').hasMatch(value)) {
      setState(() => _error = '请粘贴有效的访问令牌');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _token,
              autofocus: true,
              obscureText: _obscured,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _submit(),
              decoration: _dialogInputDecoration(context, label: '访问令牌').copyWith(
                errorText: _error,
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '粘贴令牌',
                      icon: const Icon(Icons.content_paste_rounded, size: 20),
                      onPressed: _paste,
                    ),
                    IconButton(
                      tooltip: _obscured ? '显示令牌' : '隐藏令牌',
                      icon: Icon(
                        _obscured
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 20,
                      ),
                      onPressed: () => setState(() => _obscured = !_obscured),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '令牌只保存在本机，仅作为该规则的授权请求头发送，不写入规则。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}

class _AccountDialog extends StatefulWidget {
  const _AccountDialog({
    required this.pluginName,
    required this.initialUsername,
    this.initialPassword = '',
    this.passwordOptional = false,
  });

  final String pluginName;
  final String initialUsername;

  /// When true, the password field may be left empty to keep the stored password.
  final bool passwordOptional;

  /// The stored password used for prefilling, or an empty string if none is stored.
  final String initialPassword;

  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  late final TextEditingController _username = TextEditingController(
    text: widget.initialUsername,
  );
  late final TextEditingController _password = TextEditingController(
    text: widget.initialPassword,
  );
  String? _error;

  // A stored password is prefilled but hidden by default; it is revealed only
  // when the user taps the visibility icon (which can also be used to confirm
  // it before saving). An empty field with a stored password means "keep the
  // stored password".
  bool _obscured = true;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _pastePassword() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (!mounted) return;
      if (text.isEmpty) {
        KazumiDialog.showToast(context: context, message: '剪贴板为空');
        return;
      }
      setState(() {
        _password.text = text;
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '读取剪贴板失败');
      }
    }
  }

  void _submit() {
    final username = _username.text.trim();
    final password = _password.text;
    if (username.isEmpty || (password.isEmpty && !widget.passwordOptional)) {
      setState(() => _error = '请填写账号与密码');
      return;
    }
    KazumiDialog.dismiss(
      popWith: _AccountResult(username: username, password: password),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.pluginName),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _username,
              autofocus: true,
              textInputAction: TextInputAction.next,
              decoration: _dialogInputDecoration(context, label: '账号'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: _obscured,
              onSubmitted: (_) => _submit(),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration:
                  _dialogInputDecoration(
                    context,
                    label: '密码',
                    hint: widget.passwordOptional ? '留空则不修改' : null,
                  ).copyWith(
                    errorText: _error,
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '粘贴密码',
                          icon: const Icon(
                            Icons.content_paste_rounded,
                            size: 20,
                          ),
                          onPressed: _pastePassword,
                        ),
                        IconButton(
                          tooltip: _obscured ? '显示密码' : '隐藏密码',
                          icon: Icon(
                            _obscured
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 20,
                          ),
                          onPressed: () =>
                              setState(() => _obscured = !_obscured),
                        ),
                      ],
                    ),
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              '账号保存在本机，只发送给该规则的登录接口。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => KazumiDialog.dismiss(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}


InputDecoration _dialogInputDecoration(BuildContext context, {String? label, String? hint}) {
  final colors = Theme.of(context).colorScheme;
  return InputDecoration(
    labelText: label,
    hintText: hint,
    filled: true,
    fillColor: colors.surfaceContainerHighest,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide.none,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide.none,
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: colors.primary, width: 2),
    ),
  );
}
