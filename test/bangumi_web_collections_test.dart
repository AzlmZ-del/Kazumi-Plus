import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kazumi/modules/bangumi/bangumi_collection_type.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/sync/bangumi_web_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FixtureAdapter adapter;
  late BangumiWebSession session;
  late Directory directory;
  late PathProviderPlatform originalPathProvider;
  String cookie = 'stored-cookie';

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp(
      'kazumi_web_collections_',
    );
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    Hive.init(directory.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPathProvider;
    await directory.delete(recursive: true);
  });

  setUp(() async {
    cookie = 'stored-cookie';
    adapter = _FixtureAdapter();
    adapter.respond = _defaultRoute;
    final dio = Dio(
      BaseOptions(
        baseUrl: 'https://bgm.tv',
        followRedirects: false,
        validateStatus: (_) => true,
        responseType: ResponseType.plain,
        headers: const {'User-Agent': 'test'},
      ),
    );
    dio.httpClientAdapter.close();
    dio.httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    session = BangumiWebSession(dio: dio);
    await GStorage.putSetting(SettingsKeys.bangumiWebCookie, cookie);
  });

  test(
    'verifyCollectionUid accepts repeated matching positive declarations',
    () async {
      adapter.respond = (_) => _html('''
<script>var SHOW_ROBOT = '0', CHOBITS_UID = 42;</script>
<script>var INTEREST_TYPE = 0;var CHOBITS_UID = 42;</script>''');
      expect(await session.verifyCollectionUid(), 42);
      expect(session.uid, 42);
    },
  );

  test(
    'verifyCollectionUid rejects missing, conflicting, zero and non-200 pages',
    () async {
      adapter.respond = (_) => _html('<html><body>no uid</body></html>');
      await expectLater(
        session.verifyCollectionUid(),
        throwsA(isA<BangumiWebCollectionException>()),
      );

      adapter.respond = (_) => _html(_subjectPage(uid: 0));
      await expectLater(
        session.verifyCollectionUid(),
        throwsA(isA<BangumiWebCollectionException>()),
      );

      adapter.respond = (_) => _html('''
<script>var CHOBITS_UID = 42;</script>
<script>var CHOBITS_UID = 43;</script>''');
      await expectLater(
        session.verifyCollectionUid(),
        throwsA(isA<BangumiWebCollectionException>()),
      );

      adapter.respond = (_) => _html(_subjectPage(uid: 42), status: 500);
      await expectLater(
        session.verifyCollectionUid(),
        throwsA(isA<BangumiWebCollectionException>()),
      );

      adapter.respond = (_) => _html(_subjectPage(uid: 42), status: 302);
      await expectLater(
        session.verifyCollectionUid(),
        throwsA(isA<BangumiWebCollectionException>()),
      );
    },
  );

  test(
    'readCollections accepts repeated matching UIDs on list pages',
    () async {
      adapter.fixtures = _fixturesFor(
        uid: 42,
        slug: 'chobits',
        repeatedUidDeclarations: true,
      );
      final collections = await session.readCollections(expectedUid: 42);
      expect(collections, hasLength(6));
    },
  );

  test('readCollections rejects conflicting UIDs on list pages', () async {
    adapter.fixtures = _fixturesFor(
      uid: 42,
      slug: 'chobits',
      conflictingUidCategory: 'wish',
    );
    await expectLater(
      session.readCollections(expectedUid: 42),
      throwsA(isA<BangumiWebCollectionException>()),
    );
  });

  test(
    'readCollections parses all five categories with count and dedup',
    () async {
      adapter.fixtures = _fixturesFor(uid: 42, slug: 'chobits');
      final progress = <(String, int, int)>[];
      final collections = await session.readCollections(
        expectedUid: 42,
        onProgress: (label, current, total) =>
            progress.add((label, current, total)),
      );

      expect(collections, hasLength(6));
      expect(collections.map((item) => item.type).toSet(), {
        BangumiCollectionType.planToWatch,
        BangumiCollectionType.watched,
        BangumiCollectionType.watching,
        BangumiCollectionType.onHold,
        BangumiCollectionType.abandoned,
      });
      final first = collections.firstWhere((item) => item.bangumiId == 554779);
      expect(first.type, BangumiCollectionType.watching);
      expect(first.name, 'CHOBITS');
      expect(first.nameCn, '人形电脑天使心');
      expect(first.shortSummary, '');
      expect(first.updatedAt.toUtc(), DateTime.utc(2026, 8, 17, 16));
      expect(first.images['common'], 'https://cdn.bgm.tv/cover.jpg');
      expect(progress.length, greaterThanOrEqualTo(5));
      expect(
        progress.any((entry) => entry.$1.contains('在看') && entry.$2 == 2),
        isTrue,
      );
    },
  );

  test('includes private rows in the authenticated list', () async {
    final fixtures = _fixturesFor(uid: 42, slug: 'chobits');
    const path = '/anime/list/chobits/do';
    fixtures[path] = fixtures[path]!.replaceFirst(
      '<h3>',
      '<span title="仅自己可见">私密</span><h3>',
    );
    adapter.fixtures = fixtures;
    final items = await session.readCollections(expectedUid: 42);
    expect(items.where((item) => item.bangumiId == 554779), hasLength(1));
    expect(
      adapter.requests.every(
        (r) => r.headers['Cookie'] == 'chii_auth=stored-cookie',
      ),
      isTrue,
    );
  });

  test(
    'a skipped or unrecognized row never yields an empty snapshot',
    () async {
      final fixtures = _fixturesFor(uid: 42, slug: 'chobits');
      const path = '/anime/list/chobits/wish';
      fixtures[path] = fixtures[path]!.replaceFirst(
        '<ul id="browserItemList">',
        '<ul id="browserItemList"><li>unknown</li>',
      );
      adapter.fixtures = fixtures;
      await expectLater(
        session.readCollections(expectedUid: 42),
        throwsA(isA<BangumiWebCollectionException>()),
      );
    },
  );

  test('readCollections uses slug different from numeric UID', () async {
    adapter.fixtures = _fixturesFor(uid: 42, slug: 'chobits');
    await session.readCollections(expectedUid: 42);
    final paths = adapter.requests
        .map((request) => request.uri.path)
        .where((path) => path.startsWith('/anime/list/chobits/'))
        .toSet();
    expect(paths.length, greaterThanOrEqualTo(5));
    expect(
      adapter.requests
          .map((request) => request.uri.path)
          .where((path) => path == '/anime/list/42/do'),
      hasLength(1),
    );
  });

  test(
    'readCollections rejects wrong UID, missing fields and empty pages',
    () async {
      adapter.fixtures = _fixturesFor(uid: 42, slug: 'chobits');
      await expectLater(
        session.readCollections(expectedUid: 999),
        throwsA(isA<BangumiWebCollectionException>()),
      );

      adapter.fixtures = _fixturesFor(
        uid: 42,
        slug: 'chobits',
        omitDateFor: 554779,
      );
      await expectLater(
        session.readCollections(expectedUid: 42),
        throwsA(isA<BangumiWebCollectionException>()),
      );

      adapter.fixtures = _fixturesFor(
        uid: 42,
        slug: 'chobits',
        blankItemsCategory: 'collect',
      );
      await expectLater(
        session.readCollections(expectedUid: 42),
        throwsA(isA<BangumiWebCollectionException>()),
      );
    },
  );

  test('readCollections rejects duplicate pages and missing page', () async {
    adapter.fixtures = _fixturesFor(
      uid: 42,
      slug: 'chobits',
      duplicateItems: true,
    );
    await expectLater(
      session.readCollections(expectedUid: 42),
      throwsA(isA<BangumiWebCollectionException>()),
    );

    adapter.fixtures = _fixturesFor(
      uid: 42,
      slug: 'chobits',
      skipPageTwo: true,
    );
    await expectLater(
      session.readCollections(expectedUid: 42),
      throwsA(isA<BangumiWebCollectionException>()),
    );
  });

  test('readCollections distinguishes login page from empty list', () async {
    adapter.respond = (_) => _html('''
      <script>var CHOBITS_UID = 42;</script>
      <form name="login" action="/FollowTheRabbit"></form>''');
    await expectLater(
      session.readCollections(expectedUid: 42),
      throwsA(isA<BangumiWebCollectionException>()),
    );
  });

  test('readCollections rejects credential change during fetch', () async {
    adapter.respond = (request) {
      if (request.uri.path == '/subject/1') {
        return _html(_subjectPage(uid: 42));
      }
      GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'changed-cookie');
      return _html(
        _listPage(
          account: 'chobits',
          category: 'do',
          page: 1,
          nav: _nav('chobits', const {
            'wish': 0,
            'collect': 0,
            'do': 2,
            'on_hold': 0,
            'dropped': 0,
          }, focus: 'do'),
          items: '',
        ),
      );
    };
    await expectLater(
      session.readCollections(expectedUid: 42),
      throwsA(isA<BangumiWebCollectionException>()),
    );
  });

  test(
    'updateCollectionStatus checks previous interest before writing',
    () async {
      var interest = 3;
      adapter.respond = (request) {
        if (request.method == 'POST') {
          interest =
              int.tryParse(request.data['interest']?.toString() ?? '') ?? 3;
          return _html('ok', status: 302);
        }
        return _html(_interestPage(uid: 42, interest: interest));
      };

      expect(
        await session.updateCollectionStatus(
          554779,
          expectedUid: 42,
          interest: 2,
          previousInterest: 3,
        ),
        isTrue,
      );
      expect(
        adapter.requests.any((request) => request.method == 'POST'),
        isTrue,
      );

      adapter.requests.clear();
      expect(
        await session.updateCollectionStatus(
          554779,
          expectedUid: 42,
          interest: 4,
          previousInterest: 1,
        ),
        isFalse,
      );
      expect(
        adapter.requests.any((request) => request.method == 'POST'),
        isFalse,
      );
    },
  );

  test(
    'loads and verifies the collection dialog when overview has no form',
    () async {
      var interest = 0;
      adapter.respond = (request) {
        if (request.method == 'POST') {
          expect(request.uri.path, '/subject/554779/interest/update');
          expect(request.uri.queryParameters, {'gh': 'deadbeef'});
          expect(request.data['tags'], '日常');
          expect(request.data['comment'], '保留短评');
          interest = int.parse(request.data['interest'].toString());
          return _html('ok', status: 302);
        }
        if (request.uri.path == '/update/554779') {
          expect(request.uri.queryParameters, {'keepThis': 'false'});
          return _html(
            _interestPage(uid: 42, interest: interest)
                .replaceFirst('<script>var CHOBITS_UID = 42;</script>', '')
                .replaceFirst('name="tags" value=""', 'name="tags" value="日常"')
                .replaceFirst(
                  '<textarea name="comment"></textarea>',
                  '<textarea name="comment">保留短评</textarea>',
                ),
          );
        }
        return _html(
          '''<script>var CHOBITS_UID = 42;</script>
<a href="/update/554779?keepThis=false&amp;TB_iframe=true&amp;width=500">收藏</a>''',
        );
      };

      expect(
        await session.updateCollectionStatus(
          554779,
          expectedUid: 42,
          interest: 3,
          previousInterest: 0,
        ),
        isTrue,
      );
      expect(adapter.requests.map((r) => r.uri.path), [
        '/subject/554779',
        '/update/554779',
        '/subject/554779/interest/update',
        '/subject/554779',
        '/update/554779',
      ]);
      expect(
        adapter.requests.every(
          (r) => r.headers['Cookie'] == 'chii_auth=$cookie',
        ),
        isTrue,
      );
    },
  );

  test(
    'accepts repeated matching UIDs in overview and collection dialog',
    () async {
      adapter.respond = (request) {
        if (request.uri.path == '/update/554779') {
          return _html(_interestPage(uid: 42, interest: 3, repeatedUid: true));
        }
        return _html('''<script>var CHOBITS_UID = 42;</script>
<script>var CHOBITS_UID = 42;</script>
<a href="/update/554779?keepThis=false&amp;TB_iframe=true">收藏</a>''');
      };

      expect(
        await session.updateCollectionStatus(
          554779,
          expectedUid: 42,
          interest: 3,
          previousInterest: 3,
        ),
        isTrue,
      );
      expect(adapter.requests.map((request) => request.uri.path), [
        '/subject/554779',
        '/update/554779',
      ]);
    },
  );

  for (final invalid in [
    'uid',
    'conflicting UID',
    'redirect',
    'action',
    'cookie',
  ]) {
    test('collection dialog rejects $invalid before posting', () async {
      adapter.respond = (request) async {
        if (request.uri.path == '/update/554779') {
          if (invalid == 'cookie') {
            await GStorage.putSetting(SettingsKeys.bangumiWebCookie, 'changed');
          }
          var page = _interestPage(
            uid: invalid == 'uid' ? 999 : 42,
            interest: 0,
          );
          if (invalid == 'conflicting UID') {
            page = page.replaceFirst(
              '</body>',
              '<script>var CHOBITS_UID = 43;</script></body>',
            );
          }
          if (invalid == 'action') {
            page = page.replaceFirst(
              'action="/subject/',
              'action="https://example.invalid/subject/',
            );
          }
          return _html(page, status: invalid == 'redirect' ? 302 : 200);
        }
        return _html('''<script>var CHOBITS_UID = 42;</script>
<a href="/update/554779?keepThis=false&amp;TB_iframe=true">收藏</a>''');
      };
      await expectLater(
        session.updateCollectionStatus(554779, expectedUid: 42, interest: 3),
        throwsA(isA<BangumiWebCollectionException>()),
      );
      expect(adapter.requests.map((r) => r.method), ['GET', 'GET']);
    });
  }

  test('updateCollectionStatus treats unchecked interest as 0', () async {
    var interest = 0;
    adapter.respond = (request) {
      if (request.method == 'POST') {
        interest =
            int.tryParse(request.data['interest']?.toString() ?? '') ?? 0;
        return _html('ok', status: 302);
      }
      return _html(_interestPage(uid: 42, interest: interest));
    };
    expect(
      await session.updateCollectionStatus(
        554779,
        expectedUid: 42,
        interest: 2,
        previousInterest: 0,
      ),
      isTrue,
    );
    expect(adapter.requests.any((request) => request.method == 'POST'), isTrue);
  });
}

ResponseBody _defaultRoute(RequestOptions request) {
  final path = request.uri.path;
  if (path == '/subject/1') {
    return _html(_subjectPage(uid: 42));
  }
  final match = RegExp(r'^/anime/list/([^/]+)/(\w+)$').firstMatch(path);
  if (match == null) {
    return _html('<html><body>not found</body></html>', status: 404);
  }
  final account = match.group(1)!;
  final category = match.group(2)!;
  final page = int.tryParse(request.uri.queryParameters['page'] ?? '1') ?? 1;
  return _html(_listPage(account: account, category: category, page: page));
}

Map<String, String> _fixturesFor({
  required int uid,
  required String slug,
  int? omitDateFor,
  String? blankItemsCategory,
  bool duplicateItems = false,
  bool skipPageTwo = false,
  bool repeatedUidDeclarations = false,
  String? conflictingUidCategory,
}) {
  const counts = <String, int>{
    'wish': 1,
    'collect': 1,
    'do': 2,
    'on_hold': 1,
    'dropped': 1,
  };
  final fixtures = <String, String>{
    '/subject/1': _subjectPage(uid: uid, repeatedUid: repeatedUidDeclarations),
    '/anime/list/$uid/do': _listPage(
      account: slug,
      category: 'do',
      page: 1,
      nav: _nav(slug, counts, focus: 'do'),
      items: _item(554779, false),
      uid: uid,
      repeatedUid: repeatedUidDeclarations,
    ),
  };
  for (final entry in counts.entries) {
    final count = entry.value;
    final ids = <int>[
      for (var i = 0; i < count; i++)
        100000 + entry.key.codeUnits.first * 100 + i,
    ];
    if (entry.key == 'do') {
      ids
        ..clear()
        ..addAll([554779, 554780]);
    }
    if (duplicateItems && entry.key == 'do') ids[1] = ids[0];
    final pages = ids.isEmpty ? 1 : (ids.length > 1 ? 2 : 1);
    for (var page = 1; page <= pages; page++) {
      if (skipPageTwo && page == 2) continue;
      final pageIds = pages == 1 ? ids : <int>[ids[page - 1]];
      final items = entry.key == blankItemsCategory
          ? ''
          : pageIds.map((id) => _item(id, omitDateFor == id)).join('\n');
      final nav = _nav(slug, counts, focus: entry.key);
      final key =
          '/anime/list/$slug/${entry.key}${page == 1 ? '' : '?page=$page'}';
      fixtures[key] = _listPage(
        account: slug,
        category: entry.key,
        page: page,
        nav: nav,
        items: items,
        pages: pages,
        uid: uid,
        repeatedUid: repeatedUidDeclarations,
        additionalUid: entry.key == conflictingUidCategory
            ? (uid == 42 ? 43 : 42)
            : null,
      );
    }
  }
  return fixtures;
}

String _nav(String account, Map<String, int> counts, {String? focus}) {
  final labels = <String, String>{
    'wish': '想看',
    'collect': '看过',
    'do': '在看',
    'on_hold': '搁置',
    'dropped': '抛弃',
  };
  return labels.entries
      .map(
        (entry) =>
            '<a href="/anime/list/$account/${entry.key}"'
            '${entry.key == focus ? ' class="focus"' : ''}>'
            '${entry.value} <span>${counts[entry.key] ?? 0}</span></a>',
      )
      .join('\n');
}

String _listPage({
  required String account,
  required String category,
  required int page,
  String? nav,
  String items = '',
  int pages = 1,
  int uid = 42,
  bool repeatedUid = false,
  int? additionalUid,
}) {
  final navHtml =
      nav ??
      _nav(account, const {
        'wish': 0,
        'collect': 0,
        'do': 0,
        'on_hold': 0,
        'dropped': 0,
      }, focus: category);
  final pageLinks = <String>[
    '<strong class="p_cur">$page</strong>',
    for (var p = 1; p <= pages; p++)
      if (p != page)
        '<a class="p" href="/anime/list/$account/$category?page=$p">$p</a>',
  ];
  return '''
<!doctype html><html><body>
<script>var SHOW_ROBOT = '0', CHOBITS_UID = $uid, CHOBITS_USERNAME = '$account';</script>
${repeatedUid ? '<script>var CHOBITS_UID = $uid;</script>' : ''}
${additionalUid == null ? '' : '<script>var CHOBITS_UID = $additionalUid;</script>'}
<ul class="navSubTabs">$navHtml</ul>
<ul id="browserItemList">$items</ul>
<div class="page_inner">${pageLinks.join(' ')}</div>
</body></html>''';
}

String _item(int id, bool omitDate) =>
    '''
<li id="item_$id" class="item">
  <h3><a class="l" href="/subject/$id">${id == 554779 ? '人形电脑天使心' : 'Subject $id'}</a></h3>
  <small class="grey">${id == 554779 ? 'CHOBITS' : 'Original $id'}</small>
  <span class="cover"><img src="//cdn.bgm.tv/cover.jpg"></span>
  <p class="collectInfo"><span class="tip_j">${omitDate ? '' : '2026-8-18'}</span></p>
</li>''';

String _subjectPage({required int uid, bool repeatedUid = false}) =>
    '''
<html><body><script>var CHOBITS_UID = $uid;</script>
${repeatedUid ? '<script>var CHOBITS_UID = $uid;</script>' : ''}
</body></html>''';

String _interestPage({
  required int uid,
  required int interest,
  bool repeatedUid = false,
}) =>
    '''
<html><body>
<script>var CHOBITS_UID = $uid;</script>
${repeatedUid ? '<script>var CHOBITS_UID = $uid;</script>' : ''}
<form method="post" action="/subject/554779/interest/update?gh=deadbeef">
  ${[for (var i = 1; i <= 5; i++) '<input type="radio" name="interest" value="$i" ${i == interest ? 'checked' : ''}>'].join('\n')}
  <input name="tags" value="">
  <textarea name="comment"></textarea>
  <input type="submit" name="update" value="保存">
</form>
</body></html>''';

ResponseBody _html(String value, {int status = 200}) => ResponseBody.fromString(
  value,
  status,
  headers: {
    Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    if (status == 302) 'location': ['/subject/1'],
  },
);

class _FixtureAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Map<String, String> fixtures = const {};
  late FutureOr<ResponseBody> Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (fixtures.isNotEmpty) {
      final key =
          '${options.uri.path}${options.uri.hasQuery ? '?${options.uri.query}' : ''}';
      final body = fixtures[key];
      if (body == null) {
        return _html(
          '<html><body>missing fixture: $key</body></html>',
          status: 404,
        );
      }
      return _html(body);
    }
    return await respond(options);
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
