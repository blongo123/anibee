import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models.dart';
import '../player/mini_player.dart';
import '../services/airplay_service.dart';
import '../player/trailer_player.dart';
import '../services/app_services.dart';
import '../services/miruro_resolver.dart';
import '../services/viewer_store.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/comments_section.dart';
import '../widgets/episode_card.dart';
import '../widgets/page_route.dart';
import '../widgets/server_sheet.dart';
import '../widgets/top_notification.dart';
import '../widgets/ui_kit.dart';
import 'full_player_screen.dart';

/// The episode page (0.2.41) — the watch screen the phone reference shows:
/// the episode plays INLINE at the top (16:9, not full screen), and the
/// page below it is the series itself:
///
///   video  →  poster + title + "Watching"  →  like / dislike / audio /
///   server / download  →  comments  →  Episodes · Related · More like
///   this  →  the episode rows.
///
/// Full screen is still one tap away (the expand button, or "Watching"):
/// the SAME player and the same stream are handed to [FullPlayerScreen],
/// so nothing reloads and nothing restarts from zero.
class WatchScreen extends StatefulWidget {
  const WatchScreen({
    super.key,
    required this.store,
    required this.services,
    required this.anime,
    required this.episodes,
    required this.initialEpisode,
    required this.trailer,
    required this.stream,
    required this.subDub,
    this.popularity = 0,
    this.related = const <Anime>[],
    this.similar = const <Anime>[],
    this.episodeComments = true,
    this.onEpisodeChanged,
    this.onServerChanged,
    this.onOpenAnime,
  });

  final SettingsStore store;
  final AppServices services;
  final Anime anime;
  final List<Episode> episodes;
  final Episode initialEpisode;
  final TrailerPlayer trailer;

  /// Already-resolved stream for [initialEpisode] (Detail resolved it
  /// before opening this page — no second lookup, no blank player).
  final ResolvedStream? stream;
  final String subDub;

  /// AniList "users" count for the header line (0 when unknown).
  final int popularity;

  /// Season family / recommendations for the tabs (best-effort).
  final List<Anime> related;
  final List<Anime> similar;

  /// Detail's "Episode comments" page option.
  final bool episodeComments;

  final ValueChanged<Episode>? onEpisodeChanged;
  final Future<void> Function(String server, String subDub, String? debrid)?
  onServerChanged;
  final ValueChanged<Anime>? onOpenAnime;

  @override
  State<WatchScreen> createState() => _WatchScreenState();
}

class _WatchScreenState extends State<WatchScreen> {
  final AirPlayService _airplay = AirPlayService();
  late Episode _episode;
  ResolvedStream? _stream;
  late String _subDub;
  String? _debrid;

  bool _resolving = false;
  String? _error;
  bool _ascending = true;
  int _tab = 0;

  final ViewerStore _viewer = ViewerStore.instance;

  @override
  void initState() {
    super.initState();
    _episode = widget.initialEpisode;
    _subDub = widget.subDub;
    _stream = widget.stream;
    unawaited(_viewer.load());
    unawaited(_openInline(useExisting: true));
  }

  String get _animeKey =>
      widget.anime.anilistId?.toString() ?? widget.anime.id;

  String get _threadKey => '$_animeKey#ep${_episode.number}';

  List<Episode> get _orderedEpisodes {
    final List<Episode> list = List<Episode>.of(widget.episodes)
      ..sort(
        (Episode a, Episode b) =>
            _ascending ? a.number.compareTo(b.number) : b.number.compareTo(a.number),
      );
    return list;
  }

  // ------------------------------------------------------------ playback

  /// Load the current episode into the shared player. With
  /// [useExisting] the stream Detail already resolved is reused.
  Future<void> _openInline({bool useExisting = false}) async {
    ResolvedStream? stream = useExisting ? _stream : null;
    if (stream == null) {
      setState(() {
        _resolving = true;
        _error = null;
      });
      final ResolvedStream? fresh = await widget.services.resolveEpisode(
        anime: widget.anime,
        episode: _episode.number,
        subDub: _subDub,
        store: widget.store,
        debrid: _debrid,
        server: widget.store.preferredServer,
      );
      if (!mounted) return;
      if (fresh == null) {
        setState(() {
          _resolving = false;
          _error = widget.services.miruro.lastError ??
              'No sources found for episode ${_episode.number}.';
        });
        return;
      }
      stream = fresh;
    }
    _stream = stream;
    // 0.2.49: AirPlay-ready as soon as the episode is up, even before
    // the user ever opens it full screen.
    unawaited(
      _airplay.prepare(
        url: stream.url,
        headers: stream.headers,
        language: widget.store.subtitleLanguage,
      ),
    );
    await widget.trailer.loadStream(
      stream,
      muted: false,
      subtitleLanguage: _storeSubtitleLanguage,
    );
    if (!mounted) return;
    setState(() {
      _resolving = false;
      _error = null;
    });
  }

  /// The player's own language setting ('auto' = English), passed
  /// straight through — TrailerPlayer already resolves it.
  String get _storeSubtitleLanguage => widget.store.subtitleLanguage;

  Future<void> _selectEpisode(Episode episode) async {
    if (episode.number == _episode.number && _stream != null) return;
    await widget.trailer.stop();
    if (!mounted) return;
    setState(() {
      _episode = episode;
      _stream = null;
      _resolving = true;
      _error = null;
    });
    widget.onEpisodeChanged?.call(episode);
    await _openInline();
  }

  void _togglePlay() {
    if (_resolving || _error != null) return;
    // 0.2.47: nothing loaded (the full player stopped the shared
    // player on its way out) — tapping play must reload the episode
    // instead of poking a stopped player, which left the area black
    // and unstartable.
    if (!widget.trailer.loaded) {
      unawaited(_openInline(useExisting: true));
      return;
    }
    unawaited(widget.trailer.player.playOrPause());
  }

  Future<void> _pickServer() async {
    final ({String server, String subDub, String? debrid})? picked =
        await showServerSheet(
      context: context,
      store: widget.store,
      currentServer: widget.store.preferredServer,
      subDub: _subDub,
      currentDebrid: _debrid,
    );
    if (picked == null || !mounted) return;
    await widget.onServerChanged?.call(
      picked.server,
      picked.subDub,
      picked.debrid,
    );
    if (!mounted) return;
    // Any pick — a new server, audio or debrid — means a new stream.
    setState(() {
      _subDub = picked.subDub;
      _debrid = picked.debrid;
      _stream = null;
    });
    await widget.trailer.stop();
    if (!mounted) return;
    await _openInline();
  }

  Future<void> _toggleDownload(Episode episode) async {
    final String key = '${widget.anime.id}:${episode.number}';
    final String? status = widget.store.downloadStatus[key];
    if (status == 'downloaded' || status == 'downloading') {
      await widget.services.downloads.removeDownload(key, widget.store);
      return;
    }
    ResolvedStream? stream =
        episode.number == _episode.number ? _stream : null;
    if (stream == null) {
      await widget.trailer.stop();
      stream = await widget.services.resolveEpisode(
        anime: widget.anime,
        episode: episode.number,
        subDub: _subDub,
        store: widget.store,
        debrid: _debrid,
        server: widget.store.preferredServer,
      );
    }
    if (stream == null || !mounted) return;
    final bool started = await widget.services.downloads.startDownload(
      anime: widget.anime,
      episode: episode,
      stream: stream,
      store: widget.store,
    );
    if (!mounted) return;
    if (widget.store.downloadStatus[key] == 'failed') {
      TopNotification.show(context, 'Download failed — tap again to retry.');
    } else if (!started && widget.store.downloadStatus[key] == 'paused') {
      TopNotification.show(
        context,
        'Wi-Fi only is on — downloads wait for Wi-Fi.',
      );
    } else {
      TopNotification.show(context, 'Download started.');
    }
    setState(() {});
  }

  /// 0.2.49: leaving the WATCH page while the episode is playing puts
  /// it in the floating mini window (YouTube behaviour). This is the
  /// point where the mini appears — never while the user is still on
  /// the episode page, and never by stopping the stream first (which
  /// is what made the window black and silent before).
  @override
  void dispose() {
    _handOffToMini();
    super.dispose();
  }

  void _handOffToMini() {
    final TrailerPlayer t = widget.trailer;
    if (t.isDisposed || !t.loaded) return;
    if (!t.player.state.playing) return;
    if (t.player.state.position <= Duration.zero) return;
    final MiniPlayerController mini = MiniPlayerController.instance;
    if (identical(mini.player, t)) return;
    mini.attach(
      t,
      title: widget.anime.title,
      subtitle: 'Episode ${_episode.number}',
      owned: true,
      store: widget.store,
      anime: widget.anime,
      episode: _episode.number,
    );
  }

  Future<void> _openFullscreen() async {
    final ResolvedStream? stream = _stream;
    if (stream == null) {
      TopNotification.show(context, 'Still finding sources…', neutral: true);
      return;
    }
    final PlayerExit exit =
        await Navigator.of(context).push<PlayerExit>(
              SmoothPageRoute<PlayerExit>(
                builder: (BuildContext context) => FullPlayerScreen(
          trailer: widget.trailer,
          store: widget.store,
          anime: widget.anime,
          episodes: widget.episodes,
          initialEpisode: _episode,
          stream: stream,
          subDub: _subDub,
          currentDebrid: _debrid,
          resolver: widget.services.miruro,
          anilist: widget.services.anilist,
          downloads: widget.services.downloads,
          onServerChanged: widget.onServerChanged,
          onEpisodeChanged: (Episode episode) {
            widget.onEpisodeChanged?.call(episode);
            if (mounted) setState(() => _episode = episode);
          },
          onResolveEpisode: (Episode episode) => widget.services.resolveEpisode(
            anime: widget.anime,
            episode: episode.number,
            subDub: _subDub,
            store: widget.store,
            debrid: _debrid,
            server: widget.store.preferredServer,
          ),
                ),
              ),
            ) ??
            PlayerExit.closed;
    if (!mounted) return;
    if (exit == PlayerExit.inline) {
      // 0.2.49: dragged down — the stream never stopped, so show the
      // inline surface again at the same second. No reload, no jump.
      widget.trailer.showInline();
      setState(() {});
      return;
    }
    if (exit == PlayerExit.mini) {
      // 0.2.47: dragged down — the episode never stopped, it is now
      // the floating mini window. Reloading it inline would restart it.
      MiniPlayerController.instance.attach(
        widget.trailer,
        title: widget.anime.title,
        subtitle: 'Episode ${_episode.number}',
      );
      return;
    }
    // Back from full screen: the player may have been stopped there.
    // Re-open the current episode inline (the same stream when we have
    // it, a fresh lookup only when the episode changed).
    if (_episode.number == widget.initialEpisode.number) {
      await _openInline(useExisting: true);
    } else {
      setState(() => _stream = null);
      await _openInline();
    }
  }

  Future<void> _logIn() async {
    final String? picked = await showLoginSheet(
      context,
      anilistConnected: widget.store.anilistConnected,
      malConnected:
          widget.store.malAccessToken != null &&
          widget.store.malAccessToken!.isNotEmpty,
      current: _viewer.provider,
    );
    if (picked == null || !mounted) return;
    await _viewer.setProvider(picked);
  }

  Future<void> _rate(int value) async {
    if (!_viewer.isLoggedIn) {
      await _logIn();
      if (!_viewer.isLoggedIn) return;
    }
    await _viewer.toggleRating(_animeKey, value);
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color bg = isDark ? AppTheme.bgDark : AppTheme.bgLight;
    final Color primaryText =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        bottom: false,
        child: ContentFrame(
          child: ListenableBuilder(
            listenable: _viewer,
            builder: (BuildContext context, Widget? _) => ListView(
            padding: const EdgeInsets.only(bottom: 28),
            children: <Widget>[
              _buildVideo(primaryText),
              _buildSeriesRow(primaryText),
              const SizedBox(height: 14),
              _buildActionRow(isDark, primaryText),
              if (widget.episodeComments) _buildComments(isDark, primaryText),
              const SizedBox(height: 16),
              _buildTabs(isDark, primaryText),
              const SizedBox(height: 14),
              _buildBody(isDark, primaryText),
            ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVideo(Color primaryText) {
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Video(
              controller: widget.trailer.controller,
              controls: NoVideoControls,
              fit: BoxFit.contain,
            ),
            if (_resolving)
              const Center(
                child: SizedBox(
                  width: 30,
                  height: 30,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Colors.white,
                  ),
                ),
              )
            else if (_error == null)
              StreamBuilder<bool>(
                stream: widget.trailer.player.stream.playing,
                initialData: widget.trailer.player.state.playing,
                builder: (BuildContext context, AsyncSnapshot<bool> snap) {
                  final bool playing = snap.data ?? false;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _togglePlay,
                    child: playing
                        ? const SizedBox.expand()
                        : Center(
                            child: Container(
                              width: 66,
                              height: 66,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.5),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 38,
                              ),
                            ),
                          ),
                  );
                },
              ),
            if (_error != null)
              ColoredBox(
                color: Colors.black.withValues(alpha: 0.75),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextButton(
                          onPressed: () => unawaited(_openInline()),
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // Back (over the video, like the reference).
            Positioned(
              left: 4,
              top: 4,
              child: _GlassButton(
                icon: Icons.arrow_back_rounded,
                tooltip: 'Back',
                onTap: () => Navigator.of(context).pop(),
              ),
            ),
            Positioned(
              right: 4,
              top: 4,
              child: _GlassButton(
                icon: Icons.fullscreen_rounded,
                tooltip: 'Full screen',
                onTap: () => unawaited(_openFullscreen()),
              ),
            ),
            Positioned(
              left: 12,
              bottom: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'EP ${_episode.number}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSeriesRow(Color primaryText) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 0),
      child: Row(
        children: <Widget>[
          ClipOval(
            child: SizedBox(
              width: 44,
              height: 44,
              child: NetImage(url: widget.anime.posterUrl),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  widget.anime.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: primaryText,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _usersLabel(),
                  style: TextStyle(color: secondary, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _Pill(
            icon: Icons.play_arrow_rounded,
            label: 'Watching',
            onTap: () => unawaited(_openFullscreen()),
          ),
        ],
      ),
    );
  }

  String _usersLabel() {
    final int users = widget.popularity;
    if (users <= 0) {
      return 'Episode ${_episode.number} of ${widget.episodes.length}';
    }
    if (users >= 1000000) {
      return '${(users / 1000000).toStringAsFixed(1)}M users';
    }
    if (users >= 1000) {
      return '${(users / 1000).round()}K users';
    }
    return '$users users';
  }

  Widget _buildActionRow(bool isDark, Color primaryText) {
    final Color chip = isDark ? AppTheme.cardDark2 : AppTheme.cardLight;
    final int rating = _viewer.ratingFor(_animeKey);
    final bool downloading =
        widget.store.downloadStatus['${widget.anime.id}:${_episode.number}'] ==
        'downloading';
    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: <Widget>[
          // Like + dislike share one pill, exactly like the reference.
          Container(
            decoration: BoxDecoration(
              color: chip,
              borderRadius: BorderRadius.circular(23),
            ),
            child: Row(
              children: <Widget>[
                _IconAction(
                  icon: rating == 1
                      ? Icons.thumb_up_rounded
                      : Icons.thumb_up_outlined,
                  active: rating == 1,
                  label: rating == 1 ? '1' : 'Like',
                  onTap: () => unawaited(_rate(1)),
                ),
                Container(
                  width: 1,
                  height: 20,
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.12)
                      : Colors.black.withValues(alpha: 0.12),
                ),
                _IconAction(
                  icon: rating == -1
                      ? Icons.thumb_down_rounded
                      : Icons.thumb_down_outlined,
                  active: rating == -1,
                  label: '',
                  onTap: () => unawaited(_rate(-1)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _Pill(
            icon: Icons.mic_none_rounded,
            label: _subDub,
            filled: true,
            onTap: () async {
              setState(() {
                _subDub = _subDub == 'Dub' ? 'Sub' : 'Dub';
                _stream = null;
              });
              await widget.trailer.stop();
              if (!mounted) return;
              await _openInline();
            },
          ),
          const SizedBox(width: 8),
          _Pill(
            icon: Icons.desktop_windows_outlined,
            label: 'Server',
            onTap: () => unawaited(_pickServer()),
          ),
          const SizedBox(width: 8),
          _Pill(
            icon: downloading
                ? Icons.downloading_rounded
                : Icons.download_rounded,
            label: downloading ? 'Downloading' : 'Download',
            onTap: () => unawaited(_toggleDownload(_episode)),
          ),
          const SizedBox(width: 8),
          _Pill(
            icon: Icons.skip_next_rounded,
            label: 'Next',
            onTap: () {
              final Episode? next = _nextEpisode();
              if (next != null) unawaited(_selectEpisode(next));
            },
          ),
        ],
      ),
    );
  }

  Episode? _nextEpisode() {
    for (final Episode e in widget.episodes) {
      if (e.number == _episode.number + 1) return e;
    }
    return null;
  }

  Widget _buildComments(bool isDark, Color primaryText) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Container(
        padding: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            CommentsSection(
              animeKey: _threadKey,
              viewer: _viewer,
              provider: _viewer.provider,
              onLogIn: () => unawaited(_logIn()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabs(bool isDark, Color primaryText) {
    const List<String> labels = <String>[
      'Episodes',
      'Related',
      'More like this',
    ];
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: labels.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (BuildContext context, int i) {
          final bool selected = _tab == i;
          return InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => setState(() => _tab = i),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? (isDark ? Colors.white : AppTheme.textPrimaryLight)
                    : (isDark ? AppTheme.cardDark2 : AppTheme.cardLight),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                labels[i],
                style: TextStyle(
                  color: selected
                      ? (isDark ? AppTheme.textPrimaryLight : Colors.white)
                      : primaryText,
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBody(bool isDark, Color primaryText) {
    switch (_tab) {
      case 1:
        return _posterGrid(widget.related, 'No related seasons listed.');
      case 2:
        return _posterGrid(widget.similar, 'Nothing similar found yet.');
      default:
        return _buildEpisodes(isDark, primaryText);
    }
  }

  Widget _buildEpisodes(bool isDark, Color primaryText) {
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: <Widget>[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${widget.episodes.length} Episodes',
                  style: TextStyle(
                    color: primaryText,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Retry episode',
                onPressed: () {
                  setState(() => _stream = null);
                  unawaited(_openInline());
                },
                icon: Icon(
                  Icons.refresh_rounded,
                  size: 20,
                  color: secondary,
                ),
              ),
              IconButton(
                tooltip: _ascending ? 'Newest first' : 'Oldest first',
                onPressed: () => setState(() => _ascending = !_ascending),
                icon: Transform.rotate(
                  angle: _ascending ? 0 : 3.14159,
                  child: Icon(
                    Icons.swap_vert_rounded,
                    size: 20,
                    color: secondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        for (final Episode episode in _orderedEpisodes)
          EpisodeCard(
            anime: widget.anime,
            episode: episode,
            store: widget.store,
            selected: episode.number == _episode.number,
            onTap: () => unawaited(_selectEpisode(episode)),
            onToggleDownload: () => unawaited(_toggleDownload(episode)),
            onComments: widget.episodeComments
                ? () => unawaited(_openEpisodeComments(episode))
                : null,
            commentCount:
                _viewer.commentsFor('$_animeKey#ep${episode.number}').length,
          ),
      ],
    );
  }

  Future<void> _openEpisodeComments(Episode episode) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        final bool isDark =
            Theme.of(sheetContext).brightness == Brightness.dark;
        return DraggableScrollableSheet(
          initialChildSize: 0.7,
          minChildSize: 0.4,
          maxChildSize: 0.94,
          expand: false,
          builder: (BuildContext context, ScrollController controller) {
            return Container(
              decoration: BoxDecoration(
                color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
              ),
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.only(bottom: 24),
                children: <Widget>[
                  const SizedBox(height: 8),
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Theme.of(context).dividerColor,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  CommentsSection(
                    animeKey: '$_animeKey#ep${episode.number}',
                    viewer: _viewer,
                    provider: _viewer.provider,
                    onLogIn: () => unawaited(_logIn()),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    if (mounted) setState(() {});
  }

  Widget _posterGrid(List<Anime> items, String emptyMessage) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: Text(
          emptyMessage,
          style: TextStyle(color: secondary, fontSize: 13),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 132,
          mainAxisSpacing: 12,
          crossAxisSpacing: 10,
          childAspectRatio: 0.6,
        ),
        itemCount: items.length,
        itemBuilder: (BuildContext context, int i) {
          final Anime anime = items[i];
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => widget.onOpenAnime?.call(anime),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: NetImage(url: anime.posterUrl, radius: 12),
                ),
                const SizedBox(height: 6),
                Text(
                  anime.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark
                        ? AppTheme.textPrimaryDark
                        : AppTheme.textPrimaryLight,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// A translucent round button over the video (back / full screen).
class _GlassButton extends StatelessWidget {
  const _GlassButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 38,
          height: 38,
          margin: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.45),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: Colors.white, size: 21),
        ),
      ),
    );
  }
}

/// The rounded action pills under the video ("Watching", "Dub",
/// "Server", "Download").
class _Pill extends StatelessWidget {
  const _Pill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// White, like the selected "Dub" pill in the reference.
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color bg = filled
        ? Colors.white
        : (isDark ? AppTheme.cardDark2 : AppTheme.cardLight);
    final Color fg = filled
        ? Colors.black
        : (isDark ? Colors.white : AppTheme.textPrimaryLight);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(23),
      child: Container(
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(23),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 18, color: fg),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One icon inside the like / dislike pill.
class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.icon,
    required this.active,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final bool active;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color accent = Theme.of(context).colorScheme.primary;
    final Color fg = active
        ? accent
        : (isDark ? Colors.white : AppTheme.textPrimaryLight);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(23),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 19, color: fg),
            if (label.isNotEmpty) ...<Widget>[
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
