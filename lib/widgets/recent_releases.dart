import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models.dart';
import '../player/mini_player.dart';
import '../player/trailer_player.dart';
import '../services/anilist_service.dart';
import '../services/app_services.dart';
import '../services/miruro_resolver.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/top_notification.dart';
import '../widgets/ui_kit.dart';

/// RANDOM ANIME (0.2.71) — the preview feed at the bottom of Home.
///
/// It used to list only the episodes that came out TODAY, so on a quiet
/// day it stopped after four cards and nothing more would load. It now
/// asks AniList for a random page of titles of any format — TV, movie,
/// OVA, ONA, special — so it is different every time the app opens, and
/// it keeps adding more as you scroll.
///
/// Each card is a video that starts by itself when you come to rest on
/// it (YouTube feed style):
///
/// * muted, subtitles picked by default;
/// * it never goes fullscreen, so you can just keep scrolling past;
/// * when the episode ends it STOPS — no next episode, no loop;
/// * once you are far enough in, the title appears in Continue
///   Watching on Home.
///
/// Only one card is ever loaded; scrolling to the next one releases
/// the previous player.
class RecentReleasesSection extends StatefulWidget {
  const RecentReleasesSection({
    super.key,
    required this.store,
    required this.anilist,
    required this.onOpenAnime,
    this.resolver,
    this.services,
    this.prefetched,
  });

  final SettingsStore store;
  final AniListService anilist;
  final void Function(Anime anime) onOpenAnime;

  /// 0.2.72: Home starts the first random batch on its first frame and
  /// hands the answer over here. The cards used to wait for this
  /// section to be BUILT — which happens only when the user has
  /// scrolled all the way down — so they were always late.
  final Future<List<Anime>>? prefetched;

  /// Injected in tests.
  final MiruroResolver? resolver;

  /// 0.2.41: the app's full resolver cascade (Miruro → AniKoto → ...).
  /// The feed used to ask Miruro alone, so a Miruro hiccup showed "No
  /// preview available" on every card even though another server had
  /// the episode.
  final AppServices? services;

  @override
  State<RecentReleasesSection> createState() => _RecentReleasesSectionState();
}

class _RecentReleasesSectionState extends State<RecentReleasesSection> {
  /// Cards arrive a handful at a time as you scroll, and a new random
  /// batch is fetched when you reach the end.
  static const int _pageSize = 6;
  static const int _batch = 30;
  static const int _maxItems = 150;
  static const double _playFraction = 0.6;
  static const double _stopFraction = 0.3;

  late final MiruroResolver _resolver = widget.resolver ?? MiruroResolver();
  final math.Random _rng = math.Random();

  List<_PreviewItem> _items = <_PreviewItem>[];
  final List<GlobalKey> _cardKeys = <GlobalKey>[];

  /// AniList ids already on screen — never shown twice in one visit.
  final Set<int> _seen = <int>{};

  /// How many of [_items] are actually built right now.
  int _shown = 0;
  bool _loading = true;
  bool _failed = false;
  bool _loadingMore = false;

  /// The last "more" fetch came back empty — no automatic retry, the
  /// button below the feed retries by hand.
  bool _noMore = false;

  Timer? _ticker;
  int? _candidate;
  int _candidateTicks = 0;

  /// Index of the card that owns the player right now.
  int? _active;
  TrailerPlayer? _player;
  Anime? _activeAnime;
  bool _resolving = false;
  String? _error;
  bool _muted = true;
  bool _finished = false;
  bool _recorded = false;
  double _duration = 0;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<bool>? _completedSub;

  @override
  void initState() {
    super.initState();
    _load();
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _failed = false;
        _noMore = false;
      });
    }
    final List<_PreviewItem> first = await _fetchBatch(first: true);
    if (!mounted) return;
    setState(() {
      _items = first;
      _shown = math.min(_pageSize, first.length);
      _failed = first.isEmpty;
      _cardKeys.clear();
      _syncKeys();
      _loading = false;
    });
  }

  /// The anime for one batch: the one Home already asked for on the
  /// first frame, or a fresh random one.
  Future<List<Anime>> _animeFor({required bool first}) async {
    final Future<List<Anime>>? ready = first ? widget.prefetched : null;
    if (ready != null) {
      try {
        final List<Anime> got = await ready;
        if (got.isNotEmpty) return got;
      } catch (_) {
        // Fall through to a fresh request.
      }
    }
    return widget.anilist.fetchRandomBatch(limit: _batch, exclude: _seen);
  }

  /// One random batch: any format, any popularity depth, shuffled.
  Future<List<_PreviewItem>> _fetchBatch({bool first = false}) async {
    final List<Anime> anime = await _animeFor(first: first);
    final List<_PreviewItem> out = <_PreviewItem>[];
    for (final Anime a in anime) {
      final int? id = a.anilistId;
      if (id == null || !_seen.add(id)) continue;
      if ((a.posterUrl ?? '').isEmpty) continue;
      out.add(_PreviewItem(anime: a, episode: 1));
    }
    out.shuffle(_rng);
    return out;
  }

  /// Add another random batch under the cards already shown.
  Future<void> _loadMore({bool force = false}) async {
    if (_loadingMore) return;
    if (_noMore && !force) return;
    if (_items.length >= _maxItems) return;
    setState(() {
      _loadingMore = true;
      _noMore = false;
    });
    final List<_PreviewItem> more = await _fetchBatch();
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      if (more.isEmpty) {
        _noMore = true;
      } else {
        _items = <_PreviewItem>[..._items, ...more];
        _shown = math.min(_items.length, _shown + _pageSize);
        _syncKeys();
      }
    });
  }

  /// One measuring key per card. Existing keys are kept, so a card that
  /// is already on screen keeps its state when a batch arrives.
  void _syncKeys() {
    while (_cardKeys.length < _items.length) {
      _cardKeys.add(GlobalKey());
    }
  }

  // ------------------------------------------------------- visibility

  double _visibleFraction(GlobalKey key) {
    final RenderBox? box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || box.size.height <= 0) return 0;
    final Offset origin = box.localToGlobal(Offset.zero);
    final double screenHeight = MediaQuery.of(context).size.height;
    final double top = origin.dy;
    final double bottom = origin.dy + box.size.height;
    final double visible = math.min(bottom, screenHeight) - math.max(top, 0.0);
    return (visible / box.size.height).clamp(0.0, 1.0);
  }

  void _tick() {
    if (!mounted || _items.isEmpty) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) {
      // Another screen is on top: nothing autoplays behind it.
      if (_active != null) _stop(keepCard: false);
      return;
    }
    if (!TickerMode.valuesOf(context).enabled) {
      if (_active != null) _stop(keepCard: false);
      return;
    }
    int? best;
    double bestFraction = 0;
    for (int i = 0; i < _cardKeys.length; i++) {
      final double f = _visibleFraction(_cardKeys[i]);
      if (f > bestFraction) {
        bestFraction = f;
        best = i;
      }
    }
    _maybeShowMore();
    if (best == null) return;
    if (bestFraction >= _playFraction) {
      if (_candidate == best) {
        _candidateTicks++;
      } else {
        _candidate = best;
        _candidateTicks = 1;
      }
      // "Stays on it" = two ticks (~1s) at 60% visible.
      if (_candidateTicks >= 2 && _active != best) {
        unawaited(_play(best));
      }
      return;
    }
    _candidate = null;
    _candidateTicks = 0;
    final int? active = _active;
    if (active != null && _visibleFraction(_cardKeys[active]) < _stopFraction) {
      _stop(keepCard: false);
    }
  }

  /// Reveal the next handful of cards the moment the last one built
  /// becomes visible, so scrolling keeps filling the feed in. When the
  /// last card of the whole list is on screen, a new random batch is
  /// fetched, so the feed never simply stops (0.2.71).
  void _maybeShowMore() {
    if (_items.isEmpty) return;
    final double screen = MediaQuery.of(context).size.height;
    if (_shown < _items.length) {
      final RenderBox? box =
          _cardKeys[_shown - 1].currentContext?.findRenderObject()
              as RenderBox?;
      if (box == null || !box.attached) return;
      if (box.localToGlobal(Offset.zero).dy > screen) return;
      setState(() => _shown = math.min(_shown + _pageSize, _items.length));
      return;
    }
    if (_loadingMore || _noMore || _items.length >= _maxItems) return;
    final RenderBox? last =
        _cardKeys[_items.length - 1].currentContext?.findRenderObject()
            as RenderBox?;
    if (last == null || !last.attached) return;
    if (last.localToGlobal(Offset.zero).dy > screen) return;
    unawaited(_loadMore());
  }

  // ---------------------------------------------------------- playback

  Future<void> _play(int index) async {
    if (index >= _items.length) return;
    // 0.2.57: one video at a time. Starting a recent release while the
    // floating box is playing would put two episodes on top of each
    // other (one muted under the other), so the section refuses and
    // says why instead.
    if (MiniPlayerController.instance.visible) {
      TopNotification.show(
        context,
        'Close the small player first to watch this.',
      );
      return;
    }
    _stop(keepCard: true);
    final _PreviewItem item = _items[index];
    final Anime anime = item.anime;
    setState(() {
      _active = index;
      _activeAnime = anime;
      _resolving = true;
      _error = null;
      _finished = false;
      _recorded = false;
      _duration = 0;
    });
    final AppServices? services = widget.services;
    final ResolvedStream? stream = services != null
        ? await services.resolveEpisode(
            anime: anime,
            episode: item.episode,
            subDub: 'Sub',
            store: widget.store,
            server: widget.store.preferredServer,
          )
        : await _resolver.resolve(
            anime: anime,
            episodeNumber: item.episode,
            subDub: 'Sub',
          );
    if (!mounted || _active != index) return;
    if (stream == null) {
      setState(() {
        _resolving = false;
        _error = 'Tap to play';
      });
      return;
    }
    final TrailerPlayer player = TrailerPlayer();
    _player = player;
    await player.loadStream(stream, muted: true, subtitleLanguage: 'English');
    if (!mounted || _active != index) {
      await player.stop();
      player.dispose();
      return;
    }
    _muted = true;
    _positionSub = player.positionStream.listen(_onPosition);
    _durationSub = player.durationStream.listen((Duration d) {
      if (d.inMilliseconds > 0) _duration = d.inMilliseconds / 1000;
    });
    _completedSub = player.completedStream.listen((bool done) {
      if (!done || !mounted) return;
      setState(() => _finished = true);
      final Anime? activeAnime = _activeAnime;
      final int? activeIndex = _active;
      if (activeAnime != null && activeIndex != null) {
        unawaited(
          widget.store.recordWatch(
            anime: activeAnime,
            episode: _items[activeIndex].episode,
            positionSeconds: _duration > 0 ? _duration : 0,
            durationSeconds: _duration > 0 ? _duration : 0,
          ),
        );
      }
    });
    setState(() => _resolving = false);
  }

  /// "Far enough" — a minute in, or a quarter of the episode once the
  /// length is known. Then it is a real watch: Continue Watching gets
  /// the title (the end of the list is not removed on scroll-away).
  void _onPosition(Duration position) {
    if (_recorded || !mounted) return;
    final double seconds = position.inMilliseconds / 1000;
    final double threshold = _duration > 0
        ? math.min(90, _duration * 0.25)
        : 60;
    if (seconds < threshold) return;
    final Anime? anime = _activeAnime;
    final int? index = _active;
    if (anime == null || index == null) return;
    _recorded = true;
    unawaited(
      widget.store.recordWatch(
        anime: anime,
        episode: _items[index].episode,
        positionSeconds: seconds,
        durationSeconds: _duration > 0 ? _duration : seconds,
      ),
    );
  }

  void _stop({required bool keepCard}) {
    final TrailerPlayer? player = _player;
    _player = null;
    _positionSub?.cancel();
    _durationSub?.cancel();
    _completedSub?.cancel();
    _positionSub = null;
    _durationSub = null;
    _completedSub = null;
    _player = null;
    if (player != null) {
      unawaited(player.stop());
      player.dispose();
    }
    if (!mounted) return;
    if (!keepCard) {
      setState(() {
        _active = null;
        _activeAnime = null;
        _resolving = false;
        _error = null;
        _finished = false;
      });
    }
  }

  Future<void> _toggleMute() async {
    final TrailerPlayer? player = _player;
    if (player == null) return;
    _muted = !_muted;
    await player.setMuted(_muted);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _stop(keepCard: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color secondary = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const SizedBox(height: 28),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: <Widget>[
              Container(
                width: 4,
                height: 18,
                decoration: BoxDecoration(
                  color: primary,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'RANDOM ANIME',
                style: TextStyle(
                  color: primary,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'fresh picks every time',
                  style: TextStyle(color: secondary, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_loading)
          const _LoadingCards()
        else if (_items.isEmpty)
          _EmptyFeed(failed: _failed, onRetry: () => unawaited(_load()))
        else
          for (int i = 0; i < _shown && i < _items.length; i++)
            _ReleaseCard(
              key: _cardKeys[i],
              item: _items[i],
              active: _active == i,
              resolving: _active == i && _resolving,
              error: _active == i ? _error : null,
              finished: _active == i && _finished,
              muted: _muted,
              player: _active == i ? _player : null,
              onToggleMute: _toggleMute,
              onOpen: () => widget.onOpenAnime(_items[i].anime),
              onTapVideo: () => unawaited(_play(i)),
              onRetry: () {
                if (_active == i) {
                  unawaited(_play(i));
                } else {
                  unawaited(_load());
                }
              },
            ),
        // 0.2.71: a clear way to get more picks, even when the automatic
        // scroll-to-the-end fetch has nothing left to give.
        if (_items.isNotEmpty && _shown >= _items.length)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
            child: OutlinedButton.icon(
              onPressed: _loadingMore
                  ? null
                  : () => unawaited(_loadMore(force: true)),
              icon: _loadingMore
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.shuffle_rounded, size: 18),
              label: Text(_loadingMore ? 'Loading more…' : 'More random anime'),
            ),
          ),
        // 0.2.46: room under the last card so it can be scrolled clear
        // of the bottom bar. Without it the final card never became
        // visible enough to autoplay, so the episode above it kept
        // playing and the last one looked unwatchable.
        if (_items.isNotEmpty) const SizedBox(height: 150),
      ],
    );
  }
}

/// Placeholder cards while the day's schedule loads (0.2.40) — the
/// section used to render nothing at all until the network answered,
/// which read as "recent episodes are broken".
class _LoadingCards extends StatelessWidget {
  const _LoadingCards();

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color fill = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.05);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        children: <Widget>[
          for (int i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Container(
                      decoration: BoxDecoration(
                        color: fill,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      alignment: Alignment.center,
                      child: i == 0
                          ? SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color:
                                    Theme.of(context).brightness ==
                                        Brightness.dark
                                    ? Colors.white
                                    : Colors.black,
                              ),
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    height: 12,
                    width: 160,
                    decoration: BoxDecoration(
                      color: fill,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    height: 10,
                    width: 100,
                    decoration: BoxDecoration(
                      color: fill,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Nothing aired (or the request failed) — say so and offer a retry,
/// instead of silently dropping the whole section (0.2.40).
class _EmptyFeed extends StatelessWidget {
  const _EmptyFeed({required this.failed, required this.onRetry});

  final bool failed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color secondary = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              failed ? Icons.cloud_off_rounded : Icons.event_available_rounded,
              color: secondary,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                failed
                    ? 'Couldn\'t load random anime.'
                    : 'No random anime came back.',
                style: TextStyle(color: primary, fontSize: 13),
              ),
            ),
            TextButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

class _ReleaseCard extends StatelessWidget {
  const _ReleaseCard({
    super.key,
    required this.item,
    required this.active,
    required this.resolving,
    required this.error,
    required this.finished,
    required this.muted,
    required this.player,
    required this.onToggleMute,
    required this.onOpen,
    required this.onTapVideo,
    required this.onRetry,
  });

  final _PreviewItem item;
  final bool active;
  final bool resolving;
  final String? error;
  final bool finished;
  final bool muted;
  final TrailerPlayer? player;
  final VoidCallback onToggleMute;
  final VoidCallback onOpen;
  final VoidCallback onTapVideo;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color secondary = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    final TrailerPlayer? playing = player;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          GestureDetector(
            // A tap always plays that card (0.2.46). It used to only
            // play when the card was already the autoplaying one, so
            // the last card in the feed — which could not scroll clear
            // of the bottom bar — just opened the anime page instead of
            // playing, and the episode above it kept running.
            onTap: onTapVideo,
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    NetImage(
                      url: item.anime.bannerUrl ?? item.anime.posterUrl,
                      radius: 14,
                    ),
                    if (active && playing != null)
                      Video(
                        controller: playing.controller,
                        controls: NoVideoControls,
                        fit: BoxFit.cover,
                      ),
                    if (!active || resolving)
                      Container(
                        color: Colors.black.withValues(alpha: 0.25),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.play_circle_outline_rounded,
                          color: Colors.white.withValues(alpha: 0.9),
                          size: 46,
                        ),
                      ),
                    if (resolving)
                      const Center(
                        child: SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    if (finished)
                      Container(
                        color: Colors.black.withValues(alpha: 0.45),
                        alignment: Alignment.center,
                        child: const Text(
                          'Ended',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    if (error != null)
                      GestureDetector(
                        onTap: onRetry,
                        child: Container(
                          color: Colors.black.withValues(alpha: 0.4),
                          alignment: Alignment.center,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                error!,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                'Tap to retry',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    // Episode badge, like the feed it is modelled on.
                    Positioned(
                      right: 10,
                      bottom: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          item.badge,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                    if (active && playing != null)
                      Positioned(
                        right: 8,
                        top: 8,
                        child: Material(
                          color: Colors.black.withValues(alpha: 0.45),
                          shape: const CircleBorder(),
                          child: IconButton(
                            iconSize: 20,
                            onPressed: onToggleMute,
                            tooltip: muted ? 'Unmute' : 'Mute',
                            icon: Icon(
                              muted
                                  ? Icons.volume_off_rounded
                                  : Icons.volume_up_rounded,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          InkWell(
            onTap: onOpen,
            borderRadius: BorderRadius.circular(10),
            child: Row(
              children: <Widget>[
                ClipOval(
                  child: SizedBox(
                    width: 34,
                    height: 34,
                    child: NetImage(url: item.anime.posterUrl),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        item.anime.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: primary,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.meta,
                        style: TextStyle(color: secondary, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One card in the random feed (0.2.71): any anime, of any format, and
/// the episode the preview plays. Movies, OVAs and specials have one
/// episode, so they always play episode 1.
class _PreviewItem {
  const _PreviewItem({required this.anime, required this.episode});

  final Anime anime;
  final int episode;

  String get _kind => switch (anime.format) {
    'MOVIE' => 'Movie',
    'ONA' => 'ONA',
    'OVA' => 'OVA',
    'SPECIAL' => 'Special',
    'TV_SHORT' => 'TV Short',
    'MUSIC' => 'Music',
    _ => 'TV',
  };

  /// The small line under the title: "TV  •  2021  •  Episode 1".
  String get meta {
    final String year = anime.year > 0 ? '${anime.year}  •  ' : '';
    return '$_kind  •  $year Episode $episode';
  }

  /// The badge over the picture: a movie is not "Ep 1".
  String get badge => anime.format == 'MOVIE' ? 'Movie' : 'Ep $episode';
}
