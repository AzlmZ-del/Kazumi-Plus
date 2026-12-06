import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/network_config.dart';
import 'package:kazumi/services/network/proxy_aware_image_cache_manager.dart';
import 'package:kazumi/services/network/source_network_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

// These public fixtures are for a loopback server, never production identity.
const _certificate = 'test/fixtures/tls/localhost-cert.pem';
const _key = 'test/fixtures/tls/localhost-key.pem';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpOverrides? originalOverrides;
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late HttpServer origin;
  late HttpServer proxy;
  final tunnels = <Socket>[];
  var connections = 0;
  var originRequests = 0;

  setUpAll(() async {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    directory = await Directory('tmp').createTemp('proxy-tls-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.absolute.path);
    Hive.init(directory.absolute.path);
    await GStorage.init();
    await GStorage.putSetting(SettingsKeys.imageAcceleration, 'direct');
    final context = SecurityContext()
      ..useCertificateChain(_certificate)
      ..usePrivateKey(_key);
    origin = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    origin.listen((request) async {
      originRequests++;
      request.response.write('verified');
      await request.response.close();
    }, onError: (Object _) {});
    proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    proxy.listen((request) async {
      expect(request.method, 'CONNECT');
      connections++;
      final upstream = await Socket.connect(
        InternetAddress.loopbackIPv4,
        origin.port,
      );
      request.response.statusCode = HttpStatus.ok;
      final downstream = await request.response.detachSocket(
        writeHeaders: true,
      );
      tunnels.addAll([upstream, downstream]);
      unawaited(
        upstream
            .cast<List<int>>()
            .pipe(downstream)
            .then<void>((_) {}, onError: (Object _) {}),
      );
      unawaited(
        downstream
            .cast<List<int>>()
            .pipe(upstream)
            .then<void>((_) {}, onError: (Object _) {}),
      );
    });
    await GStorage.putSetting(SettingsKeys.proxyEnable, true);
    await GStorage.putSetting(SettingsKeys.proxyUrl, '127.0.0.1:${proxy.port}');
  });

  tearDownAll(() async {
    DioFactory.reset();
    await ProxyAwareImageCacheManager.instance.dispose();
    for (final socket in tunnels) {
      socket.destroy();
    }
    await proxy.close(force: true);
    await origin.close(force: true);
    await Hive.close();
    HttpOverrides.global = originalOverrides;
    PathProviderPlatform.instance = originalPaths;
    await directory.delete(recursive: true);
  });

  for (final path in ['ordinary', 'source', 'image']) {
    Future<String> fetch(Uri uri) async {
      if (path == 'image') {
        final response = await ProxyAwareImageCacheManager
            .instance
            .config
            .fileService
            .get(uri.toString());
        return String.fromCharCodes(
          await response.content.expand((chunk) => chunk).toList(),
        );
      }
      final dio = path == 'source'
          ? DioFactory.pluginForRoute(SourceNetworkService.defaultRoute(uri))
          : DioFactory.createForConfig(NetworkConfig.fromSettings());
      try {
        return (await dio.get<String>(
          uri.toString(),
          options: Options(responseType: ResponseType.plain),
        )).data!;
      } finally {
        DioFactory.reset();
        dio.close(force: true);
      }
    }

    test('$path proxy rejects an untrusted certificate before HTTP', () async {
      final before = originRequests;
      final tunnelCount = connections;
      await expectLater(
        fetch(Uri.https('localhost:${origin.port}', '/untrusted')),
        throwsA(
          predicate(
            (error) => error.toString().contains('CERTIFICATE_VERIFY_FAILED'),
          ),
        ),
      );
      expect(connections, greaterThan(tunnelCount));
      expect(originRequests, before);
    });

    test(
      '$path proxy accepts a trusted certificate with a matching host',
      () async {
        final trusted = SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificates(_certificate);
        final client = HttpClient(context: trusted);
        try {
          final tunnelCount = connections;
          final body = await HttpOverrides.runZoned(
            () => fetch(Uri.https('localhost:${origin.port}', '/trusted')),
            createHttpClient: (_) => client,
          );
          expect(body, 'verified');
          expect(connections, greaterThan(tunnelCount));
        } finally {
          client.close(force: true);
        }
      },
    );

    test(
      '$path proxy rejects a trusted certificate for the wrong host',
      () async {
        final trusted = SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificates(_certificate);
        final client = HttpClient(context: trusted);
        try {
          final before = originRequests;
          await expectLater(
            HttpOverrides.runZoned(
              () => fetch(
                Uri.https('wrong-host.invalid:${origin.port}', '/wrong-host'),
              ),
              createHttpClient: (_) => client,
            ),
            throwsA(
              predicate(
                (error) =>
                    error.toString().contains('CERTIFICATE_VERIFY_FAILED'),
              ),
            ),
          );
          expect(originRequests, before);
        } finally {
          client.close(force: true);
        }
      },
    );
  }
}
