import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/settings/smooth_stepped_slider.dart';

class _RecordingTicks extends RoundSliderTickMarkShape {
  _RecordingTicks() : super(tickMarkRadius: 2);
  final centers = <Offset>[];
  Offset? lastThumbCenter;

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    required bool isEnabled,
  }) {
    centers.add(center);
    lastThumbCenter = thumbCenter;
    super.paint(
      context,
      center,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      isEnabled: isEnabled,
    );
  }
}

Widget _host(Widget child, {SliderTickMarkShape? ticks, bool modern = true}) =>
    MaterialApp(
      theme: ThemeData(
        sliderTheme: SliderThemeData(
          // ignore: deprecated_member_use
          year2023: !modern,
          tickMarkShape: ticks,
        ),
      ),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 360,
            child: RepaintBoundary(
              key: const ValueKey('capture'),
              child: child,
            ),
          ),
        ),
      ),
    );

void main() {
  for (final modern in [true, false]) {
    testWidgets('idle appearance matches native slider (modern=$modern)', (
      tester,
    ) async {
      Future<List<int>> pixels(Widget slider) async {
        await tester.pumpWidget(_host(slider, modern: modern));
        await tester.pumpAndSettle();
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('capture')),
        );
        return (await tester.runAsync(() async {
          final image = await boundary.toImage();
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          image.dispose();
          return data!.buffer.asUint8List();
        }))!;
      }

      final native = await pixels(
        Slider(
          value: 1,
          min: .25,
          max: 3,
          divisions: 11,
          padding: EdgeInsets.zero,
          showValueIndicator: ShowValueIndicator.never,
          onChanged: (_) {},
        ),
      );
      final smooth = await pixels(
        SmoothSteppedSlider(
          value: 1,
          min: .25,
          max: 3,
          divisions: 11,
          onChanged: (_) {},
        ),
      );
      expect(smooth, native);
    });
  }

  for (final direction in TextDirection.values) {
    testWidgets(
      'continuous drag retains ticks and snaps on release $direction',
      (tester) async {
        var value = 1.0;
        final saved = <double>[];
        final ticks = _RecordingTicks();
        await tester.pumpWidget(
          _host(
            Directionality(
              textDirection: direction,
              child: StatefulBuilder(
                builder: (context, setState) => SmoothSteppedSlider(
                  value: value,
                  min: .25,
                  max: 3,
                  divisions: 11,
                  onChanged: (next) => setState(() => value = next),
                  onChangeEnd: saved.add,
                ),
              ),
            ),
            ticks: ticks,
          ),
        );
        await tester.pumpAndSettle();
        final nativeTicks = List<Offset>.of(ticks.centers.take(12));
        expect(nativeTicks, hasLength(12));
        final rect = tester.getRect(find.byType(Slider));
        final startX = direction == TextDirection.ltr ? 100.0 : 260.0;
        final gesture = await tester.startGesture(
          Offset(rect.left + startX, rect.center.dy),
        );
        await tester.pump();
        ticks.centers.clear();
        await gesture.moveTo(Offset(rect.left + 213, rect.center.dy));
        await tester.pump();
        expect(tester.widget<Slider>(find.byType(Slider)).divisions, isNull);
        expect((value * 4 - (value * 4).round()).abs(), greaterThan(.01));
        expect(ticks.centers, containsAll(nativeTicks));
        expect(ticks.lastThumbCenter!.dx, closeTo(213, .01));
        expect(saved, isEmpty);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(saved, hasLength(1));
        expect(value * 4, closeTo((value * 4).round(), .000001));
        expect(tester.widget<Slider>(find.byType(Slider)).divisions, 11);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('keyboard keeps native one-step changes and saves them', (
    tester,
  ) async {
    var value = 1.0;
    final saved = <double>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => SmoothSteppedSlider(
            value: value,
            min: .25,
            max: 3,
            divisions: 11,
            onChanged: (next) => setState(() => value = next),
            onChangeEnd: saved.add,
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(value, 1.25);
    expect(saved, [1.25]);
  });

  testWidgets('accessibility adjustments keep native steps and save', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var value = 1.0;
    final saved = <double>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => SmoothSteppedSlider(
            value: value,
            min: .25,
            max: 3,
            divisions: 11,
            onChanged: (next) => setState(() => value = next),
            onChangeEnd: saved.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    SemanticsNode? adjustable;
    void visit(SemanticsNode node) {
      if (node.getSemanticsData().hasAction(ui.SemanticsAction.increase)) {
        adjustable = node;
      }
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(tester.getSemantics(find.byType(Slider)));
    expect(adjustable, isNotNull);
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      adjustable!.id,
      ui.SemanticsAction.increase,
    );
    await tester.pumpAndSettle();
    semantics.dispose();
    expect(value, 1.25);
    expect(saved, [1.25]);
  });
}
