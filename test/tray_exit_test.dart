import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/dialog/exit_confirmation_dialog.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/services/platform/tray_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('desktop tray uses the platform icon and removes it only once', () async {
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
    expect(calls.map((call) => call.method), [
      'setIcon',
      if (!Platform.isLinux) 'setToolTip',
      'setContextMenu',
    ]);
    final icon = (calls.first.arguments['iconPath'] as String).replaceAll('\\', '/');
    if (Platform.isWindows) {
      expect(icon, endsWith('assets/images/logo/logo_lanczos.ico'));
    } else if (Platform.environment.containsKey('FLATPAK_ID') ||
        Platform.environment.containsKey('SNAP')) {
      expect(icon, endsWith('io.github.Predidit.Kazumi'));
    } else {
      expect(icon, endsWith('assets/images/logo/logo_rounded.png'));
    }
    if (!Platform.isLinux) {
      expect(calls[1].arguments['toolTip'], 'Kazumi Plus');
    }
    await TrayService.dispose();
    expect(calls.last.method, 'destroy');
    final count = calls.length;
    await TrayService.dispose();
    expect(calls, hasLength(count));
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

  testWidgets('dialog offers both actions and defaults to the tray', (tester) async {
    ExitDialogResult? result;
    await open(tester, (value) => result = value);
    expect(find.byType(RadioListTile<ExitDialogAction>), findsNWidgets(2));
    final rows = tester.widgetList<SplitListRow>(find.byType(SplitListRow)).toList();
    expect(rows.first.first, isTrue);
    expect(rows.last.last, isTrue);
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(result!.action, ExitDialogAction.minimizeToTray);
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
