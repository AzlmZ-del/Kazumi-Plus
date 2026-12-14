import 'dart:async';
import 'dart:io';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:kazumi/services/network/image_acceleration.dart';
import 'package:kazumi/services/network/image_file_response.dart';
import 'package:kazumi/services/network/image_file_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  const image = 'https://api.bgm.tv/v0/subjects/1/image';
  const cover = 'https://api.bgm.tv/v0/subjects/74435/image?type=large';
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late List<http.BaseRequest> requests;
  late List<_Client> clients;
  late _FakeEchService ech;

  setUpAll(() async {
    Logger.level = Level.off;
    directory = await Directory.systemTemp.createTemp('kazumi_image_service_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });

  setUp(() async {
    requests = [];
    clients = [];
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, 'dummy-token');
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await directory.delete(recursive: true);
  });

  ImageFileService buildService({
    ImageAcceleration mode = ImageAcceleration.direct,
    int status = 200,
    http.StreamedResponse Function(http.BaseRequest)? respond,
  }) {
    ech = _FakeEchService(status);
    final service = ImageFileService(
      acceleration: () => mode,
      echService: ech,
      clientFactory: () {
        final client = _Client((request) {
          requests.add(request);
          return respond?.call(request) ??
              http.StreamedResponse(const Stream.empty(), status);
        });
        clients.add(client);
        return client;
      },
    );
    addTearDown(service.close);
    return service;
  }

  for (final (mode, url) in [
    (ImageAcceleration.direct, cover),
    (ImageAcceleration.direct, 'https://example.com/cover.jpg'),
    (
      ImageAcceleration.mirror,
      'https://api.bgm.tv/v0/subjects/400602/image?type=large',
    ),
    (ImageAcceleration.ech, 'https://lain.bgm.tv/pic/cover/l/74435.jpg'),
  ]) {
    test('$mode requests public images anonymously: $url', () async {
      final response = await buildService(mode: mode).get(url);
      final request = mode == ImageAcceleration.ech
          ? ech.requests.single
          : requests.single;
      expect(request.headers.containsKey('authorization'), isFalse);
      if (mode == ImageAcceleration.mirror) expect(request.url.host, 'wsrv.nl');
      expect(response.statusCode, 200);
    });
  }

  for (final mode in [ImageAcceleration.mirror, ImageAcceleration.ech]) {
    test('$mode keeps a cached cover without retrying the origin', () async {
      final service = buildService(mode: mode, status: 304);
      final result = await service.get(
        cover,
        headers: {'If-None-Match': '"cached-cover"'},
      );
      expect(result.statusCode, 304);
      expect(requests.length + ech.requests.length, 1);
      if (mode == ImageAcceleration.mirror) {
        expect(requests.single.url.host, 'wsrv.nl');
      } else {
        expect(ech.requests, hasLength(1));
      }
    });
  }

  for (final status in [200, 304]) {
    test('mirror failure retries the original URL and keeps $status', () async {
      final service = buildService(
        mode: ImageAcceleration.mirror,
        respond: (request) => http.StreamedResponse(
          const Stream.empty(),
          request.url.host == 'wsrv.nl' ? 404 : status,
        ),
      );
      final response = await service.get(
        cover,
        headers: status == 304 ? {'If-None-Match': '"cached-cover"'} : null,
      );
      expect(requests.map((r) => r.url.host), ['wsrv.nl', 'api.bgm.tv']);
      expect(requests.first.headers['authorization'], isNull);
      expect(requests.last.headers['authorization'], 'Bearer dummy-token');
      expect(response.statusCode, status);
    });
  }

  for (final mode in ImageAcceleration.values) {
    for (final status in [200, 202, 304, 401, 403, 404, 429, 500]) {
      test(
        '$mode anonymous $status uses only eligible HTTPS auth retry',
        () async {
          final service = buildService(
            mode: mode,
            status: status,
            respond: (request) => http.StreamedResponse(
              const Stream.empty(),
              request.headers.containsKey('authorization') ? 200 : status,
            ),
          );
          final headers = {
            'aUtHoRiZaTiOn': 'caller-value',
            'If-None-Match': 'cached',
          };
          final result = await service.get(
            'http://api.bgm.tv:80/v0/subjects/1/image',
            headers: headers,
          );
          final first = mode == ImageAcceleration.ech
              ? ech.requests.single
              : requests.first;
          expect(first.headers['authorization'], isNull);
          expect(first.headers['if-none-match'], 'cached');
          expect(first.headers['user-agent'], isNotEmpty);
          expect(first.url.scheme, 'https');
          expect(first.url.port, 443);
          expect(headers['aUtHoRiZaTiOn'], 'caller-value');
          final auth = requests.where(
            (r) => r.headers.containsKey('authorization'),
          );
          if ([401, 403, 404].contains(status)) {
            expect(auth, hasLength(1));
            expect(auth.single.url.toString(), image);
            expect(auth.single.headers['authorization'], 'Bearer dummy-token');
            expect(auth.single.followRedirects, isFalse);
            expect(result.statusCode, 200);
          } else {
            expect(auth, isEmpty);
            expect(result.statusCode, status);
            expect(requests.length + ech.requests.length, 1);
          }
        },
      );
    }
  }

  for (final url in [
    'https://api.bgm.tv:8443/v0/subjects/1/image',
    'http://api.bgm.tv:8080/v0/subjects/1/image',
    'https://api.bgm.tv/v0/subjects/1',
    'https://api.bgm.tv.evil.example/v0/subjects/1/image',
    'https://lain.bgm.tv/not-an-image',
  ]) {
    test('no stored token or rewrite outside eligible boundary $url', () async {
      await buildService(mode: ImageAcceleration.mirror, status: 404).get(url);
      expect(requests, hasLength(1));
      expect(requests.single.url.toString(), url);
      expect(requests.single.headers['authorization'], isNull);
    });
  }

  test('userinfo is rejected for official images', () async {
    final service = buildService();
    await expectLater(
      service.get('https://name:password@api.bgm.tv/v0/subjects/1/image'),
      throwsA(isA<http.ClientException>()),
    );
    expect(clients, isEmpty);
    expect(ech.requests, isEmpty);
  });

  test('third party caller authentication remains unchanged', () async {
    await buildService(mode: ImageAcceleration.mirror).get(
      'https://example.com/private.jpg',
      headers: {'authorization': 'custom'},
    );
    expect(requests.single.headers['authorization'], 'custom');
  });

  for (final mode in [ImageAcceleration.direct, ImageAcceleration.mirror]) {
    test('$mode keeps the failure without a token', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
      final service = buildService(mode: mode, status: 404);
      final mirror = mode == ImageAcceleration.mirror;
      expect((await service.get(mirror ? cover : image)).statusCode, 404);
      expect(requests.single.url.host, mirror ? 'wsrv.nl' : 'api.bgm.tv');
    });
  }

  for (final location in [
    'https://lain.bgm.tv/pic/cover/test.jpg',
    '/non-image-path',
    'https://other.example/picture.jpg',
  ]) {
    test(
      'auth redirect clears token including same origin $location',
      () async {
        var cancelled = 0;
        final service = buildService(
          respond: (_) => switch (requests.length) {
            1 => _response(404, cancelled: () => cancelled++),
            2 => _response(
              302,
              location: location,
              cancelled: () => cancelled++,
            ),
            _ => http.StreamedResponse(Stream.value([1, 2, 3]), 200),
          },
        );
        final result = await service.get(image);
        expect(requests, hasLength(3));
        expect(requests[1].headers['authorization'], 'Bearer dummy-token');
        expect(requests[2].headers['authorization'], isNull);
        expect(requests[2].followRedirects, isFalse);
        expect(await result.content.expand((b) => b).toList(), [1, 2, 3]);
        expect(cancelled, 2);
      },
    );
  }

  for (final location in [
    'http://api.bgm.tv/pic',
    'https://api.bgm.tv:8443/pic',
    'https://user:pass@api.bgm.tv/pic',
    'https://[invalid',
    null,
  ]) {
    test(
      'invalid or missing Location keeps the original failure: $location',
      () async {
        final status = location == null ? 404 : 403;
        var cancelled = 0;
        final service = buildService(
          respond: (_) => requests.length == 1
              ? _response(status, cancelled: () => cancelled++)
              : _response(
                  302,
                  location: location,
                  cancelled: () => cancelled++,
                ),
        );
        expect((await service.get(image)).statusCode, status);
        expect(requests, hasLength(2));
        expect(cancelled, 2);
        expect(clients.every((c) => c.closed), isTrue);
      },
    );
  }

  test('redirect loop is bounded and never restores authentication', () async {
    final service = buildService(
      respond: (_) => requests.length == 1
          ? _response(404)
          : _response(302, location: '/v0/subjects/1/image'),
    );
    expect((await service.get(image)).statusCode, 404);
    expect(requests, hasLength(7));
    expect(
      requests.skip(2).every((r) => !r.headers.containsKey('authorization')),
      isTrue,
    );
  });

  for (final failure in [401, 500, 304, 0]) {
    test('retry response lifecycle and original result for $failure', () async {
      var cancelled = 0;
      final service = buildService(
        respond: (_) {
          if (requests.length == 2 && failure == 0) {
            throw const SocketException('test');
          }
          return _response(
            requests.length == 1 ? 404 : failure,
            cancelled: () => cancelled++,
          );
        },
      );
      final result = await service.get(image);
      expect(result.statusCode, failure == 304 ? 304 : 404);
      expect(clients.every((c) => c.closed), isTrue);
      expect(cancelled, failure == 0 ? 1 : 2);
    });
  }

  for (final crossOrigin in [false, true]) {
    test(
      'redirect protects other credentials (crossOrigin=$crossOrigin)',
      () async {
        final service = buildService(
          respond: (_) => switch (requests.length) {
            1 => _response(404),
            2 => _response(
              302,
              location: crossOrigin
                  ? 'https://other.example/pic'
                  : '/non-image',
            ),
            3 => _response(302, location: image),
            _ => http.StreamedResponse(const Stream.empty(), 200),
          },
        );
        final headers = {
          'Cookie': 'session=test',
          'Proxy-Authorization': 'proxy-test',
          'Host': 'api.bgm.tv',
          'If-None-Match': 'cached',
        };
        await service.get(image, headers: headers);
        expect(requests, hasLength(4));
        for (final request in requests.skip(2)) {
          expect(request.headers['authorization'], isNull);
          expect(
            request.headers['cookie'],
            crossOrigin ? isNull : 'session=test',
          );
          expect(
            request.headers['proxy-authorization'],
            crossOrigin ? isNull : 'proxy-test',
          );
          expect(request.headers['host'], crossOrigin ? isNull : 'api.bgm.tv');
          expect(request.headers['if-none-match'], 'cached');
        }
        expect(headers['Cookie'], 'session=test');
      },
    );
  }

  test('anonymous network failure propagates without token retry', () async {
    final service = buildService(
      respond: (_) => throw const SocketException('test'),
    );
    await expectLater(service.get(image), throwsA(isA<SocketException>()));
    expect(requests, hasLength(1));
  });
}

class _Client extends http.BaseClient {
  _Client(this.handle);
  final http.StreamedResponse Function(http.BaseRequest) handle;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      handle(request);

  @override
  void close() => closed = true;
}

class _FakeEchService extends FileService {
  _FakeEchService(this.statusCode);

  final int statusCode;
  final requests = <http.Request>[];

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    final request = http.Request('GET', Uri.parse(url));
    if (headers != null) request.headers.addAll(headers);
    requests.add(request);
    return createImageFileResponse(
      http.StreamedResponse(const Stream.empty(), statusCode, contentLength: 0),
      contentLength: 0,
      onComplete: () {},
    );
  }
}

http.StreamedResponse _response(
  int status, {
  String? location,
  void Function()? cancelled,
}) => http.StreamedResponse(
  StreamController<List<int>>(onCancel: cancelled).stream,
  status,
  isRedirect: const {301, 302, 303, 307, 308}.contains(status),
  headers: {'location': ?location},
);

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}
