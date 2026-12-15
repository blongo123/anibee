import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'airing_format.dart';
import 'json_disk_cache.dart';
import 'kitsu_search.dart';
import '../models.dart';

/// AniList GraphQL — metadata, search, lists, progress sync.
/// Public queries need no key; user sync needs an OAuth token (M2).
/// Endpoint: https://graphql.anilist.co (30 req/min, no key).

/// One entry of the user's AniList list (0.2.11 two-way sync).
typedef AnilistListEntry = ({Anime anime, String status, int progress});

/// Title variants + year + format for one AniList id (0.2.12) —
/// what the title matchers need (see [AniListService.mediaIdentity]).
class AnilistIdentity {
  const AnilistIdentity({
    required this.titles,
    this.year,
    this.format,
    this.episodes,
    this.status,
  });

  /// romaji / english / native, in that order, non-empty only.
  final List<String> titles;
  final int? year;
  final String? format;
  final int? episodes;
  final String? status;
}

/// What the last AniList search lookup actually did (0.2.13) —
/// shown on the Search screen so the phone test can tell a dead
/// lookup from a genuine no-match: `ok: false` = the lookup
/// itself failed ([error] says why); `rawMediaCount` is what
/// AniList returned before mapping, `mappedCount` what survived
/// `animeFromMedia`.
class SearchDiagnostic {
  const SearchDiagnostic({
    required this.query,
    required this.ok,
    this.error,
    this.rawMediaCount = 0,
    this.mappedCount = 0,
    required this.attempts,
    this.source = 'anilist',
    this.variables,
    this.droppedCount = 0,
  });

  final String query;
  final bool ok;
  final String? error;
  final int rawMediaCount;
  final int mappedCount;
  final int attempts;

  /// Which path produced the results (0.2.15): 'anilist' (the full
  /// filtered query), 'anilist-simplified' (the minimal retry),
  /// 'kitsu' (the Kitsu fallback), 'none' (every path came back
  /// empty — a genuine no-match).
  final String source;

  /// The exact variables the primary AniList call was sent with
  /// (0.2.15), e.g. "q=noblesse · genre=All · year=All ·
  /// status=All · format=All" — shown when the primary returns 0,
  /// so the phone can prove what was asked for.
  final String? variables;

  /// Kitsu entries dropped for having no AniList id (0.2.15) —
  /// shown, never silently hidden.
  final int droppedCount;

  /// One short line for the Search screen, e.g. "ok · 12 from
  /// AniList" / "failed (HTTP 403) · local only". The plain primary
  /// path keeps its exact 0.2.13 text; every other path names
  /// itself so the phone can tell them apart.
  String get summary {
    if (!ok) return 'failed (${error ?? 'unknown'}) · local only';
    if (source == 'anilist-simplified') {
      return 'ok · $mappedCount from AniList (simplified retry)';
    }
    if (source == 'kitsu') {
      final String why = error == null
          ? 'AniList empty'
          : 'AniList failed: $error';
      final String dropped = droppedCount > 0
          ? ' · $droppedCount unmapped'
          : '';
      return 'ok · $mappedCount from Kitsu ($why)$dropped';
    }
    if (rawMediaCount == mappedCount) {
      if (mappedCount == 0 && variables != null) {
        return 'ok · 0 from AniList · $variables';
      }
      return 'ok · $mappedCount from AniList';
    }
    return 'ok · $mappedCount shown ($rawMediaCount from AniList)';
  }
}

/// One related anime edge from AniList: the node plus the relation type
/// that links it to the entry it was found on (0.2.42).
typedef FamilyEdge = ({Map<String, dynamic> node, String relation});

/// One hop of the family walk: the entry itself plus its family edges.
typedef FamilyHop = ({SeasonInfo self, List<FamilyEdge> edges});

class AniListService {
  AniListService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const String graphqlUrl = 'https://graphql.anilist.co';
  static const String _ua =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) AniBee/0.2.1';

  /// What the LAST AniList search lookup actually did (0.2.13) —
  /// the phone-visible diagnostic. `ok: false` means the lookup
  /// itself failed (see [error]); `rawMediaCount` is what AniList
  /// returned before mapping, `mappedCount` what survived
  /// `animeFromMedia` — if raw > mapped, entries were dropped by
  /// the mapper; if raw == 0, AniList genuinely returned nothing.
  SearchDiagnostic? _lastSearchDiagnostic;

  /// The last search diagnostic, or null before any search.
  SearchDiagnostic? get lastSearchDiagnostic => _lastSearchDiagnostic;

  /// Search AniList by title, with optional filters (0.2.11).
  /// Filters map to AniList's own args: genre, seasonYear, status
  /// (FINISHED / RELEASING / NOT_YET_RELEASED), format (TV / MOVIE).
  /// Null = no filter. Returns Anime objects with anilistId,
  /// poster, rating, year, episode count, genres, synopsis (HTML
  /// stripped) and MAL id when present.
  ///
  /// 0.2.12: a season suffix in the query ("Black Clover S2",
  /// "Jujutsu Kaisen Season 2") matches poorly on AniList AND in
  /// the local catalogue — so when the first search finds no
  /// result for the base title, the stripped query is searched too
  /// and the results merged (dedup by anilistId). Never throws:
  /// on any failure it returns an empty list (see
  /// [searchAnimeDetailed] for the honest variant).
  Future<List<Anime>> searchAnime(
    String query, {
    int page = 1,
    String? genre,
    int? year,
    String? status,
    String? format,
  }) async {
    final ({List<Anime> results, bool lookupFailed}) r =
        await searchAnimeDetailed(
          query,
          page: page,
          genre: genre,
          year: year,
          status: status,
          format: format,
        );
    return r.results;
  }

  /// Like [searchAnime] but honest about WHY it failed (0.2.12):
  /// [lookupFailed] is true when the AniList call itself could not
  /// be reached (network / rate limit / Cloudflare), so the search
  /// screen can say so instead of showing a bare "No anime found".
  /// A genuine no-match returns `lookupFailed: false` with empty
  /// results. The season-suffix fallback (see [searchAnime]) runs
  /// inside here too — it only fires when the primary search
  /// succeeded but found nothing for the base title.
  ///
  /// 0.2.15: four paths, in order — (1) the full filtered query
  /// (one 300 ms retry on failure); (2) if AniList is DEAD, the
  /// Kitsu fallback before giving up; (3) if AniList answered but
  /// returned NOTHING, one simplified retry (minimal query, no
  /// filters at all); (4) if that is empty too, the Kitsu fallback.
  /// The final [SearchDiagnostic] names the path that produced the
  /// results (or the variables the primary call was sent with when
  /// everything came back empty), so the phone can prove what
  /// happened. [lookupFailed] is true only when AniList failed AND
  /// Kitsu had nothing either.
  Future<({List<Anime> results, bool lookupFailed})> searchAnimeDetailed(
    String query, {
    int page = 1,
    String? genre,
    int? year,
    String? status,
    String? format,
  }) async {
    final String variables = _variablesSummary(
      query,
      genre: genre,
      year: year,
      status: status,
      format: format,
    );
    // 1. PRIMARY — the full filtered query, one 300 ms retry on
    // failure (0.2.13: a single dropped request must not wipe the
    // whole search; attempts: 2 tells the phone a retry happened).
    ({List<Anime> results, bool failed, String? error, int raw, int mapped})
    primary = await _searchOnce(
      query,
      page: page,
      genre: genre,
      year: year,
      status: status,
      format: format,
    );
    int attempts = 1;
    if (primary.failed) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      primary = await _searchOnce(
        query,
        page: page,
        genre: genre,
        year: year,
        status: status,
        format: format,
      );
      attempts = 2;
    }
    String source = 'anilist';
    List<Anime> results = primary.results;
    int raw = primary.raw;
    int mapped = primary.mapped;
    int dropped = 0;
    final String? anilistError = primary.error;
    if (primary.failed) {
      // 2. AniList DEAD → Kitsu fallback before giving up. If Kitsu
      // answers, the search still succeeds — the screen shows the
      // Kitsu results and the diagnostic names the path.
      final kitsu = await KitsuSearch.search(query, client: _client);
      if (kitsu.results.isNotEmpty) {
        _writeDiagnostic(
          query: query,
          ok: true,
          error: anilistError,
          rawMediaCount: kitsu.results.length + kitsu.dropped,
          mappedCount: kitsu.results.length,
          attempts: attempts,
          source: 'kitsu',
          variables: variables,
          droppedCount: kitsu.dropped,
        );
        return (results: kitsu.results, lookupFailed: false);
      }
      _writeDiagnostic(
        query: query,
        ok: false,
        error: anilistError ?? 'unknown',
        attempts: attempts,
        source: 'anilist',
        variables: variables,
      );
      return (results: <Anime>[], lookupFailed: true);
    }
    if (results.isEmpty) {
      // 3. SIMPLIFIED RETRY — the primary call succeeded but
      // returned nothing (the 0.2.13 phone symptom: "noblesse" →
      // "ok · 0 from AniList"). Retry once with a MINIMAL query —
      // only `search` + `type:ANIME`, no filter args at all, no null
      // filter variables sent — in case some filter combination
      // makes AniList return empty.
      final simplified = await _searchOnceMinimal(query, page: page);
      if (!simplified.failed && simplified.results.isNotEmpty) {
        results = simplified.results;
        raw = simplified.raw;
        mapped = simplified.mapped;
        source = 'anilist-simplified';
      } else {
        // 4. KITSU FALLBACK — AniList genuinely has nothing for
        // this title (or the simplified retry failed too).
        final kitsu = await KitsuSearch.search(query, client: _client);
        if (kitsu.results.isNotEmpty) {
          results = kitsu.results;
          raw = kitsu.results.length + kitsu.dropped;
          mapped = kitsu.results.length;
          dropped = kitsu.dropped;
          source = 'kitsu';
        } else {
          source = 'none';
        }
      }
    }
    // 5. Season-suffix fallback (0.2.12, unchanged): "Black Clover
    // S2" has no separate AniList entry — when the results hold no
    // base-title match, search the stripped query too and merge.
    final String stripped = stripSeasonSuffix(query);
    if (stripped != query.trim()) {
      final String base = normalizeTitle(stripped);
      final bool hasBase = results.any((Anime a) {
        final String n = normalizeTitle(a.title);
        return n.contains(base) || base.contains(n);
      });
      if (!hasBase) {
        final ({
          List<Anime> results,
          bool failed,
          String? error,
          int raw,
          int mapped,
        })
        extra = await _searchOnce(
          stripped,
          page: page,
          genre: genre,
          year: year,
          status: status,
          format: format,
        );
        if (!extra.failed) {
          final Set<int?> seen = results.map((Anime a) => a.anilistId).toSet();
          for (final Anime a in extra.results) {
            if (seen.add(a.anilistId)) results.add(a);
          }
        }
      }
    }
    _writeDiagnostic(
      query: query,
      ok: true,
      error: source == 'kitsu' ? anilistError : null,
      rawMediaCount: raw,
      mappedCount: mapped,
      attempts: attempts,
      source: source,
      variables: variables,
      droppedCount: dropped,
    );
    return (results: results, lookupFailed: false);
  }

  /// The exact variables the primary AniList call was sent with, as
  /// one short line for the diagnostic (0.2.15). Null filters read
  /// as 'All' — the UI state — so the phone can prove no filter was
  /// excluding the title.
  static String _variablesSummary(
    String query, {
    String? genre,
    int? year,
    String? status,
    String? format,
  }) {
    return 'q=${query.trim()} · genre=${genre ?? 'All'} · '
        'year=${year?.toString() ?? 'All'} · status=${status ?? 'All'} · '
        'format=${format ?? 'All'}';
  }

  /// Record the final search diagnostic (0.2.15): one write per
  /// [searchAnimeDetailed] call, naming the path that produced the
  /// results — the per-call writes used to live inside [_searchOnce],
  /// which made the diagnostic lie about multi-path searches.
  void _writeDiagnostic({
    required String query,
    required bool ok,
    String? error,
    int rawMediaCount = 0,
    int mappedCount = 0,
    required int attempts,
    String source = 'anilist',
    String? variables,
    int droppedCount = 0,
  }) {
    _lastSearchDiagnostic = SearchDiagnostic(
      query: query,
      ok: ok,
      error: error,
      rawMediaCount: rawMediaCount,
      mappedCount: mappedCount,
      attempts: attempts,
      source: source,
      variables: variables,
      droppedCount: droppedCount,
    );
  }

  /// One AniList search page with the full filtered query. Returns
  /// `failed: true` (empty results) when the GraphQL call throws —
  /// the caller decides what the failure means.
  ///
  /// 0.2.13: a null `data` (or a missing `Page`) is ALSO a failure.
  /// Before, `_post` returning null data — a 200 with no `data`
  /// key — fell through to `media = []` and came back as an empty
  /// SUCCESS, which is exactly the 0.2.12 phone symptom ("noblesse"
  /// = 0 results, no "Couldn't reach AniList" banner): the lookup
  /// had failed, but the screen was told it succeeded with nothing.
  ///
  /// 0.2.15: the diagnostic is NO LONGER written here — one search
  /// can take up to four paths (primary / retry / simplified /
  /// Kitsu) and only [searchAnimeDetailed] knows which one won, so
  /// it writes the single final diagnostic. This method just
  /// reports its own outcome (error / raw / mapped counts).
  Future<
    ({List<Anime> results, bool failed, String? error, int raw, int mapped})
  >
  _searchOnce(
    String query, {
    int page = 1,
    String? genre,
    int? year,
    String? status,
    String? format,
  }) async {
    return _executeSearch(
      _searchQuery,
      searchVariables(
        query,
        page: page,
        genre: genre,
        year: year,
        status: status,
        format: format,
      ),
    );
  }

  /// Minimal search (0.2.15): only `search` + `type:ANIME` — no
  /// filter args at all, and NO null filter variables are sent. The
  /// simplified retry when the full filtered query returns 0: if
  /// some filter combination makes AniList return empty, this is
  /// the query that proves it.
  Future<
    ({List<Anime> results, bool failed, String? error, int raw, int mapped})
  >
  _searchOnceMinimal(String query, {int page = 1}) async {
    return _executeSearch(_searchQueryMinimal, <String, Object?>{
      'p': page,
      'n': 20,
      'q': query.trim(),
    });
  }

  /// Run one AniList search page and map it. Shared by [_searchOnce]
  /// and [_searchOnceMinimal] so the two queries cannot drift apart
  /// in failure handling.
  Future<
    ({List<Anime> results, bool failed, String? error, int raw, int mapped})
  >
  _executeSearch(String queryString, Map<String, Object?> variables) async {
    late final Map<String, dynamic>? data;
    try {
      data = await _post(queryString, variables);
    } catch (e) {
      return (
        results: <Anime>[],
        failed: true,
        error: _shortSearchError(e),
        raw: 0,
        mapped: 0,
      );
    }
    final List<dynamic>? media =
        (data?['Page'] as Map<String, dynamic>?)?['media'] as List<dynamic>?;
    if (data == null || media == null) {
      // A 200 with no data / no Page is a broken lookup, not a
      // genuine no-match — report it as a failure so the screen
      // shows the "Couldn't reach AniList" banner instead of a
      // bare "0 results".
      return (
        results: <Anime>[],
        failed: true,
        error: 'no data',
        raw: 0,
        mapped: 0,
      );
    }
    final List<Anime> mapped = media
        .map((dynamic e) => animeFromMedia(e as Map<String, dynamic>))
        .whereType<Anime>()
        .toList();
    return (
      results: mapped,
      failed: false,
      error: null,
      raw: media.length,
      mapped: mapped.length,
    );
  }

  /// Short human-readable cause for a search failure, for the
  /// phone-visible diagnostic ("HTTP 403", "rate limited",
  /// "timeout", "network"). Pure.
  static String _shortSearchError(Object e) {
    if (e is AniListException) {
      final String m = e.message;
      if (m.startsWith('AniList HTTP ')) return m.substring('AniList '.length);
      if (m.startsWith('Rate limited')) return 'rate limited';
      return m;
    }
    if (e is TimeoutException) return 'timeout';
    return 'network';
  }

  /// Strip a trailing season marker from a search query (0.2.12):
  /// "Black Clover S2" / "S02" / "Season 2" / "2nd Season" /
  /// "Part 2" → "Black Clover". AniList's fuzzy `search:` and the
  /// local `contains` match both miss on the suffix, and "Black
  /// Clover S2" has no separate AniList entry (one 170-episode
  /// series + an upcoming season entry under the base name). Pure —
  /// unit-tested. Only a TRAILING marker is stripped; a bare
  /// trailing number ("Black Clover 2") is left alone — it can be
  /// a different title.
  static String stripSeasonSuffix(String query) {
    String q = query.trim();
    // "2nd Season" / "3rd Season" (also without the space: "2ndSeason").
    q = q.replaceAll(
      RegExp(r'\s*\d+(?:st|nd|rd|th)\s*Season$', caseSensitive: false),
      '',
    );
    // "Season 2" / "Season2".
    q = q.replaceAll(RegExp(r'\s*Season\s*\d{1,2}$', caseSensitive: false), '');
    // "S2" / "S02" (word-boundary so "Class S2" keeps its meaning…
    // it doesn't: "S2" alone at the end is always a season marker
    // in a search box; "Naruto S2" means season 2 of Naruto).
    q = q.replaceAll(RegExp(r'\s+S\d{1,2}$', caseSensitive: false), '');
    // "Part 2" / "Part2" — e.g. "Attack on Titan Final Season Part 2"
    // is filed under the base title + part, not under "Part 2".
    q = q.replaceAll(RegExp(r'\s*Part\s*\d{1,2}$', caseSensitive: false), '');
    return q.trim();
  }

  static const String _searchQuery =
      r'query($p:Int,$n:Int,$q:String,$g:String,$y:Int,$s:MediaStatus,'
      r'$f:MediaFormat){Page(page:$p,perPage:$n)'
      r'{pageInfo{hasNextPage}media(search:$q,type:ANIME,isAdult:false,'
      r'genre:$g,seasonYear:$y,status:$s,format:$f)'
      r'{id idMal title{romaji english}coverImage{large extraLarge}'
      r' format episodes seasonYear averageScore genres description}}}';

  /// Minimal search query (0.2.15): only `search` + `type:ANIME`.
  /// Same fields as [_searchQuery] so results map identically —
  /// the ONLY difference is the missing filter args (and no null
  /// filter variables sent at all).
  static const String _searchQueryMinimal =
      r'query($p:Int,$n:Int,$q:String){Page(page:$p,perPage:$n)'
      r'{pageInfo{hasNextPage}media(search:$q,type:ANIME)'
      r'{id idMal title{romaji english}coverImage{large extraLarge}'
      r' format episodes seasonYear averageScore genres description}}}';

  /// Variables for [searchAnime]. Pure — unit-tested. Null filter
  /// values are sent as null, which AniList treats as "not set".
  static Map<String, Object?> searchVariables(
    String query, {
    int page = 1,
    String? genre,
    int? year,
    String? status,
    String? format,
  }) {
    return <String, Object?>{
      'p': page,
      'n': 20,
      'q': query.trim(),
      'g': genre,
      'y': year,
      's': status,
      'f': format,
    };
  }

  /// Popular anime movies for the Home MOVIES row (0.2.9): AniList
  /// MOVIE-format entries by popularity, 12 per page. A movie is
  /// one "episode" — the API sometimes reports episodes 0/null, so
  /// those are forced to 1 here (Detail/player treat a movie like
  /// any single-episode title). Empty on any failure — the caller
  /// falls back to the bundled list.
  Future<List<Anime>> fetchMovies() async {
    const String q =
        r'query($p:Int,$n:Int){Page(page:$p,perPage:$n)'
        r'{media(type:ANIME,format:MOVIE,sort:POPULARITY_DESC)'
        r'{id idMal title{romaji english}coverImage{large extraLarge}'
        r' format episodes seasonYear averageScore genres description}}}';
    final Map<String, dynamic>? data = await _postSafe(q, <String, Object?>{
      'p': 1,
      'n': 12,
    });
    final List<dynamic> media =
        (data?['Page'] as Map<String, dynamic>?)?['media'] as List<dynamic>? ??
        <dynamic>[];
    return media
        .map((dynamic e) => animeFromMedia(e as Map<String, dynamic>))
        .whereType<Anime>()
        .map((Anime a) => a.episodeCount <= 0 ? a.copyWith(episodeCount: 1) : a)
        .toList();
  }

  /// One ranked list from AniList (0.2.69) — the Home rows are real
  /// answers now: Trending Now, Popular, Top Rated and Newest each ask
  /// AniList for its own sort order instead of re-sorting a bundled
  /// local list. Empty on any failure, so a row simply hides.
  /// 0.2.6: [season] + [seasonYear] narrow a row to one anime season,
  /// which is how the Home page asks for "Popular This Season".
  Future<List<Anime>> fetchRanked({
    String sort = 'TRENDING_DESC',
    String? format,
    String? status,
    String? season,
    int? seasonYear,
    String? genre,
    int page = 1,
    int limit = 20,
  }) async {
    // 0.2.8: [genre] and [page] are what the Browse tab needs — the
    // site's own catalogue is one long AniList list per sort order
    // ("Popularity" first, as animetsu opens it), narrowed by the
    // filter pills, not a search that needs a word typed first.
    const String q =
        r'query($p:Int,$n:Int,$sort:[MediaSort],$f:MediaFormat,$s:MediaStatus,$season:MediaSeason,$year:Int,$g:String)'
        r'{Page(page:$p,perPage:$n)'
        r'{media(type:ANIME,isAdult:false,sort:$sort,format:$f,status:$s,season:$season,seasonYear:$year,genre:$g)'
        r'{id idMal title{romaji english}coverImage{large extraLarge}'
        r' bannerImage format status episodes seasonYear averageScore'
        r' genres description nextAiringEpisode{episode airingAt}}}}';
    final Map<String, dynamic>? data = await _postSafe(q, <String, Object?>{
      'p': page,
      'n': limit,
      'sort': <String>[sort],
      'f': format,
      's': status,
      'season': season,
      'year': seasonYear,
      'g': genre,
    });
    final List<dynamic> media =
        (data?['Page'] as Map<String, dynamic>?)?['media'] as List<dynamic>? ??
        <dynamic>[];
    return media
        .map((dynamic e) => animeFromMedia(e as Map<String, dynamic>))
        .whereType<Anime>()
        .toList();
  }

  /// 0.2.71 — a random help of titles for the Home preview feed.
  ///
  /// The bottom of Home used to show only the episodes that came out
  /// today, and on a quiet day that was four cards with nothing more
  /// to load. This asks AniList for a RANDOM page of any format (TV,
  /// movie, OVA, ONA, special), at a random sort order, so every open
  /// of the app (and every "more" tap) brings different titles.
  ///
  /// [exclude] holds the AniList ids already on screen, so one visit
  /// never shows the same title twice. Best-effort: empty on failure.
  Future<List<Anime>> fetchRandomBatch({
    int limit = 30,
    Set<int> exclude = const <int>{},
    math.Random? random,
  }) async {
    final math.Random rng = random ?? math.Random();
    const List<String> sorts = <String>[
      'POPULARITY_DESC',
      'TRENDING_DESC',
      'SCORE_DESC',
      'FAVOURITES_DESC',
    ];
    const String q =
        r'query($p:Int,$n:Int,$sort:[MediaSort]){Page(page:$p,perPage:$n)'
        r'{media(type:ANIME,isAdult:false,sort:$sort,'
        r'format_in:[TV,MOVIE,OVA,ONA,SPECIAL])'
        r'{id idMal title{romaji english}coverImage{large extraLarge}'
        r' bannerImage format status episodes seasonYear averageScore'
        r' genres description nextAiringEpisode{episode airingAt}}}}';
    // Deep pages of a popularity list are still real, well-known shows;
    // three attempts because a very deep page can come back empty.
    for (int attempt = 0; attempt < 3; attempt++) {
      final String sort = sorts[rng.nextInt(sorts.length)];
      final int page = 1 + rng.nextInt(40);
      final Map<String, dynamic>? data = await _postSafe(q, <String, Object?>{
        'p': page,
        'n': limit,
        'sort': <String>[sort],
      });
      final List<dynamic> media =
          (data?['Page'] as Map<String, dynamic>?)?['media']
              as List<dynamic>? ??
          <dynamic>[];
      final List<Anime> out = <Anime>[];
      for (final dynamic entry in media) {
        if (entry is! Map<String, dynamic>) continue;
        final Anime? anime = animeFromMedia(entry);
        if (anime == null) continue;
        final int? id = anime.anilistId;
        if (id == null || exclude.contains(id)) continue;
        out.add(anime);
      }
      if (out.isNotEmpty) return out;
    }
    return const <Anime>[];
  }

  /// Per-episode thumbnails for one AniList id (0.2.9): the
  /// `streamingEpisodes` field carries a thumbnail per episode
  /// (titles like "Episode 1"). Returns episode number →
  /// thumbnail URL, only for entries that actually have one.
  /// Empty on any failure — the caller falls back to the anime
  /// poster per episode. [episodeCount] bounds the order-fallback
  /// for unnumbered entries; 0 = no bound.
  Future<Map<int, String>> fetchEpisodeThumbnails(
    int anilistId, {
    int episodeCount = 0,
  }) async {
    const String q =
        r'query($id:Int){Media(id:$id,type:ANIME)'
        r'{streamingEpisodes{title thumbnail url site}}}';
    final Map<String, dynamic>? data = await _postSafe(q, <String, Object?>{
      'id': anilistId,
    });
    final List<dynamic> eps =
        (data?['Media'] as Map<String, dynamic>?)?['streamingEpisodes']
            as List<dynamic>? ??
        <dynamic>[];
    return matchEpisodeThumbnails(
      eps.map((dynamic e) => e as Map<String, dynamic>).toList(),
      episodeCount: episodeCount,
    );
  }

  /// Episode stills for several shows in one go (0.2.33): the
  /// Collection list cards show a frame from the episode the user is
  /// on. AniList has no "many media by id" filter, so this aliases up
  /// to [perRequest] Media lookups into ONE request per chunk (10 is
  /// comfortably inside AniList's query-size limit). Returns
  /// anilist id → (episode number → thumbnail). Best-effort: a failed
  /// chunk is skipped and the caller keeps the cover art.
  Future<Map<int, Map<int, String>>> fetchStillsBatch(
    List<int> anilistIds, {
    int perRequest = 10,
  }) async {
    final Map<int, Map<int, String>> out = <int, Map<int, String>>{};
    final List<int> ids = anilistIds.toSet().toList();
    for (int i = 0; i < ids.length; i += perRequest) {
      final List<int> chunk = ids.sublist(
        i,
        (i + perRequest).clamp(0, ids.length),
      );
      final StringBuffer query = StringBuffer('query{');
      for (int j = 0; j < chunk.length; j++) {
        query.write(
          ' m$j:Media(id:${chunk[j]},type:ANIME)'
          '{id streamingEpisodes{title thumbnail}}',
        );
      }
      query.write('}');
      final Map<String, dynamic>? data = await _postSafe(
        query.toString(),
        <String, Object?>{},
      );
      if (data == null) continue;
      for (int j = 0; j < chunk.length; j++) {
        final Map<String, dynamic>? media =
            data['m$j'] as Map<String, dynamic>?;
        if (media == null) continue;
        final List<dynamic> eps =
            media['streamingEpisodes'] as List<dynamic>? ?? <dynamic>[];
        final Map<int, String> matched = matchEpisodeThumbnails(
          eps.map((dynamic e) => e as Map<String, dynamic>).toList(),
        );
        if (matched.isNotEmpty) out[chunk[j]] = matched;
      }
    }
    return out;
  }

  /// Every entry of a title's family — TV seasons, MOVIE, OVA,
  /// SPECIAL, ONA — in RELEASE order (0.2.33).
  ///
  /// The old selector only walked TV PREQUEL/SEQUEL relations, so a
  /// show whose story continues in a movie, or that has OVAs / specials
  /// between its seasons, never showed them. This walks the relation
  /// graph breadth-first (bounded to [maxRequests] documents), keeps
  /// every anime node of a wanted format, and sorts the whole family by
  /// start date. The entry you opened is always included. Empty when
  /// there is nothing else to show (single-entry family). [failed] is
  /// true when the lookup itself broke (network / rate limit) — Detail
  /// says that instead of pretending the family does not exist.
  ///
  /// 0.2.44: this used to cost ONE REQUEST PER ENTRY, up to 20 on a long
  /// franchise. AniList limits an IP to 30 requests a minute and the
  /// detail page already fires five queries, so opening a couple of
  /// titles in a row rate-limited the walk: entries failed silently and
  /// a family came back half-finished (no movies) or empty — Jujutsu
  /// Kaisen answered "No other seasons" with seven entries in the
  /// database. Each document now carries up to [_familyBatchSize]
  /// entries AND their relatives' relations, so a whole family is one
  /// to four requests; [maxRequests] counts documents.
  Future<({List<SeasonInfo> entries, bool failed})> fetchFamily(
    int anilistId, {
    int maxRequests = 8,
  }) async {
    const Set<String> wanted = <String>{
      'TV',
      'TV_SHORT',
      'MOVIE',
      'OVA',
      'SPECIAL',
      'ONA',
    };
    final Map<int, SeasonInfo> byId = <int, SeasonInfo>{};
    // Relations already in hand, per id — a two-level document brings
    // the relations of every direct relative with it.
    final Map<int, List<FamilyEdge>> edgesOf = <int, List<FamilyEdge>>{};
    final List<int> queue = <int>[anilistId];
    final Set<int> queued = <int>{anilistId};
    final Set<int> expanded = <int>{};
    int requests = 0;
    bool failed = false;

    // Adds one entry's relatives to the family, and follows a chain
    // child straight away when its own relations came back with it.
    void expand(int id) {
      if (!expanded.add(id)) return;
      final List<FamilyEdge>? edges = edgesOf[id];
      if (edges == null) return;
      for (final FamilyEdge edge in edges) {
        final Map<String, dynamic> node = edge.node;
        final int? nodeId = (node['id'] as num?)?.toInt();
        if (nodeId == null) continue;
        final String format = node['format'] as String? ?? '';
        if (!wanted.contains(format)) continue;
        byId.putIfAbsent(nodeId, () => _seasonInfoFromNode(node));
        // 0.2.42: only the straight story chain is walked further. A
        // side story or spin-off belongs to this family, but ITS
        // relations belong to another one — walking through them is how
        // Nisekoimonogatari (a Nisekoi crossover short, linked as
        // OTHER) and other unrelated titles ended up in the list.
        if (!_chainRelations.contains(edge.relation)) continue;
        if (edgesOf.containsKey(nodeId)) {
          expand(nodeId);
        } else if (!queued.contains(nodeId)) {
          queued.add(nodeId);
          queue.add(nodeId);
        }
      }
    }

    while (queue.isNotEmpty && requests < maxRequests) {
      final List<int> batch = <int>[];
      while (queue.isNotEmpty && batch.length < _familyBatchSize) {
        batch.add(queue.removeAt(0));
      }
      requests++;
      final ({Map<int, SeasonInfo> nodes, Map<int, List<FamilyEdge>> edges})
      hops = await _familyHops(batch);
      // A whole document that came back empty is a failed request
      // (network or rate limit), not a title with no relatives.
      if (hops.nodes.isEmpty) failed = true;
      hops.nodes.forEach((int id, SeasonInfo s) {
        // The document also brings back music videos and other formats
        // that are not part of the story.
        if (wanted.contains(s.format)) byId.putIfAbsent(id, () => s);
      });
      hops.edges.forEach((int id, List<FamilyEdge> e) {
        edgesOf[id] = e;
      });
      for (final int id in batch) {
        expand(id);
      }
    }
    if (byId.length < 2) {
      return (entries: <SeasonInfo>[], failed: failed);
    }
    final List<SeasonInfo> all = byId.values.toList()
      ..sort((SeasonInfo a, SeasonInfo b) {
        final int ka = a.sortKey == 0 ? 99999999 : a.sortKey;
        final int kb = b.sortKey == 0 ? 99999999 : b.sortKey;
        if (ka != kb) return ka.compareTo(kb);
        return a.id.compareTo(b.id);
      });
    int tv = 0;
    final List<SeasonInfo> entries = all.map((SeasonInfo s) {
      final bool isTv = s.format == 'TV' || s.format == 'TV_SHORT';
      if (isTv) tv++;
      return SeasonInfo(
        id: s.id,
        title: s.title,
        format: s.format,
        episodes: s.episodes,
        year: s.year,
        coverUrl: s.coverUrl,
        sortKey: s.sortKey,
        tvIndex: isTv ? tv : 0,
        startLabel: s.startLabel,
      );
    }).toList();
    return (entries: entries, failed: false);
  }

  /// Relations that make one franchise: a sequel / prequel / parent
  /// story. Only these are walked further.
  static const Set<String> _chainRelations = <String>{
    'PREQUEL',
    'SEQUEL',
    'PARENT',
  };

  /// Relations that belong to the same family but must never lead the
  /// walk somewhere else (a side story's own relations can point at an
  /// unrelated franchise).
  static const Set<String> _familyRelations = <String>{
    'PREQUEL',
    'SEQUEL',
    'PARENT',
    'SIDE_STORY',
    'SPIN_OFF',
    'ALTERNATIVE',
    'SUMMARY',
    'COMPILATION',
    'FULL_STORY',
  };

  /// How many family entries go into one GraphQL document (0.2.44).
  static const int _familyBatchSize = 8;

  /// The fields a family entry needs — shared by every alias in a
  /// document and by the nodes nested inside `relations`.
  static const String _familyNodeFields =
      'id title{romaji english} format episodes seasonYear '
      'coverImage{large} startDate{year month day}';

  /// An entry's own relations, one level down.
  static const String _familyEdgeFields =
      'relations{edges{relationType node{type $_familyNodeFields}}}';

  /// An entry's relations AND their relations — two levels in one
  /// document, which is what makes a whole family cost one or two
  /// requests instead of one per entry.
  static const String _familyDeepFields =
      'relations{edges{relationType node{type $_familyNodeFields '
      '$_familyEdgeFields}}}';

  /// The family data for up to [ids].length entries in ONE document:
  /// each entry, the anime nodes it is genuinely related to, and their
  /// own relations. `ADAPTATION` (the manga / novel it is based on),
  /// `CHARACTER` (guidebooks) and `OTHER` (crossovers) are dropped —
  /// they are not episodes of this story.
  ///
  /// A deleted or merged id makes AniList reject the WHOLE document
  /// (HTTP 404), which would lose every other entry in the batch, so a
  /// failed batch is asked again in halves. That costs a few requests
  /// only in the rare broken-edge case.
  Future<({Map<int, SeasonInfo> nodes, Map<int, List<FamilyEdge>> edges})>
  _familyHops(List<int> ids) async {
    if (ids.isEmpty) {
      return (nodes: <int, SeasonInfo>{}, edges: <int, List<FamilyEdge>>{});
    }
    final StringBuffer q = StringBuffer('{');
    for (int i = 0; i < ids.length; i++) {
      q.write(
        'm$i:Media(id:${ids[i]},type:ANIME){$_familyNodeFields '
        '$_familyDeepFields}',
      );
    }
    q.write('}');
    final Map<String, dynamic>? data = await _postSafe(
      q.toString(),
      <String, Object?>{},
    );
    if (data == null) {
      if (ids.length == 1) {
        return (nodes: <int, SeasonInfo>{}, edges: <int, List<FamilyEdge>>{});
      }
      final int half = ids.length ~/ 2;
      final ({Map<int, SeasonInfo> nodes, Map<int, List<FamilyEdge>> edges})
      first = await _familyHops(ids.sublist(0, half));
      final ({Map<int, SeasonInfo> nodes, Map<int, List<FamilyEdge>> edges})
      second = await _familyHops(ids.sublist(half));
      return (
        nodes: <int, SeasonInfo>{...first.nodes, ...second.nodes},
        edges: <int, List<FamilyEdge>>{...first.edges, ...second.edges},
      );
    }
    final Map<int, SeasonInfo> nodes = <int, SeasonInfo>{};
    final Map<int, List<FamilyEdge>> edges = <int, List<FamilyEdge>>{};
    for (int i = 0; i < ids.length; i++) {
      final Map<String, dynamic>? media = data['m$i'] as Map<String, dynamic>?;
      if (media == null) continue;
      nodes[ids[i]] = _seasonInfoFromNode(media);
      final List<FamilyEdge> direct = _familyEdges(media);
      edges[ids[i]] = direct;
      for (final FamilyEdge edge in direct) {
        final Map<String, dynamic> node = edge.node;
        final int? id = (node['id'] as num?)?.toInt();
        if (id == null) continue;
        nodes.putIfAbsent(id, () => _seasonInfoFromNode(node));
        // Two levels deep: the relative's own relations came back with
        // it, so its children are known without another request.
        final List<FamilyEdge> direct2 = _familyEdges(node);
        edges.putIfAbsent(id, () => direct2);
        for (final FamilyEdge deep in direct2) {
          final int? deepId = (deep.node['id'] as num?)?.toInt();
          if (deepId == null) continue;
          nodes.putIfAbsent(deepId, () => _seasonInfoFromNode(deep.node));
        }
      }
    }
    return (nodes: nodes, edges: edges);
  }

  static List<FamilyEdge> _familyEdges(Map<String, dynamic> media) {
    final List<dynamic> edges =
        (media['relations'] as Map<String, dynamic>?)?['edges']
            as List<dynamic>? ??
        <dynamic>[];
    final List<FamilyEdge> out = <FamilyEdge>[];
    for (final dynamic raw in edges) {
      final Map<String, dynamic> edge = raw as Map<String, dynamic>;
      final String relation = (edge['relationType'] as String?) ?? '';
      if (!_familyRelations.contains(relation)) continue;
      final Map<String, dynamic>? node = edge['node'] as Map<String, dynamic>?;
      if (node == null) continue;
      final String? type = node['type'] as String?;
      if (type != null && type != 'ANIME') continue;
      out.add((node: node, relation: relation));
    }
    return out;
  }

  /// One family entry from a GraphQL media node. [sortKey] is yyyymmdd
  /// (release order); 0 = no start date known (sorted last).
  static SeasonInfo _seasonInfoFromNode(Map<String, dynamic> node) {
    final Map<String, dynamic>? start =
        node['startDate'] as Map<String, dynamic>?;
    final int year = (start?['year'] as num?)?.toInt() ?? 0;
    final int month = (start?['month'] as num?)?.toInt() ?? 0;
    final int day = (start?['day'] as num?)?.toInt() ?? 0;
    return SeasonInfo(
      id: (node['id'] as num).toInt(),
      title: preferredTitle(node['title'] as Map<String, dynamic>?),
      format: node['format'] as String? ?? '',
      episodes: (node['episodes'] as num?)?.toInt() ?? 0,
      year: year > 0 ? year : (node['seasonYear'] as num?)?.toInt(),
      coverUrl:
          (node['coverImage'] as Map<String, dynamic>?)?['large'] as String?,
      sortKey: year > 0
          ? year * 10000 + (month > 0 ? month : 12) * 100 + (day > 0 ? day : 28)
          : 0,
      startLabel: _dateLabel(year, month, day),
    );
  }

  static const List<String> _kMonths = <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  /// "Jul 3, 2009" / "Mar 2016" / "2009" / "" — only what AniList
  /// actually knows, never a padded fallback. Pure.
  static String _dateLabel(int year, int month, int day) {
    if (year <= 0) return '';
    if (month < 1 || month > 12) return '$year';
    final String m = _kMonths[month - 1];
    if (day < 1) return '$m $year';
    return '$m $day, $year';
  }

  /// Match AniList `streamingEpisodes` entries to episode numbers.
  /// Pure — unit-tested. Numbered titles ("Episode 1", "Ep. 12",
  /// "12") map to that number; unnumbered entries fill the lowest
  /// unclaimed episode numbers in list order (AniList usually
  /// returns them in episode order). Entries without a thumbnail
  /// are skipped (→ null, poster fallback); out-of-range numbers
  /// are ignored; the first entry wins a duplicate number.
  static Map<int, String> matchEpisodeThumbnails(
    List<Map<String, dynamic>> streaming, {
    int episodeCount = 0,
  }) {
    final Map<int, String> byNumber = <int, String>{};
    final List<String> unnumbered = <String>[];
    for (final Map<String, dynamic> entry in streaming) {
      final String? thumb = entry['thumbnail'] as String?;
      if (thumb == null || thumb.isEmpty) continue;
      final int? number = _episodeNumberFromTitle(
        entry['title'] as String? ?? '',
      );
      if (number != null && number > 0) {
        if (episodeCount > 0 && number > episodeCount) continue;
        byNumber.putIfAbsent(number, () => thumb);
      } else {
        unnumbered.add(thumb);
      }
    }
    if (unnumbered.isNotEmpty && episodeCount > 0) {
      int next = 1;
      for (final String thumb in unnumbered) {
        while (next <= episodeCount && byNumber.containsKey(next)) {
          next++;
        }
        if (next > episodeCount) break;
        byNumber[next] = thumb;
        next++;
      }
    }
    return byNumber;
  }

  /// "Episode 1" → 1, "Ep. 12" → 12, "12" → 12, anything else → null.
  static int? _episodeNumberFromTitle(String title) {
    final RegExpMatch? m = RegExp(
      r'(?:episode|ep\.?)\s*(\d+)',
      caseSensitive: false,
    ).firstMatch(title);
    if (m != null) return int.tryParse(m.group(1)!);
    return int.tryParse(title.trim());
  }

  /// Full detail for one AniList id (includes idMal, episode count rule
  /// inputs, banner). Returns null when the id is unknown.
  Future<Anime?> mediaById(int anilistId) async {
    final String q =
        '{Media(id:$anilistId,type:ANIME){id idMal title{romaji english native}'
        ' coverImage{large extraLarge} bannerImage description status episodes'
        ' nextAiringEpisode{episode airingAt} genres seasonYear format averageScore}}';
    final Map<String, dynamic>? data = await _post(q, <String, Object?>{});
    final Map<String, dynamic>? media = data?['Media'] as Map<String, dynamic>?;
    if (media == null) return null;
    return animeFromMedia(media);
  }

  /// Extra facts for the detail page's overview (0.2.35) — banner art,
  /// status, format, duration, studios, favourite / member counts.
  /// Alongside [statsFor] (the likes / dislikes / views card) this is
  /// everything AniList can tell the page about one entry. Null on any
  /// failure — the page simply shows fewer facts.
  Future<MediaDetails?> mediaDetails(int anilistId) async {
    // 0.2.37: the overview tab now shows the whole fact sheet the
    // reference sites show (start / end / season / source / country /
    // native title / synonyms) plus the trailer id and the full studio
    // list — all fields on the media node we already fetch.
    final String q =
        '{Media(id:$anilistId,type:ANIME){bannerImage status format source'
        ' duration favourites popularity meanScore episodes hashtag'
        ' countryOfOrigin synonyms season seasonYear'
        ' title{native romaji english}'
        ' trailer{id site}'
        ' startDate{year month day} endDate{year month day}'
        ' studios(isMain:true){nodes{name}} genres averageScore}}';
    final Map<String, dynamic>? data = await _postSafe(
      q,
      const <String, Object?>{},
    );
    final Map<String, dynamic>? media = data?['Media'] as Map<String, dynamic>?;
    return media == null ? null : MediaDetails.fromMedia(media);
  }

  /// 0.2.20: THE ANIME PAGE IN ONE REQUEST.
  ///
  /// The page used to ask AniList five separate times — the media entry,
  /// the overview facts, the stats, the characters / staff and "more like
  /// this" — behind a two-request queue. On a phone that was six waits in
  /// a row, which is why the banner, trailer, cast and related blocks sat
  /// grey until the user left the page and came back (the answers were
  /// only cached by then).
  ///
  /// One GraphQL query now carries every one of those fields. A single
  /// round trip, cached on disk like the rest, so the page paints whole.
  /// Null on failure — the caller falls back to the separate requests.
  Future<MediaBundle?> detailBundle(int anilistId) async {
    final String q =
        '{Media(id:$anilistId,type:ANIME){'
        'id idMal title{romaji english native} coverImage{large extraLarge}'
        ' bannerImage description status episodes format genres seasonYear'
        ' averageScore nextAiringEpisode{episode airingAt}'
        ' source duration favourites popularity meanScore hashtag'
        ' countryOfOrigin synonyms season'
        ' startDate{year month day} endDate{year month day}'
        ' trailer{id site} studios(isMain:true){nodes{name}}'
        ' stats{scoreDistribution{score amount}'
        ' statusDistribution{status amount}}'
        ' characters(sort:[ROLE,RELEVANCE],perPage:14){edges{role'
        ' node{name{full} image{large}}'
        ' voiceActors(language:JAPANESE){name{full} image{large} languageV2}'
        ' voiceActorsEnglish: voiceActors(language:ENGLISH)'
        ' {name{full} image{large}}}}'
        ' staff(perPage:14){edges{role node{name{full} image{large}}}}'
        ' recommendations(sort:RATING_DESC,perPage:12){nodes{rating'
        ' mediaRecommendation{id idMal title{romaji english native}'
        ' coverImage{large extraLarge} bannerImage description status'
        ' episodes seasonYear format averageScore genres'
        ' nextAiringEpisode{episode airingAt}}}}}}';
    final Map<String, dynamic>? data = await _postSafe(
      q,
      const <String, Object?>{},
    );
    final Map<String, dynamic>? media = data?['Media'] as Map<String, dynamic>?;
    if (media == null) return null;
    return MediaBundle(
      anime: animeFromMedia(media),
      details: MediaDetails.fromMedia(media),
      stats: AnimeStats.fromMedia(media),
      people: MediaPeople.fromMedia(media),
      similar: recommendationsFromMedia(media, excludeId: anilistId),
    );
  }

  /// Characters and staff for the overview tab (0.2.37). A separate
  /// request from [mediaDetails] on purpose: the people connection is
  /// the one part of the AniList schema that changes shape between
  /// versions, so if it ever fails the rest of the page is unaffected.
  /// Null on any failure.
  Future<MediaPeople?> peopleFor(int anilistId) async {
    final String q =
        '{Media(id:$anilistId,type:ANIME){'
        ' characters(sort:[ROLE,RELEVANCE],perPage:14){edges{role'
        ' node{name{full} image{large}}'
        ' voiceActors(language:JAPANESE){name{full} image{large}'
        ' languageV2}'
        ' voiceActorsEnglish: voiceActors(language:ENGLISH)'
        ' {name{full} image{large}}}}'
        ' staff(perPage:14){edges{role node{name{full} image{large}}}}}}';
    final Map<String, dynamic>? data = await _postSafe(
      q,
      const <String, Object?>{},
    );
    final Map<String, dynamic>? media = data?['Media'] as Map<String, dynamic>?;
    return media == null ? null : MediaPeople.fromMedia(media);
  }

  /// The stats block on the detail page (0.2.36): AniList's own
  /// numbers — favourites, popularity and the full score
  /// distribution — instead of a second service. One public GraphQL
  /// query, no key. Null on any failure, so the card simply hides.
  Future<AnimeStats?> statsFor(int anilistId) async {
    final String q =
        '{Media(id:$anilistId,type:ANIME){favourites popularity'
        ' averageScore meanScore trending'
        ' stats{scoreDistribution{score amount}'
        ' statusDistribution{status amount}}}}';
    final Map<String, dynamic>? data = await _postSafe(
      q,
      const <String, Object?>{},
    );
    final Map<String, dynamic>? media = data?['Media'] as Map<String, dynamic>?;
    return media == null ? null : AnimeStats.fromMedia(media);
  }

  /// "More like this" (0.2.35): AniList's own recommendations for one
  /// entry, best-rated first, without the entry itself and without
  /// duplicates. Empty on failure — the section then falls back to
  /// [similarByGenre], and stays hidden if that is empty too.
  Future<List<Anime>> recommendationsFor(
    int anilistId, {
    int limit = 12,
  }) async {
    final String q =
        '{Media(id:$anilistId,type:ANIME){'
        'recommendations(sort:RATING_DESC,perPage:$limit){nodes{rating '
        'mediaRecommendation{id idMal title{romaji english native}'
        ' coverImage{large extraLarge} bannerImage description status'
        ' episodes seasonYear format averageScore genres'
        ' nextAiringEpisode{episode airingAt}}}}}}';
    final Map<String, dynamic>? data = await _postSafe(
      q,
      const <String, Object?>{},
    );
    final Map<String, dynamic>? media = data?['Media'] as Map<String, dynamic>?;
    return media == null
        ? <Anime>[]
        : recommendationsFromMedia(media, excludeId: anilistId, limit: limit);
  }

  /// The `recommendations` connection of one media node, mapped to
  /// [Anime]. Shared by [recommendationsFor] and [detailBundle] (0.2.20)
  /// so both read the same rules: downvoted entries are skipped, the
  /// title itself never appears, and no title is listed twice.
  static List<Anime> recommendationsFromMedia(
    Map<String, dynamic> media, {
    int excludeId = 0,
    int limit = 12,
  }) {
    final List<dynamic> nodes =
        ((media['recommendations'] as Map<String, dynamic>?)?['nodes']
            as List<dynamic>?) ??
        <dynamic>[];
    final Set<int> seen = <int>{excludeId};
    final List<Anime> out = <Anime>[];
    for (final dynamic raw in nodes) {
      if (raw is! Map<String, dynamic>) continue;
      // MAL / AniList downvotes arrive as -1 — never recommend those.
      final int rating = (raw['rating'] as num?)?.toInt() ?? 0;
      if (rating < 0) continue;
      final Map<String, dynamic>? rec =
          raw['mediaRecommendation'] as Map<String, dynamic>?;
      if (rec == null) continue;
      final int? id = (rec['id'] as num?)?.toInt();
      if (id == null || !seen.add(id)) continue;
      final Anime? mapped = animeFromMedia(rec);
      if (mapped == null) continue;
      out.add(mapped);
      if (out.length >= limit) break;
    }
    return out;
  }

  /// Genre fallback for "More like this" when AniList has no
  /// recommendations for an entry: the most popular anime in the same
  /// genres, minus the entry itself. Empty on failure.
  Future<List<Anime>> similarByGenre(
    List<String> genres, {
    int excludeId = 0,
    int limit = 12,
  }) async {
    if (genres.isEmpty) return <Anime>[];
    const String q =
        r'query($genres:[String],$perPage:Int){Page(page:1,perPage:$perPage){'
        r'media(genre_in:$genres,type:ANIME,isAdult:false,'
        r'sort:POPULARITY_DESC){id idMal title{romaji english native}'
        r' coverImage{large extraLarge} bannerImage description status'
        r' episodes seasonYear format averageScore genres'
        r' nextAiringEpisode{episode airingAt}}}}';
    final Map<String, dynamic>? data = await _postSafe(q, <String, Object?>{
      'genres': genres.take(3).toList(),
      'perPage': limit + 1,
    });
    final List<dynamic> media =
        ((data?['Page'] as Map<String, dynamic>?)?['media']
            as List<dynamic>?) ??
        <dynamic>[];
    final List<Anime> out = <Anime>[];
    for (final dynamic raw in media) {
      if (raw is! Map<String, dynamic>) continue;
      if ((raw['id'] as num?)?.toInt() == excludeId) continue;
      final Anime? mapped = animeFromMedia(raw);
      if (mapped == null) continue;
      out.add(mapped);
      if (out.length >= limit) break;
    }
    return out;
  }

  /// Title variants + year + format for one AniList id (0.2.12):
  /// the title matchers need romaji/english/native together
  /// (animeFromMedia keeps only the preferred title) plus the year
  /// and format to tell Naruto (2002) from Shippuuden (2007) and
  /// Boruto (2017). Null on any failure — the caller treats it as
  /// "match on the catalogue title alone".
  Future<AnilistIdentity?> mediaIdentity(int anilistId) async {
    const String q =
        r'query($id:Int){Media(id:$id,type:ANIME){title{romaji english native}'
        r' seasonYear format episodes status}}';
    final Map<String, dynamic>? data = await _postSafe(q, <String, Object?>{
      'id': anilistId,
    });
    final Map<String, dynamic>? media = data?['Media'] as Map<String, dynamic>?;
    if (media == null) return null;
    final Map<String, dynamic>? t = media['title'] as Map<String, dynamic>?;
    final List<String> titles = <String?>[
      t?['romaji'] as String?,
      t?['english'] as String?,
      t?['native'] as String?,
    ].whereType<String>().where((String s) => s.isNotEmpty).toList();
    if (titles.isEmpty) return null;
    return AnilistIdentity(
      titles: titles,
      year: (media['seasonYear'] as num?)?.toInt(),
      format: media['format'] as String?,
      episodes: (media['episodes'] as num?)?.toInt(),
      status: media['status'] as String?,
    );
  }

  /// Season chain for an anime (0.2.8): seasons are separate AniList
  /// entries linked by SEQUEL/PREQUEL relations (e.g. My Hero Academia
  /// S1 → S2 → S3…). Walks the relations both ways from [anilistId]
  /// and returns the ordered chain, current entry included. Only TV /
  /// TV_SHORT entries with at least one episode count as seasons
  /// (movies, specials, OVAs are not seasons). Returns an empty list
  /// on any failure — the detail screen then shows no selector and
  /// the episode list stays as-is. Each hop is one public GraphQL
  /// query; the walk caps at 12 hops per direction.
  Future<List<SeasonInfo>> fetchSeasons(int anilistId) async {
    try {
      final Map<int, SeasonNode> byId = <int, SeasonNode>{};
      // Walk PREQUELs back to the first season, then SEQUELs forward.
      int? current = anilistId;
      int hops = 0;
      while (current != null && hops < 12 && !byId.containsKey(current)) {
        final SeasonNode? node = await _seasonRelations(current);
        if (node == null) break;
        byId[current] = node;
        current = node.prequelId;
        hops++;
      }
      final List<int> ordered = <int>[];
      int? first = anilistId;
      while (byId[first]?.prequelId != null) {
        first = byId[first]!.prequelId;
      }
      current = first;
      hops = 0;
      while (current != null && hops < 12) {
        final SeasonNode? node = byId[current];
        if (node == null) {
          final SeasonNode? fetched = await _seasonRelations(current);
          if (fetched == null) break;
          byId[current] = fetched;
        }
        ordered.add(current);
        current = byId[current]!.sequelId;
        hops++;
      }
      return buildSeasonChain(anilistId, byId);
    } catch (_) {
      return <SeasonInfo>[];
    }
  }

  /// One hop of the season walk: this entry's own season info plus
  /// the ids of its TV PREQUEL / SEQUEL neighbours (null when none).
  /// Null on any failure (the caller treats it as the end of the chain).
  Future<SeasonNode?> _seasonRelations(int anilistId) async {
    final String q =
        '{Media(id:$anilistId,type:ANIME){id title{romaji english} format'
        ' episodes seasonYear relations{edges{relationType node{id'
        ' title{romaji english} format episodes seasonYear}}}}}';
    final Map<String, dynamic>? data = await _postSafe(q, <String, Object?>{});
    final Map<String, dynamic>? media = data?['Media'] as Map<String, dynamic>?;
    if (media == null) return null;
    final Map<String, dynamic>? title = media['title'] as Map<String, dynamic>?;
    final String name = preferredTitle(title);
    final String format = media['format'] as String? ?? '';
    final int episodes = (media['episodes'] as num?)?.toInt() ?? 0;
    final int? year = (media['seasonYear'] as num?)?.toInt();
    int? prequelId;
    int? sequelId;
    final List<dynamic> edges =
        (media['relations'] as Map<String, dynamic>?)?['edges']
            as List<dynamic>? ??
        <dynamic>[];
    for (final dynamic edge in edges) {
      final Map<String, dynamic> e = edge as Map<String, dynamic>;
      final Map<String, dynamic>? node = e['node'] as Map<String, dynamic>?;
      if (node == null) continue;
      // Record the neighbour whatever its format: a movie can sit
      // between two TV seasons in the relation graph, and the walk
      // passes through it — buildSeasonChain drops non-TV entries
      // from the displayed chain.
      final int? nodeId = (node['id'] as num?)?.toInt();
      if (nodeId == null) continue;
      if (e['relationType'] == 'PREQUEL') {
        prequelId ??= nodeId;
      } else if (e['relationType'] == 'SEQUEL') {
        sequelId ??= nodeId;
      }
    }
    return SeasonNode(
      info: SeasonInfo(
        id: (media['id'] as num).toInt(),
        title: name,
        format: format,
        episodes: episodes,
        year: year,
      ),
      prequelId: prequelId,
      sequelId: sequelId,
    );
  }

  /// Order a walked season map into the chain, current entry included.
  /// Pure — unit-tested. Entries that are not TV seasons or have no
  /// episodes are dropped; a chain of fewer than two entries means
  /// "no selector" (the caller shows nothing).
  static List<SeasonInfo> buildSeasonChain(
    int currentId,
    Map<int, SeasonNode> byId,
  ) {
    int? first = currentId;
    final Set<int> seen = <int>{};
    while (byId[first]?.prequelId != null && !seen.contains(first)) {
      seen.add(first!);
      first = byId[first]!.prequelId;
    }
    final List<SeasonInfo> chain = <SeasonInfo>[];
    int? id = first;
    seen.clear();
    while (id != null && !seen.contains(id)) {
      seen.add(id);
      final SeasonNode? node = byId[id];
      if (node == null) break;
      final SeasonInfo info = node.info;
      if ((info.format == 'TV' || info.format == 'TV_SHORT') &&
          info.episodes > 0) {
        chain.add(info);
      }
      id = node.sequelId;
    }
    if (chain.length < 2) return <SeasonInfo>[];
    return chain;
  }

  /// Resolve an AniList id for a catalogue title (titles without a
  /// stored anilistId). Normalized exact match first, then a contains
  /// match, else the first result. Null when nothing matches.
  /// 0.2.25: a title resolved once is remembered for the whole session,
  /// so the second visit to a catalogue / Continue Watching title skips
  /// the search request entirely (it used to be two round trips in a
  /// row before the page could even start: find the id, then ask).
  static final Map<String, int> _resolvedIds = <String, int>{};

  Future<int?> resolveId(String title) async {
    final String rememberedKey = normalizeTitle(title);
    final int? remembered = _resolvedIds[rememberedKey];
    if (remembered != null) return remembered;
    final List<Anime> results = await searchAnime(title);
    if (results.isEmpty) return null;
    final String norm = normalizeTitle(title);
    for (final Anime a in results) {
      if (normalizeTitle(a.title) == norm && a.anilistId != null) {
        _resolvedIds[rememberedKey] = a.anilistId!;
        return a.anilistId;
      }
    }
    for (final Anime a in results) {
      final String n = normalizeTitle(a.title);
      if ((n.contains(norm) || norm.contains(n)) && a.anilistId != null) {
        _resolvedIds[rememberedKey] = a.anilistId!;
        return a.anilistId;
      }
    }
    final int? first = results.first.anilistId;
    if (first != null) _resolvedIds[rememberedKey] = first;
    return first;
  }

  /// Like [resolveId] but honest about WHY it failed (0.2.12): the
  /// resolvers show a different message when AniList itself could
  /// not be reached (network / rate limit) than when the title
  /// genuinely has no AniList entry. [lookupFailed] is true only
  /// when the GraphQL call threw; `id` is null in both failure
  /// cases. Uses [_post] (throwing) instead of [searchAnime]'s
  /// swallowing [_postSafe], so a dead network is visible.
  Future<({int? id, bool lookupFailed})> resolveIdDetailed(String title) async {
    late final Map<String, dynamic>? data;
    try {
      data = await _post(_searchQuery, searchVariables(title));
    } catch (_) {
      return (id: null, lookupFailed: true);
    }
    final List<dynamic> media =
        (data?['Page'] as Map<String, dynamic>?)?['media'] as List<dynamic>? ??
        <dynamic>[];
    final List<Anime> results = media
        .map((dynamic e) => animeFromMedia(e as Map<String, dynamic>))
        .whereType<Anime>()
        .toList();
    if (results.isEmpty) return (id: null, lookupFailed: false);
    final String norm = normalizeTitle(title);
    for (final Anime a in results) {
      if (normalizeTitle(a.title) == norm && a.anilistId != null) {
        return (id: a.anilistId, lookupFailed: false);
      }
    }
    for (final Anime a in results) {
      final String n = normalizeTitle(a.title);
      if ((n.contains(norm) || norm.contains(n)) && a.anilistId != null) {
        return (id: a.anilistId, lookupFailed: false);
      }
    }
    return (id: results.first.anilistId, lookupFailed: false);
  }

  /// Logged-in viewer (name + id). Throws on 401 / network failure.
  /// 0.2.45: the profile card data behind Settings — the viewer's
  /// picture and banner, exactly what AniList shows on its own profile.
  /// Null on any failure (a missing avatar must never break Settings).
  Future<({String name, String? avatar, String? banner})?> viewerProfile(
    String token,
  ) async {
    const String q = '{Viewer{name avatar{large} bannerImage}}';
    try {
      final Map<String, dynamic>? data = await _post(
        q,
        const <String, Object?>{},
        token: token,
      );
      final Map<String, dynamic>? viewer =
          data?['Viewer'] as Map<String, dynamic>?;
      if (viewer == null) return null;
      return (
        name: viewer['name'] as String? ?? 'AniList user',
        avatar:
            (viewer['avatar'] as Map<String, dynamic>?)?['large'] as String?,
        banner: viewer['bannerImage'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  Future<({int id, String name})> viewer(String token) async {
    const String q = '{Viewer{id name}}';
    final Map<String, dynamic>? data = await _post(
      q,
      <String, Object?>{},
      token: token,
    );
    final Map<String, dynamic>? viewer =
        data?['Viewer'] as Map<String, dynamic>?;
    if (viewer == null) throw const AniListException('No viewer in response');
    return (
      id: (viewer['id'] as num).toInt(),
      name: viewer['name'] as String? ?? 'AniList user',
    );
  }

  /// Push a Collection status to the user's AniList list
  /// ('CURRENT' | 'COMPLETED' | 'PLANNING'). [progress] is the
  /// episode number just finished (0.2.11) — when given, the
  /// mutation also sets the entry's progress, so AniList shows
  /// e.g. 5/12 instead of just "Watching". Best-effort: failures are
  /// swallowed so a list tap never breaks the local Collection.
  Future<bool> saveListEntry(
    String token,
    int mediaId,
    String anilistStatus, {
    int? progress,
  }) async {
    final String mutation = progress == null
        ? r'mutation($id:Int,$status:MediaListStatus){SaveMediaListEntry'
              r'(mediaId:$id,status:$status){id status}}'
        : r'mutation($id:Int,$status:MediaListStatus,$p:Int)'
              r'{SaveMediaListEntry(mediaId:$id,status:$status,progress:$p)'
              r'{id status progress}}';
    final Map<String, Object?> variables = <String, Object?>{
      'id': mediaId,
      'status': anilistStatus,
    };
    if (progress != null) variables['p'] = progress;
    try {
      await _post(mutation, variables, token: token);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// One entry of the user's AniList list: the title, its AniList
  /// list status, and the episode progress (0 = not started).
  static List<AnilistListEntry> parseUserListEntries(
    Map<String, dynamic> data,
  ) {
    final List<AnilistListEntry> out = <AnilistListEntry>[];
    final Map<String, dynamic>? collection =
        data['MediaListCollection'] as Map<String, dynamic>?;
    final List<dynamic> lists =
        collection?['lists'] as List<dynamic>? ?? <dynamic>[];
    for (final dynamic list in lists) {
      final List<dynamic> entries =
          (list as Map<String, dynamic>)['entries'] as List<dynamic>? ??
          <dynamic>[];
      for (final dynamic e in entries) {
        final Map<String, dynamic> entry = e as Map<String, dynamic>;
        final Map<String, dynamic>? media =
            entry['media'] as Map<String, dynamic>?;
        if (media == null) continue;
        final Anime? anime = animeFromMedia(media);
        if (anime == null) continue;
        final String status = entry['status'] as String? ?? '';
        if (status.isEmpty) continue;
        out.add((
          anime: anime,
          status: status,
          progress: (entry['progress'] as num?)?.toInt() ?? 0,
        ));
      }
    }
    return out;
  }

  /// Fetch the user's WHOLE AniList list (0.2.32) — every status,
  /// PAUSED and DROPPED included, so Collection can show the complete
  /// library instead of only the three active lists. Returns the
  /// parsed entries; empty on any failure (best-effort, never throws).
  Future<List<AnilistListEntry>> fetchUserList(String token) async {
    try {
      final ({int id, String name}) me = await viewer(token);
      const String q =
          r'query($u:Int){MediaListCollection(userId:$u,type:ANIME)'
          r'{lists{entries{'
          r'status progress media{id idMal title{romaji english native}'
          r'coverImage{large extraLarge}format episodes seasonYear'
          r'averageScore genres description status countryOfOrigin}}}}';
      final Map<String, dynamic>? data = await _post(q, <String, Object?>{
        'u': me.id,
      }, token: token);
      if (data == null) return <AnilistListEntry>[];
      return parseUserListEntries(data);
    } catch (_) {
      return <AnilistListEntry>[];
    }
  }

  /// 0.2.17: Format / Status / Country for titles whose list entry came
  /// without them. MAL reports no country of origin at all, and the
  /// bundled catalogue carries neither format nor status, so My List's
  /// filter sheet could only offer Genre and Year. Ids are looked up in
  /// batches of 50 — one request each — and matched by AniList id or
  /// MAL id. Best-effort: an empty list on any failure, never throws.
  Future<List<MediaMeta>> mediaMeta({
    List<int> ids = const <int>[],
    List<int> malIds = const <int>[],
  }) async {
    final List<MediaMeta> out = <MediaMeta>[];
    final Map<String, List<int>> byArgument = <String, List<int>>{
      'id_in': ids,
      'idMal_in': malIds,
    };
    for (final MapEntry<String, List<int>> axis in byArgument.entries) {
      if (axis.value.isEmpty) continue;
      for (int i = 0; i < axis.value.length; i += 50) {
        final int end = i + 50 < axis.value.length ? i + 50 : axis.value.length;
        final List<int> chunk = axis.value.sublist(i, end);
        final Map<String, dynamic>? data = await _postSafe(
          'query(\$ids:[Int]){Page(perPage:50){media(${axis.key}:\$ids,'
          'type:ANIME){id idMal format status countryOfOrigin}}}',
          <String, Object?>{'ids': chunk},
        );
        final List<dynamic> media =
            (data?['Page'] as Map<String, dynamic>?)?['media']
                as List<dynamic>? ??
            <dynamic>[];
        for (final dynamic raw in media) {
          if (raw is! Map<String, dynamic>) continue;
          out.add((
            id: (raw['id'] as num?)?.toInt() ?? 0,
            malId: (raw['idMal'] as num?)?.toInt() ?? 0,
            format: (raw['format'] as String?) ?? '',
            status: (raw['status'] as String?) ?? '',
            country: (raw['countryOfOrigin'] as String?) ?? '',
          ));
        }
      }
    }
    return out;
  }

  /// Run a raw GraphQL query (feature services, e.g. airing).
  /// Returns decoded `data`, or null on any failure — never throws.
  Future<Map<String, dynamic>?> queryGraphQL(
    String query,
    Map<String, Object?> variables, {
    String? token,
  }) async {
    if (token == null) return _postSafe(query, variables);
    try {
      return await _post(query, variables, token: token);
    } catch (_) {
      return null;
    }
  }

  /// Search must never throw: on any failure (rate limit, network,
  /// bad body) it returns an empty list and the search screen falls
  /// back to the local catalogue.
  Future<Map<String, dynamic>?> _postSafe(
    String query,
    Map<String, Object?> variables,
  ) async {
    try {
      return await _post(query, variables);
    } on AniListException catch (e) {
      // 0.2.49: a rate limit is waited out by the QUEUE (shared
      // cooldown), not by a private sleep per caller. Prefer the stale
      // copy of this exact query — an old characters block beats an
      // empty one — and only then retry once through the queue.
      if (!e.message.contains('Rate limited')) return null;
      final Map<String, dynamic>? old = _stale[_cacheKey(query, variables)];
      if (old != null) return old;
      try {
        return await _post(query, variables);
      } catch (_) {
        return null;
      }
    } catch (_) {
      return null;
    }
  }

  /// 0.2.40: public reads are cached for ten minutes.
  ///
  /// The detail page fires five queries at once (media, people, stats,
  /// recommendations, thumbnails) and AniList allows only 30 requests a
  /// minute — a second title opened in the same minute used to get a
  /// 429, which [_postSafe] turns into a null, so characters / staff /
  /// stats just silently vanished. A cache in front of the socket makes
  /// re-opening a title instant and leaves rate-limit room for the next
  /// one. Keyed by query + variables; user-token calls are never cached.
  final Map<String, _AniListCacheEntry> _cache = <String, _AniListCacheEntry>{};
  static const Duration _cacheTtl = Duration(minutes: 30);
  static const int _cacheMaxEntries = 120;

  /// 0.2.62: the same answers, but kept on DISK so a fresh launch does
  /// not have to ask AniList for the home rows, the family chain, the
  /// stats and the stills all over again. Inside this window a stored
  /// answer is served with no network; past it the stored answer is
  /// still painted immediately and refreshed behind the screen.
  static const Duration _diskFreshFor = Duration(minutes: 10);
  static JsonDiskCache? _disk;
  static bool _diskOpening = false;

  /// Bring the on-disk response cache up. Called once from `main` on a
  /// background task — nothing waits for it, and every query simply
  /// runs without it until it is ready.
  static Future<void> attachDiskCache() async {
    if (_disk != null || _diskOpening) return;
    _diskOpening = true;
    try {
      final JsonDiskCache? disk = await JsonDiskCache.open(
        'anilist',
        maxEntries: 180,
      );
      disk?.useFormat('v1');
      _disk = disk;
    } finally {
      _diskOpening = false;
    }
  }

  /// 0.2.49: the rate-limit fix. Every screen used to fire its AniList
  /// queries at the same moment; AniList answered 429, each request then
  /// slept through its own 2 s + 4 s retries, and the blocks that gave up
  /// silently vanished — the "takes forever / things don't load" report.
  /// Two things now hold the whole app to a sane pace:
  ///  * ONE request is in flight at a time, with a short gap between
  ///    them ([_minGap]), so a burst can never look like abuse;
  ///  * a 429 sets a SHARED cooldown ([_cooldownUntil]) that every
  ///    queued request waits out, instead of each one burning its own
  ///    retries.
  /// Identical queries already in flight are shared ([_inFlight]), so
  /// opening a title twice costs one request, not two.
  /// 0.2.72: a small pause after each answer, so a page never fires
  /// fifty calls at the same moment.
  static const Duration _minGap = Duration(milliseconds: 20);

  /// 0.2.50: more than one request may be in flight. One lane made a
  /// detail page wait ~7 s for its six blocks; the shared cooldown
  /// (below) still prevents a burst from turning into a 429 storm.
  /// 0.2.20: four lanes — the anime page asks once (see
  /// [detailBundle]), so the extra lanes serve the rows beside it.
  /// 0.2.25: eight, not four. The detail page asks for its bundle, the
  /// family chain, the next-season check and the episode stills at the
  /// same moment; at four lanes the last two waited a full round trip
  /// behind the first two (the grey blocks that filled in one by one).
  /// A 429 still sets the shared cooldown below, so the extra lanes
  /// cannot turn into a rate-limit storm.
  static const int _maxConcurrent = 6;

  /// 0.2.72: THE limit. AniList allows 30 requests a minute (fewer while
  /// it is busy). The app used to spend that allowance on guesses — a
  /// dozen detail pages pre-loading at launch, ten "For You" queries in
  /// a row — so the request the user was actually waiting for came back
  /// 429, waited out the shared cooldown, and the blocks on screen
  /// arrived a minute late. That is why leaving the page and coming
  /// back showed them: by then the answer was cached. Requests are now
  /// paced to 24 a minute, under the limit, so a 429 should not happen
  /// at all; the prefetch that ate the allowance is gone (HomeScreen).
  static const int _perMinute = 24;
  final List<int> _sentAt = <int>[];
  int _active = 0;
  DateTime? _cooldownUntil;
  final Map<String, Future<Map<String, dynamic>?>> _inFlight =
      <String, Future<Map<String, dynamic>?>>{};

  /// Expired-but-usable responses: when AniList rate limits us we would
  /// rather show yesterday's data than an empty characters block.
  final Map<String, Map<String, dynamic>> _stale =
      <String, Map<String, dynamic>>{};

  String _cacheKey(String query, Map<String, Object?> variables) =>
      '$query|${jsonEncode(variables)}';

  /// Run [task] once a slot is free, the shared cooldown has passed and
  /// the minute's allowance has room. The slot is released BEFORE the
  /// small gap, so the next request starts while this one settles — the
  /// old code held the lane through the pause (0.2.72).
  Future<T> _enqueue<T>(Future<T> Function() task) async {
    while (_active >= _maxConcurrent) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    _active++;
    try {
      await _waitForCooldown();
      await _waitForRoom();
      return await task();
    } finally {
      _active--;
      unawaited(Future<void>.delayed(_minGap));
    }
  }

  /// Wait out a rate-limit cooldown set by any request.
  Future<void> _waitForCooldown() async {
    final DateTime? until = _cooldownUntil;
    if (until == null) return;
    final Duration wait = until.difference(DateTime.now());
    if (wait <= Duration.zero) {
      _cooldownUntil = null;
      return;
    }
    await Future<void>.delayed(wait);
    _cooldownUntil = null;
  }

  /// Never more than [_perMinute] requests in a rolling minute: a 429
  /// costs far more time than the wait here.
  Future<void> _waitForRoom() async {
    while (true) {
      final int now = DateTime.now().millisecondsSinceEpoch;
      _sentAt.removeWhere((int at) => now - at >= 60000);
      if (_sentAt.length < _perMinute) {
        _sentAt.add(now);
        return;
      }
      final int wait = 60000 - (now - _sentAt.first) + 30;
      await Future<void>.delayed(Duration(milliseconds: wait.clamp(30, 2000)));
    }
  }

  /// Drop everything this instance cached (tests / a forced refresh).
  void clearCache() {
    _cache.clear();
    _stale.clear();
  }

  Future<Map<String, dynamic>?> _post(
    String query,
    Map<String, Object?> variables, {
    String? token,
  }) {
    // User-token calls (mutations, the viewer) stay outside the shared
    // cache and the coalescing, but still respect the queue.
    if (token != null) {
      return _enqueue(() => _postNow(query, variables, token: token));
    }
    final String key = _cacheKey(query, variables);
    final _AniListCacheEntry? hit = _cache[key];
    if (hit != null && DateTime.now().difference(hit.at) < _cacheTtl) {
      return Future<Map<String, dynamic>?>.value(hit.data);
    }
    final Future<Map<String, dynamic>?>? pending = _inFlight[key];
    if (pending != null) return pending;

    // 0.2.62: a copy from the last session. Fresh enough = no network at
    // all; older = paint it now and quietly refresh behind the page.
    final JsonDiskCache? disk = _disk;
    if (disk != null) {
      final Map<String, dynamic>? stored = disk.data(key);
      if (stored != null) {
        final DateTime? at = disk.savedAt(key);
        final DateTime stamp = at ?? DateTime.now();
        _cache[key] = _AniListCacheEntry(stored, stamp);
        if (DateTime.now().difference(stamp) < _diskFreshFor) {
          return Future<Map<String, dynamic>?>.value(stored);
        }
        _refreshBehindScreen(key, query, variables);
        return Future<Map<String, dynamic>?>.value(stored);
      }
    }

    final Future<Map<String, dynamic>?> future = _enqueue(
      () => _postNow(query, variables),
    );
    _inFlight[key] = future;
    // `ignore()` so a failed request can never surface as an unhandled
    // async error (a crash on some iOS builds) — the caller still sees
    // the error through the returned future.
    future.whenComplete(() => _inFlight.remove(key)).ignore();
    return future;
  }

  /// Re-request a stale disk answer without holding up the caller — the
  /// screen already has something to show.
  void _refreshBehindScreen(
    String key,
    String query,
    Map<String, Object?> variables,
  ) {
    final Future<Map<String, dynamic>?> future = _enqueue(
      () => _postNow(query, variables),
    );
    _inFlight[key] = future;
    future.whenComplete(() => _inFlight.remove(key)).ignore();
  }

  Future<Map<String, dynamic>?> _postNow(
    String query,
    Map<String, Object?> variables, {
    String? token,
  }) async {
    final String cacheKey = token == null ? _cacheKey(query, variables) : '';
    if (cacheKey.isNotEmpty) {
      final _AniListCacheEntry? hit = _cache[cacheKey];
      if (hit != null && DateTime.now().difference(hit.at) < _cacheTtl) {
        return hit.data;
      }
      if (hit != null) {
        // 0.2.49: keep the expired copy as a stale fallback (see
        // _postSafe) — an out-of-date block beats a missing one.
        if (_stale.length >= 200) _stale.remove(_stale.keys.first);
        _stale[cacheKey] = hit.data;
        _cache.remove(cacheKey);
      }
    }

    Future<http.Response> send() => _client
        .post(
          Uri.parse(graphqlUrl),
          headers: <String, String>{
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'User-Agent': _ua,
            if (token != null) 'Authorization': 'Bearer $token',
          },
          body: jsonEncode(<String, Object>{
            'query': query,
            'variables': variables,
          }),
        )
        .timeout(const Duration(seconds: 15));

    http.Response resp = await send();
    // 0.2.49: a 429 sets the SHARED cooldown — every queued request (this
    // screen's other blocks included) waits it out together, instead of
    // each sleeping through its own retries and some giving up empty.
    // Retry-After is honoured when AniList sends it; the cooldown is
    // capped so the app never freezes for a minute.
    // 0.2.72: and the request retries ONCE here, after that cooldown.
    // The old code threw straight away, so one 429 left a block empty
    // until the page was opened again ("go back and it loads").
    if (resp.statusCode == 429) {
      final int? after = int.tryParse(resp.headers['retry-after'] ?? '');
      final Duration wait = after != null && after > 0
          ? Duration(seconds: after.clamp(1, 10))
          : const Duration(seconds: 2);
      _cooldownUntil = DateTime.now().add(wait);
      await Future<void>.delayed(wait);
      _cooldownUntil = null;
      resp = await send();
    }
    if (resp.statusCode == 429) {
      _cooldownUntil = DateTime.now().add(const Duration(seconds: 3));
      throw const AniListException('Rate limited — try again in a minute');
    }
    if (resp.statusCode != 200) {
      throw AniListException('AniList HTTP ${resp.statusCode}');
    }
    final Map<String, dynamic> decoded =
        jsonDecode(resp.body) as Map<String, dynamic>;
    if (decoded['errors'] != null) {
      final List<dynamic> errors = decoded['errors'] as List<dynamic>;
      final String message = errors.isNotEmpty
          ? (errors.first as Map<String, dynamic>)['message'] as String? ??
                'AniList error'
          : 'AniList error';
      throw AniListException(message);
    }
    final Map<String, dynamic>? data = decoded['data'] as Map<String, dynamic>?;
    if (cacheKey.isNotEmpty && data != null) {
      if (_cache.length >= _cacheMaxEntries) {
        _cache.remove(_cache.keys.first);
      }
      _cache[cacheKey] = _AniListCacheEntry(data, DateTime.now());
      // 0.2.62: keep it for the next launch too.
      _disk?.put(cacheKey, data);
    }
    return data;
  }

  /// Map one AniList Media object to an [Anime]. Null when the media
  /// has no usable id/title. Pure — unit-tested.
  static Anime? animeFromMedia(Map<String, dynamic> m) {
    final int? id = (m['id'] as num?)?.toInt();
    final Map<String, dynamic>? title = m['title'] as Map<String, dynamic>?;
    final String name = preferredTitle(title);
    if (id == null || name.isEmpty || name == 'Unknown') return null;
    final Map<String, dynamic>? cover =
        m['coverImage'] as Map<String, dynamic>?;
    final String? poster =
        cover?['extraLarge'] as String? ?? cover?['large'] as String?;
    final int? score = (m['averageScore'] as num?)?.toInt();
    final String format = (m['format'] as String?) ?? '';
    // 0.2.13: next-airing info (Detail's upcoming-EP line + the
    // aired count). AniList `episodes` is null while a series is
    // still airing, so the aired count is derived — episode N airs
    // next means N-1 have aired. Without this, every airing title
    // opened from Search (not just AIRING SOON) arrived at Detail
    // with 0 episodes and no upcoming info.
    final Map<String, dynamic>? next =
        m['nextAiringEpisode'] as Map<String, dynamic>?;
    int? nextEpisode;
    String? nextEpisodeIn;
    String? nextEpisodeAt;
    if (next != null) {
      nextEpisode = (next['episode'] as num?)?.toInt();
      final int? airingAt = (next['airingAt'] as num?)?.toInt();
      if (airingAt != null) {
        final DateTime at = DateTime.fromMillisecondsSinceEpoch(
          airingAt * 1000,
          isUtc: true,
        );
        nextEpisodeIn = formatAiringCountdown(at);
        nextEpisodeAt = formatAiringDate(at);
      }
    }
    int episodes = (m['episodes'] as num?)?.toInt() ?? 0;
    if (episodes <= 0 && nextEpisode != null && nextEpisode > 1) {
      episodes = nextEpisode - 1;
    }
    // 0.2.12: a movie is one "episode" — AniList reports episodes
    // null/0 for some movies (The Garden of Words), and episodeCount
    // 0 made Detail show the dead "No episodes yet" state with no
    // way to play. Same force-to-1 `fetchMovies` already did; now
    // every search path gets it. TV keeps its real count (0 = the
    // airing empty state from item 1).
    if (format == 'MOVIE' && episodes <= 0) episodes = 1;
    final int year = (m['seasonYear'] as num?)?.toInt() ?? 0;
    final List<String> genres =
        (m['genres'] as List<dynamic>?)
            ?.map((dynamic e) => e as String)
            .toList() ??
        <String>[];
    return Anime(
      id: 'anilist-$id',
      anilistId: id,
      malId: (m['idMal'] as num?)?.toInt(),
      title: name,
      rating: score != null ? score / 20.0 : 0,
      year: year,
      episodeCount: episodes,
      genres: genres,
      synopsis: cleanDescription(m['description'] as String?),
      posterUrl: poster,
      bannerUrl: m['bannerImage'] as String?,
      format: format.isEmpty ? null : format,
      status: m['status'] as String?,
      // 0.2.16: 'JP' for almost every anime; '' when the node did
      // not ask for it (only the list query does).
      country: (m['countryOfOrigin'] as String?) ?? '',
      gradient: const <Color>[Color(0xFF3B2A6B), Color(0xFF120E24)],
      nextEpisode: nextEpisode,
      nextEpisodeIn: nextEpisodeIn,
      nextEpisodeAt: nextEpisodeAt,
    );
  }

  static String preferredTitle(Map<String, dynamic>? t) {
    if (t == null) return 'Unknown';
    final String? english = t['english'] as String?;
    if (english != null && english.isNotEmpty) return english;
    final String? romaji = t['romaji'] as String?;
    if (romaji != null && romaji.isNotEmpty) return romaji;
    final String? native = t['native'] as String?;
    if (native != null && native.isNotEmpty) return native;
    return 'Unknown';
  }

  /// Make an AniList description read like the streaming sites show
  /// it (0.2.33). AniList sends HTML: `<br>` line breaks, `<i>`/`<b>`
  /// tags, `&quot;` / `&#039;` entities, and a trailing credit line
  /// like "(Source: MAL Rewrite)" or "[Written by MAL Rewrite]".
  /// Left alone, those come out as literal tags, double-escaped
  /// quotes and a dangling "Source:" line at the end of the
  /// synopsis. This strips the tags, decodes the entities, drops the
  /// credit line and collapses the whitespace. Pure — unit-tested.
  static String cleanDescription(String? raw) {
    if (raw == null) return '';
    String text = raw
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'</p\s*>|<p\s*/?>', caseSensitive: false), ' ')
        .replaceAll(RegExp('<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll(RegExp('&#0?39;|&#x27;'), "'")
        .replaceAll(RegExp('&#0?8217;|&#x2019;'), '\u2019')
        .replaceAll('&mdash;', '\u2014')
        .replaceAll('&ndash;', '\u2013')
        .replaceAll('&hellip;', '\u2026');
    // The credit lines AniList appends — Miruro / MAL do not show
    // them, and they read like a broken sentence at the end.
    text = text.replaceAll(
      RegExp(
        r'\s*[\[(\(]\s*(source|written by|note)\s*:?[^\]\)]*[\]\)]\s*$',
        caseSensitive: false,
      ),
      ' ',
    );
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

/// One season in a season chain (0.2.8): a separate AniList entry
/// linked by SEQUEL/PREQUEL relations. The label is positional
/// ("Season 1", "Season 2"…) — AniList has no season number field.
/// Extra facts for the detail page's overview (0.2.35) — the fields
/// `Anime` does not carry (banner art, studio, duration, source).
class MediaDetails {
  const MediaDetails({
    this.bannerUrl,
    this.status,
    this.format,
    this.source,
    this.duration = 0,
    this.favourites = 0,
    this.popularity = 0,
    this.meanScore = 0,
    this.episodes = 0,
    this.studios = const <String>[],
    this.nativeTitle = '',
    this.synonyms = const <String>[],
    this.startDate = '',
    this.endDate = '',
    this.season = '',
    this.seasonYear = 0,
    this.country = '',
    this.hashtag = '',
    this.trailerVideoId,
    this.trailerSite,
  });

  final String? bannerUrl;
  final String? status;
  final String? format;
  final String? source;

  /// Episode length in minutes (0 = unknown).
  final int duration;

  /// AniList users who favourited the title.
  final int favourites;

  /// AniList users who have the title on a list.
  final int popularity;

  /// AniList mean score, 0–10 (0 = not enough ratings).
  final double meanScore;

  /// Episode count as AniList reports it (0 = still airing / unknown).
  final int episodes;

  final List<String> studios;

  final String nativeTitle;
  final List<String> synonyms;

  /// Formatted start / end dates ("Oct 22, 2023"), empty when unknown.
  final String startDate;
  final String endDate;

  /// "FALL" / "SPRING"… and its year.
  final String season;
  final int seasonYear;

  /// "JP" / "CN" / "KR"…
  final String country;
  final String hashtag;

  /// YouTube trailer id (0.2.37) — trimmed, because AniList sometimes
  /// returns one with a trailing tab.
  final String? trailerVideoId;
  final String? trailerSite;

  static MediaDetails fromMedia(Map<String, dynamic> m) {
    final List<dynamic> studioNodes =
        ((m['studios'] as Map<String, dynamic>?)?['nodes'] as List<dynamic>?) ??
        <dynamic>[];
    final Map<String, dynamic>? title = m['title'] as Map<String, dynamic>?;
    final Map<String, dynamic>? trailer = m['trailer'] as Map<String, dynamic>?;
    final String? rawTrailerId = trailer?['id'] as String?;
    final int mean = (m['meanScore'] as num?)?.toInt() ?? 0;
    return MediaDetails(
      bannerUrl: m['bannerImage'] as String?,
      status: m['status'] as String?,
      format: m['format'] as String?,
      source: m['source'] as String?,
      duration: (m['duration'] as num?)?.toInt() ?? 0,
      favourites: (m['favourites'] as num?)?.toInt() ?? 0,
      popularity: (m['popularity'] as num?)?.toInt() ?? 0,
      meanScore: mean > 0 ? mean / 10 : 0,
      episodes: (m['episodes'] as num?)?.toInt() ?? 0,
      studios: <String>[
        for (final dynamic node in studioNodes)
          if (node is Map<String, dynamic> && node['name'] is String)
            node['name'] as String,
      ],
      nativeTitle: (title?['native'] as String?)?.trim() ?? '',
      synonyms: <String>[
        for (final dynamic s
            in (m['synonyms'] as List<dynamic>?) ?? <dynamic>[])
          if (s is String && s.trim().isNotEmpty) s.trim(),
      ],
      startDate: formatPartialDate(m['startDate'] as Map<String, dynamic>?),
      endDate: formatPartialDate(m['endDate'] as Map<String, dynamic>?),
      season: m['season'] as String? ?? '',
      seasonYear: (m['seasonYear'] as num?)?.toInt() ?? 0,
      country: m['countryOfOrigin'] as String? ?? '',
      hashtag: (m['hashtag'] as String?)?.trim() ?? '',
      trailerVideoId: rawTrailerId == null || rawTrailerId.trim().isEmpty
          ? null
          : rawTrailerId.trim(),
      trailerSite: trailer?['site'] as String?,
    );
  }

  /// YouTube watch URL for the trailer, or null when AniList has none.
  String? get trailerUrl {
    final String? id = trailerVideoId;
    if (id == null) return null;
    if ((trailerSite ?? 'youtube') == 'youtube') {
      return 'https://www.youtube.com/watch?v=$id';
    }
    if (trailerSite == 'dailymotion') {
      return 'https://www.dailymotion.com/video/$id';
    }
    return null;
  }
}

/// "Oct 22, 2023" / "2013" / "" — AniList sends partial dates (the
/// day or month can be missing). Pure.
String formatPartialDate(Map<String, dynamic>? d) {
  if (d == null) return '';
  final int year = (d['year'] as num?)?.toInt() ?? 0;
  final int month = (d['month'] as num?)?.toInt() ?? 0;
  final int day = (d['day'] as num?)?.toInt() ?? 0;
  if (year <= 0) return '';
  const List<String> months = <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  if (month < 1 || month > 12) return '$year';
  if (day < 1 || day > 31) return '${months[month - 1]} $year';
  return '${months[month - 1]} $day, $year';
}

/// One character of a title, with its Japanese voice actor (0.2.37) —
/// the Characters block of the overview tab.
class CharacterEntry {
  const CharacterEntry({
    required this.name,
    this.imageUrl,
    this.role = '',
    this.voiceActor = '',
    this.voiceActorImageUrl,
    this.voiceActorLanguage = 'JAPANESE',
    this.voiceActorEnglish = '',
    this.voiceActorEnglishImageUrl,
  });

  final String name;
  final String? imageUrl;

  /// "MAIN" / "SUPPORTING" / "BACKGROUND".
  final String role;
  final String voiceActor;
  final String? voiceActorImageUrl;
  final String voiceActorLanguage;

  /// 0.2.40: the English dub cast, when AniList has one. Shown under
  /// the Japanese voice actor so a character card reads like the
  /// reference sites (character · JP VA · EN VA).
  final String voiceActorEnglish;
  final String? voiceActorEnglishImageUrl;
}

/// One crew credit (0.2.37) — the Staff strip of the overview tab.
class StaffEntry {
  const StaffEntry({required this.name, this.imageUrl, this.role = ''});

  final String name;
  final String? imageUrl;
  final String role;
}

/// Characters + staff for one entry. Empty on failure — the overview
/// tab then simply shows its other blocks.
/// Everything the anime page shows about one title, from ONE request
/// (0.2.20) — see [AniListService.detailBundle].
class MediaBundle {
  const MediaBundle({
    this.anime,
    this.details,
    this.stats,
    this.people,
    this.similar = const <Anime>[],
  });

  final Anime? anime;
  final MediaDetails? details;
  final AnimeStats? stats;
  final MediaPeople? people;
  final List<Anime> similar;
}

class MediaPeople {
  const MediaPeople({
    this.characters = const <CharacterEntry>[],
    this.staff = const <StaffEntry>[],
  });

  final List<CharacterEntry> characters;
  final List<StaffEntry> staff;

  bool get isEmpty => characters.isEmpty && staff.isEmpty;

  static MediaPeople fromMedia(Map<String, dynamic> m) {
    String nameOf(Map<String, dynamic>? node) {
      final Map<String, dynamic>? n = node?['name'] as Map<String, dynamic>?;
      return (n?['full'] as String?)?.trim() ?? '';
    }

    String? imageOf(Map<String, dynamic>? node) {
      final Map<String, dynamic>? i = node?['image'] as Map<String, dynamic>?;
      return i?['large'] as String?;
    }

    final List<dynamic> charEdges =
        ((m['characters'] as Map<String, dynamic>?)?['edges']
            as List<dynamic>?) ??
        <dynamic>[];
    final List<CharacterEntry> characters = <CharacterEntry>[];
    for (final dynamic raw in charEdges) {
      if (raw is! Map<String, dynamic>) continue;
      final Map<String, dynamic>? node = raw['node'] as Map<String, dynamic>?;
      final String name = nameOf(node);
      if (name.isEmpty) continue;
      final List<dynamic> vas =
          (raw['voiceActors'] as List<dynamic>?) ?? <dynamic>[];
      final Map<String, dynamic>? va = vas.isEmpty
          ? null
          : (vas.first is Map<String, dynamic>
                ? vas.first as Map<String, dynamic>
                : null);
      final List<dynamic> vasEn =
          (raw['voiceActorsEnglish'] as List<dynamic>?) ?? <dynamic>[];
      final Map<String, dynamic>? vaEn = vasEn.isEmpty
          ? null
          : (vasEn.first is Map<String, dynamic>
                ? vasEn.first as Map<String, dynamic>
                : null);
      characters.add(
        CharacterEntry(
          name: name,
          imageUrl: imageOf(node),
          role: raw['role'] as String? ?? '',
          voiceActor: nameOf(va),
          voiceActorImageUrl: imageOf(va),
          voiceActorLanguage:
              (va?['languageV2'] as String?)?.trim().isNotEmpty == true
              ? (va!['languageV2'] as String).trim()
              : 'JAPANESE',
          voiceActorEnglish: nameOf(vaEn),
          voiceActorEnglishImageUrl: imageOf(vaEn),
        ),
      );
    }

    final List<dynamic> staffEdges =
        ((m['staff'] as Map<String, dynamic>?)?['edges'] as List<dynamic>?) ??
        <dynamic>[];
    final List<StaffEntry> staff = <StaffEntry>[];
    for (final dynamic raw in staffEdges) {
      if (raw is! Map<String, dynamic>) continue;
      final Map<String, dynamic>? node = raw['node'] as Map<String, dynamic>?;
      final String name = nameOf(node);
      if (name.isEmpty) continue;
      staff.add(
        StaffEntry(
          name: name,
          imageUrl: imageOf(node),
          role: raw['role'] as String? ?? '',
        ),
      );
    }
    return MediaPeople(characters: characters, staff: staff);
  }
}

/// One cached AniList answer (0.2.40) — see [AniListService].
class _AniListCacheEntry {
  const _AniListCacheEntry(this.data, this.at);

  final Map<String, dynamic> data;
  final DateTime at;
}

/// The detail page's stats block, from AniList (0.2.36).
///
/// AniList has no like/dislike counter, so the split comes from its own
/// score distribution — ratings of 70–100 count as a like, 10–30 as a
/// dislike — while favourites and popularity are reported as-is:
/// [favourites] is the number of users who favourited the title and
/// [popularity] the number with it on a list. [score] is AniList's
/// average score scaled to 0–10, so it reads the same as before.
class AnimeStats {
  const AnimeStats({
    this.favourites = 0,
    this.popularity = 0,
    this.score = 0,
    this.meanScore = 0,
    this.trending = 0,
    this.likes = 0,
    this.dislikes = 0,
    this.votes = 0,
    this.watching = 0,
    this.completed = 0,
    this.dropped = 0,
    this.planToWatch = 0,
    this.onHold = 0,
  });

  /// AniList users who favourited the title.
  final int favourites;

  /// AniList users who have the title on a list.
  final int popularity;

  /// AniList average score, 0–10 (0 = not enough ratings yet).
  final double score;
  final double meanScore;

  /// Users watching it right now (AniList trending).
  final int trending;

  /// Ratings of 70–100 (likes), 10–30 (dislikes), and every rating cast.
  final int likes;
  final int dislikes;
  final int votes;

  final int watching;
  final int completed;
  final int dropped;
  final int planToWatch;
  final int onHold;

  /// People watching or finished — the "views" number on the card.
  int get views => watching + completed;

  /// Share of the ratings that are likes, 0 when nobody rated yet.
  double get likeRatio => votes <= 0 ? 0 : likes / votes;

  /// Build from one AniList media node (`statsFor`'s query). Tolerates
  /// missing fields and unknown distribution keys. Pure.
  static AnimeStats fromMedia(Map<String, dynamic> m) {
    final Map<String, dynamic>? stats = m['stats'] as Map<String, dynamic>?;
    int likes = 0;
    int dislikes = 0;
    int votes = 0;
    final List<dynamic> scores =
        (stats?['scoreDistribution'] as List<dynamic>?) ?? <dynamic>[];
    for (final dynamic raw in scores) {
      if (raw is! Map<String, dynamic>) continue;
      final int score = (raw['score'] as num?)?.toInt() ?? 0;
      final int amount = (raw['amount'] as num?)?.toInt() ?? 0;
      if (score <= 0 || amount <= 0) continue;
      votes += amount;
      if (score >= 70) {
        likes += amount;
      } else if (score <= 30) {
        dislikes += amount;
      }
    }
    int byStatus(String status) {
      final List<dynamic> list =
          (stats?['statusDistribution'] as List<dynamic>?) ?? <dynamic>[];
      for (final dynamic raw in list) {
        if (raw is! Map<String, dynamic>) continue;
        if (raw['status'] == status) {
          return (raw['amount'] as num?)?.toInt() ?? 0;
        }
      }
      return 0;
    }

    final int average = (m['averageScore'] as num?)?.toInt() ?? 0;
    final int mean = (m['meanScore'] as num?)?.toInt() ?? 0;
    return AnimeStats(
      favourites: (m['favourites'] as num?)?.toInt() ?? 0,
      popularity: (m['popularity'] as num?)?.toInt() ?? 0,
      score: average > 0 ? average / 10 : 0,
      meanScore: mean > 0 ? mean / 10 : 0,
      trending: (m['trending'] as num?)?.toInt() ?? 0,
      likes: likes,
      dislikes: dislikes,
      votes: votes,
      watching: byStatus('CURRENT'),
      completed: byStatus('COMPLETED'),
      dropped: byStatus('DROPPED'),
      planToWatch: byStatus('PLANNING'),
      onHold: byStatus('PAUSED'),
    );
  }
}

class SeasonInfo {
  const SeasonInfo({
    required this.id,
    required this.title,
    required this.format,
    required this.episodes,
    this.year,
    this.coverUrl,
    this.sortKey = 0,
    this.tvIndex = 0,
    this.startLabel = '',
  });

  final int id;
  final String title;
  final String format;
  final int episodes;
  final int? year;

  /// Cover image (0.2.33) — the seasons / movies / OVA row shows a
  /// thumbnail per entry, like the streaming sites do.
  final String? coverUrl;

  /// yyyymmdd release key used to put the row in RELEASE order
  /// (0.2.33). 0 = unknown date (sorted last).
  final int sortKey;

  /// 1-based position among the TV entries of the family (0 = this
  /// entry is a movie / OVA / special). The resolvers need it to tell
  /// season 2+ from season 1 — same title, different entry.
  final int tvIndex;

  /// Real release date from AniList ("Jul 3, 2009", "Mar 2016", or ""
  /// when unknown) — 0.2.43. [sortKey] pads a missing month/day for
  /// sorting, so it cannot be printed as a date; this can.
  final String startLabel;

  /// What the row shows on the tile: "Season 2", "Movie", "OVA",
  /// "Special", "ONA"…
  String get label {
    if (tvIndex > 0) return 'Season $tvIndex';
    switch (format) {
      case 'MOVIE':
        return 'Movie';
      case 'OVA':
        return 'OVA';
      case 'ONA':
        return 'ONA';
      case 'SPECIAL':
        return 'Special';
      case 'TV_SHORT':
        return 'Short';
      default:
        return format.isEmpty ? 'Anime' : format;
    }
  }
}

/// One hop of the season walk: the entry's own info plus its TV
/// PREQUEL / SEQUEL neighbour ids.
class SeasonNode {
  const SeasonNode({required this.info, this.prequelId, this.sequelId});

  final SeasonInfo info;
  final int? prequelId;
  final int? sequelId;
}

/// Lowercase, strip punctuation — title matching for resolveId.
String normalizeTitle(String raw) {
  return raw
      .toLowerCase()
      .replaceAll(RegExp('[^a-z0-9]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Season number named in [text] ("season 5", "5th season",
/// "part 2", "cour 1", or a trailing bare number like the "2" in
/// "My Hero Academia 2"), or null when no season is named.
/// Pure — unit-tested.
int? seasonNumberInTitle(String text) {
  final String t = normalizeTitle(text);
  final RegExpMatch? m = RegExp(
    r'(?:season\s+(\d+)|(\d+)(?:st|nd|rd|th)\s+season|part\s+(\d+)|cour\s+(\d+)|(\d+)\s*$)',
  ).firstMatch(t);
  if (m == null) return null;
  final String? num =
      m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4) ?? m.group(5);
  return int.tryParse(num ?? '');
}

/// Does [siteTitle] name season [season] of the show whose plain
/// title is [baseTitle]?
///
/// Title-based sites (anikoto.cz, anisuge.tv) list every season
/// under the show's plain AniList title plus a suffix — "Title 2",
/// "Title Season 2", "Title 2nd Season" / "Title 5th Season" — and
/// the plain title itself IS season 1. Every season shares the
/// same AniList title, so a bare title search can never tell them
/// apart: without this, S2+ always resolves to S1 (0.2.30).
/// Pure — unit-tested.
bool seasonTitleMatches(String siteTitle, String baseTitle, int season) {
  final String site = normalizeTitle(
    siteTitle.replaceAll(RegExp(r'\s*\([^)]*\)'), ''),
  );
  final String base = normalizeTitle(baseTitle);
  if (site.isEmpty || base.isEmpty || season < 1) return false;
  if (site == base) {
    // The base title itself may carry the season ("Attack on
    // Titan Season 2") — then the bare site title IS that season,
    // not S1. A number-less base title is S1.
    return season == (seasonNumberInTitle(base) ?? 1);
  }
  if (!site.startsWith('$base ')) return false;
  final String rest = site.substring(base.length + 1).trim();
  if (season == 1) return false;
  return seasonNumberInTitle(rest) == season;
}

/// 1-based position of [anilistId] in a season chain, or null
/// when it is not in the chain. Pure — unit-tested.
int? seasonNumberFor(int anilistId, List<SeasonInfo> chain) {
  final int index = chain.indexWhere((SeasonInfo s) => s.id == anilistId);
  if (index < 0) return null;
  // 0.2.33: the row mixes seasons with movies / OVAs / specials, so a
  // plain position is no longer the season number — use the TV index
  // when the fetch provided one, else fall back to the position.
  final SeasonInfo info = chain[index];
  return info.tvIndex > 0 ? info.tvIndex : index + 1;
}

/// 0.2.17: the three list fields a filter needs, for a title whose
/// own entry did not carry them.
typedef MediaMeta = ({
  int id,
  int malId,
  String format,
  String status,
  String country,
});

class AniListException implements Exception {
  const AniListException(this.message);
  final String message;
  @override
  String toString() => 'AniListException: $message';
}
