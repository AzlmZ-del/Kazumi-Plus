part of 'bangumi_web_session.dart';

Future<List<BangumiCollection>> _readWebCollections(
  BangumiWebSession session, {
  required int expectedUid,
  void Function(String, int, int)? onProgress,
}) async {
  if (expectedUid <= 0) {
    throw const BangumiWebCollectionException('期望 UID 无效');
  }
  final authSnapshot = session._credentialSnapshot;
  if (authSnapshot.isEmpty) {
    throw const BangumiWebCollectionException('网页登录状态不存在');
  }

  final uidNow = await session.verifyCollectionUid();
  if (uidNow != expectedUid) {
    throw const BangumiWebCollectionException('网页登录账号与期望不符');
  }
  if (session._credentialSnapshot != authSnapshot) {
    throw const BangumiWebCollectionException('网页凭据已更改');
  }

  final account = await _resolveAccount(
    session,
    expectedUid: expectedUid,
    authSnapshot: authSnapshot,
  );
  final result = <BangumiCollection>[];
  final seenIds = <int>{};
  Map<String, int>? baselineCounts;

  for (final category in _categories) {
    final pageResult = await _readCategory(
      session,
      account: account,
      category: category,
      expectedUid: expectedUid,
      authSnapshot: authSnapshot,
      baselineCounts: baselineCounts,
      onProgress: onProgress,
    );
    baselineCounts ??= pageResult.counts;
    for (final item in pageResult.items) {
      if (!seenIds.add(item.bangumiId)) {
        throw BangumiWebCollectionException('收藏条目重复：${item.bangumiId}');
      }
      result.add(item);
    }
  }
  return result;
}

Future<String> _resolveAccount(
  BangumiWebSession session, {
  required int expectedUid,
  required String authSnapshot,
}) async {
  final fetched = await session._fetchCollectionPage(
    '/anime/list/$expectedUid/do',
    storedAuthSnapshot: authSnapshot,
  );
  final root = _checkedDocument(
    fetched.response,
    expectedUid: expectedUid,
    credentialStable: fetched.credentialStable,
  );
  final accounts = _navAccounts(root);
  if (accounts.length != 1) {
    throw const BangumiWebCollectionException('收藏列表账号标识不唯一');
  }
  final account = accounts.single;
  if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(account)) {
    throw const BangumiWebCollectionException('收藏列表账号路径无效');
  }
  final numeric = int.tryParse(account);
  if (numeric != null) {
    if (numeric != expectedUid) {
      throw const BangumiWebCollectionException('收藏列表账号与本人 UID 不符');
    }
  } else if (!_ownerMatches(root, account)) {
    throw const BangumiWebCollectionException('收藏列表资料标识不匹配');
  }
  return account;
}

Future<_CategoryResult> _readCategory(
  BangumiWebSession session, {
  required String account,
  required _Category category,
  required int expectedUid,
  required String authSnapshot,
  Map<String, int>? baselineCounts,
  required void Function(String, int, int)? onProgress,
}) async {
  final first = await _readPage(
    session,
    account: account,
    category: category,
    page: 1,
    expectedUid: expectedUid,
    authSnapshot: authSnapshot,
  );
  final counts = baselineCounts ?? first.counts;
  if (!_sameCounts(counts, first.counts)) {
    throw const BangumiWebCollectionException('五分类计数不一致');
  }
  final expectedCount = first.count;
  final collections = <BangumiCollection>[...first.items];
  onProgress?.call(
    '正在读取${category.label}收藏',
    collections.length,
    expectedCount,
  );
  var hasNext = first.hasNext;
  for (var page = 2; hasNext; page++) {
    if (collections.isEmpty || collections.length >= expectedCount) {
      throw const BangumiWebCollectionException('收藏分页与数量矛盾');
    }
    final fetched = await _readPage(
      session,
      account: account,
      category: category,
      page: page,
      expectedUid: expectedUid,
      authSnapshot: authSnapshot,
    );
    hasNext = fetched.hasNext;
    if (!_sameCounts(counts, fetched.counts)) {
      throw const BangumiWebCollectionException('五分类计数不一致');
    }
    if (fetched.items.isEmpty) {
      throw const BangumiWebCollectionException('中间页无条目');
    }
    collections.addAll(fetched.items);
    onProgress?.call(
      '正在读取${category.label}收藏',
      collections.length > expectedCount ? expectedCount : collections.length,
      expectedCount,
    );
  }

  final ids = <int>{for (final item in collections) item.bangumiId};
  if (ids.length != collections.length) {
    throw BangumiWebCollectionException('${category.label}收藏存在重复条目');
  }
  if (collections.isEmpty) {
    if (expectedCount != 0) {
      throw const BangumiWebCollectionException('收藏为空但站点计数不为零');
    }
    return _CategoryResult(counts: counts, items: const <BangumiCollection>[]);
  }
  if (expectedCount <= 0 || collections.length != expectedCount) {
    throw BangumiWebCollectionException(
      '${category.label}收藏数量不符：期望 $expectedCount，实得 ${collections.length}',
    );
  }
  return _CategoryResult(counts: counts, items: collections);
}

Future<_PageResult> _readPage(
  BangumiWebSession session, {
  required String account,
  required _Category category,
  required int page,
  required int expectedUid,
  required String authSnapshot,
}) async {
  final query = page == 1 ? <String, String>{} : {'page': '$page'};
  final fetched = await session._fetchCollectionPage(
    '/anime/list/$account/${category.slug}',
    storedAuthSnapshot: authSnapshot,
    query: query,
  );
  final root = _checkedDocument(
    fetched.response,
    expectedUid: expectedUid,
    credentialStable: fetched.credentialStable,
  );
  final accounts = _navAccounts(root);
  if (accounts.length != 1 ||
      accounts.single != account ||
      !_ownerMatches(root, account)) {
    throw const BangumiWebCollectionException('收藏页账号标识不匹配');
  }
  _verifyCurrentTab(root, category, page);
  final counts = _readNavCounts(root);
  final count = counts[category.slug];
  if (count == null) {
    throw BangumiWebCollectionException('${category.label}计数缺失');
  }
  final hasNext = _hasNextPage(root, account, category.slug, page);
  final items = _parseItems(root, category.type);
  return _PageResult(
    count: count,
    hasNext: hasNext,
    counts: counts,
    items: items,
  );
}

Set<String> _navAccounts(html_dom.Document root) {
  final accounts = <String>{};
  for (final link in root.querySelectorAll('ul.navSubTabs a')) {
    final match = RegExp(
      r'^/anime/list/([^/]+)/',
    ).firstMatch(link.attributes['href'] ?? '');
    if (match != null) accounts.add(match.group(1)!);
  }
  return accounts;
}

bool _ownerMatches(html_dom.Document root, String account) {
  final declared = <String>{};
  for (final script in root.querySelectorAll('script')) {
    for (final match in _usernamePattern.allMatches(script.text)) {
      declared.add(match.group(1)!);
    }
  }
  return declared.length == 1 && declared.single == account;
}

bool _sameCounts(Map<String, int> a, Map<String, int> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

void _verifyCurrentTab(html_dom.Document root, _Category category, int page) {
  final focused = <String>{};
  for (final link in root.querySelectorAll('ul.navSubTabs a')) {
    final classes = (link.attributes['class'] ?? '').split(RegExp(r'\s+'));
    if (!classes.contains('focus')) continue;
    final match = RegExp(
      r'^/anime/list/[^/]+/([^/?]+)',
    ).firstMatch(link.attributes['href'] ?? '');
    if (match != null) focused.add(match.group(1)!);
  }
  if (focused.length != 1 || focused.single != category.slug) {
    throw const BangumiWebCollectionException('当前收藏分类不匹配');
  }
  final inner = root.querySelector('div.page_inner');
  if (inner == null && page == 1) return;
  final current = inner?.querySelectorAll('.p_cur');
  if (current == null ||
      current.length != 1 ||
      current.single.text.trim() != '$page') {
    throw const BangumiWebCollectionException('当前页号不匹配');
  }
}

html_dom.Document _checkedDocument(
  Response<String> response, {
  required int expectedUid,
  required bool credentialStable,
}) {
  if (!credentialStable) {
    throw const BangumiWebCollectionException('读取期间网页凭据已更改');
  }
  if (response.statusCode != 200 ||
      response.data == null ||
      response.realUri.origin != BangumiWebSession._origin) {
    throw BangumiWebCollectionException('收藏页请求失败：HTTP ${response.statusCode}');
  }
  final locations = response.headers.map['location'];
  if (locations != null && locations.isNotEmpty) {
    throw const BangumiWebCollectionException('收藏页被重定向');
  }
  final root = parse(response.data!);
  if (BangumiWebSession._isLoginPage(root)) {
    throw const BangumiWebCollectionException('收藏页是登录页');
  }
  final uids = <int>[];
  for (final script in root.querySelectorAll('script')) {
    for (final match in BangumiWebSession._chobitsUidPattern.allMatches(
      script.text,
    )) {
      uids.add(int.tryParse(match.group(1)!) ?? 0);
    }
  }
  if (uids.length != 1 || uids.single != expectedUid) {
    throw const BangumiWebCollectionException('收藏页账号 UID 不匹配');
  }
  return root;
}

Map<String, int> _readNavCounts(html_dom.Document root) {
  final counts = <String, int>{};
  for (final link in root.querySelectorAll('ul.navSubTabs a')) {
    final href = link.attributes['href'] ?? '';
    final match = RegExp(r'^/anime/list/[^/]+/([^/?]+)').firstMatch(href);
    if (match == null) continue;
    final category = match.group(1)!;
    final number = RegExp(
      r'(\d+)',
    ).firstMatch(link.text.replaceAll(RegExp(r'\s+'), '').trim());
    if (number == null) {
      throw BangumiWebCollectionException('$category 计数缺失');
    }
    final value = int.tryParse(number.group(1)!);
    if (value == null || value < 0) {
      throw BangumiWebCollectionException('$category 计数无效');
    }
    if (counts.containsKey(category)) {
      throw const BangumiWebCollectionException('收藏分类重复');
    }
    counts[category] = value;
  }
  if (!_categories.every((c) => counts.containsKey(c.slug))) {
    throw const BangumiWebCollectionException('收藏分类不全');
  }
  return counts;
}

bool _hasNextPage(
  html_dom.Document root,
  String account,
  String category,
  int page,
) {
  final base = Uri.https('bgm.tv', '/anime/list/$account/$category');
  final links = <int>{};
  for (final link in root.querySelectorAll('div.page_inner a')) {
    final href = link.attributes['href'];
    if (href == null) continue;
    final uri = base.resolve(href);
    if (!uri.queryParameters.containsKey('page')) continue;
    final n = int.tryParse(uri.queryParameters['page']!);
    if (uri.origin != base.origin ||
        uri.path != base.path ||
        n == null ||
        n <= 0) {
      throw const BangumiWebCollectionException('收藏分页链接无效');
    }
    links.add(n);
  }
  if (links.any((n) => n > page) && !links.contains(page + 1)) {
    throw const BangumiWebCollectionException('缺少下一页收藏');
  }
  return links.contains(page + 1);
}

List<BangumiCollection> _parseItems(
  html_dom.Document root,
  BangumiCollectionType type,
) {
  final list = root.querySelector('ul#browserItemList');
  if (list == null) {
    throw const BangumiWebCollectionException('收藏条目容器缺失');
  }
  final items = <BangumiCollection>[];
  for (final li in list.children) {
    if (li.localName != 'li' || !li.classes.contains('item')) {
      throw const BangumiWebCollectionException('无法识别收藏列表中的条目');
    }
    final itemId = li.attributes['id'] ?? '';
    final idMatch = RegExp(r'^item_(\d+)$').firstMatch(itemId);
    final htmlId = idMatch == null ? null : int.tryParse(idMatch.group(1)!);
    final link = li.querySelector('h3 a.l');
    final subjectMatch = RegExp(
      r'^/subject/(\d+)(?:\?|$)',
    ).firstMatch(link?.attributes['href'] ?? '');
    final subjectId = subjectMatch == null
        ? null
        : int.tryParse(subjectMatch.group(1)!);
    if (htmlId == null ||
        subjectId == null ||
        htmlId <= 0 ||
        htmlId != subjectId) {
      throw const BangumiWebCollectionException('收藏条目标识缺失或不一致');
    }
    final dateNode = li.querySelector('p.collectInfo span.tip_j');
    final updatedAt = _parseSiteDate(dateNode?.text.trim() ?? '');
    if (updatedAt == null) {
      throw const BangumiWebCollectionException('收藏条目日期缺失或格式无效');
    }
    final name = link!.text.trim();
    if (name.isEmpty) {
      throw const BangumiWebCollectionException('收藏条目标题缺失');
    }
    final originalTitle = li.querySelector('small.grey')?.text.trim() ?? '';
    final cover =
        li.querySelector('img.cover') ?? li.querySelector('span.cover img');
    final image = _httpsImage(cover?.attributes['src'] ?? '');
    final images = <String, String>{
      for (final key in const ['large', 'common', 'medium', 'small', 'grid'])
        key: image,
    };
    items.add(
      BangumiCollection(
        subjectId,
        '',
        updatedAt,
        type,
        originalTitle.isEmpty ? name : originalTitle,
        originalTitle.isEmpty ? '' : name,
        '',
        0,
        0,
        images,
        const <Map<String, dynamic>>[],
      ),
    );
  }
  return items;
}

DateTime? _parseSiteDate(String value) {
  final match = RegExp(
    r'^(\d{4})-(\d{1,2})-(\d{1,2})$',
  ).firstMatch(value.trim());
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final local = DateTime.utc(year, month, day);
  if (local.year != year || local.month != month || local.day != day) {
    return null;
  }
  return local.subtract(const Duration(hours: 8));
}

String _httpsImage(String raw) {
  if (raw.startsWith('//')) return 'https:$raw';
  final uri = Uri.tryParse(raw);
  if (uri == null) return '';
  if (uri.hasScheme) {
    if (uri.scheme == 'https') return raw;
    if (uri.scheme == 'http') return uri.replace(scheme: 'https').toString();
    return '';
  }
  if (raw.startsWith('/')) return 'https://bgm.tv$raw';
  return '';
}

final RegExp _usernamePattern = RegExp(
  r"""CHOBITS_USERNAME\s*=\s*['"]([^'"]+)['"]""",
);

final List<_Category> _categories = [
  _Category('wish', '想看', BangumiCollectionType.planToWatch),
  _Category('collect', '看过', BangumiCollectionType.watched),
  _Category('do', '在看', BangumiCollectionType.watching),
  _Category('on_hold', '搁置', BangumiCollectionType.onHold),
  _Category('dropped', '抛弃', BangumiCollectionType.abandoned),
];

class _Category {
  const _Category(this.slug, this.label, this.type);

  final String slug;
  final String label;
  final BangumiCollectionType type;
}

class _CategoryResult {
  const _CategoryResult({required this.counts, required this.items});

  final Map<String, int> counts;
  final List<BangumiCollection> items;
}

class _PageResult {
  const _PageResult({
    required this.count,
    required this.hasNext,
    required this.counts,
    required this.items,
  });

  final int count;
  final bool hasNext;
  final Map<String, int> counts;
  final List<BangumiCollection> items;
}
