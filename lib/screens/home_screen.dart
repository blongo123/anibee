import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reicon_flutter/reicon_flutter.dart';

import '../app_chrome.dart';
import '../models.dart';
import '../services/airing_notifications.dart';
import '../services/airing_service.dart';
import '../services/anilist_service.dart';
import '../services/animetsu_service.dart';
import '../services/app_services.dart';
import '../services/for_you_service.dart';
import '../services/viewer_store.dart';
import '../settings_store.dart';
import '../theme.dart';
import 'category_screen.dart';
import 'schedule_screen.dart';
import '../widgets/fast_image.dart';
import '../widgets/poster.dart';
import '../widgets/premium_picker.dart';
import '../widgets/recent_releases.dart';
import '../widgets/reicon_icon.dart';
import '../widgets/search_overlay.dart';
import '../widgets/top_notification.dart';

/// Home — the animetsu shape (0.2.69), AniBee branding.
///
/// Full-bleed hero carousel with the wordmark over it (title, "TV Show /
/// AIRING / year" labels, Watch Now + "+") -> page dots -> Continue
/// Watching -> Trending Now / Popular This Season / Top Rated /
/// Top Upcoming rows, each straight from animetsu's own feed with a
/// "see all" arrow -> For You -> Airing Soon -> Movies -> today's
/// releases. Offline every row falls back to the bundled catalogue.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.store,
    required this.anilist,
    this.airing,
    this.airingNotifications,
    required this.onOpenAnime,
    required this.onWatchNow,
    this.services,
  });

  final SettingsStore store;
  final AniListService anilist;

  /// 0.2.41: the resolver cascade, so the Recent Releases preview can
  /// fall through to another server when Miruro is down. Null in tests.
  final AppServices? services;

  /// Upcoming-airing service (0.2.10). Null in tests / when not
  /// wired — Home builds a default one from [anilist].
  final AiringService? airing;

  /// Local airing alerts (0.2.10). Null in tests — no permission
  /// prompt and no scheduling there.
  final AiringNotifications? airingNotifications;

  final ValueChanged<Anime> onOpenAnime;

  /// Hero "Watch Now" opens the Detail screen straight into the player.
  final ValueChanged<Anime> onWatchNow;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final PageController _pageController = PageController();
  Timer? _autoTimer;
  int _page = 0;

  /// 0.2.13: the search pop-up is open on this page. The magnifier in
  /// the top bar becomes an X while it is, like animetsu.
  bool _searchOpen = false;

  /// 0.2.11: every Home row comes from animetsu's own feed, so the page
  /// matches the site. Null means "not loaded yet, or offline" — each
  /// row then falls back to the bundled catalogue, so Home is never
  /// blank.
  AnimetsuHome? _home;

  /// The client that answers with the feed. The app passes AppServices
  /// down; tests (and an unwired Home) share one fallback instance so
  /// they never build a second cache.
  static final AnimetsuService _fallbackAnimetsu = AnimetsuService();
  AnimetsuService get _animetsu =>
      widget.services?.animetsu ?? _fallbackAnimetsu;

  /// MOVIES row (0.2.9, last section on Home): starts on the bundled
  /// list so the row is never blank, then swaps in animetsu's `movies`
  /// row when the feed answers. Fixed bottom section.
  List<Anime> _movies = mockMovies();

  /// AIRING SOON (0.2.10): upcoming episodes for followed titles
  /// (AniList list when connected, Continue Watching ids, else
  /// trending airing). Hidden when empty.
  List<AiringEntry> _airing = <AiringEntry>[];

  /// 0.2.39: "For You" — built from watch history + likes/dislikes.
  List<Anime> _forYou = <Anime>[];
  final ViewerStore _viewer = ViewerStore.instance;

  Future<void> _loadForYou() async {
    final List<Anime> items = await ForYouService(anilist: widget.anilist)
        .build(
          history: widget.store.watchHistory,
          liked: _viewer.likedKeys,
          disliked: _viewer.dislikedKeys,
        );
    if (!mounted) return;
    setState(() => _forYou = items);
  }

  void _openSchedule() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => ScheduleScreen(
          anilist: widget.anilist,
          onOpenAnime: widget.onOpenAnime,
        ),
      ),
    );
  }

  /// Ticks the countdown text once a minute while airings show.
  Timer? _countdownTimer;

  /// AniList-connected state at the last airing load — a login /
  /// logout flips the airing source, so reload then.
  bool _wasConnected = false;

  @override
  void initState() {
    super.initState();
    // 0.2.39: For You needs the viewer's likes/dislikes (loaded from
    // disk) before it can rank anything.
    unawaited(
      _viewer.load().then((_) {
        if (mounted) unawaited(_loadForYou());
      }),
    );
    unawaited(_loadHome());
    // The movies row starts its own (cheap, cached) answer at the same
    // time: a slow or missing feed must never leave that row blank. The
    // feed's own `movies` list wins when it has one.
    unawaited(_loadMoviesFallback());
    unawaited(_loadAiring());
    _wasConnected = widget.store.anilistConnected;
    widget.store.addListener(_onStoreChanged);
    _countdownTimer = Timer.periodic(const Duration(minutes: 1), (Timer t) {
      if (!mounted || _airing.isEmpty) return;
      setState(() {});
    });
    _autoTimer = Timer.periodic(const Duration(seconds: 5), (Timer t) {
      if (!mounted) return;
      final int count = _heroItems.length;
      if (count < 2) return;
      final int next = (_page + 1) % count;
      _pageController.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _countdownTimer?.cancel();
    widget.store.removeListener(_onStoreChanged);
    _pageController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    if (widget.store.anilistConnected != _wasConnected) {
      _wasConnected = widget.store.anilistConnected;
      unawaited(_loadAiring());
    }
  }

  /// Upcoming airings for this user (0.2.10): AniList list when
  /// connected, else the Continue Watching AniList ids, else
  /// trending airing titles. Empty on failure — the row hides.
  Future<void> _loadAiring() async {
    final AiringService svc =
        widget.airing ?? AiringService(anilist: widget.anilist);
    final List<int> followed = widget.store.watchHistory
        .map((WatchEntry e) => e.anilistId)
        .whereType<int>()
        .toList();
    final List<AiringEntry> entries = await svc.fetchAiring(
      token: widget.store.anilistToken,
      followedIds: followed,
    );
    if (!mounted) return;
    setState(() => _airing = entries);
    unawaited(_maybeScheduleAiring());
  }

  /// After a fresh airing fetch: ask the iOS notification
  /// permission ONCE at first use (never on every launch), then
  /// schedule the alerts. Only when AniList is connected and the
  /// toggle is on; the bell in the section header re-asks manually.
  Future<void> _maybeScheduleAiring() async {
    final AiringNotifications? notifications = widget.airingNotifications;
    if (notifications == null ||
        _airing.isEmpty ||
        !widget.store.anilistConnected ||
        !widget.store.airingNotifications) {
      return;
    }
    if (!widget.store.airingPermissionAsked) {
      await widget.store.setAiringPermissionAsked(true);
      final bool granted = await notifications.requestPermission();
      if (!granted || !mounted) return;
    }
    await notifications.scheduleAiring(_airing);
  }

  /// Bell in the AIRING SOON header: (re-)ask permission and
  /// schedule the alerts, with a short banner as confirmation.
  Future<void> _onAiringBell() async {
    final AiringNotifications? notifications = widget.airingNotifications;
    if (notifications == null || !mounted) return;
    if (!widget.store.anilistConnected) {
      TopNotification.show(
        context,
        'Connect AniList to get airing alerts',
        neutral: true,
      );
      return;
    }
    final bool granted = await notifications.requestPermission();
    if (!mounted) return;
    if (granted) {
      await widget.store.setAiringNotifications(true);
      await notifications.scheduleAiring(_airing);
      if (!mounted) return;
      TopNotification.show(
        context,
        'Airing alerts on — 15 min before each episode',
        success: true,
      );
    } else {
      TopNotification.show(
        context,
        'Notifications are off — enable them in iOS Settings',
        neutral: true,
      );
    }
  }

  List<Anime> get _catalogue => mockCatalogue();

  /// 0.2.11: Trending Now — animetsu's own trending order, never a
  /// local re-sort. Falls back to the bundled catalogue when offline so
  /// the page still has artwork.
  List<Anime> get _rowTrending => _row(_home?.trending, 1, 13);

  /// 0.2.11: "Popular This Season" — animetsu's `seasonal` row, which
  /// is the site's own pick of the shows airing now.
  List<Anime> get _rowPopular => _row(_home?.seasonal, 13, 25);

  /// A live row, or the bundled catalogue slice when the feed has not
  /// answered (first frame, offline).
  List<Anime> _row(List<Anime>? live, int from, int to) {
    if (live != null && live.isNotEmpty) return live;
    final List<Anime> fallback = _catalogue;
    if (fallback.isEmpty) return const <Anime>[];
    final int end = to > fallback.length ? fallback.length : to;
    final int start = from >= end ? 0 : from;
    return fallback.sublist(start, end);
  }

  List<Anime> get _rowTopRated {
    final List<Anime>? live = _home?.top;
    if (live != null && live.isNotEmpty) return live;
    return List<Anime>.of(_catalogue)
      ..sort((Anime a, Anime b) => b.rating.compareTo(a.rating));
  }

  /// 0.2.11: "Top Upcoming" — animetsu's `upcoming` row: titles that
  /// have not started yet, most anticipated first.
  List<Anime> get _rowUpcoming {
    final List<Anime>? live = _home?.upcoming;
    if (live != null && live.isNotEmpty) return live;
    return List<Anime>.of(_catalogue)
      ..sort((Anime a, Anime b) => b.year.compareTo(a.year));
  }

  /// The hero shows the first six trending titles, preferring ones with
  /// wide banner art (the animetsu hero is a banner, not a poster).
  List<Anime> get _heroItems {
    final List<Anime> src = _rowTrending;
    final List<Anime> withBanner =
        src.where((Anime a) => (a.bannerUrl ?? '').isNotEmpty).toList();
    final List<Anime> ordered = <Anime>[...withBanner, ...src];
    final List<Anime> seen = <Anime>[];
    for (final Anime a in ordered) {
      if (seen.contains(a)) continue;
      seen.add(a);
    }
    return seen.take(6).toList();
  }

  /// 0.2.11: ONE request paints every Home row.
  ///
  /// The rows used to be four separate AniList queries plus a fifth for
  /// the movies — five round trips on every cold home, and an old one
  /// could keep stale titles on screen. animetsu's feed answers with
  /// every row at once, in the site's own order, and the service keeps
  /// it (10 minutes in memory, then on disk), so coming back to Home
  /// costs no network at all.
  Future<void> _loadHome() async {
    final AnimetsuHome? home = await _animetsu.home();
    if (!mounted || home == null) return;
    setState(() {
      _home = home;
      if (home.movies.isNotEmpty) _movies = home.movies;
      _page = 0;
    });
  }

  /// TRENDING MOVIES (0.2.9): the one row AniList still answers for, so
  /// the row is never blank while the feed is slow, offline, or has no
  /// `movies` list. The feed's own `movies` row wins once it lands.
  Future<void> _loadMoviesFallback() async {
    final List<Anime> live = await widget.anilist.fetchRanked(
      sort: 'TRENDING_DESC',
      format: 'MOVIE',
      limit: 20,
    );
    if (!mounted || live.isEmpty) return;
    // The feed already filled the row — keep its own pick.
    if ((_home?.movies ?? const <Anime>[]).isNotEmpty) return;
    setState(() => _movies = live);
  }

  Future<void> _confirmClearWatchHistory() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          backgroundColor: const Color(0xFF17171F),
          title: const Text(
            'Clear Continue Watching?',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
          ),
          content: const Text(
            'This removes all your saved watch progress from the Home row.',
            style: TextStyle(color: Colors.white70),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text(
                'Cancel',
                style: TextStyle(color: Colors.white70),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text(
                'Clear All',
                style: TextStyle(
                  color: Colors.redAccent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        );
      },
    );
    if (confirmed == true) {
      await widget.store.clearWatchHistory();
    }
  }

  /// Value of the "Remove from Continue Watching" picker row (0.2.17).
  static const String _removeFromContinueWatching = 'remove-cw';

  Future<void> _showListSheet(WatchEntry entry) async {
    final Anime anime = entry.toAnime();
    final String? current = widget.store.statusOf(anime);
    final String? picked = await showPremiumPicker<String>(
      context: context,
      title: anime.title,
      selected: current,
      options: const <PremiumPickerOption<String>>[
        PremiumPickerOption(value: 'watching', label: 'Move to Watching'),
        PremiumPickerOption(value: 'finished', label: 'Move to Completed'),
        PremiumPickerOption(value: 'plan', label: 'Move to Plan to Watch'),
        PremiumPickerOption(value: 'dropped', label: 'Move to Dropped'),
        PremiumPickerOption(
          value: '',
          label: 'Remove from list',
          destructive: true,
        ),
        // 0.2.17: per-item removal from Continue Watching. Until
        // now the only way out was "Clear All" — "Remove from list"
        // only clears the list status, NOT the watch-history entry,
        // so the card stayed in the row (user report 2026-11-24).
        // This row removes the history entry, so the card leaves
        // the row immediately and stays gone after a restart.
        PremiumPickerOption(
          value: _removeFromContinueWatching,
          label: 'Remove from Continue Watching',
          destructive: true,
        ),
      ],
    );
    if (picked == null) return;
    if (picked == _removeFromContinueWatching) {
      await widget.store.removeWatchEntry(entry.key);
      return;
    }
    if (picked.isEmpty) {
      await widget.store.setListStatus(anime, null);
    } else {
      await widget.store.setListStatus(anime, picked);
    }
  }

  // ------------------------------------------------------------ layout

  /// The wordmark and its two icons, drawn OVER the hero (0.2.69) —
  /// animetsu keeps its name on the artwork.
  Widget _topBar(Color accent) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 6, 0),
          child: Row(
            children: <Widget>[
              Text.rich(
                TextSpan(
                  children: <TextSpan>[
                    TextSpan(
                      text: 'Ani',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                        shadows: const <Shadow>[
                          Shadow(color: Color(0x99000000), blurRadius: 10),
                        ],
                      ),
                    ),
                    TextSpan(
                      text: 'Bee',
                      style: TextStyle(
                        color: accent,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                        shadows: const <Shadow>[
                          Shadow(color: Color(0x99000000), blurRadius: 10),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              IconButton(
                icon: ReiconIcon(
                  Reicon.outline.bell,
                  size: 24,
                  color: Colors.white,
                ),
                tooltip: 'Notifications',
                onPressed: () {
                  // 0.2.9: an empty state is not a warning.
                  TopNotification.show(
                    context,
                    'No notifications yet',
                    neutral: true,
                  );
                },
              ),
              // 0.2.39: the schedule lives one tap from here.
              IconButton(
                icon: const Icon(
                  Icons.calendar_month_rounded,
                  size: 23,
                  color: Colors.white,
                ),
                tooltip: 'Schedule',
                onPressed: _openSchedule,
              ),
              // 0.2.13: the magnifier opens the small search pop-up, and
              // turns into an X while that card is open — tap the X to
              // leave the search area, like the site.
              IconButton(
                icon: Icon(
                  _searchOpen ? Icons.close_rounded : Icons.search_rounded,
                  size: 24,
                  color: Colors.white,
                ),
                tooltip: _searchOpen ? 'Close search' : 'Search',
                onPressed: _searchOpen ? _closeSearch : _openSearch,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 0.2.13: the search pop-up, drawn inside Home rather than as a
  /// full-screen page — a small card near the top over a blurred page.
  /// The top bar keeps working, so its magnifier can show the X.
  void _openSearch() {
    setState(() => _searchOpen = true);
  }

  void _closeSearch() {
    if (!_searchOpen) return;
    setState(() => _searchOpen = false);
    FocusManager.instance.primaryFocus?.unfocus();
  }

  /// One Home row: title + arrow, then the horizontal artwork.
  Widget _section({
    required String title,
    required List<Anime> items,
    required Color primaryText,
    VoidCallback? onMore,
  }) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _sectionHeader(title, primaryText: primaryText, onMore: onMore),
        const SizedBox(height: 12),
        SizedBox(
          height: 236,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (BuildContext context, int index) {
              final Anime anime = items[index];
              return SizedBox(
                width: 118,
                child: _PosterCard(
                  anime: anime,
                  onTap: () => widget.onOpenAnime(anime),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 26),
      ],
    );
  }

  /// Row title, with the thin arrow animetsu puts beside it.
  Widget _sectionHeader(
    String title, {
    required Color primaryText,
    VoidCallback? onMore,
    Widget? trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      child: Row(
        children: <Widget>[
          Text(
            title,
            style: TextStyle(
              color: primaryText,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
            ),
          ),
          const Spacer(),
          ?trailing,
          if (onMore != null)
            IconButton(
              onPressed: onMore,
              tooltip: 'See all $title',
              icon: Icon(
                Icons.arrow_forward_rounded,
                size: 20,
                color: primaryText,
              ),
            ),
        ],
      ),
    );
  }

  /// The arrow on a row: the same order, as a full grid.
  void _openCategory(String title, Future<List<Anime>> Function() load) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => CategoryScreen(
          title: title,
          load: load,
          onOpenAnime: widget.onOpenAnime,
        ),
      ),
    );
  }

  /// The round "+" on the hero: put the title on Plan to Watch.
  Future<void> _addToList(Anime anime) async {
    await widget.store.setListStatus(anime, 'plan');
    if (!mounted) return;
    TopNotification.show(context, 'Added to Plan to Watch', success: true);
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

    final List<Anime> hero = _heroItems;
    final double heroHeight = (MediaQuery.sizeOf(context).height * 0.58)
        .clamp(340.0, 540.0);

    // 0.2.69: animetsu's page — a full-bleed hero carousel under the
    // wordmark, then rows of artwork. The tab bar and the poster grid
    // are gone: "Newest / Popular / Trending / Top rated" are real rows
    // now, in the order AniList itself ranks them.
    return Stack(
      children: <Widget>[
        ListView(
          padding: const EdgeInsets.only(bottom: 120),
          children: <Widget>[
            // Hero carousel — edge to edge, behind the wordmark.
            SizedBox(
              height: heroHeight,
              child: PageView.builder(
                controller: _pageController,
                itemCount: hero.length,
                onPageChanged: (int i) => setState(() => _page = i),
                itemBuilder: (BuildContext context, int index) {
                  final Anime anime = hero[index];
                  return _HeroPage(
                    anime: anime,
                    accent: accent,
                    onDetails: () => widget.onOpenAnime(anime),
                    onWatchNow: () => widget.onWatchNow(anime),
                    onAdd: () => _addToList(anime),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
            _HeroDots(
              count: hero.length,
              index: _page,
              isDark: isDark,
            ),
            const SizedBox(height: 22),
              // Continue Watching — driven by REAL persisted progress
              // (0.2.3): the mock catalogue's currentEpisode/minutesLeft
              // no longer feed this row. Hidden when nothing was
              // watched yet. Tapping a card resumes that episode at
              // the saved position.
              ListenableBuilder(
                listenable: widget.store,
                builder: (BuildContext context, Widget? _) {
                  final List<WatchEntry> history = widget.store.watchHistory;
                  if (history.isEmpty) return const SizedBox.shrink();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: <Widget>[
                            Text(
                              'Continue Watching',
                              style: TextStyle(
                                color: primaryText,
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                              ),
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: _confirmClearWatchHistory,
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
                                color: Colors.redAccent,
                              ),
                              label: const Text(
                                'Clear All',
                                style: TextStyle(
                                  color: Colors.redAccent,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 158,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: history.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 12),
                          itemBuilder: (BuildContext context, int index) {
                            final WatchEntry entry = history[index];
                            return _ContinueWatchingCard(
                              entry: entry,
                              accent: accent,
                              onTap: () => widget.onWatchNow(entry.toAnime()),
                              onLongPress: () => _showListSheet(entry),
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
              // 0.2.69: the four rows, each in AniList's own order.
              _section(
                title: 'Trending Now',
                items: _rowTrending,
                primaryText: primaryText,
                onMore: () => _openCategory(
                  'Trending Now',
                  () => Future<List<Anime>>.value(_rowTrending),
                ),
              ),
              _section(
                title: 'Popular This Season',
                items: _rowPopular,
                primaryText: primaryText,
                onMore: () => _openCategory(
                  'Popular This Season',
                  () => Future<List<Anime>>.value(_rowPopular),
                ),
              ),
              _section(
                title: 'Top Rated',
                items: _rowTopRated,
                primaryText: primaryText,
                onMore: () => _openCategory(
                  'Top Rated',
                  () => Future<List<Anime>>.value(_rowTopRated),
                ),
              ),

              // FOR YOU (0.2.39): recommendations from what this viewer
              // watches, finishes and likes — and never anything that
              // resembles a dislike.
              if (_forYou.isNotEmpty) ...<Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: <Widget>[
                      Text(
                        'For You',
                        style: TextStyle(
                          color: primaryText,
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 212,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _forYou.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (BuildContext context, int index) {
                      final Anime anime = _forYou[index];
                      return SizedBox(
                        width: 120,
                        child: _PosterCard(
                          anime: anime,
                          onTap: () => widget.onOpenAnime(anime),
                        ),
                      );
                    },
                  ),
                ),
              ],
              // AIRING SOON (0.2.10): upcoming episodes for followed
              // titles, soonest first, with a live countdown. Same
              // header style as MOVIES; the bell asks the iOS
              // notification permission / schedules the alerts.
              // Hidden when there is nothing airing. Sits above
              // MOVIES, below the poster grid.
              if (_airing.isNotEmpty) ...<Widget>[
                const SizedBox(height: 28),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: <Widget>[
                      Text(
                        'Airing Soon',
                        style: TextStyle(
                          color: primaryText,
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: ReiconIcon(
                          Reicon.outline.bell,
                          size: 20,
                          color: secondaryText,
                        ),
                        tooltip: 'Airing alerts',
                        onPressed: _onAiringBell,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 212,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: _airing.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 12),
                    itemBuilder: (BuildContext context, int index) {
                      final AiringEntry entry = _airing[index];
                      return SizedBox(
                        width: 120,
                        child: _AiringCard(
                          entry: entry,
                          // 0.2.13: the airing info travels WITH the
                          // Anime into Detail — before, episodeCount
                          // was AniList `episodes` (null while a
                          // series airs → 0) and the next EP + air
                          // date were dropped, so Detail showed the
                          // generic "No episodes available yet" with
                          // no upcoming episode and no synopsis.
                          // Aired count = next episode - 1 (EP 9
                          // airs next → 8 aired; EP 1 next → 0).
                          onTap: () => widget.onOpenAnime(
                            Anime(
                              id: 'anilist-${entry.anilistId}',
                              anilistId: entry.anilistId,
                              title: entry.title,
                              rating: 0,
                              year: 0,
                              episodeCount: entry.airedCount,
                              genres: const <String>[],
                              synopsis: '',
                              gradient: const <Color>[
                                Color(0xFF3B2A6B),
                                Color(0xFF120E24),
                              ],
                              posterUrl: entry.posterUrl,
                              nextEpisode: entry.episode,
                              nextEpisodeIn:
                                  formatAiringCountdown(entry.airingAt),
                              nextEpisodeAt:
                                  formatAiringDate(entry.airingAt),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
              // MOVIES (0.2.9): fixed last section on Home, below the
              // grid — it ignores the genre chips and the tab bar.
              // Horizontal poster row, same PosterCard style as the
              // grid; a tap opens the normal Detail screen and the
              // movie plays as a single episode.
              const SizedBox(height: 28),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: <Widget>[
                    Text(
                      'Trending Movies',
                      style: TextStyle(
                        color: primaryText,
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 212,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: _movies.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (BuildContext context, int index) {
                    final Anime movie = _movies[index];
                    return SizedBox(
                      width: 120,
                      child: _PosterCard(
                        anime: movie,
                        onTap: () => widget.onOpenAnime(movie),
                      ),
                    );
                  },
                ),
              ),
              // TOP UPCOMING (0.2.6): the site's last poster row —
              // titles that have not aired yet, most anticipated first.
              _section(
                title: 'Top Upcoming',
                items: _rowUpcoming,
                primaryText: primaryText,
                onMore: () => _openCategory(
                  'Top Upcoming',
                  () => Future<List<Anime>>.value(_rowUpcoming),
                ),
              ),
              // RECENT RELEASES (0.2.39): today's episodes only, as an
              // inline auto-playing feed — scroll to a card and it
              // starts by itself (muted, subbed, never fullscreen).
              RecentReleasesSection(
                store: widget.store,
                anilist: widget.anilist,
                services: widget.services,
                onOpenAnime: widget.onOpenAnime,
              ),
            ],
          ),
        // 0.2.13: the search card, its blurred backdrop, and the top bar
        // last so its X stays tappable while the card is open.
        if (_searchOpen) ...<Widget>[
          Positioned.fill(child: SearchBackdrop(onTap: _closeSearch)),
          Positioned(
            top: MediaQuery.paddingOf(context).top + 52,
            left: 10,
            right: 10,
            child: SearchPanel(
              animetsu: _animetsu,
              anilistSearch: (String query) =>
                  widget.anilist.searchAnime(query),
              onOpenAnime: (Anime anime) {
                _closeSearch();
                widget.onOpenAnime(anime);
              },
              // The small bar under the field: leave search and land on
              // Browse, like animetsu.
              onOpenBrowse: () {
                _closeSearch();
                AppChrome.instance.setTab(1);
              },
            ),
          ),
        ],
        // Wordmark and its two icons, over the hero (animetsu).
        _topBar(accent),
      ],
    );
  }
}

class _HeroPage extends StatelessWidget {
  const _HeroPage({
    required this.anime,
    required this.accent,
    required this.onDetails,
    required this.onWatchNow,
    required this.onAdd,
  });

  final Anime anime;
  final Color accent;
  final VoidCallback onDetails;
  final VoidCallback onWatchNow;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final Color bg = Theme.of(context).scaffoldBackgroundColor;
    final String art = (anime.bannerUrl ?? '').isNotEmpty
        ? anime.bannerUrl!
        : (anime.posterUrl ?? '');
    final bool airing = anime.status == 'RELEASING';
    final String year = anime.year > 0 ? '${anime.year}' : '';
    return GestureDetector(
      onTap: onDetails,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // Wide banner art; the poster is the fallback.
          ColoredBox(
            color: bg,
            child: art.isEmpty
                ? const SizedBox.shrink()
                : FastImage(
                    art,
                    fit: BoxFit.cover,
                    placeholder: const SizedBox.shrink(),
                  ),
          ),
          // Readability: dark at the top (the wordmark sits there), the
          // page colour at the bottom, so the artwork melts into the
          // first row instead of ending on a hard edge.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  Colors.black.withValues(alpha: 0.55),
                  Colors.black.withValues(alpha: 0.10),
                  Colors.black.withValues(alpha: 0.10),
                  bg.withValues(alpha: 0.92),
                  bg,
                ],
                stops: const <double>[0.0, 0.22, 0.42, 0.82, 1.0],
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 20,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  anime.title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 30,
                    height: 1.05,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.8,
                    shadows: <Shadow>[
                      Shadow(color: Color(0xCC000000), blurRadius: 16),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                // TV Show | AIRING | 2026 — the animetsu hero labels.
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    _HeroChip(_formatLabel(anime.format)),
                    if (airing) const _HeroChip('AIRING', highlight: true),
                    if (year.isNotEmpty) _HeroChip(year),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    ElevatedButton.icon(
                      onPressed: onWatchNow,
                      icon: const Icon(
                        Icons.play_arrow_rounded,
                        size: 22,
                        color: Colors.black,
                      ),
                      label: const Text(
                        'Watch Now',
                        style: TextStyle(
                          color: Colors.black,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                        elevation: 0,
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 26,
                          vertical: 14,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    // The round "+" — add it to the list (animetsu).
                    GestureDetector(
                      onTap: onAdd,
                      child: Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.black.withValues(alpha: 0.45),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.85),
                          ),
                        ),
                        child: const Icon(
                          Icons.add_rounded,
                          color: Colors.white,
                          size: 26,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 'TV' → 'TV Show' (what animetsu labels it), and so on.
  static String _formatLabel(String? raw) {
    switch (raw) {
      case 'TV':
        return 'TV Show';
      case 'TV_SHORT':
        return 'TV Short';
      case 'MOVIE':
        return 'Movie';
      case 'ONA':
        return 'ONA';
      case 'OVA':
        return 'OVA';
      case 'SPECIAL':
        return 'Special';
      case 'MUSIC':
        return 'Music';
      default:
        return 'Anime';
    }
  }
}

/// One small label on the hero: "TV Show", "AIRING", "2026".
class _HeroChip extends StatelessWidget {
  const _HeroChip(this.text, {this.highlight = false});

  final String text;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final Color color = highlight ? const Color(0xFF34C759) : Colors.white;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: highlight
              ? const Color(0xFF34C759).withValues(alpha: 0.55)
              : Colors.white.withValues(alpha: 0.22),
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// The page dots under the hero: a short bar for the page you are on.
class _HeroDots extends StatelessWidget {
  const _HeroDots({
    required this.count,
    required this.index,
    required this.isDark,
  });

  final int count;
  final int index;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        for (int i = 0; i < count; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            width: i == index ? 18 : 5,
            height: 4,
            margin: const EdgeInsets.symmetric(horizontal: 2.5),
            decoration: BoxDecoration(
              color: i == index
                  ? (isDark ? Colors.white : Colors.black87)
                  : (isDark ? const Color(0xFF45454F) : const Color(0xFFC9C9D2)),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
      ],
    );
  }
}

/// Continue Watching card (0.2.3, Zeus Home reference): wide
/// LANDSCAPE card over the poster — position/total badge top-right,
/// accent circular play button bottom-left, title + "Resume · X left"
/// next to it, accent progress bar along the bottom edge. The
/// reference's gold is Zeus's accent; here the button/bar use
/// AniBee's Settings accent.
class _ContinueWatchingCard extends StatelessWidget {
  const _ContinueWatchingCard({
    required this.entry,
    required this.accent,
    required this.onTap,
    required this.onLongPress,
  });

  final WatchEntry entry;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  String _clock(int seconds) {
    final int h = seconds ~/ 3600;
    final int m = (seconds % 3600) ~/ 60;
    final int s = seconds % 60;
    final String mm = m.toString().padLeft(2, '0');
    final String ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  String _total(int seconds) {
    final int h = seconds ~/ 3600;
    final int m = (seconds % 3600) ~/ 60;
    if (h > 0) return '${h}h ${m}m';
    if (m > 0) return '${m}m';
    return '${seconds}s';
  }


  @override
  Widget build(BuildContext context) {
    final Anime anime = entry.toAnime();
    final int posSeconds = entry.positionSeconds.round();
    final int durSeconds = entry.durationSeconds.round();
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: SizedBox(
        width: 280,
        height: 158,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              PosterArt(anime: anime, borderRadius: 0, showTitle: false),
              Container(color: Colors.black.withValues(alpha: 0.28)),
              // Position / total badge, top-right.
              Positioned(
                top: 8,
                right: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_clock(posSeconds)} / ${_total(durSeconds)}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              // Play button + title + resume, bottom-left.
              Positioned(
                left: 12,
                right: 12,
                bottom: 14,
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            entry.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // Progress bar along the bottom edge.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  value: entry.progress.clamp(0, 1),
                  backgroundColor: Colors.white24,
                  valueColor: AlwaysStoppedAnimation<Color>(accent),
                  minHeight: 3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The artwork card every Home row uses (0.2.69): poster, then the
/// small grey line ("TV  •  2024") over two lines of title — the
/// animetsu card. No score badge.
class _PosterCard extends StatelessWidget {
  const _PosterCard({required this.anime, required this.onTap});

  final Anime anime;
  final VoidCallback onTap;

  /// Type and year, the line animetsu puts above a title.
  String get _meta {
    final String kind = switch (anime.format) {
      'MOVIE' => 'Movie',
      'ONA' => 'ONA',
      'OVA' => 'OVA',
      'SPECIAL' => 'Special',
      'TV_SHORT' => 'TV Short',
      'MUSIC' => 'Music',
      _ => 'TV',
    };
    if (anime.year <= 0) return kind;
    return '$kind  •  ${anime.year}';
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusTile),
              child: PosterArt(
                anime: anime,
                borderRadius: 0,
                showTitle: false,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark
                  ? AppTheme.textSecondaryDark
                  : AppTheme.textSecondaryLight,
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            anime.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark
                  ? AppTheme.textPrimaryDark
                  : AppTheme.textPrimaryLight,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// AIRING SOON card (0.2.10): same PosterCard shape as the MOVIES
/// row — poster + title — with an accent "EP n · in 2d 4h" countdown
/// line instead of a score. Tap opens the normal Detail screen.
class _AiringCard extends StatelessWidget {
  const _AiringCard({required this.entry, required this.onTap});

  final AiringEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color accent = Theme.of(context).colorScheme.primary;
    final Anime anime = Anime(
      id: 'anilist-${entry.anilistId}',
      anilistId: entry.anilistId,
      title: entry.title,
      rating: 0,
      year: 0,
      episodeCount: entry.episodeCount,
      genres: const <String>[],
      synopsis: '',
      gradient: const <Color>[Color(0xFF3B2A6B), Color(0xFF120E24)],
      posterUrl: entry.posterUrl,
    );
    return GestureDetector(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusTile),
              child: PosterArt(anime: anime, borderRadius: 0, showTitle: false),
            ),
          ),
          const SizedBox(height: 8),
          // The same shape as every other card (meta line over the
          // title), with the live countdown as the meta line.
          Text(
            'EP ${entry.episode} · ${formatAiringCountdown(entry.airingAt)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: accent,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            entry.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isDark
                  ? AppTheme.textPrimaryDark
                  : AppTheme.textPrimaryLight,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}
