import 'dart:async';

import 'package:kazumi/services/network/source_network_service.dart';
import 'package:kazumi/services/network/source_proxy_lease.dart';
import 'package:kazumi/services/network/source_webview_network.dart';
import 'package:kazumi/services/plugin/plugin_cookie_manager.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/utils/async_single_flight.dart';
import 'package:kazumi/webview/captcha/captcha_webview_controller.dart';

/// CAPTCHA verification service.
///
/// Three verification flows load the search page and wait for verification:
///
/// - **Type 1: image CAPTCHA** ([loadForCaptcha] + [submitCaptcha]).
///   Send detected images to the UI through [onCaptchaImageUrl], then fill in
///   and submit the user input. The image disappearing signals success.
/// - **Type 2: automatic button click** ([loadForButtonClick]).
///   Click the detected button; its disappearance or navigation signals success.
/// - **Type 3: custom JavaScript verification** ([loadForCustomScript]).
///   Inject the rule script; KazumiCaptcha.done or a true return signals success.
///
/// After verification, harvest page HTML and save cookies and User-Agent to
/// [PluginCookieManager], then pass the HTML to onVerified. The UI displays
/// parsed results or falls back to another search.
class CaptchaVerificationService {
  CaptchaVerificationService({
    SourceNetworkResolver? resolver,
    CaptchaWebviewController Function()? webviewFactory,
    Future<SourceProxyLease> Function(
      SourceNetworkRoute, {
      Future<void>? cancelled,
    })?
    acquireLease,
  }) : _resolver = resolver ?? SourceNetworkService.resolver,
       _factory =
           webviewFactory ?? CaptchaWebviewControllerFactory.getController,
       _acquireLease = acquireLease ?? SourceWebviewNetwork.acquire;

  final SourceNetworkResolver _resolver;
  final CaptchaWebviewController Function() _factory;
  final Future<SourceProxyLease> Function(
    SourceNetworkRoute, {
    Future<void>? cancelled,
  })
  _acquireLease;
  final _cancelled = Completer<void>();
  Future<void>? _initializing;
  Future<void>? _disposing;
  SourceProxyLease? _lease;
  bool _directConnection = false;

  void applyRuleNetwork(bool directConnection) {
    _directConnection = directConnection;
  }

  CaptchaWebviewController? _controller;

  /// The rule UA must match subsequent dio requests; otherwise clearance
  /// cookies become invalid immediately due to the UA mismatch.
  String _ruleUserAgent = '';

  /// Set the rule UA before loading the first page.
  void applyRuleUserAgent(String userAgent) {
    _ruleUserAgent = userAgent;
  }

  final StreamController<String?> _captchaImageStreamController =
      StreamController<String?>.broadcast();

  Stream<String?> get onCaptchaImageUrl => _captchaImageStreamController.stream;

  StreamSubscription? _imageFoundSub;
  StreamSubscription? _disappearedSub;
  StreamSubscription? _logSub;

  bool _isInitialized = false;
  bool _disposed = false;
  String _pageUrl = '';

  /// Share finalization: harvesting takes seconds, and cancellation may otherwise
  /// read and unload the same WebView concurrently. Joining the same task also
  /// makes [cancelAndSave] await finalization before the caller disposes the view.
  final AsyncSingleFlight<String> _finalize = AsyncSingleFlight<String>();

  bool _outcomeClaimed = false;

  /// Claim the right to deliver the outcome to the UI.
  ///
  /// Finalization and outcome ownership may differ: success can start finalization
  /// before cancellation claims the outcome. Arbitrate separately: [cancelAndSave]
  /// claims synchronously; success claims after finalization. The later claim loses.
  bool _claimOutcome() {
    if (_outcomeClaimed) return false;
    _outcomeClaimed = true;
    return true;
  }

  /// Listen for verification and deliver harvested HTML to [onVerified].
  ///
  /// [onFinalizing] fires on verification before finalization takes several seconds.
  /// Callers with a verification timeout must use this event, not [onVerified],
  /// to avoid timing out a successful verification during finalization.
  void _listenForVerification(
    String pluginName,
    void Function(String pageHtml) onVerified, {
    String logPrefix = '',
    void Function()? onFinalizing,
  }) {
    final controller = _controller;
    if (controller == null) return;

    Future<void> onDisappeared() async {
      _disappearedSub?.cancel();
      // Read again: dispose may have cleared the controller since subscription.
      final current = _controller;
      if (current == null) return;
      onFinalizing?.call();
      final pageHtml = await _finalize.run(
        () => _saveCookiesAndUnload(current, pluginName, logPrefix: logPrefix),
      );
      if (_disposed || !_claimOutcome()) return;
      onVerified(pageHtml);
    }

    _disappearedSub?.cancel();
    _disappearedSub = controller.onCaptchaDisappeared.listen((_) {
      onDisappeared();
    });
  }

  Future<void> _ensureInitialized() {
    if (_isInitialized || _disposed) return Future.value();
    return _initializing ??= _initialize();
  }

  Future<void> _initialize() async {
    try {
      final route = SourceWebviewNetwork.adaptRoute(
        await Future.any<SourceNetworkRoute>([
          _resolver.resolve(directConnection: _directConnection),
          _cancelled.future.then<SourceNetworkRoute>(
            (_) => throw const SourceProxyLeaseCancelled(),
          ),
        ]),
      );
      _lease = await _acquireLease(route, cancelled: _cancelled.future);
      if (_disposed || _cancelled.isCompleted) {
        throw const SourceProxyLeaseCancelled();
      }
      final controller = _factory();
      _controller = controller;
      final initialized = controller.onInitialized.first;
      _logSub = controller.onLog.listen((message) => KazumiLogger().d(message));
      final ready = await Future.wait<bool>([
        Future.sync(
          () => controller.init(userAgent: _ruleUserAgent, route: route),
        ).then((_) => true),
        initialized,
      ], eagerError: true).timeout(const Duration(seconds: 10));
      if (!ready.last) throw StateError('验证码 WebView 初始化失败');
      if (_disposed || _cancelled.isCompleted) {
        throw const SourceProxyLeaseCancelled();
      }
      _isInitialized = true;
    } catch (_) {
      await _disposeViewAndRelease();
      rethrow;
    }
  }

  /// Load a page and start monitoring CAPTCHA images.
  ///
  /// [url] is the page URL.
  /// [captchaXpath] selects the CAPTCHA image.
  /// [inputXpath] optionally selects an input to focus before CAPTCHA detection.
  Future<void> loadForCaptcha(
    String url,
    String captchaXpath, {
    String? inputXpath,
  }) async {
    _pageUrl = url;
    await _ensureInitialized();
    if (_disposed || _cancelled.isCompleted || _controller == null) return;

    _imageFoundSub?.cancel();
    _imageFoundSub = _controller!.onCaptchaImageFound.listen((src) {
      KazumiLogger().i(
        '[CaptchaVerificationService] Captcha image found: $src',
      );
      if (!_captchaImageStreamController.isClosed) {
        _captchaImageStreamController.add(src);
      }
    });

    await _controller!.loadPage(url, captchaXpath, inputXpath: inputXpath);
    KazumiLogger().i('[CaptchaVerificationService] Page loading: $url');
  }

  /// Fill in [captchaCode] and click [buttonXpath] to submit.
  ///
  /// [onFinalizing] fires on verification, seconds before [onVerified].
  Future<void> submitCaptcha({
    required String captchaCode,
    required String inputXpath,
    required String buttonXpath,
    required String pluginName,
    required void Function(String pageHtml) onVerified,
    void Function()? onFinalizing,
  }) async {
    if (_controller == null) {
      KazumiLogger().w(
        '[CaptchaVerificationService] submitCaptcha called before init',
      );
      return;
    }

    KazumiLogger().i(
      '[CaptchaVerificationService] Submitting captcha code via interact',
    );

    _listenForVerification(pluginName, onVerified, onFinalizing: onFinalizing);
    await _controller!.submitCaptchaInteract(
      captchaCode,
      inputXpath,
      buttonXpath,
    );
  }

  /// Load [url] and automatically click [buttonXpath] when detected.
  Future<void> loadForButtonClick({
    required String url,
    required String buttonXpath,
    required String pluginName,
    required void Function(String pageHtml) onVerified,
  }) async {
    _pageUrl = url;
    await _ensureInitialized();
    if (_disposed || _cancelled.isCompleted || _controller == null) return;

    _listenForVerification(pluginName, onVerified, logPrefix: '(type2) ');
    await _controller!.loadPageForButtonClick(url, buttonXpath);
    KazumiLogger().i(
      '[CaptchaVerificationService] (type2) Page loading for button click: $url',
    );
  }

  /// Load [url] and inject the rule verification [script].
  Future<void> loadForCustomScript({
    required String url,
    required String script,
    required String pluginName,
    required void Function(String pageHtml) onVerified,
  }) async {
    _pageUrl = url;
    await _ensureInitialized();
    if (_disposed || _cancelled.isCompleted || _controller == null) return;

    _listenForVerification(pluginName, onVerified, logPrefix: '(type3) ');
    await _controller!.loadPageForCustomScript(url, script);
    KazumiLogger().i(
      '[CaptchaVerificationService] (type3) Page loading for custom script: $url',
    );
  }

  /// Cancel verification: claim the outcome and save existing cookies.
  ///
  /// Claim before any await so a concurrent success cannot deliver onVerified;
  /// the caller then finalizes the operation as cancelled.
  Future<void> cancelAndSave(String pluginName) async {
    _claimOutcome();
    if (!_cancelled.isCompleted) _cancelled.complete();
    try {
      await _initializing;
    } catch (_) {}
    _disappearedSub?.cancel();
    _disappearedSub = null;
    // Capture locally: dispose may clear _controller between awaits.
    final controller = _controller;
    if (controller == null || _pageUrl.isEmpty) return;
    // Join any success finalization already running and wait for cookies to save.
    await _finalize.run(
      () => _saveCookiesAndUnload(
        controller,
        pluginName,
        logPrefix: 'on cancel ',
        harvestHtml: false,
      ),
    );
  }

  /// Save cookies and User-Agent, then unload the page.
  ///
  /// When [harvestHtml] is true, return the verified page HTML for the caller
  /// to parse search results directly; cancellation skips harvesting.
  ///
  /// Must not throw: success and cancellation share this Future. An exception
  /// would prevent onVerified and skip dispose and fallback search in onDismiss.
  /// Catch errors here and return any content already harvested.
  Future<String> _saveCookiesAndUnload(
    CaptchaWebviewController controller,
    String pluginName, {
    String logPrefix = '',
    bool harvestHtml = true,
  }) async {
    String pageHtml = '';
    try {
      // Harvest first: let the result page settle and JS cookies persist before reading.
      if (harvestHtml) {
        pageHtml = await _waitForPageHtml(controller);
        KazumiLogger().i(
          '[CaptchaVerificationService] ${logPrefix}Harvested page html length: ${pageHtml.length}',
        );
      }
      final cookieString = await controller.getCookieString(_pageUrl);
      final userAgent = await controller.getUserAgent();
      if (cookieString.isNotEmpty) {
        await PluginCookieManager.instance.saveFromWebView(
          pluginName,
          _pageUrl,
          cookieString,
          userAgent: userAgent,
        );
        KazumiLogger().i(
          '[CaptchaVerificationService] ${logPrefix}Cookies saved for plugin: $pluginName',
        );
      }
      await controller.unloadPage();
    } catch (error, stackTrace) {
      KazumiLogger().w(
        '[CaptchaVerificationService] ${logPrefix}Finalize failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
    return pageHtml;
  }

  /// Wait for the verified page to finish loading and return its HTML.
  /// Poll briefly because CAPTCHA disappearance may precede page load completion;
  /// return an empty string on timeout so the caller retries the search.
  Future<String> _waitForPageHtml(CaptchaWebviewController controller) async {
    const maxAttempts = 10;
    const interval = Duration(milliseconds: 300);
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (_disposed) return '';
      final html = await controller.getPageHtml();
      if (html.trim().isNotEmpty) return html;
      await Future.delayed(interval);
    }
    return '';
  }

  Future<void> _disposeViewAndRelease() async {
    final controller = _controller;
    _controller = null;
    final lease = _lease;
    _lease = null;
    _isInitialized = false;
    try {
      await _logSub?.cancel();
      _logSub = null;
      if (controller != null) {
        try {
          await controller.unloadPage();
        } catch (_) {}
        await controller.dispose();
      }
    } finally {
      await lease?.release();
    }
  }

  Future<void> dispose() => _disposing ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    if (!_cancelled.isCompleted) _cancelled.complete();
    await _imageFoundSub?.cancel();
    await _disappearedSub?.cancel();
    try {
      await _initializing;
    } catch (_) {}
    if (_finalize.isRunning) {
      try {
        await _finalize.run(() async => '');
      } catch (_) {}
    }
    try {
      await _disposeViewAndRelease();
    } finally {
      await _captchaImageStreamController.close();
    }
  }
}
