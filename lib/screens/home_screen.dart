import 'dart:async';
import 'dart:ui' show ImageFilter;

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
import '../services/image_cache.dart';
import '../services/viewer_store.dart';
import '../settings_store.dart';
import '../theme.dart';
import 'category_screen.dart';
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
/// "see all" arrow -> For You -> Airing Soon -> Movies -> random
/// previews. Offline every row falls back to the snapshot kept inside
/// the app, so Home paints at once.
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

  /// 0.2.72: YouTube-style chrome. The scroll direction goes to
  /// [AppChrome.scrollHidden], which slides the wordmark bar and the
  /// navigation bar away on the way down and back on the way up.
  final ScrollController _scroll = ScrollController();
  double _lastScroll = 0;

  /// 0.2.72: the first random batch for the feed at the bottom of Home
  /// starts on the first frame. It used to start when that section was
  /// BUILT — that is, when the user reached the bottom — so the cards
  /// were always one wait behind.
  Future<List<Anime>>? _randomPrefetch;

  /// 0.2.19: the hero index lives in a notifier, so a swipe or the auto
  /// advance repaints the two dots only — not the whole Home page with
  /// every row and every poster (that rebuild was a large part of the
  /// "it is slow" report).
  final ValueNotifier<int> _page = ValueNotifier<int>(0);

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

  /// MOVIES row (0.2.9, last section on Home): animetsu's own `movies`
  /// row. 0.2.19: it starts EMPTY. The bundled catalogue is no longer
  /// painted first (that was the "old anime, then the real ones"
  /// report) — the row appears with the feed.
  List<Anime> _movies = const <Anime>[];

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

  /// Ticks the countdown text once a minute while airings show.
  Timer? _countdownTimer;

  /// 0.2.19: the retry after a feed that did not arrive. Kept so it can
  /// be cancelled with the screen (a pending timer outliving the page
  /// is a leak, and it breaks widget tests).
  Timer? _retryTimer;

  /// 0.2.24: a real animetsu answer has painted Home, so the AniList
  /// fallback in [_loadFallbackFeed] stays out of the way.
  bool _liveFeed = false;

  /// 0.2.24: the fallback has already filled the page once — no second
  /// set of five AniList questions while this visit lasts.
  bool _fallbackRan = false;

  /// 0.2.24: BOTH sources failed. The hero says so and offers a retry,
  /// instead of spinning for ever.
  bool _feedFailed = false;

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
    unawaited(_loadAiring());
    _scroll.addListener(_onScroll);
    _randomPrefetch = widget.anilist
        .fetchRandomBatch(limit: 30)
        .catchError((Object _) => <Anime>[]);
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
      final int next = (_page.value + 1) % count;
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
    _retryTimer?.cancel();
    widget.store.removeListener(_onStoreChanged);
    _pageController.dispose();
    _page.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    if (widget.store.anilistConnected != _wasConnected) {
      _wasConnected = widget.store.anilistConnected;
      unawaited(_loadAiring());
    }
  }

  /// 0.2.72 — the YouTube rule for the two bars.
  ///
  /// Scroll DOWN and both the wordmark bar and the navigation bar leave
  /// the screen, so the rows own the whole display. Scroll UP even a
  /// little and both come back. At the very top they are always on
  /// screen. A small dead zone (6 px) stops a jittery finger from
  /// flickering them.
  void _onScroll() {
    if (!_scroll.hasClients) return;
    final double at = _scroll.offset;
    final double delta = at - _lastScroll;
    _lastScroll = at;
    if (at <= 12) {
      _setChromeHidden(false);
    } else if (delta > 6 && at > 70) {
      _setChromeHidden(true);
    } else if (delta < -6) {
      _setChromeHidden(false);
    }
  }

  void _setChromeHidden(bool hidden) {
    // The search card needs its magnifier, so it keeps the bar.
    if (hidden && _searchOpen) return;
    final AppChrome chrome = AppChrome.instance;
    if (chrome.scrollHidden.value == hidden) return;
    chrome.scrollHidden.value = hidden;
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

  /// 0.2.19: the four rows are the feed's own lists, nothing else.
  /// While the feed is still loading a row is EMPTY and its section is
  /// hidden — the bundled catalogue is never painted on Home, because
  /// those are the "original anime" the user saw for a second before
  /// the real ones replaced them.
  List<Anime> get _rowTrending => _home?.trending ?? const <Anime>[];

  /// 0.2.11: "Popular This Season" — animetsu's `seasonal` row, which
  /// is the site's own pick of the shows airing now.
  List<Anime> get _rowPopular => _home?.seasonal ?? const <Anime>[];

  List<Anime> get _rowTopRated {
    final List<Anime>? live = _home?.top;
    if (live != null && live.isNotEmpty) return live;
    return const <Anime>[];
  }

  /// 0.2.11: "Top Upcoming" — animetsu's `upcoming` row: titles that
  /// have not started yet, most anticipated first.
  List<Anime> get _rowUpcoming => _home?.upcoming ?? const <Anime>[];

  /// The hero shows the first six trending titles, in animetsu's own
  /// order.
  ///
  /// 0.2.14: the hero used to prefer titles with wide banner art. That
  /// was the whole bug — the site's hero paints the PORTRAIT key visual
  /// (the cover), while AniList's banner is a 1900x400 strip. Cropping
  /// that strip into a tall hero kept about a fifth of its width, so the
  /// art looked zoomed in and was upscaled several times ("low quality").
  /// The hero now uses the cover, exactly like the site.
  List<Anime> get _heroItems => _rowTrending.take(6).toList();

  /// 0.2.11: ONE request paints every Home row.
  ///
  /// The rows used to be four separate AniList queries plus a fifth for
  /// the movies — five round trips on every cold home, and an old one
  /// could keep stale titles on screen. animetsu's feed answers with
  /// every row at once, in the site's own order, and the service keeps
  /// it (10 minutes in memory, then on disk), so coming back to Home
  /// costs no network at all.
  /// 0.2.19: TWO steps, so the first frame is already the real feed.
  ///
  /// 1. The feed the last session saved on disk paints at once — no
  ///    network, no bundled catalogue, no "old anime for a second".
  /// 2. The fresh answer (memory / disk inside its 10 minutes / the
  ///    wire) replaces it when it lands.
  ///
  /// A failed first answer used to leave Home on the bundled list until
  /// the app was killed and reopened — that is why a restart "fixed"
  /// it. Now it retries by itself.
  /// 0.2.24: a thrown request must never end the load in silence —
  /// Home used to stay on the spinner for ever when that happened.
  Future<AnimetsuHome?> _cachedHomeSafe() async {
    try {
      return await _animetsu.cachedHome();
    } catch (_) {
      return null;
    }
  }

  Future<AnimetsuHome?> _homeSafe() async {
    try {
      return await _animetsu.home();
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadHome({int attempt = 0}) async {
    if (_home == null) {
      final AnimetsuHome? saved = await _cachedHomeSafe();
      if (!mounted) return;
      if (saved != null) {
        _liveFeed = true;
        setState(() {
          _home = saved;
          if (saved.movies.isNotEmpty) _movies = saved.movies;
        });
      }
    }
    final AnimetsuHome? home = await _homeSafe();
    if (!mounted) return;
    if (home == null) {
      // 0.2.24: the catalogue host did not answer. Fill the page from
      // AniList RIGHT NOW (the same source the Schedule and the airing
      // row use), and keep retrying animetsu behind it.
      unawaited(_loadFallbackFeed());
      if (attempt < 2) {
        _retryTimer?.cancel();
        _retryTimer = Timer(const Duration(seconds: 4), () {
          if (mounted) unawaited(_loadHome(attempt: attempt + 1));
        });
      }
      return;
    }
    _retryTimer?.cancel();
    _liveFeed = true;
    setState(() {
      _home = home;
      _feedFailed = false;
      if (home.movies.isNotEmpty) _movies = home.movies;
    });
    // 0.2.21: the titles usually tapped have their page data fetched
    // now, so the page is ready when the tap lands.
    // 0.2.25: the whole hero (six titles) and the first posters of the
    // rows beside it, not two. The user's comparison was YouTube, which
    // loads the page BEFORE the finger lifts: by the time a tap comes,
    // these answers are in memory and on disk, so the anime page paints
    // whole instead of filling in block by block.
    _prefetchForTaps();
    // The hero starts on the first title again, dots and carousel in
    // step (the dots used to say 1 while the art showed another page).
    if (_page.value != 0) {
      _page.value = 0;
      if (_pageController.hasClients) _pageController.jumpToPage(0);
    }
  }

  /// 0.2.24 — Home when animetsu's own API cannot be reached.
  ///
  /// WHY: every Home row (hero, Trending, Popular This Season, Top
  /// Rated, Top Upcoming, Movies) came from ONE host,
  /// `api.animetsu.site`. When that host answers nothing — down, rate
  /// limited, or blocked on the user's network — the whole page stayed
  /// empty except "Airing Soon", which is AniList. Home now asks
  /// AniList for the same six rows in the same order, so the page still
  /// fills. A real animetsu answer replaces this the moment it lands.
  Future<void> _loadFallbackFeed() async {
    if (_fallbackRan) return;
    _fallbackRan = true;
    final DateTime now = DateTime.now();
    final String season = switch (now.month) {
      1 || 2 || 3 => 'WINTER',
      4 || 5 || 6 => 'SPRING',
      7 || 8 || 9 => 'SUMMER',
      _ => 'FALL',
    };
    final List<List<Anime>> rows;
    try {
      rows = await Future.wait(<Future<List<Anime>>>[
        widget.anilist.fetchRanked(sort: 'TRENDING_DESC', limit: 20),
        widget.anilist.fetchRanked(
          sort: 'POPULARITY_DESC',
          season: season,
          seasonYear: now.year,
          limit: 20,
        ),
        widget.anilist.fetchRanked(sort: 'SCORE_DESC', limit: 20),
        widget.anilist.fetchRanked(
          sort: 'POPULARITY_DESC',
          status: 'NOT_YET_RELEASED',
          limit: 20,
        ),
        widget.anilist.fetchMovies(),
      ]);
    } catch (_) {
      if (mounted && !_liveFeed) setState(() => _feedFailed = true);
      return;
    }
    if (!mounted) return;
    final AnimetsuHome fallback = AnimetsuHome(
      trending: rows[0],
      seasonal: rows[1],
      top: rows[2],
      upcoming: rows[3],
      movies: rows[4],
    );
    if (fallback.isEmpty) {
      if (!_liveFeed) setState(() => _feedFailed = true);
      return;
    }
    // A real feed that arrived while AniList was answering wins.
    if (_liveFeed) return;
    setState(() {
      _home = fallback;
      _feedFailed = false;
      if (rows[4].isNotEmpty) _movies = rows[4];
    });
  }

  /// The "Try again" button on the hero: ask both sources once more.
  void _retryFeed() {
    setState(() {
      _feedFailed = false;
      _fallbackRan = false;
    });
    unawaited(_loadHome());
    unawaited(_loadFallbackFeed());
  }

  /// 0.2.25 — load what a tap is likely to open, while the user reads
  /// Home.
  ///
  /// 0.2.72: this no longer asks AniList for anything. It used to ask
  /// for TWELVE detail pages at once (six hero titles, two per row),
  /// and AniList allows 30 requests a minute: those twelve spent the
  /// entire allowance before the user had tapped once, so the page they
  /// then opened queued behind a rate limit — the "it takes ages, then
  /// it is there when I come back" report. Only the pictures are
  /// warmed now: that is a CDN, not AniList.
  void _prefetchForTaps() {
    final List<Anime> hero = _heroItems;
    // Posters of the hero and of the first rows, on disk before they
    // are scrolled to (a picture that is already stored paints at once).
    final List<String> urls = <String>[
      for (final Anime anime in hero)
        if ((anime.posterUrl ?? '').isNotEmpty) anime.posterUrl!,
      for (final Anime anime in _rowTrending.take(10))
        if ((anime.posterUrl ?? '').isNotEmpty) anime.posterUrl!,
    ];
    for (final String url in urls) {
      unawaited(ImageDiskCache.instance.resolve(url));
    }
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

  /// The wordmark and its two icons, over the hero.
  ///
  /// 0.2.19: it draws its own page-coloured band, so the rows slide
  /// underneath it instead of the logo floating over the posters.
  /// 0.2.72: it slides up out of the way when the page scrolls down and
  /// comes back on the smallest scroll up (YouTube's top bar).
  Widget _topBar(Color accent) {
    final Color bg = Theme.of(context).scaffoldBackgroundColor;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: ValueListenableBuilder<bool>(
        valueListenable: AppChrome.instance.scrollHidden,
        builder: (BuildContext context, bool hidden, Widget? _) {
          return IgnorePointer(
            ignoring: hidden,
            child: AnimatedSlide(
              offset: hidden ? const Offset(0, -1.2) : Offset.zero,
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: hidden ? 0 : 1,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                child: ColoredBox(
                  color: bg,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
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
                                      Shadow(
                                        color: Color(0x99000000),
                                        blurRadius: 10,
                                      ),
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
                                      Shadow(
                                        color: Color(0x99000000),
                                        blurRadius: 10,
                                      ),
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
                          // 0.2.14: the schedule moved to the bottom
                          // navigation bar (animetsu's own placement) — no
                          // calendar in this bar.
                          // 0.2.13: the magnifier opens the small search
                          // pop-up, and turns into an X while that card is
                          // open.
                          IconButton(
                            icon: Icon(
                              _searchOpen
                                  ? Icons.close_rounded
                                  : Icons.search_rounded,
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
                ),
              ),
            ),
          );
        },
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
    // 0.2.73: as tall as the whole cover needs, so the poster is BIG.
    //
    // 0.2.72 kept the cover whole but squeezed it into a short hero, so
    // the art ended up small in the middle of a black band. The height
    // is now worked out from the width the poster should take (about
    // 80% of the screen), plus the bar and the title block. On a short
    // phone it stops at 86% of the screen so the next row still peeks
    // out at the bottom.
    final Size screen = MediaQuery.sizeOf(context);
    final double barInset = MediaQuery.paddingOf(context).top + 58;
    const double posterAspect = _HeroPage.posterAspect;
    const double titleBlockHeight = 172;
    final double wantPosterHeight =
        (screen.width * 0.80).clamp(240.0, 520.0) / posterAspect;
    final double heroHeight = (barInset + wantPosterHeight + titleBlockHeight)
        .clamp(420.0, (screen.height * 0.86).clamp(420.0, 1200.0));

    // 0.2.69: animetsu's page — a full-bleed hero carousel under the
    // wordmark, then rows of artwork. The tab bar and the poster grid
    // are gone: "Newest / Popular / Trending / Top rated" are real rows
    // now, in the order AniList itself ranks them.
    return Stack(
      children: <Widget>[
        ListView(
          controller: _scroll,
          padding: const EdgeInsets.only(bottom: 120),
          children: <Widget>[
            // Hero carousel — edge to edge, below the locked wordmark.
            SizedBox(
              height: heroHeight,
              child: hero.isEmpty
                  // 0.2.19: the feed has not answered yet. A calm
                  // placeholder instead of the bundled catalogue, so
                  // nothing wrong is ever painted first.
                  // 0.2.24: when neither source answers, it says so and
                  // offers a retry instead of spinning for ever.
                  ? _HeroPlaceholder(failed: _feedFailed, onRetry: _retryFeed)
                  : PageView.builder(
                      controller: _pageController,
                      itemCount: hero.length,
                      onPageChanged: (int i) => _page.value = i,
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
            ValueListenableBuilder<int>(
              valueListenable: _page,
              builder: (BuildContext context, int page, Widget? _) =>
                  _HeroDots(count: hero.length, index: page, isDark: isDark),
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
                            nextEpisodeIn: formatAiringCountdown(
                              entry.airingAt,
                            ),
                            nextEpisodeAt: formatAiringDate(entry.airingAt),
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
            // movie plays as a single episode. 0.2.19: hidden until
            // the feed has its own movies row.
            if (_movies.isNotEmpty) ...<Widget>[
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
            ],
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
            // RANDOM ANIME (0.2.71): random titles of any format, as
            // an inline auto-playing feed — scroll to a card and it
            // starts by itself (muted, subbed, never fullscreen).
            // Different every time AniBee opens.
            RecentReleasesSection(
              prefetched: _randomPrefetch,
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
                AppChrome.instance.setTab(2);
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

/// 0.2.19: what Home's hero shows while the feed is on its way — the
/// page background with a quiet spinner, no invented titles.
class _HeroPlaceholder extends StatelessWidget {
  const _HeroPlaceholder({required this.failed, required this.onRetry});

  /// 0.2.24: both the catalogue host and AniList came back empty.
  final bool failed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (!failed) {
      return ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.cloud_off_rounded,
              size: 34,
              color: Colors.white38,
            ),
            const SizedBox(height: 12),
            const Text(
              "Couldn't load the home feed",
              style: TextStyle(
                color: Colors.white70,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Check your connection',
              style: TextStyle(color: Colors.white38, fontSize: 13),
            ),
            const SizedBox(height: 14),
            OutlinedButton(
              onPressed: onRetry,
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white24),
                shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 10,
                ),
              ),
              child: const Text(
                'Try again',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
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

  /// Height of the wordmark bar (SafeArea + its row), so the artwork can
  /// start UNDER it instead of behind it.
  static const double _barHeight = 58;

  /// Width ÷ height of the artwork box. AniList covers are 460 × 650
  /// (0.708), so a box at this ratio makes the whole poster as large as
  /// the space allows, with no black band above or below it.
  static const double posterAspect = 0.70;

  @override
  Widget build(BuildContext context) {
    final Color bg = Theme.of(context).scaffoldBackgroundColor;
    // 0.2.72: the cover is shown WHOLE.
    //
    // It used to be cropped to the hero box (BoxFit.cover), which cut
    // the top and the bottom off the key visual — and the top is where
    // a poster keeps its title logo, right behind the black wordmark
    // bar. A blurred copy of the same art now fills the box and the
    // cover itself sits inside it, never cropped, below the bar.
    final String art = (anime.posterUrl ?? '').isNotEmpty
        ? anime.posterUrl!
        : (anime.bannerUrl ?? '');
    final bool airing = anime.status == 'RELEASING';
    final String year = anime.year > 0 ? '${anime.year}' : '';
    final double topInset = MediaQuery.paddingOf(context).top + _barHeight;
    return GestureDetector(
      onTap: onDetails,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          ColoredBox(color: bg),
          if (art.isNotEmpty)
            ClipRect(
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                child: FastImage(
                  art,
                  fit: BoxFit.cover,
                  cacheWidth: 500,
                  placeholder: const SizedBox.shrink(),
                ),
              ),
            ),
          // Readability: the wash is dimmed at the top (under the
          // wordmark) and melts into the page colour at the bottom, so
          // the artwork ends on a soft edge over the first row.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  Colors.black.withValues(alpha: 0.55),
                  Colors.black.withValues(alpha: 0.20),
                  Colors.black.withValues(alpha: 0.45),
                  bg.withValues(alpha: 0.94),
                  bg,
                ],
                stops: const <double>[0.0, 0.25, 0.62, 0.88, 1.0],
              ),
            ),
          ),
          Column(
            children: <Widget>[
              SizedBox(height: topInset),
              // The whole cover, no crop, as big as the hero allows.
              //
              // The box keeps the poster's own shape, so a phone and an
              // iPad both show all of it and fill the width instead of
              // floating small in the middle.
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: posterAspect,
                      child: art.isEmpty
                          ? const SizedBox.shrink()
                          : FastImage(
                              art,
                              fit: BoxFit.contain,
                              cacheWidth: 1400,
                              placeholder: const SizedBox.shrink(),
                            ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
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
                        fontSize: 27,
                        height: 1.05,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.8,
                        shadows: <Shadow>[
                          Shadow(color: Color(0xCC000000), blurRadius: 16),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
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
                    const SizedBox(height: 16),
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
                              vertical: 12,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        // The round "+" — add it to the list (animetsu).
                        GestureDetector(
                          onTap: onAdd,
                          child: Container(
                            width: 48,
                            height: 48,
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
                  : (isDark
                        ? const Color(0xFF45454F)
                        : const Color(0xFFC9C9D2)),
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
              child: PosterArt(anime: anime, borderRadius: 0, showTitle: false),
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
