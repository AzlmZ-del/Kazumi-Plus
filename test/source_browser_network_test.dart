import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/network/proxy_utils.dart';
import 'package:kazumi/services/network/source_network_route.dart';
import 'package:kazumi/services/network/source_webview_network.dart';
import 'package:logger/logger.dart';

void main() {
  final proxy = SourceNetworkRoute.proxy(Uri.parse('http://127.0.0.1:7897'));
  final directRoutes = [
    const SourceNetworkRoute.direct(),
    SourceNetworkRoute.gateway(9000),
  ];

  test('only Android and Windows support forced direct connections', () {
    expect(
      SourceWebviewNetwork.supportsForcedDirect,
      Platform.isAndroid || Platform.isWindows,
    );
  });

  for (final route in [
    const SourceNetworkRoute.system(),
    proxy,
    if (Platform.isWindows) ...directRoutes,
  ]) {
    test('desktop browser opens ${route.mode.name} without a notice', () async {
      final result = await SourceWebviewNetwork.acquireForBrowser(route);
      addTearDown(result.lease.release);
      expect(result.notice, isNull);
    });
  }

  if (Platform.isWindows) {
    test(
      'Windows accepts forced direct when resolving video sources',
      () async {
        final lease = await SourceWebviewNetwork.acquire(
          const SourceNetworkRoute.direct(),
        );
        await lease.release();
      },
    );
  }

  for (final route in directRoutes) {
    test(
      '${route.mode.name} uses a valid HTTP proxy only when unsupported',
      () {
        final previousLevel = Logger.level;
        addTearDown(() => Logger.level = previousLevel);
        Logger.level = Level.off;
        final adapted = SourceWebviewNetwork.adaptRoute(
          route,
          forcedDirectSupported: false,
          fallback: (_) => proxy,
        );
        expect(adapted, proxy);
        expect(adapted.isDirect, isFalse);
        expect(ProxyUtils.parseProxyUrl(adapted.proxyUrl!), (
          '127.0.0.1',
          7897,
        ));
        expect(
          SourceWebviewNetwork.adaptRoute(
            route,
            forcedDirectSupported: true,
            fallback: (_) => throw StateError('must not downgrade'),
          ),
          route,
        );
      },
    );
  }

  test('non-direct routes are never rewritten by the downgrade', () {
    for (final route in [const SourceNetworkRoute.system(), proxy]) {
      expect(
        SourceWebviewNetwork.adaptRoute(
          route,
          forcedDirectSupported: false,
          fallback: (_) =>
              throw StateError('must not rewrite ${route.mode.name}'),
        ),
        route,
      );
    }
  });
}
