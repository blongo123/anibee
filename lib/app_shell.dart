import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models.dart';
import 'player/mini_player.dart';
import 'player/trailer_player.dart';
import 'screens/full_player_screen.dart';
import 'services/app_services.dart';
import 'services/miruro_resolver.dart';
import 'services/provider_config.dart';
import 'services/update_service.dart';
import 'settings_store.dart';
import 'widgets/top_notification.dart';
import 'screens/collection_screen.dart';
import 'screens/detail_screen.dart';
import 'screens/home_screen.dart';
import 'screens/schedule_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/watch_screen.dart';
import 'widgets/adaptive.dart';
import 'app_chrome.dart';
import 'widgets/page_route.dart';

/// Root tab shell: 4 tabs under the liquid-glass nav pill.
/// The pill is Positioned directly on the Stack (never wrapped in
/// Transform/Padding — Zeus b90 lesson).
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.store,
    required this.configService,
    required this.services,
    this.checkForUpdate,
  });

  final SettingsStore store;
  final ProviderConfigService configService;
  final AppServices services;

  /// Update check (0.2.17): override for tests — a function that
  /// returns the newer release, or null. Production passes nothing
  /// and the real [UpdateService.checkForUpdate] runs.
  final Future<UpdateAvailable?> Function()? checkForUpdate;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {

  @override
  void initState() {
    super.initState();
    // 0.2.55: tapping the small box brings the watch page back around
    // the very player it is showing, so the episode never restarts.
    MiniPlayerController.instance.onExpand = _expandMini;
    // 0.2.17: update check on cold start — fire-and-forget after
    // the first frame, never blocking launch. Any failure is
    // silent inside the service (offline / private repo).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_maybeShowUpdateDialog());
      // 0.2.45: the Settings profile header wants the real avatar and
      // banner — refresh them once per cold start, silently.
      unawaited(widget.services.refreshAccountProfiles(widget.store));
    });
  }

  /// Show "A new version is available" once per cold start when a newer
  /// release exists and the user has not dismissed that version
  /// with "Later". Download opens the release page in the
  /// browser (iOS cannot install an IPA from inside the app).
  Future<void> _maybeShowUpdateDialog() async {
    if (!mounted) return;
    final UpdateAvailable? update =
        await (widget.checkForUpdate ?? UpdateService.checkForUpdate)();
    if (!mounted || update == null) return;
    if (widget.store.skippedUpdateVersion == update.tag) return;
    final bool? download = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return AlertDialog(
          backgroundColor: const Color(0xFF17171F),
          title: Text(
            'A new version is available — ${update.tag}',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
            ),
          ),
          content: const Text(
            'Download the new AniBee version and install it with eSign.',
            style: TextStyle(color: Colors.white70),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text(
                'Later',
                style: TextStyle(color: Colors.white70),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text(
                'Download',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        );
      },
    );
    if (!mounted) return;
    if (download == true) {
      await launchUrl(
        Uri.parse(update.url),
        mode: LaunchMode.externalApplication,
      );
    } else {
      await widget.store.skipUpdateVersion(update.tag);
    }
  }

  /// 0.2.55: the small box was tapped. Rebuild the watch page around
  /// the running player — same episode, same second — so the user is
  /// back on YouTube's "video + episodes + likes" page.
  void _expandMini() {
    final MiniPlayerController c = MiniPlayerController.instance;
    final TrailerPlayer? player = c.player;
    final Anime? anime = c.anime;
    final Episode? episode = c.episode;
    if (player == null || anime == null || episode == null || !mounted) {
      return;
    }
    final List<Episode> episodes =
        c.episodes.isNotEmpty ? c.episodes : mockEpisodes(anime);
    final Episode initial = episodes.firstWhere(
      (Episode e) => e.number == episode.number,
      orElse: () => episode,
    );
    // 0.2.61: no hide-then-push. The window has already grown to cover
    // the exact slot this page paints its video in, so the page simply
    // cross-fades in AROUND it and the window is taken away once that
    // fade has finished — the picture never blinks and never stretches.
    final FadePageRoute<void> route = FadePageRoute<void>(
      builder: (BuildContext context) => WatchScreen(
        store: widget.store,
        services: widget.services,
        anime: anime,
        episodes: episodes,
        initialEpisode: initial,
        trailer: player,
        stream: c.stream,
        subDub: c.subDub,
        alreadyPlaying: true,
        onEpisodeChanged: (Episode ep) =>
            widget.store.markProgress(anime, ep.number),
      ),
    );
    Navigator.of(context).push(route);
    route.animation?.addStatusListener((AnimationStatus status) {
      if (status == AnimationStatus.completed) {
        MiniPlayerController.instance.hide();
      }
    });
  }

  void _openAnime(Anime anime, {bool autoPlay = false}) {
    Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (BuildContext context) => DetailScreen(
          anime: anime,
          store: widget.store,
          services: widget.services,
          autoPlay: autoPlay,
          // 0.2.49: Continue Watching opens the EPISODE, not the anime
          // page first — the fetch happens behind a small splash and
          // the watch page replaces it.
          resumeDirectly: autoPlay,
        ),
      ),
    );
  }

  /// Play a completed download offline (0.2.5): rebuild the anime
  /// from the download record, open the local file in the full
  /// player. Episode switches inside the player prefer the local
  /// file when that episode is downloaded, else resolve online.
  void _playOffline(String key) {
    final Map<String, dynamic>? record = widget.store.downloadRecordFor(key);
    if (record == null) {
      TopNotification.show(
        context,
        'Download not found — please download it again.',
      );
      return;
    }
    final String status = widget.store.downloadStatus[key] ?? '';
    if (status == 'downloading') {
      TopNotification.show(context, 'Still downloading — please wait.');
      return;
    }
    if (status == 'failed') {
      TopNotification.show(
        context,
        'Download failed — re-download it from the episode list.',
      );
      return;
    }
    final Anime anime = Anime(
      id: record['animeId'] as String? ?? '',
      anilistId: (record['anilistId'] as num?)?.toInt(),
      title: record['title'] as String? ?? 'Unknown',
      rating: 0,
      year: 0,
      episodeCount: (record['episodeCount'] as num?)?.toInt() ?? 0,
      genres: const <String>[],
      synopsis: '',
      gradient: const <Color>[Color(0xFF3B2A6B), Color(0xFF120E24)],
      posterUrl: record['posterUrl'] as String?,
    );
    final List<Episode> episodes = mockEpisodes(anime);
    final int epNum = (record['episode'] as num?)?.toInt() ?? 1;
    final Episode initial = episodes.firstWhere(
      (Episode e) => e.number == epNum,
      orElse: () => episodes.first,
    );
    final ResolvedStream? local = widget.services.downloads.localStreamFor(
      key,
      widget.store,
    );
    if (local == null) {
      TopNotification.show(
        context,
        'Download file not found — please download it again.',
      );
      return;
    }
    final TrailerPlayer trailer = TrailerPlayer();
    Navigator.of(context)
        .push(
          SmoothPageRoute<PlayerExit>(
            builder: (BuildContext context) => FullPlayerScreen(
              trailer: trailer,
              store: widget.store,
              anime: anime,
              episodes: episodes,
              initialEpisode: initial,
              stream: local,
              onEpisodeChanged: (Episode ep) =>
                  widget.store.markProgress(anime, ep.number),
              resolver: widget.services.miruro,
              anilist: widget.services.anilist,
              subDub: 'Sub',
              onResolveEpisode: (Episode episode) async {
                final String k = '${anime.id}:${episode.number}';
                final ResolvedStream? offline = widget.services.downloads
                    .localStreamFor(k, widget.store);
                if (offline != null) return offline;
                return widget.services.resolveEpisode(
                  anime: anime,
                  episode: episode.number,
                  subDub: 'Sub',
                  store: widget.store,
                );
              },
            ),
          ),
        )
        .then((PlayerExit? exit) {
          // 0.2.47: dragged down — keep playing in the mini window.
          // 0.2.55: a downward swipe now returns "inline", and offline
          // playback has no page underneath, so both land in the box.
          if (exit == PlayerExit.mini || exit == PlayerExit.inline) {
            MiniPlayerController.instance.attach(
              trailer,
              title: anime.title,
              subtitle: 'Episode ${initial.number}',
              owned: true,
              store: widget.store,
              anime: anime,
              episode: initial.number,
              services: widget.services,
              episodes: episodes,
              stream: local,
              subDub: 'Sub',
            );
            return;
          }
          trailer.dispose();
        });
  }

  @override
  Widget build(BuildContext context) {
    // 0.2.56: the selected tab lives in AppChrome, because the
    // navigation bar is now drawn above every route instead of inside
    // this shell (see lib/app_chrome.dart).
    return ListenableBuilder(
      listenable: AppChrome.instance,
      builder: (BuildContext context, Widget? _) {
        final int tab = AppChrome.instance.tab;
        final Widget tabs = IndexedStack(
          index: tab,
          children: <Widget>[
            _TabFade(
              active: tab == 0,
              child: HomeScreen(
                store: widget.store,
                anilist: widget.services.anilist,
                services: widget.services,
                airing: widget.services.airing,
                airingNotifications: widget.services.airingNotifications,
                onOpenAnime: _openAnime,
                onWatchNow: (Anime anime) => _openAnime(anime, autoPlay: true),
              ),
            ),
            // 0.2.14: animetsu's order — Schedule, then Browse, then
            // My List. Downloads has no destination on the site; it is
            // still reachable from Settings → Downloads.
            _TabFade(
              active: tab == 1,
              child: ScheduleScreen(
                anilist: widget.services.anilist,
                onOpenAnime: _openAnime,
              ),
            ),
            _TabFade(
              active: tab == 2,
              child: SearchScreen(
                onOpenAnime: _openAnime,
                anilist: widget.services.anilist,
                store: widget.store,
              ),
            ),
            _TabFade(
              active: tab == 3,
              child: CollectionScreen(
                store: widget.store,
                services: widget.services,
                onOpenAnime: _openAnime,
                onBrowse: () => AppChrome.instance.setTab(2),
              ),
            ),
            _TabFade(
              active: tab == 4,
              child: SettingsScreen(
                store: widget.store,
                configService: widget.configService,
                services: widget.services,
                onPlayDownload: _playOffline,
              ),
            ),
          ],
        );

        // 0.2.34: tablet / wide-screen layout — the tab content sits
        // centred in a readable column. The floating pill is the same
        // on phone and tablet (YouTube-style) and is drawn by
        // GlobalNavBar, not here.
        final bool wide = isWideScreen(context);
        return Scaffold(
          body: wide ? ContentFrame(maxWidth: 1000, child: tabs) : tabs,
        );
      },
    );
  }
}

/// Fade + slight rise when a tab becomes active: tab switches feel
/// smooth instead of snapping (IndexedStack alone swaps instantly).
/// State is preserved — IndexedStack keeps every tab alive; this only
/// animates the incoming tab's opacity on activation.
class _TabFade extends StatefulWidget {
  const _TabFade({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  State<_TabFade> createState() => _TabFadeState();
}

class _TabFadeState extends State<_TabFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0, 0.015),
    end: Offset.zero,
  ).animate(_fade);

  @override
  void initState() {
    super.initState();
    if (widget.active) _controller.value = 1;
  }

  @override
  void didUpdateWidget(covariant _TabFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(position: _slide, child: widget.child),
    );
  }
}
