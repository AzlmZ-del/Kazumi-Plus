import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/services/backup/local_backup_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/storage/bangumi_interest_store.dart';
import 'package:kazumi/modules/bangumi/bangumi_interest.dart';
import 'package:kazumi/services/sync/bangumi_sync_service.dart';
import 'package:kazumi/services/sync/bangumi_web_session.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  late Directory dir;
  late PathProviderPlatform original;

  setUpAll(() async {
    final root = await Directory('tmp').create(recursive: true);
    dir = await root.createTemp('kazumi_cred_restore_');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(dir.path);
    Hive.init(dir.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = original;
    await dir.delete(recursive: true);
  });

  group('credential restore resets cached login state', () {
    for (final token in ['invalid-restored-token', '']) {
      test('restored credentials invalidate old reviews without reconnect: $token', () async {
        await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, true);
        final store = BangumiInterestStore.instance;
        await store.setAccount('old-account');
        final review = BangumiInterest.mergeLocalSubmission(
          rate: 9, comment: 'Old account review', tags: [],
        );
        await store.begin(42).commit({42: review});
        final oldSession = store.session;
        final pendingWrite = store.begin(42);
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, token);

        final reload = BangumiSyncService().reloadAfterRestore();
        expect(oldSession.isActive, isFalse);
        await reload;
        expect(store.get(42), isNull);
        await pendingWrite.commit({42: review});
        expect(store.get(42), isNull);
        expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken), token);
        expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
      });
    }

    test('BangumiSyncService drops its verified state and notifies', () async {
      final service = BangumiSyncService();
      var notified = 0;
      void listener() => notified++;
      service.addListener(listener);
      addTearDown(() => service.removeListener(listener));

      await service.reloadAfterRestore();

      // 必须通知一次，页面（ListenableBuilder）才有机会重绘。
      expect(notified, 1);
      expect(service.username, isEmpty);
      expect(service.lastError, isNull);
    });

    test('reloadAfterRestore does not overwrite stored credentials', () async {
      // 恢复流程刚写好的 token 不能被重置逻辑抹掉。
      await GStorage.putSetting(
        SettingsKeys.bangumiAccessToken,
        'restored-token',
      );

      await BangumiSyncService().reloadAfterRestore();

      expect(
        GStorage.getSetting(SettingsKeys.bangumiAccessToken),
        'restored-token',
      );
    });

    for (final connected in [true, false]) {
      test('WebDAV resets connection state from connected=$connected', () {
        final webDav = WebDav()..initialized = connected;
        webDav.markDisconnected();
        expect(webDav.initialized, isFalse);
        expect(webDav.isPinging, isFalse);
        expect(webDav.lastPingError, isNull);
        webDav.markDisconnected();
        expect(webDav.initialized, isFalse);
      });
    }

    test('web session reload clears process-local login state only', () {
      final session = BangumiWebSession();
      // 没有备份 cookie 时必须判定为未登录，而不是沿用旧的 uid。
      session.reloadAfterRestore();

      expect(session.uid, 0);
    });
  });

  test('LocalBackupRestoreResult is unaffected by the credentials change', () {
    const result = LocalBackupRestoreResult(done: ['账号信息'], missing: []);
    expect(result.detail, '账号信息');
  });
}
