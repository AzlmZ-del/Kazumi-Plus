import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' show parse;
import 'package:kazumi/modules/bangumi/bangumi_collection.dart';
import 'package:kazumi/modules/bangumi/bangumi_collection_type.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';

part 'bangumi_web_collections.dart';

/// bgm.tv web session, for capabilities the OpenAPI does not expose such as
/// removing a collection.
///
/// OpenAPI v0 has no endpoint for removing a collection; only the web page
/// `/subject/<id>/remove?gh=<hash>` works. The web side ignores the Access
/// Token and only honours the `chii_auth` cookie from a signed-in session, so
/// this class walks the email + password + official captcha web login once and
/// keeps the resulting cookie.
///
/// The login must go direct: mirror sites do not serve login, and encrypted SNI
/// (ECH) tunnels are not guaranteed to pass either.
class BangumiWebSession {
  BangumiWebSession({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: _origin,
              // The delete endpoint reports its outcome through the 302
              // Location, so redirects must be handled here.
              followRedirects: false,
              validateStatus: (_) => true,
              responseType: ResponseType.plain,
              headers: {'User-Agent': _browserUserAgent},
            ),
          );

  static const String _origin = 'https://bgm.tv';

  /// Timeout for the collection form write path so a stall cannot hang for long.
  static const Duration _writeTimeout = Duration(seconds: 15);

  /// Shared write-path options: no automatic redirects (so credentials cannot
  /// leak through Location) and a timeout.
  Options _writeOptions(
    String referer, {
    Map<String, String> extra = const {},
  }) {
    return Options(
      headers: _headers({'Referer': referer, ...extra}),
      followRedirects: false,
      sendTimeout: _writeTimeout,
      receiveTimeout: _writeTimeout,
    );
  }

  /// The web login must look like a browser, otherwise the site may serve a
  /// different page.
  static const String _browserUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36';

  /// Login check: `CHOBITS_UID` on a subject page is the signed-in user id, 0
  /// means signed out.
  ///
  /// The site writes it inside one combined declaration, such as
  /// `var SHOW_ROBOT = '0', CHOBITS_UID = 808296, CHOBITS_USERNAME = '808296', ...`
  /// — `var` qualifies only the first variable, so the match **must not include
  /// a `var` prefix** or it never matches.
  static final RegExp _chobitsUidPattern = RegExp(r'CHOBITS_UID\s*=\s*(\d+)');

  final Dio _dio;

  /// Session cookies for this run (chii_sid / chii_sec / chii_sec_id).
  final Map<String, String> _cookies = <String, String>{};

  /// UID of the signed-in user; 0 means signed out.
  int _uid = 0;

  int get uid => _uid;

  String get _cookieHeader {
    final auth = _storedAuth;
    final merged = <String, String>{..._cookies};
    if (auth.isNotEmpty) {
      merged['chii_auth'] = auth;
    }
    return merged.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// Builds request headers; no empty `Cookie:` header is sent without cookies.
  Map<String, String> _headers([Map<String, String> extra = const {}]) {
    final cookie = _cookieHeader;
    return {if (cookie.isNotEmpty) 'Cookie': cookie, ...extra};
  }

  String get _storedAuth {
    try {
      return GStorage.getSetting(SettingsKeys.bangumiWebCookie);
    } catch (_) {
      return '';
    }
  }

  /// Whether a login cookie is stored locally (it may no longer be valid).
  bool get hasStoredCookie => _storedAuth.isNotEmpty;

  /// Nickname from the last successful fetch; empty means never recorded.
  ///
  /// The nickname is not part of the login flow and needs a separate `/v0/me`
  /// request with the Access Token; caching it locally lets the first frame show
  /// "nickname · UID" instead of flashing "signed in" first.
  String get savedNickname {
    try {
      return GStorage.getSetting(SettingsKeys.bangumiWebNickname).trim();
    } catch (_) {
      return '';
    }
  }

  /// Stores the nickname so the next page visit can show it immediately.
  Future<void> saveNickname(String nickname) async {
    final value = nickname.trim();
    if (value.isEmpty) {
      return;
    }
    try {
      await GStorage.putSetting(SettingsKeys.bangumiWebNickname, value);
    } catch (e) {
      KazumiLogger().w('BangumiWeb: save nickname failed. $e');
    }
  }

  /// Account remembered from the last successful login (prefills the input).
  String get savedEmail {
    try {
      return GStorage.getSetting(SettingsKeys.bangumiWebEmail);
    } catch (_) {
      return '';
    }
  }

  /// Password remembered from the last successful login (prefills the input).
  String get savedPassword {
    try {
      return GStorage.getSetting(SettingsKeys.bangumiWebPassword);
    } catch (_) {
      return '';
    }
  }

  /// Time the last successful login obtained the cookie (epoch millis); 0 means
  /// never recorded.
  ///
  /// Accounts signed in by older versions have no such value, so the card shows
  /// no time for them.
  int get savedLoginAt {
    try {
      return GStorage.getSetting(SettingsKeys.bangumiWebLoginAt);
    } catch (_) {
      return 0;
    }
  }

  /// Remembers the account and password so the next card open prefills them.
  Future<void> _rememberCredentials(String email, String password) async {
    try {
      await GStorage.putSetting(SettingsKeys.bangumiWebEmail, email);
      await GStorage.putSetting(SettingsKeys.bangumiWebPassword, password);
    } catch (e) {
      KazumiLogger().w('BangumiWeb: remember credentials failed. $e');
    }
  }

  void _absorbCookies(Response<dynamic> response) {
    final raw = response.headers.map['set-cookie'];
    if (raw == null) {
      return;
    }
    for (final entry in raw) {
      // One set-cookie entry may carry several cookies, and splitting on commas
      // trips over the comma in Expires, so only the body before the attributes
      // is handled here.
      final body = entry.split(';').first.trim();
      final eq = body.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      final name = body.substring(0, eq).trim();
      final value = body.substring(eq + 1).trim();
      if (name.isEmpty) {
        continue;
      }
      _cookies[name] = value;
    }
  }

  /// Fetches a captcha together with the session cookies and the formhash.
  ///
  /// The captcha and the login must share one cookie session, so both requests
  /// happen in a single call.
  Future<BangumiWebCaptcha> fetchCaptcha() async {
    _cookies.clear();
    KazumiLogger().i('BangumiWeb: fetching captcha');
    final loginPage = await _dio.get<String>(
      '/login',
      options: Options(headers: _headers()),
    );
    _absorbCookies(loginPage);

    final html = loginPage.data ?? '';
    final formhash = _matchGroup(
      html,
      RegExp(r'name="formhash"\s+value="([^"]+)"'),
    );

    final captcha = await _dio.get<List<int>>(
      '/signup/captcha',
      options: Options(headers: _headers(), responseType: ResponseType.bytes),
    );
    _absorbCookies(captcha);

    final image = Uint8List.fromList(captcha.data ?? const <int>[]);
    KazumiLogger().i(
      'BangumiWeb: captcha fetched. loginPage=${loginPage.statusCode}/'
      '${html.length}, formhash=${formhash.isEmpty ? 'MISSING' : 'ok'}, '
      'captcha=${captcha.statusCode}/${image.length} bytes, '
      'cookies=${_cookies.keys.join(',')}',
      forceLog: true,
    );

    return BangumiWebCaptcha(image: image, formhash: formhash);
  }

  /// Submits the login. On success `chii_auth` is persisted and the uid recorded.
  Future<void> login({
    required String email,
    required String password,
    required String captcha,
    required String formhash,
  }) async {
    KazumiLogger().i(
      'BangumiWeb: login submit. email=${_maskEmail(email)}, '
      'formhash=${formhash.isEmpty ? 'MISSING' : formhash}, '
      'captchaLen=${captcha.length}',
      forceLog: true,
    );
    final response = await _dio.post<String>(
      '/FollowTheRabbit',
      data: {
        'formhash': formhash,
        'email': email,
        'password': password,
        // The input id in the site form is captcha, but the submitted field is
        // captcha_challenge_field; sending captcha is silently ignored and
        // returns the login page with no error text, so the login always fails.
        'captcha_challenge_field': captcha,
        // The submit button's own name/value must be included too. Without it
        // the site renders /FollowTheRabbit as an ordinary page and returns a
        // login page (HTTP 200, no <p class="text">), failing just as silently —
        // measured: dropping this field suppresses even the wrong-captcha text.
        'loginsubmit': '登录',
      },
      options: Options(
        headers: _headers({
          'Content-Type': 'application/x-www-form-urlencoded',
          'Referer': '$_origin/login',
        }),
      ),
    );
    _absorbCookies(response);

    final auth = _cookies['chii_auth'];
    if (auth == null || auth.isEmpty) {
      final reason = _extractLoginError(response.data ?? '');
      KazumiLogger().w(
        'BangumiWeb: login rejected. http=${response.statusCode}, '
        'reason=$reason, cookies=${_cookies.keys.join(',')}, '
        'rawSetCookie=${_describeSetCookie(response)}, '
        'bodyLen=${(response.data ?? '').length}, '
        'hasTextTag=${(response.data ?? '').contains('<p class="text">')}, '
        'hasErrMsg=${(response.data ?? '').contains('错误')}, '
        'bodyHead=${_bodyHead(response.data ?? '')}',
      );
      throw BangumiWebLoginException(reason);
    }

    KazumiLogger().i(
      'BangumiWeb: login got chii_auth. http=${response.statusCode}, '
      'len=${auth.length}',
      forceLog: true,
    );
    await GStorage.putSetting(SettingsKeys.bangumiWebCookie, auth);
    final ok = await _refreshUid();
    if (!ok) {
      KazumiLogger().w('BangumiWeb: login cookie stored but uid check failed');
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, '');
      throw const BangumiWebLoginException('登录态校验失败，请重试');
    }
    KazumiLogger().i('BangumiWeb: login success. uid=$_uid', forceLog: true);
    // A fresh login has just been validated, so fill the cache and save the
    // request made when the page opens.
    await _saveValidation(true);
    // Record when the cookie was obtained; only used to show the signed-in time
    // on the card.
    await GStorage.putSetting(
      SettingsKeys.bangumiWebLoginAt,
      DateTime.now().millisecondsSinceEpoch,
    );
    await _rememberCredentials(email, password);
  }

  /// Never log the full email address.
  static String _maskEmail(String email) {
    final at = email.indexOf('@');
    if (at <= 1) {
      return '***';
    }
    return '${email.substring(0, 2)}***${email.substring(at)}';
  }

  /// Reduces raw `set-cookie` entries to "index / cookie names they contain".
  ///
  /// Only names and counts are printed, never values, so credentials such as
  /// `chii_auth` stay out of the log.
  static String _describeSetCookie(Response<dynamic> response) {
    final raw = response.headers.map['set-cookie'];
    if (raw == null || raw.isEmpty) {
      return '<none>';
    }
    final parts = <String>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      final names = <String>[];
      // Splits merged cookies on the ", xxx=" form; the comma inside Expires is
      // not followed by a `name=` shape, so it is never split there.
      for (final piece in entry.split(RegExp(r',\s*(?=[^;,\s]+=)'))) {
        final body = piece.split(';').first.trim();
        final eq = body.indexOf('=');
        if (eq > 0) {
          names.add(body.substring(0, eq).trim());
        }
      }
      parts.add('#$i[${names.join('|')}]');
    }
    return parts.join(' ');
  }

  /// Compresses the start of a failure page into one short line, for comparing
  /// against the real site message.
  static String _bodyHead(String html) {
    final text = html
        .replaceAll(RegExp(r'<script[\s\S]*?</script>'), ' ')
        .replaceAll(RegExp(r'<style[\s\S]*?</style>'), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return text.length <= 120 ? text : '${text.substring(0, 120)}…';
  }

  /// Checks whether the stored cookie is still valid (reads CHOBITS_UID from a
  /// lightweight subject page).
  ///
  /// The result is persisted with a timestamp so [cachedValidation] can reuse it
  /// within the cache window.
  Future<bool> validate() async {
    if (!hasStoredCookie) {
      _uid = 0;
      await _saveValidation(false);
      return false;
    }
    final ok = await _refreshUid();
    await _saveValidation(ok);
    return ok;
  }

  /// Warms up the login state once at app start.
  ///
  /// The rule matches the settings page: reuse the previous result inside the
  /// cache window and only issue a real `/subject/1` request once it expires. The
  /// window length is the check-interval slider on the web login card. With no
  /// stored cookie (never signed in / signed out) it returns without a request.
  Future<void> warmUpOnStartup() async {
    if (!hasStoredCookie) {
      return;
    }
    if (cachedValidation != null) {
      return;
    }
    try {
      final ok = await validate();
      KazumiLogger().i('BangumiWeb: startup warm-up -> $ok');
    } catch (e) {
      KazumiLogger().w('BangumiWeb: startup warm-up failed. $e');
    }
  }

  /// Login check interval in hours; default 6, range 1~24.
  int get _cacheHours {
    try {
      final v = GStorage.getSetting(
        SettingsKeys.bangumiWebValidateIntervalHours,
      );
      return v.clamp(1, 24);
    } catch (_) {
      return 6;
    }
  }

  /// Cached outcome of the last validation.
  ///
  /// null means "no usable cache" — never validated, or past the check interval —
  /// and the caller should issue a real request. The cache only saves the
  /// `/subject/1` request made when the page opens.
  bool? get cachedValidation {
    try {
      final at = GStorage.getSetting(SettingsKeys.bangumiWebValidatedAt);
      if (at <= 0) {
        return null;
      }
      final age = DateTime.now().millisecondsSinceEpoch - at;
      if (age < 0 || age > _cacheHours * 60 * 60 * 1000) {
        return null;
      }
      final ok = GStorage.getSetting(SettingsKeys.bangumiWebValidatedOk);
      if (ok) {
        // Restore the UID even on a cache hit so the subtitle does not fall back
        // to a generic signed-in label.
        final cachedUid = GStorage.getSetting(SettingsKeys.bangumiWebUid);
        if (cachedUid > 0) {
          _uid = cachedUid;
        }
      }
      return ok;
    } catch (_) {
      return null;
    }
  }

  /// Persists this validation outcome together with its timestamp.
  Future<void> _saveValidation(bool ok) async {
    try {
      await GStorage.putSetting(
        SettingsKeys.bangumiWebValidatedAt,
        DateTime.now().millisecondsSinceEpoch,
      );
      await GStorage.putSetting(SettingsKeys.bangumiWebValidatedOk, ok);
      await GStorage.putSetting(SettingsKeys.bangumiWebUid, ok ? _uid : 0);
    } catch (e) {
      KazumiLogger().w('BangumiWeb: save validation cache failed. $e');
    }
  }

  /// Invalidates the cache immediately (called after logout or a password change).
  Future<void> invalidateValidationCache() async {
    try {
      await GStorage.putSetting(SettingsKeys.bangumiWebValidatedAt, 0);
    } catch (e) {
      KazumiLogger().w('BangumiWeb: clear validation cache failed. $e');
    }
  }

  /// Called after credentials are restored from a backup: drops the in-memory
  /// login state so the UI re-reads the new cookie.
  ///
  /// Unlike [logout] this **does not write storage** — the restore flow just
  /// overwrote it, and writing again would wipe the restored cookie. Only
  /// in-process caches such as [uid] are cleared.
  void reloadAfterRestore() {
    _cookies.clear();
    _uid = 0;
  }

  Future<bool> _refreshUid() async {
    // /subject/1 is about 57 KB, far smaller than the home page, and enough to
    // read CHOBITS_UID.
    final response = await _dio.get<String>(
      '/subject/1',
      options: Options(headers: _headers()),
    );
    _absorbCookies(response);
    final uidText = _matchGroup(response.data ?? '', _chobitsUidPattern);
    _uid = int.tryParse(uidText) ?? 0;
    return _uid > 0;
  }

  Future<void> logout() async {
    _cookies.clear();
    _uid = 0;
    await GStorage.putSetting(SettingsKeys.bangumiWebCookie, '');
    // Clear the timestamp with the login state so the previous time is not
    // shown before the next login.
    await GStorage.putSetting(SettingsKeys.bangumiWebLoginAt, 0);
    // Clear the nickname too, otherwise the next page visit briefly shows the
    // previous account's nickname.
    await GStorage.putSetting(SettingsKeys.bangumiWebNickname, '');
    // Clear the remembered account and password as well: signing out is meant to
    // clear everything, and keeping the previous email and password in the inputs
    // is not signing out (user request, 2026-10-28).
    await GStorage.putSetting(SettingsKeys.bangumiWebEmail, '');
    await GStorage.putSetting(SettingsKeys.bangumiWebPassword, '');
    // Invalidate the cache too, otherwise reopening the page after signing out
    // flashes the signed-in state first.
    await invalidateValidationCache();
  }

  /// Called when the cookie is detected as expired: clears this stale local
  /// cookie.
  ///
  /// Unlike [logout] this **clears only the login state**: the remembered account
  /// and password and the check interval are kept, so the inputs are still
  /// prefilled on the next login. Timestamp, nickname and UID are cleared as well
  /// so no trace of the previous login lingers in the UI.
  Future<void> clearInvalidCookie() async {
    _cookies.clear();
    _uid = 0;
    await GStorage.putSetting(SettingsKeys.bangumiWebCookie, '');
    await GStorage.putSetting(SettingsKeys.bangumiWebLoginAt, 0);
    await GStorage.putSetting(SettingsKeys.bangumiWebNickname, '');
    await invalidateValidationCache();
  }

  /// Removes one Bangumi collection.
  ///
  /// The rule comes from measurement: delete requests always return 302, so only
  /// Location distinguishes the outcome.
  /// - Empty Location → actually removed
  /// - Location `/` → was not collected in the first place
  /// - Location `/subject/<id>` → delete failed (stale gh or expired login)
  Future<BangumiWebDeleteResult> deleteCollection(int subjectId) async {
    if (!hasStoredCookie) {
      KazumiLogger().w('BangumiWeb: delete aborted, no stored cookie');
      return BangumiWebDeleteResult.expired;
    }

    KazumiLogger().i('BangumiWeb: delete start. subject=$subjectId');
    final subjectPage = await _dio.get<String>(
      '/subject/$subjectId',
      options: Options(headers: _headers()),
    );
    _absorbCookies(subjectPage);
    final html = subjectPage.data ?? '';

    final uidText = _matchGroup(html, _chobitsUidPattern);
    _uid = int.tryParse(uidText) ?? 0;
    if (_uid <= 0) {
      KazumiLogger().w(
        'BangumiWeb: delete aborted, cookie expired. '
        'http=${subjectPage.statusCode} size=${html.length} uid=$_uid',
      );
      return BangumiWebDeleteResult.expired;
    }

    final gh = _matchGroup(
      html,
      RegExp(r"eraseSubjectCollect\(\s*\d+\s*,\s*'([a-fA-F0-9]+)'"),
    );
    if (gh.isEmpty) {
      // No delete form on the page means the item is not collected on Bangumi at
      // all.
      KazumiLogger().i(
        'BangumiWeb: delete skipped, not collected on bangumi. '
        'subject=$subjectId uid=$_uid',
      );
      return BangumiWebDeleteResult.notCollected;
    }

    final response = await _dio.get<String>(
      '/subject/$subjectId/remove',
      queryParameters: {'gh': gh},
      options: Options(headers: _headers()),
    );
    _absorbCookies(response);

    final locations = response.headers.map['location'];
    final location =
        (locations != null && locations.isNotEmpty ? locations.first : '')
            .trim();
    KazumiLogger().i(
      'BangumiWeb: delete response. subject=$subjectId gh=$gh '
      'http=${response.statusCode} location=${location.isEmpty ? '<empty>' : location}',
      forceLog: true,
    );
    if (location.isEmpty) {
      return BangumiWebDeleteResult.deleted;
    }
    if (location == '/' || location == _origin || location == '$_origin/') {
      return BangumiWebDeleteResult.notCollected;
    }
    return BangumiWebDeleteResult.failed;
  }

  /// Verify the web login by reading consistent positive CHOBITS_UID declarations from a
  /// same-origin, non-redirected 200 page with a stable credential.
  Future<int> verifyCollectionUid() async {
    if (!hasStoredCookie) {
      throw const BangumiWebCollectionException('网页登录状态不存在');
    }
    final storedAuthSnapshot = _storedAuth;
    final response = await _dio.get<String>(
      '/subject/1',
      options: _writeOptions('$_origin/subject/1'),
    );
    _absorbCookies(response);
    if (_storedAuth != storedAuthSnapshot) {
      throw const BangumiWebCollectionException('网页凭据已更改');
    }
    final uid = _readStrictUid(response);
    _uid = uid;
    return uid;
  }

  /// Read consistent positive CHOBITS_UID declarations from a same-origin 200 page.
  int _readStrictUid(Response<String> response) {
    if (response.statusCode != 200 || response.data == null) {
      throw BangumiWebCollectionException('网页校验失败：HTTP ${response.statusCode}');
    }
    if (_hasRedirect(response) || response.realUri.origin != _origin) {
      throw const BangumiWebCollectionException('网页校验被重定向');
    }
    final root = parse(response.data!);
    if (_isLoginPage(root))
      throw const BangumiWebCollectionException('请重新登录 Bangumi');
    final uid = _consistentUid(_uidDeclarations(root));
    if (uid == null) {
      throw const BangumiWebCollectionException('网页登录标识缺失、无效或不一致');
    }
    return uid;
  }

  static List<int> _uidDeclarations(html_dom.Document root) => [
    for (final script in root.querySelectorAll('script'))
      for (final match in _chobitsUidPattern.allMatches(script.text))
        int.tryParse(match.group(1)!) ?? 0,
  ];

  static int? _consistentUid(List<int> uids) {
    if (uids.isEmpty || uids.first <= 0) return null;
    final expected = uids.first;
    return uids.every((uid) => uid == expected) ? expected : null;
  }

  bool _hasRedirect(Response<dynamic> response) {
    final locations = response.headers.map['location'];
    return locations != null && locations.isNotEmpty;
  }

  /// Same-origin GET for list pages: no redirects, with timeout, credential lock.
  Future<({Response<String> response, bool credentialStable})>
  _fetchCollectionPage(
    String path, {
    required String storedAuthSnapshot,
    Map<String, String> query = const {},
  }) async {
    if (_storedAuth != storedAuthSnapshot)
      throw const BangumiWebCollectionException('网页凭据已更改');
    final response = await _dio.get<String>(
      path,
      queryParameters: query.isEmpty ? null : query,
      options: _writeOptions('$_origin$path'),
    );
    _absorbCookies(response);
    return (
      response: response,
      credentialStable: _storedAuth == storedAuthSnapshot,
    );
  }

  /// Snapshot of the persisted credential for a full-read comparison.
  String get _credentialSnapshot => _storedAuth;

  /// Whether the page is a login page rather than a collection list.
  static bool _isLoginPage(html_dom.Document root) {
    return root.querySelector('form[name="login"]') != null ||
        root.querySelector('#loginForm') != null ||
        root.querySelector('form[action*="FollowTheRabbit"]') != null;
  }

  Future<List<BangumiCollection>> readCollections({
    required int expectedUid,
    void Function(String, int, int)? onProgress,
  }) => _readWebCollections(
    this,
    expectedUid: expectedUid,
    onProgress: onProgress,
  );

  /// Fallback write path through the web interest form.
  /// Only a same-origin form with a verified UID and reliable fields is written;
  /// previousInterest, when supplied, must match the current form selection.
  Future<bool> updateCollectionStatus(
    int subjectId, {
    required int expectedUid,
    required int interest,
    int? previousInterest,
  }) async {
    if (subjectId <= 0 ||
        expectedUid <= 0 ||
        interest < 1 ||
        interest > 5 ||
        (previousInterest != null &&
            (previousInterest < 0 || previousInterest > 5))) {
      KazumiLogger().w(
        'BangumiWeb: update status aborted, invalid arguments. '
        'subject=$subjectId expectedUid=$expectedUid interest=$interest '
        'previousInterest=$previousInterest',
      );
      return false;
    }
    if (!hasStoredCookie) {
      KazumiLogger().w('BangumiWeb: update status aborted, no stored cookie');
      return false;
    }
    // Keep the persisted credential stable across the form read and write.
    final storedAuthSnapshot = _storedAuth;
    final form = await _loadInterestForm(
      subjectId,
      expectedUid: expectedUid,
      storedAuthSnapshot: storedAuthSnapshot,
    );

    final action = _interestAction(form, subjectId);
    if (action == null) return false;

    final fields = _serializeInterestForm(form, interest);
    if (fields == null) {
      throw const BangumiWebCollectionException('网页收藏表单包含无法保留的字段，未提交修改');
    }

    final current = _currentInterest(form) ?? 0;
    // The UID-verified GET itself confirms an already-targeted state.
    if (current == interest) {
      KazumiLogger().i(
        'BangumiWeb: update status already at target. subject=$subjectId '
        'interest=$interest',
      );
      return true;
    }
    if (previousInterest != null && current != previousInterest) {
      KazumiLogger().w(
        'BangumiWeb: update status aborted, previous interest mismatch. '
        'subject=$subjectId expected=$previousInterest actual=$current',
      );
      return false;
    }

    // Re-check the credential immediately before the write.
    if (_storedAuth != storedAuthSnapshot || !hasStoredCookie) {
      KazumiLogger().w(
        'BangumiWeb: update status aborted, stored cookie changed. '
        'subject=$subjectId',
      );
      return false;
    }

    final response = await _dio.postUri<String>(
      action,
      data: fields,
      options: _writeOptions(
        '$_origin/subject/$subjectId',
        extra: const {'Content-Type': 'application/x-www-form-urlencoded'},
      ),
    );
    _absorbCookies(response);
    final status = response.statusCode ?? 0;
    // A 302 is normal on success; the following same-origin GET is the proof.
    if (_storedAuth != storedAuthSnapshot) {
      throw const BangumiWebCollectionException('网页凭据已更改，未确认收藏修改');
    }
    if (status < 200 || status >= 400) {
      throw BangumiWebCollectionException('网页收藏提交失败：HTTP $status');
    }

    final confirmed = await _confirmCollectionStatus(
      subjectId,
      expectedUid: expectedUid,
      interest: interest,
      storedAuthSnapshot: storedAuthSnapshot,
    );
    return _storedAuth == storedAuthSnapshot && confirmed;
  }

  Future<html_dom.Element> _loadInterestForm(
    int subjectId, {
    required int expectedUid,
    required String storedAuthSnapshot,
  }) async {
    if (_storedAuth != storedAuthSnapshot) {
      throw const BangumiWebCollectionException('网页凭据已更改');
    }
    final page = await _dio.get<String>(
      '/subject/$subjectId',
      options: _writeOptions('$_origin/subject/$subjectId'),
    );
    _absorbCookies(page);
    if (_storedAuth != storedAuthSnapshot) {
      throw const BangumiWebCollectionException('网页凭据已更改');
    }
    if (page.realUri.path != '/subject/$subjectId' ||
        _readStrictUid(page) != expectedUid) {
      throw const BangumiWebCollectionException('条目页账号或地址不匹配');
    }
    final inlineForm = _findInterestForm(page, subjectId, expectedUid);
    if (inlineForm != null) return inlineForm;

    // Bangumi opens its collection editor in a separate same-origin iframe.
    final root = parse(page.data!);
    final hasDialogLink = root.querySelectorAll('a[href]').any((link) {
      final uri = Uri.tryParse(link.attributes['href'] ?? '');
      if (uri == null) return false;
      final target = Uri.parse(_origin).resolveUri(uri);
      return target.isScheme('https') &&
          target.origin == _origin &&
          target.userInfo.isEmpty &&
          !target.hasFragment &&
          target.path == '/update/$subjectId';
    });
    if (!hasDialogLink) {
      throw const BangumiWebCollectionException('条目页没有可信的收藏表单入口');
    }
    final dialog = await _dio.get<String>(
      '/update/$subjectId',
      queryParameters: const {'keepThis': 'false'},
      options: _writeOptions('$_origin/subject/$subjectId'),
    );
    _absorbCookies(dialog);
    if (_storedAuth != storedAuthSnapshot) {
      throw const BangumiWebCollectionException('网页凭据已更改');
    }
    final form = _findInterestForm(
      dialog,
      subjectId,
      expectedUid,
      verifiedOverview: true,
    );
    if (form == null) {
      throw BangumiWebCollectionException(
        '网页收藏表单校验失败：HTTP ${dialog.statusCode}',
      );
    }
    return form;
  }

  Future<bool> _confirmCollectionStatus(
    int subjectId, {
    required int expectedUid,
    required int interest,
    required String storedAuthSnapshot,
  }) async {
    final form = await _loadInterestForm(
      subjectId,
      expectedUid: expectedUid,
      storedAuthSnapshot: storedAuthSnapshot,
    );
    final current = _currentInterest(form);
    if (current != interest) {
      throw const BangumiWebCollectionException('提交后网页收藏状态与目标不一致，请稍后重试');
    }
    return true;
  }

  html_dom.Element? _findInterestForm(
    Response<String> page,
    int subjectId,
    int expectedUid, {
    bool verifiedOverview = false,
  }) {
    final isDialog =
        verifiedOverview && page.realUri.path == '/update/$subjectId';
    if (page.statusCode != 200 ||
        page.data == null ||
        _hasRedirect(page) ||
        page.realUri.origin != _origin ||
        (page.realUri.path != '/subject/$subjectId' && !isDialog)) {
      return null;
    }
    final root = parse(page.data!);
    if (_isLoginPage(root)) return null;
    final uids = _uidDeclarations(root);
    if (uids.isEmpty) {
      if (!isDialog) return null;
    } else if (_consistentUid(uids) != expectedUid) {
      return null;
    }
    final forms = root.querySelectorAll('form').where((form) {
      final method = (form.attributes['method'] ?? '').trim().toLowerCase();
      return method == 'post' &&
          _interestAction(form, subjectId) != null &&
          form.querySelector('[name="interest"]') != null;
    }).toList();
    if (forms.length != 1) return null;
    final form = forms.single;
    final id = form.id;
    if (id.isNotEmpty &&
        root
            .querySelectorAll('[form]')
            .any((node) => node.attributes['form'] == id)) {
      return null;
    }
    return form;
  }

  Uri? _interestAction(html_dom.Element form, int subjectId) {
    final action = form.attributes['action']?.trim();
    if (action == null || action.isEmpty) return null;
    final uri = Uri.tryParse(action);
    if (uri == null) return null;
    final target = Uri.parse(_origin).resolveUri(uri);
    if (!target.isScheme('https') ||
        target.origin != _origin ||
        target.userInfo.isNotEmpty ||
        target.hasFragment ||
        target.path != '/subject/$subjectId/interest/update') {
      return null;
    }
    // gh is the anti-forgery parameter of the current form action; never
    // assemble it from a cache or another page.
    final query = target.queryParametersAll;
    final values = query['gh'];
    if (query.length != 1 ||
        values == null ||
        values.length != 1 ||
        !RegExp(r'^[A-Za-z0-9]+$').hasMatch(values.single)) {
      return null;
    }
    return target;
  }

  /// Serializes the form by the browser's successful-control rules, replacing
  /// only interest.
  ///
  /// Only controls that can be preserved reliably are accepted; any uncertain
  /// encoding or value returns null and the caller does not write.
  Map<String, dynamic>? _serializeInterestForm(
    html_dom.Element form,
    int interest,
  ) {
    // Only application/x-www-form-urlencoded is supported (default or explicit).
    final enctype = (form.attributes['enctype'] ?? '').toLowerCase().trim();
    if (enctype.isNotEmpty && enctype != 'application/x-www-form-urlencoded') {
      return null;
    }

    final fields = <String, List<String>>{};
    final interestNodes = <html_dom.Element>[];
    var interestTargetAvailable = false;

    for (final node in form.querySelectorAll(
      'input, textarea, select, button',
    )) {
      final tag = node.localName?.toLowerCase() ?? '';
      final name = node.attributes['name']?.trim() ?? '';
      if (name.isEmpty && tag != 'button') {
        continue;
      }
      final type =
          (node.attributes['type'] ?? (tag == 'button' ? 'submit' : ''))
              .toLowerCase()
              .trim();
      if (node.attributes.containsKey('form')) return null;
      if (name == 'interest') {
        interestNodes.add(node);
      }
      if (type == 'reset' ||
          type == 'button' ||
          (type == 'submit' && name.isEmpty)) {
        continue;
      }
      if (type == 'image' || type == 'file') {
        return null;
      }
      if (node.attributes.containsKey('disabled') ||
          _hasAncestorDisabled(node, form)) {
        continue;
      }
      if (type == 'submit') {
        if (name != 'update') continue;
        if (fields.containsKey(name) ||
            node.attributes.keys.any((key) => '$key'.startsWith('form'))) {
          return null;
        }
        fields[name] = [node.attributes['value'] ?? ''];
        continue;
      }

      switch (tag) {
        case 'textarea':
          if (name == 'interest') {
            return null;
          }
          fields.putIfAbsent(name, () => []).add(node.text);
          break;
        case 'input':
          if (type == 'radio' || type == 'checkbox') {
            final value = node.attributes['value'];
            if (value == null) {
              return null;
            }
            if (name == 'interest') {
              if (!const {'1', '2', '3', '4', '5'}.contains(value)) return null;
              if (int.tryParse(value) == interest) {
                interestTargetAvailable = true;
              }
              if (node.attributes.containsKey('checked')) {
                fields.putIfAbsent(name, () => []).add(interest.toString());
              }
            } else if (node.attributes.containsKey('checked')) {
              fields.putIfAbsent(name, () => []).add(value);
            }
          } else if (type.isEmpty || type == 'hidden' || type == 'text') {
            final value = node.attributes['value'] ?? '';
            if (name == 'interest') {
              return null;
            }
            fields.putIfAbsent(name, () => []).add(value);
          } else {
            return null;
          }
          break;
        case 'select':
          if (name == 'interest') {
            return null;
          }
          final options = node.querySelectorAll('option');
          if (options.isEmpty) {
            return null;
          }
          final selected = options
              .where((o) => o.attributes.containsKey('selected'))
              .toList();
          if (selected.isEmpty || selected.length > 1) {
            return null;
          }
          fields
              .putIfAbsent(name, () => [])
              .add(
                selected.single.attributes['value'] ??
                    selected.single.text.trim(),
              );
          break;
        default:
          return null;
      }
    }

    // A radio group naturally has several same-named nodes but submits a single
    // value; duplicate nodes of other types are rejected.
    final interestRadios = interestNodes
        .where(
          (n) =>
              n.localName?.toLowerCase() == 'input' &&
              (n.attributes['type'] ?? '').toLowerCase().trim() == 'radio',
        )
        .length;
    if (interestNodes.isEmpty ||
        interestRadios != interestNodes.length ||
        !interestTargetAvailable ||
        (fields['interest']?.length ?? 0) > 1) {
      return null;
    }
    // Key fields must come from the current form and their values must
    // round-trip reliably.
    if (fields['tags']?.length != 1 ||
        fields['comment']?.length != 1 ||
        fields['update']?.length != 1) {
      return null;
    }
    fields['interest'] = [interest.toString()];
    return fields.map(
      (key, values) =>
          MapEntry(key, values.length == 1 ? values.single : values),
    );
  }

  /// Reads the selected interest from the current form, used to skip the POST and
  /// to confirm on re-read.
  int? _currentInterest(html_dom.Element form) {
    for (final node in form.querySelectorAll('[name="interest"]')) {
      final tag = node.localName?.toLowerCase() ?? '';
      final type = (node.attributes['type'] ?? '').toLowerCase();
      String? value;
      if (tag == 'input' && (type == 'radio' || type == 'checkbox')) {
        if (!node.attributes.containsKey('checked')) {
          continue;
        }
        value = node.attributes['value'];
      } else if (tag == 'select') {
        for (final option in node.querySelectorAll('option')) {
          if (option.attributes.containsKey('selected')) {
            value = option.attributes['value'] ?? option.text.trim();
            break;
          }
        }
      }
      if (value == null) {
        continue;
      }
      final parsed = int.tryParse(value);
      if (parsed != null && parsed >= 1 && parsed <= 5) {
        return parsed;
      }
    }
    return null;
  }

  static bool _hasAncestorDisabled(
    html_dom.Element node,
    html_dom.Element stop,
  ) {
    var parent = node.parent;
    while (parent != null && parent != stop) {
      if (parent.attributes.containsKey('disabled')) {
        return true;
      }
      parent = parent.parent;
    }
    return false;
  }

  static String _matchGroup(String source, RegExp pattern) {
    final match = pattern.firstMatch(source);
    return match?.group(1) ?? '';
  }

  static String _extractLoginError(String html) {
    final match = RegExp(r'<p class="text">([^<]+)</p>').firstMatch(html);
    final message = match?.group(1)?.trim() ?? '';
    if (message.isNotEmpty) {
      return message;
    }
    return '登录失败，请检查账号密码与验证码';
  }
}

/// Captcha image plus the formhash of this session.
class BangumiWebCaptcha {
  const BangumiWebCaptcha({required this.image, required this.formhash});

  final Uint8List image;
  final String formhash;
}

enum BangumiWebDeleteResult {
  /// Removed remotely.
  deleted,

  /// Not collected remotely in the first place.
  notCollected,

  /// Cookie expired; signing in again is required.
  expired,

  /// Request rejected (stale gh and similar).
  failed,
}

class BangumiWebLoginException implements Exception {
  const BangumiWebLoginException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Web collection read/validation failed (non-200, redirect, missing fields,
/// account mismatch, credential change, and so on).
class BangumiWebCollectionException implements Exception {
  const BangumiWebCollectionException(this.message);

  final String message;

  @override
  String toString() => message;
}
