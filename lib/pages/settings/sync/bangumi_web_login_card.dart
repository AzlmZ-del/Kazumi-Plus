import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_list.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/services/backup/local_backup_service.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/bangumi_sync_service.dart';
import 'package:kazumi/services/sync/bangumi_web_session.dart';
import 'package:kazumi/services/sync/webdav.dart';

/// The "Web login" card in sync settings.
///
/// Bangumi's OpenAPI has no endpoint for deleting collections; only the web
/// page can. So we log in via the web page with the email and password to
/// obtain `chii_auth`, which deletions then need to reach the remote side.
class BangumiWebLoginCard extends StatefulWidget {
  const BangumiWebLoginCard({super.key});

  @override
  State<BangumiWebLoginCard> createState() => _BangumiWebLoginCardState();
}

class _BangumiWebLoginCardState extends State<BangumiWebLoginCard> {
  final _session = BangumiWebSession();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _captchaController = TextEditingController();

  BangumiWebCaptcha? _captcha;
  bool _obscure = true;
  bool _loadingCaptcha = false;
  bool _loggingIn = false;
  bool _checking = false;
  bool _loggedIn = false;

  /// The cookie is still stored locally but the server deems it invalid. The
  /// subtitle then reads "Cookie expired, please log in again", distinct from
  /// "never logged in", which reads "log in to sync deletions to Bangumi".
  bool _expired = false;

  /// The validation request itself failed (offline / timeout). We must **not**
  /// conclude the cookie is invalid then, or the user would assume a re-login is
  /// needed and fill in a captcha for nothing.
  bool _checkFailed = false;
  String? _error;

  /// Bangumi nickname. Web login only yields the UID, so the nickname requires
  /// one `/v0/me` call with the Access Token; if unavailable, fall back to the
  /// UID, which does not affect login itself.
  String _nickname = '';

  /// Keep drag updates local to the interval control.
  final _intervalHours = ValueNotifier<double>(6);

  /// Card expanded state, used only to drive the trailing chevron. When null,
  /// fall back to `initiallyExpanded`.
  bool? _expanded;

  /// The real controller for expanding/collapsing the panel: the auto-collapse
  /// after a successful login-and-save must go through `collapse()`; flipping
  /// only the `_expanded` boolean merely turns the chevron and leaves the panel
  /// untouched (the `ExpansionTile` expand animation is driven by the
  /// controller).
  final ExpansibleController _tileController = ExpansibleController();

  @override
  void initState() {
    super.initState();
    _loadFromStorage();
    // Restoring a local backup replaces the whole account info, so the UI must
    // re-read it from the new cookie.
    _settingsReloaded = GStorage.settingsReloaded.listen((_) {
      if (!mounted) return;
      setState(_loadFromStorage);
      _notifyCredentialsChanged();
    });
  }

  StreamSubscription<void>? _settingsReloaded;

  void _notifyCredentialsChanged() => BangumiSyncService().webCredentialsChanged();

  /// Refresh this card's state from the stored account info; the first frame
  /// and "after restoring a backup" share the same path.
  void _loadFromStorage() {
    // "Login and save" records the email and password, so they are prefilled
    // next time instead of being typed again.
    _emailController.text = _session.savedEmail;
    _passwordController.text = _session.savedPassword;
    _intervalHours.value = GStorage.getSetting(
      SettingsKeys.bangumiWebValidateIntervalHours,
    ).clamp(1, 24).toDouble();
    if (_session.hasStoredCookie) {
      // Read the nickname from the local cache synchronously so the first frame
      // already shows "nickname · UID" without flashing "logged in" first.
      // The real update happens in `_loadNickname()` below, so the UI does not
      // jump.
      _nickname = _session.savedNickname;
      // Within the cache window, reuse the previous result to skip the
      // /subject/1 request on page entry; only query for real when there is no
      // cache (never validated / already expired).
      final cached = _session.cachedValidation;
      if (cached != null) {
        _loggedIn = cached;
        _expired = !cached;
        if (cached) {
          _loadNickname();
        } else {
          // The cache records it as invalid (possibly found by the startup
          // warm-up): an expired cookie must be cleared as well, so old cookies
          // left over from before an upgrade do not linger in the settings box.
          _clearExpiredCookie();
        }
      } else {
        _validate();
      }
    } else {
      // The restored backup has no web login: wipe the previous login traces so
      // the old account is not shown any more.
      _loggedIn = false;
      _expired = false;
      _nickname = '';
    }
    // The captcha is not prefetched here: the card is collapsed by default and
    // `_ensureCaptcha` decides "no request while collapsed", fetching only when
    // the user actually expands it (`onExpansionChanged`).
  }

  /// Load the captcha on demand: request only when there is no image, nothing is
  /// loading, and no login is in progress.
  ///
  /// The captcha and the login must share the same cookie session (see the
  /// comment on `fetchCaptcha`), so an image cannot be cached in advance and
  /// reused; fetch a fresh one on every expand.
  void _ensureCaptcha() {
    if (!mounted) return;
    if (_captcha != null || _loadingCaptcha || _loggingIn || _checking) return;
    if (_loggedIn) return;
    // The form is entirely invisible while collapsed, so do not waste two
    // requests.
    if (!_isExpanded) return;
    _refreshCaptcha();
  }

  @override
  void dispose() {
    _settingsReloaded?.cancel();
    _tileController.dispose();
    _intervalHours.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _captchaController.dispose();
    super.dispose();
  }

  /// Clear the invalid local cookie and also wipe the stale data from the cloud
  /// backup in the background.
  ///
  /// Difference from "Log out": only the login state is cleared; the remembered
  /// email, password and validation interval all stay, so the inputs are still
  /// prefilled when the user logs in again (2026-10-28 user request).
  ///
  /// The cloud sync is fire-and-forget and not awaited — the UI should switch
  /// back to the login form immediately.
  Future<void> _clearExpiredCookie() async {
    await _session.clearInvalidCookie();
    _notifyCredentialsChanged();
    unawaited(WebDav().syncCredentialsAfterCookieExpired());
  }

  Future<void> _validate() async {
    setState(() {
      _checking = true;
      _error = null;
      _checkFailed = false;
    });
    try {
      final ok = await _session.validate();
      KazumiLogger().i('BangumiWebUI: session validate -> $ok');
      // The cookie is still present but validation failed = expired; the
      // never-logged-in case never gets here.
      // It must be read before clearing: `hasStoredCookie` is false afterwards.
      final expired = !ok && _session.hasStoredCookie;
      if (expired) {
        // An expired cookie is useless and would flash "logged in" on the next
        // page entry before falling back to the form.
        // Sync the cloud backup in the background after clearing so the stale
        // data is wiped there too.
        await _clearExpiredCookie();
      }
      if (mounted) {
        setState(() {
          _loggedIn = ok;
          _expired = expired;
        });
      }
      if (ok) await _loadNickname();
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'BangumiWebUI: session validate threw',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        // The request itself failing (offline / timeout) does not mean the
        // cookie is invalid; only mark "check failed" and keep the previous
        // login state to avoid a false "please log in again".
        setState(() => _checkFailed = true);
      }
    } finally {
      if (mounted) {
        setState(() => _checking = false);
        // If the cookie turns out to be expired only after validation, the form
        // shows up now, so add a captcha.
        if (!_loggedIn) _ensureCaptcha();
      }
    }
  }

  /// Fetch the nickname once with the saved Access Token, only for the subtitle.
  ///
  /// This web-login path only has a cookie and cannot obtain the nickname; any
  /// failure is silent and falls back to the UID.
  Future<void> _loadNickname() async {
    final token = GStorage.getSetting(SettingsKeys.bangumiAccessToken).trim();
    if (token.isEmpty) return;
    final webUid = _session.uid > 0
        ? _session.uid
        : GStorage.getSetting(SettingsKeys.bangumiWebUid);
    if (webUid <= 0) return;
    try {
      final user = await BangumiApi.getCurrentUser(accessToken: token);
      if (user == null || user.id != webUid ||
          GStorage.getSetting(SettingsKeys.bangumiWebUid) != webUid ||
          !_session.hasStoredCookie) {
        return;
      }
      final name = user.nickname.trim();
      if (name.isEmpty) return;
      // Persist a copy so the first frame of the next page entry can show it
      // directly without waiting for this request.
      await _session.saveNickname(name);
      if (mounted) setState(() => _nickname = name);
    } catch (e) {
      KazumiLogger().w('BangumiWebUI: load nickname failed', error: e);
    }
  }

  Future<void> _refreshCaptcha() async {
    if (_loadingCaptcha) return;
    setState(() {
      _loadingCaptcha = true;
      _error = null;
    });
    try {
      final captcha = await _session.fetchCaptcha();
      if (mounted) {
        setState(() {
          _captcha = captcha;
          _captchaController.clear();
        });
      }
    } catch (e, stackTrace) {
      KazumiLogger().e(
        'BangumiWebUI: captcha fetch failed',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '验证码获取失败：${_describe(e)}');
      }
    } finally {
      if (mounted) setState(() => _loadingCaptcha = false);
    }
  }

  Future<void> _login() async {
    if (_loggingIn) return;
    final captcha = _captcha;
    if (captcha == null) {
      setState(() => _error = '请先获取验证码');
      return;
    }
    if (_emailController.text.trim().isEmpty ||
        _passwordController.text.isEmpty) {
      setState(() => _error = '请填写账号与密码');
      return;
    }
    if (_captchaController.text.trim().isEmpty) {
      setState(() => _error = '请填写验证码');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _loggingIn = true;
      _error = null;
    });
    try {
      await _session.login(
        email: _emailController.text.trim(),
        password: _passwordController.text,
        captcha: _captchaController.text.trim(),
        formhash: captcha.formhash,
      );
      if (mounted) {
        setState(() {
          _loggedIn = true;
          _expired = false;
          _nickname = '';
          // "Login and save": keep the email and password in the input fields;
          // they are not cleared on a successful login.
          _captchaController.clear();
          _captcha = null;
        });
        KazumiDialog.showToast(message: '已登录，账号密码已保存');
      }
      _notifyCredentialsChanged();
      // Login-and-save succeeded → back up the credentials once automatically
      // (when the user credentials switch is on).
      // fire-and-forget: the panel collapse does not wait for the cloud upload;
      // the service layer raises a prompt on failure.
      unawaited(WebDav().autoBackupCredentialsAfterSave());
      unawaited(inject<LocalBackupService>().autoBackupCredentialsAfterSave());
      // Collapse once configured (same as the "sync server" card): defer to the
      // end of this frame so it is not overridden by the rebuild triggered by
      // the toast/state refresh.
      if (mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _tileController.collapse();
          setState(() => _expanded = false);
        });
      }
      await _loadNickname();
    } catch (e, stackTrace) {
      KazumiLogger().w(
        'BangumiWebUI: login failed. ${_describe(e)}',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = _describe(e));
        // The captcha is single-use, so a fresh one is required after a failure.
        await _refreshCaptcha();
      }
    } finally {
      if (mounted) setState(() => _loggingIn = false);
    }
  }

  Future<void> _logout() async {
    await _session.logout();
    if (!mounted) return;
    setState(() {
      _loggedIn = false;
      _expired = false;
      _nickname = '';
      _captcha = null;
      _captchaController.clear();
      // Logging out also clears the remembered email and password
      // (`BangumiWebSession.logout`); clear the inputs in step, otherwise the
      // previous email and password would remain on screen.
      _emailController.clear();
      _passwordController.clear();
    });
    _notifyCredentialsChanged();
    KazumiDialog.showToast(message: '已退出网页登录');
    // The cloud credential backup is updated along with it (overwritten while
    // other credentials remain, deleted when none is left).
    // fire-and-forget: logging out does not wait for the cloud round trip.
    unawaited(WebDav().syncCredentialsAfterLogout());
    // The form shows up again after logout, so set the captcha up first as well.
    _ensureCaptcha();
  }

  static String _describe(Object error) {
    if (error is BangumiWebLoginException) {
      return error.message;
    }
    return '网络请求失败，请检查网络后重试';
  }

  bool get _busy => _loggingIn || _loadingCaptcha || _checking;

  /// Availability of the three input fields: loading the captcha in the
  /// background must **not** lock them.
  /// The card fetches the image automatically on expand; reusing `!_busy` would
  /// turn the fields disabled just as the user is about to tap into them — focus
  /// lost, keyboard dismissed, looking like "tapping does nothing".
  bool get _formEnabled => !_loggingIn && !_checking;

  /// Whether it is currently expanded. `_expanded` only has a value after the
  /// user taps manually; before the first frame it is derived from
  /// `initiallyExpanded` (always false).
  bool get _isExpanded => _expanded ?? false;

  /// The account label in the subtitle: prefer "nickname · UID 808296", and show
  /// only the UID when there is no nickname.
  ///
  /// The nickname is exchanged with the Access Token; when it fails, `_nickname`
  /// is empty and this degrades automatically.
  String get _accountLabel {
    final uid = _session.uid;
    final uidText = uid > 0 ? 'UID $uid' : '';
    if (_nickname.isNotEmpty) {
      return uidText.isEmpty ? _nickname : '$_nickname · $uidText';
    }
    return uidText.isEmpty ? '已登录，可删除 Bangumi 收藏' : '已登录 · $uidText';
  }

  /// The line inside the card: shows when the cookie was obtained, e.g.
  /// "logged in · 2026-10-25 23:49".
  ///
  /// Accounts logged in by older versions stored no timestamp (value 0); only
  /// "logged in" is shown then.
  String get _loginLabel {
    final at = _session.savedLoginAt;
    if (at <= 0) return '已登录';
    final t = DateTime.fromMillisecondsSinceEpoch(at);
    String two(int v) => v.toString().padLeft(2, '0');
    return '已登录 · ${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }

  /// The three input fields and the captcha image share one height, so the three
  /// controls in a row do not sit at different heights.
  static const double _fieldHeight = 48;

  /// The corner radius matches the other three input fields: the default of
  /// `const OutlineInputBorder()` is 4.
  static const BorderRadius _fieldRadius = BorderRadius.all(Radius.circular(4));

  /// The button group is inset left and right like the divider below: the divider
  /// is `indent: 16 / endIndent: 16`.
  static const double _buttonInset = 16;

  InputDecoration _fieldDecoration({
    required String labelText,
    Widget? suffixIcon,
  }) => InputDecoration(
    labelText: labelText,
    border: const OutlineInputBorder(),
    isDense: true,
    // Keep the vertical padding small: the outer SizedBox already pins
    // _fieldHeight, so this only needs to fit the text; the remaining height is
    // centered by InputDecorator itself, and a larger system font will not
    // overflow 48.
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    suffixIcon: suffixIcon,
  );

  @override
  Widget build(BuildContext context) => TonalCard(
    elevation: kSyncCardElevation,
    child: ExpansionTile(
      controller: _tileController,
      // Always collapsed by default, logged in or not: this card is usually just
      // a glance at the login state, and an open form stretches the page very
      // long. Tap to expand when the form is needed.
      initiallyExpanded: false,
      maintainState: true,
      shape: const Border(),
      collapsedShape: const Border(),
      trailing: SyncExpandChevron(expanded: _isExpanded),
      onExpansionChanged: (value) {
        setState(() => _expanded = value);
        // Add one on every expand: consistent with the web page, the form is
        // ready to fill as soon as it shows.
        // An existing image is not re-requested; `_ensureCaptcha` decides.
        if (value) _ensureCaptcha();
      },
      minTileHeight: kSyncCardTileHeight,
      tilePadding: const EdgeInsets.symmetric(horizontal: 20),
      // The expanded area uses 12dp on all four sides (same as the other five
      // cards).
      childrenPadding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      leading: const Icon(Icons.language_rounded),
      title: const SyncCardTitle('网页登录'),
      subtitle: SyncCardSubtitle(
        _checking
            ? '正在检查登录状态…'
            : _loggedIn
            ? _accountLabel
            : _expired
            ? 'Cookie 失效，请重新登录'
            : _checkFailed
            ? '登录状态检查失败，可稍后重试'
            : '登录后可同步追番状态和删除收藏',
      ),
      children: [
        // The top spacing is provided uniformly by `childrenPadding`'s 12dp, so
        // no placeholder is added here.
        // The previous two lines explaining "Bangumi exposes no open API for
        // deleting collections…" were removed at the user's request.
        if (_loggedIn) _loggedInView() else _loginForm(),
        const SizedBox(height: 20),
        const Divider(height: 1, indent: 16, endIndent: 16),
        // Push the slider down a little so it does not stick to the divider.
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: ValueListenableBuilder<double>(
            valueListenable: _intervalHours,
            builder: (context, hours, _) => SliderTheme(
              // Keep all 24 ticks visible inside the narrower login card.
              data: SliderTheme.of(context).copyWith(
                tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 1),
              ),
              child: SettingsSliderTile(
                leading: Icons.timer_outlined,
                title: const Text('检测间隔'),
                description: const Text('进页面时检查登录状态的间隔，超过就重新校验'),
                value: hours,
                min: 1,
                max: 24,
                divisions: 23,
                smoothSteps: true,
                valueLabel: '${hours.round()} 小时',
                valueLabelWidthReference: '24 小时',
                onChanged: (value) => _intervalHours.value = value,
                onChangeEnd: (value) {
                  final hours = value.round();
                  _intervalHours.value = hours.toDouble();
                  GStorage.putSetting(
                    SettingsKeys.bangumiWebValidateIntervalHours,
                    hours,
                  );
                },
              ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _loggedInView() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      // The "logged in · date" row is inset like the button group and divider
      // below: add 16dp of padding so the check icon's left edge aligns with the
      // "Check again" button and `Divider(indent: 16)`.
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: _buttonInset),
        child: Row(
          children: [
            const Icon(Icons.check_circle_rounded, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _loginLabel,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      // The button group's left and right edges align with the divider below:
      // `Divider(indent: 16, endIndent: 16)` is inset another 16dp inside
      // `childrenPadding`'s 12dp, so the same 16dp is added here.
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: _buttonInset),
        // The two buttons split the row evenly and share the height
        // `kSyncBundledButtonHeight`.
        // `Expanded` + `SizedBox(height:)` is used instead of `stretch`: the
        // `_InputPadding` inside `FilledButton` loosens the constraint to "at most
        // the parent width", so stretch alone cannot reach full width; `Expanded`
        // must provide the tight width and `SizedBox` only pins the height.
        child: Row(
          children: [
            Expanded(
              child: SizedBox(
                height: kSyncBundledButtonHeight,
                child: StateActionButton.tonal(
                  onPressed: _busy ? null : _validate,
                  text: '重新检查',
                  icon: Icons.refresh_rounded,
                  style: syncBundledButtonStyle(context),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: kSyncBundledButtonHeight,
                child: StateActionButton.tonal(
                  onPressed: _busy ? null : _logout,
                  text: '退出登录',
                  icon: Icons.logout_rounded,
                  style: syncBundledButtonStyle(context),
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _loginForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: _fieldHeight,
        child: TextField(
          controller: _emailController,
          enabled: _formEnabled,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.emailAddress,
          decoration: _fieldDecoration(labelText: '邮箱 / 用户名'),
        ),
      ),
      const SizedBox(height: 12),
      SizedBox(
        height: _fieldHeight,
        child: TextField(
          controller: _passwordController,
          enabled: _formEnabled,
          obscureText: _obscure,
          autocorrect: false,
          enableSuggestions: false,
          decoration: _fieldDecoration(
            labelText: '密码',
            suffixIcon: IconButton(
              tooltip: _obscure ? '显示密码' : '隐藏密码',
              onPressed: () => setState(() => _obscure = !_obscure),
              iconSize: 20,
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              icon: Icon(
                _obscure
                    ? Icons.visibility_off_rounded
                    : Icons.visibility_rounded,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      // IntrinsicHeight makes this row's height follow the real height of the
      // input field on the left, while the image box on the right only stretches
      // to the same height; the left side is no longer constrained by an outer
      // hard-coded SizedBox nor sets its own height, so both sides are strictly
      // equal in height.
      IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: TextField(
                controller: _captchaController,
                enabled: _formEnabled,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) => _login(),
                decoration: _fieldDecoration(labelText: '验证码'),
              ),
            ),
            const SizedBox(width: 12),
            _captchaBox(),
          ],
        ),
      ),
      const SizedBox(height: 6),
      // The hint text is centered on the "Captcha" input field on the left, and a
      // placeholder of the image box's width is left on the right.
      Row(
        children: [
          Expanded(
            child: Center(
              child: Text(
                _captcha == null ? '正在获取验证码…' : '看不清就点图片换一张',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          const SizedBox(width: 120),
        ],
      ),
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(
          _error!,
          style: TextStyle(
            color: Theme.of(context).colorScheme.error,
            fontSize: 12,
          ),
        ),
      ],
      const SizedBox(height: 12),
      // The "Get captcha" button has been removed: tapping the captcha box on the
      // right fetches/refreshes it, which duplicated the function.
      //
      // Same spec as "Check again / Log out" in the logged-in state: the left and
      // right edges align with the divider below, and the width covers only half
      // the row. It previously took the right edge from `Align(centerRight)` with
      // an intrinsic width; here it is "an equal-width spacer on the left +
      // Expanded on the right", so the right edge still sits at the right end of
      // the divider, but the width is fixed to half the row (minus the 12dp gap in
      // between), exactly as wide as "Log out".
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: _buttonInset),
        child: Row(
          children: [
            const Expanded(child: SizedBox.shrink()),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: kSyncBundledButtonHeight,
                child: StateActionButton.tonal(
                  onPressed: _busy ? null : _login,
                  text: _loggingIn ? '正在登录…' : '登录并保存',
                  icon: Icons.login_rounded,
                  style: syncBundledButtonStyle(context),
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _captchaBox() {
    final captcha = _captcha;
    final hasImage = captcha != null && captcha.image.isNotEmpty;
    // The height is entirely delegated to the outer IntrinsicHeight + Row(stretch):
    // no size other than width/height is set here.
    // The image is painted with BoxDecoration.image (DecorationImage takes no part
    // in intrinsic size computation), so it does not inflate the Row's intrinsic
    // height and there is no "measured to infinity -> white screen".
    // Image.memory + double.infinity was used before and caused a full-page white
    // screen precisely because it participates in intrinsic measurement.
    return InkWell(
      onTap: _busy ? null : _refreshCaptcha,
      borderRadius: _fieldRadius,
      child: Container(
        width: 120,
        decoration: BoxDecoration(
          // No padding: the image fills the whole box and the corner radius is
          // clipped by BoxDecoration itself.
          image: hasImage
              ? DecorationImage(
                  image: MemoryImage(captcha.image),
                  fit: BoxFit.cover,
                )
              : null,
          border: Border.all(color: Theme.of(context).dividerColor),
          borderRadius: _fieldRadius,
        ),
        child: hasImage
            ? null
            : Center(
                child: _loadingCaptcha
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('点此获取', style: TextStyle(fontSize: 12)),
              ),
      ),
    );
  }
}
