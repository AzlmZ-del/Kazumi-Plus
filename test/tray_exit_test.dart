import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/dialog/exit_confirmation_dialog.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/services/platform/tray_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('tray support excludes Linux and mobile platforms', () {
    expect(TrayService.isSupported, Platform.isWindows || Platform.isMacOS);
  });

  test('initialization and disposal obey platform support and icon ownership', () async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('tray_manager');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await TrayService.dispose();
    expect(calls, isEmpty);
    await TrayService.initialize();
    if (TrayService.isSupported) {
      expect(calls.map((call) => call.method), ['setIcon', 'setToolTip', 'setContextMenu']);
      expect(calls[1].arguments['toolTip'], 'Kazumi Plus');
      await TrayService.dispose();
      expect(calls.last.method, 'destroy');
      final count = calls.length;
      await TrayService.dispose();
      expect(calls, hasLength(count));
    } else {
      await TrayService.dispose();
      expect(calls, isEmpty);
    }
  });

  Future<void> open(WidgetTester tester, ValueChanged<ExitDialogResult?> result) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Scaffold(body: TextButton(onPressed: () async {
        result(await showDialog<ExitDialogResult>(context: context,
            builder: (_) => const ExitConfirmationDialog()));
      }, child: const Text('open')));
    })));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('dialog offers only supported actions and a valid default', (tester) async {
    ExitDialogResult? result;
    await open(tester, (value) => result = value);
    expect(find.byType(RadioListTile<ExitDialogAction>),
        findsNWidgets(TrayService.isSupported ? 2 : 1));
    final rows = tester.widgetList<SplitListRow>(find.byType(SplitListRow)).toList();
    expect(rows.first.first, isTrue);
    expect(rows.last.last, isTrue);
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(result!.action, TrayService.isSupported
        ? ExitDialogAction.minimizeToTray : ExitDialogAction.exit);
    expect(result!.rememberChoice, isFalse);
  });

  testWidgets('exit selection returns remembered choice', (tester) async {
    ExitDialogResult? result;
    await open(tester, (value) => result = value);
    await tester.tap(find.text('退出 Kazumi Plus'));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(result!.action, ExitDialogAction.exit);
    expect(result!.rememberChoice, isTrue);
  });

  testWidgets('cancel does not select an exit action', (tester) async {
    var completed = false;
    ExitDialogResult? result;
    await open(tester, (value) { completed = true; result = value; });
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(completed, isTrue);
    expect(result, isNull);
  });
}
