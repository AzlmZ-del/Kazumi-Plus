import 'package:flutter/material.dart';
import 'package:kazumi/bean/widget/connected_button_group.dart';
import 'package:kazumi/pages/plugin_editor/rule_management_widgets.dart';

class EditorTextField extends StatefulWidget {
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

  /// Null fixes the height; otherwise explicit newlines grow it up to [maxLines].
  final int? minLines;

  @override
  State<EditorTextField> createState() => _EditorTextFieldState();
}

class _EditorTextFieldState extends State<EditorTextField> {
  final _focusNode = FocusNode();

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.label, style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        Semantics(label: widget.label, child: _buildField(context, theme)),
        if (widget.helper != null) ...[
          const SizedBox(height: 6),
          Text(
            widget.helper!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildField(BuildContext context, ThemeData theme) {
    final field = TextField(
      controller: widget.controller,
      focusNode: _focusNode,
      maxLines: widget.maxLines,
      minLines: widget.minLines,
      autocorrect: false,
      enableSuggestions: false,
      // Only the fixed-height script editor uses a monospace typeface.
      style: widget.minLines == null && widget.maxLines > 1
          ? theme.textTheme.bodyMedium?.copyWith(fontFamily: 'monospace')
          : null,
      decoration: widget.minLines == null
          ? ruleInputDecoration(context, hint: widget.hint)
          : InputDecoration.collapsed(hintText: widget.hint),
    );
    if (widget.minLines == null) return field;
    return ListenableBuilder(
      listenable: _focusNode,
      builder: (context, child) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _focusNode.requestFocus,
        child: InputDecorator(
          decoration: ruleInputDecoration(context).copyWith(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          ),
          isFocused: _focusNode.hasFocus,
          child: child,
        ),
      ),
      // Natural width prevents soft wrapping; only the text scrolls inside the decoration.
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: IntrinsicWidth(child: field),
            ),
          ),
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
