import 'package:flutter/material.dart';
import 'package:kazumi/bean/widget/connected_button_group.dart';
import 'package:kazumi/pages/plugin_editor/rule_management_widgets.dart';

class EditorTextField extends StatelessWidget {
  const EditorTextField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.helper,
    this.maxLines = 1,
    this.minLines,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? helper;
  final int maxLines;

  /// Null keeps the field pinned to [maxLines]; setting it lets the field start
  /// at this many lines and wrap up to [maxLines] as the content needs.
  final int? minLines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(label, style: theme.textTheme.labelLarge),
      const SizedBox(height: 8),
      Semantics(
        label: label,
        child: _buildField(context, theme),
      ),
      if (helper != null) ...[
        const SizedBox(height: 6),
        Text(helper!,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      ],
    ]);
  }

  Widget _buildField(BuildContext context, ThemeData theme) {
    final field = TextField(
      controller: controller,
      maxLines: maxLines,
      minLines: minLines,
      autocorrect: false,
      enableSuggestions: false,
      // Auto-growing fields share the plain inputs' typeface; only the
      // fixed-height script editor keeps the monospace face.
      style: minLines == null && maxLines > 1
          ? theme.textTheme.bodyMedium?.copyWith(fontFamily: 'monospace')
          : null,
      decoration: ruleInputDecoration(context, hint: hint),
    );
    if (minLines == null) return field;
    // A multiline TextField always soft-wraps, so each logical line is kept
    // intact by giving the field its natural width and scrolling sideways.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: constraints.maxWidth),
          child: IntrinsicWidth(child: field),
        ),
      ),
    );
  }
}

class EditorChoiceGroup<T> extends StatelessWidget {
  const EditorChoiceGroup({
    super.key,
    required this.value,
    required this.segments,
    required this.onChanged,
  });

  final T value;
  final List<ButtonSegment<T>> segments;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        final wrap = constraints.maxWidth <
            segments.length * MediaQuery.textScalerOf(context).scale(76);
        final color = Theme.of(context).colorScheme.surfaceContainerHighest;
        if (!wrap) {
          return ConnectedButtonGroup<T>(
            segments: segments,
            selected: value,
            color: color,
            onSelected: onChanged,
          );
        }
        return Wrap(spacing: 4, runSpacing: 4, children: [
          for (final segment in segments)
            ConnectedButtonGroup<T>(
              expanded: false,
              segments: [segment],
              selected: value,
              color: color,
              onSelected: onChanged,
            ),
        ]);
      });
}

class EditorSegmentedField<T> extends StatelessWidget {
  const EditorSegmentedField({
    super.key,
    required this.label,
    required this.value,
    required this.segments,
    required this.onChanged,
    this.description,
  });

  final String label;
  final T value;
  final List<ButtonSegment<T>> segments;
  final ValueChanged<T> onChanged;
  final String Function(T value)? description;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 8),
          EditorChoiceGroup<T>(
              value: value, segments: segments, onChanged: onChanged),
          if (description != null) ...[
            const SizedBox(height: 8),
            Text(description!(value),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ],
        ],
      );
}

class EditorAnimatedSection extends StatelessWidget {
  const EditorAnimatedSection(
      {super.key, required this.activeKey, required this.child});
  final Object activeKey;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSize(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 250),
        curve: Curves.easeInOutCubicEmphasized,
        alignment: Alignment.topCenter,
        child: KeyedSubtree(key: ValueKey<Object>(activeKey), child: child),
      );
}

class EditorSubheader extends StatelessWidget {
  const EditorSubheader({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 12),
        child: Text(label,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w600)),
      );
}
