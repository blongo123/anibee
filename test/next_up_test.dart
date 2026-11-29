import 'package:anibee/services/anilist_service.dart';
import 'package:anibee/widgets/detail_sections.dart';
import 'package:flutter_test/flutter_test.dart';

/// 0.2.38 — the "Next" card's target: the next entry of a title family in
/// release order (season → movie → OVA → season …), and nothing at the
/// end so the page falls back to the next episode.
void main() {
  const SeasonInfo s1 = SeasonInfo(
    id: 1,
    title: 'Show',
    format: 'TV',
    episodes: 12,
    year: 2021,
    tvIndex: 1,
    sortKey: 20210101,
  );
  const SeasonInfo movie = SeasonInfo(
    id: 2,
    title: 'Show Movie',
    format: 'MOVIE',
    episodes: 1,
    year: 2022,
    sortKey: 20220301,
  );
  const SeasonInfo s2 = SeasonInfo(
    id: 3,
    title: 'Show Season 2',
    format: 'TV',
    episodes: 12,
    year: 2023,
    tvIndex: 2,
    sortKey: 20230101,
  );

  test('season 1 -> the movie that continues the story', () {
    final SeasonInfo? next = nextFamilyEntry(1, <SeasonInfo>[s1, movie, s2]);
    expect(next?.id, 2);
    expect(next?.label, 'Movie');
  });

  test('the movie -> season 2 (release order, not name order)', () {
    expect(nextFamilyEntry(2, <SeasonInfo>[s1, movie, s2])?.id, 3);
  });

  test('the last entry has no next', () {
    expect(nextFamilyEntry(3, <SeasonInfo>[s1, movie, s2]), isNull);
  });

  test('no family, or an unknown id, has no next', () {
    expect(nextFamilyEntry(null, <SeasonInfo>[s1, s2]), isNull);
    expect(nextFamilyEntry(99, <SeasonInfo>[s1, s2]), isNull);
    expect(nextFamilyEntry(1, <SeasonInfo>[s1]), isNull);
  });
}
