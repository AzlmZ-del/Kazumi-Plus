import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/settings/network_mirror_settings.dart';
import 'package:kazumi/services/network/rules_mirror.dart';
import 'package:kazumi/services/storage/storage.dart';

void main() {
  const modes = [RulesMirror.direct, RulesMirror.gitcode];
  for (final probeEnabled in [false, true]) {
    testWidgets('acceleration options with probe=$probeEnabled', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => selectAccelerationMode<RulesMirror>(
                  context,
                  title: '测试',
                  current: RulesMirror.direct,
                  modes: modes,
                  setting: SettingsKeys.rulesMirror,
                  probe: !probeEnabled
                      ? null
                      : (onResult, {bool force = false}) async {
                          for (final mode in modes) {
                            onResult(
                              AccelerationProbe(
                                mode: mode,
                                label: '396 ms',
                                latencyMillis: 396,
                              ),
                            );
                          }
                        },
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('测试'), findsOneWidget);
      expect(find.textContaining('测速中'), findsNothing);
      expect(
        find.byIcon(Icons.bolt_rounded),
        probeEnabled ? findsOneWidget : findsNothing,
      );
      final theme = Theme.of(tester.element(find.text('测试'))).textTheme;
      final suffix = probeEnabled ? ' · 396 ms' : '';
      for (final mode in modes) {
        final title = tester.widget<Text>(find.text(mode.label));
        final subtitle = tester.widget<Text>(
          find.text('${mode.description}$suffix'),
        );
        expect(title.style?.fontSize, theme.titleMedium?.fontSize);
        expect(title.style?.fontWeight, theme.titleMedium?.fontWeight);
        expect(subtitle.style?.fontSize, theme.bodySmall?.fontSize);
        expect(
          title.style!.fontWeight!.value,
          greaterThan(subtitle.style!.fontWeight!.value),
        );
      }
      final row = find.byType(RadioListTile<RulesMirror>).first;
      expect(tester.getSize(row).height, inClosedOpenRange(48, 72));
    });
  }
}
