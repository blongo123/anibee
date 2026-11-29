import 'dart:convert';

import 'package:http/http.dart' as http;

/// MyAnimeList statistics for the detail page (0.2.35).
///
/// The overhauled detail page shows the numbers the streaming sites
/// show — likes, dislikes, views — but AniList has none of those.
/// MAL does, through Jikan (the public, no-key MAL mirror):
///
///  * `GET /v4/anime/{id}` — `members`, `favorites`, `score`,
///    `scored_by`, `rank`, `popularity`.
///  * `GET /v4/anime/{id}/statistics` — `watching`, `completed`,
///    `on_hold`, `dropped`, `plan_to_watch` plus the full 1–10 score
///    distribution (MAL's own stats endpoint).
///
/// There is no "dislike" counter anywhere, so likes / dislikes are
/// derived from MAL's own ratings: 7–10 count as a like, 1–3 as a
/// dislike (4–6 are neutral and only count toward [votes]). The UI
/// labels them as MAL ratings, so the number is never passed off as
/// something MAL does not publish.
///
/// Jikan allows ~3 requests/second and 60/minute. One title costs two
/// requests, results are cached in memory per MAL id, and concurrent
/// calls for the same title share one round trip. Every failure is
/// soft: the detail page simply shows no stats block.
class MalStats {
  const MalStats({
    this.members = 0,
    this.favorites = 0,
    this.watching = 0,
    this.completed = 0,
    this.onHold = 0,
    this.dropped = 0,
    this.planToWatch = 0,
    this.score = 0,
    this.scoredBy = 0,
    this.rank = 0,
    this.popularity = 0,
    this.likes = 0,
    this.dislikes = 0,
    this.votes = 0,
  });

  /// Everyone who has the title on a MAL list.
  final int members;

  /// MAL "favourites" — the closest thing MAL has to a like button.
  final int favorites;

  final int watching;
  final int completed;
  final int onHold;
  final int dropped;
  final int planToWatch;

  /// MAL mean score (0–10) and how many people scored it.
  final double score;
  final int scoredBy;

  /// MAL rank / popularity position (0 = unknown).
  final int rank;
  final int popularity;

  /// Ratings of 7–10 (likes), 1–3 (dislikes) and every rating cast.
  final int likes;
  final int dislikes;
  final int votes;

  /// People currently watching or finished — the closest MAL number
  /// to a "views" count.
  int get views => watching + completed;

  /// Share of the votes that are likes, 0 when nobody rated yet.
  double get likeRatio => votes <= 0 ? 0 : likes / votes;

  /// Build from the two Jikan payloads. Null when neither carried a
  /// usable body (the caller then shows no stats block). Pure.
  static MalStats? parse({
    Map<String, dynamic>? api,
    Map<String, dynamic>? stats,
  }) {
    if (api == null && stats == null) return null;
    final Map<int, int> scores = scoreCounts(stats?['scores']);
    int likes = 0;
    int dislikes = 0;
    int votes = 0;
    scores.forEach((int score, int count) {
      votes += count;
      if (score >= 7) {
        likes += count;
      } else if (score <= 3) {
        dislikes += count;
      }
    });
    return MalStats(
      members: _int(api?['members']),
      favorites: _int(api?['favorites']),
      watching: _int(stats?['watching']),
      completed: _int(stats?['completed']),
      onHold: _int(stats?['on_hold']),
      dropped: _int(stats?['dropped']),
      planToWatch: _int(stats?['plan_to_watch']),
      score: _double(api?['score']),
      scoredBy: _int(api?['scored_by']),
      rank: _int(api?['rank']),
      popularity: _int(api?['popularity']),
      likes: likes,
      dislikes: dislikes,
      votes: votes,
    );
  }

  /// MAL score distribution (`{"1": {"count": n, "percentage": p}, …}`)
  /// as `score → count`. Tolerates int keys and missing entries. Pure.
  static Map<int, int> scoreCounts(Object? raw) {
    final Map<int, int> out = <int, int>{};
    if (raw is! Map) return out;
    raw.forEach((Object? key, Object? value) {
      final int? score = int.tryParse('$key');
      if (score == null || score < 1 || score > 10) return;
      if (value is Map) {
        out[score] = _int(value['count']);
      } else if (value is num) {
        out[score] = value.toInt();
      }
    });
    return out;
  }

  static int _int(Object? value) => value is num ? value.toInt() : 0;
  static double _double(Object? value) =>
      value is num ? value.toDouble() : 0;
}

/// Fetches [MalStats] from Jikan, cached per MAL id.
class MalStatsService {
  MalStatsService({http.Client? client, this.baseUrl = defaultBaseUrl})
    : _client = client ?? http.Client();

  static const String defaultBaseUrl = 'https://api.jikan.moe/v4';

  final http.Client _client;

  /// Jikan base URL (overridable in tests).
  final String baseUrl;
  final Map<int, MalStats> _cache = <int, MalStats>{};
  final Map<int, Future<MalStats?>> _inFlight = <int, Future<MalStats?>>{};

  /// Already-fetched stats, or null.
  MalStats? cached(int malId) => _cache[malId];

  /// Stats for one MAL id. Never throws; null when MAL/Jikan has
  /// nothing (or the network is down) — the caller keeps its layout.
  Future<MalStats?> forMalId(int malId) {
    final MalStats? hit = _cache[malId];
    if (hit != null) return Future<MalStats?>.value(hit);
    return _inFlight.putIfAbsent(malId, () async {
      try {
        final Map<String, dynamic>? api = await _get('/anime/$malId');
        final Map<String, dynamic>? stats = await _get(
          '/anime/$malId/statistics',
        );
        final MalStats? parsed = MalStats.parse(api: api, stats: stats);
        if (parsed != null) _cache[malId] = parsed;
        return parsed;
      } catch (_) {
        return null;
      } finally {
        _inFlight.remove(malId);
      }
    });
  }

  /// Forget everything (tests / manual refresh).
  void clear() {
    _cache.clear();
    _inFlight.clear();
  }

  Future<Map<String, dynamic>?> _get(String path) async {
    final http.Response resp = await _client
        .get(
          Uri.parse('$baseUrl$path'),
          headers: const <String, String>{'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) return null;
    final Object? decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) return null;
    final Object? data = decoded['data'];
    return data is Map<String, dynamic> ? data : null;
  }
}
