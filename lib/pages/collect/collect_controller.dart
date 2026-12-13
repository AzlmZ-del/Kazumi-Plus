import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/collect/collect_rating.dart';
import 'package:kazumi/modules/collect/collect_type.dart';
import 'package:kazumi/services/sync/bangumi_sync_service.dart';
import 'package:kazumi/services/sync/bangumi_web_session.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/storage/bangumi_interest_store.dart';
import 'package:kazumi/services/sync/webdav.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:mobx/mobx.dart';
import 'package:kazumi/services/logging/logger.dart';

part 'collect_controller.g.dart';

enum _BangumiDeleteSyncAction {
  deleteLocalOnly,
  markAbandoned,
  openWeb,
  cancel,
}

enum _BangumiCollectSyncResult { proceed, cookie, localOnly, cancelled }

class CollectController = _CollectController with _$CollectController;

abstract class _CollectController with Store {
  _CollectController(this._collectCrudRepository);

  final ICollectCrudRepository _collectCrudRepository;

  @observable
  ObservableList<CollectedBangumi> collectibles =
      ObservableList<CollectedBangumi>();

  Map<int, String?> get ratingLabels => {
    for (final entry in collectibles)
      entry.bangumiItem.id: collectRatingLabel(
        entry.bangumiItem,
        interest: BangumiInterestStore.instance.get(entry.bangumiItem.id),
      ),
  };

  void loadCollectibles() {
    collectibles.clear();
    collectibles.addAll(_collectCrudRepository.getAllCollectibles());
  }

  int getCollectType(BangumiItem bangumiItem) {
    return _collectCrudRepository.getCollectType(bangumiItem.id);
  }

  @action
  Future<void> addCollect(BangumiItem bangumiItem, {type = 1}) async {
    if (type == 0) {
      await deleteCollect(bangumiItem);
      return;
    }

    await _saveCollectStatus(bangumiItem, type, allowLocalFallback: true);
  }

  Future<void> _saveCollectStatus(
    BangumiItem bangumiItem,
    int type, {
    required bool allowLocalFallback,
  }) async {
    final syncResult = await _syncBangumiCollectIfEnabled(
      bangumiItem.id,
      type,
      allowLocalFallback: allowLocalFallback,
    );
    if (syncResult == _BangumiCollectSyncResult.cancelled) {
      return;
    }

    final int currentCollectType = getCollectType(bangumiItem);
    final int collectChangeAction = currentCollectType == 0 ? 1 : 2;

    await _collectCrudRepository.addCollectible(bangumiItem, type);
    await GStorage.appendCollectChange(
      bangumiId: bangumiItem.id,
      action: collectChangeAction,
      type: type,
    );
    loadCollectibles();
    if (syncResult == _BangumiCollectSyncResult.cookie) {
      KazumiDialog.showToast(
        message: BangumiSyncService().describeSyncSuccess(),
      );
    } else if (syncResult == _BangumiCollectSyncResult.localOnly) {
      final reason = BangumiSyncService().lastError;
      final credential = BangumiSyncService().describeCredentialForSync();
      KazumiDialog.showToast(
        message: reason == null
            ? '$credential，本次仅保存到本地'
            : '$credential，本次仅保存到本地：$reason',
      );
    }
  }

  @action
  Future<void> deleteCollect(BangumiItem bangumiItem) async {
    final bool webSyncEnable = GStorage.getSetting(
      SettingsKeys.bangumiSyncEnable,
    );
    // Keep the same feedback as adding or editing a collection: the progress
    // toast is gated by the sync-result toggle, and the final outcome (removed /
    // local only / login expired) always gets one toast instead of staying silent.
    final bool showProgressToast = GStorage.getSetting(
      SettingsKeys.bangumiImmediateSyncToastEnable,
    );
    if (webSyncEnable) {
      final session = BangumiWebSession();
      if (session.hasStoredCookie) {
        if (showProgressToast) {
          KazumiDialog.showToast(message: '正在同步删除 Bangumi 收藏…');
        }
        final result = await _deleteBangumiCollectRemotely(
          session,
          bangumiItem.id,
        );
        if (result == BangumiWebDeleteResult.deleted ||
            result == BangumiWebDeleteResult.notCollected) {
          await _deleteCollectLocally(bangumiItem);
          KazumiDialog.showToast(message: '已同步删除 Bangumi 收藏');
          return;
        }
        if (result == BangumiWebDeleteResult.expired) {
          KazumiDialog.showToast(message: '网页登录已失效，请在设置中重新登录后重试');
        }
      }
    }

    final action = await _resolveBangumiDeleteSyncAction(bangumiItem);
    switch (action) {
      case _BangumiDeleteSyncAction.markAbandoned:
        await _saveCollectStatus(
          bangumiItem,
          CollectType.abandoned.value,
          allowLocalFallback: false,
        );
        return;

      case _BangumiDeleteSyncAction.openWeb:
        await _deleteCollectLocally(bangumiItem);
        KazumiDialog.showToast(message: '已取消追番');
        await _openBangumiSubjectPage(bangumiItem.id);
        return;

      case _BangumiDeleteSyncAction.deleteLocalOnly:
        await _deleteCollectLocally(bangumiItem);
        KazumiDialog.showToast(message: '已取消追番');
        return;

      case _BangumiDeleteSyncAction.cancel:
      case null:
        return;
    }
  }

  Future<BangumiWebDeleteResult> _deleteBangumiCollectRemotely(
    BangumiWebSession session,
    int bangumiId,
  ) async {
    try {
      return await session.deleteCollection(bangumiId);
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'Bangumi: web delete failed. bangumiId=$bangumiId',
        error: e,
        stackTrace: stackTrace,
      );
      return BangumiWebDeleteResult.failed;
    }
  }

  Future<void> _deleteCollectLocally(BangumiItem bangumiItem) async {
    await _collectCrudRepository.deleteCollectible(bangumiItem.id);
    await GStorage.appendCollectChange(
      bangumiId: bangumiItem.id,
      action: 3,
      type: 5,
    );
    loadCollectibles();
  }

  Future<_BangumiDeleteSyncAction?> _resolveBangumiDeleteSyncAction(
    BangumiItem bangumiItem,
  ) async {
    final bool syncEnable = GStorage.getSetting(SettingsKeys.bangumiSyncEnable);
    if (!syncEnable) {
      return _BangumiDeleteSyncAction.deleteLocalOnly;
    }

    return KazumiDialog.show<_BangumiDeleteSyncAction>(
      clickMaskDismiss: true,
      builder: (context) => AlertDialog(
        title: const Text('无法删除 Bangumi 收藏'),
        content: const Text(
          '删除远端收藏需要在「设置 - 追番同步 - 网页登录」里登录 bgm.tv。'
          '未登录时您可以选择把本地和远端标记为“抛弃”，或者仅删除本地收藏并打开网页后手动删除 Bangumi 数据。',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(context).pop(_BangumiDeleteSyncAction.cancel);
            },
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(context).pop(_BangumiDeleteSyncAction.openWeb);
            },
            child: const Text('打开网页'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(context).pop(_BangumiDeleteSyncAction.markAbandoned);
            },
            child: const Text('标记为抛弃'),
          ),
        ],
      ),
    );
  }

  Future<void> _openBangumiSubjectPage(int bangumiId) async {
    final url = Uri.parse('https://bangumi.tv/subject/$bangumiId');
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
      return;
    }
    KazumiDialog.showToast(message: '无法打开 Bangumi 网页');
  }

  Future<_BangumiCollectSyncResult> _syncBangumiCollectIfEnabled(
    int bangumiId,
    int localType, {
    required bool allowLocalFallback,
  }) async {
    final bool syncEnable = GStorage.getSetting(SettingsKeys.bangumiSyncEnable);
    final bool showImmediateSyncToast = GStorage.getSetting(
      SettingsKeys.bangumiImmediateSyncToastEnable,
    );

    if (!syncEnable) {
      return _BangumiCollectSyncResult.proceed;
    }

    final bangumi = BangumiSyncService();
    try {
      if (showImmediateSyncToast) {
        KazumiDialog.showToast(message: '正在同步到 Bangumi...');
      }
      final BangumiCollectSyncResult result;
      if (allowLocalFallback) {
        result = await bangumi.syncCollectibleWithFallback(
          bangumiId,
          localType,
        );
      } else {
        final synced = await bangumi.syncCollectibleWhenIdle(
          bangumiId,
          localType,
        );
        result = synced
            ? BangumiCollectSyncResult.token
            : BangumiCollectSyncResult.failed;
      }
      if (result == BangumiCollectSyncResult.localOnly) {
        return _BangumiCollectSyncResult.localOnly;
      }
      if (result == BangumiCollectSyncResult.cookie) {
        return _BangumiCollectSyncResult.cookie;
      }
      if (result == BangumiCollectSyncResult.failed) {
        KazumiDialog.showToast(
          message: '${bangumi.syncCredentialLabel}同步到 Bangumi 失败，已取消本次状态修改',
        );
        KazumiLogger().w(
          'Bangumi: immediate collect sync did not complete. bangumiId=$bangumiId, type=$localType',
        );
        return _BangumiCollectSyncResult.cancelled;
      }
      if (showImmediateSyncToast) {
        KazumiDialog.showToast(message: bangumi.describeSyncSuccess());
      }
      return _BangumiCollectSyncResult.proceed;
    } catch (e, stackTrace) {
      KazumiDialog.showToast(
        message:
            '${bangumi.syncCredentialLabel}同步到 Bangumi 失败，已取消本次状态修改：'
            '${BangumiSyncService.describeError(e)}',
      );
      KazumiLogger().e(
        'Bangumi: immediate collect sync failed. bangumiId=$bangumiId, type=$localType',
        error: e,
        stackTrace: stackTrace,
      );
      return _BangumiCollectSyncResult.cancelled;
    }
  }

  Future<void> updateLocalCollect(BangumiItem bangumiItem) async {
    await _collectCrudRepository.updateCollectible(bangumiItem);
    loadCollectibles();
  }

  void _reportSyncError(
    String message,
    ValueChanged<String> onError, {
    Object? error,
  }) {
    if (error != null) {
      KazumiLogger().e(message, error: error);
    }
    onError(message);
  }

  Future<bool> _connectWebDav(ValueChanged<String> onError) async {
    final bool webDavCollectEnable = GStorage.getSetting(
      SettingsKeys.webDavEnableCollect,
    );
    if (!webDavCollectEnable) {
      _reportSyncError('请开启 WebDAV 收藏列表同步', onError);
      return false;
    }
    if (!WebDav().initialized) {
      _reportSyncError('WebDAV 未连接，请检查配置', onError);
      return false;
    }
    try {
      await WebDav().ping();
    } catch (e) {
      _reportSyncError('WebDAV 连接失败，请检查网络或配置', onError, error: e);
      return false;
    }
    return true;
  }

  Future<bool> syncCollectibles({required ValueChanged<String> onError}) async {
    if (!await _connectWebDav(onError)) return false;
    try {
      await WebDav().syncCollectibles();
    } catch (e) {
      _reportSyncError('WebDAV 同步失败，请检查连接', onError, error: e);
      return false;
    }
    loadCollectibles();
    return true;
  }

  // Upload without merging again after Bangumi updates the local collection.
  Future<bool> uploadCollectiblesToWebDav({
    required ValueChanged<String> onError,
  }) async {
    if (!await _connectWebDav(onError)) return false;
    try {
      await WebDav().updateCollectibles();
    } catch (e) {
      _reportSyncError('WebDAV 回传失败，请检查连接', onError, error: e);
      return false;
    }
    return true;
  }

  Future<void> migrateCollect() async {
    final favorites = _collectCrudRepository.getFavorites();
    if (favorites.isNotEmpty) {
      int count = 0;
      for (BangumiItem bangumiItem in favorites) {
        // Migration must work before Bangumi is initialized.
        final int currentCollectType = getCollectType(bangumiItem);
        final int collectChangeAction = currentCollectType == 0 ? 1 : 2;
        await _collectCrudRepository.addCollectible(bangumiItem, 1);
        await GStorage.appendCollectChange(
          bangumiId: bangumiItem.id,
          action: collectChangeAction,
          type: 1,
        );
        count++;
      }
      await _collectCrudRepository.clearFavorites();
      loadCollectibles();
      KazumiLogger().d(
        'GStorage: detected $count uncategorized favorites, migrated to collectibles',
      );
    }
  }

  Future<bool> syncCollectiblesBangumi({
    required void Function(String message, int current, int total) onProgress,
    required ValueChanged<String> onError,
  }) async {
    final bool syncEnable = GStorage.getSetting(SettingsKeys.bangumiSyncEnable);
    if (!syncEnable) {
      _reportSyncError('请开启 Bangumi 同步', onError);
      return false;
    }

    try {
      await BangumiSyncService().syncCollectibles(onProgress: onProgress);
    } catch (e) {
      _reportSyncError(BangumiSyncService.describeError(e), onError, error: e);
      return false;
    }
    loadCollectibles();
    return true;
  }
}
