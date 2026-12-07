import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bbcode/bbcode_elements.dart';
import 'package:kazumi/bbcode/bbcode_widget.dart';

void main() {
  Future<void> render(WidgetTester tester, String source,
      {TextScaler scaler = TextScaler.noScaling}) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: BBCodeWidget(
      key: UniqueKey(), bbcode: source, textScaler: scaler,
    ))));
  }

  RichText rich(WidgetTester tester, String text) => tester.widget<RichText>(
    find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == text).first);

  void expectClean() {
    expect([bbCodeTag.size, bbCodeTag.color, bbCodeTag.bold,
      bbCodeTag.link, bbCodeTag.img, bbCodeTag.masked, bbCodeTag.quoted,
      bbCodeTag.italic, bbCodeTag.underline, bbCodeTag.strikeThrough],
      everyElement(isNull));
  }

  for (final source in [
    '[size=abc]body[/size]', '[size]body[/size]',
    '[size=-1]body[/size]', '[size=0]body[/size]',
    '[size=999999999999999999999999999999]body[/size]',
    '[color=#zzzzzz]body[/color]', '[color]body[/color]',
    '[color=#-12345]body[/color]',
  ]) {
    testWidgets('invalid style preserves body: $source', (tester) async {
      await render(tester, source);
      expect(tester.takeException(), isNull);
      final span = (rich(tester, 'body').text as TextSpan).children!.single as TextSpan;
      expect(span.style!.fontSize, 14);
      expect(span.style!.color, isNull);
      expectClean();
    });
  }

  testWidgets('valid size and named and hexadecimal colors retain styles', (tester) async {
    for (final (color, expected) in [
      ('red', Colors.red), ('#12ab34', const Color(0xff12ab34)),
      ('#8012ab34', const Color(0x8012ab34)),
    ]) {
      await render(tester, '[b][size=18][color=$color]body[/color][/size][/b]');
      expect(tester.takeException(), isNull);
      final span = (rich(tester, 'body').text as TextSpan).children!.single as TextSpan;
      expect(span.style!.fontSize, 18);
      expect(span.style!.color, expected);
      expect(span.style!.fontWeight, FontWeight.bold);
      expectClean();
    }
  });

  testWidgets('invalid nested size retains outer formatting and isolates comments', (tester) async {
    await render(tester, '[b][size=abc]body[/size][/b]');
    expect(tester.takeException(), isNull);
    final span = (rich(tester, 'body').text as TextSpan).children!.single as TextSpan;
    expect(span.style!.fontWeight, FontWeight.bold);
    expectClean();
    await render(tester, 'next comment');
    expect(tester.takeException(), isNull);
    final next = (rich(tester, 'next comment').text as TextSpan).children!.single as TextSpan;
    expect(next.style!.fontWeight, isNull);
    expectClean();
  });

  testWidgets('unexpected traversal failure shows original text and clears state', (tester) async {
    const source = '[b]prefix[url][/url][/b]';
    await render(tester, source, scaler: TextScaler.linear(1.5));
    expect(tester.takeException(), isNull);
    expect(find.text(source), findsOneWidget);
    expect(tester.widget<Text>(find.text(source)).textScaler!.scale(10), 15);
    expectClean();
    await render(tester, '[i]next[/i]');
    expect(tester.takeException(), isNull);
    final span = (rich(tester, 'next').text as TextSpan).children!.single as TextSpan;
    expect(span.style!.fontStyle, FontStyle.italic);
    expect(span.style!.fontWeight, isNull);
    expectClean();
  });
}
