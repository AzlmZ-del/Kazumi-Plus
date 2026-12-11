import 'dart:convert';

import 'package:kazumi/modules/bangumi/bangumi_interest.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/comments/comment_item.dart';
import 'package:kazumi/modules/bangumi/bangumi_tag.dart';
import 'package:kazumi/modules/bangumi/site_schedule.dart';
import 'package:kazumi/utils/anime_season.dart';

class TimelineSnapshot {
  TimelineSnapshot({
    required this.season,
    required this.source,
    required this.preparedAt,
    required List<List<BangumiItem>> calendar,
    Map<int, Map<String, String>> labels = const {},
    Map<int, String> fallbackLabels = const {},
    Map<int, Map<String, SiteSchedule>> week = const {},
    Set<int> unavailableLabels = const {},
    this.platformsAvailable = true,
  }) : _calendar = _copyCalendar(calendar),
       labels = Map.unmodifiable(
         labels.map(
           (id, values) =>
               MapEntry(id, Map<String, String>.unmodifiable(values)),
         ),
       ),
       fallbackLabels = Map.unmodifiable(fallbackLabels),
       week = Map.unmodifiable(
         week.map(
           (id, values) => MapEntry(
             id,
             Map<String, SiteSchedule>.unmodifiable(
               values.map(
                 (day, value) => MapEntry(
                   day,
                   SiteSchedule(
                     airTime: value.airTime,
                     platforms: List.unmodifiable(
                       value.platforms.map(
                         (platform) => SchedulePlatform(
                           name: platform.name,
                           time: platform.time,
                           url: platform.url,
                           regions: List.unmodifiable(platform.regions),
                         ),
                       ),
                     ),
                   ),
                 ),
               ),
             ),
           ),
         ),
       ),
       unavailableLabels = Set.unmodifiable(unavailableLabels);

  final DateTime season;
  final String source;
  final DateTime preparedAt;
  final List<List<BangumiItem>> _calendar;
  List<List<BangumiItem>> get calendar => _copyCalendar(_calendar);
  final Map<int, Map<String, String>> labels;
  final Map<int, String> fallbackLabels;
  final Map<int, Map<String, SiteSchedule>> week;
  final Set<int> unavailableLabels;
  final bool platformsAvailable;

  static List<List<BangumiItem>> _copyCalendar(
    List<List<BangumiItem>> calendar,
  ) => List.unmodifiable(
    calendar.map(
      (day) => List<BangumiItem>.unmodifiable(
        day.map((item) {
          final interest = item.interest;
          return BangumiItem(
            id: item.id,
            type: item.type,
            name: item.name,
            nameCn: item.nameCn,
            summary: item.summary,
            airDate: item.airDate,
            airWeekday: item.airWeekday,
            rank: item.rank,
            images: Map<String, String>.from(item.images),
            tags: List<BangumiTag>.from(item.tags),
            alias: List<String>.from(item.alias),
            ratingScore: item.ratingScore,
            votes: item.votes,
            votesCount: List<int>.from(item.votesCount),
            info: item.info,
            metaTags: List<String>.from(item.metaTags),
            nsfw: item.nsfw,
            interest: interest == null
                ? null
                : BangumiInterest(
                    id: interest.id,
                    rate: interest.rate,
                    type: interest.type,
                    comment: interest.comment,
                    tags: List<String>.from(interest.tags),
                    epStatus: interest.epStatus,
                    volStatus: interest.volStatus,
                    updatedAt: interest.updatedAt,
                    user: interest.user,
                  ),
          );
        }),
      ),
    ),
  );

  bool get complete => platformsAvailable && unavailableLabels.isEmpty;

  bool isToday(DateTime now) =>
      preparedAt.year == now.year &&
      preparedAt.month == now.month &&
      preparedAt.day == now.day &&
      preparedAt.timeZoneOffset == now.timeZoneOffset;

  bool isFresh(DateTime now) =>
      complete &&
      !preparedAt.isAfter(now) &&
      (!isSameSeason(season, now) || isToday(now));

  String encode() => jsonEncode({
    'version': 1,
    'season': season.toIso8601String(),
    'source': source,
    'at': preparedAt.millisecondsSinceEpoch,
    'offset': preparedAt.timeZoneOffset.inMinutes,
    'calendar': [
      for (final day in _calendar)
        [
          for (final item in day)
            {
              'id': item.id,
              'type': item.type,
              'name': item.name,
              'nameCn': item.nameCn,
              'summary': item.summary,
              'airDate': item.airDate,
              'airWeekday': item.airWeekday,
              'rank': item.rank,
              'images': item.images,
              'tags': item.tags.map((tag) => tag.toJson()).toList(),
              'alias': item.alias,
              'ratingScore': item.ratingScore,
              'votes': item.votes,
              'votesCount': item.votesCount,
              'info': item.info,
              'metaTags': item.metaTags,
              'nsfw': item.nsfw,
              'interest': item.interest == null
                  ? null
                  : {
                      'id': item.interest!.id,
                      'rate': item.interest!.rate,
                      'type': item.interest!.type,
                      'comment': item.interest!.comment,
                      'tags': item.interest!.tags,
                      'epStatus': item.interest!.epStatus,
                      'volStatus': item.interest!.volStatus,
                      'updatedAt': item.interest!.updatedAt,
                      'user': item.interest!.user?.toJson(),
                    },
            },
        ],
    ],
    'labels': {for (final entry in labels.entries) '${entry.key}': entry.value},
    'fallback': {
      for (final entry in fallbackLabels.entries) '${entry.key}': entry.value,
    },
    'week': {
      for (final entry in week.entries)
        '${entry.key}': {
          for (final day in entry.value.entries)
            day.key: {
              'at': day.value.airTime?.millisecondsSinceEpoch,
              'platforms': [
                for (final platform in day.value.platforms)
                  {
                    'name': platform.name,
                    'time': platform.time,
                    'url': platform.url,
                    'regions': platform.regions,
                  },
              ],
            },
        },
    },
    'complete': complete,
  });

  static User _decodeUser(Map<String, dynamic> data) {
    final avatar = data['avatar'] as Map<String, dynamic>;
    return User(
      id: data['id'] as int,
      username: data['username'] as String,
      nickname: data['nickname'] as String,
      avatar: UserAvatar(
        small: avatar['small'] as String,
        medium: avatar['medium'] as String,
        large: avatar['large'] as String,
      ),
      sign: data['sign'] as String,
      joinedAt: data['joinedAt'] as int,
    );
  }

  static int _decodeId(String key) {
    final id = int.parse(key);
    if (id <= 0 || id.toString() != key) {
      throw const FormatException('Invalid calendar ID');
    }
    return id;
  }

  static String _decodeDay(String key) {
    final day = DateTime.parse(key);
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(key) ||
        day.year < 1 ||
        day.toIso8601String().split('T').first != key) {
      throw const FormatException('Invalid calendar day');
    }
    return key;
  }

  static TimelineSnapshot? decode(String raw) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['version'] is! int ||
          data['version'] != 1 ||
          data['complete'] != true) {
        return null;
      }
      final source = data['source'] as String;
      if (!RegExp(r'^[A-Za-z0-9_-]+(?::[A-Za-z0-9_-]+)*$').hasMatch(source)) {
        return null;
      }
      final season = DateTime.parse(data['season'] as String);
      if (season.isUtc ||
          season.year < 1 ||
          season.year > 9999 ||
          season != DateTime(season.year, ((season.month - 1) ~/ 3) * 3 + 1) ||
          season.toIso8601String() != data['season']) {
        return null;
      }
      final timestamp = data['at'] as int;
      final at = DateTime.fromMillisecondsSinceEpoch(timestamp);
      if (timestamp < 0 ||
          at.year > 9999 ||
          data['offset'] is! int ||
          data['offset'] != at.timeZoneOffset.inMinutes) {
        return null;
      }
      final days = data['calendar'] as List;
      if (days.length != 7) return null;
      final calendar = days
          .map(
            (day) => (day as List).map((value) {
              final item = value as Map<String, dynamic>;
              final id = item['id'] as int;
              final weekday = item['airWeekday'] as int;
              final score = (item['ratingScore'] as num).toDouble();
              if (id <= 0 || weekday < 0 || weekday > 7 || !score.isFinite) {
                throw const FormatException('Invalid calendar item');
              }
              final interest = item['interest'] as Map<String, dynamic>?;
              return BangumiItem(
                id: id,
                type: item['type'] as int,
                name: item['name'] as String,
                nameCn: item['nameCn'] as String,
                summary: item['summary'] as String,
                airDate: item['airDate'] as String,
                airWeekday: weekday,
                rank: item['rank'] as int,
                images: Map<String, String>.from(item['images'] as Map),
                tags: (item['tags'] as List)
                    .map(
                      (tag) => BangumiTag(
                        name: tag['name'] as String,
                        count: tag['count'] as int,
                        totalCount: tag['total_cont'] as int,
                      ),
                    )
                    .toList(),
                alias: List<String>.from(item['alias'] as List),
                ratingScore: score,
                votes: item['votes'] as int,
                votesCount: List<int>.from(item['votesCount'] as List),
                info: item['info'] as String,
                metaTags: List<String>.from(item['metaTags'] as List),
                nsfw: item['nsfw'] as bool,
                interest: interest == null
                    ? null
                    : BangumiInterest(
                        id: interest['id'] as int,
                        rate: interest['rate'] as int,
                        type: interest['type'] as int,
                        comment: interest['comment'] as String,
                        tags: List<String>.from(interest['tags'] as List),
                        epStatus: interest['epStatus'] as int,
                        volStatus: interest['volStatus'] as int,
                        updatedAt: interest['updatedAt'] as int,
                        user: interest['user'] == null
                            ? null
                            : _decodeUser(
                                interest['user'] as Map<String, dynamic>,
                              ),
                      ),
              );
            }).toList(),
          )
          .toList();
      return TimelineSnapshot(
        season: season,
        source: source,
        preparedAt: at,
        calendar: calendar,
        labels: (data['labels'] as Map).map(
          (id, value) => MapEntry(
            _decodeId(id as String),
            (value as Map).map(
              (day, label) =>
                  MapEntry(_decodeDay(day as String), label as String),
            ),
          ),
        ),
        fallbackLabels: (data['fallback'] as Map).map(
          (id, value) => MapEntry(_decodeId(id as String), value as String),
        ),
        week: (data['week'] as Map).map(
          (id, value) => MapEntry(
            _decodeId(id as String),
            (value as Map).map(
              (day, schedule) => MapEntry(
                _decodeDay(day as String),
                SiteSchedule(
                  airTime: schedule['at'] == null
                      ? null
                      : DateTime.fromMillisecondsSinceEpoch(
                          schedule['at'] as int,
                        ),
                  platforms: (schedule['platforms'] as List)
                      .map(
                        (platform) => SchedulePlatform(
                          name: platform['name'] as String,
                          time: platform['time'] as String,
                          url: platform['url'] as String?,
                          regions: List<String>.from(
                            platform['regions'] as List,
                          ),
                        ),
                      )
                      .toList(),
                ),
              ),
            ),
          ),
        ),
      );
    } catch (_) {
      return null;
    }
  }
}
