import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/network/rules_mirror.dart';
import 'package:kazumi/services/network/rules_mirror_probe.dart';

void main() {
  test('slow mirrors have a longer probe timeout', () {
    for (final mode in RulesMirror.values) {
      final expected = switch (mode) {
        RulesMirror.ghProxyCn => const Duration(seconds: 15),
        RulesMirror.ghProxyNet => const Duration(seconds: 8),
        _ => RulesMirrorProbe.timeout,
      };
      expect(mode.probeTimeout, expected, reason: mode.name);
    }
  });

  group('RulesMirrorProbeResult json', () {
    for (final ms in [396, 9533]) {
      test('preserves the measured latency of $ms ms', () {
        final original = RulesMirrorProbeResult(
          mode: RulesMirror.ghProxy,
          latency: Duration(milliseconds: ms),
          reachable: true,
        );
        final restored = RulesMirrorProbeResult.fromJson(original.toJson());
        expect(restored!.mode, original.mode);
        expect(restored.latency, original.latency);
        expect(restored.label, '$ms ms');
        expect(restored.reachable, isTrue);
        expect(restored.notApplicable, isFalse);
      });
    }

    test('round-trips the not-applicable flag', () {
      const original = RulesMirrorProbeResult(
        mode: RulesMirror.gitcode,
        latency: Duration(milliseconds: 12),
        reachable: true,
        notApplicable: true,
      );

      final restored = RulesMirrorProbeResult.fromJson(original.toJson());

      expect(restored!.notApplicable, isTrue);
      expect(restored.label, '对当前仓库不生效');
    });

    test('keeps unavailable results unavailable', () {
      const original = RulesMirrorProbeResult(
        mode: RulesMirror.ghfast,
        latency: Duration(milliseconds: 1500),
        reachable: false,
      );

      final restored = RulesMirrorProbeResult.fromJson(original.toJson());

      expect(restored!.reachable, isFalse);
      // 失败也报真实耗时，不再用「不可用」这种模糊说法。
      expect(restored.label, '1500 ms 无响应');
    });

    test('rejects malformed cache entries instead of throwing', () {
      for (final raw in <Object?>[
        null,
        'text',
        <String, dynamic>{},
        {'mode': 'nope', 'ms': 1, 'reachable': true},
        {'mode': 'ghProxy', 'ms': '1', 'reachable': true},
        {'mode': 'ghProxy', 'ms': 1, 'reachable': 'yes'},
      ]) {
        expect(RulesMirrorProbeResult.fromJson(raw), isNull);
      }
    });
  });
}
