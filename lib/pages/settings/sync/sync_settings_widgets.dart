import 'package:flutter/material.dart';

import 'package:kazumi/bean/settings/settings_large_app_bar.dart';
import 'package:kazumi/bean/widget/content_section.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_controller.dart';

class SyncPageScaffold extends StatelessWidget {
  const SyncPageScaffold({
    super.key,
    required this.title,
    required this.subtitle,
    required this.content,
    this.supporting,
    this.supportingTitle,
    this.canPop = true,
  });

  final String title;
  final String subtitle;
  final Widget content;
  final Widget? supporting;
  final String? supportingTitle;
  final bool canPop;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: canPop,
        child: Scaffold(
          body: CustomScrollView(slivers: [
            SettingsLargeAppBar(title: title, subtitle: subtitle),
            SliverToBoxAdapter(child: LayoutBuilder(builder: _buildPanes)),
          ]),
        ),
      );

  Widget _buildPanes(BuildContext context, BoxConstraints constraints) {
    final supporting = this.supporting;
    final twoPane = supporting != null && constraints.maxWidth >= 840;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: twoPane ? 1104 : 720),
          child: twoPane
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 24,
                  children: [
                    Expanded(child: content),
                    SizedBox(width: 360, child: supporting),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 32,
                  children: [
                    content,
                    if (supporting != null)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: SectionHeader(title: Text(supportingTitle!)),
                          ),
                          supporting,
                        ],
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Fills a narrow list, and stacks once the labels no longer fit side by side.
class _SyncActions extends StatelessWidget {
  const _SyncActions({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final minWidth = MediaQuery.textScalerOf(context).scale(148);
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          if (width < (minWidth + 8) * children.length - 8) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: children,
            );
          }
          return Row(
            spacing: 8,
            children: [
              for (final child in children)
                width < 480 ? Expanded(child: child) : child,
            ],
          );
        },
      ),
    );
  }
}

class SyncActionButton extends StatelessWidget {
  const SyncActionButton({
    super.key,
    String? label,
    String? text,
    IconData? icon,
    required this.onPressed,
    this.primary = false,
    this.busy = false,
    this.horizontalPadding = 16,
  }) : label = label ?? text ?? '',
       icon = icon ?? Icons.check_rounded;

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool primary;
  final bool busy;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final build = primary ? FilledButton.icon : FilledButton.tonalIcon;
    return SpringButtonShape(
      style: StateActionButton.styleOf(context, medium: true).copyWith(
        visualDensity: VisualDensity.standard,
        iconSize: const WidgetStatePropertyAll(24),
        textStyle:
            WidgetStatePropertyAll(Theme.of(context).textTheme.titleMedium),
        padding: WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: horizontalPadding)),
      ),
      builder: (style, states) => build(
        style: style,
        statesController: states,
        onPressed: onPressed,
        icon: busy ? const LoadingIndicator(size: 24) : Icon(icon),
        label: Text(label),
      ),
    );
  }
}

class SyncButton extends StatelessWidget {
  const SyncButton({
    super.key,
    required this.progress,
    required this.onPressed,
  });

  final SyncProgress? progress;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final progress = this.progress;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);
    return AnimatedSize(
      duration: duration,
      alignment: AlignmentDirectional.topStart,
      child: AnimatedSwitcher(
        duration: duration,
        layoutBuilder: (current, previous) => Stack(
          alignment: AlignmentDirectional.topStart,
          children: [...previous, if (current != null) current],
        ),
        child: progress == null
            ? _SyncActions(children: [
                SyncActionButton(
                  label: '立即同步',
                  icon: Icons.sync_rounded,
                  onPressed: onPressed,
                  primary: true,
                  horizontalPadding: 24,
                ),
              ])
            : _buildProgress(context, progress),
      ),
    );
  }

  Widget _buildProgress(BuildContext context, SyncProgress progress) {
    final text = Theme.of(context).textTheme;
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    final title = '正在同步${progress.item.label}';
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            spacing: 16,
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(title, style: text.titleMedium),
                ),
              ),
              if (progress.steps > 1)
                Text(
                  '第 ${progress.step} / ${progress.steps} 步',
                  style: text.labelLarge?.copyWith(color: color),
                ),
            ],
          ),
          LinearProgressIndicator(
            value: progress.value,
            semanticsLabel: title,
          ),
          Text(
            progress.detail,
            style: text.bodyMedium?.copyWith(
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class SyncTextField extends StatefulWidget {
  const SyncTextField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.errorText,
    this.secret = false,
    this.enabled = true,
    this.keyboardType,
    this.textInputAction,
    this.validator,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? errorText;
  final bool secret;
  final bool enabled;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final FormFieldValidator<String>? validator;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<SyncTextField> createState() => _SyncTextFieldState();
}

class _SyncTextFieldState extends State<SyncTextField> {
  late bool _obscured = widget.secret;

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: widget.controller,
        statesController: SplitListRow.statesOf(context),
        enabled: widget.enabled,
        obscureText: _obscured,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: widget.keyboardType,
        textInputAction: widget.textInputAction,
        validator: widget.validator,
        forceErrorText: widget.errorText,
        errorBuilder: (context, message) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(message),
        ),
        onChanged: widget.onChanged,
        onFieldSubmitted: widget.onSubmitted,
        decoration: splitListFieldDecoration(
          label: widget.label,
          hint: widget.hint,
          suffixIcon: widget.secret
              ? IconButton(
                  tooltip:
                      _obscured ? '显示${widget.label}' : '隐藏${widget.label}',
                  onPressed: () => setState(() => _obscured = !_obscured),
                  icon: Icon(_obscured
                      ? Icons.visibility_rounded
                      : Icons.visibility_off_rounded),
                )
              : null,
        ),
      );
}

class SyncForm extends StatelessWidget {
  const SyncForm({
    super.key,
    required this.fields,
    required this.actions,
    this.error,
  });

  final List<Widget> fields;
  final List<Widget> actions;
  final String? error;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SplitListGroup(children: fields),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  error!,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          _SyncActions(children: actions),
        ],
      );
}

class SyncPageBody extends StatelessWidget {
  const SyncPageBody({
    super.key,
    required this.children,
    this.maxWidth = 880,
    this.spacing = 20,
  });

  final List<Widget> children;
  final double maxWidth;

  /// Vertical gap between cards. Pages override it to match their density.
  final double spacing;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: spacing,
            children: children,
          ),
        ),
      ),
    ),
  );
}

class SyncPageIntro extends StatelessWidget {
  const SyncPageIntro({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
  });

  final IconData icon;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StateIconBadge(
            icon: icon,
            size: 64,
            iconSize: 28,
            backgroundColor: theme.colorScheme.primaryContainer,
            foregroundColor: theme.colorScheme.onPrimaryContainer,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, style: theme.textTheme.headlineSmall),
                ),
                const SizedBox(height: 6),
                Text(
                  description,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Header height of the sync collapse cards (dp), pinned to the 72dp two-line
/// `ListTile` default (`list_tile.dart:1503`). A floor only: `_computeSizes`
/// grows past it when large text does not fit (`list_tile.dart:1662`).
const double kSyncCardTileHeight = 72;

/// Subtitle style for `SwitchListTile` inside the expanded card: 12sp to match the
/// header, where `ListTile` would use 14sp (`list_tile.dart:1847`).
///
/// No color on purpose: leaving it out keeps the greying from the `ListTile`
/// `AnimatedDefaultTextStyle` (`list_tile.dart:943`) for disabled states.
TextStyle syncSwitchSubtitleStyle(BuildContext context) {
  final base = Theme.of(context).textTheme.bodySmall!;
  return TextStyle(
    fontSize: base.fontSize,
    fontWeight: base.fontWeight,
    letterSpacing: base.letterSpacing,
    height: base.height,
  );
}

/// Card header title, `bodyLarge` (16sp), matching the `SettingsTile` title on the
/// multi-device page instead of `ExpansionTile`'s `ListTile` defaults.
class SyncCardTitle extends StatelessWidget {
  const SyncCardTitle(this.text, {super.key, this.color});

  final String text;

  /// Overrides the inherited color; hand-built headers have no `ListTile` to
  /// supply the greyed-out state.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final inherited = color ?? DefaultTextStyle.of(context).style.color;
    return Text(text, style: textTheme.bodyLarge?.copyWith(color: inherited));
  }
}

/// Card header subtitle, `bodySmall` (12sp) plus `onSurfaceVariant`, matching the
/// `SettingsTile` description.
///
/// The color is explicit because `ListTile` tints subtitles with `onSurface`.
class SyncCardSubtitle extends StatelessWidget {
  const SyncCardSubtitle(this.text, {super.key, this.color});

  final String text;

  /// Overrides the default `onSurfaceVariant` when a header greys itself out.
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(
      color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}

/// Collapse chevron: right when collapsed, down when expanded, following the
/// "enable WebDAV" cards rather than `ExpansionTile`'s `expand_more`.
class SyncExpandChevron extends StatelessWidget {
  const SyncExpandChevron({super.key, required this.expanded, this.color});

  final bool expanded;
  final Color? color;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: expanded ? 0.25 : 0,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200),
    child: Icon(Icons.chevron_right_rounded, size: 24, color: color),
  );
}

/// Sync page action button, using the shared [StateActionButton] style.
class SyncFeedback extends StatelessWidget {
  const SyncFeedback({
    super.key,
    required this.message,
    this.error = false,
    this.busy = false,
    this.progress,
  });

  final String message;
  final bool error;
  final bool busy;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: error ? colors.errorContainer : colors.secondaryContainer,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  error
                      ? Icons.error_outline_rounded
                      : busy
                      ? Icons.sync_rounded
                      : Icons.check_circle_outline_rounded,
                  size: 20,
                  color: error
                      ? colors.onErrorContainer
                      : colors.onSecondaryContainer,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    message,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: error
                          ? colors.onErrorContainer
                          : colors.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
            if (busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: progress),
            ],
          ],
        ),
      ),
    );
  }
}
