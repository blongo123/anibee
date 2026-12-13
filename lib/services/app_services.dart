import 'dart:ui' show Color;

import '../models.dart';
import '../settings_store.dart';
import 'airing_notifications.dart';
import 'airing_service.dart';
import 'anilist_service.dart';
import 'animetsu_service.dart';
import 'anikage_resolver.dart';
import 'animesama_resolver.dart';
import 'anisuge_resolver.dart';
import 'debrid_service.dart';
import 'download_service.dart';
import 'kitsu_episodes.dart';
import 'miruro_resolver.dart';
import 'oauth_service.dart';
import 'provider_config.dart';

/// How many list entries one push round may send (0.2.32). The sync
/// runs both ways on every Collection open; a library that is out of
/// step is uploaded in capped batches so a first sync cannot stall the
/// app or burn an AniList / MAL rate limit in one go.
const int kMaxListPushPerRun = 40;

/// All M2 services, created once in main() and passed down through
/// AppShell so screens never construct their own clients.
class AppServices {
  AppServices({
    required this.anilist,
    required this.miruro,
    AnisugeResolver? anisuge,
    AnikageResolver? anikage,
    AnimeSamaResolver? animesama,
    required this.debrid,
    required this.oauth,
    required this.downloads,
    required this.airing,
    required this.airingNotifications,
    this.configService,
    KitsuEpisodes? kitsuEpisodes,
    AnimetsuService? animetsu,
  })  : animetsu = animetsu ?? AnimetsuService(),
        anisuge = anisuge ?? AnisugeResolver(anilist: anilist),
        anikage = anikage ?? AnikageResolver(anilist: anilist),
        kitsuEpisodes = kitsuEpisodes ?? KitsuEpisodes(),
        animesama = animesama ??
            AnimeSamaResolver(
              anilist: anilist,
              // Canonical mirror only (not the rotated list):
              // anime-sama.tv/.si 301 to .to, and a POST that
              // redirects risks losing its body — always use .to
              // unless the config's first mirror changes.
              baseUrl: configService
                  ?.config
                  .provider('animesama')
                  ?.mirrors
                  .firstOrNull,
            );

  factory AppServices.create({ProviderConfigService? configService}) {
    final AniListService anilist = AniListService();
    return AppServices(
      anilist: anilist,
      animetsu: AnimetsuService(),
      miruro: MiruroResolver(anilist: anilist),
      anisuge: AnisugeResolver(anilist: anilist),
      anikage: AnikageResolver(anilist: anilist),
      animesama: AnimeSamaResolver(
        anilist: anilist,
        baseUrl: configService
            ?.config
            .provider('animesama')
            ?.mirrors
            .firstOrNull,
      ),
      debrid: DebridService(),
      oauth: OAuthService(),
      downloads: DownloadService(),
      airing: AiringService(anilist: anilist),
      airingNotifications: AiringNotifications(),
      configService: configService,
    );
  }

  final AniListService anilist;

  /// 0.2.11: animetsu's own catalogue API — the Home rows, the
  /// per-episode stills and the season list all come from here, so the
  /// app shows what the site shows.
  final AnimetsuService animetsu;

  final MiruroResolver miruro;

  /// AniSuge (0.2.24): anisuge.tv, AnimeWave clone — same backend
  /// as AniKoto, shared chain in MiruroResolver.
  final AnisugeResolver anisuge;

  /// AniKage (0.2.24): anikage.cc SvelteKit JSON API (browse ->
  /// episodes -> servers -> sources -> megaplay embed).
  final AnikageResolver anikage;

  /// Anime-Sama (0.2.25): anime-sama.to — French site, search ->
  /// series page -> saison page -> /api/lien.php -> Vidmoly embed
  /// -> signed HLS. Sub = VOSTFR (Japanese audio + French
  /// hardsubs), Dub = VF (French dub); no English audio or
  /// subtitles on this source. Base URL from the remote provider
  /// config (`animesama` mirrors) with a bundled fallback.
  final AnimeSamaResolver animesama;

  /// Real per-season episode metadata from Kitsu (0.2.31): titles,
  /// synopses, air dates, thumbnails, lengths for the episode list.
  final KitsuEpisodes kitsuEpisodes;


  final DebridService debrid;
  final OAuthService oauth;

  /// Upcoming airing episodes (0.2.10) + their local alerts.
  final AiringService airing;
  final AiringNotifications airingNotifications;

  /// Schedule airing alerts for [entries] — only when AniList is
  /// connected AND the toggle is on. Best-effort, never throws.
  Future<void> scheduleAiringNotifications({
    required SettingsStore store,
    required List<AiringEntry> entries,
  }) async {
    if (!store.anilistConnected || !store.airingNotifications) return;
    await airingNotifications.scheduleAiring(entries);
  }

  /// Real offline downloads (0.2.5): app-lifetime service, never
  /// tied to a screen — leaving Detail can't stall a download.
  final DownloadService downloads;

  /// Remote config (OAuth client IDs live here in 0.2.3).
  final ProviderConfigService? configService;

  /// Resolve a playable stream for an episode.
  /// [debrid] is null (source resolvers) or 'torbox' / 'realdebrid'.
  /// [server] is the chosen source ('Miruro' | 'AniKoto' |
  /// 'AniSuge' | 'AniKage' | 'Anime-Sama') — 0.2.11 actually routes
  /// to it now:
  /// Miruro = justanime chain, AniKoto = anikoto.cz chain,
  /// AniSuge = the anisuge.tv chain (0.2.24), AniKage = the
  /// anikage.cc chain (0.2.24),
  /// Anime-Sama = the anime-sama.to chain (0.2.25 — French site,
  /// VOSTFR/VF via Vidmoly HLS; no English subs).
  /// Previously every non-debrid resolve silently went to Miruro
  /// and `preferredServer` was display-only. When the chosen
  /// server fails and the user's fallback setting is on, the other
  /// Miruro-family server is tried once. Returns null when nothing
  /// resolved — [miruro.lastError] / [anisuge.lastError] /
  /// [anikage.lastError] /
  /// [animesama.lastError] / the debrid path
  /// carries the reason.
  /// 0.2.56 — resolved-stream cache. Starting an episode used to run the
  /// whole resolver chain again (search → embed → CDN, several HTTP
  /// round-trips) even when the exact same stream had just been resolved
  /// for the watch page, the mini box or a re-open. One result per
  /// anime/episode/audio/source is kept for eight minutes — long enough
  /// to cover the hand-offs, well short of any signed URL's lifetime.
  static final Map<String, ({ResolvedStream stream, DateTime at})>
      _streamCache = <String, ({ResolvedStream stream, DateTime at})>{};
  static const Duration _streamCacheFor = Duration(minutes: 8);
  static const int _streamCacheMax = 40;

  static String _streamKey({
    required Anime anime,
    required int episode,
    required String subDub,
    required String server,
  }) =>
      '${anime.anilistId ?? anime.id}|$episode|$subDub|$server';

  Future<ResolvedStream?> resolveEpisode({
    required Anime anime,
    required int episode,
    required String subDub,
    required SettingsStore store,
    String? debrid,
    String? server,
    void Function(String status)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (debrid == 'torbox' && store.torboxApiKey != null) {
      return this.debrid.resolveEpisode(
        service: 'torbox',
        apiKey: store.torboxApiKey!,
        title: anime.title,
        episode: episode,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    if (debrid == 'realdebrid' && store.realDebridApiKey != null) {
      return this.debrid.resolveEpisode(
        service: 'realdebrid',
        apiKey: store.realDebridApiKey!,
        title: anime.title,
        episode: episode,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    final String chosen = server ?? store.preferredServer;
    final String cacheKey = _streamKey(
      anime: anime,
      episode: episode,
      subDub: subDub,
      server: chosen,
    );
    final ({ResolvedStream stream, DateTime at})? cached =
        _streamCache[cacheKey];
    if (cached != null &&
        DateTime.now().difference(cached.at) < _streamCacheFor) {
      return cached.stream;
    }
    final ResolvedStream? stream = await _resolveFromSources(
      chosen: chosen,
      anime: anime,
      episode: episode,
      subDub: subDub,
      store: store,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    if (stream != null) {
      if (_streamCache.length >= _streamCacheMax) _streamCache.clear();
      _streamCache[cacheKey] = (stream: stream, at: DateTime.now());
    }
    return stream;
  }

  /// The live resolver chain behind [resolveEpisode]; results are cached
  /// by the caller.
  Future<ResolvedStream?> _resolveFromSources({
    required String chosen,
    required Anime anime,
    required int episode,
    required String subDub,
    required SettingsStore store,
    void Function(String status)? onProgress,
    bool Function()? isCancelled,
  }) {
    if (chosen == 'Anime-Sama') {
      return animesama.resolve(
        anime: anime,
        episodeNumber: episode,
        subDub: subDub,
      );
    }
    if (chosen == 'AniSuge') {
      return anisuge.resolve(
        anime: anime,
        episodeNumber: episode,
        subDub: subDub,
      );
    }
    if (chosen == 'AniKage') {
      return anikage.resolve(
        anime: anime,
        episodeNumber: episode,
        subDub: subDub,
      );
    }
    return miruro.resolve(
      anime: anime,
      episodeNumber: episode,
      subDub: subDub,
      server: chosen == 'AniKoto' ? 'AniKoto' : 'Miruro',
      fallback: store.fallbackProviders,
    );
  }

  /// 0.2.60: push the episode the viewer just FINISHED to AniList, the
  /// moment it ends — not on the next Collection open. Farthest wins:
  /// a number that is not ahead of what was already pushed is ignored.
  Future<void> pushEpisodeProgress({
    required SettingsStore store,
    required Anime anime,
    required int episode,
  }) async {
    final int? id = anime.anilistId;
    if (!store.anilistConnected || id == null || episode <= 0) return;
    if (episode <= store.syncedEpisodeFor(id)) return;
    await pushListStatus(
      store: store,
      anime: anime,
      status: 'watching',
      progress: episode,
    );
    await store.setSyncedEpisode(id, episode);
  }

  /// Pull the AniList list on launch: any title whose remote progress is
  /// AHEAD moves this phone's Continue Watching forward, so two devices
  /// never rewind each other.
  Future<void> pullProgress(SettingsStore store) async {
    final String? token = store.anilistToken;
    if (token == null || token.isEmpty) return;
    try {
      final List<AnilistListEntry> entries = await anilist.fetchUserList(
        token,
      );
      for (final AnilistListEntry entry in entries) {
        final int? id = entry.anime.anilistId;
        if (id == null || entry.progress <= 0) continue;
        await store.setSyncedEpisode(id, entry.progress);
        await store.advanceHistoryTo(entry.anime, entry.progress);
      }
    } catch (_) {
      // Offline / signed out: the local list is already the truth.
    }
  }

  /// 0.2.60: download a whole season in one tap. Episodes that are
  /// already on disk are skipped; each one resolves and queues through
  /// the normal downloader, so a killed app resumes where it stopped.
  Future<void> downloadSeason({
    required Anime anime,
    required List<Episode> episodes,
    required SettingsStore store,
    String subDub = 'Sub',
    void Function(int done, int total)? onProgress,
  }) async {
    int done = 0;
    for (final Episode episode in episodes) {
      final String key = '${anime.id}:${episode.number}';
      if (store.downloadStatus[key] == 'downloaded') {
        done++;
        onProgress?.call(done, episodes.length);
        continue;
      }
      final ResolvedStream? stream = await resolveEpisode(
        anime: anime,
        episode: episode.number,
        subDub: subDub,
        store: store,
      );
      if (stream == null) continue;
      await downloads.startDownload(
        anime: anime,
        episode: episode,
        stream: stream,
        store: store,
      );
      done++;
      onProgress?.call(done, episodes.length);
    }
  }

  /// 0.2.60: downloads interrupted by an app kill are marked 'paused' in
  /// main(); this picks them back up, rebuilding the title from the
  /// saved download record (files already fetched are reused).
  Future<void> resumeDownloads(SettingsStore store) async {
    final List<String> keys = store.downloadStatus.entries
        .where(
          (MapEntry<String, String> e) =>
              e.value == 'paused' || e.value == 'downloading',
        )
        .map((MapEntry<String, String> e) => e.key)
        .toList();
    for (final String key in keys) {
      final Map<String, dynamic>? record = store.downloadRecordFor(key);
      if (record == null) continue;
      final int? episodeNumber = int.tryParse(key.split(':').last);
      if (episodeNumber == null) continue;
      final Anime anime = Anime(
        id: record['animeId'] as String? ?? key.split(':').first,
        anilistId: (record['anilistId'] as num?)?.toInt(),
        title: record['title'] as String? ?? 'Unknown',
        rating: (record['rating'] as num?)?.toDouble() ?? 0,
        year: (record['year'] as num?)?.toInt() ?? 0,
        episodeCount: (record['episodeCount'] as num?)?.toInt() ?? 0,
        genres: const <String>[],
        synopsis: '',
        gradient: const <Color>[Color(0xFF3B2A6B), Color(0xFF120E24)],
        posterUrl: record['posterUrl'] as String?,
      );
      final Episode episode = Episode(
        number: episodeNumber,
        title: 'Episode $episodeNumber',
        duration: '24:00',
        synopsis: '',
        airDate: '',
        hasDub: true,
      );
      final ResolvedStream? stream = await resolveEpisode(
        anime: anime,
        episode: episodeNumber,
        subDub: 'Sub',
        store: store,
      );
      if (stream == null) continue;
      await downloads.startDownload(
        anime: anime,
        episode: episode,
        stream: stream,
        store: store,
      );
    }
  }

  /// Push a Collection status to AniList + MAL (best-effort, never
  /// throws). Resolves the MAL id via AniList when the catalogue entry
  /// doesn't carry one. Called when the user changes My List status
  /// or starts/finishes an anime. [progress] (0.2.11) is the episode
  /// number just finished — when given, AniList also gets the
  /// episode progress (e.g. 5/12), not just the status.
  Future<void> pushListStatus({
    required SettingsStore store,
    required Anime anime,
    required String status, // 'watching' | 'finished' | 'plan'
    int? progress,
  }) async {
    if (store.anilistConnected && anime.anilistId != null) {
      final bool ok = await anilist.saveListEntry(
        store.anilistToken!,
        anime.anilistId!,
        anilistListStatus(status),
        progress: progress,
      );
      if (ok) {
        store.markRemoteStatus(
          'anilist',
          SettingsStore.keyFor(anime),
          status,
        );
        await store.saveRemoteStatus();
      }
    }
    if (store.malConnected) {
      int? malId = anime.malId;
      if (malId == null && anime.anilistId != null) {
        try {
          final Anime? detail = await anilist.mediaById(anime.anilistId!);
          malId = detail?.malId;
        } catch (_) {
          malId = null;
        }
      }
      if (malId != null) {
        final bool ok = await _malWithRefresh(store, (String token) async {
          await oauth.malSaveListStatus(
            token,
            malId!,
            malListStatus(status),
          );
        });
        if (ok) {
          store.markRemoteStatus('mal', SettingsStore.keyFor(anime), status);
          await store.saveRemoteStatus();
        }
      }
    }
  }

  /// Two-way AniList sync, PULL half (0.2.11): fetch the user's
  /// AniList list and merge it into the local Collection.
  ///
  /// AniList wins for every entry it has (it is the source of truth
  /// for those titles); local-only titles are left alone (never
  /// deleted by a pull). 0.2.32: the WHOLE list is pulled — DROPPED
  /// and PAUSED included — and merged in a single pass. Synced titles
  /// are kept in the store's synced library so Collection can show
  /// titles that are not in the bundled catalogue.
  ///
  /// 0.2.45: refresh the cached profile pictures the Settings header
  /// shows, so a signed-in account opens with its real avatar and
  /// banner instead of a placeholder. Best-effort and silent: a failed
  /// call keeps whatever was cached, and nothing waits on it.
  Future<void> refreshAccountProfiles(SettingsStore store) async {
    final String? anilistToken = store.anilistToken;
    if (anilistToken != null && anilistToken.isNotEmpty) {
      final ({String name, String? avatar, String? banner})? profile =
          await anilist.viewerProfile(anilistToken);
      if (profile != null) {
        await store.setAnilistProfile(
          avatar: profile.avatar,
          banner: profile.banner,
        );
      }
    }
    final String? malToken = store.malAccessToken;
    if (malToken != null && malToken.isNotEmpty) {
      final ({String name, String? avatar})? profile =
          await oauth.malProfile(malToken);
      if (profile != null) {
        await store.setMalProfile(avatar: profile.avatar);
      }
    }
  }

  /// [firstSync] is kept for the login call site; AniList always
  /// overwrites, so it no longer changes the merge.
  ///
  /// Returns the number of entries merged. Best-effort, never
  /// throws. When [force] is false, pulls at most once every
  /// 15 minutes (the Collection open/refresh path calls this
  /// repeatedly).
  Future<int> pullAnilistList({
    required SettingsStore store,
    bool force = false,
    bool firstSync = false,
  }) async {
    if (!store.anilistConnected) return 0;
    final String? token = store.anilistToken;
    if (token == null || token.isEmpty) return 0;
    if (!force) {
      final int last = store.lastAnilistSyncAt;
      if (last > 0 &&
          DateTime.now().millisecondsSinceEpoch - last <
              const Duration(minutes: 15).inMilliseconds) {
        return 0;
      }
    }
    final List<AnilistListEntry> entries = await anilist.fetchUserList(
      token,
    );
    if (entries.isEmpty) return 0;
    final int merged = await store.applyPulledList(<PulledListEntry>[
      for (final AnilistListEntry entry in entries)
        (
          anime: entry.anime,
          status: anilistStatusToList(entry.status),
          progress: entry.progress,
        ),
    ], remote: 'anilist');
    await store.setLastAnilistSyncAt(
      DateTime.now().millisecondsSinceEpoch,
    );
    return merged;
  }

  /// AniList list status → local Collection status (0.2.32).
  static String anilistStatusToList(String status) {
    return switch (status) {
      'COMPLETED' => 'finished',
      'PLANNING' => 'plan',
      'DROPPED' => 'dropped',
      'PAUSED' => 'paused',
      'REPEATING' => 'repeating',
      _ => 'watching', // CURRENT
    };
  }

  /// MAL list status → local Collection status (0.2.32).
  static String malStatusToList(String status) {
    return switch (status) {
      'completed' => 'finished',
      'plan_to_watch' => 'plan',
      'dropped' => 'dropped',
      'on_hold' => 'paused',
      _ => 'watching',
    };
  }

  /// Local Collection status → AniList list status (push half).
  static String anilistListStatus(String status) {
    return switch (status) {
      'finished' => 'COMPLETED',
      'plan' => 'PLANNING',
      'dropped' => 'DROPPED',
      'paused' => 'PAUSED',
      'repeating' => 'REPEATING',
      _ => 'CURRENT',
    };
  }

  /// Local Collection status → MAL list status (push half).
  static String malListStatus(String status) {
    return switch (status) {
      'finished' => 'completed',
      'plan' => 'plan_to_watch',
      'dropped' => 'dropped',
      'paused' => 'on_hold',
      _ => 'watching',
    };
  }

  /// The statuses AniBee can hold. Anything else in the map (a stale
  /// pre-0.2.18 key, a junk value) is never pushed.
  static const Set<String> _localStatuses = <String>{
    'watching',
    'finished',
    'plan',
    'dropped',
    'paused',
  };

  /// AniList id from a canonical list key ('al:918'). Legacy
  /// 'anilist-918' keys are read the same way; anything else is null.
  static int? _anilistIdFromKey(String key) {
    if (key.startsWith('al:')) return int.tryParse(key.substring(3));
    final RegExpMatch? m = RegExp(r'^anilist-(\d+)$').firstMatch(key);
    if (m != null) return int.tryParse(m.group(1)!);
    return null;
  }

  /// MAL sync, PULL half (0.2.32): fetch the user's MAL list and fill
  /// in the titles AniList did not place. A show that is only on the
  /// MAL list still lands in its Collection tab; a show on both keeps
  /// the AniList placement (AniList stays the source of truth for it).
  /// Titles are matched on the MAL id, so the same anime is never
  /// drawn twice from the two services.
  ///
  /// Best-effort, never throws. When [force] is false, pulls at most
  /// once every 15 minutes.
  Future<int> pullMalList({
    required SettingsStore store,
    bool force = false,
  }) async {
    if (!store.malConnected) return 0;
    if (!force) {
      final int last = store.lastMalSyncAt;
      if (last > 0 &&
          DateTime.now().millisecondsSinceEpoch - last <
              const Duration(minutes: 15).inMilliseconds) {
        return 0;
      }
    }
    List<MalListEntry> entries = <MalListEntry>[];
    final bool ok = await _malWithRefresh(store, (String token) async {
      entries = await oauth.malAnimeList(token);
    });
    if (!ok || entries.isEmpty) return 0;
    // MAL does not report AniList ids, so match on the MAL id: every
    // AniList entry and catalogue title carries idMal when it has one.
    final Map<int, Anime> byMalId = <int, Anime>{};
    for (final Anime a in <Anime>[
      ...mockCatalogue(),
      ...store.syncedAnimeList,
    ]) {
      final int? malId = a.malId;
      if (malId != null) byMalId[malId] = a;
    }
    final int merged = await store.applyPulledList(<PulledListEntry>[
      for (final MalListEntry e in entries)
        (
          anime: byMalId[e.id] ?? animeFromMalEntry(e),
          status: malStatusToList(e.status),
          progress: e.progress,
        ),
    ], overwriteStatus: false, remote: 'mal');
    await store.setLastMalSyncAt(DateTime.now().millisecondsSinceEpoch);
    return merged;
  }

  /// A MAL list node as an [Anime] (0.2.32). Id is `mal-<id>` — the
  /// title has no AniList id from this API, so it is keyed by its MAL
  /// id; Collection already merges it like any other synced title.
  ///
  /// 0.2.17: the MAL node's media type and airing status become the
  /// Anime's format and status, so the filter sheet can offer them.
  static Anime animeFromMalEntry(MalListEntry e) {
    return Anime(
      id: 'mal-${e.id}',
      malId: e.id,
      title: e.title,
      rating: e.rating,
      year: e.year,
      episodeCount: e.episodeCount,
      genres: e.genres,
      synopsis: e.synopsis,
      posterUrl: e.posterUrl,
      format: e.format.isEmpty ? null : e.format,
      status: e.airingStatus.isEmpty ? null : e.airingStatus,
      gradient: const <Color>[Color(0xFF3B2A6B), Color(0xFF120E24)],
    );
  }

  /// 0.2.17: fill Format / Status / Country for the titles in My List
  /// whose entry has them blank — that is every MAL-synced title (the
  /// MAL API has no country of origin, and older entries carry no
  /// format) and every bundled catalogue title, which stores neither.
  /// Without this the filter sheet could only offer Genre and Year.
  ///
  /// Batched by 50 ids, best-effort and silent: a title AniList does
  /// not know keeps its blank fields and is simply not offered in the
  /// filter. Runs only while something is missing, so a filled library
  /// costs no request at all.
  Future<int> enrichLibrary(SettingsStore store) async {
    final List<Anime> library = <Anime>[
      ...store.syncedAnimeList,
      ...mockCatalogue(),
    ].where((Anime a) => store.statusOf(a) != null).toList();
    final List<Anime> need = library
        .where(
          (Anime a) =>
              a.country.isEmpty ||
              (a.format ?? '').isEmpty ||
              (a.status ?? '').isEmpty,
        )
        .where((Anime a) => a.anilistId != null || a.malId != null)
        .toList();
    if (need.isEmpty) return 0;
    final List<int> ids = <int>{
      for (final Anime a in need)
        if (a.anilistId != null) a.anilistId!,
    }.toList();
    final List<int> malIds = <int>{
      for (final Anime a in need)
        if (a.malId != null) a.malId!,
    }.toList();
    final List<MediaMeta> meta = await anilist.mediaMeta(
      ids: ids,
      malIds: malIds,
    );
    if (meta.isEmpty) return 0;
    final Map<int, MediaMeta> byId = <int, MediaMeta>{};
    final Map<int, MediaMeta> byMalId = <int, MediaMeta>{};
    for (final MediaMeta m in meta) {
      if (m.id > 0) byId.putIfAbsent(m.id, () => m);
      if (m.malId > 0) byMalId.putIfAbsent(m.malId, () => m);
    }
    final List<Anime> updated = <Anime>[];
    for (final Anime a in need) {
      final MediaMeta? found = byId[a.anilistId] ?? byMalId[a.malId];
      if (found == null) continue;
      final Anime next = a.copyWith(
        format: (a.format ?? '').isEmpty && found.format.isNotEmpty
            ? found.format
            : null,
        status: (a.status ?? '').isEmpty && found.status.isNotEmpty
            ? found.status
            : null,
        country: a.country.isEmpty && found.country.isNotEmpty
            ? found.country
            : null,
      );
      if (next.country == a.country &&
          next.format == a.format &&
          next.status == a.status) {
        continue;
      }
      updated.add(next);
    }
    if (updated.isEmpty) return 0;
    await store.upsertSyncedAnimeAll(updated);
    return updated.length;
  }

  /// Sync, PUSH half (0.2.32): send the titles the user changed INSIDE
  /// AniBee to both services, so a show you add or move here (Watching
  /// → Dropped, bookmarked, on hold) lands on AniList and MAL as well.
  ///
  /// Only [SettingsStore.pendingPushes] is sent — the queue filled by
  /// setListStatus / toggleSaved, i.e. things the user did here. An
  /// entry that came from MAL or AniList and was never touched in the
  /// app is never rewritten, so a sync cannot move titles around on
  /// the user's real lists. A round stops after [maxPerRun] writes and
  /// the rest continue on the next sync.
  ///
  /// A title is only sent to a service that knows its id: an
  /// AniList-sourced show goes to both (its MAL id comes from AniList),
  /// a MAL-only show goes to MAL. Nothing is ever removed remotely —
  /// this only ever writes a list status.
  /// Best-effort — per-title failures stay queued, never thrown.
  Future<int> pushLocalLists({
    required SettingsStore store,
    int maxPerRun = kMaxListPushPerRun,
  }) async {
    final bool toAnilist = store.anilistConnected;
    final bool toMal = store.malConnected;
    final List<String> pending = store.pendingPushes.toList();
    if (pending.isEmpty || (!toAnilist && !toMal)) return 0;
    final String? anilistToken = store.anilistToken;
    // Resolve the ids of every local key once, from the catalogue + the
    // synced library (a title seen only in a store key is still pushed
    // to AniList, whose id the key itself carries).
    final Map<String, Anime> byKey = <String, Anime>{};
    for (final Anime a in <Anime>[
      ...mockCatalogue(),
      ...store.syncedAnimeList,
    ]) {
      byKey[SettingsStore.keyFor(a)] = a;
    }
    int sent = 0;
    bool changed = false;
    for (final String key in pending) {
      if (sent >= maxPerRun) break;
      final String? status = store.listStatus[key];
      if (status == null || !_localStatuses.contains(status)) {
        // Left the list here — nothing to send, and nothing is ever
        // deleted on the services.
        store.pendingPushes.remove(key);
        changed = true;
        continue;
      }
      final Anime? anime = byKey[key];
      final int? anilistId = anime?.anilistId ?? _anilistIdFromKey(key);
      final int? malId = anime?.malId;
      bool stayQueued = false;
      if (toAnilist && anilistToken != null && anilistId != null) {
        final bool ok = await anilist.saveListEntry(
          anilistToken,
          anilistId,
          anilistListStatus(status),
        );
        if (ok) {
          store.markRemoteStatus('anilist', key, status);
          sent++;
        } else {
          stayQueued = true;
        }
      }
      if (toMal && malId != null) {
        final bool ok = await _malWithRefresh(store, (String token) async {
          await oauth.malSaveListStatus(
            token,
            malId,
            malListStatus(status),
          );
        });
        if (ok) {
          store.markRemoteStatus('mal', key, status);
          sent++;
        } else {
          stayQueued = true;
        }
      }
      if (!stayQueued) {
        store.pendingPushes.remove(key);
        changed = true;
      }
    }
    if (changed) await store.savePendingPushes();
    if (sent > 0) await store.saveRemoteStatus();
    return sent;
  }

  /// Collection thumbnails (0.2.33): fetch the per-episode stills of the
  /// titles in the user's lists (AniList `streamingEpisodes`), batched,
  /// and cache them in the store so a list card shows a frame from the
  /// episode instead of the cover art.
  ///
  /// Silent and best-effort: titles whose still for the current episode
  /// is already cached cost nothing, titles without an AniList id are
  /// skipped (resolving each one by title would be a request per card),
  /// and the batch helper makes one request per 10 shows. Returns how
  /// many titles got new stills.
  Future<int> refreshCollectionStills({
    required SettingsStore store,
    int maxTitles = 120,
  }) async {
    final List<Anime> all = <Anime>[
      ...mockCatalogue(),
      ...store.syncedAnimeList,
    ];
    final Map<int, String> keyById = <int, String>{};
    final List<int> ids = <int>[];
    for (final Anime a in all) {
      if (store.statusOf(a) == null) continue;
      final int? id = a.anilistId;
      if (id == null) continue;
      final String key = SettingsStore.keyFor(a);
      keyById[id] = key;
      final int? ep = store.progressEpisodeFor(a) ?? a.currentEpisode;
      final int wanted = (ep == null || ep <= 0) ? 1 : ep;
      if (store.episodeStills.containsKey('$key|$wanted')) continue;
      ids.add(id);
      if (ids.length >= maxTitles) break;
    }
    if (ids.isEmpty) return 0;
    final Map<int, Map<int, String>> stills = await anilist.fetchStillsBatch(
      ids,
    );
    int stored = 0;
    for (final MapEntry<int, Map<int, String>> entry in stills.entries) {
      final String? key = keyById[entry.key];
      if (key == null) continue;
      await store.setStills(key, entry.value);
      stored++;
    }
    return stored;
  }

  /// Run a MAL call with a fresh token (refresh when expired).
  /// Returns false when no usable token exists.
  Future<bool> _malWithRefresh(
    SettingsStore store,
    Future<void> Function(String token) call,
  ) async {
    String? token = store.malAccessToken;
    if (token == null || token.isEmpty) return false;
    final DateTime? expiry = store.malTokenExpiry;
    if (expiry != null &&
        DateTime.now().isAfter(expiry.subtract(const Duration(minutes: 5)))) {
      final String? refresh = store.malRefreshToken;
      // 0.2.3: the MAL client ID comes from the remote config now
      // (never typed in by the user).
      final String clientId = configService?.config.malClientId ?? '';
      if (refresh == null || clientId.isEmpty) return false;
      try {
        final MalTokens tokens = await oauth.refreshMalToken(
          clientId: clientId,
          refreshToken: refresh,
        );
        if (!tokens.isValid) return false;
        await store.setMalSession(
          accessToken: tokens.accessToken,
          refreshToken: tokens.refreshToken,
          expiry: DateTime.now().add(
            Duration(seconds: tokens.expiresInSeconds),
          ),
          username: store.malUsername,
        );
        token = tokens.accessToken;
      } catch (_) {
        return false;
      }
    }
    try {
      await call(token);
      return true;
    } catch (_) {
      return false;
    }
  }
}
