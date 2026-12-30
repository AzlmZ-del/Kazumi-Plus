import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/pages/settings/sync/local_backup_cards.dart';
import 'package:kazumi/pages/settings/sync/webdav_sync_page.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/services/backup/local_backup_items.dart';
import 'package:kazumi/services/backup/local_backup_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/danmaku_shield_sync_service.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _RecordingBackup extends LocalBackupService {
  _RecordingBackup(super.repository);

  Set<LocalBackupSection>? restoredSections;

  @override
  bool get supportsCustomDirectory => true;

  @override
  Future<LocalBackupRestoreResult> restore({
    String? sourceDirectory,
    Set<LocalBackupSection>? sections,
  }) async {
    restoredSections = sections;
    return const LocalBackupRestoreResult(done: ['观看记录'], missing: []);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late PathProviderPlatform original;
  late _RecordingBackup backup;
  late DanmakuShieldSyncService shieldSync;

  setUpAll(() async {
    Logger.level = Level.off;
    dir = await Directory.systemTemp.createTemp('kazumi-toggle-rows-');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(dir.path);
    Hive.init(dir.path);
    await GStorage.init();
    final repository = DanmakuShieldRepository();
    backup = _RecordingBackup(repository);
    shieldSync = DanmakuShieldSyncService(repository, WebDav());
    bootstrapModule(createModule(register: (c) {
      c.addInstance<LocalBackupService>(backup);
    }));
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = original;
    await dir.delete(recursive: true);
  });

  Future<void> verifyToggle(WidgetTester tester, Widget page,
      String title, SettingKey<bool> key, String? expand) async {
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => GStorage.putSetting(key, false));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: page)));
    await tester.pumpAndSettle();
    if (expand != null) {
      await tester.tap(find.text(expand));
      await tester.pumpAndSettle();
    }
    final tile = find.ancestor(of: find.text(title),
        matching: find.byType(SettingsTile)).first;
    await tester.ensureVisible(tile);
    await tester.runAsync(() async {
      await tester.tap(find.descendant(of: tile, matching: find.text(title)));
      await Hive.box<dynamic>('setting').flush();
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    expect(GStorage.getSetting(key), isTrue, reason: '$title row must enable');
    await tester.runAsync(() async {
      await tester.tap(find.descendant(of: tile, matching: find.text(title)));
      await Hive.box<dynamic>('setting').flush();
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    expect(GStorage.getSetting(key), isFalse, reason: '$title row must disable');
    await tester.runAsync(() async {
      await tester.tap(find.descendant(of: tile, matching: find.byType(Switch)));
      await Hive.box<dynamic>('setting').flush();
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    expect(GStorage.getSetting(key), isTrue, reason: '$title switch must enable');
    await tester.runAsync(() async {
      await tester.tap(find.descendant(of: tile, matching: find.byType(Switch)));
      await Hive.box<dynamic>('setting').flush();
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    expect(GStorage.getSetting(key), isFalse, reason: '$title switch must disable');
    await tester.pumpWidget(const SizedBox.shrink());
  }

  for (final (title, key) in [
    ('观看记录', SettingsKeys.webDavEnableHistory),
    ('收藏列表', SettingsKeys.webDavEnableCollect),
    ('弹幕屏蔽词', SettingsKeys.webDavEnableDanmakuShield),
    ('用户凭据', SettingsKeys.webDavEnableCredentials),
  ]) {
    testWidgets('WebDAV $title row and switch toggle both ways', (tester) async {
      await tester.runAsync(() => GStorage.putSetting(SettingsKeys.webDavEnable, true));
      await verifyToggle(tester, WebDavSyncPage(danmakuShieldSync: shieldSync),
          title, key, '启用 WebDAV');
    });
  }

  testWidgets('disabled WebDAV content ignores row and switch gestures', (tester) async {
    await tester.runAsync(() async {
      await GStorage.putSetting(SettingsKeys.webDavEnable, false);
      await GStorage.putSetting(SettingsKeys.webDavEnableHistory, false);
    });
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(home: WebDavSyncPage(danmakuShieldSync: shieldSync)));
    await tester.tap(find.text('启用 WebDAV'));
    await tester.pumpAndSettle();
    final tile = find.ancestor(of: find.text('观看记录'), matching: find.byType(SettingsTile)).first;
    final switchFinder = find.descendant(of: tile, matching: find.byType(Switch));
    expect(tester.widget<Switch>(switchFinder).onChanged, isNull);
    await tester.tap(find.descendant(of: tile, matching: find.text('观看记录')));
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    expect(GStorage.getSetting(SettingsKeys.webDavEnableHistory), isFalse);
  });

  for (final item in localBackupItems) {
    testWidgets('local backup ${item.title} row and switch toggle both ways', (tester) async {
      await tester.runAsync(() async {
        await GStorage.putSetting(SettingsKeys.localBackupEnable, true);
        await GStorage.putSetting(SettingsKeys.localBackupFollowWebDav, false);
      });
      await verifyToggle(tester, const SingleChildScrollView(child: LocalBackupSettingsCard()),
          item.title, item.localKey, '启用本地备份');
    });
  }

  for (final (enabled, selected, follow) in [
    (true, true, false),
    (true, true, true),
    (true, false, false),
    (false, true, false),
  ]) {
    testWidgets(
      'restore confirms its scope (enabled=$enabled, selected=$selected, follow=$follow)',
      (tester) async {
        backup.restoredSections = null;
        tester.view.physicalSize = const Size(1000, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          await GStorage.putSetting(SettingsKeys.localBackupDirectory, 'fixture-backup');
          await GStorage.putSetting(SettingsKeys.localBackupEnable, enabled);
          await GStorage.putSetting(SettingsKeys.localBackupFollowWebDav, follow);
          await GStorage.putSetting(SettingsKeys.webDavEnable, false);
          for (final item in localBackupItems) {
            final selectHistory = selected && item.section == LocalBackupSection.history;
            await GStorage.putSetting(item.localKey, selectHistory && !follow);
            final webDavKey = item.webDavKey;
            if (webDavKey != null) {
              await GStorage.putSetting(webDavKey, selectHistory && follow);
            }
          }
        });
        await tester.pumpWidget(const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: LocalBackupSettingsCard()),
          ),
        ));
        if (enabled) {
          await tester.tap(find.text('启用本地备份'));
        }
        await tester.pumpAndSettle();
        final restoreAll = !enabled || !selected;
        final restore = find.text('从本地恢复数据');
        await tester.ensureVisible(restore);
        await tester.tap(restore);
        await tester.pumpAndSettle();
        expect(find.text(restoreAll ? '恢复全部内容？' : '恢复已选内容？'), findsOneWidget);
        expect(find.textContaining('备份目录：fixture-backup'), findsOneWidget);
        expect(
          find.textContaining(restoreAll
              ? '恢复范围：观看记录、收藏列表、弹幕屏蔽词、用户凭据、应用设置'
              : '恢复范围：观看记录'),
          findsOneWidget,
        );
        expect(backup.restoredSections, isNull);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(backup.restoredSections, isNull);

        await tester.tap(restore);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认恢复'));
        await tester.pumpAndSettle();
        expect(
          backup.restoredSections,
          restoreAll
              ? LocalBackupSection.values.toSet()
              : {LocalBackupSection.history},
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('follow WebDAV row and switch toggle both ways', (tester) async {
    await tester.runAsync(() => GStorage.putSetting(SettingsKeys.localBackupEnable, true));
    await verifyToggle(tester, const SingleChildScrollView(child: LocalBackupSettingsCard()),
        '跟随同步', SettingsKeys.localBackupFollowWebDav, '启用本地备份');
  });


}
