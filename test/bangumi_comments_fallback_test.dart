import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/ech_adapter.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Records the final routed request without network access.
class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter({this.status = 200});

  final int status;
  final List<String> urls = [];
  final List<Map<String, dynamic>> headers = [];
  final List<Map<String, dynamic>> extras = [];

  /// Statuses to answer with, in order. Falls back to [status] afterwards.
  List<int> statuses = const [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final index = urls.length;
    urls.add(options.uri.toString());
    headers.add(Map<String, dynamic>.from(options.headers));
    extras.add(Map<String, dynamic>.from(options.extra));
    final effective = index < statuses.length ? statuses[index] : status;
    final body = effective == 200
        ? jsonEncode(
            options.uri.path.startsWith('/p1/subjects/')
                ? {'data': [], 'total': 0}
                : <dynamic>[],
          )
        : jsonEncode({'error': 'nope'});
    return ResponseBody.fromString(
      body,
      effective,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory directory;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    Logger.level = Level.off;
    directory = await Directory.systemTemp.createTemp('kazumi_probe_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    DioFactory.reset();
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await directory.delete(recursive: true);
  });

  _RecordingAdapter install({int status = 200}) {
    DioFactory.reset();
    final adapter = _RecordingAdapter(status: status);
    DioFactory.bangumiDio.httpClientAdapter = adapter;
    return adapter;
  }

  setUp(() async {
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, 'tok');
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, true);
  });

  final endpoints = <String, Future<dynamic> Function()>{
    'subject': () => BangumiApi.getBangumiCommentsByID(74435),
    'episode': () => BangumiApi.getBangumiCommentsByEpisodeID(1027),
    'character': () => BangumiApi.getCharacterCommentsByCharacterID(1),
  };

  for (final mode in ['direct', 'ech', 'mirror']) {
    for (final endpoint in endpoints.entries) {
      test(
        '$mode ${endpoint.key} comments keep authentication off the mirror',
        () async {
          await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
          final adapter = install();
          await endpoint.value();
          expect(adapter.urls, hasLength(1));
          expect(
            Uri.parse(adapter.urls.single).host,
            mode == 'mirror' ? 'api.kazumi.fyi' : 'next.bgm.tv',
          );
          expect(
            adapter.headers.single['Authorization'],
            mode == 'mirror' ? isNull : 'Bearer tok',
          );
          expect(
            adapter.headers.single['X-Signature'],
            mode == 'mirror' ? isNotEmpty : isNull,
          );
          expect(
            adapter.extras.single[echExtra.keys.single],
            mode != 'mirror' ? true : isNull,
          );
        },
      );

      for (final status in [401, 403, 502]) {
        test(
          '$mode ${endpoint.key} comments HTTP $status preserves credential isolation',
          () async {
            await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
            final adapter = install(status: status);
            await expectLater(
              endpoint.value(),
              throwsA(
                isA<NetworkException>().having(
                  (error) => error.statusCode,
                  'statusCode',
                  status,
                ),
              ),
            );
            if (mode == 'mirror') {
              // Mirror first, then the same path on the official host over ECH.
              // A 401 there still retries anonymously, so it costs one more hop.
              expect(adapter.urls, hasLength(status == 401 ? 3 : 2));
              expect(
                Uri.parse(adapter.urls.first).host,
                'api.kazumi.fyi',
              );
              expect(adapter.headers.first['Authorization'], isNull);
              expect(adapter.headers.first['X-Signature'], isNotEmpty);
              expect(adapter.extras.first[echExtra.keys.single], isNull);
              for (var index = 1; index < adapter.urls.length; index++) {
                expect(Uri.parse(adapter.urls[index]).host, 'next.bgm.tv');
                expect(adapter.extras[index][echExtra.keys.single], isTrue);
                expect(
                  adapter.headers[index]['Authorization'],
                  index == 1 ? 'Bearer tok' : isNull,
                );
              }
            } else {
              final expectedRequests = status == 401 ? 2 : 1;
              expect(adapter.urls, hasLength(expectedRequests));
              for (var index = 0; index < adapter.urls.length; index++) {
                final authenticated = index == 0;
                expect(
                  Uri.parse(adapter.urls[index]).host,
                  'next.bgm.tv',
                );
                expect(
                  adapter.extras[index][echExtra.keys.single],
                  authenticated || mode == 'ech' ? true : isNull,
                );
                expect(
                  adapter.headers[index]['Authorization'],
                  authenticated ? 'Bearer tok' : isNull,
                );
              }
            }
            expect(GStorage.getSetting(SettingsKeys.bangumiAcceleration), mode);
          },
        );
      }
    }

    if (mode != 'mirror') {
      test(
        '$mode rejected token retries public comments on the selected transport',
        () async {
          await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
          final adapter = install()..statuses = const [401, 200];
          await BangumiApi.getBangumiCommentsByID(253);
          expect(adapter.urls, hasLength(2));
          expect(adapter.headers.first['Authorization'], 'Bearer tok');
          expect(adapter.headers.last['Authorization'], isNull);
          for (var index = 0; index < adapter.urls.length; index++) {
            expect(Uri.parse(adapter.urls[index]).host, 'next.bgm.tv');
            expect(
              adapter.extras[index][echExtra.keys.single],
              index == 0 || mode == 'ech' ? true : isNull,
            );
          }
        },
      );
    }
  }

  // R18 entries serve subject-scoped reads only to authorized callers: the
  // official API answers them anonymously with 404.
  final subjectScoped = <String, Future<dynamic> Function()>{
    'characters': () => BangumiApi.getCharatersByBangumiID(29213),
    'staff': () => BangumiApi.getBangumiStaffByID(29213),
    'relations': () => BangumiApi.getBangumiRelationsByID(29213),
  };

  for (final mode in ['direct', 'ech', 'mirror']) {
    for (final endpoint in subjectScoped.entries) {
      test(
        '$mode ${endpoint.key} attaches the token to subject-scoped reads',
        () async {
          await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
          final adapter = install();
          await endpoint.value();
          expect(adapter.urls, hasLength(1));
          expect(
            adapter.headers.single['Authorization'],
            mode == 'mirror' ? isNull : 'Bearer tok',
          );
          expect(
            adapter.extras.single[echExtra.keys.single],
            mode == 'mirror' ? isNull : isTrue,
          );
        },
      );
    }
  }

  for (final mode in ['direct', 'ech']) {
    for (final endpoint in subjectScoped.entries) {
      test(
        '$mode ${endpoint.key} retries anonymously when the token is rejected',
        () async {
          await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
          final adapter = install()..statuses = const [401, 200];
          await endpoint.value();
          expect(adapter.urls, hasLength(2));
          expect(adapter.headers.first['Authorization'], 'Bearer tok');
          expect(adapter.headers.last['Authorization'], isNull);
        },
      );
    }
  }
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
