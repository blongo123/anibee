import 'dart:ui' show Color;

import '../models.dart';
import 'anilist_service.dart';

/// One scheduled episode (0.2.39): which anime, which episode, and
/// exactly when it airs. AniList only knows the NEXT episode of a
/// releasing show, so a 7-day window is assembled from daily queries.
class ScheduleEpisode {
  const ScheduleEpisode({
    required this.anilistId,
    required this.title,
    required this.episode,
    required this.airingAt,
    this.coverUrl,
    this.bannerUrl,
    this.format = '',
  });

  /// Parse one `airingSchedules` node. Null for adult entries and
  /// incomplete nodes.
  static ScheduleEpisode? fromNode(Map<String, dynamic> node) {
    final Map<String, dynamic>? media =
        node['media'] as Map<String, dynamic>?;
    if (media == null || media['isAdult'] == true) return null;
    final int? id = (media['id'] as num?)?.toInt();
    final int? airingAt = (node['airingAt'] as num?)?.toInt();
    final int? episode = (node['episode'] as num?)?.toInt();
    if (id == null || airingAt == null || episode == null) return null;
    final String title = AniListService.preferredTitle(
      media['title'] as Map<String, dynamic>?,
    );
    if (title.isEmpty || title == 'Unknown') return null;
    return ScheduleEpisode(
      anilistId: id,
      title: title,
      episode: episode,
      airingAt: DateTime.fromMillisecondsSinceEpoch(
        airingAt * 1000,
      ).toLocal(),
      coverUrl:
          (media['coverImage'] as Map<String, dynamic>?)?['large'] as String?,
      bannerUrl: media['bannerImage'] as String?,
      format: media['format'] as String? ?? '',
    );
  }

  final int anilistId;
  final String title;
  final int episode;

  /// Local time the episode airs.
  final DateTime airingAt;
  final String? coverUrl;

  /// 16:9 art when AniList has it (0.2.40) — a poster cropped into a
  /// 16:9 feed card looked stretched; the banner is the right shape
  /// and falls back to the cover.
  final String? bannerUrl;
  final String format;

  /// "02:30" — the schedule rail label.
  String get timeLabel {
    final String h = airingAt.hour.toString().padLeft(2, '0');
    final String m = airingAt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// The same title as an app catalogue entry.
  Anime asAnime() => Anime(
    id: 'anilist-$anilistId',
    anilistId: anilistId,
    title: title,
    rating: 0,
    year: airingAt.year,
    episodeCount: 0,
    genres: const <String>[],
    synopsis: '',
    gradient: const <Color>[],
    posterUrl: coverUrl,
  );
}

/// Stable "YYYY-MM-DD" key for a local date — pure, unit-tested.
String scheduleDayKey(DateTime at) {
  final String m = at.month.toString().padLeft(2, '0');
  final String d = at.day.toString().padLeft(2, '0');
  return '${at.year}-$m-$d';
}

/// Everything airing on [day] (local), soonest first — pure.
List<ScheduleEpisode> scheduleForDay(
  List<ScheduleEpisode> all,
  DateTime day,
) {
  final String key = scheduleDayKey(day);
  final List<ScheduleEpisode> out = all
      .where((ScheduleEpisode e) => scheduleDayKey(e.airingAt) == key)
      .toList()
    ..sort(
      (ScheduleEpisode a, ScheduleEpisode b) =>
          a.airingAt.compareTo(b.airingAt),
    );
  return out;
}

/// Episodes that have ALREADY aired today (local), newest first — the
/// Recent Releases feed. Pure, unit-tested: nothing from another day
/// ever leaks in, and nothing still in the future.
List<ScheduleEpisode> releasedToday(
  List<ScheduleEpisode> all, {
  required DateTime now,
}) {
  final String key = scheduleDayKey(now);
  final List<ScheduleEpisode> out = all
      .where(
        (ScheduleEpisode e) =>
            scheduleDayKey(e.airingAt) == key &&
            !e.airingAt.isAfter(now),
      )
      .toList()
    ..sort(
      (ScheduleEpisode a, ScheduleEpisode b) =>
          b.airingAt.compareTo(a.airingAt),
    );
  return out;
}

/// Everything that aired in the last [window] (0.2.40) — the Recent
/// Releases fallback for a day that has barely started. Pure.
List<ScheduleEpisode> releasedWithin(
  List<ScheduleEpisode> all, {
  required DateTime now,
  required Duration window,
}) {
  final List<ScheduleEpisode> out = all
      .where(
        (ScheduleEpisode e) =>
            !e.airingAt.isAfter(now) && now.difference(e.airingAt) <= window,
      )
      .toList()
    ..sort(
      (ScheduleEpisode a, ScheduleEpisode b) =>
          b.airingAt.compareTo(a.airingAt),
    );
  return out;
}

/// Identity of ONE release card: episode number plus the title with
/// punctuation, spacing and case removed. AniList sometimes carries the
/// same show twice (a re-imported media entry, a split-cour duplicate
/// with its own id), and keying on the media id alone let both through —
/// the same episode appeared twice in Recent Releases. Pure.
String releaseKey(ScheduleEpisode e) =>
    '${e.episode}:${_titleKey(e.title)}';

String _titleKey(String title) {
  final StringBuffer out = StringBuffer();
  for (final int rune in title.toLowerCase().runes) {
    final bool alnum =
        (rune >= 0x61 && rune <= 0x7a) ||
        (rune >= 0x30 && rune <= 0x39);
    if (alnum) out.writeCharCode(rune);
  }
  return out.toString();
}

/// One entry per anime episode, first occurrence wins, order preserved
/// (0.2.46). Applied to the Recent Releases pool so a show listed twice
/// shows up once. Pure, unit-tested.
List<ScheduleEpisode> uniqueReleases(List<ScheduleEpisode> items) {
  final Set<String> seen = <String>{};
  final List<ScheduleEpisode> out = <ScheduleEpisode>[];
  for (final ScheduleEpisode e in items) {
    if (!seen.add(releaseKey(e))) continue;
    out.add(e);
  }
  return out;
}

/// Deterministic shuffle so the feed stays put while you scroll but
/// changes from day to day (YouTube-feed behaviour, no jumping cards).
/// Pure, unit-tested.
List<ScheduleEpisode> shuffleForDay(
  List<ScheduleEpisode> items,
  DateTime day,
) {
  final List<ScheduleEpisode> out = List<ScheduleEpisode>.of(items);
  int seed = day.year * 10000 + day.month * 100 + day.day;
  // xorshift32 — same seed, same order, every call.
  int next() {
    seed ^= (seed << 13) & 0xFFFFFFFF;
    seed ^= seed >> 17;
    seed ^= (seed << 5) & 0xFFFFFFFF;
    seed &= 0xFFFFFFFF;
    return seed;
  }

  for (int i = out.length - 1; i > 0; i--) {
    final int j = next() % (i + 1);
    final ScheduleEpisode tmp = out[i];
    out[i] = out[j];
    out[j] = tmp;
  }
  return out;
}

/// Airing schedule for the next week — AniList `airingSchedules`.
/// Best-effort: an empty list on any failure (the screen shows its
/// empty state, it never throws).
class ScheduleService {
  ScheduleService({AniListService? anilist})
    : anilist = anilist ?? AniListService();

  final AniListService anilist;

  static const String _query = r'''
query($page:Int,$from:Int,$to:Int){
  Page(page:$page,perPage:50){
    pageInfo{hasNextPage}
    airingSchedules(airingAt_greater:$from,airingAt_lesser:$to,sort:TIME){
      airingAt
      episode
      media{id isAdult title{romaji english} coverImage{large}
      bannerImage format}
    }
  }
}''';

  Future<List<ScheduleEpisode>> fetch({
    required DateTime from,
    required DateTime to,
    int pages = 4,
  }) async {
    final List<ScheduleEpisode> out = <ScheduleEpisode>[];
    final Set<String> seen = <String>{};
    for (int page = 1; page <= pages; page++) {
      final Map<String, dynamic>? data = await anilist.queryGraphQL(
        _query,
        <String, Object?>{
          'page': page,
          'from': from.millisecondsSinceEpoch ~/ 1000,
          'to': to.millisecondsSinceEpoch ~/ 1000,
        },
      );
      final Map<String, dynamic> pageData =
          (data?['Page'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
      final List<dynamic> nodes =
          (pageData['airingSchedules'] as List<dynamic>?) ?? <dynamic>[];
      if (nodes.isEmpty) break;
      // 0.2.42: keep going while AniList says there is another page. The
      // fixed four-page cap silently dropped the tail of a busy day,
      // which is why Recent Releases showed only some of today's
      // episodes.
      final bool hasNext =
          (pageData['pageInfo'] as Map<String, dynamic>?)?['hasNextPage'] ==
          true;
      int added = 0;
      for (final dynamic raw in nodes) {
        if (raw is! Map<String, dynamic>) continue;
        final ScheduleEpisode? entry = ScheduleEpisode.fromNode(raw);
        if (entry == null) continue;
        if (!seen.add('${entry.anilistId}:${entry.episode}')) continue;
        out.add(entry);
        added++;
      }
      if (nodes.length < 50 || added == 0 || !hasNext) break;
    }
    out.sort(
      (ScheduleEpisode a, ScheduleEpisode b) =>
          a.airingAt.compareTo(b.airingAt),
    );
    return out;
  }

  /// The next [days] days starting at local midnight today.
  Future<List<ScheduleEpisode>> fetchWeek({int days = 7}) {
    final DateTime now = DateTime.now();
    final DateTime start = DateTime(now.year, now.month, now.day);
    return fetch(
      from: start,
      to: start.add(Duration(days: days)),
      pages: days * 2,
    );
  }

  /// Today's window only (midnight -> now) — Recent Releases.
  Future<List<ScheduleEpisode>> fetchAiredToday() {
    final DateTime now = DateTime.now();
    final DateTime start = DateTime(now.year, now.month, now.day);
    // A full day of worldwide releases is well over 200 entries; 24
    // pages (1200) is the hard stop, hasNextPage ends it sooner.
    return fetch(from: start, to: now, pages: 24);
  }

  /// The last [hours] of episodes, whatever the calendar day (0.2.40).
  /// Recent Releases uses it when "today" is still nearly empty — early
  /// morning, or a quiet release day — instead of showing nothing.
  Future<List<ScheduleEpisode>> fetchRecent({int hours = 36}) {
    final DateTime now = DateTime.now();
    return fetch(
      from: now.subtract(Duration(hours: hours)),
      to: now,
      pages: 24,
    );
  }
}
