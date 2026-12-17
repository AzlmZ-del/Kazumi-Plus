import 'dart:convert';

import 'package:hive_ce/hive.dart';
import 'package:kazumi/services/logging/logger.dart';

/// Local credential and token cache for rules that declare a login flow
/// (`auth` in the rule JSON).
///
/// Credentials are entered by the user on the Rule Accounts settings page and
/// never leave this device: they must not appear in rule files, logs, or any
/// exported content.
/// No network requests are made other than to the rule's own login endpoint.
class PluginCredentialsStore {
  PluginCredentialsStore._();

  /// A clean instance with empty in-memory state, intended for tests.
  factory PluginCredentialsStore.fresh() => PluginCredentialsStore._();

  static PluginCredentialsStore instance = PluginCredentialsStore._();

  static const String _boxName = 'pluginCredentials';

  Box<String>? _box;
  final Map<String, _Entry> _cache = {};

  Future<Box<String>> _getBox() async {
    final box = _box;
    if (box != null && box.isOpen) return box;
    return _box = await Hive.openBox<String>(_boxName);
  }

  String _key(String pluginName) => pluginName.toLowerCase().trim();

  _Entry? _entryFor(String pluginName) {
    return _cache[_key(pluginName)];
  }

  Future<void> _putEntry(String pluginName, _Entry entry) async {
    _cache[_key(pluginName)] = entry;
    try {
      final box = await _getBox();
      await box.put(_key(pluginName), jsonEncode(entry.toJson()));
    } catch (error) {
      KazumiLogger().w(
        'PluginCredentialsStore: failed to persist entry',
        error: error,
      );
    }
  }

  /// Restores cached entries from disk. Call once after GStorage.init();
  /// on failure the store stays empty (the user must re-enter credentials).
  Future<void> load() async {
    try {
      final box = await _getBox();
      _cache.clear();
      for (final key in box.keys) {
        final raw = box.get(key);
        if (raw is! String || raw.isEmpty) continue;
        try {
          final entry = _Entry.fromJson(
            jsonDecode(raw) as Map<String, dynamic>,
          );
          _cache['$key'] = entry;
        } catch (_) {
          // Skip malformed entries instead of invalidating the whole store.
        }
      }
    } catch (error) {
      KazumiLogger().w(
        'PluginCredentialsStore: failed to load entries',
        error: error,
      );
    }
  }

  /// The previously stored username for [pluginName], or null if none.
  String? usernameFor(String pluginName) => _entryFor(pluginName)?.username;

  /// The previously stored password for [pluginName], or null if none.
  String? passwordFor(String pluginName) => _entryFor(pluginName)?.password;

  /// Whether the user has already entered credentials for [pluginName].
  bool hasCredentials(String pluginName) {
    final entry = _entryFor(pluginName);
    return entry != null &&
        entry.username.trim().isNotEmpty &&
        entry.password.isNotEmpty;
  }

  /// Whether an access token is already stored for the rule.
  bool hasToken(String pluginName) {
    final token = tokenFor(pluginName);
    return token != null && token.trim().isNotEmpty;
  }

  /// Saves or replaces the credentials for [pluginName]. Cached tokens are kept:
  /// saving identical credentials should not force a new login.
  Future<void> saveCredentials(
    String pluginName, {
    required String username,
    required String password,
  }) async {
    final existing = _entryFor(pluginName);
    final entry = (existing ?? _Entry()).copyWith(
      username: username.trim(),
      password: password,
    );
    await _putEntry(pluginName, entry);
  }

  /// Replaces only the username while keeping the stored password.
  ///
  /// Returns false when there is no password to keep; the caller must then ask
  /// the user for a password.
  Future<bool> saveUsername(String pluginName, String username) async {
    final existing = _entryFor(pluginName);
    if (existing == null || existing.password.isEmpty) return false;
    await _putEntry(pluginName, existing.copyWith(username: username.trim()));
    return true;
  }

  /// The cached token for [pluginName], or null if none.
  String? tokenFor(String pluginName) => _entryFor(pluginName)?.token;

  /// The cached refresh token for [pluginName], or null if none.
  String? refreshTokenFor(String pluginName) =>
      _entryFor(pluginName)?.refreshToken;

  /// Caches the login token for [pluginName]. Clears any old refresh token
  /// unless a paired refresh token is supplied.
  Future<void> saveToken(String pluginName, String token) async {
    await saveTokens(pluginName, token: token);
  }

  /// Atomically caches an access token and its paired refresh token.
  Future<void> saveTokens(
    String pluginName, {
    required String token,
    String? refreshToken,
  }) async {
    final existing = _entryFor(pluginName) ?? _Entry();
    await _putEntry(
      pluginName,
      existing.copyWith(token: token, refreshToken: refreshToken),
    );
  }

  /// Drops cached tokens without touching credentials, so the next request
  /// triggers a new login. Used when the server rejects a token.
  Future<void> clearToken(String pluginName) async {
    final existing = _entryFor(pluginName);
    if (existing == null ||
        (existing.token == null && existing.refreshToken == null)) {
      return;
    }
    await _putEntry(
      pluginName,
      existing.copyWith(token: null, refreshToken: null),
    );
  }

  /// Removes all stored data for [pluginName].
  Future<void> clearAll(String pluginName) async {
    _cache.remove(_key(pluginName));
    try {
      final box = await _getBox();
      await box.delete(_key(pluginName));
    } catch (error) {
      KazumiLogger().w(
        'PluginCredentialsStore: failed to remove entry',
        error: error,
      );
    }
  }
}

const _unsetEntryField = Object();

class _Entry {
  _Entry({
    this.username = '',
    this.password = '',
    this.token,
    this.refreshToken,
  });

  factory _Entry.fromJson(Map<String, dynamic> json) => _Entry(
    username: json['username'] as String? ?? '',
    password: json['password'] as String? ?? '',
    token: json['token'] as String?,
    refreshToken: json['refreshToken'] as String?,
  );

  String username;
  String password;
  String? token;
  String? refreshToken;

  bool get _hasToken => token != null && token!.isNotEmpty;
  bool get _hasRefreshToken => refreshToken != null && refreshToken!.isNotEmpty;

  _Entry copyWith({
    String? username,
    String? password,
    Object? token = _unsetEntryField,
    Object? refreshToken = _unsetEntryField,
  }) {
    return _Entry(
      username: username ?? this.username,
      password: password ?? this.password,
      // Passing null explicitly clears a token; omitting it preserves it.
      token: identical(token, _unsetEntryField) ? this.token : token as String?,
      refreshToken: identical(refreshToken, _unsetEntryField)
          ? this.refreshToken
          : refreshToken as String?,
    );
  }

  Map<String, dynamic> toJson() => {
    'username': username,
    'password': password,
    if (_hasToken) 'token': token,
    if (_hasRefreshToken) 'refreshToken': refreshToken,
  };
}
