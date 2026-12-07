import 'dart:async';
import 'package:webview_windows/webview_windows.dart';
import 'package:kazumi/webview/video/video_webview_controller.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';
import 'package:kazumi/utils/http_headers.dart';

class VideoWebviewWindowsImpl
    extends VideoWebviewController<WebviewController> {
  final List<StreamSubscription> subscriptions = [];

  HeadlessWebview? headlessWebview;

  @override
  Future<void> init({
    String userAgent = '',
    SourceNetworkRoute route = const SourceNetworkRoute.system(),
  }) async {
    await _setupProxy(route);
    headlessWebview ??= HeadlessWebview();
    await headlessWebview!.run();
    await headlessWebview!.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
    await _applyUserAgent(userAgent);
    initEventController.add(true);
  }

  /// WebView2 only allows setting the UA after the instance starts, so this
  /// runs after [HeadlessWebview.run].
  Future<void> _applyUserAgent(String ruleUserAgent) async {
    final resolved = resolveWebviewUserAgent(ruleUserAgent);
    try {
      await headlessWebview!.setUserAgent(resolved);
      KazumiLogger().i('WebView: UA 已设置 $resolved');
    } catch (e) {
      KazumiLogger().w('WebView: UA 设置失败 $e');
    }
  }

  /// WebView2 creates its environment once per process, so proxy arguments are
  /// only accepted on first use. Direct routes force DIRECT via
  /// `--no-proxy-server`; otherwise use the route's proxy.
  Future<void> _setupProxy(SourceNetworkRoute route) async {
    final arguments = route.isDirect
        ? '--no-proxy-server'
        : (route.proxyUrl == null ? null : '--proxy-server=${route.proxyUrl}');
    if (arguments == null) {
      return;
    }

    try {
      await WebviewController.initializeEnvironment(
        additionalArguments: arguments,
      );
      KazumiLogger().i('WebView: 网络参数 $arguments');
    } catch (e) {
      KazumiLogger().e('WebView: 设置网络参数失败 $e');
    }
  }

  @override
  Future<void> loadUrl(
    String url,
    bool useLegacyParser, {
    int offset = 0,
  }) async {
    await unloadPage();
    count = 0;
    this.offset = offset;
    isIframeLoaded = false;
    isVideoSourceLoaded = false;
    videoLoadingEventController.add(true);
    subscriptions.add(
      headlessWebview!.onM3USourceLoaded.listen((data) {
        if (headlessWebview == null) return;
        String url = data['url'] ?? '';
        if (url.isEmpty) {
          return;
        }
        unloadPage();
        isIframeLoaded = true;
        isVideoSourceLoaded = true;
        videoLoadingEventController.add(false);
        logEventController.add('Loading m3u8 source: $url');
        notifySniffedSource(
          url,
          method: data['method'],
          body: data['responseBody'],
          format: VideoSourceFormat.hls,
        );
      }),
    );
    subscriptions.add(
      headlessWebview!.onVideoSourceLoaded.listen((data) {
        if (headlessWebview == null) return;
        String url = data['url'] ?? '';
        if (url.isEmpty) {
          return;
        }
        unloadPage();
        isIframeLoaded = true;
        isVideoSourceLoaded = true;
        videoLoadingEventController.add(false);
        logEventController.add('Loading video source: $url');
        notifyVideoSourceResolved(url);
      }),
    );
    await headlessWebview!.loadUrl(url);
  }

  @override
  Future<void> unloadPage() async {
    for (final s in subscriptions) {
      try {
        s.cancel();
      } catch (_) {}
    }
    subscriptions.clear();
    await redirect2Blank();
  }

  @override
  Future<void> dispose() async {
    for (final s in subscriptions) {
      try {
        s.cancel();
      } catch (_) {}
    }
    subscriptions.clear();
    await headlessWebview?.dispose();
    headlessWebview = null;
    disposeEventControllers();
  }

  // The webview_windows package has no method to unload the current page.
  // The loadUrl method opens a new tab, which can lead to memory leaks.
  // Disposing the webview controller would require reinitialization when
  // switching episodes, which is costly.
  // Redirecting to a blank page is therefore used as an unload substitute.
  Future<void> redirect2Blank() async {
    if (headlessWebview == null) return;
    try {
      await headlessWebview!.executeScript('''
        window.location.href = 'about:blank';
      ''');
    } catch (e) {
      KazumiLogger().d('WebView: redirect2Blank skipped (likely disposed): $e');
    }
  }
}
