import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/bangumi/bangumi_interest.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/bangumi_tag.dart';
import 'package:kazumi/modules/bangumi/site_schedule.dart';
import 'package:kazumi/modules/bangumi/timeline_snapshot.dart';
import 'package:kazumi/modules/comments/comment_item.dart';

final _preparedAt = DateTime(2026, 12, 11, 12);

BangumiItem _item() => BangumiItem(
  id: 42,
  type: 2,
  name: 'Original title',
  nameCn: '番剧标题',
  summary: '简介',
  airDate: '2026-10-02',
  airWeekday: 5,
  rank: 33,
  images: {'large': 'cover'},
  tags: [BangumiTag(name: '科幻', count: 2, totalCount: 3)],
  alias: ['别名'],
  ratingScore: 8.6,
  votes: 100,
  votesCount: List.generate(10, (i) => i),
  info: 'TV',
  metaTags: ['原创', '日本'],
  nsfw: true,
  interest: BangumiInterest(
    id: 9,
    rate: 8,
    type: 3,
    comment: '评价',
    tags: ['收藏标签'],
    epStatus: 5,
    volStatus: 1,
    updatedAt: 1000,
    user: User(
      id: 7,
      username: 'name',
      nickname: '昵称',
      avatar: UserAvatar(small: 's', medium: 'm', large: 'l'),
      sign: '签名',
      joinedAt: 99,
    ),
  ),
);

List<List<BangumiItem>> _calendar([BangumiItem? item]) =>
    List.generate(7, (day) => day == 4 ? [item ?? _item()] : []);

TimelineSnapshot _snapshot({
  List<List<BangumiItem>>? calendar,
  Map<int, Map<String, String>>? labels,
  Map<int, String>? fallbackLabels,
  Map<int, Map<String, SiteSchedule>>? week,
  Set<int> unavailableLabels = const {},
  bool platformsAvailable = true,
}) => TimelineSnapshot(
  season: DateTime(2026, 10),
  source: 'direct:ghProxy:${_preparedAt.timeZoneOffset.inMinutes}',
  preparedAt: _preparedAt,
  calendar: calendar ?? _calendar(),
  labels:
      labels ??
      {
        42: {'2026-12-11': '第 5 话'},
      },
  fallbackLabels: fallbackLabels ?? {42: '第 5 话 · 兜底'},
  week:
      week ??
      {
        42: {
          '2026-12-11': SiteSchedule(
            airTime: DateTime(2026, 12, 11, 21, 30),
            platforms: [
              SchedulePlatform(
                name: '平台',
                time: '21:30',
                url: 'platform',
                regions: ['CN', 'JP'],
              ),
            ],
          ),
        },
      },
  unavailableLabels: unavailableLabels,
  platformsAvailable: platformsAvailable,
);

void _mutate(BangumiItem item) {
  item.id = 99;
  item.type = 1;
  item.name = 'changed';
  item.nameCn = '改名';
  item.summary = '';
  item.airDate = '';
  item.airWeekday = 1;
  item.rank = 0;
  item.images['large'] = 'other';
  item.tags.clear();
  item.alias.add('new');
  item.ratingScore = 0;
  item.votes = 0;
  item.votesCount[0] = 999;
  item.info = '';
  item.metaTags.clear();
  item.interest!.tags.add('污染');
  item.interest = null;
}

Map<String, dynamic> _encoded() =>
    jsonDecode(_snapshot().encode()) as Map<String, dynamic>;

void main() {
  test(
    'calendar isolates every mutable field from the input and each consumer',
    () {
      final input = _calendar();
      final snapshot = _snapshot(calendar: input);
      final encoded = snapshot.encode();
      _mutate(input[4].single);
      input[4].clear();
      input.clear();
      expect(snapshot.encode(), encoded);
      final first = snapshot.calendar;
      final second = snapshot.calendar;
      expect(first[4].single, isNot(same(second[4].single)));
      expect(first[4].single.interest, isNot(same(second[4].single.interest)));
      _mutate(first[4].single);
      expect(snapshot.encode(), encoded);
      expect(second[4].single.id, 42);
      expect(second[4].single.interest!.tags, ['收藏标签']);
      expect(() => first.clear(), throwsUnsupportedError);
      expect(() => second[4].clear(), throwsUnsupportedError);
    },
  );

  test(
    'labels and platform regions detach input and reject output mutations',
    () {
      final regions = ['CN'];
      final platforms = [
        SchedulePlatform(name: '平台', time: '', regions: regions),
      ];
      final week = {
        42: {'2026-12-11': SiteSchedule(platforms: platforms)},
      };
      final labels = {
        42: {'2026-12-11': '第 1 话'},
      };
      final fallback = {42: '兜底'};
      final unavailable = <int>{};
      final snapshot = _snapshot(
        week: week,
        labels: labels,
        fallbackLabels: fallback,
        unavailableLabels: unavailable,
      );
      final encoded = snapshot.encode();
      regions.add('JP');
      platforms.clear();
      week[42]!.clear();
      week.clear();
      labels[42]!['2026-12-11'] = '更改';
      labels.clear();
      fallback.clear();
      unavailable.add(42);
      expect(snapshot.encode(), encoded);
      expect(snapshot.complete, isTrue);
      final schedule = snapshot.week[42]!['2026-12-11']!;
      expect(schedule.airTime, isNull);
      expect(schedule.platforms.single.regions, ['CN']);
      expect(
        () => schedule.platforms.single.regions.add('US'),
        throwsUnsupportedError,
      );
      expect(() => schedule.platforms.clear(), throwsUnsupportedError);
      expect(() => snapshot.week[42]!.clear(), throwsUnsupportedError);
      expect(() => snapshot.week.clear(), throwsUnsupportedError);
      expect(() => snapshot.labels[42]!.clear(), throwsUnsupportedError);
      expect(() => snapshot.labels.clear(), throwsUnsupportedError);
      expect(() => snapshot.fallbackLabels.clear(), throwsUnsupportedError);
      expect(() => snapshot.unavailableLabels.add(42), throwsUnsupportedError);
    },
  );

  test(
    'round trip retains all display, navigation, interest and user fields',
    () {
      final snapshot = _snapshot();
      final decoded = TimelineSnapshot.decode(snapshot.encode());
      expect(decoded, isNotNull);
      expect(jsonDecode(decoded!.encode()), jsonDecode(snapshot.encode()));
      final item = decoded.calendar[4].single;
      expect(item.isAdultContent, isTrue);
      expect(item.metaTags, ['原创', '日本']);
      expect(item.tags.single.totalCount, 3);
      expect(item.interest!.user!.toJson(), _item().interest!.user!.toJson());
      final encoded = decoded.encode();
      _mutate(item);
      expect(decoded.encode(), encoded);
      expect(decoded.preparedAt, _preparedAt);
      expect(
        decoded.week[42]!['2026-12-11']!.airTime,
        DateTime(2026, 12, 11, 21, 30),
      );
    },
  );

  test(
    'null interest, null user and unavailable broadcast details round trip',
    () {
      final item = _item()..interest = null;
      final snapshot = _snapshot(
        calendar: _calendar(item),
        week: {
          42: {
            '2026-12-11': const SiteSchedule(
              platforms: [SchedulePlatform(name: '平台', time: '')],
            ),
          },
        },
      );
      final decoded = TimelineSnapshot.decode(snapshot.encode())!;
      expect(decoded.calendar[4].single.interest, isNull);
      final schedule = decoded.week[42]!['2026-12-11']!;
      expect(schedule.airTime, isNull);
      expect(schedule.platforms.single.url, isNull);
      expect(schedule.platforms.single.regions, isEmpty);
      final data = _encoded();
      data['calendar'][4][0]['interest']['user'] = null;
      expect(
        TimelineSnapshot.decode(
          jsonEncode(data),
        )!.calendar[4].single.interest!.user,
        isNull,
      );
    },
  );

  test('unknown air weekday remains valid when no date is available', () {
    final item = _item()
      ..airDate = ''
      ..airWeekday = 0;
    final decoded = TimelineSnapshot.decode(
      _snapshot(calendar: _calendar(item)).encode(),
    )!;
    expect(decoded.calendar[4].single.airWeekday, 0);
    expect(decoded.calendar[4].single.airDate, isEmpty);
  });

  test('legal empty seven-day calendar restores', () {
    final snapshot = _snapshot(
      calendar: List.generate(7, (_) => []),
      labels: {},
      fallbackLabels: {},
      week: {},
    );
    final decoded = TimelineSnapshot.decode(snapshot.encode())!;
    expect(decoded.calendar, hasLength(7));
    expect(decoded.calendar, everyElement(isEmpty));
    expect(decoded.complete, isTrue);
  });

  for (final incomplete in [
    _snapshot(platformsAvailable: false),
    _snapshot(unavailableLabels: {42}),
  ]) {
    test(
      'incomplete snapshot cannot be restored ${incomplete.platformsAvailable}',
      () {
        expect(incomplete.complete, isFalse);
        expect(TimelineSnapshot.decode(incomplete.encode()), isNull);
      },
    );
  }

  final changes = <String, void Function(Map<String, dynamic>)>{
    'version number': (data) => data['version'] = 2,
    'version type': (data) => data['version'] = 1.0,
    'incomplete flag': (data) => data['complete'] = false,
    'missing complete flag': (data) => data.remove('complete'),
    'complete flag type': (data) => data['complete'] = 'true',
    'empty source': (data) => data['source'] = '',
    'source type': (data) => data['source'] = 1,
    'source path traversal': (data) => data['source'] = '../direct',
    'source whitespace': (data) => data['source'] = 'direct ',
    'source control character': (data) => data['source'] = 'direct\n',
    'source empty segment': (data) => data['source'] = 'direct::480',
    'invalid season': (data) => data['season'] = 'invalid',
    'normalized invalid season': (data) =>
        data['season'] = '2026-09-31T00:00:00.000',
    'non-quarter month': (data) => data['season'] = '2026-11-01T00:00:00.000',
    'non-first day': (data) => data['season'] = '2026-10-02T00:00:00.000',
    'non-midnight season': (data) => data['season'] = '2026-10-01T00:00:00.001',
    'UTC season': (data) => data['season'] = '2026-10-01T00:00:00.000Z',
    'season timezone suffix': (data) =>
        data['season'] = '2026-10-01T00:00:00.000+08:00',
    'negative preparation time': (data) => data['at'] = -1,
    'timestamp type': (data) => data['at'] = '1000',
    'timestamp double': (data) => data['at'] = 1000.0,
    'timestamp overflow': (data) => data['at'] = 9000000000000000,
    'different timezone': (data) =>
        data['offset'] = _preparedAt.timeZoneOffset.inMinutes + 60,
    'offset double': (data) =>
        data['offset'] = _preparedAt.timeZoneOffset.inMinutes.toDouble(),
    'offset type': (data) => data['offset'] = '480',
    'zero days': (data) => data['calendar'] = [],
    'six days': (data) => (data['calendar'] as List).removeLast(),
    'eight days': (data) => (data['calendar'] as List).add([]),
    'non-list day': (data) => data['calendar'][0] = {},
    'invalid item after valid item': (data) =>
        (data['calendar'][4] as List).add({}),
    'non-positive item ID': (data) => data['calendar'][4][0]['id'] = 0,
    'invalid weekday': (data) => data['calendar'][4][0]['airWeekday'] = 8,
    'bad image value': (data) => data['calendar'][4][0]['images']['large'] = 5,
    'bad tag': (data) => data['calendar'][4][0]['tags'] = [{}],
    'bad interest': (data) => data['calendar'][4][0]['interest'] = {},
    'bad interest tag': (data) =>
        data['calendar'][4][0]['interest']['tags'] = [1],
    'bad user': (data) => data['calendar'][4][0]['interest']['user'] = {},
    'bad user avatar': (data) =>
        data['calendar'][4][0]['interest']['user']['avatar']['large'] = 1,
    'invalid labels ID': (data) => data['labels'] = {'-1': {}},
    'ambiguous labels ID': (data) => data['labels'] = {'042': {}},
    'invalid label date': (data) => data['labels'] = {
      '42': {'2026-02-30': '第1话'},
    },
    'bad label value': (data) => data['labels'] = {
      '42': {'2026-12-11': 1},
    },
    'invalid fallback ID': (data) => data['fallback'] = {'0': 'label'},
    'bad fallback value': (data) => data['fallback'] = {'42': false},
    'invalid week ID': (data) => data['week'] = {'+42': {}},
    'invalid schedule day': (data) => data['week']['42'] = {
      '2026-13-01': {'at': null, 'platforms': []},
    },
    'bad schedule timestamp': (data) =>
        data['week']['42']['2026-12-11']['at'] = '21:00',
    'bad platforms shape': (data) =>
        data['week']['42']['2026-12-11']['platforms'] = {},
    'bad platform regions': (data) =>
        data['week']['42']['2026-12-11']['platforms'][0]['regions'] = [1],
    'bad platform name': (data) =>
        data['week']['42']['2026-12-11']['platforms'][0]['name'] = null,
  };
  for (final change in changes.entries) {
    test('rejects corrupt cache: ${change.key}', () {
      final data = _encoded();
      change.value(data);
      expect(TimelineSnapshot.decode(jsonEncode(data)), isNull);
    });
  }

  for (final raw in ['', '{', 'null', '[]', '42', '{}']) {
    test('rejects invalid root $raw', () {
      expect(TimelineSnapshot.decode(raw), isNull);
    });
  }

  test(
    'current season refreshes daily and historical seasons do not expire',
    () {
      final snapshot = _snapshot();
      expect(snapshot.isFresh(_preparedAt), isTrue);
      expect(
        snapshot.isFresh(_preparedAt.add(const Duration(minutes: 29))),
        isTrue,
      );
      expect(
        snapshot.isFresh(_preparedAt.add(const Duration(minutes: 30))),
        isTrue,
      );
      expect(
        snapshot.isFresh(_preparedAt.subtract(const Duration(seconds: 1))),
        isFalse,
      );
      expect(
        snapshot.isFresh(_preparedAt.add(const Duration(days: 1))),
        isFalse,
      );
      expect(
        _snapshot(platformsAvailable: false).isFresh(_preparedAt),
        isFalse,
      );
      final olderSeason = TimelineSnapshot(
        season: DateTime(2026, 7),
        source: 'direct',
        preparedAt: _preparedAt,
        calendar: _calendar(),
      );
      expect(
        olderSeason.isFresh(_preparedAt.add(const Duration(days: 60))),
        isTrue,
      );
    },
  );
}
