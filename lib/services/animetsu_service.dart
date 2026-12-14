import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' show Color;
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' show DateFormat;

import '../models.dart';
import 'anilist_service.dart';
import 'json_disk_cache.dart';

/// 0.2.11 — animetsu's own catalogue API.
///
/// WHY: the Home rows asked AniList for a single sort order, so they
/// drifted from the site the user compares against (and a stale disk
/// answer could keep old titles on screen for good), and AniList has
/// no per-episode stills at all — every episode card fell back to the
/// same poster. `api.animetsu.site` answers with exactly what the site
/// shows:
///
/// * `GET /api/home` — the six Home rows, in the site's own order:
///   trending, seasonal, popular, top, movies, upcoming.
/// * `GET /api/anime/{anilistId}/episodes` — one entry per episode
///   with a real screencap (`img`), title, description and air date.
/// * `GET /api/anime/{anilistId}` — full metadata incl. `seasons`
///   and `relations`.
///
/// Every call is best-effort: a failure returns null/empty and the
/// caller keeps its current content. Answers are cached in memory and
/// on disk (Home for 10 minutes, episodes for a day), so a page paints
/// at once and a season is not re-fetched on every visit.
const String kAnimetsuApiBase = 'https://api.animetsu.site';

/// The six Home rows, already mapped to [Anime].
class AnimetsuHome {
  const AnimetsuHome({
    this.trending = const <Anime>[],
    this.seasonal = const <Anime>[],
    this.popular = const <Anime>[],
    this.top = const <Anime>[],
    this.movies = const <Anime>[],
    this.upcoming = const <Anime>[],
  });

  final List<Anime> trending;
  final List<Anime> seasonal;
  final List<Anime> popular;
  final List<Anime> top;
  final List<Anime> movies;
  final List<Anime> upcoming;

  bool get isEmpty =>
      trending.isEmpty &&
      seasonal.isEmpty &&
      popular.isEmpty &&
      top.isEmpty &&
      movies.isEmpty &&
      upcoming.isEmpty;

  static const AnimetsuHome empty = AnimetsuHome();
}

/// One episode as animetsu describes it: a real still, a title, a
/// description, an air date and whether a dub exists.
class AnimetsuEpisode {
  const AnimetsuEpisode({
    required this.number,
    this.title = '',
    this.synopsis = '',
    this.airDate = '',
    this.imageUrl,
    this.hasDub = false,
  });

  final int number;
  final String title;
  final String synopsis;
  final String airDate;
  final String? imageUrl;
  final bool hasDub;

  static AnimetsuEpisode? fromJson(Map<String, dynamic> json) {
    final int? number = (json['ep_num'] as num?)?.toInt() ??
        (json['number'] as num?)?.toInt();
    if (number == null || number < 1) return null;
    String pick(List<String> keys) {
      for (final String key in keys) {
        final dynamic value = json[key];
        if (value is String && value.trim().isNotEmpty) return value.trim();
      }
      return '';
    }

    final String image = pick(<String>['img', 'image']);
    final String synopsis = pick(<String>['desc', 'description']);
    return AnimetsuEpisode(
      number: number,
      title: pick(<String>['name', 'title']),
      synopsis: synopsis,
      airDate: animetsuAirDate(pick(<String>['airDate', 'aired_at'])),
      imageUrl: image.isEmpty ? null : image,
      hasDub: json['dub'] == true,
    );
  }
}

/// One season / movie / OVA of a title's family, from
/// `/api/anime/{id}`'s `seasons` list.
class AnimetsuSeason {
  const AnimetsuSeason({
    required this.anilistId,
    required this.title,
    this.format = 'TV',
    this.status = '',
    this.coverUrl,
    this.year = 0,
    this.episodes = 0,
    this.relation = '',
  });

  final int anilistId;
  final String title;
  final String format;
  final String status;
  final String? coverUrl;
  final int year;
  final int episodes;
  final String relation;

  bool get isAiring => status == 'RELEASING';

  Anime toAnime() {
    return Anime(
      id: 'anilist-$anilistId',
      anilistId: anilistId,
      title: title,
      rating: 0,
      year: year,
      episodeCount: episodes,
      genres: const <String>[],
      synopsis: '',
      posterUrl: coverUrl,
      format: format,
      status: status,
      gradient: const <Color>[Color(0xFF3B2A6B), Color(0xFF120E24)],
    );
  }
}

/// One search answer, shaped for the search pop-up: the title, the
/// small line the site prints under it ("TV Show · 24 Episodes ·
/// FINISHED") and the season line ("Fall 2023").
class AnimetsuSearchHit {
  const AnimetsuSearchHit({
    required this.anime,
    this.meta = '',
    this.seasonLine = '',
  });

  final Anime anime;
  final String meta;
  final String seasonLine;
}

class AnimetsuService {
  AnimetsuService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const Duration _timeout = Duration(seconds: 12);
  static const Duration homeTtl = Duration(minutes: 10);
  static const Duration episodesTtl = Duration(hours: 24);
  static const Duration infoTtl = Duration(hours: 6);
  static const Duration searchTtl = Duration(minutes: 10);

  final Map<String, _Entry> _mem = <String, _Entry>{};

  /// In-flight requests, so two screens asking for the same Home feed
  /// share one round trip instead of two.
  final Map<String, Future<dynamic>> _inflight = <String, Future<dynamic>>{};

  static JsonDiskCache? _disk;
  static Future<JsonDiskCache?>? _diskOpening;

  static Future<JsonDiskCache?> _ensureDisk() {
    final JsonDiskCache? open = _disk;
    if (open != null) return Future<JsonDiskCache?>.value(open);
    return _diskOpening ??= JsonDiskCache.open('animetsu_v1').then((
      JsonDiskCache? cache,
    ) {
      cache?.useFormat('animetsu-v1');
      _disk = cache;
      return cache;
    });
  }

  /// Bring the on-disk cache up early (called from `main`, like the
  /// AniList one). Safe to call more than once.
  static Future<void> warmUp() async {
    await _ensureDisk();
  }

  /// Test hook: drop the memory cache (the disk cache stays).
  void clearMemoryCache() => _mem.clear();

  Future<dynamic> _get(String path, Duration ttl) async {
    final _Entry? hit = _mem[path];
    final DateTime now = DateTime.now();
    if (hit != null && now.difference(hit.at) < ttl) return hit.data;

    final Future<dynamic>? pending = _inflight[path];
    if (pending != null) return pending;

    final Future<dynamic> request = _fetch(path, ttl);
    _inflight[path] = request;
    try {
      return await request;
    } finally {
      _inflight.remove(path);
    }
  }

  Future<dynamic> _fetch(String path, Duration ttl) async {
    final JsonDiskCache? disk = await _ensureDisk();
    final dynamic saved = disk?.data(path);
    final DateTime? savedAt = disk?.savedAt(path);
    if (saved != null && savedAt != null) {
      // A value inside its TTL needs no wire at all. An older one is
      // returned AND refreshed, so a page is never empty.
      if (DateTime.now().difference(savedAt) < ttl) {
        _mem[path] = _Entry(saved, DateTime.now());
        return saved;
      }
    }
    try {
      final http.Response response = await _client
          .get(
            Uri.parse('$kAnimetsuApiBase$path'),
            headers: const <String, String>{
              'Accept': 'application/json',
              'User-Agent':
                  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
                      'AppleWebKit/605.1.15 (KHTML, like Gecko) AniBee',
              'Referer': 'https://animetsu.site/',
            },
          )
          .timeout(_timeout);
      if (response.statusCode == 200 && response.body.isNotEmpty) {
        final dynamic decoded = jsonDecode(response.body);
        if (decoded != null) {
          _mem[path] = _Entry(decoded, DateTime.now());
          if (disk != null && decoded is Map<String, dynamic>) {
            disk.put(path, decoded);
          }
          return decoded;
        }
      }
    } catch (_) {
      // Offline / rate limited: the stale answer below is better than
      // nothing.
    }
    if (saved != null) {
      _mem[path] = _Entry(saved, savedAt ?? DateTime.now());
      return saved;
    }
    return null;
  }

  /// The Home feed — the same six rows, in the same order, as the site.
  Future<AnimetsuHome?> home() async {
    final dynamic json = await _get('/api/home', homeTtl);
    final AnimetsuHome home = _homeFrom(json);
    return home.isEmpty ? null : home;
  }

  /// 0.2.19: the Home feed this install already has — memory first, then
  /// the copy on disk, and NEVER the wire. Any age counts: this is what
  /// Home paints on its first frame, so a cold launch shows the real feed
  /// instead of the bundled catalogue. Null when there is none yet.
  Future<AnimetsuHome?> cachedHome() async {
    final _Entry? hit = _mem['/api/home'];
    if (hit != null) {
      final AnimetsuHome memory = _homeFrom(hit.data);
      if (!memory.isEmpty) return memory;
    }
    final JsonDiskCache? disk = await _ensureDisk();
    final dynamic saved = disk?.data('/api/home');
    if (saved != null) {
      final AnimetsuHome home = _homeFrom(saved);
      if (!home.isEmpty) return home;
    }
    // 0.2.71 — the speed fix. On a fresh install there is nothing on
    // disk yet, so Home used to sit on a spinner until the feed request
    // came back: the original AniBee paints its rows from a list stored
    // inside the app and looks instant next to it. This snapshot, taken
    // from the same feed, is that stored list: the first frame is a
    // whole page, and the live answer replaces it a moment later.
    final AnimetsuHome bundled = _homeFrom(await _bundledHome());
    return bundled.isEmpty ? null : bundled;
  }

  /// The `assets/home_feed.json` snapshot, parsed once and kept.
  static Map<String, dynamic>? _bundled;
  static Future<Map<String, dynamic>?>? _bundledLoading;

  static Future<Map<String, dynamic>?> _bundledHome() {
    final Map<String, dynamic>? ready = _bundled;
    if (ready != null) return Future<Map<String, dynamic>?>.value(ready);
    return _bundledLoading ??= rootBundle
        .loadString('assets/home_feed.json')
        .then((String raw) {
          final dynamic decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) _bundled = decoded;
          return _bundled;
        })
        .catchError((Object _) => null);
  }

  /// One shape for both paths above: a raw `/api/home` answer mapped to
  /// the six rows (empty for anything unusable).
  static AnimetsuHome _homeFrom(dynamic json) {
    if (json is! Map<String, dynamic>) return AnimetsuHome.empty;
    List<Anime> row(String key) => animetsuAnimeList(json[key]);
    return AnimetsuHome(
      trending: row('trending'),
      seasonal: row('seasonal'),
      popular: row('popular'),
      top: row('top'),
      movies: row('movies'),
      upcoming: row('upcoming'),
    );
  }

  /// Every episode of one AniList id, with its own still.
  Future<List<AnimetsuEpisode>> episodes(int anilistId) async {
    final dynamic json = await _get(
      '/api/anime/$anilistId/episodes',
      episodesTtl,
    );
    if (json is! List<dynamic>) return const <AnimetsuEpisode>[];
    final List<AnimetsuEpisode> out = <AnimetsuEpisode>[];
    for (final dynamic item in json) {
      if (item is! Map<String, dynamic>) continue;
      final AnimetsuEpisode? episode = AnimetsuEpisode.fromJson(item);
      if (episode != null) out.add(episode);
    }
    out.sort((AnimetsuEpisode a, AnimetsuEpisode b) => a.number - b.number);
    return out;
  }

  /// Episode metadata keyed by episode number.
  Future<Map<int, AnimetsuEpisode>> episodeMap(int anilistId) async {
    final List<AnimetsuEpisode> list = await episodes(anilistId);
    return <int, AnimetsuEpisode>{
      for (final AnimetsuEpisode episode in list) episode.number: episode,
    };
  }

  /// Search animetsu's own catalogue — the list the site shows under
  /// its search field. Empty for a query shorter than two letters, so
  /// nothing is loaded before the user types.
  Future<List<AnimetsuSearchHit>> search(String query) async {
    final String q = query.trim();
    if (q.length < 2) return const <AnimetsuSearchHit>[];
    final dynamic json = await _get(
      '/api/search?query=${Uri.encodeQueryComponent(q)}',
      searchTtl,
    );
    return animetsuSearchHits(json);
  }

  /// Full metadata for one AniList id (seasons, relations, studios...).
  /// Cached and returned raw; the typed helpers below read it.
  Future<Map<String, dynamic>?> info(int anilistId) async {
    final dynamic json = await _get('/api/anime/$anilistId', infoTtl);
    return json is Map<String, dynamic> ? json : null;
  }

  /// The seasons / movies / OVAs of a title's family, in release order,
  /// from the info answer. Empty when the info is unavailable.
  Future<List<AnimetsuSeason>> seasons(int anilistId) async {
    final Map<String, dynamic>? json = await info(anilistId);
    if (json == null) return const <AnimetsuSeason>[];
    return animetsuSeasons(json);
  }
}

class _Entry {
  const _Entry(this.data, this.at);

  final dynamic data;
  final DateTime at;
}

// ------------------------------------------------------------ mapping

/// Map one animetsu catalogue item onto the app's [Anime] by way of the
/// AniList shape AniListService already understands — one mapping, one
/// set of conventions (`id: 'anilist-<id>'`).
Anime? animetsuAnime(Map<String, dynamic> item) {
  final int? anilistId = (item['anilist_id'] as num?)?.toInt() ??
      (item['anilistId'] as num?)?.toInt();
  if (anilistId == null) return null;
  final Map<String, dynamic>? cover =
      item['cover_image'] as Map<String, dynamic>?;
  final Map<String, dynamic> media = <String, dynamic>{
    'id': anilistId,
    'idMal': (item['mal_id'] as num?)?.toInt(),
    'title': item['title'],
    'coverImage': <String, dynamic>{
      'extraLarge': cover?['extraLarge'] ?? item['img'] ?? item['poster'],
      'large': cover?['large'] ?? item['img'] ?? item['poster'],
    },
    'bannerImage': item['banner_image'] ?? item['banner'],
    'format': item['format'],
    'status': item['status'],
    'episodes': item['episodes'] ?? item['total_eps'],
    'seasonYear': item['seasonYear'] ?? item['year'],
    'averageScore': item['averageScore'],
    'genres': item['genres'],
    'description': item['description'],
    'nextAiringEpisode': item['nextAiringEpisode'],
  };
  return AniListService.animeFromMedia(media);
}

/// Map one of the Home feed's rows. Tolerant: bad items are skipped,
/// never fatal.
List<Anime> animetsuAnimeList(dynamic json) {
  if (json is! List<dynamic>) return const <Anime>[];
  final List<Anime> out = <Anime>[];
  final Set<String> seen = <String>{};
  for (final dynamic item in json) {
    if (item is! Map<String, dynamic>) continue;
    final Anime? anime = animetsuAnime(item);
    if (anime == null || !seen.add(anime.id)) continue;
    out.add(anime);
  }
  return out;
}

/// The `results` list of a `/api/search` answer, in the site's order.
List<AnimetsuSearchHit> animetsuSearchHits(dynamic json) {
  final dynamic raw = json is Map<String, dynamic> ? json['results'] : json;
  if (raw is! List<dynamic>) return const <AnimetsuSearchHit>[];
  final List<AnimetsuSearchHit> out = <AnimetsuSearchHit>[];
  final Set<String> seen = <String>{};
  for (final dynamic item in raw) {
    if (item is! Map<String, dynamic>) continue;
    final Anime? anime = animetsuAnime(item);
    if (anime == null || !seen.add(anime.id)) continue;
    out.add(
      AnimetsuSearchHit(
        anime: anime,
        meta: animetsuMetaLine(
          format: item['format'] as String?,
          episodes: (item['episodes'] as num?)?.toInt() ??
              (item['total_eps'] as num?)?.toInt() ??
              0,
          status: item['status'] as String?,
        ),
        seasonLine: animetsuSeasonLine(
          season: item['season'] as String?,
          year: (item['seasonYear'] as num?)?.toInt() ??
              (item['year'] as num?)?.toInt() ??
              0,
        ),
      ),
    );
  }
  return out;
}

/// "TV Show · 24 Episodes · FINISHED" — the line under a search result.
String animetsuMetaLine({
  String? format,
  int episodes = 0,
  String? status,
}) {
  final String kind = switch (format) {
    'MOVIE' => 'Movie',
    'ONA' => 'ONA',
    'OVA' => 'OVA',
    'SPECIAL' => 'Special',
    'TV_SHORT' => 'TV Short',
    'MUSIC' => 'Music',
    _ => 'TV Show',
  };
  final String count = episodes <= 0
      ? ''
      : episodes == 1
      ? '1 Episode'
      : '$episodes Episodes';
  final String state = switch (status) {
    'RELEASING' => 'AIRING',
    'FINISHED' => 'FINISHED',
    'NOT_YET_RELEASED' => 'NOT YET AIRED',
    'HIATUS' => 'HIATUS',
    'CANCELLED' => 'CANCELLED',
    _ => '',
  };
  return <String>[
    kind,
    if (count.isNotEmpty) count,
    if (state.isNotEmpty) state,
  ].join(' · ');
}

/// "Fall 2023" — the airing season under a search result. The year
/// alone when the season is unknown.
String animetsuSeasonLine({String? season, int year = 0}) {
  final String name = switch (season) {
    'WINTER' => 'Winter',
    'SPRING' => 'Spring',
    'SUMMER' => 'Summer',
    'FALL' => 'Fall',
    _ => '',
  };
  if (name.isEmpty) return year > 0 ? '$year' : '';
  return year > 0 ? '$name $year' : name;
}

/// `1999-10-20` / `1999-10-20T14:15:00Z` → `Oct 20, 1999` (the shape the
/// episode cards already print). '' stays ''.
String animetsuAirDate(String raw) {
  if (raw.trim().isEmpty) return '';
  final DateTime? at = DateTime.tryParse(raw.trim());
  if (at == null) return '';
  return DateFormat('MMM d, yyyy').format(at);
}

/// Put animetsu's episode metadata onto the app's episode list: title,
/// description, air date and — the point of all this — the episode's
/// own still. Episodes animetsu does not know keep what they had.
List<Episode> applyAnimetsuEpisodes(
  List<Episode> base,
  Map<int, AnimetsuEpisode> meta,
) {
  if (base.isEmpty || meta.isEmpty) return base;
  return base.map((Episode episode) {
    final AnimetsuEpisode? found = meta[episode.number];
    if (found == null) return episode;
    return episode.copyWith(
      title: found.title.isEmpty ? null : found.title,
      synopsis: found.synopsis.isEmpty ? null : found.synopsis,
      airDate: found.airDate.isEmpty ? null : found.airDate,
      thumbnailUrl: found.imageUrl,
    );
  }).toList();
}

/// The `seasons` list of an `/api/anime/{id}` answer, in release order.
/// `relation` is kept so a caller can tell a real next season from a
/// side story.
List<AnimetsuSeason> animetsuSeasons(Map<String, dynamic> info) {
  final dynamic raw = info['seasons'];
  if (raw is! List<dynamic>) return const <AnimetsuSeason>[];
  final List<AnimetsuSeason> out = <AnimetsuSeason>[];
  final Set<int> seen = <int>{};
  for (final dynamic item in raw) {
    if (item is! Map<String, dynamic>) continue;
    final int? id = (item['anilist_id'] as num?)?.toInt();
    if (id == null || !seen.add(id)) continue;
    final dynamic title = item['title'];
    String name = '';
    if (title is Map<String, dynamic>) {
      name = (title['english'] as String?) ??
          (title['romaji'] as String?) ??
          (title['native'] as String?) ??
          '';
    } else if (title is String) {
      name = title;
    }
    if (name.isEmpty) name = 'Season';
    final Map<String, dynamic>? cover =
        item['cover_image'] as Map<String, dynamic>?;
    out.add(
      AnimetsuSeason(
        anilistId: id,
        title: name,
        format: (item['format'] as String?) ?? 'TV',
        status: (item['status'] as String?) ?? '',
        coverUrl: (cover?['extraLarge'] as String?) ??
            (item['img'] as String?),
        year: (item['year'] as num?)?.toInt() ?? 0,
        episodes: (item['episodes'] as num?)?.toInt() ?? 0,
        relation: (item['relation'] as String?) ?? '',
      ),
    );
  }
  // Release order: the year, then the format keeps the main TV chain
  // together, like the site's own "Release order" strip.
  out.sort((AnimetsuSeason a, AnimetsuSeason b) {
    final int byYear = a.year.compareTo(b.year);
    if (byYear != 0) return byYear;
    return a.anilistId.compareTo(b.anilistId);
  });
  return out;
}
