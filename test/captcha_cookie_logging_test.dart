import 'dart:async';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/network/source_proxy_lease.dart';
import 'package:kazumi/services/plugin/captcha_verification_service.dart';
import 'package:kazumi/services/plugin/plugin_cookie_manager.dart';
import 'package:kazumi/webview/captcha/captcha_webview_controller.dart';
import 'package:kazumi/webview/captcha/impl/captcha_webview_linux_impl.dart';
import 'package:logger/logger.dart';

const _cookie =
    'session=r10-session-sentinel; cf_clearance=r10-clearance-sentinel';
const _url = 'https://captcha.example/search';

class _Captcha extends CaptchaWebviewController<Object> {
  _Captcha(this.cookies);
  final String cookies;
  int unloads = 0;

  @override
  Future<void> init({
    String userAgent = '',
    SourceNetworkRoute route = const SourceNetworkRoute.system(),
  }) async {
    initEventController.add(true);
  }

  @override
  Future<void> loadPage(String url, String xpath, {String? inputXpath}) async {}
  @override
  Future<void> loadPageForButtonClick(String url, String xpath) async {}
  @override
  Future<String> getCookieString(String pageUrl) async => cookies;
  @override
  Future<String> getUserAgent() async => 'synthetic-agent';
  @override
  Future<String> getPageHtml() async => '<html>verified</html>';
  @override
  Future<void> unloadPage() async {
    unloads++;
  }

  @override
  Future<void> dispose() async {
    await captchaImageFoundController.close();
    await captchaDisappearedController.close();
    await initEventController.close();
    await logEventController.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Webview implements Webview {
  _Webview(this.cookies);
  final List<WebviewCookie> cookies;
  @override
  Future<List<WebviewCookie>> getAllCookies() async => cookies;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final cancel in [false, true]) {
    for (final cookies in [_cookie, '']) {
      test(
        'captcha ${cancel ? 'cancel' : 'success'} preserves cookies without logging values (${cookies.isEmpty ? 'empty' : 'populated'})',
        () async {
          final lines = <String>[];
          void capture(OutputEvent event) => lines.addAll(event.lines);
          final oldLevel = Logger.level;
          Logger.level = Level.trace;
          Logger.addOutputListener(capture);
          addTearDown(() {
            Logger.removeOutputListener(capture);
            Logger.level = oldLevel;
          });
          final view = _Captcha(cookies);
          final service = CaptchaVerificationService(
            resolver: SourceNetworkResolver(
              isAndroid: false,
              isVpnActive: () async => false,
              startGateway: () async => throw StateError('Unexpected gateway'),
              defaultRoute: (_) => const SourceNetworkRoute.system(),
            ),
            webviewFactory: () => view,
            acquireLease: (_, {cancelled}) async =>
                SourceProxyLease(() async {}),
          );
          addTearDown(service.dispose);
          final plugin =
              'r10-${cancel ? 'cancel' : 'success'}-${cookies.isEmpty}';
          if (cancel) {
            await service.loadForCaptcha(_url, '//img');
            await service.cancelAndSave(plugin);
          } else {
            final result = Completer<String>();
            await service.loadForButtonClick(
              url: _url,
              buttonXpath: '//button',
              pluginName: plugin,
              onVerified: result.complete,
            );
            view.captchaDisappearedController.add(null);
            expect(await result.future, '<html>verified</html>');
          }
          expect(view.unloads, 1);
          final saved = await PluginCookieManager.instance.loadForRequest(
            plugin,
            Uri.parse(_url),
          );
          expect(saved.map((c) => '${c.name}=${c.value}').join('; '), cookies);
          if (cookies.isNotEmpty) {
            expect(
              PluginCookieManager.instance.userAgentFor(plugin),
              'synthetic-agent',
            );
            expect(lines.join('\n'), contains('Cookies saved for plugin:'));
          }
          expect(lines.join('\n'), isNot(contains('r10-session-sentinel')));
          expect(lines.join('\n'), isNot(contains('r10-clearance-sentinel')));
        },
      );
    }
  }

  for (final populated in [true, false]) {
    test(
      'Linux cookie read preserves output without secret log events ($populated)',
      () async {
        final view = CaptchaWebviewLinuxImpl();
        view.webviewController = _Webview(
          populated
              ? [
                  WebviewCookie.fromJson({
                    'name': 'session',
                    'value': 'r10-session-sentinel',
                    'domain': 'captcha.example',
                    'path': '/',
                  }),
                  WebviewCookie.fromJson({
                    'name': 'cf_clearance',
                    'value': 'r10-clearance-sentinel',
                    'domain': 'captcha.example',
                    'path': '/',
                  }),
                ]
              : [],
        );
        final logs = <String>[];
        final sub = view.onLog.listen(logs.add);
        addTearDown(() async {
          await sub.cancel();
          await view.captchaImageFoundController.close();
          await view.captchaDisappearedController.close();
          await view.initEventController.close();
          await view.logEventController.close();
        });
        expect(await view.getCookieString(_url), populated ? _cookie : '');
        await pumpEventQueue();
        expect(logs.join('\n'), isNot(contains('r10-session-sentinel')));
        expect(logs.join('\n'), isNot(contains('r10-clearance-sentinel')));
      },
    );
  }
}
