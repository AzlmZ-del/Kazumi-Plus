import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/collect/collect_sync_merger.dart';
import 'package:kazumi/modules/collect/collect_type.dart';
import 'package:kazumi/modules/collect/collect_type_mapper.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/modules/bangumi/sync_priority.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/sync/bangumi_web_session.dart';
import 'package:kazumi/utils/async_serial_queue.dart';

enum BangumiCollectSyncResult { token, cookie, localOnly, failed }

class BangumiSyncService extends ChangeNotifier {
  String _username = '';
  String get username => initialized ? _username : '';

  String? _verifiedToken;
  bool get initialized =>
      _verifiedToken != null && _verifiedToken == _configuredToken;

  bool _isConnecting = false;
  bool get isConnecting => _isConnecting;
  bool _checkingWeb = false;
  bool get isCheckingToken => _isConnecting && !_checkingWeb;
  bool get isCheckingWebSession => _isConnecting && _checkingWeb;

  // Keep credential-bound results so status readers never initiate verification.
  ({String token, bool valid, String? error})? _tokenValidation;
  ({String cookie, String token, bool valid, String? error})? _webValidation;

  ({bool valid, String? error})? get tokenValidation {
    final result = _tokenValidation;
    if (result == null || result.token != _configuredToken) return null;
    return (valid: result.valid, error: result.error);
  }

  ({bool valid, String? error})? get webValidation {
    final result = _webValidation;
    if (result == null ||
        result.cookie != _cookie ||
        result.token != _configuredToken) {
      return null;
    }
    return (valid: result.valid, error: result.error);
  }

  String? _lastError;
  String? get lastError => _lastError;

  final _operations = AsyncSerialQueue();
  final BangumiWebSession? _webSession;

  late final BangumiWebSession _session = _webSession ?? BangumiWebSession();
  String get _cookie => GStorage.getSetting(SettingsKeys.bangumiWebCookie);
  String? _checkedCookie;
  String? _checkedForToken;
  bool get usingWebSession =>
      _checkedCookie != null &&
      _checkedCookie == _cookie &&
      _checkedForToken == _configuredToken;
  bool get hasSyncCredentials =>
      _configuredToken.isNotEmpty || _cookie.isNotEmpty;

  void webCredentialsChanged() {
    _checkedCookie = null;
    _checkedForToken = null;
    _webValidation = null;
    notifyListeners();
  }

  String get _configuredToken =>
      GStorage.getSetting(SettingsKeys.bangumiAccessToken).trim();

  BangumiSyncService._internal() : _webSession = null;

  @visibleForTesting
  BangumiSyncService.forTesting(this._webSession);

  static final BangumiSyncService _instance = BangumiSyncService._internal();
  factory BangumiSyncService() => _instance;

  @visibleForTesting
  void resetForTesting() {
    _checkedCookie = null;
    _checkedForToken = null;
    _verifiedToken = null;
    _username = '';
    _lastError = null;
    _tokenValidation = null;
    _webValidation = null;
    notifyListeners();
  }

  /// Discards cached validation so the UI uses the restored credentials.
  ///
  /// Leaves restored storage untouched; the caller decides whether to [ping].
  void reloadAfterRestore() => resetForTesting();

  Future<void> ping() => _operations.run(_connectConfiguredToken);

  Future<void> setEnabled(bool enabled) {
    return _operations.run(() async {
      if (enabled) {
        await _connectForSync(_configuredToken);
      }
      await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, enabled);
      notifyListeners();
    });
  }

  Future<void> connectForSync() => _operations.run(() async {
    await _connectForSync(_configuredToken);
  });

  Future<int?> _connectForSync(String token) async {
    if (token.isNotEmpty) {
      try {
        await _connectConfiguredToken();
        return null;
      } on NetworkException catch (e) {
        if (e.statusCode != 401) rethrow;
      }
    }
    return _verifyWeb(token);
  }

  Future<int> _verifyWeb(String token) async {
    _checkedCookie = null;
    _verifiedToken = null;
    _username = '';
    final cookie = _cookie;
    _checkingWeb = true;
    _isConnecting = true;
    notifyListeners();
    try {
      if (cookie.isEmpty) throw StateError('网页登录不可用，请登录 Bangumi 或更新 Token');
      final uid = await _session.verifyCollectionUid();
      if (token != _configuredToken || cookie != _cookie) {
        throw StateError('账号信息已更改，请重试');
      }
      if (uid <= 0) throw StateError('无法确认网页账号，请检查网页登录状态');
      final bound = _verifiedUidFor(token);
      if (bound != null && uid != bound) throw StateError('网页账号与 Token 账号不一致');
      _checkedCookie = cookie;
      _checkedForToken = token;
      _lastError = null;
      _webValidation = (cookie: cookie, token: token, valid: true, error: null);
      return uid;
    } catch (e) {
      _lastError = describeError(e);
      _webValidation = (
        cookie: cookie,
        token: token,
        valid: false,
        error: _lastError,
      );
      rethrow;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  Future<({String name, int uid})> _validateToken(String token) async {
    if (token.isEmpty) {
      throw StateError('请先连接 Bangumi 账号');
    }
    try {
      final user = await BangumiApi.getCurrentUser(accessToken: token);
      final name = user?.username;
      final uid = user?.id;
      if (name == null || name.trim().isEmpty || uid == null || uid <= 0) {
        throw const FormatException('Bangumi 用户信息不完整');
      }
      _tokenValidation = (token: token, valid: true, error: null);
      return (name: name, uid: uid);
    } catch (e) {
      if (token == _configuredToken) {
        _tokenValidation = (token: token, valid: false, error: describeError(e));
      }
      rethrow;
    }
  }

  static String _tokenFingerprint(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  // Bind the UID to the verified token to prevent cross-account cookie reuse.
  Future<void> _rememberTokenAccount(String token, int uid) async {
    final binding = '${_tokenFingerprint(token)}:$uid';
    if (GStorage.getSetting(SettingsKeys.bangumiVerifiedTokenAccount) !=
        binding) {
      await GStorage.putSetting(
        SettingsKeys.bangumiVerifiedTokenAccount,
        binding,
      );
    }
  }

  int? _verifiedUidFor(String token) {
    final binding = GStorage.getSetting(
      SettingsKeys.bangumiVerifiedTokenAccount,
    ).split(':');
    if (binding.length != 2 || binding.first != _tokenFingerprint(token)) {
      return null;
    }
    return int.tryParse(binding.last);
  }

  Future<void> _connectConfiguredToken() async {
    _checkedCookie = null;
    _checkingWeb = false;
    _isConnecting = true;
    _lastError = null;
    notifyListeners();
    try {
      final token = _configuredToken;
      final account = await _validateToken(token);
      if (token != _configuredToken) {
        throw StateError('Bangumi Token 已更改，请重试');
      }
      await _rememberTokenAccount(token, account.uid);
      _verifiedToken = token;
      _username = account.name;
    } catch (e) {
      _verifiedToken = null;
      _username = '';
      _lastError = describeError(e);
      KazumiLogger().w('Bangumi: connection failed', error: e);
      rethrow;
    } finally {
      _isConnecting = false;
      notifyListeners();
    }
  }

  // Validate draft credentials before exposing them to other requests.
  Future<void> saveToken(String value) {
    return _operations.run(() async {
      final token = value.trim();
      _checkingWeb = false;
      _isConnecting = true;
      notifyListeners();
      try {
        final account = await _validateToken(token);
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, token);
        await _rememberTokenAccount(token, account.uid);
        _checkedCookie = null;
        _verifiedToken = token;
        _username = account.name;
        _lastError = null;
      } catch (e) {
        if (token == _configuredToken) {
          _verifiedToken = null;
          _username = '';
          _lastError = describeError(e);
        }
        rethrow;
      } finally {
        _isConnecting = false;
        notifyListeners();
      }
    });
  }

  static String describeError(Object error) {
    if (error is NetworkException) {
      switch (error.statusCode) {
        case 401:
          return 'Access Token 无效或已过期，请在「Bangumi 账号」中更换';
        case 403:
          return 'Bangumi 拒绝访问，请检查 Token 权限或稍后重试';
        case 429:
          return 'Bangumi 请求过于频繁，请稍后重试';
      }
      if (error.statusCode != null) {
        return 'Bangumi 服务请求失败（HTTP ${error.statusCode}），请稍后重试';
      }
      return error.message;
    }
    if (error is BangumiWebCollectionException) return error.message;
    if (error is FormatException || error is TypeError) {
      return 'Bangumi 返回的数据格式异常，请稍后重试';
    }
    if (error is StateError) return error.message.toString();
    return 'Bangumi 操作失败，请稍后重试';
  }

  Future<bool> syncCollectibleWhenIdle(int bangumiId, int localType) {
    return _operations.run(() async {
      if (!initialized) await _connectConfiguredToken();
      return BangumiApi.updateBangumiByType(bangumiId, localType);
    });
  }

  Future<BangumiCollectSyncResult> syncCollectibleWithFallback(
    int bangumiId,
    int localType,
  ) {
    return _operations.run(() async {
      final token = _configuredToken;
      if (token.isEmpty) return _syncOneViaWeb(token, bangumiId, localType);
      try {
        if (!initialized) await _connectConfiguredToken();
        if (token != _configuredToken) {
          return BangumiCollectSyncResult.failed;
        }
        final synced = await BangumiApi.updateBangumiByType(
          bangumiId,
          localType,
          propagateUnauthorized: true,
          accessToken: token,
        );
        return synced
            ? BangumiCollectSyncResult.token
            : BangumiCollectSyncResult.failed;
      } on NetworkException catch (error) {
        if (error.statusCode != 401) rethrow;
        if (token != _configuredToken) {
          return BangumiCollectSyncResult.localOnly;
        }
        return _syncOneViaWeb(token, bangumiId, localType);
      }
    });
  }

  Future<BangumiCollectSyncResult> _syncOneViaWeb(
    String token,
    int id,
    int type,
  ) async {
    try {
      final uid = await _verifyWeb(token);
      final interest = CollectType.fromValue(
        type,
      ).toBangumiCollectionType()?.value;
      if (!usingWebSession ||
          interest == null ||
          !GStorage.getSetting(SettingsKeys.bangumiSyncEnable)) {
        return BangumiCollectSyncResult.localOnly;
      }
      final saved = await _session.updateCollectionStatus(
        id,
        expectedUid: uid,
        interest: interest,
      );
      return saved && usingWebSession
          ? BangumiCollectSyncResult.cookie
          : BangumiCollectSyncResult.localOnly;
    } catch (_) {
      return BangumiCollectSyncResult.localOnly;
    }
  }

  Future<void> _applyLocalMutation(BangumiLocalMutation mutation) async {
    await GStorage.putCollectible(mutation.collectible);
    // Remote changes must also reach WebDAV's incremental change log.
    await GStorage.appendCollectChange(
      bangumiId: mutation.collectible.bangumiItem.id,
      action: mutation.changeAction,
      type: mutation.collectible.type,
    );
  }

  Future<void> syncCollectibles({
    void Function(String message, int current, int total)? onProgress,
  }) {
    return _operations.run(() async {
      try {
        if (!GStorage.getSetting(SettingsKeys.bangumiSyncEnable)) {
          throw StateError('请先开启 Bangumi 同步');
        }
        final token = _configuredToken;
        final uid = await _connectForSync(token);
        await _syncBatch(token, uid, onProgress);
      } catch (e) {
        KazumiLogger().w('Bangumi: collection sync did not finish');
        rethrow;
      }
    });
  }

  Future<void> _syncBatch(
    String token,
    int? uid,
    void Function(String, int, int)? onProgress,
  ) async {
    final channel = uid == null ? 'Token' : '网页登录';
    var confirmed = 0;
    void checkAccount() {
      if (token != _configuredToken ||
          (uid != null && !usingWebSession) ||
          !GStorage.getSetting(SettingsKeys.bangumiSyncEnable)) {
        throw StateError('同步设置或账号已更改');
      }
    }

    void report(String message, int current, int total) =>
        onProgress?.call('$channel：$message', current, total);
    try {
      checkAccount();
      report('正在读取收藏列表', 0, 0);

      final priority = BangumiSyncPriority.fromValue(
        GStorage.getSetting(SettingsKeys.bangumiSyncPriority),
      );

      final remoteCollection = uid == null
          ? await BangumiApi.getBangumiCollectibles(
              username: username,
              accessToken: token,
              onProgress: report,
            )
          : await _session.readCollections(
              expectedUid: uid,
              onProgress: report,
            );
      checkAccount();
      final oldStates = {
        for (final item in remoteCollection) item.bangumiId: item.type.value,
      };

      final localItems = GStorage.collectibles.values.toList();
      final localStates = {
        for (final item in localItems)
          item.bangumiItem.id: (item.type, item.time),
      };
      void checkLocal(int id) {
        final item = GStorage.collectibles.get(id);
        if (localStates[id] != (item == null ? null : (item.type, item.time))) {
          throw StateError('同步期间本机状态已更改，请重新同步');
        }
      }

      final mergePlan = CollectSyncMerger.planBangumi(
        localCollectibles: localItems,
        remoteCollections: remoteCollection,
        priority: priority,
        webCalendarDays: uid != null,
      );
      final totalOperations = mergePlan.totalOperations;

      if (totalOperations == 0) {
        report('未发现状态差异，无需同步', 1, 1);
        return;
      }

      for (final upload in [
        ...mergePlan.localOnlyUploads,
        ...mergePlan.conflictUploads,
      ]) {
        if (uid != null && confirmed > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
        checkAccount();
        checkLocal(upload.bangumiId);
        report('正在上传本机状态', confirmed, totalOperations);
        final updated = uid == null
            ? await BangumiApi.updateBangumiByType(
                upload.bangumiId,
                upload.type,
                accessToken: token,
                propagateUnauthorized: true,
              )
            : await _session.updateCollectionStatus(
                upload.bangumiId,
                expectedUid: uid,
                previousInterest: oldStates[upload.bangumiId] ?? 0,
                interest: CollectType.fromValue(
                  upload.type,
                ).toBangumiCollectionType()!.value,
              );
        if (!updated) throw StateError('条目 ${upload.bangumiId} 的上传未确认');
        report('已确认上传', ++confirmed, totalOperations);
      }
      for (final mutation in [
        ...mergePlan.remoteOnlyPuts,
        ...mergePlan.conflictLocalUpdates,
      ]) {
        checkAccount();
        checkLocal(mutation.collectible.bangumiItem.id);
        await _applyLocalMutation(mutation);
        report('已更新本机状态', ++confirmed, totalOperations);
      }
      checkAccount();
      report('同步完成', totalOperations, totalOperations);
    } catch (e) {
      if (uid == null &&
          e is NetworkException &&
          e.statusCode == 401 &&
          confirmed == 0) {
        checkAccount();
        final webUid = await _verifyWeb(token);
        // A partial API snapshot cannot be used to plan web writes.
        return _syncBatch(token, webUid, onProgress);
      }
      if (uid != null) webCredentialsChanged();
      if (confirmed == 0) rethrow;
      throw StateError(
        '$channel 同步未完成，已确认 $confirmed 项。${describeError(e)}；请重新同步以核对剩余条目',
      );
    }
  }
}
