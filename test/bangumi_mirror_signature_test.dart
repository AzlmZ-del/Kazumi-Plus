import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/request/clients/bangumi_client.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/network/bangumi_acceleration.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/bangumi_mirror_credentials.dart';
import 'package:kazumi/utils/crypto.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.root);
  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <RequestOptions>[];
  final client = BangumiClient.instance;

  setUpAll(() async {
    final root = await Directory(
      'tmp/bangumi-mirror-signature',
    ).create(recursive: true);
    final directory = await root.createTemp('hive-');
    final original = PathProviderPlatform.instance;
    addTearDown(() async {
      DioFactory.reset();
      await Hive.close();
      PathProviderPlatform.instance = original;
      await directory.delete(recursive: true);
    });
    PathProviderPlatform.instance = _TestPaths(directory.absolute.path);
    Hive.init(directory.absolute.path);
    await GStorage.init();
    DioFactory.bangumiDio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          handler.resolve(
            Response<void>(requestOptions: options, statusCode: 200),
          );
        },
      ),
    );
  });

  setUp(requests.clear);

  for (final (method, path, signed) in [
    ('POST', '/v0/search/subjects', true),
    ('GET', '/p1/subjects/253/comments', true),
    ('GET', '/p1/episodes/1027/comments', true),
    ('GET', '/p1/characters/1/comments', true),
    ('GET', '/p1/calendar', false),
    ('GET', '/p1/subjects/253', false),
    ('POST', '/v0/subjects/search', false),
    ('GET', '/p1/subjects/253/persons', false),
    ('GET', '/v0/search/subjects', false),
    ('GET', '/p1/subjects/253/comments/1', false),
    ('POST', '/p1/subjects/253/comments', false),
  ]) {
    test('mirror $method $path signed=$signed', () async {
      final domain = path.startsWith('/p1/')
          ? ApiEndpoints.bangumiAPINextDomain
          : ApiEndpoints.bangumiAPIDomain;
      final url = '$domain$path?limit=5';
      const data = {'keyword': 'test'};
      if (method == 'POST') {
        await client.post(
          url,
          data: data,
          acceleration: BangumiAcceleration.mirror,
          optionalAuth: true,
          accessToken: 'test-token',
        );
      } else {
        await client.get(
          url,
          acceleration: BangumiAcceleration.mirror,
          optionalAuth: true,
          accessToken: 'test-token',
        );
      }

      final request = requests.single;
      expect(request.method, method);
      expect(
        request.uri,
        Uri.parse('${ApiEndpoints.bangumiMirrorDomain}$path?limit=5'),
      );
      final headers = request.headers;
      expect(headers.containsKey('Authorization'), isFalse);
      if (!signed) {
        for (final key in ['X-AppId', 'X-Timestamp', 'X-Signature']) {
          expect(headers.containsKey(key), isFalse, reason: key);
        }
        return;
      }
      expect(headers['X-AppId'] == bangumiMirrorCredentials['id'], isTrue);
      final timestamp = headers['X-Timestamp'] as int;
      expect(timestamp, isPositive);
      final expected = generateBangumiMirrorSearchSignature(
        method: method,
        path: path,
        body: method == 'POST' ? jsonEncode(data) : '',
        timestamp: timestamp,
      );
      expect(headers['X-Signature'] == expected, isTrue);
    });
  }

  test('mirror credentials default to empty values without build defines', () {
    if (!const bool.hasEnvironment('KAZUMI_APPID')) {
      expect(bangumiMirrorCredentials['id']!.isEmpty, isTrue);
    }
    if (!const bool.hasEnvironment('KAZUMI_KEY')) {
      expect(bangumiMirrorCredentials['value']!.isEmpty, isTrue);
    }
  });
}
