import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/pages/search/search_controller.dart';
import 'package:kazumi/pages/search/search_page.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/repositories/search_history_repository.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/request/clients/bangumi_client.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/request/core/ech_adapter.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late _SearchAdapter adapter;

  final capturedSubjects =
      (jsonDecode(
                File(
                  'test/fixtures/bangumi_adult_classification.json',
                ).readAsStringSync(),
              )
              as List)
          .cast<Map<String, dynamic>>();
  for (final sample in capturedSubjects) {
    test(
      'classifies captured subject ${sample['id']} (${sample['name_cn']})',
      () {
        final item = BangumiItem.fromJson({
          'name': sample['name_cn'],
          'rating': <String, Object>{},
          'images': <String, String>{},
          ...sample,
        });
        expect(item.isAdultContent, sample['expectedAdult']);
      },
    );
  }

  for (final field in ['meta_tags', 'metaTags']) {
    test('reads explicit R18 classification from $field with nsfw false', () {
      final item = BangumiItem.fromJson({
        ..._subject(1, nsfw: false),
        field: ['OVA', 'R18'],
      });
      expect(item.nsfw, isFalse);
      expect(item.isAdultContent, isTrue);
    });
  }

  test(
    'merges both metadata spellings and removes whitespace and duplicates',
    () {
      final item = BangumiItem.fromJson({
        ..._subject(1),
        'metaTags': [' TV ', 'R18'],
        'meta_tags': ['R18', ' '],
      });
      expect(item.metaTags, ['TV', 'R18']);
    },
  );

  test('raw nsfw flag hides subjects even without adult tags', () {
    expect(
      BangumiItem.fromJson(_subject(1, nsfw: true)).isAdultContent,
      isTrue,
    );
  });

  for (final tag in ['r18', ' R-18 ', '18x', '18禁', '里番', '裏番']) {
    test('recognizes exact adult tag $tag', () {
      expect(
        BangumiItem.fromJson(_subject(1, tags: [tag])).isAdultContent,
        isTrue,
      );
    });
  }

  test('does not infer adult content from broad or partial tag matches', () {
    final item = BangumiItem.fromJson(
      _subject(
        1,
        nsfw: false,
        tags: ['卖肉', '重口味', 'OVA', 'R18讨论', '不是里番', 'H', 'NTR'],
      ),
    );
    expect(item.isAdultContent, isFalse);
  });

  setUpAll(() async {
    Logger.level = Level.off;
    await Directory('tmp').create(recursive: true);
    directory = await Directory('tmp').createTemp('r18_search_test_');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.absolute.path);
    Hive.init(directory.absolute.path);
    await GStorage.init();
  });

  setUp(() async {
    await GStorage.putSetting(SettingsKeys.bangumiAccessToken, 'test-token');
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'direct');
    await GStorage.putSetting(SettingsKeys.bangumiShowR18, false);
    await GStorage.putSetting(SettingsKeys.bangumiShowUntranslated, true);
    DioFactory.reset();
    adapter = _SearchAdapter();
    DioFactory.bangumiDio.httpClientAdapter.close();
    DioFactory.bangumiDio.httpClientAdapter = adapter;
  });

  tearDown(() {
    DioFactory.reset();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    expect(
      directory.absolute.path.startsWith(Directory('tmp').absolute.path),
      isTrue,
    );
    await directory.delete(recursive: true);
  });

  test('search content defaults preserve explicitly saved preferences', () async {
    const showR18 = SettingsKeys.bangumiShowR18;
    const showUntranslated = SettingsKeys.bangumiShowUntranslated;
    await GStorage.resetSettings([showR18, showUntranslated]);

    expect(GStorage.getSetting(showR18), isFalse);
    expect(GStorage.getSetting(showUntranslated), isTrue);

    await GStorage.putSetting(showR18, true);
    await GStorage.putSetting(showUntranslated, false);

    expect(GStorage.getSetting(showR18), isTrue);
    expect(GStorage.getSetting(showUntranslated), isFalse);
  });

  for (final mode in ['direct', 'ech', 'mirror']) {
    test(
      '$mode toggle changes upstream filter without changing route or credentials',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        for (final enabled in [false, true]) {
          await GStorage.putSetting(SettingsKeys.bangumiShowR18, enabled);
          final page = await BangumiApi.bangumiSearch('test', offset: 20);
          expect(page, isNotNull);
          final includesAdult = enabled || mode == 'mirror';
          expect(page!.rawCount, includesAdult ? 2 : 1);
          expect(page.authError, isNull);
          expect(
            page.items.map((item) => item.id),
            includesAdult ? [1, 2] : [1],
          );
          if (includesAdult) expect(page.items.last.isAdultContent, isTrue);
          expect(
            (adapter.requests.last.data as Map)['filter']['nsfw'],
            enabled,
          );
        }
        expect(adapter.requests, hasLength(2));
        final first = adapter.requests.first;
        final second = adapter.requests.last;
        expect(
          first.uri.host,
          mode == 'mirror' ? 'api.kazumi.fyi' : 'api.bgm.tv',
        );
        expect(first.uri.queryParameters, {'limit': '20', 'offset': '20'});
        expect(second.uri, first.uri);
        final firstBody = Map<String, dynamic>.from(first.data as Map);
        final secondBody = Map<String, dynamic>.from(second.data as Map);
        final firstFilter = Map<String, dynamic>.from(
          firstBody.remove('filter'),
        );
        final secondFilter = Map<String, dynamic>.from(
          secondBody.remove('filter'),
        );
        expect(firstFilter.remove('nsfw'), isFalse);
        expect(secondFilter.remove('nsfw'), isTrue);
        expect(secondFilter, firstFilter);
        expect(secondBody, firstBody);
        expect(
          first.extra[echExtra.keys.single],
          mode == 'ech' ? true : isNull,
        );
        expect(
          second.extra[echExtra.keys.single],
          first.extra[echExtra.keys.single],
        );
        for (final request in adapter.requests) {
          expect(
            request.headers['Authorization'],
            mode == 'mirror' ? isNull : 'Bearer test-token',
          );
          if (mode == 'mirror') {
            expect(request.headers['X-Signature'], isNotEmpty);
          }
        }
      },
    );

    test('$mode remains configured when no token is available', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
      await BangumiApi.bangumiSearch('test');
      final request = adapter.requests.single;
      expect(
        request.uri.host,
        mode == 'mirror' ? 'api.kazumi.fyi' : 'api.bgm.tv',
      );
      expect(request.headers['Authorization'], isNull);
      expect(
        request.extra[echExtra.keys.single],
        mode == 'ech' ? true : isNull,
      );
    });
  }

  for (final mode in ['direct', 'ech']) {
    test(
      '$mode adult search sends an anonymous request without a token',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        await GStorage.putSetting(SettingsKeys.bangumiShowR18, true);
        await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '  ');

        final page = await BangumiApi.bangumiSearch('test');

        expect(page!.authError, isNull);
        expect(page.items.map((item) => item.id), [1]);
        final request = adapter.requests.single;
        expect(request.uri.host, 'api.bgm.tv');
        expect(request.headers['Authorization'], isNull);
        expect(
          request.extra[echExtra.keys.single],
          mode == 'ech' ? true : isNull,
        );
        expect((request.data as Map)['filter']['nsfw'], isTrue);
        expect(GStorage.getSetting(SettingsKeys.bangumiAcceleration), mode);
      },
    );

    for (final status in [401, 403]) {
      test('$mode adult search surfaces final HTTP $status', () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        await GStorage.putSetting(SettingsKeys.bangumiShowR18, true);
        adapter.rejectToken = true;
        adapter.rejectionStatus = status;
        if (status == 401) adapter.anonymousRejectionStatus = 401;

        final page = await BangumiApi.bangumiSearch('test');

        expect(
          page!.authError,
          status == 401
              ? BangumiSearchAuthError.unauthorized
              : BangumiSearchAuthError.accessDenied,
        );
        expect(adapter.requests, hasLength(status == 401 ? 2 : 1));
        final request = adapter.requests.first;
        expect(request.uri.host, 'api.bgm.tv');
        expect(request.headers['Authorization'], 'Bearer test-token');
        expect(
          request.extra[echExtra.keys.single],
          mode == 'ech' ? true : isNull,
        );
        if (status == 401) {
          expect(adapter.requests.last.headers['Authorization'], isNull);
          expect(adapter.requests.last.uri, request.uri);
          expect(
            adapter.requests.last.extra[echExtra.keys.single],
            request.extra[echExtra.keys.single],
          );
        }
        expect(GStorage.getSetting(SettingsKeys.bangumiAcceleration), mode);
      });
    }

    test('$mode never retries an already anonymous 401', () async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
      await GStorage.putSetting(SettingsKeys.bangumiShowR18, true);
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');
      adapter.anonymousRejectionStatus = 401;

      final page = await BangumiApi.bangumiSearch('test');

      expect(page!.authError, BangumiSearchAuthError.unauthorized);
      expect(adapter.requests.single.headers['Authorization'], isNull);
    });

    test(
      '$mode shows anonymous results until a rejected token is replaced',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        await GStorage.putSetting(SettingsKeys.bangumiShowR18, true);
        adapter.rejectToken = true;
        final controller = SearchPageController(
          CollectRepository(),
          SearchHistoryRepository(),
        );

        await controller.searchBangumi('test', type: 'init');
        expect(controller.searchAuthError, isNull);
        expect(controller.bangumiList.map((item) => item.id), [1]);
        expect(controller.isTimeOut, isFalse);
        expect(controller.isLoading, isFalse);
        expect(controller.hasMoreSearchResults, isFalse);

        await GStorage.putSetting(
          SettingsKeys.bangumiAccessToken,
          'new-test-token',
        );
        adapter.rejectToken = false;
        await controller.searchBangumi('test', type: 'init');

        expect(controller.searchAuthError, isNull);
        expect(controller.bangumiList.map((item) => item.id), [1, 2]);
        expect(controller.isLoading, isFalse);
        expect(adapter.requests, hasLength(3));
        expect(adapter.requests[1].headers['Authorization'], isNull);
        expect(
          adapter.requests.last.headers['Authorization'],
          'Bearer new-test-token',
        );
        expect(adapter.requests.last.uri, adapter.requests.first.uri);
        expect(adapter.requests.last.data, adapter.requests.first.data);
        for (final request in adapter.requests) {
          expect(request.uri.host, 'api.bgm.tv');
          expect(
            request.extra[echExtra.keys.single],
            mode == 'ech' ? true : isNull,
          );
        }
      },
    );

    test(
      '$mode anonymous retry stays on the original route if the setting changes',
      () async {
        await GStorage.putSetting(SettingsKeys.bangumiAcceleration, mode);
        adapter.rejectToken = true;
        adapter.onTokenRejected = () => GStorage.putSetting(
          SettingsKeys.bangumiAcceleration,
          mode == 'direct' ? 'ech' : 'mirror',
        );
        final page = await BangumiApi.bangumiSearch('test');
        expect(page!.authError, isNull);
        expect(page.items.map((item) => item.id), [1]);
        expect(adapter.requests, hasLength(2));
        final first = adapter.requests.first;
        final retry = adapter.requests.last;
        expect(first.headers['Authorization'], 'Bearer test-token');
        expect(retry.headers['Authorization'], isNull);
        expect(retry.uri, first.uri);
        expect(retry.data, first.data);
        expect(
          retry.extra[echExtra.keys.single],
          first.extra[echExtra.keys.single],
        );
        expect(
          retry.extra[echExtra.keys.single],
          mode == 'ech' ? true : isNull,
        );
      },
    );
  }

  test(
    'mirror adult search stays independent of official user credentials',
    () async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
      await GStorage.putSetting(SettingsKeys.bangumiShowR18, true);
      await GStorage.putSetting(SettingsKeys.bangumiAccessToken, '');

      final page = await BangumiApi.bangumiSearch('test');

      expect(page!.authError, isNull);
      expect(page.items.map((item) => item.id), [1, 2]);
      expect(adapter.requests, hasLength(1));
      expect(adapter.requests.single.uri.host, 'api.kazumi.fyi');
      expect(adapter.requests.single.headers['Authorization'], isNull);
      expect(adapter.requests.single.extra[echExtra.keys.single], isNull);
    },
  );

  test('mirror 401 is not retried and keeps mirror signing', () async {
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
    await GStorage.putSetting(SettingsKeys.bangumiShowR18, true);
    adapter.anonymousRejectionStatus = 401;

    expect(await BangumiApi.bangumiSearch('test'), isNull);
    final request = adapter.requests.single;
    expect(request.uri.host, 'api.kazumi.fyi');
    expect(request.headers['X-Signature'], isNotEmpty);
    expect(request.headers['Authorization'], isNull);
  });

  test('optional auth never sends a token to a non-official host', () async {
    await BangumiClient.instance.post(
      'https://example.com/v0/search/subjects',
      optionalAuth: true,
      data: {'keyword': 'test'},
    );
    expect(adapter.requests.single.headers['Authorization'], isNull);
  });

  for (final error in BangumiSearchAuthError.values) {
    testWidgets('renders $error with account and retry actions', (
      tester,
    ) async {
      final controller = _SeededSearchController([], authError: error);
      await tester.pumpWidget(
        MaterialApp(
          home: SearchPage(controller: controller, initialQuery: 'test'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(error.message), findsOneWidget);
      expect(find.text('Bangumi 账号'), findsOneWidget);
      expect(find.text('没有找到番剧'), findsNothing);
      expect(find.text('已经看到全部结果'), findsNothing);
      await tester.ensureVisible(find.text('重试'));
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(controller.searches, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'toggle filters missing-nsfw mirror results immediately and refreshes search',
    (tester) async {
      final controller = _SeededSearchController([
        BangumiItem.fromJson(_subject(1, nsfw: false)),
        BangumiItem.fromJson(_subject(2, tags: ['R18'])),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: SearchPage(controller: controller, initialQuery: 'test'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('一般条目'), findsOneWidget);
      expect(find.text('成人条目'), findsNothing);
      expect(find.text('1 部番剧 · 隐藏 1 部'), findsOneWidget);
      final searches = controller.searches;

      await tester.runAsync(
        () => GStorage.putSetting(SettingsKeys.bangumiShowR18, true),
      );
      await tester.pumpAndSettle();
      expect(find.text('一般条目'), findsOneWidget);
      expect(find.text('成人条目'), findsOneWidget);
      expect(find.text('2 部番剧'), findsOneWidget);
      expect(controller.searches, searches + 1);
      await tester.runAsync(
        () => GStorage.putSetting(SettingsKeys.bangumiShowR18, true),
      );
      await tester.pumpAndSettle();
      expect(controller.searches, searches + 1);

      await tester.runAsync(
        () => GStorage.putSetting(SettingsKeys.bangumiShowR18, false),
      );
      await tester.pumpAndSettle();
      expect(find.text('成人条目'), findsNothing);
      expect(controller.bangumiList, hasLength(2));
      expect(controller.searches, searches + 2);
      expect(adapter.requests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'R18-only ID result stays hidden and has no ineffective clear action',
    (tester) async {
      final controller = _SeededSearchController([
        BangumiItem.fromJson(_subject(2, nsfw: true)),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: SearchPage(controller: controller, initialQuery: 'id:2'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('成人条目'), findsNothing);
      expect(find.text('这些番剧被筛选隐藏了'), findsOneWidget);
      expect(find.text('显示全部'), findsNothing);
      final searches = controller.searches;

      await tester.runAsync(
        () => GStorage.putSetting(SettingsKeys.bangumiShowR18, true),
      );
      await tester.pumpAndSettle();
      expect(find.text('成人条目'), findsOneWidget);
      expect(find.text('这些番剧被筛选隐藏了'), findsNothing);
      expect(controller.searches, searches);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => GStorage.putSetting(SettingsKeys.bangumiShowR18, false),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}

Map<String, dynamic> _subject(
  int id, {
  bool? nsfw,
  List<String> tags = const [],
}) => {
  'id': id,
  'name': 'Subject $id',
  'name_cn': id == 2 ? '成人条目' : '一般条目',
  if (nsfw != null) 'nsfw': nsfw,
  'tags': [
    for (final tag in tags) {'name': tag},
  ],
  'rating': <String, Object>{},
  'images': <String, String>{},
};

class _SeededSearchController extends SearchPageController {
  _SeededSearchController(List<BangumiItem> items, {this.authError})
    : super(CollectRepository(), SearchHistoryRepository()) {
    bangumiList.addAll(items);
    hasMoreSearchResults = false;
  }

  final BangumiSearchAuthError? authError;

  @override
  BangumiSearchAuthError? get searchAuthError => authError;

  int searches = 0;

  @override
  Future<void> searchBangumi(String input, {String type = 'add'}) async {
    searches++;
  }
}

class _SearchAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  bool rejectToken = false;
  int rejectionStatus = 401;
  int? anonymousRejectionStatus;
  Future<void> Function()? onTokenRejected;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final hasToken = options.headers['Authorization'] != null;
    final int? status;
    if (hasToken && rejectToken) {
      await onTokenRejected?.call();
      status = rejectionStatus;
    } else {
      status = hasToken ? null : anonymousRejectionStatus;
    }
    final filter = (options.data as Map?)?['filter'] as Map?;
    final includesAdult =
        options.uri.host == 'api.kazumi.fyi' ||
        (filter?['nsfw'] == true && hasToken);
    return ResponseBody.fromString(
      jsonEncode(
        status != null
            ? {'error': 'denied'}
            : {
                'data': [
                  _subject(1, nsfw: false),
                  if (includesAdult) _subject(2, nsfw: true, tags: ['R18']),
                ],
              },
      ),
      status ?? 200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;

  @override
  Future<String?> getApplicationCachePath() async => path;
}
