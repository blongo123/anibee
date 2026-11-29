import 'package:anibee/services/schedule_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// 0.2.39 — the schedule rail and the "only today" Recent Releases
/// rules are pure, so they are pinned here.
void main() {
  ScheduleEpisode ep(int id, int episode, DateTime at) => ScheduleEpisode(
    anilistId: id,
    title: 'Show $id',
    episode: episode,
    airingAt: at,
    coverUrl: null,
  );

  final DateTime day = DateTime(2026, 11, 29, 12);

  test('day keys are local YYYY-MM-DD', () {
    expect(scheduleDayKey(DateTime(2026, 1, 5, 23, 59)), '2026-01-05');
    expect(scheduleDayKey(DateTime(2026, 11, 29, 0, 1)), '2026-11-29');
  });

  test('scheduleForDay keeps only that day, soonest first', () {
    final List<ScheduleEpisode> all = <ScheduleEpisode>[
      ep(1, 3, DateTime(2026, 11, 29, 18)),
      ep(2, 1, DateTime(2026, 11, 29, 9)),
      ep(3, 1, DateTime(2026, 11, 30, 1)),
      ep(4, 2, DateTime(2026, 11, 28, 22)),
    ];
    final List<ScheduleEpisode> today = scheduleForDay(all, day);
    expect(today.map((ScheduleEpisode e) => e.anilistId), <int>[2, 1]);
    expect(today.first.timeLabel, '09:00');
  });

  test('releasedToday drops future episodes and other days', () {
    final List<ScheduleEpisode> all = <ScheduleEpisode>[
      ep(1, 5, DateTime(2026, 11, 29, 8)),
      ep(2, 6, DateTime(2026, 11, 29, 11)),
      ep(3, 7, DateTime(2026, 11, 29, 18)),
      ep(4, 8, DateTime(2026, 11, 28, 20)),
    ];
    final List<ScheduleEpisode> out = releasedToday(
      all,
      now: DateTime(2026, 11, 29, 12),
    );
    expect(out.map((ScheduleEpisode e) => e.anilistId), <int>[2, 1]);
  });

  test('releasedToday on a fresh day is empty (no yesterday leakage)', () {
    final List<ScheduleEpisode> all = <ScheduleEpisode>[
      ep(1, 5, DateTime(2026, 11, 29, 23)),
    ];
    expect(
      releasedToday(all, now: DateTime(2026, 11, 30, 0, 30)),
      isEmpty,
    );
  });

  test('shuffleForDay is stable for a day and differs across days', () {
    final List<ScheduleEpisode> items = <ScheduleEpisode>[
      for (int i = 0; i < 8; i++) ep(i, 1, DateTime(2026, 11, 29, 8 + i)),
    ];
    List<int> idsOf(List<ScheduleEpisode> list) =>
        list.map((ScheduleEpisode e) => e.anilistId).toList();
    expect(
      idsOf(shuffleForDay(items, day)),
      idsOf(shuffleForDay(items, day)),
    );
    expect(
      idsOf(shuffleForDay(items, day)).toSet(),
      idsOf(items).toSet(),
    );
    expect(
      idsOf(shuffleForDay(items, day)),
      isNot(idsOf(shuffleForDay(items, DateTime(2026, 11, 30, 12)))),
    );
  });

  test('releasedWithin keeps the last window, newest first', () {
    final DateTime now = DateTime(2026, 11, 29, 12);
    final List<ScheduleEpisode> all = <ScheduleEpisode>[
      ep(1, 1, now.subtract(const Duration(hours: 2))),
      ep(2, 1, now.subtract(const Duration(hours: 30))),
      ep(3, 1, now.subtract(const Duration(hours: 40))),
      ep(4, 1, now.add(const Duration(minutes: 30))),
    ];
    final List<ScheduleEpisode> recent = releasedWithin(
      all,
      now: now,
      window: const Duration(hours: 36),
    );
    expect(
      recent.map((ScheduleEpisode e) => e.anilistId).toList(),
      <int>[1, 2],
    );
  });

  test('fromNode carries the 16:9 banner when AniList has one', () {
    final ScheduleEpisode? e = ScheduleEpisode.fromNode(<String, dynamic>{
      'airingAt': 1795911360,
      'episode': 9,
      'media': <String, dynamic>{
        'id': 216860,
        'isAdult': false,
        'title': <String, dynamic>{'romaji': 'Punirunes', 'english': null},
        'coverImage': <String, dynamic>{'large': 'cover.png'},
        'bannerImage': 'banner.png',
        'format': 'TV_SHORT',
      },
    });
    expect(e, isNotNull);
    expect(e!.bannerUrl, 'banner.png');
    expect(e.coverUrl, 'cover.png');
    expect(e.episode, 9);
  });

  // 0.2.46 — the feed showed the same episode twice when AniList carried
  // the same show under two media ids (a re-imported entry).
  test('uniqueReleases keeps one card per anime episode', () {
    ScheduleEpisode item(int id, String title, int episode) => ScheduleEpisode(
      anilistId: id,
      title: title,
      episode: episode,
      airingAt: day,
      coverUrl: null,
    );
    final List<ScheduleEpisode> all = <ScheduleEpisode>[
      item(10, 'Frieren: Beyond Journey\'s End', 4),
      item(11, 'Frieren Beyond Journeys End', 4), // other media id, same episode
      item(10, 'Frieren: Beyond Journey\'s End', 5), // next episode, real card
      item(12, 'The Apothecary Diaries', 4), // same number, other show
    ];
    final List<ScheduleEpisode> out = uniqueReleases(all);
    expect(out.length, 3);
    expect(
      out.map((ScheduleEpisode e) => e.anilistId).toList(),
      <int>[10, 10, 12],
    );
    expect(
      out.map((ScheduleEpisode e) => e.episode).toList(),
      <int>[4, 5, 4],
    );
  });
}
