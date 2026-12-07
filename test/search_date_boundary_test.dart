import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/utils/search_parser.dart';

void main() {
  for (final (start, end, exclusiveEnd) in [
    ('2026-01-01', '2026-01-01', '2026-01-02'),
    ('2026-01-01', '2026-01-03', '2026-01-04'),
    ('2026-01-30', '2026-01-31', '2026-02-01'),
    ('2026-12-30', '2026-12-31', '2027-01-01'),
    ('2024-02-28', '2024-02-29', '2024-03-01'),
    ('2026-02-27', '2026-02-28', '2026-03-01'),
  ]) {
    test(
      'custom dates include selected end $end without changing display dates',
      () {
        final state = SearchFilterState(
          dateRange: SearchDateRange(start: start, end: end),
        );
        final query = SearchParser.fromFilterState(state);
        for (var round = 0; round < 3; round++) {
          final parsed = SearchParser(query).toFilterState();
          expect(parsed.dateRange, state.dateRange);
          expect(SearchParser.fromFilterState(parsed), query);
          final effective = parsed.effectiveDateRange!;
          expect(effective.start, start);
          expect(effective.end, exclusiveEnd);
          final filters =
              BangumiApi.buildBangumiSearchParams(
                    '',
                    dateRange: effective,
                  )['filter']
                  as Map;
          expect(filters['air_date'], ['>=$start', '<$exclusiveEnd']);
          final selectedEnd = DateTime.parse(end);
          expect(selectedEnd.isBefore(DateTime.parse(effective.end)), isTrue);
          expect(
            DateTime.parse(
              exclusiveEnd,
            ).isBefore(DateTime.parse(effective.end)),
            isFalse,
          );
          expect(parsed.dateRange!.end, end);
        }
      },
    );
  }

  test('season bounds retain their existing exclusive-end contract', () {
    for (final season in ['2026Q1', '2026Q2', '2026Q3', '2026Q4']) {
      final expected = SearchParser.seasonToDateRange(season)!;
      final range = SearchFilterState(season: season).effectiveDateRange;
      expect(range, expected);
      final filter =
          BangumiApi.buildBangumiSearchParams('', dateRange: range)['filter']
              as Map;
      expect(filter['air_date'], ['>=${expected.start}', '<${expected.end}']);
    }
  });

  test('API builder keeps explicit exclusive bounds unchanged', () {
    const range = SearchDateRange(start: '2026-01-01', end: '2026-04-01');
    final filter =
        BangumiApi.buildBangumiSearchParams('', dateRange: range)['filter']
            as Map;
    expect(filter['air_date'], ['>=2026-01-01', '<2026-04-01']);
  });

  test('absent or unparseable custom dates do not introduce exceptions', () {
    expect(const SearchFilterState().effectiveDateRange, isNull);
    const invalid = SearchDateRange(start: '', end: 'invalid');
    expect(
      const SearchFilterState(dateRange: invalid).effectiveDateRange,
      invalid,
    );
  });
}
