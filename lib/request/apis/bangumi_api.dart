import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/request/clients/bangumi_client.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/bangumi_relation.dart';
import 'package:kazumi/modules/comments/comment_response.dart';
import 'package:kazumi/modules/characters/characters_response.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/modules/character/character_full_item.dart';
import 'package:kazumi/modules/staff/staff_response.dart';
import 'package:kazumi/modules/bangumi/bangumi_collection.dart';
import 'package:kazumi/modules/collect/collect_type.dart';
import 'package:kazumi/modules/collect/collect_type_mapper.dart';
import 'package:kazumi/modules/bangumi/bangumi_collection_type.dart';
import 'package:kazumi/modules/comments/comment_item.dart';
import 'package:kazumi/utils/search_parser.dart';
import 'package:kazumi/utils/async_rate_limiter.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/network/bangumi_acceleration.dart';

enum BangumiSearchAuthError {
  unauthorized('Bangumi 拒绝了搜索请求（401），请稍后重试。'),
  accessDenied('Bangumi 拒绝访问，请检查账号和 Token 权限。');

  const BangumiSearchAuthError(this.message);

  final String message;
}

class BangumiSearchPage {
  const BangumiSearchPage({
    required this.items,
    required this.rawCount,
    this.authError,
  });

  final List<BangumiItem> items;
  final int rawCount;
  final BangumiSearchAuthError? authError;
}

class BangumiApi {
  static final BangumiClient _client = BangumiClient.instance;
  static final AsyncRateLimiter _writeRateLimiter =
      AsyncRateLimiter(const Duration(milliseconds: 250));

  // Retry only transient connection failures; HTTP/certificate/cancel/parse errors won't recover on retry.
  static Future<T> _fetchWithTransientRetry<T>(Future<T> Function() fetch) async {
    try {
      return await fetch();
    } on NetworkException catch (e) {
      if (e.type != NetworkExceptionType.connectionError &&
          e.type != NetworkExceptionType.connectionTimeout &&
          e.type != NetworkExceptionType.receiveTimeout &&
          e.type != NetworkExceptionType.sendTimeout) {
        rethrow;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return await fetch();
    }
  }

  static BangumiItem _parseCalendarSubject(dynamic subject) {
    if (subject is! Map<String, dynamic> ||
        subject['id'] is! int ||
        (subject['id'] as int) <= 0) {
      throw const FormatException('Invalid Bangumi calendar subject');
    }
    return BangumiItem.fromJson(subject);
  }

  static void _validateCalendarResponse(dynamic jsonData) {
    if (jsonData is! Map ||
        List.generate(7, (i) => '${i + 1}').any((day) => jsonData[day] is! List)) {
      throw const FormatException('Bangumi calendar must contain seven day lists');
    }
  }

  static Future<List<List<BangumiItem>>> getCalendar({
    bool throwOnError = false,
    BangumiAcceleration? acceleration,
  }) async {
    final requestAcceleration = acceleration ?? BangumiAcceleration.current;
    List<List<BangumiItem>> bangumiCalendar = [];
    try {
      final jsonData = await _fetchWithTransientRetry(
        () => _client.get(
          ApiEndpoints.bangumiAPINextDomain + ApiEndpoints.bangumiCalendar,
          acceleration: requestAcceleration,
        ),
      );
      if (throwOnError) _validateCalendarResponse(jsonData);
      for (int i = 1; i <= 7; i++) {
        List<BangumiItem> bangumiList = [];
        final jsonList = jsonData['$i'];
        for (dynamic jsonItem in jsonList) {
          try {
            bangumiList.add(
              throwOnError
                  ? _parseCalendarSubject(
                      jsonItem is Map ? jsonItem['subject'] : null,
                    )
                  : BangumiItem.fromJson(jsonItem['subject']),
            );
          } catch (_) {
            if (throwOnError) rethrow;
          }
        }
        bangumiCalendar.add(bangumiList);
      }
    } catch (e) {
      KazumiLogger().e('Resolve calendar failed', error: e);
      if (throwOnError) rethrow;
    }
    return bangumiCalendar;
  }

  // Official fallback for season switching. Mirror mode uses the cached
  // /kazumi/v1/calendar/season endpoint instead of Bangumi search.
  static Future<List<List<BangumiItem>>> getCalendarBySearch(
    List<String> dateRange,
    int limit,
    int offset, {
    bool throwOnError = false,
    BangumiAcceleration? acceleration,
  }) async {
    final requestAcceleration = acceleration ?? BangumiAcceleration.current;
    List<BangumiItem> bangumiList = [];
    List<List<BangumiItem>> bangumiCalendar = [];
    var params = <String, dynamic>{
      "keyword": "",
      "sort": "rank",
      "filter": {
        "type": [2],
        "tag": ["日本"],
        "air_date": [">=${dateRange[0]}", "<${dateRange[1]}"],
        "rank": [">0", "<=99999"],
        "nsfw": true
      }
    };
    try {
      final url = ApiEndpoints.formatUrl(
          ApiEndpoints.bangumiAPIDomain + ApiEndpoints.bangumiRankSearch,
          [limit, offset]);
      final jsonData = await _fetchWithTransientRetry(
        () => _client.post(
          url,
          data: params,
          acceleration: requestAcceleration,
        ),
      );
      if (throwOnError && (jsonData is! Map || jsonData['data'] is! List)) {
        throw const FormatException(
          'Bangumi calendar search must contain a data list',
        );
      }
      final jsonList = jsonData['data'];
      for (dynamic jsonItem in jsonList) {
        if (throwOnError) {
          bangumiList.add(_parseCalendarSubject(jsonItem));
        } else if (jsonItem is Map<String, dynamic>) {
          bangumiList.add(BangumiItem.fromJson(jsonItem));
        }
      }
    } catch (e) {
      KazumiLogger().e('Resolve bangumi list failed', error: e);
      if (throwOnError) rethrow;
    }
    try {
      for (int weekday = 1; weekday <= 7; weekday++) {
        List<BangumiItem> bangumiDayList = [];
        for (BangumiItem bangumiItem in bangumiList) {
          if (bangumiItem.airWeekday == weekday) {
            bangumiDayList.add(bangumiItem);
          }
        }
        bangumiCalendar.add(bangumiDayList);
      }
    } catch (e) {
      KazumiLogger()
          .e('Network: fetch bangumi item to calendar failed', error: e);
      if (throwOnError) rethrow;
    }
    return bangumiCalendar;
  }

  static String buildBangumiMirrorSeasonCalendarPath(List<String> dateRange) {
    return Uri(
      path: ApiEndpoints.bangumiMirrorSeasonCalendar,
      queryParameters: {
        'start': dateRange[0],
        'end': dateRange[1],
      },
    ).toString();
  }

  static Future<List<List<BangumiItem>>> getBangumiMirrorSeasonCalendar(
    List<String> dateRange, {
    bool throwOnError = false,
    BangumiAcceleration? acceleration,
  }) async {
    final requestAcceleration = acceleration ?? BangumiAcceleration.current;
    List<List<BangumiItem>> bangumiCalendar = [];
    try {
      final jsonData = await _fetchWithTransientRetry(
        () => _client.get(
          ApiEndpoints.bangumiMirrorDomain +
              buildBangumiMirrorSeasonCalendarPath(dateRange),
          acceleration: requestAcceleration,
        ),
      );
      if (throwOnError) _validateCalendarResponse(jsonData);
      for (int i = 1; i <= 7; i++) {
        List<BangumiItem> bangumiList = [];
        final jsonList = jsonData['$i'] ?? [];
        for (dynamic jsonItem in jsonList) {
          try {
            final subject =
                jsonItem is Map<String, dynamic> ? jsonItem['subject'] : null;
            if (throwOnError) {
              bangumiList.add(_parseCalendarSubject(subject));
            } else if (subject is Map<String, dynamic>) {
              bangumiList.add(BangumiItem.fromJson(subject));
            }
          } catch (_) {
            if (throwOnError) rethrow;
          }
        }
        bangumiCalendar.add(bangumiList);
      }
    } catch (e) {
      KazumiLogger().e('Network: resolve bangumi mirror season calendar failed',
          error: e);
      if (throwOnError) rethrow;
    }
    return bangumiCalendar;
  }

  static Future<({List<BangumiItem> items, bool failed})> getBangumiList(
      {int rank = 2, String tag = ''}) async {
    List<BangumiItem> bangumiList = [];
    late Map<String, dynamic> params;
    if (tag == '') {
      params = <String, dynamic>{
        'keyword': '',
        'sort': 'rank',
        "filter": {
          "type": [2],
          "tag": ["日本"],
          "rank": [">$rank", "<=1050"],
          "nsfw": false
        },
      };
    } else {
      params = <String, dynamic>{
        'keyword': '',
        'sort': 'rank',
        "filter": {
          "type": [2],
          "tag": [tag],
          "rank": [">$rank", "<=99999"],
          "nsfw": false
        },
      };
    }
    try {
      final jsonData = await _client.post(
        ApiEndpoints.formatUrl(
            ApiEndpoints.bangumiAPIDomain + ApiEndpoints.bangumiRankSearch,
            [100, 0]),
        data: params,
      );
      final jsonList = jsonData['data'];
      for (dynamic jsonItem in jsonList) {
        if (jsonItem is Map<String, dynamic>) {
          bangumiList.add(BangumiItem.fromJson(jsonItem));
        }
      }
    } catch (e) {
      KazumiLogger().e('Network: resolve bangumi list failed', error: e);
      return (items: bangumiList, failed: true);
    }
    return (items: bangumiList, failed: false);
  }

  static Future<({List<BangumiItem> items, bool failed})> getBangumiTrendsList(
      {int type = 2, int limit = 24, int offset = 0}) async {
    List<BangumiItem> bangumiList = [];
    var params = <String, dynamic>{
      'type': type,
      'limit': limit,
      'offset': offset,
    };
    Future<List<BangumiItem>> fetch() async {
      final jsonData = await _client.get(
        ApiEndpoints.bangumiAPINextDomain + ApiEndpoints.bangumiTrendsNext,
        queryParameters: params,
      );
      final jsonList = jsonData['data'];
      final result = <BangumiItem>[];
      for (dynamic jsonItem in jsonList) {
        if (jsonItem is Map<String, dynamic>) {
          result.add(BangumiItem.fromJson(jsonItem['subject']));
        }
      }
      return result;
    }
    try {
      bangumiList =
          offset == 0 ? await _fetchWithTransientRetry(fetch) : await fetch();
    } catch (e) {
      KazumiLogger().e('Network: resolve bangumi trends list failed', error: e);
      return (items: bangumiList, failed: true);
    }
    return (items: bangumiList, failed: false);
  }

  static String buildBangumiMirrorPopularPath({
    String tag = '',
    int limit = 24,
    int offset = 0,
  }) {
    return Uri(
      path: ApiEndpoints.bangumiMirrorPopularSubjects,
      queryParameters: {
        if (tag.isNotEmpty) 'tag': tag,
        'limit': limit.toString(),
        'offset': offset.toString(),
      },
    ).toString();
  }

  static Future<({List<BangumiItem> items, bool failed})>
      getBangumiMirrorPopularSubjects({
    String tag = '',
    int limit = 24,
    int offset = 0,
  }) async {
    List<BangumiItem> bangumiList = [];
    Future<List<BangumiItem>> fetch() async {
      final jsonData = await _client.get(
        ApiEndpoints.bangumiMirrorDomain +
            buildBangumiMirrorPopularPath(
              tag: tag,
              limit: limit,
              offset: offset,
            ),
      );
      final jsonList = jsonData is List ? jsonData : jsonData['data'];
      final result = <BangumiItem>[];
      for (dynamic jsonItem in jsonList) {
        if (jsonItem is Map<String, dynamic>) {
          result.add(BangumiItem.fromJson(jsonItem));
        }
      }
      return result;
    }
    try {
      bangumiList =
          offset == 0 ? await _fetchWithTransientRetry(fetch) : await fetch();
    } catch (e) {
      KazumiLogger()
          .e('Network: resolve bangumi mirror popular list failed', error: e);
      return (items: bangumiList, failed: true);
    }
    return (items: bangumiList, failed: false);
  }

  static List<String> _buildNumberFilter<T extends num>(T? min, T? max) {
    return [
      if (min != null) '>=$min',
      if (max != null) '<=$max',
    ];
  }

  static Map<String, dynamic> buildBangumiSearchParams(
    String keyword, {
    List<String> tags = const [],
    String sort = 'heat',
    SearchDateRange? dateRange,
    SearchIntRange? rankRange,
    SearchDoubleRange? scoreRange,
    List<int> weekdays = const [],
    bool nsfw = false,
  }) {
    final rankFilter = rankRange?.isValid == true
        ? _buildNumberFilter<int>(rankRange!.min, rankRange.max)
        : (sort == 'rank')
            ? [">0", "<=99999"]
            : [">=0", "<=99999"];

    final filter = <String, dynamic>{
      "type": [2],
      "tag": tags,
      "rank": rankFilter,
      "nsfw": nsfw
    };

    if (dateRange?.isValid == true) {
      filter["air_date"] = [">=${dateRange!.start}", "<${dateRange.end}"];
    }
    if (scoreRange?.isValid == true) {
      filter["rating"] =
          _buildNumberFilter<double>(scoreRange!.min, scoreRange.max);
    }
    if (weekdays.isNotEmpty) {
      filter["air_weekday"] = weekdays.toSet().toList()..sort();
    }

    return <String, dynamic>{
      'keyword': keyword,
      'sort': sort,
      "filter": filter,
    };
  }

  static Future<BangumiSearchPage?> bangumiSearch(String keyword,
      {List<String> tags = const [],
      int limit = 20,
      int offset = 0,
      String sort = 'heat',
      SearchDateRange? dateRange,
      SearchIntRange? rankRange,
      SearchDoubleRange? scoreRange,
      List<int> weekdays = const []}) async {
    List<BangumiItem> bangumiList = [];
    final showR18 = GStorage.getSetting(SettingsKeys.bangumiShowR18);
    final isMirror = BangumiAcceleration.current == BangumiAcceleration.mirror;

    final params = buildBangumiSearchParams(
      keyword,
      tags: tags,
      sort: sort,
      dateRange: dateRange,
      rankRange: rankRange,
      scoreRange: scoreRange,
      weekdays: weekdays,
      nsfw: showR18,
    );

    try {
      final url = ApiEndpoints.formatUrl(
          ApiEndpoints.bangumiAPIDomain + ApiEndpoints.bangumiRankSearch,
          [limit, offset]);
      final jsonData = await _client.post(
        url,
        data: params,
        optionalAuth: true,
        retryAnonymouslyOnUnauthorized: true,
      );
      final jsonList = jsonData['data'];
      final showUntranslated =
          GStorage.getSetting(SettingsKeys.bangumiShowUntranslated);
      for (dynamic jsonItem in jsonList) {
        if (jsonItem is Map<String, dynamic>) {
          try {
            BangumiItem bangumiItem = BangumiItem.fromJson(jsonItem);
            if (showUntranslated || bangumiItem.nameCn != '') {
              bangumiList.add(bangumiItem);
            }
          } catch (e) {
            KazumiLogger()
                .e('Network: resolve search results failed', error: e);
          }
        }
      }
      return BangumiSearchPage(
        items: bangumiList,
        rawCount: jsonList.length,
      );
    } on NetworkException catch (e) {
      final authError = switch (isMirror ? null : e.statusCode) {
        401 => BangumiSearchAuthError.unauthorized,
        403 => BangumiSearchAuthError.accessDenied,
        _ => null,
      };
      if (authError != null) {
        return BangumiSearchPage(
          items: const [],
          rawCount: 0,
          authError: authError,
        );
      }
      KazumiLogger().e('Network: search failed', error: e);
      return null;
    } catch (e) {
      KazumiLogger().e('Network: unknown search problem', error: e);
      return null;
    }
  }

  // Mirror authentication uses an app signature, so retrying without a user token cannot help.
  static Future<dynamic> _requestWithAuthFallback(
    Future<dynamic> Function(bool anonymous) request, {
    BangumiAcceleration? acceleration,
  }) async {
    if ((acceleration ?? BangumiAcceleration.current) ==
        BangumiAcceleration.mirror) {
      return request(true);
    }
    try {
      return await request(false);
    } on NetworkException catch (e) {
      if (e.statusCode != 401) rethrow;
      KazumiLogger().w('Network: auth rejected, retrying anonymously');
      return request(true);
    }
  }

  static Future<BangumiItem?> getBangumiInfoByID(int id,
      {bool personal = false}) async {
    try {
      if (personal &&
          GStorage.getSetting<String>(SettingsKeys.bangumiAccessToken)
              .trim()
              .isEmpty) {
        throw StateError('Personal review requires an access token');
      }
      final url = ApiEndpoints.formatUrl(
          ApiEndpoints.bangumiAPINextDomain +
              ApiEndpoints.bangumiInfoByIDNext,
          [id]);
      final jsonData = personal
          ? await _client.get(url, requiresAuth: true)
          : await _requestWithAuthFallback(
              (anonymous) => _client.get(
                url,
                anonymous: anonymous,
                // R18 item details require auth on the first attempt.
                requiresAuth: !anonymous,
              ),
            );
      return BangumiItem.fromJson(jsonData);
    } catch (e) {
      KazumiLogger().e('Network: resolve bangumi item failed', error: e);
      return null;
    }
  }

  static Future<List<BangumiRelation>> getBangumiRelationsByID(int id) async {
    final jsonData = await _getSubjectScoped(
      ApiEndpoints.formatUrl(
        ApiEndpoints.bangumiAPIDomain + ApiEndpoints.bangumiRelationsByID,
        [id],
      ),
    );
    if (jsonData is! List) {
      throw const FormatException('Bangumi relations response must be a list');
    }

    final relations = <BangumiRelation>[];
    for (final jsonItem in jsonData) {
      try {
        if (jsonItem is! Map) {
          throw const FormatException('Bangumi relation must be an object');
        }
        relations.add(
          BangumiRelation.fromJson(Map<String, dynamic>.from(jsonItem)),
        );
      } catch (e, stackTrace) {
        KazumiLogger().w(
          'BangumiApi: skipped malformed relation item',
          error: e,
          stackTrace: stackTrace,
        );
      }
    }
    return relations;
  }

  static Future<EpisodeInfo> getBangumiEpisodeByID(int id, int episode) async {
    EpisodeInfo episodeInfo = EpisodeInfo.fromTemplate();
    var params = <String, dynamic>{
      'subject_id': id,
      'offset': episode - 1,
      'limit': 1
    };
    try {
      final jsonData = await _client.get(
        ApiEndpoints.bangumiAPIDomain + ApiEndpoints.bangumiEpisodeByID,
        queryParameters: params,
      );
      episodeInfo = EpisodeInfo.fromJson(jsonData['data'][0]);
    } catch (e) {
      KazumiLogger().e('Network: resolve bangumi episode failed', error: e);
    }
    return episodeInfo;
  }

  /// Fetches all episodes for a subject.
  ///
  /// Swallows errors and returns an empty list by default (the player's episode picker relies on this);
  /// set [throwOnError] to true when the detail page needs to distinguish "no episodes" from "fetch failed".
  static Future<List<EpisodeInfo>> getBangumiEpisodesByID(
    int id, {
    bool throwOnError = false,
    BangumiAcceleration? acceleration,
  }) async {
    final List<EpisodeInfo> episodeList = [];
    const int limit = 100;
    int offset = 0;
    int? total;
    try {
      do {
        final params = <String, dynamic>{
          'subject_id': id,
          'offset': offset,
          'limit': limit,
        };
        // A rejected token can retry anonymously without changing the selected route.
        final jsonData = await _requestWithAuthFallback(
          (anonymous) => _client.get(
            ApiEndpoints.bangumiAPIDomain + ApiEndpoints.bangumiEpisodeByID,
            queryParameters: params,
            anonymous: anonymous,
            requiresAuth: !anonymous,
            acceleration: acceleration,
          ),
          acceleration: acceleration,
        );
        total ??= jsonData['total'] as int?;
        final data = jsonData['data'] as List<dynamic>? ?? [];
        if (data.isEmpty) {
          break;
        }
        episodeList.addAll(data
            .whereType<Map<String, dynamic>>()
            .map((jsonItem) => EpisodeInfo.fromJson(jsonItem)));
        offset += data.length;
      } while (total == null || offset < total);
    } catch (e) {
      KazumiLogger()
          .e('Network: resolve bangumi episode list failed', error: e);
      if (throwOnError) rethrow;
    }
    return episodeList;
  }

  static Future<CommentResponse> getBangumiCommentsByID(int id,
      {int offset = 0}) async {
    final jsonData = await _getComments(
      ApiEndpoints.formatUrl(
          ApiEndpoints.bangumiAPINextDomain +
              ApiEndpoints.bangumiCommentsByIDNext,
          [id, 20, offset]),
    );
    return CommentResponse.fromJson(jsonData);
  }

  static Future<EpisodeCommentResponse> getBangumiCommentsByEpisodeID(
      int id) async {
    final jsonData = await _getComments(
      ApiEndpoints.formatUrl(
          ApiEndpoints.bangumiAPINextDomain +
              ApiEndpoints.bangumiEpisodeCommentsByIDNext,
          [id]),
    );
    return EpisodeCommentResponse.fromJson(jsonData);
  }

  static Future<CharacterCommentResponse> getCharacterCommentsByCharacterID(
      int id) async {
    final jsonData = await _getComments(
      ApiEndpoints.formatUrl(
          ApiEndpoints.bangumiAPINextDomain +
              ApiEndpoints.bangumiCharacterCommentsByIDNext,
          [id]),
    );
    return CharacterCommentResponse.fromJson(jsonData);
  }

  /// Fetches a comment page, falling back to the official host over ECH when
  /// the mirror cannot serve it.
  ///
  /// The mirror forwards `/p1/.../comments` without credentials, so subjects
  /// that require authentication (R18 among them) come back as an upstream
  /// error there. Retrying the same path on the official host with the saved
  /// token recovers them; an anonymous retry covers the rest, so a rejected
  /// token still degrades instead of failing the page.
  static Future<dynamic> _getComments(String url) async {
    if (BangumiAcceleration.current != BangumiAcceleration.mirror) {
      return _requestWithAuthFallback(
        (anonymous) => _client.get(
          url,
          anonymous: anonymous,
          requiresAuth: !anonymous,
        ),
      );
    }
    try {
      return await _client.get(url);
    } on NetworkException catch (e) {
      if (!_isRetryableOnOfficialHost(e)) rethrow;
      KazumiLogger().w(
        'Network: comments failed on the mirror '
        '(${e.statusCode ?? e.type.name}), retrying on the official host',
      );
    }
    // `_requestWithAuthFallback` short-circuits to anonymous on the mirror, so
    // the official retry has to attach the token itself: NSFW comments answer
    // 404 anonymously and only 200 to an authorized caller.
    Future<dynamic> request(bool anonymous) => _client.get(
      url,
      anonymous: anonymous,
      requiresAuth: !anonymous,
      extra: const {BangumiClient.forceOfficialEchKey: true},
    );
    try {
      return await request(false);
    } on NetworkException catch (e) {
      if (e.statusCode != 401) rethrow;
      KazumiLogger().w('Network: auth rejected, retrying anonymously');
      return request(true);
    }
  }

  /// Only failures the official host can plausibly answer differently.
  /// A cancel or a parse error would repeat on the retry as well.
  static bool _isRetryableOnOfficialHost(NetworkException e) {
    if (e.statusCode != null) return true;
    return switch (e.type) {
      NetworkExceptionType.connectionError ||
      NetworkExceptionType.connectionTimeout ||
      NetworkExceptionType.receiveTimeout ||
      NetworkExceptionType.sendTimeout ||
      NetworkExceptionType.unknown => true,
      NetworkExceptionType.badCertificate ||
      NetworkExceptionType.cancel ||
      NetworkExceptionType.parseError ||
      NetworkExceptionType.badResponse => false,
    };
  }

  /// Subject-scoped reads that R18 entries serve only to authorized callers.
  ///
  /// The official API answers them anonymously with 404 while a rejected token
  /// gets 401, so attach the saved token first and fall back to anonymous so a
  /// stale token cannot blank the page.
  static Future<dynamic> _getSubjectScoped(String url) =>
      _requestWithAuthFallback(
        (anonymous) => _client.get(
          url,
          anonymous: anonymous,
          requiresAuth: !anonymous,
        ),
      );

  static Future<StaffResponse> getBangumiStaffByID(int id) async {
    final jsonData = await _getSubjectScoped(
      ApiEndpoints.formatUrl(
          ApiEndpoints.bangumiAPIDomain + ApiEndpoints.bangumiStaffByID, [id]),
    );
    return StaffResponse.fromJson(jsonData);
  }

  static Future<CharactersResponse> getCharatersByBangumiID(int id) async {
    final jsonData = await _getSubjectScoped(
      ApiEndpoints.formatUrl(
          ApiEndpoints.bangumiAPIDomain + ApiEndpoints.bangumiCharacterByID,
          [id]),
    );
    return CharactersResponse.fromJson(jsonData);
  }

  static Future<CharacterFullItem> getCharacterByCharacterID(int id) async {
    CharacterFullItem characterFullItem = CharacterFullItem.fromTemplate();
    try {
      final jsonData = await _client.get(
        ApiEndpoints.formatUrl(
            ApiEndpoints.bangumiAPINextDomain +
                ApiEndpoints.bangumiCharacterInfoByCharacterIDNext,
            [id]),
      );
      characterFullItem = CharacterFullItem.fromJson(jsonData);
    } catch (e) {
      KazumiLogger().e('Network: resolve character info failed', error: e);
    }
    return characterFullItem;
  }

  static Future<User?> getCurrentUser({String? accessToken}) async {
    try {
      final jsonData = await _client.get(
        ApiEndpoints.formatUrl(
            ApiEndpoints.bangumiAPIDomain +
                ApiEndpoints.bangumiUsernameByToken,
            []),
        requiresAuth: true,
        accessToken: accessToken,
      );
      if (jsonData['id'] != null) {
        return User.fromJson(Map<String, dynamic>.from(jsonData));
      }
    } catch (e) {
      KazumiLogger().e('Network: get current user failed', error: e);
      rethrow;
    }
    return null;
  }

  static Future<List<BangumiCollection>> getBangumiCollectibles({
    List<BangumiCollectionType> includeBangumiTypes = const [
      BangumiCollectionType.planToWatch,
      BangumiCollectionType.watched,
      BangumiCollectionType.watching,
      BangumiCollectionType.onHold,
      BangumiCollectionType.abandoned,
    ],
    required String username,
    String? accessToken,
    int limit = 50,
    void Function(String message, int current, int total)? onProgress,
  }) async {
    final List<BangumiCollection> bangumiCollection = [];
    final seen = <int>{};
    int progressCurrent = 0;
    int progressTotal = 0;

    try {
      final rateLimiter = AsyncRateLimiter(const Duration(milliseconds: 200));
      const int concurrency = 3;

      Future<Map> fetchPageData(int offset, int pageLimit) async {
        await rateLimiter.acquire();
        final url = ApiEndpoints.formatUrl(
            ApiEndpoints.bangumiAPIDomain +
                ApiEndpoints.bangumiGetAllCollections,
            [username, pageLimit, offset]);
        final jsonData = await _client.get(
          url,
          requiresAuth: true,
          accessToken: accessToken,
        );
        if (jsonData is! Map || jsonData['data'] is! List) {
          KazumiLogger().e(
            'BangumiApi: invalid collection response format at offset=$offset',
          );
          throw const FormatException(
              'BangumiApi: Invalid collection response format');
        }
        return jsonData;
      }

      List<BangumiCollection> parsePageItems(List<dynamic> jsonList) {
        final List<BangumiCollection> items = [];
        for (dynamic jsonItem in jsonList) {
          if (jsonItem is! Map) throw const FormatException('无效的收藏条目');
          final collection = BangumiCollection.fromJson(jsonItem);
          if (!seen.add(collection.bangumiId) || collection.type == BangumiCollectionType.unknown) {
            throw const FormatException('收藏列表重复或状态不明');
          }
          if (includeBangumiTypes.contains(collection.type)) items.add(collection);
        }
        return items;
      }

      final firstPageJson = await fetchPageData(0, limit);
      final int? rawTotal = firstPageJson['total'] as int?;
      final serverLimit = (firstPageJson['limit'] as int?) ?? limit;
      final effectiveLimit = (serverLimit > 0) ? serverLimit : limit;
      final List<dynamic> firstPageList =
          firstPageJson['data'] as List<dynamic>;

      if (rawTotal == null) {
        KazumiLogger().e(
          'BangumiApi: missing or invalid total in collection response',
        );
        throw const FormatException(
            'BangumiApi: missing total in collection response');
      }
      final int total = rawTotal;

      final firstPageReceivedCount = firstPageList.length;
      final firstPageItems = parsePageItems(firstPageList);
      bangumiCollection.addAll(firstPageItems);
      progressCurrent += firstPageList.length;

      if (total < 0 || firstPageReceivedCount != total.clamp(0, effectiveLimit)) {
        KazumiLogger().e(
          'BangumiApi: inconsistent first collection page (total=$total)',
        );
        throw const FormatException(
            'BangumiApi: inconsistent collection page size');
      }
      progressTotal = total;
      onProgress?.call(
        '正在拉取 Bangumi 收藏',
        progressCurrent,
        progressTotal,
      );

      if (total == 0 || firstPageReceivedCount >= total) {
        KazumiLogger()
            .d('get Bangumi collection count: ${bangumiCollection.length}');
        return bangumiCollection;
      }

      final remainingOffsets = <int>[];
      for (int off = effectiveLimit; off < total; off += effectiveLimit) {
        remainingOffsets.add(off);
      }

      final Map<int, List<BangumiCollection>> pageResults = {};
      final offsetsQueue = List<int>.from(remainingOffsets);

      Future<void> worker() async {
        while (offsetsQueue.isNotEmpty) {
          final offset = offsetsQueue.removeAt(0);
          final pageJson = await fetchPageData(offset, effectiveLimit);
          final List<dynamic> jsonList = pageJson['data'] as List<dynamic>;
          if (pageJson['total'] != total || (pageJson['offset'] ?? offset) != offset ||
              jsonList.length != (total - offset).clamp(0, effectiveLimit)) {
            throw const FormatException('收藏分页数量已变化，请重试');
          }
          final items = parsePageItems(jsonList);
          pageResults[offset] = items;

          progressCurrent += jsonList.length;
          onProgress?.call(
            '正在拉取 Bangumi 收藏',
            progressCurrent > progressTotal ? progressTotal : progressCurrent,
            progressTotal,
          );

          if (jsonList.length < serverLimit &&
              offset + jsonList.length >= total) {
            offsetsQueue.clear();
            break;
          }
        }
      }

      final workerCount = remainingOffsets.length < concurrency
          ? remainingOffsets.length
          : concurrency;
      await Future.wait(List.generate(workerCount, (_) => worker()));

      for (final offset in remainingOffsets) {
        bangumiCollection.addAll(pageResults[offset]!);
      }
    } catch (e) {
      KazumiLogger().e('Network: get bangumi collection failed', error: e);
      rethrow;
    }
    KazumiLogger()
        .d('get Bangumi collection count: ${bangumiCollection.length}');
    return bangumiCollection;
  }

  static Future<bool> updateBangumiById(
    int id,
    Map<String, dynamic> data, {
    bool propagateNetworkErrors = false,
    String? accessToken,
  }) async {
    await _writeRateLimiter.acquire();
    try {
      await _client.post(
        ApiEndpoints.formatUrl(
            ApiEndpoints.bangumiAPIDomain +
                ApiEndpoints.bangumiSetCollection,
            [id]),
        data: data,
        requiresAuth: true,
        accessToken: accessToken,
      );
      KazumiLogger().d('Update to Bangumi: Id: $id');
      return true;
    } on NetworkException catch (e) {
      if (propagateNetworkErrors) rethrow;
      String str;
      switch (e.statusCode) {
        case 400:
          str = 'Validation Error 验证错误';
          break;
        case 401:
          str = 'Unauthorized 未经授权';
          break;
        case 404:
          str = 'User not found 用户不存在';
          break;
        default:
          str = 'Error $e';
      }
      KazumiLogger().e('BangumiApi: $str', error: e);
      return false;
    } catch (e) {
      KazumiLogger().e('Network: update bangumi collection failed', error: e);
      rethrow;
    }
  }

  static Future<bool> updateBangumiByType(
    int id,
    int localType, {
    bool propagateNetworkErrors = false,
    String? accessToken,
  }) async {
    final type = CollectType.fromValue(localType).toBangumiCollectionType();
    if (type == null) {
      return false;
    }
    return updateBangumiById(
      id,
      {'type': type.value},
      propagateNetworkErrors: propagateNetworkErrors,
      accessToken: accessToken,
    );
  }

  static Future<bool> addOrUpdateBangumiEvaluationBySubjectID(
    int subjectID,
    int localType, {
    String? comment,
    int? rate,
    List<String>? tags,
  }) async {
    final bangumiType =
        CollectType.fromValue(localType).toBangumiCollectionType();
    if (bangumiType == null) {
      return false;
    }
    final data = <String, dynamic>{'type': bangumiType.value};
    if (comment != null) data['comment'] = comment;
    if (rate != null) data['rate'] = rate;
    if (tags != null) data['tags'] = tags;
    return updateBangumiById(subjectID, data);
  }
}
