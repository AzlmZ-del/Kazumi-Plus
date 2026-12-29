import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/history/history_module.dart';
import 'package:kazumi/modules/my/watch_stats.dart';

BangumiItem _bangumi(int id) => BangumiItem(
  id: id,
  type: 2,
  name: 'bangumi$id',
  nameCn: '',
  summary: '',
  airDate: '',
  airWeekday: 1,
  rank: 0,
  images: const {},
  tags: const [],
  alias: const [],
  ratingScore: 0,
  votes: 0,
  votesCount: const [],
  info: '',
);

History _history(int bangumiId, Map<int, Progress> progresses) {
  final history = History(
    _bangumi(bangumiId),
    0,
    'rule',
    DateTime.fromMillisecondsSinceEpoch(0),
    '',
    '',
  );
  history.progresses = progresses;
  return history;
}

void main() {
  test('weekly activity uses the latest watch day of each unique episode', () {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    int stamp(int dayOffset, [int hour = 12]) => DateTime(
      today.year,
      today.month,
      today.day + dayOffset,
      hour,
    ).millisecondsSinceEpoch;

    final stats = WatchStats.from(
      histories: [
        _history(1, {
          1: Progress(1, 0, 0, updatedAtMs: stamp(-6)),
          2: Progress(2, 0, 0, updatedAtMs: stamp(-3)),
          3: Progress(3, 0, 0, updatedAtMs: stamp(0, 9)),
        }),
        _history(1, {
          1: Progress(1, 0, 0, updatedAtMs: stamp(0, 10)),
          2: Progress(2, 0, 0, updatedAtMs: stamp(-8)),
        }),
        _history(2, {
          1: Progress(1, 0, 0, updatedAtMs: stamp(-1)),
          2: Progress(2, 0, 0, updatedAtMs: stamp(-7)),
        }),
        _history(3, {}),
      ],
      downloadRecords: const <DownloadRecord>[],
    );

    expect(stats.watchedBangumiCount, 2);
    expect(stats.watchedEpisodeCount, 5);
    expect(stats.downloadTaskCount, 0);
    expect(stats.week, hasLength(7));
    expect(stats.week.map((day) => day.episodes), [0, 0, 0, 1, 0, 1, 2]);
    for (var index = 0; index < stats.week.length; index++) {
      expect(
        stats.week[index].date,
        DateTime(today.year, today.month, today.day - 6 + index),
      );
    }
  });

  test('equality and hashCode include weekly activity', () {
    final date = DateTime(2026, 12, 24);
    final first = WatchStats(
      watchedEpisodeCount: 3,
      week: [(date: date, episodes: 2)],
    );
    final same = WatchStats(
      watchedEpisodeCount: 3,
      week: [(date: date, episodes: 2)],
    );
    final different = WatchStats(
      watchedEpisodeCount: 3,
      week: [(date: date, episodes: 1)],
    );

    expect(first, same);
    expect(first.hashCode, same.hashCode);
    expect(first, isNot(different));
    expect(first, isNot(const WatchStats()));
  });
}
