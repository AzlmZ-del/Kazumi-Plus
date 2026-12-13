import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/request/clients/bangumi_client.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/ech_adapter.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/network/bangumi_acceleration.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

typedef _FetchCalendar =
    Future<List<List<BangumiItem>>> Function({
      bool throwOnError,
      BangumiAcceleration? acceleration,
    });

const _dateRange = ['2026-10-01', '2027-01-01'];

Map<String, dynamic> _subject(int id) => {
  'id': id,
  'name': 'Subject $id',
  'date': '2026-10-05',
  'rating': <String, dynamic>{},
  'images': <String, String>{},
};

Map<String, dynamic> _payload(String endpoint, List<dynamic> subjects) =>
    endpoint == 'search'
    ? {'data': subjects}
    : {
        for (var day = 1; day <= 7; day++)
          '$day': day == 1
              ? subjects.map((subject) => {'subject': subject}).toList()
              : <dynamic>[],
      };

ResponseBody _json(Object? body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late _RecordingAdapter adapter;
  final endpoints = <String, _FetchCalendar>{
    'calendar': BangumiApi.getCalendar,
    'search':
        ({bool throwOnError = false, BangumiAcceleration? acceleration}) =>
            BangumiApi.getCalendarBySearch(
              _dateRange,
              100,
              100,
              throwOnError: throwOnError,
              acceleration: acceleration,
            ),
    'mirror':
        ({bool throwOnError = false, BangumiAcceleration? acceleration}) =>
            BangumiApi.getBangumiMirrorSeasonCalendar(
              _dateRange,
              throwOnError: throwOnError,
              acceleration: acceleration,
            ),
  };

  setUpAll(() async {
    Logger.level = Level.off;
    final root = await Directory(
      'tmp/bangumi-calendar-test',
    ).create(recursive: true);
    directory = await root.createTemp('storage_');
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
      directory.absolute.path.startsWith(
        Directory('tmp/bangumi-calendar-test').absolute.path,
      ),
      isTrue,
    );
    await directory.delete(recursive: true);
  });

  for (final endpoint in endpoints.entries) {
    final name = endpoint.key;
    final fetch = endpoint.value;

    test('$name strict accepts an empty calendar without retrying', () async {
      adapter.respond = (_, _) async => _json(_payload(name, []));
      final calendar = await fetch(throwOnError: true);
      expect(calendar, hasLength(7));
      expect(calendar, everyElement(isEmpty));
      expect(adapter.requests, hasLength(1));
    });

    test('$name strict returns every valid subject', () async {
      adapter.respond = (_, _) async =>
          _json(_payload(name, [_subject(1), _subject(2)]));
      final calendar = await fetch(throwOnError: true);
      expect(calendar, hasLength(7));
      expect(calendar.first.map((item) => item.id), [1, 2]);
      expect(calendar.skip(1), everyElement(isEmpty));
    });

    final imageCases = <String, Map<String, dynamic>>{
      'missing image fields': {},
      'null singular image': {'image': null},
      'null images and singular image': {'images': null, 'image': null},
      'null image sizes': {
        'images': {'large': null, 'common': null, 'small': null},
      },
      'mixed null and valid sizes': {
        'images': {'large': null, 'medium': 'https://example.com/medium.jpg'},
      },
      'valid singular image': {'image': 'https://example.com/cover.jpg'},
    };
    for (final imageCase in imageCases.entries) {
      test('$name strict retains subjects with ${imageCase.key}', () async {
        final subject = _subject(2)..remove('images');
        subject.addAll(imageCase.value);
        adapter.respond = (_, _) async =>
            _json(_payload(name, [_subject(1), subject]));

        final calendar = await fetch(throwOnError: true);
        final items = calendar.expand((day) => day).toList();
        expect(items.map((item) => item.id), [1, 2]);
        final images = items.last.images;
        expect(images.values, everyElement(isA<String>()));
        expect(images.values, isNot(contains('null')));
        expect(images['large'] ?? '', imageCase.value['image'] ?? '');
        if (imageCase.key == 'mixed null and valid sizes') {
          expect(images['medium'], 'https://example.com/medium.jpg');
        }
        expect(adapter.requests, hasLength(1));
      });
    }

    for (final body in [
      null,
      [],
      {},
      {'data': null},
      {'1': []},
    ]) {
      test(
        '$name strict rejects malformed response $body without retrying',
        () async {
          adapter.respond = (_, _) async => _json(body);
          await expectLater(
            fetch(throwOnError: true),
            throwsA(isA<FormatException>()),
          );
          expect(adapter.requests, hasLength(1));
        },
      );
    }

    for (final badSubject in [
      null,
      'invalid',
      <String, dynamic>{},
      {..._subject(2), 'id': 0},
      {..._subject(2), 'rating': []},
      {..._subject(2), 'images': []},
      {
        ..._subject(2),
        'images': {'large': 123},
      },
      {..._subject(2), 'images': null, 'image': 123},
    ]) {
      test(
        '$name strict rejects a bad item after a valid item: $badSubject',
        () async {
          adapter.respond = (_, _) async =>
              _json(_payload(name, [_subject(1), badSubject]));
          await expectLater(fetch(throwOnError: true), throwsA(anything));
          expect(adapter.requests, hasLength(1));
        },
      );
    }

    test(
      '$name default preserves successful items when a later item is malformed',
      () async {
        adapter.respond = (_, _) async => _json(
          _payload(name, [
            _subject(1),
            {'id': 'invalid'},
          ]),
        );
        final calendar = await fetch();
        expect(calendar.expand((day) => day).map((item) => item.id), [1]);
      },
    );

    for (final type in [
      DioExceptionType.connectionError,
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
      DioExceptionType.sendTimeout,
    ]) {
      test('$name retries $type once and keeps request data', () async {
        adapter.respond = (request, index) async {
          if (index == 0) {
            throw DioException(requestOptions: request, type: type);
          }
          return _json(_payload(name, []));
        };
        final calendar = await fetch(throwOnError: true);
        expect(calendar, hasLength(7));
        expect(adapter.requests, hasLength(2));
        expect(adapter.requests.last.uri, adapter.requests.first.uri);
        expect(adapter.requests.last.method, adapter.requests.first.method);
        expect(adapter.requests.last.data, adapter.requests.first.data);
      });
    }

    test('$name stops after two transient failures', () async {
      adapter.respond = (request, _) async => throw DioException(
        requestOptions: request,
        type: DioExceptionType.connectionError,
      );
      await expectLater(
        fetch(throwOnError: true),
        throwsA(isA<NetworkException>()),
      );
      expect(adapter.requests, hasLength(2));
    });

    for (final type in [
      DioExceptionType.cancel,
      DioExceptionType.badCertificate,
      DioExceptionType.transformTimeout,
    ]) {
      test('$name does not retry $type', () async {
        adapter.respond = (request, _) async =>
            throw DioException(requestOptions: request, type: type);
        await expectLater(
          fetch(throwOnError: true),
          throwsA(isA<NetworkException>()),
        );
        expect(adapter.requests, hasLength(1));
      });
    }

    test('$name does not retry HTTP errors', () async {
      adapter.respond = (_, _) async =>
          _json({'error': 'unavailable'}, status: 503);
      await expectLater(
        fetch(throwOnError: true),
        throwsA(
          isA<NetworkException>().having(
            (error) => error.statusCode,
            'statusCode',
            503,
          ),
        ),
      );
      expect(adapter.requests, hasLength(1));
    });

    test('$name default continues to swallow network failures', () async {
      adapter.respond = (_, _) async => _json({}, status: 503);
      final calendar = await fetch();
      expect(calendar.expand((day) => day), isEmpty);
      expect(adapter.requests, hasLength(1));
    });

    for (final source in BangumiAcceleration.values) {
      test(
        '$name captures $source before settings change during retry',
        () async {
          await GStorage.putSetting(
            SettingsKeys.bangumiAcceleration,
            source.name,
          );
          adapter.respond = (request, index) async {
            if (index == 0) {
              await GStorage.putSetting(
                SettingsKeys.bangumiAcceleration,
                source == BangumiAcceleration.mirror ? 'direct' : 'mirror',
              );
              throw DioException(
                requestOptions: request,
                type: DioExceptionType.connectionError,
              );
            }
            return _json(_payload(name, []));
          };
          await fetch(throwOnError: true);
          expect(adapter.requests, hasLength(2));
          final expectedHost =
              name == 'mirror' || source == BangumiAcceleration.mirror
              ? Uri.parse(ApiEndpoints.bangumiMirrorDomain).host
              : Uri.parse(
                  name == 'search'
                      ? ApiEndpoints.bangumiAPIDomain
                      : ApiEndpoints.bangumiAPINextDomain,
                ).host;
          for (final request in adapter.requests) {
            expect(request.uri.host, expectedHost);
            expect(
              request.extra[echExtra.keys.single],
              name != 'mirror' && source == BangumiAcceleration.ech
                  ? isTrue
                  : isNull,
            );
          }
        },
      );
    }
  }

  test('search caller keeps one source across pages', () async {
    adapter.respond = (_, _) async => _json({'data': []});
    for (final offset in [0, 100]) {
      await GStorage.putSetting(
        SettingsKeys.bangumiAcceleration,
        offset == 0 ? 'mirror' : 'direct',
      );
      await BangumiApi.getCalendarBySearch(
        _dateRange,
        100,
        offset,
        throwOnError: true,
        acceleration: BangumiAcceleration.ech,
      );
    }
    expect(
      adapter.requests.map((request) => request.uri.queryParameters['offset']),
      ['0', '100'],
    );
    for (final request in adapter.requests) {
      expect(request.uri.host, Uri.parse(ApiEndpoints.bangumiAPIDomain).host);
      expect(request.extra[echExtra.keys.single], isTrue);
    }
  });

  for (final method in ['GET', 'POST']) {
    test(
      '$method acceleration and caller metadata cannot override authentication',
      () async {
        for (final source in BangumiAcceleration.values) {
          final extra = {
            ...echExtra.map((key, _) => MapEntry(key, false)),
            'acceleration': 'mirror',
          };
          if (method == 'GET') {
            await BangumiClient.instance.get(
              ApiEndpoints.bangumiAPIDomain +
                  ApiEndpoints.bangumiUsernameByToken,
              requiresAuth: true,
              acceleration: source,
              extra: extra,
            );
          } else {
            await BangumiClient.instance.post(
              ApiEndpoints.bangumiAPIDomain +
                  ApiEndpoints.bangumiUsernameByToken,
              requiresAuth: true,
              acceleration: source,
              extra: extra,
            );
          }
        }
        expect(adapter.requests, hasLength(BangumiAcceleration.values.length));
        for (final (index, request) in adapter.requests.indexed) {
          expect(
            request.uri.host,
            Uri.parse(ApiEndpoints.bangumiAPIDomain).host,
          );
          expect(
            request.extra[echExtra.keys.single],
            BangumiAcceleration.values[index] == BangumiAcceleration.direct
                ? isNull
                : isTrue,
          );
          expect(request.headers['Authorization'], 'Bearer test-token');
        }
      },
    );

    test('$method acceleration does not reroute non-official hosts', () async {
      if (method == 'GET') {
        await BangumiClient.instance.get(
          ApiEndpoints.dandanAPIDomain,
          acceleration: BangumiAcceleration.mirror,
        );
      } else {
        await BangumiClient.instance.post(
          ApiEndpoints.dandanAPIDomain,
          acceleration: BangumiAcceleration.mirror,
        );
      }
      expect(
        adapter.requests.single.uri.host,
        Uri.parse(ApiEndpoints.dandanAPIDomain).host,
      );
      expect(adapter.requests.single.extra[echExtra.keys.single], isNull);
      expect(adapter.requests.single.headers['Authorization'], isNull);
    });
  }

  test(
    'episode pagination keeps the explicit mirror source after settings change',
    () async {
      adapter.respond = (_, index) async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'direct');
        return _json({
          'total': 2,
          'data': [
            {'id': index + 1},
          ],
        });
      };
      final episodes = await BangumiApi.getBangumiEpisodesByID(
        1,
        throwOnError: true,
        acceleration: BangumiAcceleration.mirror,
      );
      expect(episodes.map((episode) => episode.id), [1, 2]);
      expect(
        adapter.requests.map(
          (request) => request.uri.queryParameters['offset'],
        ),
        ['0', '1'],
      );
      for (final request in adapter.requests) {
        expect(
          request.uri.host,
          Uri.parse(ApiEndpoints.bangumiMirrorDomain).host,
        );
        expect(request.headers['Authorization'], isNull);
        expect(request.extra[echExtra.keys.single], isNull);
      }
    },
  );

  for (final mode in ['direct', 'ech']) {
    test('$mode detail retry ignores a mid-request settings change', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
      adapter.respond = (_, index) async {
        if (index == 0) {
          await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
          return _json({}, status: 401);
        }
        return _json(_subject(456));
      };
      expect((await BangumiApi.getBangumiInfoByID(456))?.id, 456);
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.first.headers['Authorization'], 'Bearer test-token');
      expect(adapter.requests.last.headers['Authorization'], isNull);
      for (final request in adapter.requests) {
        expect(request.uri.host, 'next.bgm.tv');
        expect(request.extra[echExtra.keys.single], mode == 'ech' ? isTrue : isNull);
      }
    });
  }

  test(
    'episode anonymous retry keeps the explicit source after settings change',
    () async {
      adapter.respond = (_, index) async {
        if (index == 0) {
          await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
          return _json({}, status: 401);
        }
        return _json({'total': 0, 'data': []});
      };
      await BangumiApi.getBangumiEpisodesByID(
        1,
        throwOnError: true,
        acceleration: BangumiAcceleration.direct,
      );
      expect(adapter.requests, hasLength(2));
      expect(
        adapter.requests.first.headers['Authorization'],
        'Bearer test-token',
      );
      expect(adapter.requests.last.headers['Authorization'], isNull);
      for (final request in adapter.requests) {
        expect(request.uri.host, Uri.parse(ApiEndpoints.bangumiAPIDomain).host);
      }
      expect(adapter.requests.first.extra[echExtra.keys.single], isNull);
      expect(adapter.requests.last.extra[echExtra.keys.single], isNull);
    },
  );
}

class _RecordingAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Future<ResponseBody> Function(RequestOptions, int) respond = (_, _) async =>
      _json({});

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final index = requests.length;
    requests.add(options);
    return respond(options, index);
  }

  @override
  void close({bool force = false}) {}
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.root);
  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}
