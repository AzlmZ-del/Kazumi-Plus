import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/request/clients/bangumi_client.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/ech_adapter.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late _RecordingAdapter adapter;
  final client = BangumiClient.instance;

  setUpAll(() async {
    Logger.level = Level.off;
    await Directory('tmp').create(recursive: true);
    directory = await Directory('tmp').createTemp('bangumi_transport_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.absolute.path);
    Hive.init(directory.absolute.path);
    await GStorage.init();
  });

  setUp(() async {
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'direct');
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, 'test-token');
    DioFactory.reset();
    adapter = _RecordingAdapter();
    DioFactory.bangumiDio.httpClientAdapter.close();
    DioFactory.bangumiDio.httpClientAdapter = adapter;
  });

  tearDown(DioFactory.reset);

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    expect(
      directory.absolute.path.startsWith(Directory('tmp').absolute.path),
      isTrue,
    );
    await directory.delete(recursive: true);
  });

  for (final mode in ['direct', 'ech', 'mirror']) {
    for (final host in ['api.bgm.tv', 'next.bgm.tv']) {
      for (final method in ['GET', 'POST']) {
        for (final authenticated in [false, true]) {
          test(
            '$mode $method $host auth=$authenticated uses the expected route',
            () async {
              await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
              final url = 'https://$host/v0/me?limit=5';
              if (method == 'GET') {
                await client.get(
                  url,
                  requiresAuth: authenticated,
                  queryParameters: {'offset': 2},
                );
              } else {
                await client.post(
                  url,
                  requiresAuth: authenticated,
                  data: {'test': 'body'},
                  queryParameters: {'offset': 2},
                );
              }
              final request = adapter.requests.single;
              expect(request.method, method);
              expect(
                request.uri.host,
                !authenticated && mode == 'mirror' ? 'api.kazumi.fyi' : host,
              );
              expect(request.uri.path, '/v0/me');
              expect(request.uri.queryParameters, {
                'limit': '5',
                'offset': '2',
              });
              if (method == 'POST') expect(request.data, {'test': 'body'});
              expect(
                request.extra[echExtra.keys.single],
                mode == 'ech' || (authenticated && mode == 'mirror')
                    ? isTrue
                    : isNull,
              );
              expect(
                request.headers['Authorization'],
                authenticated ? 'Bearer test-token' : isNull,
              );
              expect(request.followRedirects, !authenticated);
              expect(request.headers['X-Signature'], isNull);
              expect(
                GStorage.getSetting(SettingsKeys.bangumiAcceleration),
                mode,
              );
            },
          );
        }
      }
    }

    final expectedEch = mode == 'direct' ? isNull : isTrue;
    test(
      '$mode caller metadata cannot redirect authenticated requests',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        await client.get(
          'https://api.bgm.tv/v0/me',
          requiresAuth: true,
          extra: {
            ...echExtra.map((key, _) => MapEntry(key, mode != 'ech')),
            'caller': 'test',
          },
        );
        final request = adapter.requests.single;
        expect(request.uri.host, 'api.bgm.tv');
        expect(request.extra['caller'], 'test');
        expect(request.extra[echExtra.keys.single], expectedEch);
      },
    );

    for (final status in [401, 403, 502]) {
      test(
        '$mode HTTP $status keeps the selected official transport',
        () async {
          await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
          adapter.status = status;
          await expectLater(
            client.get('https://next.bgm.tv/p1/subjects/1', requiresAuth: true),
            throwsA(
              isA<NetworkException>().having(
                (error) => error.statusCode,
                'statusCode',
                status,
              ),
            ),
          );
          final request = adapter.requests.single;
          expect(request.uri.host, 'next.bgm.tv');
          expect(request.extra[echExtra.keys.single], expectedEch);
          expect(GStorage.getSetting(SettingsKeys.bangumiAcceleration), mode);
        },
      );
    }

    test('$mode connection failure keeps the selected transport', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
      adapter.connectionFailure = true;
      await expectLater(
        client.get('https://api.bgm.tv/v0/me', requiresAuth: true),
        throwsA(isA<NetworkException>()),
      );
      final request = adapter.requests.single;
      expect(request.uri.host, 'api.bgm.tv');
      expect(request.extra[echExtra.keys.single], expectedEch);
    });

    for (final url in [
      'https://example.com/v0/me',
      'https://api.bgm.tv.example.com/v0/me',
      'http://api.bgm.tv/v0/me',
      'https://api.bgm.tv:8443/v0/me',
    ]) {
      test('$mode never sends a token to $url', () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        await client.post(
          url,
          requiresAuth: true,
          optionalAuth: true,
          accessToken: 'pinned-token',
        );
        expect(adapter.requests.single.headers['Authorization'], isNull);
      });
    }
  }

  test('anonymous optional auth keeps direct routing without a token', () async {
    await client.post(
      'https://api.bgm.tv/v0/search/subjects',
      optionalAuth: true,
      anonymous: true,
      accessToken: 'pinned-token',
    );
    final request = adapter.requests.single;
    expect(request.headers['Authorization'], isNull);
    expect(request.extra[echExtra.keys.single], isNull);
  });

  test(
    'a later request uses the new selection without changing prior requests',
    () async {
      final modes = ['direct', 'ech', 'mirror', 'direct'];
      for (final mode in modes) {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        await client.post(
          'https://api.bgm.tv/v0/search/subjects',
          optionalAuth: true,
          data: {'keyword': 'test'},
        );
      }
      expect(adapter.requests, hasLength(modes.length));
      for (var index = 0; index < modes.length; index++) {
        final mode = modes[index];
        final request = adapter.requests[index];
        expect(
          request.uri.host,
          mode == 'mirror' ? 'api.kazumi.fyi' : 'api.bgm.tv',
        );
        expect(
          request.extra[echExtra.keys.single],
          mode == 'ech' ? true : isNull,
        );
        expect(
          request.headers['Authorization'],
          mode == 'mirror' ? isNull : 'Bearer test-token',
        );
        expect(
          request.headers['X-Signature'],
          mode == 'mirror' ? isNotEmpty : isNull,
        );
      }
    },
  );
}

class _RecordingAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  int status = 200;
  bool connectionFailure = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (connectionFailure) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'test failure',
      );
    }
    return ResponseBody.fromString(
      jsonEncode(<String, dynamic>{}),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => root;
}
