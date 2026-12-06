import 'package:flutter/material.dart';

/// Keeps native steps when idle without the discrete position animation during drags.
class SmoothSteppedSlider extends StatefulWidget {
  const SmoothSteppedSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
    this.onChangeEnd,
  });

  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  State<SmoothSteppedSlider> createState() => _SmoothSteppedSliderState();
}

class _SmoothSteppedSliderState extends State<SmoothSteppedSlider> {
  bool _dragging = false;

  double _snap(double value) {
    final step = (widget.max - widget.min) / widget.divisions;
    return (widget.min + ((value - widget.min) / step).round() * step).clamp(
      widget.min,
      widget.max,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = SliderTheme.of(context);
    // Flutter resolves the new Material track only when year2023 is false.
    // ignore: deprecated_member_use
    final modern = Theme.of(context).useMaterial3 && theme.year2023 == false;
    final SliderTrackShape track =
        theme.trackShape ??
        (modern
            ? const GappedSliderTrackShape()
            : const RoundedRectSliderTrackShape());
    return SliderTheme(
      data: _dragging
          ? theme.copyWith(
              trackShape: _SteppedTrackShape(widget.divisions, track),
            )
          : theme,
      child: Slider(
        value: widget.value,
        min: widget.min,
        max: widget.max,
        divisions: _dragging ? null : widget.divisions,
        showValueIndicator: ShowValueIndicator.never,
        padding: EdgeInsets.zero,
        onChangeStart: (_) => setState(() => _dragging = true),
        onChanged: widget.onChanged,
        onChangeEnd: (value) {
          final snapped = _snap(value);
          widget.onChanged(snapped);
          setState(() => _dragging = false);
          widget.onChangeEnd?.call(snapped);
        },
      ),
    );
  }
}

class _SteppedTrackShape extends SliderTrackShape {
  const _SteppedTrackShape(this.divisions, this.base);

  final int divisions;
  final SliderTrackShape base;

  @override
  bool get isRounded => base.isRounded;

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) => base.getPreferredRect(
    parentBox: parentBox,
    offset: offset,
    sliderTheme: sliderTheme,
    isEnabled: isEnabled,
    isDiscrete: isDiscrete,
  );

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    base.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: true,
      isEnabled: isEnabled,
    );
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: true,
    );
    final ticks = sliderTheme.tickMarkShape!;
    final tickWidth = ticks
        .getPreferredSize(sliderTheme: sliderTheme, isEnabled: isEnabled)
        .width;
    // Match Flutter's native discrete tick positions and density limit.
    final width = track.width - track.height;
    if (width / divisions < 3 * tickWidth) return;
    for (var i = 0; i <= divisions; i++) {
      ticks.paint(
        context,
        Offset(
          track.left + i / divisions * width + track.height / 2,
          track.center.dy,
        ),
        parentBox: parentBox,
        sliderTheme: sliderTheme,
        enableAnimation: enableAnimation,
        textDirection: textDirection,
        thumbCenter: thumbCenter,
        isEnabled: isEnabled,
      );
    }
  }
}
