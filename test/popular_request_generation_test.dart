import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/widget/bangumi_mirror_error_widget.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/pages/popular/popular_page.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/pages/popular/popular_controller.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Request {
  _Request(this.options);
  final RequestOptions options;
  final response = Completer<ResponseBody>();
  void reply(List<int> ids, {int status = 200}) {
    response.complete(
      ResponseBody.fromString(
        jsonEncode({
          'data': [
            for (final id in ids)
              {
                if (options.uri.host == 'next.bgm.tv')
                  'subject': {
                    'id': id,
                    'name': 'subject $id',
                    'rating': {},
                    'images': {},
                  }
                else ...{
                  'id': id,
                  'name': 'subject $id',
                  'rating': {},
                  'images': {},
                },
              },
          ],
        }),
        status,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      ),
    );
  }
}

class _Adapter implements HttpClientAdapter {
  final requests = <_Request>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelled,
  ) {
    final request = _Request(options);
    requests.add(request);
    return request.response.future;
  }

  Future<_Request> at(int index) async {
    for (var attempt = 0; attempt < 100; attempt++) {
      if (requests.length > index) return requests[index];
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    throw StateError('Request $index did not start');
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform originalPaths;
  late Level originalLevel;
  late PopularController controller;
  late _Adapter adapter;

  setUpAll(() async {
    originalPaths = PathProviderPlatform.instance;
    originalLevel = Logger.level;
    Logger.level = Level.off;
    directory = await Directory.systemTemp.createTemp('kazumi-popular-r15-');
    PathProviderPlatform.instance = _Paths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });
  setUp(() async {
    await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'direct');
    DioFactory.reset();
    adapter = _Adapter();
    DioFactory.bangumiDio.httpClientAdapter.close();
    DioFactory.bangumiDio.httpClientAdapter = adapter;
    controller = PopularController();
  });
  tearDownAll(() async {
    DioFactory.reset();
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    Logger.level = originalLevel;
    await directory.delete(recursive: true);
  });

  for (final tag in ['', 'B']) {
    testWidgets('page retry follows current category ($tag)', (tester) async {
      controller.setCurrentTag(tag);
      if (tag.isEmpty) {
        controller.trendList.add(
          BangumiItem.fromJson({
            'id': 1,
            'name': 'cached trend',
            'rating': {},
            'images': {},
          }),
        );
      }
      controller.isTimeOut = true;
      await tester.pumpWidget(
        MaterialApp(home: PopularPage(controller: controller)),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      expect(tester.takeException(), isNull);
      final error = tester.widget<BangumiMirrorErrorWidget>(
        find.byType(BangumiMirrorErrorWidget),
      );
      await tester.runAsync(() async {
        error.onRetry();
        final request = await adapter.at(0);
        expect(request.options.method, tag.isEmpty ? 'GET' : 'POST');
        request.reply([]);
        await pumpEventQueue();
      });
      await tester.pump();
      expect(adapter.requests, hasLength(1));
      expect(controller.isLoadingMore, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  List<int> ids() => controller.bangumiList.map((e) => e.id).toList();

  for (final oldFirst in [true, false]) {
    test('tag switch ignores A response (old first: $oldFirst)', () async {
      controller.setCurrentTag('A');
      final a = controller.queryBangumiByTag(type: 'init');
      final requestA = await adapter.at(0);
      controller.setCurrentTag('B');
      final b = controller.queryBangumiByTag(type: 'init');
      final requestB = await adapter.at(1);
      if (oldFirst) {
        requestA.reply([101]);
        await a;
        expect(ids(), isEmpty);
        expect(controller.isLoadingMore, isTrue);
        requestB.reply([202]);
        await b;
      } else {
        requestB.reply([202]);
        await b;
        requestA.reply([101]);
        await a;
      }
      expect(ids(), [202]);
      expect(controller.isLoadingMore, isFalse);
      expect(controller.isTimeOut, isFalse);
    });
  }

  test('A-B-A rejects the first A and B responses', () async {
    final pending = <Future<void>>[];
    for (final tag in ['A', 'B', 'A']) {
      controller.setCurrentTag(tag);
      pending.add(controller.queryBangumiByTag(type: 'init'));
      await adapter.at(pending.length - 1);
    }
    adapter.requests[0].reply([101]);
    adapter.requests[1].reply([202]);
    await Future.wait(pending.take(2));
    expect(ids(), isEmpty);
    expect(controller.isLoadingMore, isTrue);
    adapter.requests[2].reply([303]);
    await pending[2];
    expect(ids(), [303]);
  });

  test('same-tag refresh invalidates earlier request', () async {
    controller.setCurrentTag('A');
    final old = controller.queryBangumiByTag(type: 'init');
    final requestOld = await adapter.at(0);
    final refresh = controller.queryBangumiByTag(type: 'init');
    final requestRefresh = await adapter.at(1);
    requestOld.reply([101]);
    await old;
    expect(ids(), isEmpty);
    expect(controller.isLoadingMore, isTrue);
    requestRefresh.reply([202]);
    await refresh;
    expect(ids(), [202]);
  });

  test(
    'obsolete failure cannot end loading or publish an error state',
    () async {
      controller.setCurrentTag('A');
      final a = controller.queryBangumiByTag(type: 'init');
      final requestA = await adapter.at(0);
      controller.setCurrentTag('B');
      final b = controller.queryBangumiByTag(type: 'init');
      final requestB = await adapter.at(1);
      requestA.reply([], status: 401);
      await a;
      expect(controller.isLoadingMore, isTrue);
      expect(controller.isTimeOut, isFalse);
      requestB.reply([202]);
      await b;
      expect(ids(), [202]);
    },
  );

  test('latest empty response still sets the empty-state indicator', () async {
    controller.setCurrentTag('B');
    final b = controller.queryBangumiByTag(type: 'init');
    (await adapter.at(0)).reply([]);
    await b;
    expect(controller.isTimeOut, isTrue);
    expect(controller.isLoadingMore, isFalse);
  });

  test(
    'returning to cached trends clears old tag loading and empty state',
    () async {
      final trend = controller.queryBangumiByTrend();
      (await adapter.at(0)).reply([1]);
      await trend;
      controller.setCurrentTag('A');
      final a = controller.queryBangumiByTag(type: 'init');
      final requestA = await adapter.at(1);
      controller.setCurrentTag('');
      controller.clearBangumiList();
      expect(controller.isLoadingMore, isFalse);
      requestA.reply([]);
      await a;
      expect(controller.trendList.map((e) => e.id), [1]);
      expect(controller.isTimeOut, isFalse);
      expect(ids(), isEmpty);
    },
  );

  test('obsolete trends cannot finish current tag loading', () async {
    final trend = controller.queryBangumiByTrend();
    final requestTrend = await adapter.at(0);
    controller.setCurrentTag('A');
    final a = controller.queryBangumiByTag(type: 'init');
    final requestA = await adapter.at(1);
    requestTrend.reply([]);
    await trend;
    expect(controller.isLoadingMore, isTrue);
    expect(controller.isTimeOut, isFalse);
    requestA.reply([101]);
    await a;
    expect(ids(), [101]);
  });

  test(
    'mirror pagination uses only current items and blocks duplicate adds',
    () async {
      await GStorage.putSetting(SettingsKeys.bangumiAcceleration, 'mirror');
      controller.setCurrentTag('A');
      final a = controller.queryBangumiByTag(type: 'init');
      final requestA = await adapter.at(0);
      controller.setCurrentTag('B');
      final b = controller.queryBangumiByTag(type: 'init');
      (await adapter.at(1)).reply([2, 3]);
      await b;
      requestA.reply([1]);
      await a;
      final more = controller.queryBangumiByTag();
      final requestMore = await adapter.at(2);
      await controller.queryBangumiByTag();
      expect(adapter.requests, hasLength(3));
      expect(requestMore.options.uri.queryParameters['offset'], '2');
      expect(requestMore.options.uri.queryParameters['tag'], 'B');
      requestMore.reply([4]);
      await more;
      expect(ids(), [2, 3, 4]);
    },
  );

  test('obsolete trends do not advance pagination offset', () async {
    final old = controller.queryBangumiByTrend();
    final oldRequest = await adapter.at(0);
    controller.setCurrentTag('A');
    controller.setCurrentTag('');
    final latest = controller.queryBangumiByTrend();
    final latestRequest = await adapter.at(1);
    oldRequest.reply([9]);
    await old;
    expect(controller.trendList, isEmpty);
    latestRequest.reply([1]);
    await latest;
    final more = controller.queryBangumiByTrend();
    final moreRequest = await adapter.at(2);
    await controller.queryBangumiByTrend();
    expect(adapter.requests, hasLength(3));
    expect(moreRequest.options.uri.queryParameters['offset'], '24');
    moreRequest.reply([]);
    await more;
    expect(controller.trendList.map((e) => e.id), [1]);
  });
}
