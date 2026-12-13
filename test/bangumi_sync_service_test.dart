import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_collection.dart';
import 'package:kazumi/modules/bangumi/bangumi_collection_type.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/collect/collect_type.dart';
import 'package:kazumi/pages/collect/collect_controller.dart';
import 'package:kazumi/pages/info/info_controller.dart';
import 'package:kazumi/repositories/collect_crud_repository.dart';
import 'package:kazumi/request/clients/bangumi_client.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/ech_adapter.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/storage/bangumi_interest_store.dart';
import 'package:kazumi/modules/bangumi/bangumi_interest.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/services/sync/bangumi_sync_service.dart';
import 'package:kazumi/services/sync/bangumi_web_session.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  final bangumi = BangumiSyncService();
  late Directory directory;
  late PathProviderPlatform originalPathProvider;
  late _BangumiAdapter adapter;

  setUpAll(() async {
    Logger.level = Level.off;
    directory = await Directory.systemTemp.createTemp('kazumi_bangumi_test_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });

  setUp(() async {
    bangumi.resetForTesting();
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, 'saved-token');
    await GStorage.putSetting(SettingsKeys.bangumiVerifiedTokenAccount, '');
    await GStorage.putSetting(SettingsKeys.bangumiWebCookie, '');
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, true);
    await GStorage.putSetting(SettingsKeys.enableBangumiProxy, false);
    await GStorage.collectibles.clear();
    await BangumiInterestStore.instance.clear();
    DioFactory.reset();
    adapter = _BangumiAdapter();
    DioFactory.bangumiDio.httpClientAdapter.close();
    DioFactory.bangumiDio.httpClientAdapter = adapter;
  });

  tearDownAll(() async {
    DioFactory.bangumiDio.close(force: true);
    DioFactory.reset();
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
    final testRoot = directory.absolute.path;
    expect(testRoot.startsWith(Directory.systemTemp.absolute.path), isTrue);
    expect(
      directory.uri.pathSegments.where((part) => part.isNotEmpty).last,
      startsWith('kazumi_bangumi_test_'),
    );
    await directory.delete(recursive: true);
  });

  test('unchanged collection states still refresh personal ratings', () async {
    await GStorage.putCollectible(CollectedBangumi(
      _subject(), DateTime.utc(2026, 1, 1), CollectType.watched.value,
    ));
    adapter.respond = (request) async {
      if (request.uri.path == '/v0/me') return _user();
      return _json({
        'data': [{
          'subject_id': 456,
          'type': 2,
          'rate': 9,
          'comment': 'Updated review',
          'updated_at': '2026-01-01T00:00:00Z',
          'subject': {'id': 456, 'score': 8.2},
        }],
        'total': 1,
        'limit': 50,
      });
    };
    await bangumi.syncCollectibles();
    expect(BangumiInterestStore.instance.get(456)?.personalRating, 9);
    expect(BangumiInterestStore.instance.get(456)?.comment, 'Updated review');
    expect(adapter.requests.every((request) => request.method == 'GET'), isTrue);
  });

  for (final status in [200, 401]) {
  test('missing collection review uses authenticated detail status $status', () async {
    await bangumi.ping();
    final store = BangumiInterestStore.instance;
    await store.begin(456).commit({456: BangumiInterest.mergeLocalSubmission(
      rate: 8, comment: 'Old review', tags: [],
    )});
    await GStorage.putCollectible(CollectedBangumi(
      _subject(), DateTime.utc(2026, 1, 1), CollectType.watched.value,
    ));
    adapter.respond = (request) async {
      if (request.uri.path == '/p1/subjects/456') {
        return _json({'id': 456, 'name': 'Test subject', 'images': <String, String>{}, 'rating': {}}, status: status);
      }
      return _json({'data': [], 'total': 0, 'limit': 50});
    };
    await bangumi.syncCollectibles();
    expect(store.get(456)?.rate, status == 200 ? isNull : 8);
    final detail = adapter.requests.last;
    expect(detail.uri.path, '/p1/subjects/456');
    expect(detail.uri.host, 'next.bgm.tv');
    expect(detail.headers['Authorization'], 'Bearer saved-token');
  });
  }

  for (final token in ['', 'expired-token']) {
    test('public detail still refreshes when personal access fails: $token', () async {
      final store = BangumiInterestStore.instance;
      await store.begin(456).commit({456: BangumiInterest.mergeLocalSubmission(
        rate: 8, comment: 'Cached review', tags: [],
      )});
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, token);
      adapter.respond = (request) async {
        if (request.headers['Authorization'] != null) {
          return _json({}, status: 401);
        }
        return _json({
          'id': 456, 'name': 'Test subject', 'summary': 'Fresh public details',
          'images': <String, String>{}, 'rating': {'score': 8.2},
        });
      };
      final controller = InfoController(CollectController(CollectCrudRepository()))
        ..bangumiItem = _subject();
      await controller.refreshBangumiInfoByID(456);
      expect(controller.bangumiItem.summary, 'Fresh public details');
      expect(adapter.requests, hasLength(token.isEmpty ? 1 : 2));
      expect(adapter.requests.last.headers['Authorization'], isNull);
      expect(store.get(456)?.rate, 8);
    });
  }

  test('personal detail auth rejection does not retry anonymously', () async {
    adapter.respond = (_) async => _json({}, status: 401);
    expect(await BangumiApi.getBangumiInfoByID(456, personal: true), isNull);
    expect(adapter.requests, hasLength(1));
    expect(adapter.requests.single.headers['Authorization'], 'Bearer saved-token');
  });

  test('personal detail without a token makes no anonymous request', () async {
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
    expect(await BangumiApi.getBangumiInfoByID(456, personal: true), isNull);
    expect(adapter.requests, isEmpty);
  });

  test(
    'startup connection failure preserves enabled preference and can retry',
    () async {
      adapter.respond = (request) => throw DioException(
        requestOptions: request,
        type: DioExceptionType.connectionTimeout,
      );
      await expectLater(bangumi.ping(), throwsA(isA<NetworkException>()));
      expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
      expect(bangumi.initialized, isFalse);
      expect(bangumi.isConnecting, isFalse);
      expect(bangumi.lastError, contains('超时'));

      adapter.respond = (_) async => _user();
      await bangumi.ping();
      expect(bangumi.initialized, isTrue);
      expect(bangumi.username, 'saved-user');
      expect(bangumi.lastError, isNull);
      expect(bangumi.tokenValidation?.valid, isTrue);
    },
  );

  test(
    'status reads reuse independent credential results without HTTP',
    () async {
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
      final web = _mockWeb(uid: kMeasuredWebUid);
      web.adapter.respond = (_) async => _html(_uidPage(kMeasuredWebUid));
      adapter.respond = (_) async => _json({}, status: 401);
      final sync = BangumiSyncService.forTesting(web.session);

      expect(sync.tokenValidation, isNull);
      expect(sync.webValidation, isNull);
      expect(adapter.requests, isEmpty);
      expect(web.adapter.requests, isEmpty);

      await sync.connectForSync();
      for (var i = 0; i < 3; i++) {
        expect(sync.tokenValidation?.valid, isFalse);
        expect(sync.tokenValidation?.error, contains('无效'));
        expect(sync.webValidation?.valid, isTrue);
        expect(sync.webValidation?.error, isNull);
      }
      expect(adapter.requests, hasLength(1));
      expect(web.adapter.requests, hasLength(1));

      await GStorage.putSetting(
        SettingsKeys.bangumiWebCookie,
        'changed-cookie',
      );
      expect(sync.webValidation, isNull);
      expect(sync.tokenValidation?.valid, isFalse);
      await GStorage.putSetting(
        SettingsKeys.bangumiAccessToken,
        'changed-token',
      );
      expect(sync.tokenValidation, isNull);
      expect(adapter.requests, hasLength(1));
      expect(web.adapter.requests, hasLength(1));
    },
  );

  test('enabling sends authorization while sync is disabled', () async {
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, false);
    await bangumi.setEnabled(true);
    expect(
      adapter.requests.single.headers['Authorization'],
      'Bearer saved-token',
    );
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
  });

  test('ECH image acceleration preserves Bangumi API mirror routing', () async {
    final previousMode = GStorage.getSetting<String>(
      SettingsKeys.imageAcceleration,
    );
    final previousBangumiMode = GStorage.getSetting<String>(
      SettingsKeys.bangumiAcceleration,
    );
    addTearDown(
      () => GStorage.putSetting(SettingsKeys.imageAcceleration, previousMode),
    );
    addTearDown(
      () => GStorage.putSetting(
        SettingsKeys.bangumiAcceleration,
        previousBangumiMode,
      ),
    );
    await GStorage.putSetting(SettingsKeys.imageAcceleration, 'ech');
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
    for (final url in [
      'https://api.bgm.tv/v0/subjects/1',
      'https://next.bgm.tv/p1/subjects/1?test=value',
    ]) {
      await BangumiClient.instance.get(url);
      expect(
        adapter.requests.last.uri,
        Uri.parse(url).replace(host: 'api.kazumi.fyi'),
      );
    }
  });

  group('Bangumi request routing', () {
    setUp(() async {
      final before = GStorage.getSetting(SettingsKeys.bangumiAcceleration);
      addTearDown(
        () => GStorage.putSetting(SettingsKeys.bangumiAcceleration, before),
      );
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
    });

    for (final method in ['GET', 'POST']) {
      test(
        '$method signs only the mirror request and preserves its parameters',
        () async {
          final isGet = method == 'GET';
          final path = isGet
              ? '/p1/subjects/1/comments'
              : '/v0/search/subjects';
          final url = 'https://next.bgm.tv$path?limit=5';
          final client = BangumiClient.instance;
          final query = {'offset': '2'};
          if (isGet) {
            await client.get(url, queryParameters: query);
          } else {
            await client.post(
              url,
              data: {'keyword': 'test'},
              queryParameters: query,
            );
          }
          final request = adapter.requests.single;
          expect(request.method, method);
          expect(request.uri.host, 'api.kazumi.fyi');
          expect(request.uri.path, path);
          expect(request.uri.queryParameters, {'limit': '5', 'offset': '2'});
          expect(request.headers['Authorization'], isNull);
          expect(request.headers['X-Signature'], isNotEmpty);
        },
      );
    }

    for (final mode in ['direct', 'ech', 'mirror']) {
      final expectedEch = mode == 'direct' ? isNull : isTrue;
      test('token validation uses the official API in $mode mode', () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        adapter.respond = (request) async =>
            request.uri.host == 'api.bgm.tv' ? _user() : _json({}, status: 404);

        await bangumi.saveToken('draft-token');

        final request = adapter.requests.single;
        expect(request.uri, Uri.parse('https://api.bgm.tv/v0/me'));
        expect(request.extra[echExtra.keys.single], expectedEch);
        expect(request.headers['Authorization'], 'Bearer draft-token');
        expect(request.headers['X-Signature'], isNull);
        expect(bangumi.initialized, isTrue);
        expect(bangumi.username, 'saved-user');
        expect(
          GStorage.getSetting(SettingsKeys.bangumiAccessToken),
          'draft-token',
        );
        expect(GStorage.getSetting(SettingsKeys.bangumiAcceleration), mode);
      });

      test('details and reviews use their respective routes in $mode mode', () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        final review = Completer<ResponseBody>();
        final saved = Hive.box<Map>('bangumiInterests').watch(key: 456).first;
        final details = {
          'id': 456,
          'name': 'Subject',
          'rating': <String, dynamic>{},
          'images': <String, String>{},
        };
        adapter.respond = (request) async {
          if (request.uri.host == 'api.kazumi.fyi') {
            return _json({...details, 'summary': 'Mirror'});
          }
          return review.future;
        };
        final controller = InfoController(CollectController(CollectCrudRepository()))
          ..bangumiItem = _subject();
        final refresh = controller.refreshBangumiInfoByID(456);
        if (mode == 'mirror') {
          await refresh.timeout(const Duration(seconds: 3));
          expect(controller.bangumiItem.summary, 'Mirror');
          final mirror = adapter.requests.singleWhere(
            (request) => request.uri.host == 'api.kazumi.fyi',
          );
          expect(mirror.headers['Authorization'], isNull);
          expect(mirror.extra[echExtra.keys.single], isNull);
        }
        review.complete(_json({
          ...details,
          'summary': 'Official',
          'interest': {'rate': 9},
        }));
        await refresh;
        await saved.timeout(const Duration(seconds: 3));
        expect(controller.interest?.rate, 9);
        expect(controller.bangumiItem.summary, mode == 'mirror' ? 'Mirror' : 'Official');
        expect(adapter.requests, hasLength(mode == 'mirror' ? 2 : 1));
        final official = adapter.requests.singleWhere(
          (request) => request.uri.host == 'next.bgm.tv',
        );
        expect(official.headers['Authorization'], 'Bearer saved-token');
        expect(official.extra[echExtra.keys.single], expectedEch);
      });

      test('authenticated GET uses the official API in $mode mode', () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        await BangumiClient.instance.get(
          'https://next.bgm.tv/p1/subjects/1/comments',
          requiresAuth: true,
          accessToken: 'pinned-token',
          extra: {'caller': 'test'},
        );
        final request = adapter.requests.single;
        expect(request.uri.host, 'next.bgm.tv');
        expect(request.extra, containsPair('caller', 'test'));
        expect(request.extra[echExtra.keys.single], expectedEch);
        expect(request.headers['Authorization'], 'Bearer pinned-token');
        expect(request.headers['X-Signature'], isNull);
      });
    }

    test(
      'anonymous authenticated requests use ECH without credentials',
      () async {
        await BangumiClient.instance.get(
          'https://next.bgm.tv/p1/subjects/1/comments',
          anonymous: true,
          requiresAuth: true,
        );
        final request = adapter.requests.single;
        expect(request.uri.host, 'next.bgm.tv');
        expect(request.headers['Authorization'], isNull);
        expect(request.headers['X-Signature'], isNull);
        expect(request.extra[echExtra.keys.single], isTrue);
      },
    );

    test('explicit mirror URL never gets the saved token', () async {
      await BangumiClient.instance.get(
        'https://api.kazumi.fyi/v0/subjects/1',
        requiresAuth: true,
      );
      expect(adapter.requests.single.headers['Authorization'], isNull);
    });
  });

  test(
    'failed draft validation preserves credentials and connected account',
    () async {
      await bangumi.ping();
      adapter.respond = (_) async => _json({}, status: 401);
      await expectLater(
        bangumi.saveToken('invalid-draft'),
        throwsA(isA<NetworkException>()),
      );
      expect(
        adapter.requests.last.headers['Authorization'],
        'Bearer invalid-draft',
      );
      expect(
        GStorage.getSetting(SettingsKeys.bangumiAccessToken),
        'saved-token',
      );
      expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
      expect(bangumi.initialized, isTrue);
      expect(bangumi.username, 'saved-user');
      expect(bangumi.isConnecting, isFalse);
    },
  );

  test('draft validation is isolated and only commits after success', () async {
    final before = GStorage.getSetting(SettingsKeys.bangumiAcceleration);
    addTearDown(
      () => GStorage.putSetting(SettingsKeys.bangumiAcceleration, before),
    );
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'direct');
    final response = Completer<ResponseBody>();
    final started = Completer<void>();
    adapter.respond = (request) async {
      if (request.uri.path == '/v0/me') {
        started.complete();
        return response.future;
      }
      return _json({});
    };
    final saving = bangumi.saveToken('  replacement-token  ');
    await started.future;
    expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken), 'saved-token');
    await BangumiClient.instance.get('https://api.bgm.tv/v0/subjects/1');
    expect(adapter.requests.last.headers['Authorization'], isNull);
    await BangumiClient.instance.get(
      'https://api.bgm.tv/v0/subjects/1',
      requiresAuth: true,
    );
    expect(adapter.requests.last.headers['Authorization'], 'Bearer saved-token');
    expect(adapter.requests.last.extra[echExtra.keys.single], isNull);
    response.complete(_user('replacement-user'));
    await saving;
    expect(
      GStorage.getSetting(SettingsKeys.bangumiAccessToken),
      'replacement-token',
    );
    expect(bangumi.username, 'replacement-user');
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
  });

  test(
    'revalidating an expired saved token updates status without disabling',
    () async {
      await bangumi.ping();
      adapter.respond = (_) async => _json({}, status: 401);
      await expectLater(
        bangumi.saveToken('saved-token'),
        throwsA(isA<NetworkException>()),
      );
      expect(bangumi.initialized, isFalse);
      expect(bangumi.lastError, contains('无效或已过期'));
      expect(
        GStorage.getSetting(SettingsKeys.bangumiAccessToken),
        'saved-token',
      );
      expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
    },
  );

  test('saving a token while disabled does not enable sync', () async {
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, false);
    await bangumi.saveToken('replacement-token');
    expect(bangumi.initialized, isTrue);
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isFalse);
  });

  test('empty draft does not erase the saved token', () async {
    await expectLater(bangumi.saveToken('   '), throwsStateError);
    expect(GStorage.getSetting(SettingsKeys.bangumiAccessToken), 'saved-token');
    expect(adapter.requests, isEmpty);
    expect(bangumi.isConnecting, isFalse);
  });

  for (final status in [401, 403, 429, 503]) {
    test(
      'HTTP $status leaves a persistent actionable connection error',
      () async {
        adapter.respond = (_) async => _json({}, status: status);
        await expectLater(bangumi.ping(), throwsA(isA<NetworkException>()));
        expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
        expect(
          bangumi.lastError,
          contains(switch (status) {
            401 => '无效或已过期',
            403 => '拒绝访问',
            429 => '请求过于频繁',
            _ => 'HTTP 503',
          }),
        );
      },
    );
  }

  test('malformed user response does not enable sync', () async {
    await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, false);
    adapter.respond = (_) async => _json({'id': 123, 'avatar': {}});
    await expectLater(bangumi.setEnabled(true), throwsFormatException);
    expect(bangumi.lastError, contains('格式异常'));
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isFalse);
  });

  test(
    'busy connection checks serialize without clearing a valid session',
    () async {
      await bangumi.ping();
      final response = Completer<void>();
      final started = Completer<void>();
      adapter.respond = (_) async {
        if (!started.isCompleted) started.complete();
        await response.future;
        return _user();
      };
      final first = bangumi.ping();
      await started.future;
      final second = bangumi.ping();
      expect(bangumi.initialized, isTrue);
      expect(bangumi.username, 'saved-user');
      response.complete();
      await Future.wait([first, second]);
      expect(bangumi.initialized, isTrue);
    },
  );

  test('immediate sync reconnects after initialization failure', () async {
    adapter.respond = (_) async => _json({}, status: 503);
    await expectLater(bangumi.ping(), throwsA(isA<NetworkException>()));
    adapter.respond = (request) async =>
        request.method == 'POST' ? _json({}) : _user();
    expect(await bangumi.syncCollectibleWhenIdle(123, 1), isTrue);
    expect(adapter.requests.last.method, 'POST');
    expect(bangumi.initialized, isTrue);
    expect(bangumi.lastError, isNull);
  });

  test(
    'saves a new collection locally when token validation returns 401',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      adapter.respond = (_) async => _json({}, status: 401);
      final controller = CollectController(CollectCrudRepository());
      final item = _subject();

      await controller.addCollect(item, type: CollectType.watching.value);

      expect(controller.getCollectType(item), CollectType.watching.value);
      expect(controller.collectibles.single.bangumiItem.id, item.id);
      expect(adapter.requests.map((request) => request.method), ['GET']);
    },
  );

  for (final status in [403, 503]) {
    test(
      'does not change the local collection when the write returns $status',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final repository = CollectCrudRepository();
        final controller = CollectController(repository);
        final item = _subject();
        await repository.addCollectible(item, CollectType.watching.value);
        await bangumi.ping();
        adapter.respond = (_) async => _json({}, status: status);

        await controller.addCollect(item, type: CollectType.watched.value);

        expect(controller.getCollectType(item), CollectType.watching.value);
        expect(adapter.requests.last.method, 'POST');
      },
    );
  }

  test(
    'valid Token updates the collection without trying the web session',
    () async {
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
      final web = _mockWeb();
      final sync = BangumiSyncService.forTesting(web.session);
      adapter.respond = (request) async =>
          request.method == 'GET' ? _user() : _json({});

      expect(
        await sync.syncCollectibleWithFallback(456, CollectType.watched.value),
        BangumiCollectSyncResult.token,
      );
      expect(adapter.requests.map((request) => request.method), [
        'GET',
        'POST',
      ]);
      expect(web.adapter.requests, isEmpty);
    },
  );

  test(
    'write 401 uses the same web account and preserves other form fields',
    () async {
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
      final web = _mockWeb();
      final sync = BangumiSyncService.forTesting(web.session);
      await sync.ping();
      adapter.respond = (_) async => _json({}, status: 401);
      var interest = 3;
      web.adapter.respond = (request) async {
        if (request.uri.path == '/subject/1') {
          return _html(_uidPage(123));
        }
        if (request.method == 'POST') {
          final payload = Uri.splitQueryString(web.adapter.payloads.last!);
          interest = int.parse(payload['interest']!);
          return _html('', status: 302);
        }
        return _html(_webForm(interest: interest));
      };

      expect(
        await sync.syncCollectibleWithFallback(456, CollectType.watched.value),
        BangumiCollectSyncResult.cookie,
      );
      expect(adapter.requests.last.method, 'POST');
      expect(sync.initialized, isFalse);
      expect(web.adapter.requests.map((request) => request.method), [
        'GET',
        'GET',
        'POST',
        'GET',
      ]);
      final post = web.adapter.requests[2];
      expect(post.uri.host, 'bgm.tv');
      expect(post.uri.path, '/subject/456/interest/update');
      expect(post.uri.queryParameters['gh'], 'deadbeef');
      expect(post.contentType, Headers.formUrlEncodedContentType);
      final payload = Uri.splitQueryString(web.adapter.payloads[2]!);
      expect(payload, {
        'referer': 'subject',
        'interest': '2',
        'tags': '科幻 & 日常',
        'comment': '喜欢 & 推荐',
        'rating': '8',
        'privacy': '1',
        'update': '保存',
      });
    },
  );

  test(
    'bound UID survives restart but cannot be reused by a different Token',
    () async {
      await bangumi.ping();
      final web = _mockWeb();
      final sync = BangumiSyncService.forTesting(web.session);
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
      adapter.respond = (_) async => _json({}, status: 401);
      web.adapter.respond = (request) async => request.uri.path == '/subject/1'
          ? _html(_uidPage(123))
          : _html(_webForm(interest: 2));

      expect(
        await sync.syncCollectibleWithFallback(456, CollectType.watched.value),
        BangumiCollectSyncResult.cookie,
      );
      expect(web.adapter.requests.map((request) => request.method), [
        'GET',
        'GET',
      ]);

      web.adapter.respond = (request) async => request.uri.path == '/subject/1'
          ? _html(_uidPage(999))
          : _html(_webForm(interest: 2));
      expect(
        await sync.syncCollectibleWithFallback(456, CollectType.watched.value),
        BangumiCollectSyncResult.localOnly,
      );
      expect(web.adapter.requests, hasLength(3));
    },
  );

  for (final (status, uid) in [(401, 0), (401, 456), (502, 0), (502, 456)]) {
    test('Token $status does not write with web UID $uid', () async {
      await bangumi.ping();
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
      adapter.respond = (_) async => _json({}, status: status);
      final web = _mockWeb(uid: uid);
      web.adapter.respond = (request) async => request.uri.path == '/subject/1'
          ? _html(_uidPage(uid))
          : _html(_webForm(uid: uid));

      expect(
        await BangumiSyncService.forTesting(
          web.session,
        ).syncCollectibleWithFallback(456, CollectType.watched.value),
        BangumiCollectSyncResult.localOnly,
      );
      expect(web.adapter.requests.map((request) => request.method), ['GET']);
    });
  }

  test(
    'a rejected or unchanged web update does not report remote success',
    () async {
      await bangumi.ping();
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
      adapter.respond = (_) async => _json({}, status: 401);
      final web = _mockWeb();
      web.adapter.respond = (request) async {
        if (request.uri.path == '/subject/1') return _html(_uidPage(123));
        return request.method == 'POST'
            ? _html('', status: 302)
            : _html(_webForm());
      };

      expect(
        await BangumiSyncService.forTesting(
          web.session,
        ).syncCollectibleWithFallback(456, CollectType.watched.value),
        BangumiCollectSyncResult.localOnly,
      );
      expect(web.adapter.requests.map((request) => request.method), [
        'GET',
        'GET',
        'POST',
        'GET',
      ]);
    },
  );

  test('ignores a collection form action on any other host', () async {
    await bangumi.ping();
    await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
    adapter.respond = (_) async => _json({}, status: 401);
    final web = _mockWeb();
    web.adapter.respond = (request) async => request.uri.path == '/subject/1'
        ? _html(_uidPage(123))
        : _html(_webForm(actionOrigin: 'https://example.invalid'));
    expect(
      await BangumiSyncService.forTesting(
        web.session,
      ).syncCollectibleWithFallback(456, CollectType.watched.value),
      BangumiCollectSyncResult.localOnly,
    );
    expect(web.adapter.requests.map((request) => request.method), [
      'GET',
      'GET',
    ]);
  });

  test(
    'an authenticated web form can add a new collection without a prior status',
    () async {
      await bangumi.ping();
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
      adapter.respond = (_) async => _json({}, status: 401);
      final web = _mockWeb();
      var interest = 0;
      web.adapter.respond = (request) async {
        if (request.uri.path == '/subject/1') return _html(_uidPage(123));
        if (request.method == 'POST') {
          interest = int.parse(
            Uri.splitQueryString(web.adapter.payloads.last!)['interest']!,
          );
          return _html('', status: 302);
        }
        return _html(_webForm(interest: interest));
      };

      expect(
        await BangumiSyncService.forTesting(
          web.session,
        ).syncCollectibleWithFallback(456, CollectType.watching.value),
        BangumiCollectSyncResult.cookie,
      );
      expect(interest, 3);
      expect(web.adapter.requests.map((request) => request.method), [
        'GET',
        'GET',
        'POST',
        'GET',
      ]);
    },
  );

  test('does not use a web form fetched before the Cookie changed', () async {
    await bangumi.ping();
    await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'test-cookie');
    adapter.respond = (_) async => _json({}, status: 401);
    final web = _mockWeb();
    web.adapter.respond = (request) async {
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'new-cookie');
      return request.uri.path == '/subject/1'
          ? _html(_uidPage(123))
          : _html(_webForm());
    };

    expect(
      await BangumiSyncService.forTesting(
        web.session,
      ).syncCollectibleWithFallback(456, CollectType.watched.value),
      BangumiCollectSyncResult.localOnly,
    );
    expect(web.adapter.requests.map((request) => request.method), ['GET']);
  });

  test('write 401 without Cookie still updates the local collection', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final repository = CollectCrudRepository();
    final controller = CollectController(repository);
    final item = _subject();
    await repository.addCollectible(item, CollectType.watching.value);
    await bangumi.ping();
    adapter.respond = (_) async => _json({}, status: 401);

    await controller.addCollect(item, type: CollectType.watched.value);

    expect(controller.getCollectType(item), CollectType.watched.value);
    expect(controller.collectibles.single.type, CollectType.watched.value);
    expect(adapter.requests.last.method, 'POST');
  });

  test(
    'manual collection sync reconnects instead of rejecting uninitialized',
    () async {
      adapter.respond = (request) async => request.uri.path == '/v0/me'
          ? _user()
          : _json({'data': [], 'total': 0, 'limit': 50});
      final errors = <String>[];
      final controller = CollectController(CollectCrudRepository());
      expect(
        await controller.syncCollectiblesBangumi(
          onProgress: (message, current, total) {},
          onError: errors.add,
        ),
        isTrue,
      );
      expect(errors, isEmpty);
      expect(bangumi.initialized, isTrue);
    },
  );

  test('queued disable prevents subsequent full sync requests', () async {
    final response = Completer<ResponseBody>();
    final started = Completer<void>();
    adapter.respond = (_) {
      started.complete();
      return response.future;
    };
    final connecting = bangumi.ping();
    await started.future;
    final disabling = bangumi.setEnabled(false);
    final syncing = expectLater(bangumi.syncCollectibles(), throwsStateError);
    response.complete(_user());
    await Future.wait([connecting, disabling, syncing]);
    expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isFalse);
    expect(adapter.requests, hasLength(1));
  });

  group('credential routing and web probes', () {
    test(
      'connectForSync without a Token uses the web UID and binds it',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final web = _mockWeb(uid: kMeasuredWebUid);
        web.adapter.respond = (_) async => _html(_uidPage(kMeasuredWebUid));
        final sync = BangumiSyncService.forTesting(web.session);

        await sync.connectForSync();

        expect(adapter.requests, isEmpty);
        expect(web.adapter.requests.single.uri.path, '/subject/1');
        expect(sync.hasSyncCredentials, isTrue);
        expect(sync.usingWebSession, isTrue);
        expect(sync.lastError, isNull);
      },
    );

    test('a web UID mismatch is refused after a Token is replaced', () async {
      await bangumi.ping();
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
      adapter.respond = (_) async => _json({}, status: 401);
      final web = _mockWeb(uid: kMeasuredWebUid + 1);
      web.adapter.respond = (_) async => _html(_uidPage(kMeasuredWebUid + 1));
      final sync = BangumiSyncService.forTesting(web.session);

      await expectLater(sync.connectForSync(), throwsA(isA<StateError>()));
      expect(sync.usingWebSession, isFalse);
      expect(sync.lastError, contains('不一致'));
      expect(web.adapter.requests.map((r) => r.uri.path), ['/subject/1']);
    });

    test(
      'connectForSync with an empty Token and no Cookie fails without HTTP',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
        final web = _mockWeb();
        final sync = BangumiSyncService.forTesting(web.session);

        await expectLater(sync.connectForSync(), throwsStateError);
        expect(sync.hasSyncCredentials, isFalse);
        expect(sync.usingWebSession, isFalse);
        expect(adapter.requests, isEmpty);
        expect(web.adapter.requests, isEmpty);
      },
    );

    test(
      'connectForSync with an empty Token and a 401 probe does not bind',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final web = _mockWeb();
        web.adapter.respond = (_) async => _html('', status: 401);
        final sync = BangumiSyncService.forTesting(web.session);

        await expectLater(sync.connectForSync(), throwsA(isA<Exception>()));
        expect(sync.usingWebSession, isFalse);
        expect(web.adapter.requests.map((r) => r.uri.path), ['/subject/1']);
      },
    );

    for (final status in [401, 403, 429, 502, 503, 0]) {
      test(
        'Token write $status falls back and caches unavailability',
        () async {
          await GStorage.putSetting(
            SettingsKeys.bangumiWebCookie,
            'web-cookie',
          );
          final fake = _FakeWebSession(uid: 123);
          final sync = BangumiSyncService.forTesting(fake);
          adapter.respond = (request) async {
            if (request.method == 'POST') {
              if (status == 0) {
                throw DioException(
                  requestOptions: request,
                  type: DioExceptionType.connectionTimeout,
                );
              }
              return _json({}, status: status);
            }
            return _user();
          };

          expect(
            await sync.syncCollectibleWithFallback(
              456,
              CollectType.watched.value,
            ),
            BangumiCollectSyncResult.cookie,
          );
          expect(sync.tokenValidation?.valid, isFalse);
          expect(sync.tokenValidation?.error, isNotEmpty);
          expect(sync.initialized, isFalse);
          expect(sync.usingWebSession, isTrue);
          expect(sync.lastError, isNull);
          expect(adapter.requests.map((r) => r.method), ['GET', 'POST']);

          expect(
            await sync.syncCollectibleWithFallback(
              789,
              CollectType.watching.value,
            ),
            BangumiCollectSyncResult.cookie,
          );
          expect(adapter.requests, hasLength(2));
          expect(fake.probes, [123, 123]);
          expect(fake.updates, [
            (456, 123, 0, BangumiCollectionType.watched.value),
            (789, 123, 0, BangumiCollectionType.watching.value),
          ]);
        },
      );
    }

    test(
      'web write failures retain the cause without invalidating login',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final fake = _FakeWebSession(uid: 123)
          ..onUpdate = (_, _, _, _) =>
              throw const BangumiWebCollectionException('网页收藏表单校验失败：HTTP 503');
        final sync = BangumiSyncService.forTesting(fake);
        adapter.respond = (_) async => _json({}, status: 502);

        expect(
          await sync.syncCollectibleWithFallback(
            456,
            CollectType.watched.value,
          ),
          BangumiCollectSyncResult.localOnly,
        );
        expect(sync.lastError, '网页收藏表单校验失败：HTTP 503');
        expect(sync.webValidation?.valid, isTrue);
        expect(sync.usingWebSession, isTrue);
      },
    );

    test(
      'a failed Token check selects web for single and batch sync',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final fake = _FakeWebSession(uid: 123)
          ..onRead = (_, _) => <BangumiCollection>[];
        final sync = BangumiSyncService.forTesting(fake);
        adapter.respond = (_) async => _json({}, status: 502);

        await sync.connectForSync();
        expect(sync.tokenValidation?.valid, isFalse);
        expect(sync.webValidation?.valid, isTrue);
        expect(
          await sync.syncCollectibleWhenIdle(456, CollectType.watched.value),
          isTrue,
        );
        await GStorage.putCollectible(
          CollectedBangumi(
            _subject(),
            DateTime.utc(2026, 1, 1),
            CollectType.watched.value,
          ),
        );
        await sync.syncCollectibles();

        expect(adapter.requests, hasLength(1));
        expect(fake.probes, [123, 123, 123]);
        expect(fake.readUids, [123]);
        expect(fake.updates, hasLength(2));
      },
    );

    test(
      'cached Token failure expires and a recovered API is retried',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        var now = DateTime.utc(2026, 11, 30);
        final fake = _FakeWebSession(uid: 123);
        final sync = BangumiSyncService.forTesting(fake, now: () => now);
        adapter.respond = (_) async => _json({}, status: 502);
        await sync.connectForSync();

        adapter.respond = (request) async =>
            request.method == 'POST' ? _json({}) : _user();
        now = now.add(const Duration(seconds: 59));
        await sync.connectForSync();
        expect(adapter.requests, hasLength(1));
        expect(sync.usingWebSession, isTrue);

        now = now.add(const Duration(seconds: 1));
        expect(
          await sync.syncCollectibleWithFallback(
            456,
            CollectType.watched.value,
          ),
          BangumiCollectSyncResult.token,
        );
        expect(adapter.requests.map((r) => r.method), ['GET', 'GET', 'POST']);
        expect(sync.tokenValidation?.valid, isTrue);
        expect(sync.initialized, isTrue);
        expect(sync.usingWebSession, isFalse);
      },
    );

    test('manual Token validation bypasses cached unavailability', () async {
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
      final fake = _FakeWebSession(uid: 123);
      final sync = BangumiSyncService.forTesting(fake);
      adapter.respond = (_) async => _json({}, status: 502);
      await sync.connectForSync();

      adapter.respond = (_) async => _user();
      await sync.ping();

      expect(adapter.requests, hasLength(2));
      expect(sync.tokenValidation?.valid, isTrue);
      expect(sync.initialized, isTrue);
      expect(sync.usingWebSession, isFalse);
    });

    test('replacing the Token discards cached unavailability', () async {
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
      final fake = _FakeWebSession(uid: 123);
      final sync = BangumiSyncService.forTesting(fake);
      adapter.respond = (_) async => _json({}, status: 502);
      await sync.connectForSync();

      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, 'new-token');
      adapter.respond = (request) async =>
          request.method == 'POST' ? _json({}) : _user();
      expect(sync.tokenValidation, isNull);
      expect(
        await sync.syncCollectibleWithFallback(456, CollectType.watched.value),
        BangumiCollectSyncResult.token,
      );
      expect(adapter.requests, hasLength(3));
      expect(
        adapter.requests.last.headers['Authorization'],
        'Bearer new-token',
      );
      expect(fake.probes, [123]);
    });

    test(
      'a failed request after Token replacement never uses the Cookie',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final fake = _FakeWebSession(uid: 123);
        final sync = BangumiSyncService.forTesting(fake);
        await sync.ping();
        adapter.respond = (_) async {
          await GStorage.putSetting(
            SettingsKeys.bangumiAccessToken,
            'new-token',
          );
          return _json({}, status: 502);
        };

        expect(
          await sync.syncCollectibleWithFallback(
            456,
            CollectType.watched.value,
          ),
          BangumiCollectSyncResult.localOnly,
        );
        expect(sync.tokenValidation, isNull);
        expect(fake.probes, isEmpty);
        expect(fake.updates, isEmpty);
      },
    );

    test(
      'request cancellation neither switches channel nor invalidates Token',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final fake = _FakeWebSession(uid: 123);
        final sync = BangumiSyncService.forTesting(fake);
        await sync.ping();
        adapter.respond = (request) async => throw DioException(
          requestOptions: request,
          type: DioExceptionType.cancel,
        );

        await expectLater(
          sync.syncCollectibleWithFallback(456, CollectType.watched.value),
          throwsA(
            isA<NetworkException>().having(
              (e) => e.type,
              'type',
              NetworkExceptionType.cancel,
            ),
          ),
        );
        expect(sync.tokenValidation?.valid, isTrue);
        expect(sync.initialized, isTrue);
        expect(fake.probes, isEmpty);
        expect(fake.updates, isEmpty);
      },
    );

    for (final status in [401, 403, 429, 502, 503, 0]) {
      test('Token check $status falls back when enabling sync', () async {
        await GStorage.putSetting(SettingsKeys.bangumiSyncEnable, false);
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final fake = _FakeWebSession(uid: 123);
        final sync = BangumiSyncService.forTesting(fake);
        adapter.respond = (request) async {
          if (status == 0) {
            throw DioException(
              requestOptions: request,
              type: DioExceptionType.connectionTimeout,
            );
          }
          return _json({}, status: status);
        };

        await sync.setEnabled(true);

        expect(GStorage.getSetting(SettingsKeys.bangumiSyncEnable), isTrue);
        expect(adapter.requests, hasLength(1));
        expect(fake.probes, [123]);
        expect(fake.updates, isEmpty);
        expect(sync.tokenValidation?.valid, isFalse);
        expect(sync.webValidation?.valid, isTrue);
        expect(sync.usingWebSession, isTrue);
      });
    }

    test(
      'strict sync requires a confirmed web write after Token failure',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final fake = _FakeWebSession(uid: 123)
          ..onUpdate = (_, _, _, _) => false;
        final sync = BangumiSyncService.forTesting(fake);
        await sync.ping();
        adapter.respond = (_) async => _json({}, status: 502);

        expect(
          await sync.syncCollectibleWhenIdle(456, CollectType.watched.value),
          isFalse,
        );
        expect(fake.probes, [123]);
        expect(fake.updates, hasLength(1));
      },
    );

    test('webCredentialsChanged drops a verified web session', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
      final web = _mockWeb(uid: kMeasuredWebUid);
      web.adapter.respond = (_) async => _html(_uidPage(kMeasuredWebUid));
      final sync = BangumiSyncService.forTesting(web.session);
      await sync.connectForSync();
      expect(sync.usingWebSession, isTrue);

      sync.webCredentialsChanged();
      expect(sync.usingWebSession, isFalse);
    });

    test(
      'replacing the Token cannot reuse a verified web Cookie binding',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final web = _mockWeb(uid: kMeasuredWebUid);
        web.adapter.respond = (_) async => _html(_uidPage(kMeasuredWebUid));
        final sync = BangumiSyncService.forTesting(web.session);
        await sync.connectForSync();
        expect(sync.usingWebSession, isTrue);

        await GStorage.putSetting(
          SettingsKeys.bangumiAccessToken,
          'next-token',
        );
        expect(sync.usingWebSession, isFalse);
        expect(web.adapter.requests, hasLength(1));
      },
    );

    test(
      'empty Token with a valid Cookie writes via the measured web UID',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final web = _mockWeb(uid: kMeasuredWebUid);
        var interest = 3;
        web.adapter.respond = (request) async {
          if (request.uri.path == '/subject/1') {
            return _html(_uidPage(kMeasuredWebUid));
          }
          if (request.method == 'POST') {
            interest = int.parse(
              Uri.splitQueryString(web.adapter.payloads.last!)['interest']!,
            );
            return _html('', status: 302);
          }
          return _html(_webForm(uid: kMeasuredWebUid, interest: interest));
        };
        final sync = BangumiSyncService.forTesting(web.session);

        expect(
          await sync.syncCollectibleWithFallback(
            456,
            CollectType.watched.value,
          ),
          BangumiCollectSyncResult.cookie,
        );
        expect(adapter.requests, isEmpty);
        expect(web.adapter.requests.map((r) => r.uri.path), [
          '/subject/1',
          '/subject/456',
          '/subject/456/interest/update',
          '/subject/456',
        ]);
      },
    );
  });

  group('batch sync via web session', () {
    test('reads via readCollections and writes a local-only item', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
      final item = _subject();
      await GStorage.putCollectible(
        CollectedBangumi(
          item,
          DateTime.utc(2026, 1, 1),
          CollectType.watched.value,
        ),
      );
      final web = _mockWeb(uid: kMeasuredWebUid);
      final fake = _FakeWebSession(uid: kMeasuredWebUid);
      final progress = <String>[];
      final sync = BangumiSyncService.forTesting(fake);
      fake.onRead = (expectedUid, report) {
        report?.call('收藏', 0, 0);
        return <BangumiCollection>[];
      };

      await sync.syncCollectibles(onProgress: (m, c, t) => progress.add(m));

      expect(fake.probes, [kMeasuredWebUid]);
      expect(fake.readUids, [kMeasuredWebUid]);
      expect(fake.updates, [
        (456, kMeasuredWebUid, 0, BangumiCollectionType.watched.value),
      ]);
      expect(
        progress.any((m) => m.contains('网页登录') && m.contains('正在读取')),
        isTrue,
      );
      expect(adapter.requests, isEmpty);
      expect(web.adapter.requests, isEmpty);
    });

    test('a read failure writes nothing and clears the web session', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
      await GStorage.putCollectible(
        CollectedBangumi(
          _subject(),
          DateTime.utc(2026, 1, 1),
          CollectType.watched.value,
        ),
      );
      final fake = _FakeWebSession(uid: kMeasuredWebUid)
        ..onRead = (expectedUid, report) =>
            throw const BangumiWebCollectionException('read failed');
      final sync = BangumiSyncService.forTesting(fake);

      await expectLater(sync.syncCollectibles(), throwsA(isA<Exception>()));
      expect(fake.updates, isEmpty);
      expect(fake.readUids, [kMeasuredWebUid]);
      expect(sync.usingWebSession, isFalse);
      expect(GStorage.collectibles.length, 1);
    });

    test('a failed web write is not reported as success', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
      await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
      await GStorage.putCollectible(
        CollectedBangumi(
          _subject(),
          DateTime.utc(2026, 1, 1),
          CollectType.watched.value,
        ),
      );
      final fake = _FakeWebSession(uid: kMeasuredWebUid);
      fake.onRead = (expectedUid, report) => <BangumiCollection>[];
      fake.onUpdate = (id, uid, previous, interest) => false;
      final sync = BangumiSyncService.forTesting(fake);

      await expectLater(sync.syncCollectibles(), throwsA(isA<StateError>()));
      expect(fake.updates, hasLength(1));
      expect(sync.usingWebSession, isFalse);
    });

    for (final status in [401, 502, 503, 0]) {
      test('a Token $status read falls back to a fresh web snapshot', () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        await GStorage.putCollectible(
          CollectedBangumi(
            _subject(),
            DateTime.utc(2026, 1, 1),
            CollectType.watched.value,
          ),
        );
        final fake = _FakeWebSession(uid: 123)
          ..onRead = (_, _) => <BangumiCollection>[];
        final sync = BangumiSyncService.forTesting(fake);
        adapter.respond = (request) async {
          if (request.uri.path == '/v0/me') return _user();
          if (status == 0) {
            throw DioException(
              requestOptions: request,
              type: DioExceptionType.connectionTimeout,
            );
          }
          return _json({}, status: status);
        };

        await sync.syncCollectibles();

        expect(adapter.requests.map((r) => r.method), ['GET', 'GET']);
        expect(fake.probes, [123]);
        expect(fake.readUids, [123]);
        expect(fake.updates, hasLength(1));
        expect(sync.tokenValidation?.valid, isFalse);
        expect(sync.usingWebSession, isTrue);
      });
    }

    test(
      'the first batch write failing with 502 restarts from web data',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        await GStorage.putCollectible(
          CollectedBangumi(
            _subject(),
            DateTime.utc(2026, 1, 1),
            CollectType.watched.value,
          ),
        );
        final fake = _FakeWebSession(uid: 123)
          ..onRead = (_, _) => <BangumiCollection>[];
        final sync = BangumiSyncService.forTesting(fake);
        adapter.respond = (request) async {
          if (request.uri.path == '/v0/me') return _user();
          if (request.method == 'POST') return _json({}, status: 502);
          return _json({'data': [], 'total': 0, 'limit': 50});
        };

        await sync.syncCollectibles();

        expect(adapter.requests.map((r) => r.method), ['GET', 'GET', 'POST']);
        expect(fake.readUids, [123]);
        expect(fake.updates, [
          (456, 123, 0, BangumiCollectionType.watched.value),
        ]);
        expect(sync.tokenValidation?.valid, isFalse);
        expect(sync.usingWebSession, isTrue);
      },
    );

    test(
      'a partial API batch is not replayed and the next sync uses web',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        for (final item in [
          _subject(),
          BangumiItem.fromJson({
            'id': 789,
            'name': 'Second subject',
            'rating': <String, Object>{},
            'images': <String, String>{},
          }),
        ]) {
          await GStorage.putCollectible(
            CollectedBangumi(
              item,
              DateTime.utc(2026, 1, 1),
              CollectType.watched.value,
            ),
          );
        }
        final fake = _FakeWebSession(
          uid: 123,
        )..onRead = (_, _) => [_collection(456, BangumiCollectionType.watched)];
        final sync = BangumiSyncService.forTesting(fake);
        adapter.respond = (request) async {
          if (request.uri.path == '/v0/me') return _user();
          if (request.method == 'POST') {
            return _json(
              {},
              status: request.uri.path.endsWith('/456') ? 200 : 502,
            );
          }
          return _json({'data': [], 'total': 0, 'limit': 50});
        };

        await expectLater(
          sync.syncCollectibles(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('已确认 1 项'),
            ),
          ),
        );
        expect(fake.probes, isEmpty);
        expect(sync.tokenValidation?.valid, isFalse);
        final apiRequests = adapter.requests.length;

        await sync.syncCollectibles();

        expect(adapter.requests, hasLength(apiRequests));
        expect(fake.readUids, [123]);
        expect(fake.updates.map((u) => u.$1), [789]);
      },
    );

    test(
      'a later failure keeps the confirmed item and requires re-read',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
        await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'web-cookie');
        final first = _subject();
        final second = BangumiItem.fromJson({
          'id': 789,
          'name': 'Second subject',
          'rating': <String, Object>{},
          'images': <String, String>{},
        });
        await GStorage.putCollectible(
          CollectedBangumi(
            first,
            DateTime.utc(2026, 1, 1),
            CollectType.watched.value,
          ),
        );
        await GStorage.putCollectible(
          CollectedBangumi(
            second,
            DateTime.utc(2026, 1, 1),
            CollectType.watched.value,
          ),
        );
        final fake = _FakeWebSession(uid: kMeasuredWebUid);
        fake.onRead = (expectedUid, report) => <BangumiCollection>[];
        fake.onUpdate = (id, uid, previous, interest) => id == 456;
        final sync = BangumiSyncService.forTesting(fake);

        await expectLater(sync.syncCollectibles(), throwsA(isA<StateError>()));
        expect(fake.readUids, [kMeasuredWebUid]);
        expect(fake.updates.map((u) => u.$1), [456, 789]);
        expect(sync.usingWebSession, isFalse);

        fake.onRead = (expectedUid, report) => [
          _collection(456, BangumiCollectionType.watched),
        ];
        fake.onUpdate = (id, uid, previous, interest) => true;
        fake.updates.clear();
        await sync.syncCollectibles();

        expect(fake.readUids, [kMeasuredWebUid, kMeasuredWebUid]);
        expect(fake.updates.map((u) => u.$1), [789]);
      },
    );
  });
}

const int kMeasuredWebUid = 42;

String _uidPage(int uid) => '<script>var CHOBITS_UID = $uid;</script>';

typedef _ReadHook =
    List<BangumiCollection> Function(
      int expectedUid,
      void Function(String, int, int)? onProgress,
    );

class _FakeWebSession extends BangumiWebSession {
  _FakeWebSession({required this.uid})
    : super(dio: Dio(BaseOptions(baseUrl: 'https://bgm.tv')));

  @override
  final int uid;
  final probes = <int>[];
  final readUids = <int>[];
  final updates = <(int id, int uid, int previousInterest, int interest)>[];
  _ReadHook? onRead;
  bool Function(int id, int uid, int previousInterest, int interest)? onUpdate;

  @override
  Future<int> verifyCollectionUid() async {
    probes.add(uid);
    return uid;
  }

  @override
  Future<List<BangumiCollection>> readCollections({
    required int expectedUid,
    void Function(String, int, int)? onProgress,
  }) async {
    readUids.add(expectedUid);
    final hook = onRead;
    if (hook == null) throw const BangumiWebCollectionException('not stubbed');
    return hook(expectedUid, onProgress);
  }

  @override
  Future<bool> updateCollectionStatus(
    int subjectId, {
    required int expectedUid,
    required int interest,
    int? previousInterest,
  }) async {
    updates.add((subjectId, expectedUid, previousInterest ?? 0, interest));
    final hook = onUpdate;
    return hook == null ||
        hook(subjectId, expectedUid, previousInterest ?? 0, interest);
  }
}

ResponseBody _json(Object data, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(data),
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

ResponseBody _user([String username = 'saved-user']) =>
    _json({'id': 123, 'username': username, 'avatar': <String, String>{}});

BangumiItem _subject() => BangumiItem.fromJson({
  'id': 456,
  'name': 'Test subject',
  'rating': <String, Object>{},
  'images': <String, String>{},
});

BangumiCollection _collection(int id, BangumiCollectionType type) =>
    BangumiCollection(
      id,
      '2026-01-01',
      DateTime.utc(2026, 1, 1),
      type,
      'Subject $id',
      '',
      '',
      0,
      0,
      const <String, String>{},
      const <Map<String, dynamic>>[],
    );

({BangumiWebSession session, _BangumiAdapter adapter}) _mockWeb({int? uid}) {
  final adapter = _BangumiAdapter();
  final dio = Dio(
    BaseOptions(
      baseUrl: 'https://bgm.tv',
      followRedirects: false,
      responseType: ResponseType.plain,
      validateStatus: (_) => true,
    ),
  );
  dio.httpClientAdapter.close();
  dio.httpClientAdapter = adapter;
  addTearDown(() => dio.close(force: true));
  return (session: BangumiWebSession(dio: dio), adapter: adapter);
}

ResponseBody _html(String value, {int status = 200}) => ResponseBody.fromString(
  value,
  status,
  headers: {
    Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    if (status == 302) 'location': ['/subject/456'],
  },
);

String _webForm({int uid = 123, int interest = 3, String actionOrigin = ''}) =>
    '''<script>var CHOBITS_UID = $uid;</script>
<form method="post" action="$actionOrigin/subject/456/interest/update?gh=deadbeef">
<input type="hidden" name="referer" value="subject">
${[for (var i = 1; i <= 5; i++) '<input type="radio" name="interest" value="$i" ${i == interest ? 'checked' : ''}>'].join('\n')}
<input name="tags" value="科幻 &amp; 日常">
<textarea name="comment">喜欢 &amp; 推荐</textarea>
<input type="radio" name="rating" value="8" checked>
<input type="checkbox" name="privacy" value="1" checked>
<input type="submit" name="update" value="保存">
</form>''';

class _BangumiAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final payloads = <String?>[];
  Future<ResponseBody> Function(RequestOptions) respond = (_) async => _user();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    payloads.add(
      requestStream == null
          ? null
          : await utf8.decoder.bind(requestStream).join(),
    );
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}
