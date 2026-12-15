import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:reicon_flutter/reicon_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_chrome.dart';
import '../models.dart';
import '../player/trailer_player.dart';
import '../services/anilist_service.dart';
import '../services/image_cache.dart';
import '../widgets/fast_image.dart';
import '../services/animetsu_service.dart';
import '../services/app_services.dart';
import '../services/kitsu_episodes.dart';
import '../services/miruro_resolver.dart';
import '../services/viewer_store.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/comments_section.dart';
import '../widgets/detail_sections.dart';
import '../widgets/episode_list.dart';
import '../widgets/page_route.dart';
import '../widgets/premium_picker.dart';
import '../widgets/reicon_icon.dart';
import '../widgets/server_sheet.dart';
import '../widgets/top_notification.dart';
import '../player/mini_player.dart';
import '../widgets/ui_kit.dart';
import '../widgets/search_overlay.dart';
import 'watch_screen.dart';

/// animetsu's dark surfaces: near-black page, one grey card tone, one
/// green for "airing". Local on purpose — the rest of the app keeps its
/// accent colour, this page is deliberately neutral.
const Color _kSurface = Color(0xFF1C1C1F);
const Color _kSurfaceLight = Color(0xFFF1F1F4);
const Color _kMuted = Color(0xFF9A9AA2);
const Color _kGreen = Color(0xFF4ADE80);

/// Detail screen.
/// Layout: banner -> title -> My List -> synopsis -> server row
/// (Anilili-style dropdown + SUB/DUB + status) -> episodes. The banner
/// is the poster image only (0.2.5: the YouTube trailer embed failed
/// on the phone with Error 153, so trailers are gone entirely).
class DetailScreen extends StatefulWidget {
  const DetailScreen({
    super.key,
    required this.anime,
    required this.store,
    required this.services,
    this.autoPlay = false,
    this.resumeDirectly = false,
    this.player,
  });

  final Anime anime;
  final SettingsStore store;
  final AppServices services;

  /// Home "Watch Now" opens straight into the full player.
  final bool autoPlay;

  /// 0.2.49: Continue Watching taps. The page never shows: a short
  /// "Resuming episode" screen holds the spot, the stream is resolved,
  /// and the WATCH page REPLACES this route — so Back from the video
  /// goes straight Home instead of through the anime page first.
  final bool resumeDirectly;

  /// Player engine, injected by tests (constructed in runAsync —
  /// Player()'s initializer handshake stalls in the fake-time zone).
  /// Production passes null and Detail creates its own.
  final TrailerPlayer? player;

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  /// Owned player, unless it was handed to the mini window (0.2.49):
  /// then the mini window disposes it and a new one is created the
  /// next time this page needs to play something.
  late TrailerPlayer _trailer;

  TrailerPlayer _ensureTrailer() {
    if (_trailer.isDisposed) {
      _trailer = widget.player ?? TrailerPlayer();
    }
    return _trailer;
  }

  late List<Episode> _episodes;

  /// The anime shown on this screen. Starts as the opened anime;
  /// the season selector (0.2.8) swaps it for another season's entry
  /// (same title family, own episodes) via mediaById.
  late Anime _anime;

  String _subDub = 'Sub';
  bool _connecting = false;
  Timer? _connectTimer;

  /// Season chain (0.2.8): AniList SEQUEL/PREQUEL relations. Empty =
  /// single season → no selector is shown.
  List<SeasonInfo> _seasons = <SeasonInfo>[];
  bool _selectingSeason = false;

  /// 0.2.42: the Related tab used to answer "No other seasons…" while
  /// the family query was still running (or had failed), which read as
  /// a broken tab. Both states are now real states.
  bool _seasonsLoading = true;

  /// 0.2.44: true when the family lookup itself failed (network, rate
  /// limit, unresolvable title). "No other seasons" used to be the
  /// answer to a failed request too, which read as "this show has no
  /// other seasons" — Jujutsu Kaisen said that with seven entries.
  bool _seasonsFailed = false;

  /// 0.2.35 — the overhauled page's extra data. All three are
  /// best-effort and independent: a failure leaves the page with the
  /// blocks it already had, never an error state.
  ///
  ///  * [AnimeStats] — likes / dislikes / views from AniList.
  ///  * [MediaDetails] — banner, studio, duration, source (AniList).
  ///  * [_similar] — "More like this" (AniList recommendations).
  AnimeStats? _stats;
  bool _statsLoading = false;

  /// 0.2.40: the AniList id this title resolved to, kept for the whole
  /// visit. Catalogue / Continue-Watching entries arrive with no
  /// `anilistId`, and every extra block used to resolve its own — the
  /// characters / staff request was skipped outright because the anime
  /// still had none, which is why cast was missing on most titles.
  int? _resolvedAnilistId;
  MediaDetails? _details;
  List<Anime> _similar = const <Anime>[];
  bool _similarLoading = false;

  /// In-flight season-chain load (0.2.30): autoPlay waits for it
  /// so the season number is attached before resolving.
  Future<void>? _seasonsFuture;

  /// Debrid source selected in the server sheet ('torbox' |
  /// 'realdebrid'), or null for a normal Miruro/Anikoto server.
  String? _selectedDebrid;

  SettingsStore get _store => widget.store;
  AppServices get _services => widget.services;

  @override
  void initState() {
    super.initState();
    _anime = widget.anime;
    // 0.2.33: remember the last SUB / DUB choice; 'auto' (the default)
    // starts on sub, which is what every source offers.
    _subDub = widget.store.audioPreference == 'dub' ? 'Dub' : 'Sub';
    _trailer = widget.player ?? TrailerPlayer();
    _episodes = mockEpisodes(_anime);
    // 0.2.61: this page is only ever seen for the second it takes to
    // resolve the episode (Continue Watching replaces it), and it used
    // to show the navigation pill floating over the loading card.
    if (widget.resumeDirectly) AppChrome.instance.hideNav(this);
    unawaited(_viewer.load());
    _seasonsFuture = _loadSeasons();
    // 0.2.20: one request paints the banner, trailer, cast, stats and
    // "more like this" together — the page is whole when it lands.
    // 0.2.72: and it REPLACES _loadDetails(). Both asked AniList for the
    // same entry at the same moment, so every page opened spent two of
    // the 30 requests a minute on one answer. The bundle fills the
    // synopsis / episode count / next airing itself (see below); the
    // separate call is kept only as the fallback when the bundle fails.
    unawaited(_loadBundle());
    unawaited(_loadEpisodeThumbnails());
    unawaited(_loadEpisodeMetadata());
    if (widget.autoPlay) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        // 0.2.30: wait for the season chain so Continue Watching
        // resumes with the season number attached — without it the
        // title-based resolvers play S1. Bounded: a slow chain
        // must not stall playback.
        // 0.2.62: 1.5 s, not 8. The chain is a nice-to-have (it attaches
        // the season number); playback must never sit on a loading card
        // waiting for it. If it has not landed by then, the resolve runs
        // by title exactly as it does everywhere else.
        try {
          await _seasonsFuture?.timeout(const Duration(milliseconds: 1500));
        } catch (_) {}
        if (mounted && _episodes.isNotEmpty) _openFullPlayer();
      });
    }
  }

  /// Fill in what the opener didn't know (0.2.13): airing titles
  /// opened from Home/Search often arrive with an empty synopsis
  /// and episodeCount 0 (AniList `episodes` is null while a series
  /// airs), so Detail showed a blank synopsis and the generic "No
  /// episodes available yet". Fetch the full media entry and merge
  /// the synopsis, the aired episode count (nextAiringEpisode.episode
  /// - 1, via [animeFromMedia]) and the upcoming EP + air date.
  /// Best-effort — failure leaves the opener's data as-is. Runs
  /// before the thumbnails load so the merged anime is the one the
  /// thumbnail identity guard sees.
  Future<void> _loadDetails() async {
    if (_anime.synopsis.isNotEmpty &&
        _anime.episodeCount > 0 &&
        _anime.nextEpisode != null) {
      return;
    }
    final int? anilistId = await _anilistId();
    if (anilistId == null) return;
    final Anime? full = await _services.anilist.mediaById(anilistId);
    if (!mounted || full == null) return;
    final bool needsSynopsis =
        _anime.synopsis.isEmpty && full.synopsis.isNotEmpty;
    final bool needsEpisodes =
        _anime.episodeCount == 0 && full.episodeCount > 0;
    final bool needsAiring =
        _anime.nextEpisode == null && full.nextEpisode != null;
    if (!needsSynopsis && !needsEpisodes && !needsAiring) return;
    setState(() {
      _anime = _anime.copyWith(
        synopsis: needsSynopsis ? full.synopsis : null,
        episodeCount: needsEpisodes ? full.episodeCount : null,
        nextEpisode: needsAiring ? full.nextEpisode : null,
        nextEpisodeIn: needsAiring ? full.nextEpisodeIn : null,
        nextEpisodeAt: needsAiring ? full.nextEpisodeAt : null,
      );
      if (needsEpisodes) _episodes = mockEpisodes(_anime);
    });
    if (needsEpisodes) {
      unawaited(_loadEpisodeThumbnails());
      unawaited(_loadEpisodeMetadata());
    }
  }

  /// Fetch the season chain for this anime (one GraphQL query when
  /// there is no sequel/prequel — the walk stops at the first hop).
  /// Failure = no selector; the episode list stays as-is.
  /// 0.2.9: most catalogue titles have NO stored anilistId (My Hero
  /// Academia didn't — the 0.2.8 phone test showed no selector), so
  /// resolve by title first, exactly like the Miruro resolver does.
  /// Unresolvable = no selector, episode list as-is.
  Future<void> _loadSeasons() async {
    final int? anilistId = await _anilistId();
    if (anilistId == null) {
      if (mounted) {
        setState(() {
          _seasonsLoading = false;
          _seasonsFailed = true;
        });
      }
      return;
    }
    // 0.2.33: the whole FAMILY, not just the TV chain — movies, OVAs,
    // specials and ONAs are part of the story and belong in the row.
    final ({List<SeasonInfo> entries, bool failed}) family = await _services
        .anilist
        .fetchFamily(anilistId);
    List<SeasonInfo> seasons = family.entries;
    bool failed = family.failed;
    if (!mounted) return;
    // 0.2.11: AniList's relation walk cannot always answer (a season
    // with no edge yet, a rate limit, a dead query), and an empty family
    // meant no season tiles and no "Next season" card at all. animetsu
    // lists the same family in one cached request — use it when AniList
    // came back short.
    if (seasons.length < 2) {
      final List<SeasonInfo> fromSite = seasonInfosFromAnimetsu(
        await _services.animetsu.seasons(anilistId),
      );
      if (!mounted) return;
      if (fromSite.length > seasons.length) {
        seasons = fromSite;
        failed = false;
      }
    }
    // 0.2.30: heal the season number for entries opened from Search /
    // Continue Watching, which never carried one — without it the
    // title-based resolvers play S1.
    final int? number = _anime.anilistId == null
        ? null
        : seasonNumberFor(_anime.anilistId!, seasons);
    setState(() {
      _seasons = seasons;
      _seasonsLoading = false;
      _seasonsFailed = failed;
      if (number != null && _anime.seasonNumber != number) {
        _anime = _anime.copyWith(seasonNumber: number);
      }
    });
  }

  /// Retry from the Related tab (0.2.42) — a dead family query used to
  /// leave an empty tab with no way out but backing out of the page.
  void _retrySeasons() {
    setState(() {
      _seasonsLoading = true;
      _seasonsFailed = false;
    });
    unawaited(_loadSeasons());
  }

  /// Per-episode thumbnails from AniList `streamingEpisodes` (0.2.9):
  /// same id resolution as _loadSeasons. Best-effort — failure or
  /// no thumbnails = poster fallback per episode. The map is
  /// applied to _episodes once (cached in the episode list
  /// itself), so scrolling never re-fetches. The identity guard
  /// drops a stale response if the user switched seasons mid-fetch.
  Future<void> _loadEpisodeThumbnails() async {
    final int? anilistId = await _anilistId();
    if (anilistId == null) return;
    // 0.2.11: animetsu's own episode stills first — one real screencap
    // per episode (the pictures the site shows), plus that episode's
    // title, description and air date. AniList's `streamingEpisodes`
    // (a handful of "Episode 1" stills) stays as the fallback.
    final Map<int, AnimetsuEpisode> stills = await _services.animetsu
        .episodeMap(anilistId);
    if (!mounted) return;
    if (_anime.anilistId != null && _anime.anilistId != anilistId) return;
    if (stills.isNotEmpty) {
      setState(() {
        _episodes = applyAnimetsuEpisodes(_episodes, stills);
      });
      return;
    }
    final Map<int, String> thumbs = await _services.anilist
        .fetchEpisodeThumbnails(anilistId, episodeCount: _anime.episodeCount);
    if (!mounted || thumbs.isEmpty) return;
    if (_anime.anilistId != null && _anime.anilistId != anilistId) return;
    setState(() {
      _episodes = _episodes
          .map(
            (Episode ep) => thumbs.containsKey(ep.number)
                ? ep.copyWith(thumbnailUrl: thumbs[ep.number])
                : ep,
          )
          .toList();
    });
  }

  /// Real per-season episode metadata from Kitsu (0.2.31): the list
  /// was built from mockEpisodes, so every season showed the same
  /// fake titles/dates — the 0.2.30 phone test proved it (S5
  /// selected, count right at 25, cards all fake S1 data). Kitsu
  /// maps the selected season's AniList id to its own entry and
  /// returns real titles, synopses, air dates, thumbnails and
  /// lengths, merged onto the placeholder list by episode number.
  /// Best-effort — failure or no Kitsu entry = the neutral
  /// 'Episode N' placeholders stay. The id guard drops a stale
  /// response if the user switched seasons mid-fetch (same pattern
  /// as _loadEpisodeThumbnails, but by id rather than object
  /// identity — _loadSeasons rebuilds _anime with copyWith, which
  /// would fail an identity check).
  Future<void> _loadEpisodeMetadata() async {
    final int? anilistId = await _anilistId();
    if (anilistId == null) return;
    // 0.2.11: when animetsu already described every episode (title,
    // description, air date, still) this second request is one more
    // wait for nothing — and its late answer used to overwrite the
    // real screencap. Animetsu is cached by then, so the check is free.
    final Map<int, AnimetsuEpisode> animetsu = await _services.animetsu
        .episodeMap(anilistId);
    if (!mounted) return;
    if (animetsu.isNotEmpty) return;
    final List<KitsuEpisodeMeta> metas = await _services.kitsuEpisodes
        .fetchForAnilistId(anilistId, episodeCount: _anime.episodeCount);
    if (!mounted || metas.isEmpty) return;
    if (_anime.anilistId != null && _anime.anilistId != anilistId) return;
    final Map<int, KitsuEpisodeMeta> byNumber = <int, KitsuEpisodeMeta>{
      for (final KitsuEpisodeMeta meta in metas) meta.number: meta,
    };
    setState(() {
      _episodes = _episodes.map((Episode ep) {
        final KitsuEpisodeMeta? meta = byNumber[ep.number];
        if (meta == null) return ep;
        return ep.copyWith(
          title: meta.title,
          synopsis: meta.synopsis,
          airDate: meta.airDate,
          duration: meta.durationString,
          // 0.2.11: never overwrite a still animetsu already gave us —
          // this metadata call lands later and used to replace the real
          // screencap with the poster fallback.
          thumbnailUrl: ep.thumbnailUrl ?? meta.thumbnailUrl,
        );
      }).toList();
    });
  }

  /// The AniList id for this title, resolving once per visit (0.2.40).
  ///
  /// 0.2.72: one lookup for the whole page. The bundle, the family, the
  /// stills and the episode metadata all ask for the id at the same
  /// moment; a title with no stored id used to start four identical
  /// search requests, and each one waited for a slot.
  Future<int?>? _idLookup;

  Future<int?> _anilistId() {
    final int? known = _anime.anilistId ?? _resolvedAnilistId;
    if (known != null) return Future<int?>.value(known);
    return _idLookup ??= _services.anilist.resolveId(_anime.title).then((
      int? id,
    ) {
      if (id != null) _resolvedAnilistId = id;
      return id;
    });
  }

  /// 0.2.20: THE WHOLE PAGE FROM ONE REQUEST.
  ///
  /// The page used to ask AniList separately for the overview facts, the
  /// stats, the characters / staff and "more like this", behind a queue
  /// of two. Every block then waited its turn, which is why the banner,
  /// trailer, cast and related sections were still grey on first open and
  /// only filled in after the user left the page and came back (by then
  /// the answers were cached).
  ///
  /// Now one request answers all of it. The artwork it brings is pulled
  /// ahead too, so the pictures are on the phone before the blocks draw.
  /// If that single request fails, the old separate requests run instead
  /// — the page is never left half empty.
  Future<void> _loadBundle() async {
    final int? anilistId = await _anilistId();
    if (anilistId == null || !mounted) return;
    setState(() {
      _statsLoading = true;
      _similarLoading = true;
    });
    final MediaBundle? bundle = await _services.anilist.detailBundle(anilistId);
    if (!mounted || !_sameEntry(anilistId)) return;
    if (bundle == null) {
      unawaited(_loadDetails());
      unawaited(_loadPeople(anilistId));
      unawaited(_loadExtras());
      return;
    }
    final Anime? full = bundle.anime;
    setState(() {
      _details = bundle.details ?? _details;
      _stats = bundle.stats ?? _stats;
      _people = bundle.people ?? _people;
      if (bundle.similar.isNotEmpty) _similar = bundle.similar;
      _statsLoading = false;
      _similarLoading = false;
      if (full != null) {
        final bool needsSynopsis =
            _anime.synopsis.isEmpty && full.synopsis.isNotEmpty;
        final bool needsEpisodes =
            _anime.episodeCount == 0 && full.episodeCount > 0;
        final bool needsAiring =
            _anime.nextEpisode == null && full.nextEpisode != null;
        if (needsSynopsis || needsEpisodes || needsAiring) {
          _anime = _anime.copyWith(
            synopsis: needsSynopsis ? full.synopsis : null,
            episodeCount: needsEpisodes ? full.episodeCount : null,
            nextEpisode: needsAiring ? full.nextEpisode : null,
            nextEpisodeIn: needsAiring ? full.nextEpisodeIn : null,
            nextEpisodeAt: needsAiring ? full.nextEpisodeAt : null,
          );
          if (needsEpisodes) _episodes = mockEpisodes(_anime);
        }
      }
    });
    // The pictures the new blocks are about to draw, pulled ahead so the
    // banner, the cast photos and the recommendations are not grey.
    final MediaPeople? people = bundle.people;
    unawaited(
      ImageDiskCache.instance.prefetch(<String?>[
        bundle.details?.bannerUrl,
        if (people != null)
          for (final CharacterEntry c in people.characters) ...<String?>[
            c.imageUrl,
            c.voiceActorImageUrl,
            c.voiceActorEnglishImageUrl,
          ],
        for (final Anime a in bundle.similar) a.posterUrl,
      ]),
    );
  }

  /// 0.2.21: the trailer card's own picture — YouTube's small still (some
  /// 15 KB) instead of the wide banner (hundreds of KB). The card used to
  /// wait for that banner, so it sat as a dark box with only the red play
  /// badge.
  String? _trailerThumb(MediaDetails? details) {
    final String? id = details?.trailerVideoId;
    if (id == null || id.isEmpty) return null;
    return 'https://i.ytimg.com/vi/$id/hqdefault.jpg';
  }

  /// AniList stats + overview facts + "more like this" (0.2.35).
  ///
  /// The detail page shows what the streaming reference sites show:
  /// likes / dislikes / views (AniList), an overview block (AniList), a
  /// release-ordered RELATED list (already fetched by _loadSeasons)
  /// and a MORE LIKE THIS row. Each piece is independent and
  /// best-effort — a dead Jikan or AniList call leaves the page
  /// readable, never broken. Runs once per opened entry (and again
  /// when the season selector switches entries).
  Future<void> _loadExtras() async {
    final int? anilistId = await _anilistId();
    if (anilistId == null || !mounted) return;
    // 0.2.37: characters + staff for the overview tab (own request,
    // so a schema change there can never break the rest of the page).
    // 0.2.40: fired FIRST, with the resolved id — it used to wait on
    // `_anime.anilistId` (null for most titles) and never ran.
    unawaited(_loadPeople(anilistId));
    if (mounted) {
      setState(() {
        _statsLoading = true;
        _similarLoading = true;
      });
    }
    // 0.2.42: the overview facts, the stats and "More like this" are
    // three independent requests. They used to run one after another,
    // so one slow query held the other two for up to 15 s each — the
    // page looked stuck. They run together now, and each block paints
    // as soon as its own answer lands.
    await Future.wait<void>(<Future<void>>[
      _loadOverviewDetails(anilistId),
      _loadStats(anilistId),
      _loadSimilar(anilistId),
    ]);
  }

  Future<void> _loadOverviewDetails(int anilistId) async {
    final MediaDetails? details = await _services.anilist.mediaDetails(
      anilistId,
    );
    if (!mounted || !_sameEntry(anilistId)) return;
    if (details != null) setState(() => _details = details);
  }

  Future<void> _loadStats(int anilistId) async {
    // 0.2.36: the stats come from AniList itself — one query on the id
    // we already have, no MAL account, no second service.
    final AnimeStats? stats = await _services.anilist.statsFor(anilistId);
    if (!mounted || !_sameEntry(anilistId)) return;
    setState(() {
      _stats = stats;
      _statsLoading = false;
    });
  }

  Future<void> _loadSimilar(int anilistId) async {
    List<Anime> recs = await _services.anilist.recommendationsFor(anilistId);
    if (!mounted || !_sameEntry(anilistId)) return;
    if (recs.isEmpty) {
      recs = await _services.anilist.similarByGenre(
        _anime.genres,
        excludeId: anilistId,
      );
      if (!mounted || !_sameEntry(anilistId)) return;
    }
    setState(() {
      _similar = recs;
      _similarLoading = false;
    });
  }

  /// Switch the episode list to another season: load that season's
  /// own AniList entry and rebuild the episodes through the existing
  /// path (mockEpisodes + the same resolver). The banner, title,
  /// synopsis and rating follow the season's own entry.
  /// 0.2.11 — switch to another season / movie / OVA.
  ///
  /// The page switches AT ONCE from the family row we already hold, then
  /// the AniList entry fills in the banner, synopsis, score and status
  /// when it arrives. It used to wait for that lookup first: on a slow
  /// or rate-limited connection the tile did nothing (or showed a
  /// message) — the dead taps the user reported on the Related tab and
  /// on the "Next season" card.
  Future<void> _selectSeason(SeasonInfo season) async {
    if (_selectingSeason ||
        season.id == (_anime.anilistId ?? _resolvedAnilistId)) {
      return;
    }
    setState(() {
      // 0.2.11: not a loading flag any more — the page has already
      // switched, so another tile stays tappable.
      _selectingSeason = false;
      // 0.2.30: carry the chain position into the new entry — the
      // resolvers need it to tell S2+ from S1 (same title). A movie /
      // OVA / special has no position, so it stays standalone.
      _anime = animeFromSeasonInfo(season);
      _resolvedAnilistId = season.id;
      // The new entry carries its own id, so the old lookup is done.
      _idLookup = null;
      _episodes = mockEpisodes(_anime);
      // 0.2.35: a new entry has its own AniList stats, overview and
      // recommendations — drop the old ones instead of showing the
      // previous season's numbers.
      _stats = null;
      _details = null;
      _people = null;
      _showAllCharacters = false;
      _similar = const <Anime>[];
    });
    unawaited(_loadBundle());
    unawaited(_loadEpisodeThumbnails());
    unawaited(_loadEpisodeMetadata());
    // The full entry (banner, synopsis, rating, status) arrives after
    // the page has already switched. A failure here leaves the page on
    // the family data — never a dead tap.
    final Anime? full = await _services.anilist.mediaById(season.id);
    if (!mounted) return;
    setState(() {
      if (full == null || _anime.anilistId != season.id) return;
      _anime = full.copyWith(
        seasonNumber: season.tvIndex > 0 ? season.tvIndex : full.seasonNumber,
      );
      // A movie / OVA reports 0 episodes on AniList; the family row had
      // the real count, so only rebuild when the full entry disagrees.
      if (_anime.episodeCount > 0 && _anime.episodeCount != _episodes.length) {
        _episodes = mockEpisodes(_anime);
      }
    });
    if (full != null) {
      unawaited(_loadBundle());
      unawaited(_loadEpisodeThumbnails());
      unawaited(_loadEpisodeMetadata());
    }
  }

  /// 0.2.49: a player handed to the mini window is no longer ours to
  /// dispose — the mini window owns it (and saves the position when it
  /// closes). Disposing it here is what turned the mini window black
  /// and silent after leaving the watch page.
  bool get _trailerHandedOff =>
      identical(MiniPlayerController.instance.player, _trailer);

  /// 0.2.50: the Continue Watching route replaces this page, so the
  /// watch page takes the player over — disposing it here would kill
  /// the video that page is about to play.
  bool _playerGivenAway = false;

  /// The Continue Watching splash: the album art, the episode it is
  /// about to resume, and a spinner. Nothing else — the anime page is
  /// never rendered on this path.
  Widget _buildResumeSplash(BuildContext context) {
    final int episode =
        _store.progressEpisodeFor(_anime) ?? _anime.currentEpisode ?? 1;
    // 0.2.61: a quiet black boot screen with no navigation pill — the
    // poster, the episode it is about to resume, and one thin progress
    // line. Nothing that looks like a page the user has to dismiss.
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 148,
                  height: 83,
                  child: NetImage(url: _anime.posterUrl),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                _anime.title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                'Resuming episode $episode',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.55),
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: 120,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: const LinearProgressIndicator(
                    minHeight: 3,
                    backgroundColor: Color(0xFF232329),
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _connectTimer?.cancel();
    if (widget.resumeDirectly) AppChrome.instance.showNav(this);
    if (!_trailerHandedOff && !_playerGivenAway) _trailer.dispose();
    super.dispose();
  }

  /// Opens the Anilili-style server sheet; on pick, switches the
  /// preferred server and shows "Reconnecting..." briefly. A Debrid
  /// pick stores the debrid choice instead (playback resolves
  /// through the debrid API when PLAY is tapped).
  Future<void> _showServerSheet() async {
    final ({String server, String subDub, String? debrid})? result =
        await showServerSheet(
          context: context,
          store: _store,
          currentServer: _store.preferredServer,
          subDub: _subDub,
          currentDebrid: _selectedDebrid,
          // 0.2.33: SUB / DUB applies immediately — the sheet closes
          // and the next play resolves in that audio, no server switch.
          onAudioChanged: (String lang) {
            setState(() => _subDub = lang);
            unawaited(_store.setAudioPreference(lang.toLowerCase()));
            Navigator.of(context).pop();
          },
        );
    if (result == null) return;
    if (result.debrid != null) {
      await _store.setPreferredServer(result.server);
      setState(() {
        _subDub = result.subDub;
        _selectedDebrid = result.debrid;
        _connecting = true;
      });
    } else {
      await _store.setPreferredServer(result.server);
      setState(() {
        _subDub = result.subDub;
        _selectedDebrid = null;
        _connecting = true;
      });
    }
    _connectTimer?.cancel();
    _connectTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _connecting = false);
    });
  }

  /// Resolve a real stream for an episode, with a progress dialog
  /// (status text + Cancel). Returns null when resolve fails or the
  /// user cancels — the caller shows the error state, never a blank
  /// player.
  Future<ResolvedStream?> _resolveForEpisode(Episode episode) async {
    bool cancelled = false;
    bool dialogOpen = true;
    final ValueNotifier<String> status = ValueNotifier<String>(
      'Finding sources…',
    );
    final Future<ResolvedStream?> work = _services.resolveEpisode(
      anime: _anime,
      episode: episode.number,
      subDub: _subDub,
      store: _store,
      debrid: _selectedDebrid,
      // 0.2.11: the chosen server is actually routed now (before,
      // every non-debrid resolve silently went to Miruro).
      server: _store.preferredServer,
      onProgress: (String s) {
        if (!cancelled) status.value = s;
      },
      isCancelled: () => cancelled,
    );
    // Close the dialog the moment the work finishes.
    unawaited(
      work.then((_) {
        if (dialogOpen && mounted) Navigator.of(context).pop();
      }),
    );
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return PopScope(
          canPop: false,
          child: AlertDialog(
            title: Text(
              'Episode ${episode.number}',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            content: ValueListenableBuilder<String>(
              valueListenable: status,
              builder: (BuildContext context, String value, Widget? _) {
                return Row(
                  children: <Widget>[
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: Text(value)),
                  ],
                );
              },
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () {
                  cancelled = true;
                  Navigator.of(context).pop();
                },
                child: const Text('Cancel'),
              ),
            ],
          ),
        );
      },
    );
    dialogOpen = false;
    status.dispose();
    if (cancelled) return null;
    return work;
  }

  /// Real-stream error dialog: Retry / Close. Never a blank player.
  Future<void> _showResolveError(String message, Episode episode) async {
    final String? choice = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Couldn\'t load episode'),
        content: Text(message),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop('retry'),
            child: const Text('Retry'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (choice == 'retry') {
      await _openFullPlayer(episode: episode);
    }
  }

  Future<void> _openFullPlayer({
    Episode? episode,
    bool markPlayed = true,
  }) async {
    _ensureTrailer();
    // 0.2.13: nothing to play yet (unreleased season) — PLAY is
    // hidden in that state, but guard here too: `_episodes.first`
    // would throw on an empty list.
    if (_episodes.isEmpty) return;
    final Episode initial =
        episode ??
        _episodes.firstWhere(
          (Episode e) =>
              e.number ==
              (_store.progressEpisodeFor(_anime) ?? _anime.currentEpisode ?? 1),
          orElse: () => _episodes.first,
        );
    // M2: resolve a REAL stream first — never open the player on a
    // placeholder for an episode tap.
    final ResolvedStream? stream = await _resolveForEpisode(initial);
    if (stream == null) {
      if (!mounted) return;
      await _showResolveError(
        _services.anisuge.lastError ??
            _services.anikage.lastError ??
            _services.animesama.lastError ??
            _services.miruro.lastError ??
            'No sources found for episode ${initial.number}. '
                'Check your connection or try another server.',
        initial,
      );
      return;
    }
    if (markPlayed) {
      _store.markProgress(_anime, initial.number);
      _autoStatus(initial);
    }
    await _openPlayerWithStream(stream: stream, initial: initial);
  }

  /// The player picked another server: remember the choice (Detail's
  /// resolver reads these fields on the next resolve).
  Future<void> _onPlayerServerChanged(
    String server,
    String subDub,
    String? debrid,
  ) async {
    await _store.setPreferredServer(server);
    _subDub = subDub;
    _selectedDebrid = debrid;
  }

  /// 0.2.41: an episode opens the WATCH PAGE, not the full-screen
  /// player — video inline at the top, series info, actions, comments,
  /// tabs and the episode list below it (the reference layout). Full
  /// screen is the expand button on that page, which hands it the same
  /// player and stream.
  Future<void> _openPlayerWithStream({
    required ResolvedStream stream,
    required Episode initial,
  }) async {
    // 0.2.55: the small box now lives until it is closed, so starting
    // another episode from this page must take the box away first —
    // otherwise two episodes would play at once.
    await MiniPlayerController.instance.closeIfOther(_ensureTrailer());
    if (!mounted) return;
    final Route<void> route = SmoothPageRoute<void>(
      builder: (BuildContext context) => WatchScreen(
        ownsPlayer: widget.resumeDirectly,
        store: _store,
        services: _services,
        anime: _anime,
        episodes: _episodes,
        initialEpisode: initial,
        trailer: _ensureTrailer(),
        stream: stream,
        subDub: _subDub,
        popularity: _stats?.popularity ?? 0,
        related: _relatedAnime(),
        similar: _similar,
        episodeComments: _viewer.options.comments,
        onEpisodeChanged: _onPlayerEpisodeChanged,
        onServerChanged: _onPlayerServerChanged,
        onOpenAnime: _openAnimePage,
        // 0.2.55: opened from this page, so it sits directly above
        // it — tapping the title just closes the watch page.
        animePageBelow: !widget.resumeDirectly,
      ),
    );
    // 0.2.49: the resume path REPLACES this page — the user lands on
    // the episode, and Back from it never re-shows the anime page.
    if (widget.resumeDirectly) {
      _playerGivenAway = true;
      await Navigator.of(context).pushReplacement(route);
      return;
    }
    await Navigator.of(context).push(route);
    if (!mounted) return;
    // The watch page already handed a still-playing episode to the
    // mini window — leave it alone (stopping it here is what made the
    // window black).
    if (identical(MiniPlayerController.instance.player, _trailer)) {
      return;
    }
    // Back from the watch page (0.2.49): YouTube behaviour — if the
    // episode is still playing it shrinks into the floating mini
    // window instead of dying, so the user can keep browsing and come
    // back. Only a paused/ended player is stopped.
    final bool playing =
        _trailer.loaded &&
        _trailer.player.state.playing &&
        _trailer.player.state.position > Duration.zero;
    if (playing) {
      final int episode = _store.progressEpisodeFor(_anime) ?? initial.number;
      MiniPlayerController.instance.attach(
        _trailer,
        title: _anime.title,
        subtitle: 'Episode $episode',
        owned: true,
        store: _store,
        anime: _anime,
        episode: episode,
        services: _services,
        episodes: _episodes,
        stream: stream,
        subDub: _subDub,
        debrid: _selectedDebrid,
      );
    } else {
      await _trailer.stop();
    }
  }

  /// The family's other seasons / movies as poster entries (Related tab
  /// of the watch page). The current entry is left out.
  List<Anime> _relatedAnime() {
    final List<Anime> out = <Anime>[];
    for (final SeasonInfo season in _seasons) {
      if (season.id == _anime.anilistId) continue;
      out.add(
        Anime(
          id: 'anilist-${season.id}',
          anilistId: season.id,
          title: season.title,
          rating: 0,
          year: season.year ?? 0,
          episodeCount: season.episodes,
          genres: const <String>[],
          synopsis: '',
          gradient: const <Color>[],
          posterUrl: season.coverUrl,
        ),
      );
    }
    return out;
  }

  /// Open another title from the watch page's Related / More like this
  /// tabs — a new Detail page on top of this one.
  void _openAnimePage(Anime anime) {
    Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (BuildContext context) =>
            DetailScreen(anime: anime, store: _store, services: _services),
      ),
    );
  }

  void _onPlayerEpisodeChanged(Episode episode) {
    _store.markProgress(_anime, episode.number);
    _autoStatus(episode);
  }

  /// Playing an episode puts it in the Collection lists automatically:
  /// last episode → Finished, anything else → Watching. The status is
  /// also pushed to AniList + MAL when the user is logged in (M2).
  void _autoStatus(Episode episode) {
    final String status = episode.number >= _anime.episodeCount
        ? 'finished'
        : 'watching';
    _store.setListStatus(_anime, status);
    unawaited(
      _services.pushListStatus(store: _store, anime: _anime, status: status),
    );
  }

  String _statusLabel(String? status) {
    switch (status) {
      case 'watching':
        return 'Watching';
      case 'finished':
        return 'Completed';
      case 'plan':
        return 'Plan to Watch';
      case 'dropped':
        return 'Dropped';
      case 'paused':
        return 'On hold';
      case 'repeating':
        return 'Rewatching';
      default:
        return 'Not in list';
    }
  }

  Future<void> _pickListStatus() async {
    final String? current = _store.statusOf(_anime);
    final String? picked = await showPremiumPicker<String>(
      context: context,
      title: 'My List',
      selected: current,
      options: const <PremiumPickerOption<String>>[
        PremiumPickerOption(value: 'plan', label: 'Plan to Watch'),
        PremiumPickerOption(value: 'watching', label: 'Watching'),
        PremiumPickerOption(value: 'finished', label: 'Completed'),
        PremiumPickerOption(value: 'dropped', label: 'Dropped'),
        PremiumPickerOption(value: 'paused', label: 'On hold'),
        PremiumPickerOption(value: 'repeating', label: 'Rewatching'),
        PremiumPickerOption(
          value: '',
          label: 'Remove from list',
          destructive: true,
        ),
      ],
    );
    if (picked == null) return;
    if (picked.isEmpty) {
      _store.setListStatus(_anime, null);
    } else {
      _store.setListStatus(_anime, picked);
      unawaited(
        _services.pushListStatus(store: _store, anime: _anime, status: picked),
      );
    }
  }

  /// 0.2.60: queue every episode of this season that is not on disk.
  /// Each one resolves + downloads through the normal downloader, so a
  /// killed app resumes the queue on the next launch.
  Future<void> _downloadSeason() async {
    final List<Episode> todo = _episodes
        .where(
          (Episode e) =>
              _store.downloadStatus['${_anime.id}:${e.number}'] != 'downloaded',
        )
        .toList();
    if (todo.isEmpty) {
      TopNotification.show(
        context,
        'This season is already downloaded.',
        neutral: true,
      );
      return;
    }
    TopNotification.show(
      context,
      'Queued ${todo.length} episodes — they keep downloading in the background.',
      success: true,
    );
    await _services.downloadSeason(
      anime: _anime,
      episodes: todo,
      store: _store,
      subDub: _subDub,
    );
  }

  /// Real download (0.2.5): resolve the episode's stream, then hand
  /// it to the app-lifetime DownloadService — a real HLS/file download
  /// with resume, not the old timer animation. Tapping again cancels
  /// (downloading) or deletes the file (downloaded).
  Future<void> _toggleDownload(Episode episode) async {
    final String key = '${_anime.id}:${episode.number}';
    final String? status = _store.downloadStatus[key];
    if (status == 'downloaded' || status == 'downloading') {
      await _services.downloads.removeDownload(key, _store);
      return;
    }
    final ResolvedStream? stream = await _resolveForEpisode(episode);
    if (stream == null || !mounted) return;
    final bool started = await _services.downloads.startDownload(
      anime: _anime,
      episode: episode,
      stream: stream,
      store: _store,
    );
    if (!mounted) return;
    if (_store.downloadStatus[key] == 'failed') {
      TopNotification.show(context, 'Download failed — tap again to retry.');
    } else if (!started && _store.downloadStatus[key] == 'paused') {
      // 0.2.11: Wi-Fi-only blocked the start on mobile data.
      TopNotification.show(
        context,
        'Wi-Fi only on hai — mobile data pe download nahi hoga.',
        detail: 'Wi-Fi pe aate hi dobara tap karo.',
      );
    }
  }

  int _tab = 0;

  /// Overview tab: show every character, or just the first six.
  bool _showAllCharacters = false;

  MediaPeople? _people;

  /// 0.2.38 — the viewer's own side of the page: which account they are
  /// logged in as, their like / dislike, their comments, and how they
  /// want the page to look. Shared by the whole app.
  final ViewerStore _viewer = ViewerStore.instance;

  /// Key used for the rating / comments of the entry on screen.
  String get _key => _anime.anilistId?.toString() ?? _anime.id;

  /// Next entry in the family (season / movie / OVA), or null.
  SeasonInfo? get _nextEntry =>
      nextFamilyEntry(_anime.anilistId ?? _resolvedAnilistId, _seasons);

  static const List<String> _kTabs = <String>[
    'Overview',
    'Episodes',
    'Related',
    'More like this',
  ];

  // ---------------------------------------------------------------
  // 0.2.37 head helpers — the facts the reference page puts above the
  // tabs. Everything is best-effort: a missing AniList field shows a
  // quiet "?" instead of removing the row.
  // ---------------------------------------------------------------

  String _avgScoreText() {
    final AnimeStats? s = _stats;
    if (s != null && s.score > 0) return s.score.toStringAsFixed(1);
    if (_anime.rating > 0) return _anime.rating.toStringAsFixed(1);
    return '?';
  }

  String _typeText() {
    final String label = formatLabel(_details?.format ?? '');
    // animetsu prints "TV Show", not "TV".
    if (label == 'TV') return 'TV Show';
    if (label.isNotEmpty) return label;
    return _anime.episodeCount == 1 ? 'Movie' : 'TV Show';
  }

  String _durationText() {
    final int d = _details?.duration ?? 0;
    return d > 0 ? '$d min' : '?';
  }

  String _seasonText() {
    // animetsu's middle chip is the season alone ("Fall"); the year has
    // its own chip beside it.
    final String season = _details?.season ?? '';
    if (season.isEmpty) return '';
    final String lower = season.toLowerCase();
    return lower[0].toUpperCase() + lower.substring(1);
  }

  String _yearText() {
    if (_anime.year > 0) return '${_anime.year}';
    final int y = _details?.seasonYear ?? 0;
    return y > 0 ? '$y' : '';
  }

  static String _sourceText(String raw) {
    switch (raw) {
      case 'ORIGINAL':
        return 'Original';
      case 'MANGA':
        return 'Manga';
      case 'LIGHT_NOVEL':
        return 'Light Novel';
      case 'VISUAL_NOVEL':
        return 'Visual Novel';
      case 'NOVEL':
        return 'Novel';
      case 'GAME':
        return 'Game';
      case 'WEB_MANGA':
        return 'Web Manga';
      case 'MANHWA':
        return 'Manhwa';
      case 'MANHUA':
        return 'Manhua';
      case 'MUSIC':
        return 'Music';
      case 'OTHER':
        return 'Other';
      default:
        return raw;
    }
  }

  static String _countryText(String code) {
    switch (code) {
      case 'JP':
        return 'Japan';
      case 'CN':
        return 'China';
      case 'KR':
        return 'South Korea';
      case 'TW':
        return 'Taiwan';
      case 'US':
        return 'United States';
      default:
        return code;
    }
  }

  Future<void> _openUrl(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        TopNotification.show(context, 'Link open nahi hua — dobara try karo.');
      }
    }
  }

  Future<void> _shareAnime() async {
    final int? id = _anime.anilistId;
    final String link = id == null
        ? _anime.title
        : 'https://anilist.co/anime/$id';
    await Clipboard.setData(ClipboardData(text: link));
    if (mounted) TopNotification.show(context, 'Link copied.');
  }

  /// Loads the overview's extra blocks (0.2.37): the fact sheet came
  /// with [_details]; this adds characters + staff.
  Future<void> _loadPeople([int? id]) async {
    final int? anilistId = id ?? await _anilistId();
    if (anilistId == null) return;
    MediaPeople? people = await _services.anilist.peopleFor(anilistId);
    if (people == null || people.isEmpty) {
      // One quiet retry: the request is cheap and this is the block
      // the user notices when it is missing (0.2.40).
      await Future<void>.delayed(const Duration(milliseconds: 900));
      people = await _services.anilist.peopleFor(anilistId);
    }
    if (!mounted || !_sameEntry(anilistId) || people == null) return;
    setState(() => _people = people);
  }

  /// True while [anilistId] is still the entry on screen — the guard
  /// every async block uses so a slow answer cannot land on another
  /// season (0.2.40: id-based, since most entries carry no id).
  bool _sameEntry(int anilistId) {
    final int? current = _anime.anilistId ?? _resolvedAnilistId;
    return current == null || current == anilistId;
  }

  /// Ask which account to use (AniList or MAL), then remember it.
  /// Both providers are connected in Settings → Accounts; this choice
  /// only decides which profile the viewer appears as — lists, sync and
  /// playback are untouched.
  Future<void> _logIn() async {
    final String? picked = await showLoginSheet(
      context,
      anilistConnected: _store.anilistConnected,
      malConnected:
          _store.malAccessToken != null && _store.malAccessToken!.isNotEmpty,
      current: _viewer.provider,
    );
    if (picked == null || !mounted) return;
    await _viewer.setProvider(picked);
    if (mounted) {
      TopNotification.show(
        context,
        picked == 'mal' ? 'Logged in with MAL.' : 'Logged in with AniList.',
      );
    }
  }

  /// Like / dislike. Logged out, this opens the account picker first.
  Future<void> _rate(int value) async {
    if (!_viewer.isLoggedIn) {
      await _logIn();
      if (!_viewer.isLoggedIn) return;
    }
    await _viewer.toggleRating(_key, value);
  }

  /// One comment thread per episode (0.2.39) — "animeKey#epN".
  String _episodeThreadKey(Episode episode) => '$_key#ep${episode.number}';

  /// The episode's comment sheet: same people/likes rules as before,
  /// just attached to the episode it belongs to.
  Future<void> _openEpisodeComments(Episode episode) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        final UiColors c = UiColors.of(sheetContext);
        return DraggableScrollableSheet(
          initialChildSize: 0.72,
          minChildSize: 0.4,
          maxChildSize: 0.94,
          expand: false,
          builder: (BuildContext context, ScrollController controller) {
            return Container(
              decoration: BoxDecoration(
                color: c.card,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(22),
                ),
              ),
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 10, 6),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            'Episode ${episode.number} comments',
                            style: TextStyle(
                              color: c.primary,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: Icon(Icons.close_rounded, color: c.secondary),
                          onPressed: () =>
                              Navigator.of(sheetContext).maybePop(),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: controller,
                      child: CommentsSection(
                        animeKey: _episodeThreadKey(episode),
                        viewer: _viewer,
                        provider: _viewer.provider,
                        onLogIn: () {
                          Navigator.of(sheetContext).maybePop();
                          unawaited(_logIn());
                        },
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Per-title display options (0.2.38) — the "make it yours" sheet.
  void _openCustomiseSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        final UiColors c = UiColors.of(context);
        Widget row(String name, String title, String subtitle) {
          final bool value = switch (name) {
            'banner' => _viewer.options.banner,
            'people' => _viewer.options.people,
            'trailer' => _viewer.options.trailer,
            'comments' => _viewer.options.comments,
            _ => _viewer.options.compact,
          };
          return SwitchListTile.adaptive(
            value: value,
            onChanged: (bool v) => unawaited(_viewer.setOption(name, v)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 18),
            title: Text(
              title,
              style: TextStyle(
                color: c.primary,
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              subtitle,
              style: TextStyle(color: c.secondary, fontSize: 12),
            ),
          );
        }

        return SafeArea(
          child: ListenableBuilder(
            listenable: _viewer,
            builder: (BuildContext context, Widget? _) => Container(
              margin: const EdgeInsets.all(12),
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: c.card,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Page options',
                        style: TextStyle(
                          color: c.primary,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  row(
                    'banner',
                    'Banner art',
                    'The wide image above the poster',
                  ),
                  row('people', 'Characters & staff', 'Voice actors and crew'),
                  row('trailer', 'Trailer', 'The YouTube card in Overview'),
                  row(
                    'comments',
                    'Episode comments',
                    'Comment buttons on the episode cards',
                  ),
                  row(
                    'compact',
                    'Compact lists',
                    'Smaller posters in Related and More like this',
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// "Next" — the next entry of the family (season / movie / OVA) in
  /// release order, or, once the family is exhausted, the next episode
  /// of this entry. One tap continues the story.
  Widget _nextUpCard(BuildContext context, Color accent) {
    final SeasonInfo? next = _nextEntry;
    // 0.2.42: no episode fallback. This slot answers "what comes after
    // this series"; it used to show an episode (often the very one you
    // were on, because progress was 0), which is not what it is for.
    // Nothing after this entry = no card.
    if (next == null) return const SizedBox.shrink();
    final bool isTv = next.format == 'TV' || next.format == 'TV_SHORT';
    return NextUpCard(
      eyebrow: isTv ? 'Next season' : 'Next',
      title: next.title,
      imageUrl: next.coverUrl,
      meta: <String>[
        next.label,
        if (next.startLabel.isNotEmpty) next.startLabel,
        if (next.startLabel.isEmpty && (next.year ?? 0) > 0) '${next.year}',
        if (next.episodes > 0)
          next.episodes == 1 ? '1 episode' : '${next.episodes} episodes',
      ].join(' · '),
      onTap: () => unawaited(_selectSeason(next)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.resumeDirectly) return _buildResumeSplash(context);
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color accent = Theme.of(context).colorScheme.primary;

    return Scaffold(
      body: ListenableBuilder(
        // 0.2.38: the page also paints the viewer's rating, comments and
        // display options, so it listens to both stores.
        listenable: Listenable.merge(<Listenable>[_store, _viewer]),
        builder: (BuildContext context, Widget? _) {
          final bool saved = _store.isSaved(_anime);
          // 0.2.34: on a tablet the whole page sits in a centred
          // reading column — a synopsis or an episode row stretched
          // across the full iPad width is unreadable. Phones are
          // untouched (the frame only applies above 860 pt).
          return ContentFrame(
            maxWidth: 860,
            child: CustomScrollView(
              slivers: <Widget>[
                SliverToBoxAdapter(
                  child: _buildHead(context, accent, saved: saved),
                ),
                // The tabs stay pinned while the page scrolls, exactly
                // like the reference: an underline strip that never
                // moves out of reach.
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _TabsHeaderDelegate(
                    background: isDark ? AppTheme.bgDark : AppTheme.bgLight,
                    child: TabStrip(
                      labels: _kTabs,
                      index: _tab,
                      onChanged: (int i) => setState(() => _tab = i),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder:
                        (Widget child, Animation<double> animation) {
                          return FadeTransition(
                            opacity: animation,
                            child: SlideTransition(
                              position: Tween<Offset>(
                                begin: const Offset(0, 0.015),
                                end: Offset.zero,
                              ).animate(animation),
                              child: child,
                            ),
                          );
                        },
                    child: KeyedSubtree(
                      key: ValueKey<int>(_tab),
                      child: _buildTabBody(context, accent),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 140)),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 0.2.12: animetsu's search pop-up, opened from this page's own
  /// magnifier. A tap on a result closes the sheet and opens that
  /// title as another page on top of this one.
  Future<void> _openSearch() async {
    await showSearchOverlay(
      context,
      animetsu: widget.services.animetsu,
      anilistSearch: (String query) =>
          widget.services.anilist.searchAnime(query),
      onOpenAnime: (Anime anime) {
        if (!mounted) return;
        Navigator.of(context).push(
          SmoothPageRoute<void>(
            builder: (BuildContext _) => DetailScreen(
              anime: anime,
              store: _store,
              services: widget.services,
            ),
          ),
        );
      },
    );
  }

  /// Green while it is airing, grey when it is done — animetsu's status
  /// pill colours.
  Color _statusTint(String status, {required bool isDark}) {
    switch (status.toUpperCase()) {
      case 'RELEASING':
        return _kGreen;
      case 'NOT_YET_RELEASED':
        return const Color(0xFF7CC4FF);
      case 'CANCELLED':
        return const Color(0xFFF87171);
      case 'HIATUS':
        return const Color(0xFFFBBF24);
      case 'FINISHED':
        return _kMuted;
      default:
        return isDark ? _kMuted : const Color(0xFF6B6B75);
    }
  }

  /// Banner + poster + title + chips + synopsis + actions + My List.
  Widget _buildHead(BuildContext context, Color accent, {required bool saved}) {
    final UiColors c = UiColors.of(context);
    final Color surface = c.isDark ? _kSurface : _kSurfaceLight;
    final List<String> chips = <String>[
      _typeText(),
      _seasonText(),
      _yearText(),
    ].where((String s) => s.isNotEmpty).toList();
    final String status = statusLabel(_details?.status ?? '');
    final String? banner = _details?.bannerUrl ?? _anime.posterUrl;
    final double bannerHeight = isWideScreen(context) ? 280 : 210;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // animetsu's top bar: back on the left, bell and search on the
        // right, no frosted chrome.
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 6, 4),
            child: Row(
              children: <Widget>[
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  tooltip: 'Back',
                  icon: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 20,
                    color: c.primary,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Notifications',
                  onPressed: () {
                    // 0.2.9: an empty state is not a warning.
                    TopNotification.show(
                      context,
                      'No notifications yet',
                      neutral: true,
                    );
                  },
                  icon: Icon(
                    Icons.notifications_none_rounded,
                    size: 23,
                    color: c.primary,
                  ),
                ),
                IconButton(
                  tooltip: 'Search',
                  onPressed: _openSearch,
                  icon: Icon(Icons.search_rounded, size: 24, color: c.primary),
                ),
              ],
            ),
          ),
        ),
        // 0.2.38: the banner is a display option — off leaves a poster-led
        // head for people who want a tighter page.
        if (_viewer.options.banner)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SizedBox(
              height: bannerHeight,
              width: double.infinity,
              // 0.2.21: the poster fills the box at once (it is already on
              // the cards the user just tapped, so it is already on the
              // phone), and the wide banner fades in over it. The box used
              // to be a flat grey hole for as long as the big banner took.
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    NetImage(url: _anime.posterUrl),
                    FastImage(
                      banner ?? '',
                      fit: BoxFit.cover,
                      placeholder: const SizedBox.shrink(),
                      errorWidget: const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // The poster overlaps the banner's bottom edge, the way
              // the reference page does it: transformed, not laid out,
              // so the row below keeps its natural height.
              Transform.translate(
                offset: const Offset(0, -30),
                child: Container(
                  width: 100,
                  height: 150,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: c.isDark
                          ? Colors.white.withValues(alpha: 0.10)
                          : Colors.black.withValues(alpha: 0.08),
                    ),
                  ),
                  child: NetImage(url: _anime.posterUrl, radius: 11),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      if (status.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: _statusTint(
                              _details?.status ?? '',
                              isDark: c.isDark,
                            ).withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            status.toUpperCase(),
                            style: TextStyle(
                              color: _statusTint(
                                _details?.status ?? '',
                                isDark: c.isDark,
                              ),
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.7,
                            ),
                          ),
                        ),
                      const SizedBox(height: 9),
                      Text(
                        _anime.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.primary,
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                        ),
                      ),
                      if (chips.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 7,
                          runSpacing: 7,
                          children: <Widget>[
                            for (final String chip in chips)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: surface,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  chip,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: c.secondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
          child: _SynopsisBlock(
            text: _anime.synopsis,
            color: c.primary,
            collapsedLines: 4,
            fontSize: 15,
          ),
        ),
        // The action row scrolls sideways instead of overflowing: the
        // watch pill plus four round buttons is wider than a small
        // phone in the wide test font.
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: <Widget>[
                if (_episodes.isNotEmpty) ...<Widget>[
                  PrimaryPill(
                    label: 'Watch Now',
                    onTap: () => _openFullPlayer(),
                  ),
                  const SizedBox(width: 10),
                ],
                CircleAction(
                  icon: saved
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_border_rounded,
                  onTap: () => _store.toggleSaved(_anime),
                ),
                const SizedBox(width: 8),
                CircleAction(
                  icon: Icons.share_rounded,
                  onTap: () => unawaited(_shareAnime()),
                ),
                if (_anime.anilistId != null) ...<Widget>[
                  const SizedBox(width: 8),
                  CircleAction(
                    label: 'AL',
                    onTap: () => unawaited(
                      _openUrl('https://anilist.co/anime/${_anime.anilistId}'),
                    ),
                  ),
                ],
                if (_anime.malId != null) ...<Widget>[
                  const SizedBox(width: 8),
                  CircleAction(
                    label: 'MAL',
                    onTap: () => unawaited(
                      _openUrl('https://myanimelist.net/anime/${_anime.malId}'),
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                // 0.2.38: the page you want, per title — banner, people,
                // trailer, comments, compact rows.
                CircleAction(
                  icon: Icons.tune_rounded,
                  onTap: _openCustomiseSheet,
                ),
                if (_viewer.provider == null) ...<Widget>[
                  const SizedBox(width: 8),
                  PrimaryPill(
                    label: 'Log in',
                    icon: null,
                    dense: true,
                    accent: true,
                    onTap: () => unawaited(_logIn()),
                  ),
                ],
              ],
            ),
          ),
        ),
        // 0.2.38: like / dislike — needs an account, feeds For You.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: RatingBar(
            liked: _viewer.ratingFor(_key) > 0,
            disliked: _viewer.ratingFor(_key) < 0,
            loggedIn: _viewer.isLoggedIn,
            onLike: () => unawaited(_rate(1)),
            onDislike: () => unawaited(_rate(-1)),
          ),
        ),
        // MY LIST — Collection status picker (Watching / Finished /
        // To Be Watched). Bookmarking also lands here (To Be Watched).
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: InkWell(
            onTap: _pickListStatus,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: <Widget>[
                  Icon(Icons.bookmark_rounded, color: c.primary, size: 18),
                  const SizedBox(width: 10),
                  Text(
                    'My List',
                    style: TextStyle(
                      color: c.primary,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  const Spacer(),
                  Flexible(
                    child: Text(
                      _statusLabel(_store.statusOf(_anime)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.secondary, fontSize: 13),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    color: c.secondary,
                    size: 20,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// The body under the pinned tabs.
  Widget _buildTabBody(BuildContext context, Color accent) {
    switch (_tab) {
      case 1:
        return _buildEpisodesTab(context, accent);
      case 2:
        return _buildRelatedTab(context, accent);
      case 3:
        return _buildMoreLikeThisTab(context, accent);
      default:
        return _buildOverviewTab(context, accent);
    }
  }

  /// The fact rows that have a real value (0.2.40).
  List<MetaCell> _specRows(MediaDetails? d, String synonyms) {
    final List<MetaCell> rows = <MetaCell>[
      (
        label: 'Start',
        value: d?.startDate.isNotEmpty == true ? d!.startDate : '',
      ),
      (label: 'End', value: d?.endDate.isNotEmpty == true ? d!.endDate : ''),
      (label: 'Season', value: _seasonText()),
      (label: 'Status', value: statusLabel(d?.status)),
      (
        label: 'Mean Score',
        value: (d?.meanScore ?? 0) > 0
            ? (d!.meanScore * 10).round().toString()
            : '',
      ),
      (
        label: 'Source',
        value: (d?.source ?? '').isNotEmpty ? _sourceText(d!.source!) : '',
      ),
      (
        label: 'Country',
        value: (d?.country ?? '').isNotEmpty ? _countryText(d!.country) : '',
      ),
      (
        label: 'Native Title',
        value: (d?.nativeTitle ?? '').isNotEmpty ? d!.nativeTitle : '',
      ),
      (label: 'Synonyms', value: synonyms),
    ];
    return rows.where((MetaCell row) => row.value.trim().isNotEmpty).toList();
  }

  Widget _buildOverviewTab(BuildContext context, Color accent) {
    final UiColors c = UiColors.of(context);
    final MediaDetails? d = _details;
    final MediaPeople? people = _people;
    final String synonyms = (d?.synonyms ?? const <String>[])
        .take(3)
        .join(', ')
        .trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // 0.2.41: genre chips sit right under the tabs, like the
        // reference — they are what tells you at a glance what this is.
        if (_anime.genres.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final String genre in _anime.genres.take(6))
                  InfoChip(label: genre),
              ],
            ),
          ),
        MetaStrip(
          cells: <MetaCell>[
            (label: 'Average Score', value: _avgScoreText()),
            (label: 'Type', value: _typeText()),
            (label: 'Duration', value: _durationText()),
          ],
        ),
        // 0.2.40: only facts we actually have. The old sheet printed a
        // "?" for every missing field, which made a half-loaded page
        // look broken; a clean, shorter list is what the reference
        // sites show.
        if (_specRows(d, synonyms).isNotEmpty)
          SpecTable(rows: _specRows(d, synonyms)),
        // 0.2.36: likes / dislikes / views from AniList — AniBee's own
        // block, kept because it is the one thing the reference sites
        // show that a plain fact sheet cannot.
        StatsCard(stats: _stats, accent: accent, loading: _statsLoading),
        if ((d?.studios ?? const <String>[]).isNotEmpty) ...<Widget>[
          const SectionHeading(
            title: 'Studios',
            padding: EdgeInsets.fromLTRB(16, 24, 16, 10),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final String studio in d!.studios) InfoChip(label: studio),
              ],
            ),
          ),
        ],
        if (_viewer.options.trailer && d?.trailerUrl != null) ...<Widget>[
          const SectionHeading(
            title: 'Trailer',
            padding: EdgeInsets.fromLTRB(16, 24, 16, 4),
          ),
          TrailerTile(
            imageUrl: _trailerThumb(d) ?? d!.bannerUrl ?? _anime.posterUrl,
            onTap: () => unawaited(_openUrl(d!.trailerUrl!)),
          ),
        ],
        if (_viewer.options.people &&
            people != null &&
            people.characters.isNotEmpty) ...<Widget>[
          SectionHeading(
            title: 'Characters',
            trailingLabel: people.characters.length > 6
                ? (_showAllCharacters ? 'show less' : 'show more')
                : null,
            onSeeAll: people.characters.length > 6
                ? () => setState(() => _showAllCharacters = !_showAllCharacters)
                : null,
            padding: const EdgeInsets.fromLTRB(16, 26, 16, 10),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              children: <Widget>[
                for (final CharacterEntry ch in people.characters.take(
                  _showAllCharacters ? people.characters.length : 6,
                ))
                  CharacterRow(
                    name: ch.name,
                    role: ch.role,
                    imageUrl: ch.imageUrl,
                    voiceActor: ch.voiceActor,
                    voiceActorImageUrl: ch.voiceActorImageUrl,
                    voiceActorLanguage: ch.voiceActorLanguage,
                    voiceActorEnglish: ch.voiceActorEnglish,
                    voiceActorEnglishImageUrl: ch.voiceActorEnglishImageUrl,
                  ),
              ],
            ),
          ),
        ],
        if (_viewer.options.people &&
            people != null &&
            people.staff.isNotEmpty) ...<Widget>[
          const SectionHeading(
            title: 'Staff',
            padding: EdgeInsets.fromLTRB(16, 20, 16, 10),
          ),
          SizedBox(
            height: 208,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: people.staff.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (BuildContext context, int i) {
                final StaffEntry s = people.staff[i];
                return StaffCard(
                  name: s.name,
                  role: s.role,
                  imageUrl: s.imageUrl,
                );
              },
            ),
          ),
        ],
        // 0.2.41: the spinner used to hang under a fully rendered page
        // whenever AniList's people query was still (or never) back.
        // Only show it while nothing else could be drawn.
        if (d == null && people == null && _statsLoading)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Loading details…',
                  style: TextStyle(color: c.secondary, fontSize: 13),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildEpisodesTab(BuildContext context, Color accent) {
    final UiColors c = UiColors.of(context);
    if (_episodes.isEmpty) {
      return _TabNotice(
        text: _statsLoading
            ? 'Loading episodes…'
            : 'No episodes listed for this title yet.',
        loading: _statsLoading,
        onRetry: _statsLoading
            ? null
            : () {
                unawaited(_loadDetails());
                unawaited(_loadEpisodeMetadata());
              },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // Server + audio + connection state, right above the list where
        // the reference puts it (and where it is used).
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              InkWell(
                onTap: _showServerSheet,
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      ReiconIcon(
                        Reicon.outline.download,
                        size: 17,
                        color: accent,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _store.preferredServer,
                        style: TextStyle(
                          color: c.primary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 6),
                      ReiconIcon(
                        Reicon.outline.chevronDown,
                        size: 15,
                        color: c.secondary,
                      ),
                    ],
                  ),
                ),
              ),
              // 0.2.60: whole season in one tap — offline that survives
              // a plane, not just a lucky cache.
              InkWell(
                onTap: _downloadSeason,
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      ReiconIcon(
                        Reicon.outline.download,
                        size: 17,
                        color: accent,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Season',
                        style: TextStyle(
                          color: c.primary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (final String v in <String>['Sub', 'Dub'])
                      InkWell(
                        onTap: () {
                          setState(() => _subDub = v);
                          unawaited(_store.setAudioPreference(v.toLowerCase()));
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: _subDub == v ? accent : Colors.transparent,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            v.toUpperCase(),
                            style: TextStyle(
                              color: _subDub == v ? Colors.white : c.secondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (_connecting)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: accent,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Reconnecting…',
                      style: TextStyle(color: c.secondary, fontSize: 12),
                    ),
                  ],
                )
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.check_circle_rounded,
                      size: 15,
                      color: AppTheme.success,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Connected',
                      style: TextStyle(color: c.secondary, fontSize: 12),
                    ),
                  ],
                ),
            ],
          ),
        ),
        EpisodeSection(
          // A new season is a new anime: reset the episode section's
          // state (grid mode, range, highlight).
          key: ValueKey<String>(_anime.id),
          anime: _anime,
          episodes: _episodes,
          store: _store,
          audioFilter: _subDub,
          onAudioFilterChanged: (String v) {
            if (v == 'Sub' || v == 'Dub') {
              setState(() => _subDub = v);
            }
          },
          onPlay: (Episode ep) {
            _openFullPlayer(episode: ep);
          },
          onToggleDownload: _toggleDownload,
          // 0.2.39: comments belong to episodes, not to the series page.
          onComments: _viewer.options.comments
              ? (Episode ep) => unawaited(_openEpisodeComments(ep))
              : null,
          commentCountFor: (Episode ep) =>
              _viewer.commentsFor(_episodeThreadKey(ep)).length,
        ),
        // 0.2.38: keep going — the next season / movie / OVA (or the next
        // episode) one tap away, Crunchyroll-style.
        _nextUpCard(context, accent),
      ],
    );
  }

  Widget _buildRelatedTab(BuildContext context, Color accent) {
    final UiColors c = UiColors.of(context);
    if (_seasons.length < 2) {
      // 0.2.42: "No other seasons" was also the answer while the family
      // query was still running (or had just failed) — a tab that looked
      // broken instead of loading.
      if (_seasonsLoading) {
        return const _TabNotice(text: 'Loading seasons…', loading: true);
      }
      if (_seasonsFailed) {
        return _TabNotice(
          text:
              'Couldn’t load the other seasons and movies. Check your '
              'connection and try again.',
          onRetry: _retrySeasons,
        );
      }
      return _TabNotice(
        text: 'No other seasons, movies or OVAs for this title.',
        onRetry: _retrySeasons,
      );
    }
    // 0.2.43: the row used to be TV seasons only, so a franchise's
    // movies / OVAs / specials were invisible here even though the
    // list below had them. The row now shows EVERY entry of the family
    // in release order, each labelled with what it is.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const SectionHeading(
          title: 'Release order',
          padding: EdgeInsets.fromLTRB(16, 20, 16, 10),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) {
              final int columns = box.maxWidth >= 620 ? 3 : 2;
              final double gap = 10;
              final double tileWidth =
                  (box.maxWidth - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: <Widget>[
                  for (final SeasonInfo s in _seasons)
                    SizedBox(
                      width: tileWidth,
                      child: SeasonTile(
                        label: s.label,
                        imageUrl: s.coverUrl,
                        selected:
                            s.id == (_anime.anilistId ?? _resolvedAnilistId),
                        onTap: () => unawaited(_selectSeason(s)),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        const SectionHeading(
          title: 'All releases',
          padding: EdgeInsets.fromLTRB(16, 24, 16, 10),
        ),
        for (final SeasonInfo s in _seasons)
          MediaListRow(
            title: s.title,
            imageUrl: s.coverUrl,
            imageWidth: _viewer.options.compact ? 58 : 78,
            imageHeight: _viewer.options.compact ? 78 : 104,
            eyebrow: s.label,
            meta: <String>[
              if (formatLabel(s.format).isNotEmpty) formatLabel(s.format),
              if (s.startLabel.isNotEmpty) s.startLabel,
              if (s.startLabel.isEmpty && (s.year ?? 0) > 0) '${s.year}',
              if (s.episodes > 0)
                s.episodes == 1 ? '1 episode' : '${s.episodes} episodes',
            ].join(' · '),
            trailing: s.id == (_anime.anilistId ?? _resolvedAnilistId)
                ? InfoChip(label: 'Current', accent: true)
                : null,
            onTap: s.id == (_anime.anilistId ?? _resolvedAnilistId)
                ? null
                : () => unawaited(_selectSeason(s)),
          ),
        if (_selectingSeason)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'Loading…',
              style: TextStyle(color: c.secondary, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Widget _buildMoreLikeThisTab(BuildContext context, Color accent) {
    final UiColors c = UiColors.of(context);
    if (_similar.isEmpty && !_similarLoading) {
      // 0.2.42: a failed recommendations query looked exactly like "this
      // title has no similar shows". Retry instead of a dead end.
      return _TabNotice(
        text: 'Nothing similar found for this title yet.',
        onRetry: () {
          if (!mounted) return;
          setState(() => _similarLoading = true);
          unawaited(_loadExtras());
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (_similarLoading && _similar.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Finding similar titles…',
                  style: TextStyle(color: c.secondary, fontSize: 13),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        for (final Anime a in _similar)
          MediaListRow(
            title: a.title,
            imageUrl: a.posterUrl,
            imageWidth: _viewer.options.compact ? 58 : 78,
            imageHeight: _viewer.options.compact ? 78 : 104,
            meta: <String>[
              if (a.episodeCount == 1) 'Movie',
              if (a.episodeCount > 1) 'TV',
              if (a.year > 0) '${a.year}',
            ].join(' · '),
            onTap: () {
              unawaited(
                Navigator.of(context).push(
                  SmoothPageRoute<void>(
                    builder: (BuildContext context) => DetailScreen(
                      anime: a,
                      store: _store,
                      services: _services,
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

/// Pins the tab strip under the head while the page scrolls.
class _TabsHeaderDelegate extends SliverPersistentHeaderDelegate {
  _TabsHeaderDelegate({required this.child, required this.background});

  final Widget child;
  final Color background;

  @override
  double get minExtent => 54;

  @override
  double get maxExtent => 54;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Container(
      height: 54,
      color: background,
      alignment: Alignment.centerLeft,
      child: child,
    );
  }

  @override
  bool shouldRebuild(_TabsHeaderDelegate oldDelegate) =>
      oldDelegate.child != child || oldDelegate.background != background;
}

/// The synopsis block (0.2.33): five lines at rest with a "•••" button
/// to read the rest, and a tap on the empty space right under the text
/// folds it back up. Nothing is truncated silently — the dots only
/// appear when there actually is more to read.
class _SynopsisBlock extends StatefulWidget {
  const _SynopsisBlock({
    required this.text,
    required this.color,
    this.collapsedLines = 5,
    this.fontSize = 14,
  });

  final String text;
  final Color color;

  /// 15 under the animetsu head, 14 inside the tabs.
  final double fontSize;

  /// Lines shown before the "..." (3 under the 0.2.37 head, 5 when
  /// the block is used inside a tab).
  final int collapsedLines;

  @override
  State<_SynopsisBlock> createState() => _SynopsisBlockState();
}

class _SynopsisBlockState extends State<_SynopsisBlock> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final TextStyle style = TextStyle(
      color: widget.color,
      fontSize: widget.fontSize,
      height: 1.5,
    );
    if (widget.text.trim().isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: widget.collapsedLines,
          textDirection: Directionality.of(context),
        )..layout(maxWidth: constraints.maxWidth);
        final bool overflows = painter.didExceedMaxLines;
        if (!overflows) {
          return Text(widget.text, style: style);
        }
        // 0.2.42: animetsu-style. The synopsis ends in "…" and the text
        // itself is the expander — the separate row of dots (which read
        // as page indicators) is gone. Tap to read more, tap to fold.
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _open = !_open),
          child: Text(
            widget.text,
            style: style,
            maxLines: _open ? null : widget.collapsedLines,
            overflow: _open ? TextOverflow.visible : TextOverflow.ellipsis,
          ),
        );
      },
    );
  }
}

/// 0.2.42: one consistent notice for a tab body — a spinner while a
/// request is in flight, or a line of text with Retry when it came back
/// empty. The tabs used to print a bare string with no way to try again,
/// which is what made them read as broken.
class _TabNotice extends StatelessWidget {
  const _TabNotice({required this.text, this.loading = false, this.onRetry});

  final String text;
  final bool loading;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final Color accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 28, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (loading) ...<Widget>[
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(color: c.secondary, fontSize: 13.5),
                ),
              ),
            ],
          ),
          if (onRetry != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Retry'),
                style: TextButton.styleFrom(
                  foregroundColor: accent,
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
