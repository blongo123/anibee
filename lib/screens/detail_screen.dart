import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reicon_flutter/reicon_flutter.dart';

import '../models.dart';
import '../player/trailer_player.dart';
import '../services/anilist_service.dart';
import '../services/app_services.dart';
import '../services/kitsu_episodes.dart';
import '../services/mal_stats_service.dart';
import '../services/miruro_resolver.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/detail_sections.dart';
import '../widgets/episode_list.dart';
import '../widgets/page_route.dart';
import '../widgets/poster.dart';
import '../widgets/premium_picker.dart';
import '../widgets/reicon_icon.dart';
import '../widgets/server_sheet.dart';
import '../widgets/top_notification.dart';
import 'full_player_screen.dart';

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
    this.player,
  });

  final Anime anime;
  final SettingsStore store;
  final AppServices services;

  /// Home "Watch Now" opens straight into the full player.
  final bool autoPlay;

  /// Player engine, injected by tests (constructed in runAsync —
  /// Player()'s initializer handshake stalls in the fake-time zone).
  /// Production passes null and Detail creates its own.
  final TrailerPlayer? player;

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  late final TrailerPlayer _trailer;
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

  /// 0.2.35 — the overhauled page's extra data. All three are
  /// best-effort and independent: a failure leaves the page with the
  /// blocks it already had, never an error state.
  ///
  ///  * [MalStats] — likes / dislikes / views from MyAnimeList.
  ///  * [MediaDetails] — banner, studio, duration, source (AniList).
  ///  * [_similar] — "More like this" (AniList recommendations).
  MalStats? _stats;
  bool _statsLoading = false;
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
    unawaited(_loadDetails());
    _seasonsFuture = _loadSeasons();
    unawaited(_loadExtras());
    unawaited(_loadEpisodeThumbnails());
    unawaited(_loadEpisodeMetadata());
    if (widget.autoPlay) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        // 0.2.30: wait for the season chain so Continue Watching
        // resumes with the season number attached — without it the
        // title-based resolvers play S1. Bounded: a slow chain
        // must not stall playback.
        try {
          await _seasonsFuture?.timeout(const Duration(seconds: 8));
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
    final int? anilistId =
        _anime.anilistId ?? await _services.anilist.resolveId(_anime.title);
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
    int? anilistId = _anime.anilistId;
    anilistId ??= await _services.anilist.resolveId(_anime.title);
    if (anilistId == null) return;
    // 0.2.33: the whole FAMILY, not just the TV chain — movies, OVAs,
    // specials and ONAs are part of the story and belong in the row.
    final List<SeasonInfo> seasons = await _services.anilist.fetchFamily(
      anilistId,
    );
    if (!mounted) return;
    if (seasons.length > 1) {
      // 0.2.30: heal the season number for entries opened from
      // Search / Continue Watching, which never carried one —
      // without it the title-based resolvers play S1.
      final int? number = _anime.anilistId == null
          ? null
          : seasonNumberFor(_anime.anilistId!, seasons);
      setState(() {
        _seasons = seasons;
        if (number != null && _anime.seasonNumber != number) {
          _anime = _anime.copyWith(seasonNumber: number);
        }
      });
    }
  }

  /// Per-episode thumbnails from AniList `streamingEpisodes` (0.2.9):
  /// same id resolution as _loadSeasons. Best-effort — failure or
  /// no thumbnails = poster fallback per episode. The map is
  /// applied to _episodes once (cached in the episode list
  /// itself), so scrolling never re-fetches. The identity guard
  /// drops a stale response if the user switched seasons mid-fetch.
  Future<void> _loadEpisodeThumbnails() async {
    final Anime animeAtCall = _anime;
    final int? anilistId =
        _anime.anilistId ?? await _services.anilist.resolveId(_anime.title);
    if (anilistId == null) return;
    final Map<int, String> thumbs = await _services.anilist
        .fetchEpisodeThumbnails(anilistId, episodeCount: _anime.episodeCount);
    if (!mounted || thumbs.isEmpty) return;
    if (!identical(_anime, animeAtCall)) return;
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
    final int? anilistId =
        _anime.anilistId ?? await _services.anilist.resolveId(_anime.title);
    if (anilistId == null) return;
    final List<KitsuEpisodeMeta> metas =
        await _services.kitsuEpisodes.fetchForAnilistId(
      anilistId,
      episodeCount: _anime.episodeCount,
    );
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
          thumbnailUrl: meta.thumbnailUrl,
        );
      }).toList();
    });
  }

  /// MAL stats + overview facts + "more like this" (0.2.35).
  ///
  /// The detail page shows what the streaming reference sites show:
  /// likes / dislikes / views (MAL), an overview block (AniList), a
  /// release-ordered RELATED list (already fetched by _loadSeasons)
  /// and a MORE LIKE THIS row. Each piece is independent and
  /// best-effort — a dead Jikan or AniList call leaves the page
  /// readable, never broken. Runs once per opened entry (and again
  /// when the season selector switches entries).
  Future<void> _loadExtras() async {
    final int? anilistId =
        _anime.anilistId ?? await _services.anilist.resolveId(_anime.title);
    if (anilistId == null || !mounted) return;
    final MediaDetails? details = await _services.anilist.mediaDetails(
      anilistId,
    );
    if (!mounted || _anime.anilistId != anilistId) return;
    if (details != null) setState(() => _details = details);

    // MAL needs a MAL id; search / catalogue entries often carry none.
    int? malId = _anime.malId;
    if (malId == null) {
      final Anime? full = await _services.anilist.mediaById(anilistId);
      malId = full?.malId;
      if (malId != null && mounted && _anime.anilistId == anilistId) {
        setState(() => _anime = _anime.copyWith(malId: malId));
      }
    }
    if (malId != null) {
      if (mounted) setState(() => _statsLoading = true);
      final MalStats? stats = await _services.malStats.forMalId(malId);
      // The guard is the entry id, never the object: resolving the
      // MAL id above replaces _anime via copyWith, so an identity
      // check would silently drop the stats it just fetched.
      if (mounted && _anime.anilistId == anilistId) {
        setState(() {
          _stats = stats;
          _statsLoading = false;
        });
      }
    }

    if (mounted) setState(() => _similarLoading = true);
    List<Anime> recs = await _services.anilist.recommendationsFor(anilistId);
    if (recs.isEmpty) {
      recs = await _services.anilist.similarByGenre(
        _anime.genres,
        excludeId: anilistId,
      );
    }
    if (!mounted || _anime.anilistId != anilistId) return;
    setState(() {
      _similar = recs;
      _similarLoading = false;
    });
  }

  /// Switch the episode list to another season: load that season's
  /// own AniList entry and rebuild the episodes through the existing
  /// path (mockEpisodes + the same resolver). The banner, title,
  /// synopsis and rating follow the season's own entry.
  Future<void> _selectSeason(SeasonInfo season) async {
    if (_selectingSeason || season.id == _anime.anilistId) return;
    setState(() => _selectingSeason = true);
    final Anime? next = await _services.anilist.mediaById(season.id);
    if (!mounted) return;
    if (next == null) {
      setState(() => _selectingSeason = false);
      TopNotification.show(context, 'Season load nahi hua — dobara try karo.');
      return;
    }
    // 0.2.30: carry the chain position into the new entry — the
    // resolvers need it to tell S2+ from S1 (same title).
    // 0.2.33: a movie / OVA between two seasons must not shift the
    // season numbers — the family carries its own TV index.
    setState(() {
      // A movie / OVA / special has no season position: keep the
      // entry's own (null) season number so the resolver treats it as
      // a standalone title instead of "season 3".
      _anime = next.copyWith(
        seasonNumber: season.tvIndex > 0
            ? season.tvIndex
            : next.seasonNumber,
      );
      _episodes = mockEpisodes(next);
      _selectingSeason = false;
      // 0.2.35: a new entry has its own MAL stats, overview and
      // recommendations — drop the old ones instead of showing the
      // previous season's numbers.
      _stats = null;
      _details = null;
      _similar = const <Anime>[];
    });
    // The new season has its own episode thumbnails (0.2.9) and
    // its own real episode metadata from Kitsu (0.2.31).
    unawaited(_loadExtras());
    unawaited(_loadEpisodeThumbnails());
    unawaited(_loadEpisodeMetadata());
  }

  @override
  void dispose() {
    _connectTimer?.cancel();
    _trailer.dispose();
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

  Future<void> _openPlayerWithStream({
    required ResolvedStream stream,
    required Episode initial,
  }) async {
    await Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (BuildContext context) => FullPlayerScreen(
          trailer: _trailer,
          store: _store,
          anime: _anime,
          episodes: _episodes,
          initialEpisode: initial,
          stream: stream,
          onEpisodeChanged: _onPlayerEpisodeChanged,
          resolver: _services.miruro,
          anilist: _services.anilist,
          subDub: _subDub,
          currentDebrid: _selectedDebrid,
          onServerChanged: _onPlayerServerChanged,
          downloads: _services.downloads,
          onResolveEpisode: (Episode episode) async {
            return _services.resolveEpisode(
              anime: _anime,
              episode: episode.number,
              subDub: _subDub,
              store: _store,
              debrid: _selectedDebrid,
              server: _store.preferredServer,
            );
          },
        ),
      ),
    );
    // Back from a real stream: stop the player — the banner is a
    // poster now, nothing keeps playing here.
    await _trailer.stop();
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

  /// The big score next to the title: MAL's 0–10 mean when the stats
  /// arrived, else AniList's 0–5 stars scaled to it.
  String _scoreLabel() {
    final double mal = _stats?.score ?? 0;
    if (mal > 0) return '${mal.toStringAsFixed(2)} / 10';
    if (_anime.rating > 0) {
      return '${(_anime.rating * 2).toStringAsFixed(1)} / 10';
    }
    return '—';
  }

  /// Status · format · year · episodes · runtime, as one thin line.
  String _metaLine() {
    final List<String> parts = <String>[
      if (statusLabel(_details?.status).isNotEmpty)
        statusLabel(_details?.status),
      if (formatLabel(_details?.format ?? '').isNotEmpty)
        formatLabel(_details?.format ?? ''),
      if (_anime.year > 0) '${_anime.year}',
      if (_anime.episodeCount > 0) '${_anime.episodeCount} eps',
      if ((_details?.duration ?? 0) > 0) '${_details!.duration}m',
    ];
    return parts.isEmpty ? 'Anime' : parts.join(' • ');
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

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color accent = Theme.of(context).colorScheme.primary;
    final Color primaryText = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color secondaryText = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;

    return Scaffold(
      body: ListenableBuilder(
        listenable: _store,
        builder: (BuildContext context, Widget? _) {
          final bool saved = _store.isSaved(_anime);
          // 0.2.18: pinned header REVERTED — the whole page scrolls
          // again (0.2.16 behavior): banner/title/PLAY/synopsis/
          // server picker scroll away with the episode list.
          // 0.2.34: on a tablet the whole page sits in a centred
          // reading column — a synopsis or an episode row stretched
          // across the full iPad width is unreadable. Phones are
          // untouched (the frame only applies above 860 pt).
          return ContentFrame(
            maxWidth: 860,
            child: ListView(
            padding: const EdgeInsets.only(bottom: 110),
            children: <Widget>[
              _PosterHero(
                anime: _anime,
                bannerUrl: _details?.bannerUrl,
                onBack: () => Navigator.of(context).pop(),
                onToggleSaved: () => _store.toggleSaved(_anime),
                saved: saved,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Text(
                  _anime.title,
                  style: TextStyle(
                    color: primaryText,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.star_rounded, size: 18, color: accent),
                    const SizedBox(width: 4),
                    Text(
                      _scoreLabel(),
                      style: TextStyle(
                        color: primaryText,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(width: 10),
                    // 0.2.17: the meta text is NOT fixed-width — on a
                    // narrow screen (and in the wide test font) the
                    // bare Text overflowed the row. Ellipsize it.
                    Flexible(
                      child: Text(
                        _metaLine(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: secondaryText, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              // 0.2.35: likes / dislikes / views (MyAnimeList), the
              // block the reference sites put right under the title.
              MalStatsCard(
                stats: _stats,
                accent: accent,
                loading: _statsLoading,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                child: Row(
                  children: <Widget>[
                    // PLAY first (leftmost), same height as the genre
                    // pills — compact, fits the row. Hidden while no
                    // episodes exist (0.2.13: an unreleased season
                    // must not offer a PLAY that opens nothing).
                    if (_episodes.isNotEmpty)
                      InkWell(
                        onTap: () => _openFullPlayer(),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.play_arrow_rounded,
                                size: 16,
                                color: Colors.white,
                              ),
                              SizedBox(width: 4),
                              Text(
                                'PLAY',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (_episodes.isNotEmpty) const SizedBox(width: 8),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: <Widget>[
                            ..._anime.genres.map(
                              (String g) => Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? AppTheme.cardDark
                                        : AppTheme.cardLight,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    g,
                                    style: TextStyle(
                                      color: primaryText,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // MY LIST — Collection status picker (Watching / Finished /
              // To Be Watched). Bookmarking also lands here (To Be Watched).
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: InkWell(
                  onTap: _pickListStatus,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.bookmark_rounded, color: accent, size: 20),
                        const SizedBox(width: 12),
                        Text(
                          'My List',
                          style: TextStyle(
                            color: primaryText,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          _statusLabel(_store.statusOf(_anime)),
                          style: TextStyle(color: secondaryText, fontSize: 13),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: secondaryText,
                          size: 20,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 22, 16, 8),
                child: Text(
                  'OVERVIEW',
                  style: TextStyle(
                    color: secondaryText,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                // 0.2.33: five lines, "•••" to read the rest, and a tap
                // below the text to fold it back up.
                child: _SynopsisBlock(
                  text: _anime.synopsis,
                  color: primaryText,
                ),
              ),
              // 0.2.35: status / format / runtime / studio / source.
              OverviewMeta(
                details: _details,
                anime: _anime,
                accent: accent,
              ),
              // Server row (Anilili style, above the episodes list):
              // compact dropdown + SUB/DUB pill + connection status.
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
                child: Row(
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
                          color: isDark
                              ? AppTheme.cardDark
                              : AppTheme.cardLight,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            ReiconIcon(
                              Reicon.outline.download,
                              size: 18,
                              color: accent,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _store.preferredServer,
                              style: TextStyle(
                                color: primaryText,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(width: 6),
                            ReiconIcon(
                              Reicon.outline.chevronDown,
                              size: 16,
                              color: secondaryText,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      decoration: BoxDecoration(
                        color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          for (final String v in <String>['Sub', 'Dub'])
                            InkWell(
                              onTap: () {
                                setState(() => _subDub = v);
                                unawaited(
                                  _store.setAudioPreference(v.toLowerCase()),
                                );
                              },
                              borderRadius: BorderRadius.circular(10),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: _subDub == v
                                      ? accent
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  v.toUpperCase(),
                                  style: TextStyle(
                                    color: _subDub == v
                                        ? Colors.white
                                        : secondaryText,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _connecting
                          ? Row(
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
                                Flexible(
                                  child: Text(
                                    'Reconnecting ${_store.preferredServer}...',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: secondaryText,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.check_circle_rounded,
                                  size: 16,
                                  color: AppTheme.success,
                                ),
                                const SizedBox(width: 6),
                                // 0.2.17: same as the Reconnecting
                                // branch above — the bare Text
                                // overflowed the row on narrow
                                // screens (wide test font).
                                Flexible(
                                  child: Text(
                                    'Connected',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: secondaryText,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
              EpisodeSection(
                // A new season is a new anime: reset the episode
                // section's state (grid mode, range, highlight).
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
              ),
              // 0.2.35: RELATED — the whole title family in RELEASE
              // order (gotaku-style), not just the TV seasons: movies,
              // OVAs, specials and ONAs sit where they came out, with
              // their own titles, and tapping one opens it here.
              RelatedSection(
                entries: _seasons,
                currentId: _anime.anilistId,
                accent: accent,
                busy: _selectingSeason,
                onSelect: (SeasonInfo s) => unawaited(_selectSeason(s)),
              ),
              // 0.2.35: AniList recommendations, poster row.
              MoreLikeThisSection(
                items: _similar,
                accent: accent,
                loading: _similarLoading,
                onOpen: (Anime a) {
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
            ),
          );
        },
      ),
    );
  }
}

/// The detail banner (0.2.5): the poster image only. The YouTube
/// trailer embed is gone — it failed on the phone (Error 153) — so
/// there is no video, no TRAILER badge, no tap-to-play here.
class _PosterHero extends StatelessWidget {
  const _PosterHero({
    required this.anime,
    required this.onBack,
    required this.onToggleSaved,
    required this.saved,
    this.bannerUrl,
  });

  final Anime anime;

  /// 0.2.35: wide banner art when AniList has it (the reference sites
  /// open on a landscape banner, not a stretched poster).
  final String? bannerUrl;
  final VoidCallback onBack;
  final VoidCallback onToggleSaved;
  final bool saved;

  @override
  Widget build(BuildContext context) {
    // 0.2.34: a taller banner on a tablet, so the poster does not look
    // stretched across a 860 pt column.
    return SizedBox(
      height: isWideScreen(context) ? 400 : 320,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (bannerUrl != null)
            Image.network(
              bannerUrl!,
              fit: BoxFit.cover,
              errorBuilder:
                  (
                    BuildContext context,
                    Object error,
                    StackTrace? stackTrace,
                  ) => PosterArt(
                    anime: anime,
                    borderRadius: 0,
                    showTitle: false,
                  ),
            )
          else
            PosterArt(anime: anime, borderRadius: 0, showTitle: false),
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  Colors.black.withValues(alpha: 0.35),
                  Colors.transparent,
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.55),
                ],
              ),
            ),
          ),
          Positioned(
            top: 48,
            left: 12,
            child: IconButton(
              icon: const Icon(
                Icons.arrow_back_ios_new_rounded,
                color: Colors.white,
              ),
              onPressed: onBack,
            ),
          ),
          Positioned(
            top: 48,
            right: 12,
            child: IconButton(
              icon: Icon(
                saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                color: Colors.white,
              ),
              onPressed: onToggleSaved,
            ),
          ),
        ],
      ),
    );
  }
}

/// The synopsis block (0.2.33): five lines at rest with a "•••" button
/// to read the rest, and a tap on the empty space right under the text
/// folds it back up. Nothing is truncated silently — the dots only
/// appear when there actually is more to read.
class _SynopsisBlock extends StatefulWidget {
  const _SynopsisBlock({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  State<_SynopsisBlock> createState() => _SynopsisBlockState();
}

class _SynopsisBlockState extends State<_SynopsisBlock> {
  static const int _collapsedLines = 5;
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondary = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    final TextStyle style = TextStyle(
      color: widget.color,
      fontSize: 14,
      height: 1.5,
    );
    if (widget.text.trim().isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: _collapsedLines,
          textDirection: Directionality.of(context),
        )..layout(maxWidth: constraints.maxWidth);
        final bool overflows = painter.didExceedMaxLines;
        if (!overflows) {
          return Text(widget.text, style: style);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              widget.text,
              style: style,
              maxLines: _open ? null : _collapsedLines,
              overflow: _open ? TextOverflow.clip : TextOverflow.ellipsis,
            ),
            InkWell(
              onTap: () => setState(() => _open = !_open),
              child: SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: _open ? 10 : 6),
                  child: _open
                      ? const SizedBox(height: 10)
                      : Text(
                          '\u2022 \u2022 \u2022',
                          style: TextStyle(
                            color: secondary,
                            fontSize: 15,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 2,
                          ),
                        ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
