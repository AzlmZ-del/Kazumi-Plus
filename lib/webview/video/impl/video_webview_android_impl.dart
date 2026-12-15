import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:kazumi/webview/video/video_webview_controller.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:kazumi/utils/media.dart';
import 'package:kazumi/utils/http_headers.dart';
import 'package:kazumi/utils/m3u8_parser.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';

class VideoWebviewAndroidImpl
    extends VideoWebviewController<PlatformInAppWebViewController> {
  PlatformHeadlessInAppWebView? headlessWebView;
  bool hasInjectedScripts = false;
  bool shouldInjectIframeRedirect = false;
  bool useLegacyParser = false;
  String? _hlsSource;
  String? _pendingUrl;
  Timer? _fallback;
  bool _savingPlaylist = false;

  void _clearPlaylist() {
    _savingPlaylist = false;
    _fallback?.cancel();
    _fallback = null;
    _pendingUrl = null;
    _hlsSource = null;
  }

  void _resolve(
    String url, {
    VideoSourceFormat format = VideoSourceFormat.auto,
  }) {
    _clearPlaylist();
    isIframeLoaded = true;
    isVideoSourceLoaded = true;
    videoLoadingEventController.add(false);
    notifyVideoSourceResolved(url, format: format);
  }

  // Native interception and the JS bridge run on different queues.
  void interceptPlaylist(String url) {
    if (_pendingUrl != null || isVideoSourceLoaded) return;
    _pendingUrl = url;
    _scheduleFallback(url);
  }

  void _scheduleFallback(String url) {
    _fallback?.cancel();
    final delay = _hlsSource == url
        ? const Duration(seconds: 2)
        : const Duration(milliseconds: 100);
    _fallback = Timer(delay, () => _resolve(url));
  }

  Future<void> handleHlsPlaylist(List<dynamic> args) async {
    if (isVideoSourceLoaded || _savingPlaylist) return;
    if (args.isEmpty || args.first is! String) return;
    final url = args.first as String;
    if (args.length == 1) {
      if (_hlsSource == url || (_pendingUrl != null && _pendingUrl != url)) {
        return;
      }
      _hlsSource = url;
      if (_pendingUrl == url) _scheduleFallback(url);
      return;
    }
    if (url != _pendingUrl || url != _hlsSource) return;
    final body = args[1];
    final playlist = body is String ? _processedPlaylist(url, body) : null;
    if (playlist == null) {
      _resolve(url);
      return;
    }
    final pending = _fallback;
    _savingPlaylist = true;
    try {
      final file = await savePlaylist(playlist);
      if (pending == _fallback) {
        _resolve(file.path, format: VideoSourceFormat.hls);
      }
    } on Exception {
      if (pending == _fallback) _resolve(url);
    }
  }

  // Only materialize a complete media playlist with remote segment and map URIs.
  String? _processedPlaylist(String url, String body) {
    if (body.length > 1048576) return null;
    if (!_isRemote(url) || body.contains('\x00')) return null;
    final text = body.replaceAll('\r\n', '\n').trim();
    if (text.contains('\r') ||
        !text.startsWith('#EXTM3U\n') ||
        !text.endsWith('\n#EXT-X-ENDLIST')) {
      return null;
    }
    final playlist = M3u8Parser.absolutizeUris(text, url);
    final metadata = RegExp(
      r'^#EXT-X-((VERSION|TARGETDURATION|MEDIA-SEQUENCE):\d+|DISCONTINUITY|PLAYLIST-TYPE:VOD|INDEPENDENT-SEGMENTS)$',
    );
    final map = RegExp(r'^#EXT-X-MAP:URI="([^"]+)"$');
    final duration = RegExp(r'^#EXTINF:\d+(\.\d+)?,');
    var segments = 0;
    var needsSegment = false;
    final lines = playlist.split('\n');
    for (var i = 1; i < lines.length - 1; i++) {
      final line = lines[i].trim();
      if (line.isEmpty || metadata.hasMatch(line)) continue;
      if (duration.hasMatch(line)) {
        if (needsSegment) return null;
        needsSegment = true;
      } else if (line.startsWith('#')) {
        final uri = map.firstMatch(line)?[1];
        if (uri == null || !_isRemote(uri)) return null;
      } else {
        if (!needsSegment || !_isRemote(line)) return null;
        needsSegment = false;
        segments++;
      }
    }
    return segments > 0 && !needsSegment ? playlist : null;
  }

  bool _isRemote(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        (uri.scheme == 'http' || uri.scheme == 'https');
  }

  @override
  Future<void> init({
    String userAgent = '',
    SourceNetworkRoute route = const SourceNetworkRoute.system(),
  }) async {
    headlessWebView ??= PlatformHeadlessInAppWebView(
      PlatformHeadlessInAppWebViewCreationParams(
        initialSettings: InAppWebViewSettings(
          userAgent: resolveWebviewUserAgent(userAgent),
          mediaPlaybackRequiresUserGesture: true,
          cacheEnabled: false,
          blockNetworkImage: true,
          loadsImagesAutomatically: false,
          upgradeKnownHostsToHTTPS: false,
          safeBrowsingEnabled: false,
          mixedContentMode: MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
          geolocationEnabled: false,
        ),
        onWebViewCreated: (controller) {
          debugPrint('[WebView] Created');
          webviewController = controller;
          initEventController.add(true);
        },
        onLoadStart: (controller, url) async {
          logEventController.add('started loading: $url');
        },
        onLoadStop: (controller, url) {
          logEventController.add('loading completed: $url');
        },
        // Native interception also covers frames without access to the JS bridge.
        shouldInterceptRequest: (controller, request) async {
          if (useLegacyParser || isVideoSourceLoaded) return null;
          final url = request.url.toString();
          final lower = url.toLowerCase();
          if (_isAdUrl(lower)) return null;
          if (_isM3U8Url(lower) && request.method == 'GET') {
            interceptPlaylist(url);
          } else if (_pendingUrl == null &&
              (_isM3U8Url(lower) ||
                  _isRangeVideoRequest(lower, request.headers))) {
            _resolve(url);
          }
          return null;
        },
      ),
    );
    await headlessWebView?.run();
  }

  @override
  Future<void> loadUrl(
    String url,
    bool useLegacyParser, {
    int offset = 0,
  }) async {
    await unloadPage();
    this.useLegacyParser = useLegacyParser;
    if (!hasInjectedScripts) {
      addJavaScriptHandlers(useLegacyParser);
      await addUserScripts(useLegacyParser);
      hasInjectedScripts = true;
    }
    count = 0;
    this.offset = offset;
    isIframeLoaded = false;
    isVideoSourceLoaded = false;
    shouldInjectIframeRedirect = true;
    videoLoadingEventController.add(true);

    await webviewController?.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
  }

  void addJavaScriptHandlers(bool useLegacyParser) {
    logEventController.add('Adding LogBridge handler');
    webviewController?.addJavaScriptHandler(
      handlerName: 'LogBridge',
      callback: (args) {
        String message = args[0].toString();
        if (message.contains('about:blank')) {
          return;
        }
        logEventController.add(message);
      },
    );

    if (useLegacyParser) {
      logEventController.add('Adding JSBridgeDebug handler');
      webviewController?.addJavaScriptHandler(
        handlerName: 'JSBridgeDebug',
        callback: (args) {
          String message = args[0].toString();
          logEventController.add('Callback received: $message');
          logEventController.add(
            'If there is audio but no video, please report it to the rule developer.',
          );
          if ((message.contains('http') || message.startsWith('//')) &&
              !message.contains('googleads') &&
              !message.contains('googlesyndication.com') &&
              !message.contains('prestrain.html') &&
              !message.contains('prestrain%2Ehtml') &&
              !message.contains('adtrafficquality')) {
            logEventController.add('Parsing video source $message');
            String encodedUrl = Uri.encodeFull(message);
            if (decodeVideoSource(encodedUrl) != encodedUrl) {
              isIframeLoaded = true;
              isVideoSourceLoaded = true;
              videoLoadingEventController.add(false);
              logEventController.add(
                'Loading video source ${decodeVideoSource(encodedUrl)}',
              );
              unloadPage();
              final videoUrl = decodeVideoSource(encodedUrl);
              notifyVideoSourceResolved(videoUrl);
            }
          }
        },
      );
    } else {
      webviewController?.addJavaScriptHandler(
        handlerName: 'HlsPlaylistBridge',
        callback: handleHlsPlaylist,
      );
      logEventController.add('Adding VideoBridgeDebug handler');
      webviewController?.addJavaScriptHandler(
        handlerName: 'VideoBridgeDebug',
        callback: (args) {
          String message = args[0].toString();
          logEventController.add('Callback received: $message');
          if (message.contains('http') && !isVideoSourceLoaded) {
            if (_savingPlaylist) return;
            if (_pendingUrl != null && message != _pendingUrl) return;
            if (_pendingUrl == message &&
                _hlsSource == message &&
                args.length == 1) {
              return;
            }
            _clearPlaylist();
            logEventController.add('Loading video source: $message');
            isIframeLoaded = true;
            isVideoSourceLoaded = true;
            videoLoadingEventController.add(false);
            unloadPage();
            notifySniffedSource(
              message,
              method: args.elementAtOrNull(1),
              body: args.elementAtOrNull(2),
            );
          }
        },
      );
    }
  }

  static const hlsCaptureScript = r'''
    (() => {
      const installed = new WeakSet();
      function install() {
        const Hls = window.Hls;
        if (typeof Hls?.prototype?.loadSource !== 'function' ||
            !Hls.Events?.LEVEL_LOADED || installed.has(Hls)) return;
        installed.add(Hls);
        const loadSource = Hls.prototype.loadSource;
        Hls.prototype.loadSource = function(source) {
          try {
            const url = new URL(source, document.baseURI);
            url.hash = '';
            if (/^https?:$/.test(url.protocol) && /\.m3u8$/i.test(url.pathname)) {
              const bridge = window.flutter_inappwebview?.callHandler ? window.flutter_inappwebview : window.top.flutter_inappwebview;
              const send = (...args) => bridge?.callHandler('HlsPlaylistBridge', url.href, ...args);
              this.once(Hls.Events.LEVEL_LOADED, (_, data) => {
                const text = data?.details?.m3u8;
                const raw = data?.networkDetails?.response;
                const binary = raw instanceof ArrayBuffer && raw.byteLength > 0 &&
                    !new TextDecoder().decode(raw.slice(0, 32)).trimStart().startsWith('#EXTM3U');
                const processed = binary && data?.details?.url === url.href &&
                    typeof text === 'string' && text.length <= 1048576 &&
                    text.trimStart().startsWith('#EXTM3U') && text.includes('#EXT-X-ENDLIST');
                send(processed ? text : null);
              });
              send();
            }
          } catch (_) {}
          return loadSource.apply(this, arguments);
        };
      }
      document.addEventListener('load', e => {
        if (e.target.tagName === 'SCRIPT') install();
      }, true);
      install();
    })();
  ''';

  Future<void> addUserScripts(bool useLegacyParser) async {
    final List<UserScript> scripts = [];

    if (useLegacyParser) {
      logEventController.add('Adding JSBridgeDebug UserScript');
      const String jsBridgeDebugScript = """
        window.flutter_inappwebview.callHandler('LogBridge', 'JSBridgeDebug script loaded: ' + window.location.href);
        function processIframeElement(iframe) {
          window.flutter_inappwebview.callHandler('LogBridge', 'Processing iframe element');
          let src = iframe.getAttribute('src');
          if (src) {
            window.flutter_inappwebview.callHandler('JSBridgeDebug', src);
          }
        }

        const _observer = new MutationObserver((mutations) => {
          window.flutter_inappwebview.callHandler('LogBridge', 'Scanning for iframes...');
          mutations.forEach(mutation => {
            if (mutation.type === 'attributes' && mutation.target.nodeName === 'IFRAME') {
              processIframeElement(mutation.target);
            } else {
              mutation.addedNodes.forEach(node => {
                if (node.nodeName === 'IFRAME') processIframeElement(node);
                if (node.querySelectorAll) {
                  node.querySelectorAll('iframe').forEach(processIframeElement);
                }
              });
            }
          });  
        });

        _observer.observe(document.documentElement, {
          childList: true,
          subtree: true,
          attributes: true,
          attributeFilter: ['src']
        });
      """;
      scripts.add(
        UserScript(
          source: jsBridgeDebugScript,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
      );
    } else {
      logEventController.add('Adding VideoBridgeDebug UserScripts');
      const String blobParserScript = """
        window.flutter_inappwebview.callHandler('LogBridge', 'BlobParser script loaded: ' + window.location.href);
        const _fetchMethods = new WeakMap();
        const _fetch = window.fetch;
        if (_fetch) {
            window.fetch = function (input, init) {
                const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                return _fetch.apply(window, arguments).then((response) => {
                    _fetchMethods.set(response, method);
                    return response;
                });
            };
        }

        const _r_text = window.Response.prototype.text;
        window.Response.prototype.text = function () {
            return new Promise((resolve, reject) => {
                _r_text.call(this).then((text) => {
                    resolve(text);
                    if (text.trim().startsWith("#EXTM3U")) {
                        window.flutter_inappwebview.callHandler('LogBridge', 'M3U8 source found: ' + this.url);
                        window.flutter_inappwebview.callHandler('VideoBridgeDebug', this.url, _fetchMethods.get(this) || 'GET', text);
                    }
                }).catch(reject);
            });
        }

        const _open = window.XMLHttpRequest.prototype.open;
        window.XMLHttpRequest.prototype.open = function (...args) {
            this.addEventListener("load", () => {
                try {
                    let content = this.responseText;
                    if (content.trim().startsWith("#EXTM3U")) {
                        window.flutter_inappwebview.callHandler('LogBridge', 'M3U8 source found: ' + args[1]);
                        window.flutter_inappwebview.callHandler('VideoBridgeDebug', args[1], args[0], content);
                    };
                } catch {}
            });
            return _open.apply(this, args);
        };
      """;

      const String videoTagParserScript = """
        window.flutter_inappwebview.callHandler('LogBridge', 'VideoTagParser script loaded: ' + window.location.href);
        const _observer = new MutationObserver((mutations) => {
          window.flutter_inappwebview.callHandler('LogBridge', 'Scanning for video elements...');
          for (const mutation of mutations) {
            if (mutation.type === "attributes" && mutation.target.nodeName === "VIDEO") {
              if (processVideoElement(mutation.target)) return;
              continue;
            }
            for (const node of mutation.addedNodes) {
              if (node.nodeName === "VIDEO") {
                if (processVideoElement(node)) return;
              }
              if (node.querySelectorAll) {
                for (const video of node.querySelectorAll("video")) {
                  if (processVideoElement(video)) return;
                }
              }
            }
          }
        });
        function processVideoElement(video) {
          window.flutter_inappwebview.callHandler('LogBridge', 'Scanning video element for source URL');
          let src = video.getAttribute('src');
          if (src && src.includes('http') && !src.startsWith('blob:') && !src.includes('googleads')) {
            src = video.src;
            _observer.disconnect();
            window.flutter_inappwebview.callHandler('LogBridge', 'VIDEO source found: ' + src);
            window.flutter_inappwebview.callHandler('VideoBridgeDebug', src);
            return true;
          }
          const sources = video.getElementsByTagName('source');
          for (let source of sources) {
            src = source.getAttribute('src');
            if (src && src.includes('http') && !src.startsWith('blob:') && !src.includes('googleads')) {
              src = source.src;
              _observer.disconnect();
              window.flutter_inappwebview.callHandler('LogBridge', 'VIDEO source found (source tag): ' + src);
              window.flutter_inappwebview.callHandler('VideoBridgeDebug', src);
              return true;
            }
          }
        }

        function setupVideoProcessing() {
          for (const video of document.querySelectorAll("video")) {
            if (processVideoElement(video)) return;
          }
          _observer.observe(document.body, {
            childList: true,
            subtree: true,
            attributes: true,
            attributeFilter: ['src']
          });
        }
        if (document.readyState === 'loading') {
          document.addEventListener('DOMContentLoaded', setupVideoProcessing);
        } else {
          setupVideoProcessing();
        }
    """;
      scripts.add(
        UserScript(
          source: hlsCaptureScript,
          forMainFrameOnly: false,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
      );
      scripts.add(
        UserScript(
          source: blobParserScript,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
      );
      scripts.add(
        UserScript(
          source: videoTagParserScript,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        ),
      );
    }

    await webviewController?.addUserScripts(userScripts: scripts);
  }

  @override
  Future<void> unloadPage() async {
    _clearPlaylist();
    isVideoSourceLoaded = true;
    await webviewController?.loadUrl(
      urlRequest: URLRequest(url: WebUri("about:blank")),
    );
  }

  @override
  Future<void> dispose() async {
    _clearPlaylist();
    isVideoSourceLoaded = true;
    await headlessWebView?.dispose();
    headlessWebView = null;
    webviewController = null;
    disposeEventControllers();
  }

  bool _isM3U8Url(String lower) {
    final uri = Uri.tryParse(lower);
    if (uri == null) return false;
    return uri.path.endsWith('.m3u8');
  }

  bool _isRangeVideoRequest(String lower, Map<String, String>? headers) {
    if (headers == null) return false;
    final range = headers['Range'] ?? headers['range'];
    if (range == null || !range.startsWith('bytes=')) return false;
    if (lower.endsWith('.js') ||
        lower.endsWith('.css') ||
        lower.endsWith('.html') ||
        lower.endsWith('.json') ||
        lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.svg') ||
        lower.endsWith('.woff') ||
        lower.endsWith('.woff2') ||
        lower.endsWith('.wasm')) {
      return false;
    }
    return true;
  }

  bool _isAdUrl(String lower) {
    return lower.contains('googleads') ||
        lower.contains('googlesyndication') ||
        lower.contains('adtrafficquality') ||
        lower.contains('doubleclick');
  }
}
