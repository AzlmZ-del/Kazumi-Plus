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
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Client extends http.BaseClient {
  _Client(this.handle);
  final FutureOr<http.StreamedResponse> Function(http.BaseRequest) handle;
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      handle(request);
  @override
  void close() => closed = true;
}

class _Ech extends FileService {
  _Ech(this.status);
  final int status;
  final requests = <http.Request>[];
  @override
  Future<FileServiceResponse> get(String url, {Map<String, String>? headers}) {
    final request = http.Request('GET', Uri.parse(url));
    request.headers.addAll(headers ?? {});
    requests.add(request);
    return createImageFileResponse(
      http.StreamedResponse(const Stream.empty(), status),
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
  StreamController<List<int>>(onListen: () {}, onCancel: cancelled).stream,
  status,
  isRedirect: const {301, 302, 303, 307, 308}.contains(status),
  headers: {'location': ?location},
);

void main() {
  late Directory dir;
  late PathProviderPlatform old;
  setUpAll(() async {
    dir = await Directory('tmp').createTemp('image-auth-');
    old = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.absolute.path);
    Hive.init(dir.absolute.path);
    await GStorage.init();
  });
  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = old;
    await dir.delete(recursive: true);
  });
  setUp(
    () => GStorage.putSetting(SettingsKeys.bangumiAccessToken, 'dummy-token'),
  );

  for (final mode in ImageAcceleration.values) {
    for (final status in [200, 202, 304, 401, 403, 404, 429, 500]) {
      test(
        '$mode anonymous $status uses only eligible HTTPS auth retry',
        () async {
          final requests = <http.BaseRequest>[];
          final clients = <_Client>[];
          final ech = _Ech(status);
          final service = ImageFileService(
            acceleration: () => mode,
            echService: ech,
            clientFactory: () {
              final client = _Client((request) {
                requests.add(request);
                return http.StreamedResponse(
                  const Stream.empty(),
                  request.headers.containsKey('authorization') ? 200 : status,
                );
              });
              clients.add(client);
              return client;
            },
          );
          addTearDown(service.close);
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
          final auth = requests
              .where((r) => r.headers.containsKey('authorization'))
              .toList();
          if ([401, 403, 404].contains(status)) {
            expect(auth, hasLength(1));
            expect(
              auth.single.url.toString(),
              'https://api.bgm.tv/v0/subjects/1/image',
            );
            expect(auth.single.headers['authorization'], 'Bearer dummy-token');
            expect(auth.single.followRedirects, isFalse);
            expect(result.statusCode, 200);
          } else {
            expect(auth, isEmpty);
            expect(result.statusCode, status);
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
      final requests = <http.BaseRequest>[];
      final service = ImageFileService(
        acceleration: () => ImageAcceleration.mirror,
        echService: _Ech(404),
        clientFactory: () => _Client((r) {
          requests.add(r);
          return http.StreamedResponse(const Stream.empty(), 404);
        }),
      );
      addTearDown(service.close);
      await service.get(url);
      expect(requests, hasLength(1));
      expect(requests.single.url.toString(), url);
      expect(requests.single.headers['authorization'], isNull);
    });
  }

  test('userinfo is rejected for official images', () async {
    final service = ImageFileService(
      acceleration: () => ImageAcceleration.direct,
      echService: _Ech(404),
      clientFactory: () => throw StateError('must not send'),
    );
    addTearDown(service.close);
    await expectLater(
      service.get('https://name:password@api.bgm.tv/v0/subjects/1/image'),
      throwsA(isA<http.ClientException>()),
    );
  });

  test('third party caller authentication remains unchanged', () async {
    late http.BaseRequest request;
    final service = ImageFileService(
      acceleration: () => ImageAcceleration.mirror,
      echService: _Ech(404),
      clientFactory: () => _Client((r) {
        request = r;
        return http.StreamedResponse(const Stream.empty(), 200);
      }),
    );
    addTearDown(service.close);
    await service.get(
      'https://example.com/private.jpg',
      headers: {'authorization': 'custom'},
    );
    expect(request.headers['authorization'], 'custom');
  });

  test('no token means no authentication retry', () async {
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
    var calls = 0;
    final service = ImageFileService(
      acceleration: () => ImageAcceleration.direct,
      echService: _Ech(404),
      clientFactory: () => _Client((r) {
        calls++;
        return http.StreamedResponse(const Stream.empty(), 404);
      }),
    );
    addTearDown(service.close);
    expect(
      (await service.get('https://api.bgm.tv/v0/subjects/1/image')).statusCode,
      404,
    );
    expect(calls, 1);
  });

  for (final location in [
    'https://lain.bgm.tv/pic/cover/test.jpg',
    '/non-image-path',
    'https://other.example/picture.jpg',
  ]) {
    test(
      'auth redirect clears token including same origin $location',
      () async {
        final requests = <http.BaseRequest>[];
        var cancelled = 0;
        final service = ImageFileService(
          acceleration: () => ImageAcceleration.direct,
          echService: _Ech(404),
          clientFactory: () => _Client((r) {
            requests.add(r);
            if (requests.length == 1) {
              return _response(404, cancelled: () => cancelled++);
            }
            if (requests.length == 2) {
              return _response(
                302,
                location: location,
                cancelled: () => cancelled++,
              );
            }
            return http.StreamedResponse(Stream.value([1, 2, 3]), 200);
          }),
        );
        addTearDown(service.close);
        final result = await service.get(
          'https://api.bgm.tv/v0/subjects/1/image',
        );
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
  ]) {
    test(
      'unsafe redirect is not sent and original failure retained $location',
      () async {
        final requests = <http.BaseRequest>[];
        var cancelled = 0;
        final clients = <_Client>[];
        final service = ImageFileService(
          acceleration: () => ImageAcceleration.direct,
          echService: _Ech(404),
          clientFactory: () {
            final client = _Client((r) {
              requests.add(r);
              return requests.length == 1
                  ? _response(403, cancelled: () => cancelled++)
                  : _response(
                      302,
                      location: location,
                      cancelled: () => cancelled++,
                    );
            });
            clients.add(client);
            return client;
          },
        );
        addTearDown(service.close);
        expect(
          (await service.get(
            'https://api.bgm.tv/v0/subjects/1/image',
          )).statusCode,
          403,
        );
        expect(requests, hasLength(2));
        expect(cancelled, 2);
        expect(clients.every((c) => c.closed), isTrue);
      },
    );
  }

  test('redirect loop is bounded and never restores authentication', () async {
    final requests = <http.BaseRequest>[];
    final service = ImageFileService(
      acceleration: () => ImageAcceleration.direct,
      echService: _Ech(404),
      clientFactory: () => _Client((r) {
        requests.add(r);
        return requests.length == 1
            ? _response(404)
            : _response(302, location: '/v0/subjects/1/image');
      }),
    );
    addTearDown(service.close);
    expect(
      (await service.get('https://api.bgm.tv/v0/subjects/1/image')).statusCode,
      404,
    );
    expect(requests, hasLength(7));
    expect(
      requests.skip(2).every((r) => !r.headers.containsKey('authorization')),
      isTrue,
    );
  });

  for (final failure in [401, 500, 304, 0]) {
    test('retry response lifecycle and original result for $failure', () async {
      var calls = 0;
      var cancelled = 0;
      final clients = <_Client>[];
      final service = ImageFileService(
        acceleration: () => ImageAcceleration.direct,
        echService: _Ech(404),
        clientFactory: () {
          final client = _Client((r) {
            calls++;
            if (calls == 2 && failure == 0) throw const SocketException('test');
            return _response(
              calls == 1 ? 404 : failure,
              cancelled: () => cancelled++,
            );
          });
          clients.add(client);
          return client;
        },
      );
      addTearDown(service.close);
      final result = await service.get(
        'https://api.bgm.tv/v0/subjects/1/image',
      );
      expect(result.statusCode, failure == 304 ? 304 : 404);
      expect(clients.every((c) => c.closed), isTrue);
      expect(cancelled, failure == 0 ? 1 : 2);
    });
  }

  for (final crossOrigin in [false, true]) {
    test(
      'redirect protects other credentials (crossOrigin=$crossOrigin)',
      () async {
        final requests = <http.BaseRequest>[];
        final service = ImageFileService(
          acceleration: () => ImageAcceleration.direct,
          echService: _Ech(404),
          clientFactory: () => _Client((r) {
            requests.add(r);
            if (requests.length == 1) return _response(404);
            if (requests.length == 2) {
              return _response(
                302,
                location: crossOrigin
                    ? 'https://other.example/pic'
                    : '/non-image',
              );
            }
            if (requests.length == 3) {
              return _response(
                302,
                location: 'https://api.bgm.tv/v0/subjects/1/image',
              );
            }
            return http.StreamedResponse(const Stream.empty(), 200);
          }),
        );
        addTearDown(service.close);
        final headers = {
          'Cookie': 'session=test',
          'Proxy-Authorization': 'proxy-test',
          'Host': 'api.bgm.tv',
          'If-None-Match': 'cached',
        };
        await service.get(
          'https://api.bgm.tv/v0/subjects/1/image',
          headers: headers,
        );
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

  test(
    'redirect without Location preserves original failure and releases clients',
    () async {
      var calls = 0;
      final clients = <_Client>[];
      final service = ImageFileService(
        acceleration: () => ImageAcceleration.direct,
        echService: _Ech(404),
        clientFactory: () {
          final client = _Client((r) => _response(++calls == 1 ? 404 : 302));
          clients.add(client);
          return client;
        },
      );
      addTearDown(service.close);
      expect(
        (await service.get(
          'https://api.bgm.tv/v0/subjects/1/image',
        )).statusCode,
        404,
      );
      expect(calls, 2);
      expect(clients.every((c) => c.closed), isTrue);
    },
  );

  test('anonymous network failure propagates without token retry', () async {
    var calls = 0;
    final service = ImageFileService(
      acceleration: () => ImageAcceleration.direct,
      echService: _Ech(404),
      clientFactory: () => _Client((r) {
        calls++;
        throw const SocketException('test');
      }),
    );
    addTearDown(service.close);
    await expectLater(
      service.get('https://api.bgm.tv/v0/subjects/1/image'),
      throwsA(isA<SocketException>()),
    );
    expect(calls, 1);
  });
}
