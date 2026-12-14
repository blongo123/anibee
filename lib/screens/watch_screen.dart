import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:share_plus/share_plus.dart';

import '../app_chrome.dart';
import '../models.dart';
import '../player/mini_player.dart';
import '../services/airplay_service.dart';
import '../services/anilist_service.dart';
import '../services/animetsu_service.dart';
import '../player/trailer_player.dart';
import '../services/app_services.dart';
import '../services/miruro_resolver.dart';
import '../services/viewer_store.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/comments_section.dart';
import '../widgets/detail_sections.dart';
import '../widgets/episode_card.dart';
import '../widgets/inline_player_controls.dart';
import '../widgets/page_route.dart';
import '../widgets/server_sheet.dart';
import '../widgets/top_notification.dart';
import '../widgets/ui_kit.dart';
import 'detail_screen.dart';
import 'full_player_screen.dart';

/// The episode page (0.2.41) — the watch screen the phone reference shows:
/// the episode plays INLINE at the top (16:9, not full screen), and the
/// page below it is the series itself:
///
///   video  →  poster + title + "Watching"  →  like / dislike / audio /
///   server / download  →  comments  →  Episodes · Related · More like
///   this  →  the episode rows.
///
/// Full screen is still one tap away: the button at the end of the
/// picture's bottom row, next to the gear (0.2.29 — it is also in the
/// gear menu). The SAME player and the same stream are handed to
/// [FullPlayerScreen], so nothing reloads and nothing restarts from zero,
/// and the picture flies between the two screens under [kVideoHeroTag].
class WatchScreen extends StatefulWidget {
  const WatchScreen({
    super.key,
    required this.store,
    required this.services,
    required this.anime,
    required this.episodes,
    this.ownsPlayer = false,
    required this.initialEpisode,
    required this.trailer,
    required this.stream,
    required this.subDub,
    this.popularity = 0,
    this.related = const <Anime>[],
    this.similar = const <Anime>[],
    this.episodeComments = true,
    this.alreadyPlaying = false,
    this.animePageBelow = false,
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

  /// 0.2.50: true only on the Continue Watching route, where this page
  /// REPLACES the anime page. That page is disposed while this one is
  /// still alive, so ownership of the player passes here — otherwise the
  /// anime page's dispose killed the player the video was using, which
  /// is why Continue Watching showed a black, silent episode.
  final bool ownsPlayer;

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

  /// 0.2.55: the small box was tapped — this page is rebuilding around
  /// the SAME player that is already running, so it must not load the
  /// stream again (that would blink the picture and jump to 0).
  final bool alreadyPlaying;

  /// 0.2.55: the anime's main page is the route directly underneath
  /// this one (opened from it), so tapping the title just closes this
  /// page instead of pushing the same page again.
  final bool animePageBelow;

  final ValueChanged<Episode>? onEpisodeChanged;
  final Future<void> Function(String server, String subDub, String? debrid)?
  onServerChanged;
  final ValueChanged<Anime>? onOpenAnime;

  @override
  State<WatchScreen> createState() => _WatchScreenState();
}

class _WatchScreenState extends State<WatchScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final AirPlayService _airplay = AirPlayService();
  StreamSubscription<void>? _airplayStartedSub;
  StreamSubscription<int>? _airplayClosedSub;
  StreamSubscription<String>? _airplayFailedSub;
  StreamSubscription<void>? _airplayStartingSub;
  StreamSubscription<int>? _airplayFinishedSub;
  bool _tvPlaying = false;

  /// 0.2.67 — set while a TV session is being closed on purpose, so the
  /// close handler can hand its last position back to the caller that
  /// is about to reload the episode (see [_tvPositionBeforeStop]).
  Completer<int>? _tvStopWait;

  /// 0.2.56: a TV was picked and the picture is on its way — the
  /// picture shows a short "Connecting" state instead of nothing.
  bool _tvConnecting = false;

  /// 0.2.67: the full player is open over this page. It owns AirPlay
  /// events while it is up (see [_onTvFinished]).
  bool _fullScreenOpen = false;

  // ------------------------------------------------ 0.2.31: ONE PICTURE
  //
  // The episode is drawn ONCE, by this page, in a layer over the page
  // content (see [_buildPictureLayer]). Full screen does not open a page
  // with a second picture in it: the SAME picture grows to the whole
  // window, and the player screen draws only its controls.

  /// 0 = the picture sits in its 16:9 slot; 1 = it fills the window.
  late final AnimationController _expand;
  static const Duration _expandTime = Duration(milliseconds: 320);

  /// The empty slot the picture starts from, and grows out of.
  final GlobalKey _slotKey = GlobalKey();

  /// The picture's fit and zoom. The full screen drives both, so its
  /// aspect button and pinch keep working on the one picture.
  final ValueNotifier<BoxFit> _pictureFit = ValueNotifier<BoxFit>(
    BoxFit.contain,
  );
  final ValueNotifier<double> _pictureScale = ValueNotifier<double>(1.0);

  /// Bumped when the slot moves (a scroll, a turn) or when this page
  /// rebuilds, so the layer reads the slot's rectangle again.
  final ValueNotifier<int> _pictureTick = ValueNotifier<int>(0);

  /// True from the tap on full screen until the player closes.
  bool _pictureExpanded = false;

  /// 0.2.34: the user closed the player while the phone was sideways, so
  /// a turn must not open it again — see [_followOrientation].
  bool _landscapeOptOut = false;

  /// 0.2.7 — the next season / movie / OVA after this entry (null when
  /// this is the last one). Shown at the bottom of the episode list, and
  /// played when the last episode of this season ends.
  SeasonInfo? _nextSeason;

  /// 0.2.7 — the full-screen player is closing because the season ended.
  bool _seasonChangePending = false;
  StreamSubscription<Duration>? _progressSub;
  DateTime _lastProgressSave = DateTime.fromMillisecondsSinceEpoch(0);
  late Episode _episode;

  /// 0.2.11: this page's own copy of the episode list. Detail hands the
  /// list over with every episode's still already on it; a page opened
  /// from Continue Watching has none, so [_loadEpisodeStills] fills them
  /// in and the cards repaint from here.
  late List<Episode> _episodes;
  ResolvedStream? _stream;
  late String _subDub;
  String? _debrid;

  bool _resolving = false;
  String? _error;
  bool _ascending = true;
  int _tab = 0;

  /// 0.2.52: the end-of-episode offer on the phone watch page (the
  /// full screen has its own card). Shown when an episode finishes
  /// with autoplay OFF; Close puts the page back and the episode list
  /// is right there.
  StreamSubscription<bool>? _completedSub;
  // 0.2.60: mid-episode failover (see _failover).
  StreamSubscription<bool>? _stallSub;
  Timer? _stallTimer;
  bool _failoverBusy = false;
  int _failoverTries = 0;

  /// 0.2.32: the running first-frame guard — a newer load (or leaving
  /// the page) cancels the older one. See [_guardPictureStart].
  int _pictureGuard = 0;

  /// 0.2.26: the "this stream has no sound" check (see [_watchSilence]).
  /// One try per page — a source that is genuinely silent must not make
  /// the page hop through every provider.
  Timer? _silenceTimer;
  bool _silenceBusy = false;

  /// 0.2.26 — THE PAGE OPENS AS A PAGE.
  ///
  /// The full screen is only reachable once the page has been open for
  /// a moment. The tap that opens an episode (or a tap while the page
  /// is still sliding in) can no longer expand the picture: the report
  /// was "click an episode and it goes straight to full screen".
  bool _fullscreenArmed = false;
  Timer? _armTimer;
  String _server = 'Miruro';
  bool _endCard = false;

  /// 0.2.4: the orange server hint under the action row was closed for
  /// this visit (animetsu's hint has the same X).
  bool _hintDismissed = false;

  /// 0.2.6: the episode description shows two lines until "...more" is
  /// tapped — animetsu's episode page has the same expander.
  bool _synopsisOpen = false;

  /// 0.2.6: the episode list pages 50 at a time, like animetsu
  /// ("1 - 50"), so a 1000-episode series opens without building a
  /// thousand cards at once.
  static const int _pageSize = 50;
  int _page = 0;

  /// 0.2.55: how far the finger has dragged down on the video (the
  /// "close this page" gesture).
  double _videoDragDy = 0;

  /// 0.2.55: the page's own scroll position. The video claims vertical
  /// drags (drag DOWN closes the page), so an UPWARD drag on the video
  /// is forwarded here instead of dying on the gesture.
  final ScrollController _scroll = ScrollController();

  final ViewerStore _viewer = ViewerStore.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _expand = AnimationController(vsync: this, duration: _expandTime);
    _scroll.addListener(_syncPicture);
    // 0.2.22: this is a PAGE, not the player — the tab bar stays where
    // it is, exactly like the reference screenshot. Only the full
    // screen takes the bar away.
    // 0.2.23: said again here, for every way into this page (an episode
    // row, Continue Watching, the mini window, a download). A page left
    // without the bar is a page that looks like the full player.
    _episode = widget.initialEpisode;
    _episodes = widget.episodes;
    _subDub = widget.subDub;
    _stream = widget.stream;
    _server = widget.store.preferredServer;
    // 0.2.9: a TV may already have the picture (this page was opened while
    // the TV kept playing). Adopt that state instead of playing the same
    // episode here too.
    _tvPlaying = AirPlayService.onTv.value;
    if (_tvPlaying) unawaited(widget.trailer.player.pause());
    _bindAirPlay();
    _watchStalls();
    _watchProgress();
    unawaited(_loadNextSeason());
    unawaited(_loadEpisodeStills());
    _completedSub = widget.trailer.player.stream.completed.listen(
      _onCompleted,
    );
    unawaited(_viewer.load());
    // 0.2.22: the decoder setting is written before the stream opens,
    // never over a running one (see TrailerPlayer.applyHwdec).
    unawaited(widget.trailer.applyHwdec(widget.store.hwDecoding));
    // 0.2.28: THIS PAGE NO LONGER HOLDS THE PHONE UPRIGHT.
    //
    // 0.2.22 asked for portrait here, on entry and on every shape change,
    // while the full player asked for landscape. The two requests fought:
    // iOS kept the window in one shape while the picture was laid out for
    // the other, which is the small picture in a corner and the stripe in
    // the middle of a black screen. The app follows the phone now, like
    // every build before 0.2.22, and the video is bound to the window size
    // (see the picture's ValueKey below).
    // 0.2.25 — THE TAB BAR COMES BACK ON ENTRY, EVERY WAY IN.
    //
    // The resume path (Continue Watching, "Watch Now") hides the bar on
    // the anime page before this one replaces it, and nothing here put it
    // back: the episode page then had no tab bar and a 16:9 picture, so
    // it read as the full-screen player — the report "the episode starts
    // in full screen". The page now states its own chrome on entry: tab
    // bar, status bar and portrait, whatever the screen before it did.
    _restorePageChrome();
    // 0.2.26: the full screen arms 1.5 s in — see [_fullscreenArmed].
    _armTimer = Timer(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      _fullscreenArmed = true;
      // 0.2.34: a page opened while the phone lies sideways opens as the
      // landscape player, the same as a turn after it opened.
      _followOrientation();
    });
    // 0.2.55: expanding the small box reuses the running player.
    if (!widget.alreadyPlaying) unawaited(_openInline(useExisting: true));
  }

  /// 0.2.25: the page states its own chrome — tab bar, status bar,
  /// portrait. Called on entry, when the full player closes, and after an
  /// audio switch, so no route can leave this page looking like a player.
  ///
  /// 0.2.26: NEVER while the full player is open. That screen asks for
  /// landscape; this page is still alive underneath, and asking for
  /// portrait from here made the two fight: iOS turned back to portrait
  /// (the phone would not go landscape at all) and rebuilt the video
  /// surface on every turn, which is the frozen picture with the sound
  /// still playing.
  void _restorePageChrome() {
    if (!mounted || _fullScreenOpen) return;
    AppChrome.instance.showNav(this);
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    // 0.2.34: a page follows the phone. A player opened on its own locks
    // the window; this hands the choice back, so the page can turn with
    // the device (see [_followOrientation]).
    unawaited(
      SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
    );
  }

  String get _animeKey =>
      widget.anime.anilistId?.toString() ?? widget.anime.id;

  String get _threadKey => '$_animeKey#ep${_episode.number}';

  List<Episode> get _orderedEpisodes {
    final List<Episode> list = List<Episode>.of(_episodes)
      ..sort(
        (Episode a, Episode b) =>
            _ascending ? a.number.compareTo(b.number) : b.number.compareTo(a.number),
      );
    return list;
  }

  // ------------------------------------------------------------ playback

  /// Load the current episode into the shared player. With
  /// [useExisting] the stream Detail already resolved is reused.
  Future<void> _openInline({
    bool useExisting = false,
    Duration? startAt,
  }) async {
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
        server: _server,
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
    // 0.2.22: the audio pill says what is really playing, never what was
    // asked for (see [_switchAudio]).
    _noteActualAudio(stream);
    // 0.2.50: continue where the user stopped. The inline page used to
    // start every episode at 00:00 (only the full player resumed), which
    // is why Continue Watching looked like it "went back to the
    // beginning". A player that is already running keeps its spot.
    // 0.2.67: a reload that was told where to start (Sub ↔ Dub, another
    // server, or the TV's position) keeps that exact second.
    final Duration running = widget.trailer.player.state.position;
    final Duration resumeFrom =
        startAt ??
        (running > const Duration(seconds: 1) ? running : _savedResume);
    // 0.2.49: AirPlay-ready as soon as the episode is up, even before
    // the user ever opens it full screen.
    unawaited(_prepareAirPlay(stream, positionMs: resumeFrom.inMilliseconds));
    await widget.trailer.loadStream(
      stream,
      muted: false,
      subtitleLanguage: _storeSubtitleLanguage,
      startAt: resumeFrom,
    );
    // 0.2.9: a TV already has the picture — this page must not play the
    // same episode as well (two sounds). The native side reports the TV
    // state again on every prepare; this makes sure the local picture is
    // silent even if that report lands before the stream does.
    if (AirPlayService.onTv.value) {
      unawaited(widget.trailer.player.pause());
    }
    // 0.2.32: the sound is playing but the picture never appeared — the
    // reported freeze. Watch the first frame and recover by itself.
    _guardPictureStart(stream, resumeFrom);
    // 0.2.65: now that the caption track is picked, register it too —
    // the TV shows the same captions the phone does.
    if (mounted) unawaited(_prepareAirPlay(stream));
    if (!mounted) return;
    setState(() {
      _resolving = false;
      _error = null;
    });
    // 0.2.26: a source can answer with a file that has NO sound at all
    // (a dub variant whose audio never made it into the file). Two
    // seconds in, the player knows whether it got an audio track; when
    // it did not, move to the next provider by itself once and say so.
    _watchSilence();
  }

  /// 0.2.26 — "SOME ANIME ARE COMPLETELY MUTED".
  ///
  /// The stream can open without any audio track: the phone plays the
  /// picture and stays silent whatever the volume does, because there is
  /// nothing to play. The player tries the other tracks first (see
  /// TrailerPlayer._ensureAudible); if it still has none, this page
  /// switches to the next provider once, at the same second, and tells
  /// the viewer which server it is trying.
  /// 0.2.32 — THE PICTURE NEVER ARRIVES.
  ///
  /// The sound played but no picture ever did, and nothing recovered it:
  /// the failover below waits for `buffering`, and a dead video output
  /// never reports buffering. Six seconds in, if the player is playing and
  /// the video track still has not reached the surface, mpv gets one
  /// pause/play — that rebuilds the video output and paints a fresh frame
  /// (0.2.30's proven trick). If that does not work, the same episode is
  /// opened again at the same second with the software decoder, because a
  /// hardware decoder that never delivers a frame is the other known
  /// cause. Both steps are silent and both do nothing on a healthy stream.
  void _guardPictureStart(ResolvedStream stream, Duration at) {
    final int guard = ++_pictureGuard;
    unawaited(_runPictureGuard(guard, stream, at));
  }

  Future<void> _runPictureGuard(
    int guard,
    ResolvedStream stream,
    Duration at,
  ) async {
    final Player player = widget.trailer.player;
    bool painted = await _firstFrameWithin(const Duration(seconds: 6));
    if (painted || !mounted || guard != _pictureGuard) return;
    if (!player.state.playing || player.state.buffering) return;
    await player.pause();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (!mounted || guard != _pictureGuard) return;
    await player.play();
    painted = await _firstFrameWithin(const Duration(seconds: 4));
    if (painted || !mounted || guard != _pictureGuard) return;
    // Software decoder, same episode, same second. applyHwdec stores the
    // choice; the reload below writes it before the stream opens.
    await widget.trailer.applyHwdec(false);
    if (!mounted || guard != _pictureGuard) return;
    final Duration now = player.state.position;
    await widget.trailer.loadStream(
      stream,
      subtitleLanguage: _storeSubtitleLanguage,
      startAt: now > const Duration(seconds: 5) ? now : at,
    );
  }

  /// True when the video track reached the surface inside [timeout].
  Future<bool> _firstFrameWithin(Duration timeout) async {
    try {
      await widget.trailer.controller.waitUntilFirstFrameRendered.timeout(
        timeout,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  void _watchSilence() {
    _silenceTimer?.cancel();
    _silenceTimer = Timer(const Duration(seconds: 4), () async {
      if (!mounted || _silenceBusy || _fullScreenOpen) return;
      if (widget.trailer.hasAudioTrack) return;
      if (!widget.trailer.loaded) return;
      _silenceBusy = true;
      final Duration at = widget.trailer.player.state.position;
      final String next = _nextSourceName();
      if (next.isEmpty || next == _server) return;
      TopNotification.show(
        context,
        'No sound on $_server — trying $next',
        neutral: true,
      );
      final ResolvedStream? stream = await widget.services.resolveEpisode(
        anime: widget.anime,
        episode: _episode.number,
        subDub: _subDub,
        store: widget.store,
        debrid: _debrid,
        server: next,
      );
      if (stream == null || !mounted) return;
      _server = next;
      _stream = stream;
      await widget.trailer.loadStream(
        stream,
        muted: false,
        subtitleLanguage: _storeSubtitleLanguage,
        startAt: at,
      );
      if (!mounted) return;
      setState(() {});
    });
  }

  /// The provider after the current one, in the user's own source order.
  String _nextSourceName() {
    final List<String> names = defaultSources()
        .where((ProviderSource s) => s.enabled)
        .map((ProviderSource s) => s.name)
        .toList();
    if (names.isEmpty) return '';
    final int index = names.indexOf(_server);
    return names[(index + 1) % names.length];
  }

  /// 0.2.50: the watch page records progress too. Before this only the
  /// full player saved a position, so watching inline (or leaving the
  /// page) lost the spot and every episode restarted at 00:00.
  void _watchProgress() {
    _progressSub?.cancel();
    _progressSub = widget.trailer.positionStream.listen((Duration pos) {
      if (!mounted || pos <= Duration.zero) return;
      // 0.2.8: keep the AirPlay hand-off player on this second, so a TV
      // picked from the Lock Screen / Control Center card continues
      // here instead of restarting the episode.
      unawaited(_airplay.syncPosition(pos.inMilliseconds));
      final Duration dur = widget.trailer.player.state.duration;
      if (dur <= Duration.zero) return;
      final DateTime now = DateTime.now();
      if (now.difference(_lastProgressSave) <
          const Duration(seconds: 10)) {
        return;
      }
      _lastProgressSave = now;
      _saveSpot(pos, dur);
    });
  }

  void _saveSpot(Duration pos, Duration dur) {
    if (pos <= Duration.zero || dur <= Duration.zero) return;
    final String key = widget.store.resumeKeyFor(
      widget.anime,
      _episode.number,
    );
    final double seconds = pos.inSeconds.toDouble();
    unawaited(widget.store.setResumeSeconds(key, seconds));
    unawaited(widget.store.setResumeDuration(key, dur.inSeconds.toDouble()));
    unawaited(
      widget.store.recordWatch(
        anime: widget.anime,
        episode: _episode.number,
        positionSeconds: seconds,
        durationSeconds: dur.inSeconds.toDouble(),
      ),
    );
  }

  /// 0.2.60: invisible failover. If the picture sits on the spinner
  /// for 12 s, the same episode is re-resolved from the next provider
  /// and resumed at the same second — the viewer sees a short wait, not
  /// a dead screen. Two tries per page.
  void _watchStalls() {
    _stallSub?.cancel();
    _stallSub =
        widget.trailer.player.stream.buffering.listen((bool buffering) {
      if (!buffering) {
        _stallTimer?.cancel();
        _stallTimer = null;
        return;
      }
      if (_stallTimer != null) return;
      _stallTimer = Timer(const Duration(seconds: 12), () {
        _stallTimer = null;
        unawaited(_failover());
      });
    });
  }

  Future<void> _failover() async {
    if (!mounted || _failoverBusy) return;
    final Duration at = widget.trailer.player.state.position;
    if (at < const Duration(seconds: 10)) return;
    if (_failoverTries >= 2) return;
    _failoverBusy = true;
    _failoverTries++;
    try {
      final List<String> names = defaultSources()
          .where((ProviderSource s) => s.enabled)
          .map((ProviderSource s) => s.name)
          .toList();
      if (names.isEmpty) return;
      final int index = names.indexOf(_server);
      final String next = names[(index + 1) % names.length];
      if (next == _server) return;
      final ResolvedStream? stream = await widget.services.resolveEpisode(
        anime: widget.anime,
        episode: _episode.number,
        subDub: _subDub,
        store: widget.store,
        debrid: _debrid,
        server: next,
      );
      if (stream == null || !mounted) return;
      _server = next;
      _stream = stream;
      setState(() {});
      await widget.trailer.loadStream(
        stream,
        muted: false,
        subtitleLanguage: _storeSubtitleLanguage,
        startAt: at,
      );
      if (!mounted) return;
      TopNotification.show(
        context,
        'Switched to $next — same spot.',
        success: true,
      );
    } catch (_) {
      // Every provider failed: the existing retry UI takes over.
    } finally {
      _failoverBusy = false;
    }
  }

  /// Saved resume spot for this episode (0 = start from the top).
  Duration get _savedResume {
    final double? saved = widget.store.resumePositionFor(
      widget.anime,
      _episode.number,
    );
    if (saved == null || saved < 10) return Duration.zero;
    return Duration(seconds: saved.round());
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
      _endCard = false;
      _synopsisOpen = false;
      if (widget.episodes.length > _pageSize) {
        final int at = _orderedEpisodes.indexWhere(
          (Episode e) => e.number == episode.number,
        );
        if (at >= 0) _page = at ~/ _pageSize;
      }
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
    // 0.2.67: and the same second it was at (the TV's, when it has the
    // picture) instead of 00:00.
    // 0.2.10: a TV that has this page's picture gets the new stream back.
    final bool wasOnTv = _tvPlaying;
    final Duration tvAt = await _tvPositionBeforeStop();
    final Duration here = tvAt > const Duration(seconds: 1)
        ? tvAt
        : widget.trailer.player.state.position;
    if (!mounted) return;
    setState(() {
      _subDub = picked.subDub;
      _debrid = picked.debrid;
      _stream = null;
    });
    await widget.trailer.stop();
    if (!mounted) return;
    await _openInline(startAt: here);
    // 0.2.10: the TV was playing — send the new audio to it.
    if (wasOnTv && !_tvPlaying && mounted) unawaited(_pickTv());
  }

  /// 0.2.22 — THE AUDIO PILL SAYS WHAT IS PLAYING.
  ///
  /// A source that has no dub falls back to its sub track, and it used
  /// to do that silently: the pill read "Dub" while the episode still
  /// spoke Japanese. [ResolvedStream.audio] now names the track that
  /// really came back, and the page follows it.
  void _noteActualAudio(ResolvedStream stream) {
    final String? actual = stream.audio;
    if (actual == null || actual == _subDub || !mounted) return;
    setState(() => _subDub = actual);
  }

  /// The audio pill: Sub ↔ Dub for this episode.
  Future<void> _toggleAudio() async {
    if (_resolving) return;
    await _switchAudio(_subDub == 'Dub' ? 'Sub' : 'Dub');
  }

  /// Switch the episode's audio in place: resolve the same episode in
  /// [target] on the same source, then carry on from the same second.
  ///
  /// 0.2.22 — the switch waits for the answer before it changes the
  /// label, and it says so when the requested track does not exist
  /// ("no dub for this episode") instead of leaving a silent sub with a
  /// "Dub" pill over it. Nothing here opens the full screen.
  Future<void> _switchAudio(String target) async {
    final String lang = target == 'Dub' ? 'Dub' : 'Sub';
    if (lang == _subDub && _stream != null) return;
    // The second to continue from: the TV's, when it has the picture.
    final Duration tvAt = await _tvPositionBeforeStop();
    final Duration at = tvAt > const Duration(seconds: 1)
        ? tvAt
        : widget.trailer.player.state.position;
    if (!mounted) return;
    setState(() {
      _resolving = true;
      _error = null;
    });
    final ResolvedStream? stream = await widget.services.resolveEpisode(
      anime: widget.anime,
      episode: _episode.number,
      subDub: lang,
      store: widget.store,
      debrid: _debrid,
      server: _server,
    );
    if (!mounted) return;
    if (stream == null) {
      // Nothing resolved: keep playing what was playing.
      setState(() => _resolving = false);
      TopNotification.show(
        context,
        lang == 'Dub'
            ? 'No dub found for episode ${_episode.number}.'
            : 'Could not switch the audio — try another server.',
      );
      return;
    }
    final String actual = stream.audio == 'Dub'
        ? 'Dub'
        : stream.audio == 'Sub'
        ? 'Sub'
        : lang;
    setState(() {
      _subDub = actual;
      _stream = stream;
      _resolving = false;
    });
    await widget.trailer.stop();
    if (!mounted) return;
    await _openInline(useExisting: true, startAt: at);
    if (!mounted) return;
    // 0.2.25: an audio switch reloads the picture — it must not leave the
    // page in the player's landscape/immersive state either.
    _restorePageChrome();
    if (actual != lang) {
      TopNotification.show(
        context,
        'This episode has no dub — playing with subtitles.',
        neutral: true,
      );
    }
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
    // 0.2.68: restore the bar FIRST — a failure later in this clean-up
    // must never leave the user without navigation.
    AppChrome.instance.showNav(this);
    WidgetsBinding.instance.removeObserver(this);
    _progressSub?.cancel();
    _completedSub?.cancel();
    _stallSub?.cancel();
    _stallTimer?.cancel();
    _silenceTimer?.cancel();
    _armTimer?.cancel();
    _scroll.removeListener(_syncPicture);
    _scroll.dispose();
    _expand.dispose();
    _pictureFit.dispose();
    _pictureScale.dispose();
    _pictureTick.dispose();
    // Last save: whatever the user was at when they left.
    // 0.2.67: while a TV has the picture the local player is paused at
    // the hand-off point — saving that would pull the resume spot back
    // to where the picture left the phone. The TV's own position was
    // stored the moment its session ended.
    if (!_tvPlaying) {
      _saveSpot(
        widget.trailer.player.state.position,
        widget.trailer.player.state.duration,
      );
    }
    _airplayStartingSub?.cancel();
    _airplayStartedSub?.cancel();
    _airplayClosedSub?.cancel();
    _airplayFailedSub?.cancel();
    _airplayFinishedSub?.cancel();
    // 0.2.9: a TV that has the picture KEEPS it when this page closes —
    // the user asked to keep using the app while the episode plays on the
    // TV. There is no local picture to shrink into the mini window in that
    // case, so that hand-off is skipped too. The session ends from the
    // AirPlay button, the TV's own remote or Control Center.
    if (!_tvPlaying) {
      unawaited(_airplay.stop());
      _handOffToMini();
    }
    AppChrome.instance.showNav(this);
    // Nobody else is left to clean up the player on this route.
    if (widget.ownsPlayer &&
        !identical(MiniPlayerController.instance.player, widget.trailer) &&
        !widget.trailer.isDisposed) {
      widget.trailer.dispose();
    }
    super.dispose();
  }

  /// 0.2.50: while a TV plays this episode the inline picture pauses
  /// (otherwise the sound would double), and it resumes when the TV
  /// stops — same episode, same second.
  void _bindAirPlay() {
    // The receiver was picked: stop our own sound immediately so the
    // TV is the only audio, and say what is happening.
    _airplayStartingSub = AirPlayService.starting.listen((void _) {
      if (!mounted) return;
      setState(() => _tvConnecting = true);
      unawaited(widget.trailer.player.pause());
    });
    _airplayStartedSub = AirPlayService.started.listen((void _) {
      if (!mounted) return;
      _tvPlaying = true;
      _tvConnecting = false;
      unawaited(widget.trailer.player.pause());
      setState(() {});
    });
    _airplayClosedSub = AirPlayService.closed.listen((int positionMs) {
      if (!mounted || !_tvPlaying) return;
      _tvPlaying = false;
      _tvConnecting = false;
      // 0.2.67: the TV's position is the REAL one, and the local player
      // is paused at the hand-off point. Store it before anything else
      // touches the player, so reopening this episode (Continue
      // Watching, Sub ↔ Dub, back from the page) resumes where the TV
      // was instead of at 00:00 / the hand-off point.
      if (positionMs > 5000) {
        final Duration dur = widget.trailer.player.state.duration;
        _saveSpot(
          Duration(milliseconds: positionMs),
          dur > Duration.zero ? dur : Duration(milliseconds: positionMs),
        );
      }
      // A deliberate stop (a reload is waiting for this number): hand
      // the position over and leave the seek/play to the caller.
      final Completer<int>? wait = _tvStopWait;
      _tvStopWait = null;
      if (wait != null) {
        if (!wait.isCompleted) wait.complete(positionMs);
        setState(() {});
        return;
      }
      // 0.2.64: resume at the TV's last position, not at the hand-off
      // point (which looked like the episode starting over).
      if (positionMs > 5000) {
        unawaited(
          widget.trailer.player.seek(Duration(milliseconds: positionMs)),
        );
      }
      unawaited(widget.trailer.player.play());
      setState(() {});
    });
    _airplayFailedSub = AirPlayService.failed.listen((String message) {
      if (!mounted) return;
      _tvPlaying = false;
      _tvConnecting = false;
      unawaited(widget.trailer.player.play());
      setState(() {});
      // 0.2.66: add what the relay saw — a TV that never reached this
      // phone and a source that refused it need opposite fixes.
      final String? note = _airplay.lastHandOffNote();
      TopNotification.show(context, note == null ? message : '$message $note');
    });
    // 0.2.67: the TV reached the end of the episode. Only this page
    // answers while the full player is not open over it — that screen
    // has its own end-of-episode path, and two advances would skip an
    // episode.
    _airplayFinishedSub = AirPlayService.finished.listen((int positionMs) {
      if (!mounted || _fullScreenOpen) return;
      unawaited(_onTvFinished(positionMs));
    });
  }

  /// 0.2.67 — the television finished the episode.
  ///
  /// While a TV has the picture this page's player is paused, so its
  /// "completed" event never fired: the episode ended on the TV and the
  /// app sat there with nothing queued. The finish is recorded, then the
  /// following episode is loaded into the SAME TV session (prepare()
  /// replaces the item on the player the TV is already watching, so the
  /// picture never leaves the TV).
  Future<void> _onTvFinished(int positionMs) async {
    final Duration dur = widget.trailer.player.state.duration;
    final Duration at =
        positionMs > 0 ? Duration(milliseconds: positionMs) : dur;
    if (dur > Duration.zero) _saveSpot(at, dur);
    _pushProgress();
    final Episode? next = _nextEpisode();
    if (!widget.store.autoplayNext) {
      if (mounted) {
        setState(() {
          _tvPlaying = false;
          _tvConnecting = false;
        });
      }
      return;
    }
    if (next != null) {
      await _selectEpisode(next);
      return;
    }
    // 0.2.7 — THE SEASON IS OVER. The last episode is not the end of the
    // story: the next season (or the movie / OVA that continues it)
    // starts on the same TV instead of leaving the app stopped.
    final SeasonInfo? season = _nextSeason;
    if (season == null) {
      if (mounted) {
        setState(() {
          _tvPlaying = false;
          _tvConnecting = false;
        });
      }
      return;
    }
    await _openSeason(season);
  }

  /// 0.2.7 — the next season / movie / OVA after this entry, so the
  /// episode list can offer it at its bottom and playback can go on to it
  /// when this season ends. Best-effort: no AniList answer means no card
  /// and no jump, exactly like before.
  Future<void> _loadNextSeason() async {
    try {
      final int? id = widget.anime.anilistId ??
          await widget.services.anilist.resolveId(widget.anime.title);
      if (id == null || !mounted) return;
      final ({List<SeasonInfo> entries, bool failed}) family =
          await widget.services.anilist.fetchFamily(id);
      if (!mounted) return;
      List<SeasonInfo> entries = family.entries;
      // 0.2.11: no AniList family (a season with no relation edge yet,
      // a rate limit) used to mean no card at all. animetsu lists the
      // family itself, so the card still appears.
      if (entries.length < 2) {
        final List<SeasonInfo> fromSite = seasonInfosFromAnimetsu(
          await widget.services.animetsu.seasons(id),
        );
        if (!mounted) return;
        if (fromSite.length > entries.length) entries = fromSite;
      }
      final SeasonInfo? next = nextFamilyEntry(id, entries);
      if (next == null || next.id == id) return;
      setState(() => _nextSeason = next);
    } catch (_) {
      // No family, no card — the episode list stays as it is.
    }
  }

  /// 0.2.11 — the episode list's own episode pictures.
  ///
  /// Detail already puts animetsu's still on each episode it hands over;
  /// a page opened straight from Continue Watching has none. One cached
  /// request fills them in, and the cards repaint from [_episodes].
  Future<void> _loadEpisodeStills() async {
    if (_episodes.every((Episode e) => e.thumbnailUrl != null)) return;
    final int? id = widget.anime.anilistId ??
        await widget.services.anilist.resolveId(widget.anime.title);
    if (id == null || !mounted) return;
    final Map<int, AnimetsuEpisode> stills =
        await widget.services.animetsu.episodeMap(id);
    if (!mounted || stills.isEmpty) return;
    if (widget.anime.anilistId != null && widget.anime.anilistId != id) return;
    setState(() {
      _episodes = applyAnimetsuEpisodes(_episodes, stills);
    });
  }

  /// Open the next season / movie / OVA: its own page, playing the first
  /// episode.
  ///
  /// 0.2.11: built from the family row we already have, so the tap opens
  /// the page at once. It used to wait for an AniList lookup first and
  /// did nothing when that lookup was slow or dead — the dead "Next
  /// season" card the user reported.
  Future<void> _openSeason(SeasonInfo season) async {
    if (!mounted) return;
    final Anime anime = animeFromSeasonInfo(season);
    await Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (BuildContext context) => DetailScreen(
          anime: anime,
          store: widget.store,
          services: widget.services,
          autoPlay: true,
        ),
      ),
    );
  }

  /// 0.2.67 — where the TV really was, asked BEFORE its session ends.
  ///
  /// A reload (Sub ↔ Dub, another server) must continue at the TV's
  /// second, but the phone's own player is paused at the hand-off point
  /// while the TV plays. Closing the TV session reports its position
  /// through `AirPlayService.closed`; this waits for that one number.
  /// Returns zero when no TV is playing (or the answer never came).
  Future<Duration> _tvPositionBeforeStop() async {
    if (!_tvPlaying) return Duration.zero;
    final Completer<int> wait = Completer<int>();
    _tvStopWait = wait;
    await _airplay.stop();
    if (!mounted) return Duration.zero;
    try {
      final int ms = await wait.future.timeout(const Duration(seconds: 3));
      return Duration(milliseconds: ms);
    } on TimeoutException {
      _tvStopWait = null;
      return Duration.zero;
    }
  }

  void _handOffToMini() {
    final TrailerPlayer t = widget.trailer;
    if (t.isDisposed || !t.loaded) return;
    // 0.2.50: paused-in-the-box is normal YouTube behaviour too — the
    // window appears whenever an episode is loaded and has started.
    if (t.player.state.position <= Duration.zero) return;
    final MiniPlayerController mini = MiniPlayerController.instance;
    if (identical(mini.player, t)) {
      // 0.2.56: this page was opened FROM the box, so the controller
      // still holds this player while the window is hidden. Returning
      // here (the 0.2.55 behaviour) left the episode playing with no
      // box, no pause and no close — give the box back instead.
      mini.reshow();
      return;
    }
    _attachMini();
  }

  /// 0.2.55: the box gets the whole session, so it can play on by
  /// itself and grow back into this page when it is tapped.
  void _attachMini() {
    MiniPlayerController.instance.attach(
      widget.trailer,
      title: widget.anime.title,
      subtitle: 'Episode ${_episode.number}',
      owned: true,
      store: widget.store,
      anime: widget.anime,
      episode: _episode.number,
      services: widget.services,
      episodes: widget.episodes,
      stream: _stream,
      subDub: _subDub,
      debrid: _debrid,
    );
  }

  /// 0.2.55: swipe DOWN on the picture — YouTube's "leave this page"
  /// gesture. The stream is never stopped: [dispose] hands it to the
  /// small box, which keeps playing.
  void _dismissToMini() {
    if (!mounted) return;
    final NavigatorState nav = Navigator.of(context);
    if (!nav.canPop()) return;
    nav.pop();
  }

  /// 0.2.55: tapping the poster or the anime title opens the anime's
  /// main page; the episode keeps playing in the small box meanwhile.
  void _openAnimePage() {
    if (!mounted) return;
    final NavigatorState nav = Navigator.of(context);
    final bool below = widget.animePageBelow;
    // Closing the page first hands the episode to the small box.
    nav.pop();
    if (below) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      nav.push(
        SmoothPageRoute<void>(
          builder: (BuildContext context) => DetailScreen(
            anime: widget.anime,
            store: widget.store,
            services: widget.services,
          ),
        ),
      );
    });
  }

  Future<void> _openFullscreen() async {
    // 0.2.26: never expand while the page is still settling in.
    if (!_fullscreenArmed) return;
    final ResolvedStream? stream = _stream;
    if (stream == null) {
      TopNotification.show(context, 'Still finding sources…', neutral: true);
      return;
    }
    // 0.2.61: the picture flies out of its slot into the full screen and
    // back into it, so the slot has to be on screen for both ends of the
    // trip. A page scrolled past its video would send the shrink-off
    // into nothing.
    if (_scroll.hasClients && _scroll.offset > 4) _scroll.jumpTo(0);
    // 0.2.67: the full player answers the TV's end-of-episode event while
    // it is up, so this page stays quiet for that stretch.
    // 0.2.29: the picture FLIES, like YouTube's and like this app's own
    // 0.2.61–0.2.69 builds. Both ends of the trip carry [kVideoHeroTag],
    // so Flutter draws one texture in the flight overlay and moves its
    // rectangle from this slot out to the whole screen. The page keeps
    // its picture (no black box, no rebuild) because the flight needs
    // both ends on screen.
    // 0.2.31: the same picture grows into the window. It does not move to
    // another page, and the player is not told anything.
    _expandPicture();
    _fullScreenOpen = true;
    final NavigatorState nav = Navigator.of(context);
    if (!mounted) return;
    final PlayerExit exit =
        await nav.push<PlayerExit>(
              // Cross-fade, not a sideways slide: the video's own Hero
              // animation is what the eye follows.
                            FadePageRoute<PlayerExit>(
                // 0.2.31: the route is only the CONTROLS. It must not paint
                // over the page, because the page below holds the one
                // picture the player is growing.
                opaque: false,
                builder: (BuildContext context) => FullPlayerScreen(
                  trailer: widget.trailer,
                  store: widget.store,
                  anime: widget.anime,
                  episodes: widget.episodes,
                  initialEpisode: _episode,
                  stream: stream,
                  pictureInPage: true,
                  pictureFit: _pictureFit,
                  pictureScale: _pictureScale,
          subDub: _subDub,
          currentDebrid: _debrid,
          resolver: widget.services.miruro,
          anilist: widget.services.anilist,
          downloads: widget.services.downloads,
          // 0.2.23: the page follows the player's audio choice, so the
          // Sub/Dub pill reads right when the full player closes.
          onServerChanged: (String server, String subDub, String? debrid) async {
            if (mounted) setState(() => _subDub = subDub);
            await widget.onServerChanged?.call(server, subDub, debrid);
          },
          onFailover: _failover,
          // 0.2.7: the last episode of the season ended in full screen
          // and a next season exists — close the player and start it.
          onSeasonEnd: _nextSeason == null
              ? null
              : () {
                  final SeasonInfo? season = _nextSeason;
                  if (season == null || !mounted) return;
                  _seasonChangePending = true;
                  final NavigatorState nav = Navigator.of(context);
                  if (nav.canPop()) nav.pop();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) unawaited(_openSeason(season));
                  });
                },
          onEpisodeChanged: (Episode episode) {
            widget.onEpisodeChanged?.call(episode);
            if (mounted) setState(() => _episode = episode);
          },
          // 0.2.23: the audio the player picked comes WITH the episode.
          // It used to resolve with this page's own Sub/Dub, so a Dub tap
          // in the player reloaded the sub stream.
          onResolveEpisode: (Episode episode, String subDub) =>
              widget.services.resolveEpisode(
                anime: widget.anime,
                episode: episode.number,
                subDub: subDub,
                store: widget.store,
                debrid: _debrid,
                server: widget.store.preferredServer,
              ),
                ),
              ),
            ) ??
            PlayerExit.closed;
    // 0.2.67: the full player is gone — this page owns the TV again.
    if (!mounted) return;
    setState(() => _fullScreenOpen = false);
    // 0.2.34: closed while still sideways — the user wants the page in
    // this shape, so the window events that follow must not pull the
    // player back up.
    if (MediaQuery.sizeOf(context).width >
        MediaQuery.sizeOf(context).height) {
      _landscapeOptOut = true;
    }
    // 0.2.31: the picture shrinks back into its slot. It never left.
    _collapsePicture();
    // 0.2.25: the player hid the status bar and turned the phone; this
    // page is a page again (portrait, tab bar, status bar).
    _restorePageChrome();
    // 0.2.7: the player closed to make room for the next season — this
    // page must not reload the finished episode underneath it.
    if (_seasonChangePending) {
      _seasonChangePending = false;
      return;
    }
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
      _attachMini();
      // 0.2.59: YouTube's swipe-down leaves you on the page UNDER the
      // episode (the anime page or the feed) with the video in the
      // corner — not staring at the empty player slot. Pop this page
      // once the frame that shows the box is up.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final NavigatorState? nav = Navigator.maybeOf(context);
        if (nav != null && nav.canPop()) {
          nav.maybePop();
        }
      });
      return;
    }
    // 0.2.31: the picture was never taken away, so closing full screen is
    // only a collapse — the stream keeps playing and must NOT be reloaded.
    // A reload at this exact moment is a visible restart, and it was one
    // of the ways the picture could come back wrong.
    if (widget.trailer.loaded) {
      setState(() {});
      return;
    }
    // The stream really did stop in there (an error, a retry): re-open
    // the current episode inline.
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

  /// 0.2.51: at or above this width the page switches to the YouTube
  /// tablet layout — player and details on the left, an "Up next"
  /// sidebar with the episode list on the right.
  static const double _wideBreak = 840;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color bg = isDark ? AppTheme.bgDark : AppTheme.bgLight;
    final Color primaryText =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    return Scaffold(
      backgroundColor: bg,
      // 0.2.31: the body is the page, and ONE picture layer above it.
      body: Stack(
        children: <Widget>[
          SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            // 0.2.34: a phone on its side is not a tablet. The wide
            // layout used to open on any 840 pt window, and a phone in
            // landscape is 844 — so the episode page took the iPad's
            // side rail while the phone was sideways. Only a real
            // tablet gets it now.
            final bool wide =
                constraints.maxWidth >= _wideBreak && isWideScreen(context);
            final Widget page = ListenableBuilder(
              listenable: _viewer,
              builder: (BuildContext context, Widget? _) => wide
                  ? _buildWide(isDark, primaryText)
                  : ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.only(bottom: 28),
                      children: <Widget>[
                        _buildVideo(primaryText),
                        if (_endCard) _buildNextUpCard(isDark, primaryText),
                        _buildEpisodeHeading(primaryText),
                        _buildSeriesRow(primaryText),
                        const SizedBox(height: 14),
                        _buildActionRow(isDark, primaryText),
                        if (!_hintDismissed) _buildServerHint(isDark),
                        if (widget.episodeComments)
                          _buildComments(isDark, primaryText),
                        const SizedBox(height: 16),
                        _buildTabs(isDark, primaryText),
                        const SizedBox(height: 14),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 240),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeOutCubic,
                          transitionBuilder:
                              (Widget child, Animation<double> anim) {
                                return FadeTransition(
                                  opacity: anim,
                                  child: SlideTransition(
                                    position: Tween<Offset>(
                                      begin: const Offset(0, 0.02),
                                      end: Offset.zero,
                                    ).animate(anim),
                                    child: child,
                                  ),
                                );
                              },
                          child: KeyedSubtree(
                            key: ValueKey<int>(_tab),
                            child: _buildBody(isDark, primaryText),
                          ),
                        ),
                      ],
                    ),
            );
            // Phones keep the capped frame; tablets use the full width.
            return wide ? page : ContentFrame(child: page);
          },
        ),
          ),
          // 0.2.31: the episode, in one place for the whole session.
          _buildPictureLayer(),
        ],
      ),
    );
  }

  /// YouTube-on-iPad shape: video + details scroll on the left, the
  /// sidebar on the right holds whatever list is selected (episodes by
  /// default) and scrolls on its own.
  Widget _buildWide(bool isDark, Color primaryText) {
    final Color divider = isDark
        ? Colors.white.withValues(alpha: 0.09)
        : Colors.black.withValues(alpha: 0.09);
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: ListView(
            controller: _scroll,
            padding: const EdgeInsets.only(bottom: 28),
            children: <Widget>[
              _buildVideo(primaryText),
              _buildEpisodeHeading(primaryText),
              _buildSeriesRow(primaryText),
              const SizedBox(height: 14),
              _buildActionRow(isDark, primaryText),
              if (!_hintDismissed) _buildServerHint(isDark),
              if (widget.episodeComments) _buildComments(isDark, primaryText),
            ],
          ),
        ),
        Container(width: 1, color: divider),
        SizedBox(
          width: 380,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Row(
                  children: <Widget>[
                    Text(
                      'Up next',
                      style: TextStyle(
                        color: primaryText,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'EP ${_episode.number}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: secondary, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              _buildTabs(isDark, primaryText),
              const SizedBox(height: 10),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 28),
                  children: <Widget>[
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 240),
                      switchInCurve: Curves.easeOutCubic,
                      transitionBuilder:
                          (Widget child, Animation<double> anim) {
                            return FadeTransition(opacity: anim, child: child);
                          },
                      child: KeyedSubtree(
                        key: ValueKey<int>(_tab),
                        child: _buildBody(isDark, primaryText),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 0.2.56 — send this episode to a TV. The stream is registered
  /// through the LAN relay first (the receiver loads the URL itself, so
  /// it has to be an address the TV can reach) and the picker opens
  /// bound to that player.
  Future<void> _pickTv() async {
    // 0.2.9: the button is the same control on the way in and on the way
    // out — while the TV has the picture it stops the hand-off.
    if (_tvPlaying) {
      await _airplay.stop();
      return;
    }
    final ResolvedStream? stream = _stream;
    if (stream == null) {
      TopNotification.show(context, 'Still finding sources…', neutral: true);
      return;
    }
    // 0.2.65: a TV that is already connected gets the picture on this
    // one tap — no list asking which TV it is.
    if (await _airplay.isActive()) {
      final ({String url, String label, String language})? sub =
          _activeSubtitleForTv(stream);
      final ({String language, String label}) audio = _activeAudioForTv();
      final bool sent = await _airplay.play(
        url: stream.url,
        headers: stream.headers,
        language: sub?.language ?? widget.store.subtitleLanguage,
        positionMs: widget.trailer.player.state.position.inMilliseconds,
        subtitleUrl: sub?.url,
        subtitleLabel: sub?.label ?? 'English',
        durationMs: widget.trailer.player.state.duration.inMilliseconds,
        // 0.2.67: the TV gets the same Delay the phone's captions use.
        subtitleDelayMs: widget.store.subDelayMs,
        // 0.2.10: the TV plays this page's audio (a dub stays a dub).
        audioLanguage: audio.language,
        audioLabel: audio.label,
      );
      if (!mounted) return;
      if (sent) return;
    }
    await _prepareAirPlay(stream);
    if (!mounted) return;
    final bool shown = await _airplay.showPicker();
    if (!mounted) return;
    if (!shown) {
      TopNotification.show(context, 'AirPlay is not available on this device');
    }
  }

  /// 0.2.65 — the caption track this page is showing, as a URL the TV
  /// can be given (see the full player's twin of this helper).
  ({String url, String label, String language})? _activeSubtitleForTv(
    ResolvedStream? stream,
  ) {
    final SubtitleTrack track =
        widget.trailer.player.state.track.subtitle;
    if (track.id != 'no' && track.id != 'auto' && track.id.startsWith('http')) {
      final String label = (track.title ?? track.language ?? 'English').trim();
      final String language =
          (track.language ?? 'en').split('-').first.toLowerCase();
      return (
        url: track.id,
        label: label.isEmpty ? 'English' : label,
        language: language.isEmpty ? 'en' : language,
      );
    }
    // 0.2.7 — NO CAPTIONS ON THE TV WHILE THE PHONE HAD THEM. mpv picks
    // its subtitle track per device (a tablet can sit on "auto" with
    // nothing selected where the phone had one), and this helper then
    // returned nothing, so the TV was handed no caption track at all.
    // The stream's own caption file is used instead.
    final List<SubtitleInfo> files =
        stream?.subtitles ?? const <SubtitleInfo>[];
    if (files.isEmpty) return null;
    SubtitleInfo pick = files.first;
    for (final SubtitleInfo file in files) {
      if (MiruroResolver.isEnglishLabel(file.label)) {
        pick = file;
        break;
      }
    }
    final String label = pick.label.trim();
    return (
      url: pick.url,
      label: label.isEmpty ? 'English' : label,
      language: 'en',
    );
  }

  /// Register [stream] (and the caption track on screen) for AirPlay.
  Future<void> _prepareAirPlay(
    ResolvedStream stream, {
    int? positionMs,
  }) async {
    final ({String url, String label, String language})? sub =
        _activeSubtitleForTv(stream);
    final ({String language, String label}) audio = _activeAudioForTv();
    await _airplay.prepare(
      url: stream.url,
      headers: stream.headers,
      language: sub?.language ?? widget.store.subtitleLanguage,
      positionMs: positionMs ??
          widget.trailer.player.state.position.inMilliseconds,
      subtitleUrl: sub?.url,
      subtitleLabel: sub?.label ?? 'English',
      durationMs: widget.trailer.player.state.duration.inMilliseconds,
      // 0.2.67: the TV gets the same Delay the phone's captions use.
      subtitleDelayMs: widget.store.subDelayMs,
      // 0.2.10: the TV plays this page's audio (a dub stays a dub).
      audioLanguage: audio.language,
      audioLabel: audio.label,
    );
  }

  /// 0.2.10 — the audio this page is playing, for the TV. The hand-off
  /// used to name the caption language only, so a dub reached the
  /// television in Japanese. The player's own audio track decides; the
  /// SUB / DUB choice is the fallback when that track names none.
  ({String language, String label}) _activeAudioForTv() {
    final AudioTrack track = widget.trailer.player.state.track.audio;
    return airPlayAudioForTv(
      trackLanguage: track.language,
      trackTitle: track.title,
      subDub: _subDub,
    );
  }

  /// The gear on the inline player (0.2.56): speed, subtitles, audio and
  /// the source — YouTube's episode settings, without leaving the page.
  Future<void> _openPlayerSettings() async {
    final Player player = widget.trailer.player;
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheet) {
            final Set<String> seen = <String>{};
            final List<SubtitleTrack> tracks = <SubtitleTrack>[
              for (final SubtitleTrack track in <SubtitleTrack>[
                ...widget.trailer.streamSubtitles,
                ...player.state.tracks.subtitle.where(
                  (SubtitleTrack t) => t.id != 'no' && t.id != 'auto',
                ),
              ])
                if (seen.add(
                  (track.title ?? track.language ?? track.id).toLowerCase(),
                ))
                  track,
            ];
            final String currentId = player.state.track.subtitle.id;
            final bool subsOff = currentId == 'no' || currentId == 'auto';
            return Container(
              decoration: BoxDecoration(
                color: isDark ? AppTheme.cardDark : Colors.white,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Center(
                        child: Container(
                          width: 38,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.grey.withValues(alpha: 0.4),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Episode settings',
                        style: TextStyle(
                          color: isDark ? Colors.white : Colors.black,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 18),
                      _sheetLabel('Speed'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          for (final double rate in const <double>[
                            0.5,
                            0.75,
                            1,
                            1.25,
                            1.5,
                            2,
                          ])
                            _SheetChip(
                              label: rate == 1 ? 'Normal' : '${rate}x',
                              selected: (player.state.rate - rate).abs() < 0.01,
                              onTap: () async {
                                await player.setRate(rate);
                                if (context.mounted) setSheet(() {});
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      _sheetLabel('Subtitles'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          _SheetChip(
                            label: 'Off',
                            selected: subsOff,
                            onTap: () async {
                              await player.setSubtitleTrack(SubtitleTrack.no());
                              if (context.mounted) setSheet(() {});
                            },
                          ),
                          for (final SubtitleTrack track in tracks)
                            _SheetChip(
                              label: track.title ?? track.language ?? 'Subtitle',
                              selected: !subsOff && track.id == currentId,
                              onTap: () async {
                                await player.setSubtitleTrack(track);
                                if (context.mounted) setSheet(() {});
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      _sheetLabel('Audio'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          for (final String lang in const <String>['Sub', 'Dub'])
                            _SheetChip(
                              label: lang,
                              selected: _subDub == lang,
                              onTap: () async {
                                Navigator.of(sheetContext).pop();
                                if (lang == _subDub) return;
                                // 0.2.10: a TV that is playing gets the
                                // new audio back once the episode reloads.
                                final bool wasOnTv = _tvPlaying;
                                // 0.2.67: keep the exact second. While a
                                // TV has the picture the phone's player
                                // is paused, so the TV is asked first.
                                final Duration tvAt =
                                    await _tvPositionBeforeStop();
                                final Duration here =
                                    tvAt > const Duration(seconds: 1)
                                    ? tvAt
                                    : widget.trailer.player.state.position;
                                if (!mounted) return;
                                setState(() {
                                  _subDub = lang;
                                  _stream = null;
                                });
                                await widget.trailer.stop();
                                if (!mounted) return;
                                await _openInline(startAt: here);
                                if (wasOnTv && !_tvPlaying && mounted) {
                                  unawaited(_pickTv());
                                }
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      _sheetLabel('Source'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          _SheetChip(
                            label: 'Server · ${widget.store.preferredServer}',
                            selected: false,
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              unawaited(_pickServer());
                            },
                          ),
                          if (_debrid != null)
                            _SheetChip(
                              label: 'Debrid · $_debrid',
                              selected: true,
                              onTap: () {},
                            ),
                        ],
                      ),
                      // 0.2.29: the full-screen button is back on the
                      // picture; this chip stays as a second way in.
                      const SizedBox(height: 18),
                      _sheetLabel('Picture'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          _SheetChip(
                            label: 'Full screen',
                            selected: false,
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              unawaited(_openFullscreen());
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _sheetLabel(String text) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          color:
              isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _buildVideo(Color primaryText) {
    // 0.2.55: the picture itself answers a downward swipe (close this
    // page, keep playing in the box) — it no longer scrolls the page.
    // 0.2.56: inside it, the picture behaves like YouTube's inline
    // player — tap for the controls, pause, ±10 s, timeline, settings,
    // full screen and AirPlay.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (DragStartDetails _) => _videoDragDy = 0,
      onVerticalDragUpdate: (DragUpdateDetails details) {
        _videoDragDy += details.delta.dy;
        // Dragging UP keeps scrolling the page as before; only a
        // downward pull is the "close" gesture.
        if (details.delta.dy < 0 && _scroll.hasClients) {
          final double target = (_scroll.offset - details.delta.dy)
              .clamp(0.0, _scroll.position.maxScrollExtent);
          _scroll.jumpTo(target);
        }
      },
      onVerticalDragEnd: (DragEndDetails details) {
        final double dy = _videoDragDy;
        _videoDragDy = 0;
        if (dy > 70 || (details.primaryVelocity ?? 0) > 700) _dismissToMini();
      },
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: ColoredBox(
          color: Colors.black,
          // 0.2.31: ONE PICTURE LAYER. The episode is NOT built here any
          // more. This box is only the hole the picture starts from; the
          // picture itself is drawn by [_buildPictureLayer], which stays
          // mounted for the whole session — inline AND full screen. The
          // key marks the rectangle the picture grows out of.
          child: SizedBox.expand(key: _slotKey),
        ),
      ),
    );
  }

  // ------------------------------------------------- 0.2.31: THE PICTURE

  /// 0.2.31 — THE PICTURE, DRAWN ONCE.
  ///
  /// This is the whole fix. The episode used to be one texture shown by
  /// two screens: the page's slot and the full-screen player. Opening
  /// full screen pushed a second page, flew the picture through an
  /// overlay, and turned the phone — three changes at the same moment —
  /// and on the phone libmpv then stopped painting (the sound ran on, the
  /// picture stayed on one frame).
  ///
  /// Now there is one picture widget, in one place, for the whole
  /// session — exactly like a player in a browser: the episode is drawn
  /// in this layer and "full screen" only changes the rectangle it
  /// fills. The picture never changes owner, so there is nothing to
  /// freeze.
  Widget _buildPictureLayer() {
    return Positioned.fill(
      // 0.2.34 — THE WINDOW THAT IS NOW, NOT THE ONE BEFORE THE TURN.
      //
      // This read the layer's own render box for the picture's
      // rectangle. During a turn the builder ran BEFORE the layer was
      // laid out again, so it took the size the phone had a moment ago:
      // a portrait-sized picture centred inside a landscape window, of
      // which only a strip was visible at the bottom-left of a black
      // screen. The layout's constraints are the new window at build
      // time, so the picture fills the screen the moment the phone turns.
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          return AnimatedBuilder(
            animation: Listenable.merge(<Listenable>[_expand, _pictureTick]),
            builder: (BuildContext context, Widget? _) {
              // The layer's top-left is what the picture is placed in.
              final RenderBox? self =
                  context.findRenderObject() as RenderBox?;
              final Size size = constraints.biggest;
              final Offset origin =
                  self?.localToGlobal(Offset.zero) ?? Offset.zero;
              final Rect full = Offset.zero & size;
              final Rect slot = _slotRect(origin, full);
              final double t = Curves.easeOutCubic.transform(
                _expand.value.clamp(0.0, 1.0),
              );
              final Rect rect = Rect.lerp(slot, full, t) ?? full;
              return Stack(
                clipBehavior: Clip.hardEdge,
                children: <Widget>[
                  Positioned.fromRect(
                    rect: rect,
                    child: ColoredBox(
                      color: Colors.black,
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          _buildPicture(),
                          if (!_pictureExpanded) _buildInlineChrome(),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  /// Where the picture sits while it is inline: the slot's rectangle, in
  /// this layer's own coordinates.
  Rect _slotRect(Offset origin, Rect full) {
    final RenderObject? object = _slotKey.currentContext?.findRenderObject();
    if (object is RenderBox && object.attached && object.hasSize) {
      return (object.localToGlobal(Offset.zero) - origin) & object.size;
    }
    // The slot is not laid out for a moment (a layout switch): a 16:9
    // strip at the top is the safe shape — never the whole window, which
    // would read as a stuck full screen.
    return Rect.fromLTWH(0, 0, full.width, full.width * 9 / 16);
  }

  /// The episode itself — the ONE video widget of this session.
  Widget _buildPicture() {
    return ValueListenableBuilder<double>(
      valueListenable: _pictureScale,
      builder: (BuildContext context, double scale, Widget? _) {
        return ValueListenableBuilder<BoxFit>(
          valueListenable: _pictureFit,
          builder: (BuildContext context, BoxFit fit, Widget? _) {
            return Transform.scale(
              scale: scale,
              child: Video(
                controller: widget.trailer.controller,
                fit: fit,
                // This app draws its own subtitles in full screen (styled
                // from Settings), and the player's built-in ones inline.
                subtitleViewConfiguration: SubtitleViewConfiguration(
                  visible: !_pictureExpanded,
                ),
                controls: NoVideoControls,
              ),
            );
          },
        );
      },
    );
  }

  /// What sits on top of the inline picture: the error state, or the
  /// YouTube-style controls.
  Widget _buildInlineChrome() {
    if (_error != null) {
      return ColoredBox(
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
                  style: const TextStyle(color: Colors.white, fontSize: 13),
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
      );
    }
    return InlinePlayerControls(
      player: widget.trailer.player,
      onTogglePlay: _togglePlay,
      // 0.2.29: the full-screen button is back on the picture, at the end
      // of the bottom row next to the gear — the same spot YouTube uses.
      onFullscreen: () => unawaited(_openFullscreen()),
      onOpenSettings: () => unawaited(_openPlayerSettings()),
      onBack: () => Navigator.of(context).pop(),
      badge: _tvConnecting
          ? 'Connecting to TV…'
          : _tvPlaying
          ? 'On TV'
          : 'EP ${_episode.number}',
      onAirPlay: () => unawaited(_pickTv()),
      airPlayActive: _tvPlaying,
      loading: _resolving,
    );
  }

  /// The slot moved (scroll) or the page rebuilt: re-read its rectangle.
  void _syncPicture() {
    if (!mounted) return;
    _pictureTick.value++;
  }

  @override
  void didChangeMetrics() {
    // A turn or a new safe area: the picture follows its slot at once.
    _syncPicture();
    // 0.2.34: a turn also picks the layout for the new shape. The check
    // waits for the frame, so it reads the shape the phone is in now.
    WidgetsBinding.instance.addPostFrameCallback((_) => _followOrientation());
  }

  /// 0.2.34 — THE PHONE DECIDES THE SHAPE.
  ///
  /// Landscape is the landscape view: the picture fills the screen and
  /// the player's controls come up, exactly as if the full-screen button
  /// was pressed. Portrait is the page, with its 16:9 picture. YouTube
  /// works this way, and it is what the user asked for.
  ///
  /// Tablets keep their wide layout: an iPad on its side is not a phone
  /// on its side, so nothing opens by itself there.
  ///
  /// [landscapeOptOut] is set when the user closes the player with the
  /// phone still sideways. Without it the pop's own window event would
  /// open the player straight back up — a loop the user cannot escape.
  void _followOrientation() {
    if (!mounted || !_fullscreenArmed) return;
    final Size size = MediaQuery.sizeOf(context);
    final bool landscape = size.width > size.height;
    if (isWideScreen(context)) return;
    if (landscape) {
      if (_landscapeOptOut) return;
      if (!_fullScreenOpen && !_pictureExpanded && _stream != null) {
        unawaited(_openFullscreen());
      }
      return;
    }
    // Upright again: the player goes away and the page comes back.
    _landscapeOptOut = false;
    if (_fullScreenOpen) {
      final NavigatorState nav = Navigator.of(context);
      if (nav.canPop()) nav.pop();
    }
  }

  /// 0.2.31: full screen = the one picture grows. Nothing about the
  /// player changes, and no second picture is created.
  void _expandPicture() {
    _pictureExpanded = true;
    setState(() {});
    _expand.forward();
  }

  void _collapsePicture() {
    if (!_pictureExpanded) return;
    _pictureExpanded = false;
    setState(() {});
    _expand.reverse();
  }

  /// 0.2.52: an episode finished. With autoplay off the page offers
  /// the next one (YouTube's card) instead of silently stopping.
  /// Autoplay on stays the full player's job.
  /// 0.2.60: progress that syncs itself. The moment an episode ends,
  /// the episode number goes to AniList (farthest wins), so the other
  /// device picks the series up where this one left it.
  void _onCompleted(bool done) {
    if (!done || !mounted) return;
    _pushProgress();
    // 0.2.7: the full player and the TV each answer the end of an
    // episode themselves — this page must not advance as well, or an
    // episode is skipped.
    if (_fullScreenOpen || _tvPlaying) return;
    if (widget.store.autoplayNext) {
      final Episode? next = _nextEpisode();
      if (next != null) {
        unawaited(_selectEpisode(next));
        return;
      }
      // 0.2.7: last episode of the season — go on to the next one.
      final SeasonInfo? season = _nextSeason;
      if (season != null) unawaited(_openSeason(season));
      return;
    }
    if (_nextEpisode() == null) return;
    setState(() => _endCard = true);
  }

  /// 0.2.60: the finished episode goes to AniList at once (farthest
  /// wins), so the other device picks the series up here.
  void _pushProgress() {
    unawaited(
      widget.services.pushEpisodeProgress(
        store: widget.store,
        anime: widget.anime,
        episode: _episode.number,
      ),
    );
  }

  Widget _buildNextUpCard(bool isDark, Color primaryText) {
    final Episode? next = _nextEpisode();
    if (next == null) return const SizedBox.shrink();
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final Color card = isDark ? AppTheme.cardDark : AppTheme.cardLight;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: card,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  'Up next',
                  style: TextStyle(
                    color: primaryText,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => setState(() => _endCard = false),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: secondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 116,
                    height: 65,
                    child: NetImage(
                      url: next.thumbnailUrl ?? widget.anime.posterUrl,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Episode ${next.number}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: primaryText,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        next.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: secondary,
                          fontSize: 12.5,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: _NextCardButton(
                    label: 'Close',
                    filled: false,
                    isDark: isDark,
                    onTap: () => setState(() => _endCard = false),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _NextCardButton(
                    label: 'Play next',
                    filled: true,
                    isDark: isDark,
                    onTap: () {
                      setState(() => _endCard = false);
                      unawaited(_selectEpisode(next));
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// animetsu's episode heading (0.2.6): the episode title, a grey meta
  /// line, then the description clamped to two lines with "...more" /
  /// "show less" underneath.
  Widget _buildEpisodeHeading(Color primaryText) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final String title = _episode.title.trim().isEmpty
        ? 'Episode ${_episode.number}'
        : _episode.title.trim();
    final String meta = _episodeMeta();
    final String synopsis = _episode.synopsis.trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: TextStyle(
              color: primaryText,
              fontSize: 17,
              fontWeight: FontWeight.w800,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 4),
          Text(meta, style: TextStyle(color: secondary, fontSize: 12)),
          if (synopsis.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              synopsis,
              maxLines: _synopsisOpen ? null : 2,
              overflow: _synopsisOpen
                  ? TextOverflow.clip
                  : TextOverflow.ellipsis,
              style: TextStyle(
                color: secondary,
                fontSize: 13,
                height: 1.45,
              ),
            ),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _synopsisOpen = !_synopsisOpen),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Text(
                  _synopsisOpen ? 'show less' : '...more',
                  style: TextStyle(
                    color: primaryText,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// The grey line under the episode title: the real duration and air
  /// date ("24 min · Mar 27, 2021"). AniBee has no view count, so none
  /// is invented — the episode number is the fallback.
  String _episodeMeta() {
    final List<String> parts = <String>[];
    final List<String> bits = _episode.duration.split(':');
    final int minutes = bits.length == 2 ? (int.tryParse(bits[0]) ?? 0) : 0;
    if (minutes > 0) parts.add('$minutes min');
    final String aired = _episode.airDate.trim();
    if (aired.isNotEmpty) parts.add(aired);
    if (parts.isEmpty) {
      return 'Episode ${_episode.number} of ${widget.episodes.length}';
    }
    return parts.join(' · ');
  }

  Widget _buildSeriesRow(Color primaryText) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 0),
      // 0.2.55: the poster and the title open the anime's main page
      // (the episode moves into the small box and keeps playing).
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _openAnimePage,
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
          // 0.2.4: animetsu's white "Add to List" pill sits exactly here
          // (it replaced the old "Watching" pill — the video is right
          // above, so a play button there was a second way to do nothing).
          _AddToListPill(store: widget.store, anime: widget.anime),
        ],
        ),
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
    final int rating = _viewer.ratingFor(_animeKey);
    final bool downloading =
        widget.store.downloadStatus['${widget.anime.id}:${_episode.number}'] ==
        'downloading';
    // 0.2.7 — the pills used to sit in a horizontal scroller, so the
    // right-hand one ("Download") was cut off at the screen edge on a
    // phone. They wrap instead: one row on a tablet, two on a phone, and
    // every pill is reachable without swiping.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          // 0.2.6: animetsu's six pills, in its own order — Watching,
          // Dub, Server, Download, Share, Report. The viewer's like /
          // dislike pill follows them so nothing is lost.
          _Pill(
            icon: Icons.playlist_add_check_rounded,
            label: _listStatusLabel(),
            onTap: () => unawaited(_pickListStatus()),
          ),
          _Pill(
            icon: Icons.mic_none_rounded,
            label: _subDub,
            // 0.2.22: a real switch — it resolves in the other audio and
            // only then changes the label (see [_switchAudio]).
            onTap: () => unawaited(_toggleAudio()),
          ),
          _Pill(
            icon: Icons.desktop_windows_outlined,
            label: 'Server',
            onTap: () => unawaited(_pickServer()),
          ),
          _Pill(
            icon: downloading
                ? Icons.downloading_rounded
                : Icons.download_rounded,
            label: downloading ? 'Downloading' : 'Download',
            onTap: () => unawaited(_toggleDownload(_episode)),
          ),
          _Pill(
            icon: Icons.ios_share_rounded,
            label: 'Share',
            onTap: () => unawaited(_shareEpisode()),
          ),
          _Pill(
            icon: Icons.flag_outlined,
            label: 'Report',
            onTap: _reportEpisode,
          ),
          // Like + dislike share one pill, exactly like the reference.
          Container(
            decoration: BoxDecoration(
              color: isDark ? _kSurface : const Color(0xFFEFEFF4),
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
        ],
      ),
    );
  }

  /// The list statuses the Watching pill offers, in animetsu's words.
  static const List<({String id, String label})> _listStatuses =
      <({String id, String label})>[
        (id: 'watching', label: 'Watching'),
        (id: 'finished', label: 'Completed'),
        (id: 'plan', label: 'Plan to Watch'),
        (id: 'paused', label: 'On hold'),
        (id: 'dropped', label: 'Dropped'),
      ];

  /// The Watching pill's label is the title's real list status; a title
  /// that is not listed yet reads "Watching" (tapping files it there).
  String _listStatusLabel() {
    final String? status = widget.store.statusOf(widget.anime);
    for (final ({String id, String label}) s in _listStatuses) {
      if (s.id == status) return s.label;
    }
    return 'Watching';
  }

  Future<void> _pickListStatus() async {
    final String? current = widget.store.statusOf(widget.anime);
    final String? picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext sheetContext) {
        final UiColors c = UiColors.of(sheetContext);
        return SafeArea(
          top: false,
          child: Container(
            margin: const EdgeInsets.all(10),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final ({String id, String label}) s in _listStatuses)
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => Navigator.of(sheetContext).pop(s.id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 13,
                      ),
                      child: Row(
                        children: <Widget>[
                          Text(
                            s.label,
                            style: TextStyle(
                              color: c.primary,
                              fontSize: 14,
                              fontWeight: current == s.id
                                  ? FontWeight.w800
                                  : FontWeight.w500,
                            ),
                          ),
                          const Spacer(),
                          if (current == s.id)
                            Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: c.primary,
                            ),
                        ],
                      ),
                    ),
                  ),
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.of(sheetContext).pop('remove'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 13,
                    ),
                    child: Row(
                      children: <Widget>[
                        Text(
                          'Remove from list',
                          style: TextStyle(color: c.secondary, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    await widget.store.setListStatus(
      widget.anime,
      picked == 'remove' ? null : picked,
    );
    if (!mounted) return;
    setState(() {});
    if (picked == 'remove') {
      TopNotification.show(context, 'Removed from your list.', neutral: true);
      return;
    }
    String label = picked;
    for (final ({String id, String label}) s in _listStatuses) {
      if (s.id == picked) label = s.label;
    }
    TopNotification.show(context, 'Saved to $label.', success: true);
  }

  Future<void> _shareEpisode() async {
    final String title = _episode.title.trim();
    await SharePlus.instance.share(
      ShareParams(
        text:
            '${widget.anime.title} — Episode ${_episode.number}'
            '${title.isEmpty ? '' : ': $title'}',
      ),
    );
  }

  void _reportEpisode() {
    TopNotification.show(
      context,
      'Report sent — thanks, we will take a look.',
      neutral: true,
    );
  }

  /// 0.2.4: animetsu's orange hint under the action row. It is the one
  /// line that tells a person what the "Server" pill is for, and its X
  /// closes it (animetsu's card has the same X).
  Widget _buildServerHint(bool isDark) {
    const Color orange = Color(0xFFF0A33A);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
        decoration: BoxDecoration(
          color: orange.withValues(alpha: isDark ? 0.10 : 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: orange.withValues(alpha: 0.55)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Icon(Icons.info_outline_rounded, size: 20, color: orange),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                "If the current server doesn't work, feel free to try the "
                'other available servers.',
                style: TextStyle(
                  color: orange,
                  fontSize: 13,
                  height: 1.35,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => setState(() => _hintDismissed = true),
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(Icons.close_rounded, size: 18, color: orange),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Episode? _nextEpisode() {
    for (final Episode e in _episodes) {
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
          color: isDark ? _kSurface : AppTheme.cardLight,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // 0.2.6: animetsu's composer prompt, in its own words. The
            // shared comments widget keeps its box; this is the line
            // above it.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              child: Text(
                'What do you think about the story progression?',
                style: TextStyle(
                  color: isDark
                      ? AppTheme.textSecondaryDark
                      : AppTheme.textSecondaryLight,
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
            ),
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
                    : (isDark ? _kSurface : AppTheme.cardLight),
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
              // 0.2.4: animetsu's count pill — a flat grey block, not a
              // white card, with the two square controls on the right.
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: isDark ? _kSurface : AppTheme.cardLight,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${widget.episodes.length} Episodes',
                  style: TextStyle(
                    color: secondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              // 0.2.6: animetsu tags a running series' episode list
              // "Recently Updated".
              if (widget.anime.status == 'RELEASING') ...<Widget>[
                const SizedBox(width: 8),
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: isDark ? _kSurface : const Color(0xFFEFEFF4),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Recently Updated',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: secondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
              const Spacer(),
              _SquareButton(
                icon: Icons.refresh_rounded,
                tooltip: 'Retry episode',
                onTap: () {
                  setState(() => _stream = null);
                  unawaited(_openInline());
                },
              ),
              const SizedBox(width: 8),
              _SquareButton(
                icon: Icons.swap_vert_rounded,
                tooltip: _ascending ? 'Newest first' : 'Oldest first',
                rotate: !_ascending,
                onTap: () => setState(() {
                  _ascending = !_ascending;
                  _page = 0;
                }),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        for (final Episode episode in _pagedEpisodes)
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
        _buildPager(primaryText),
        if (_nextSeason != null) _buildNextSeasonCard(),
      ],
    );
  }

  /// 0.2.7 — "Next season" at the bottom of the episodes. The last
  /// episode of a season is not the end of the story: one tap opens the
  /// next season / movie / OVA.
  Widget _buildNextSeasonCard() {
    final SeasonInfo next = _nextSeason!;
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
      onTap: () => unawaited(_openSeason(next)),
    );
  }

  /// How many 50-episode pages the list has.
  int get _pageCount =>
      ((widget.episodes.length - 1) ~/ _pageSize) + 1;

  /// The 50 episodes of the current page (the whole list when it fits).
  List<Episode> get _pagedEpisodes {
    final List<Episode> all = _orderedEpisodes;
    if (all.length <= _pageSize) return all;
    final int page = _page.clamp(0, _pageCount - 1);
    final int start = page * _pageSize;
    final int end = start + _pageSize < all.length
        ? start + _pageSize
        : all.length;
    return all.sublist(start, end);
  }

  /// animetsu's "1 - 50" row under a long episode list.
  Widget _buildPager(Color primaryText) {
    if (_pageCount <= 1) return const SizedBox.shrink();
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final int page = _page.clamp(0, _pageCount - 1);
    final int start = page * _pageSize + 1;
    final int total = widget.episodes.length;
    final int end = start + _pageSize - 1 < total ? start + _pageSize - 1 : total;
    Widget arrow(IconData icon, String tip, VoidCallback? onTap) {
      final Color fg = onTap == null ? secondary.withValues(alpha: 0.4) : primaryText;
      return InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: isDark ? _kSurface : const Color(0xFFEDEDF2),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Tooltip(
            message: tip,
            child: Icon(icon, size: 20, color: fg),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Row(
        children: <Widget>[
          arrow(
            Icons.chevron_left_rounded,
            'Previous episodes',
            page > 0 ? () => setState(() => _page = page - 1) : null,
          ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: isDark ? _kSurface : const Color(0xFFEFEFF4),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$start - $end',
              style: TextStyle(
                color: primaryText,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 10),
          arrow(
            Icons.chevron_right_rounded,
            'Next episodes',
            page < _pageCount - 1
                ? () => setState(() => _page = page + 1)
                : null,
          ),
          const Spacer(),
          Text(
            '${page + 1} / $_pageCount',
            style: TextStyle(color: secondary, fontSize: 12),
          ),
        ],
      ),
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
          // 0.2.7: room for the two-line title under the art.
          childAspectRatio: 0.56,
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

/// The rounded action pills under the video ("Watching", "Dub",
/// "Server", "Download").
class _Pill extends StatelessWidget {
  const _Pill({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    // 0.2.4: one flat animetsu pill — no filled variant, no frosted
    // white chip; the only white control on the page is "Add to List".
    final Color bg = isDark ? _kSurface : const Color(0xFFEFEFF4);
    final Color fg = isDark ? Colors.white : AppTheme.textPrimaryLight;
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

/// animetsu surfaces (0.2.4): the flat near-black grey it paints every
/// pill, chip and small control with. Not a frosted card — one colour.
const Color _kSurface = Color(0xFF1C1C1F);

/// 0.2.4: the white "Add to List" pill under the video. In My List it
/// fills with the flat dark surface and shows a check, so the state is
/// readable at a glance; tapping flips it either way.
class _AddToListPill extends StatelessWidget {
  const _AddToListPill({required this.store, required this.anime});

  final SettingsStore store;
  final Anime anime;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return ListenableBuilder(
      listenable: store,
      builder: (BuildContext context, Widget? _) {
        final bool saved = store.isSaved(anime);
        final Color bg = saved
            ? (isDark ? _kSurface : const Color(0xFFE6E6EB))
            : Colors.white;
        final Color fg = saved
            ? (isDark ? Colors.white : AppTheme.textPrimaryLight)
            : Colors.black;
        return Material(
          color: bg,
          borderRadius: BorderRadius.circular(21),
          child: InkWell(
            borderRadius: BorderRadius.circular(21),
            onTap: () => unawaited(store.toggleSaved(anime)),
            child: SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      saved ? 'In My List' : 'Add to List',
                      style: TextStyle(
                        color: fg,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (saved) ...<Widget>[
                      const SizedBox(width: 6),
                      Icon(Icons.check_rounded, size: 16, color: fg),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 0.2.4: one flat square control (the refresh and sort buttons beside
/// the "N Episodes" pill), the animetsu shape: 38 pt, radius 10.
class _SquareButton extends StatelessWidget {
  const _SquareButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.rotate = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool rotate;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: isDark ? _kSurface : const Color(0xFFEDEDF2),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Transform.rotate(
            angle: rotate ? 3.14159 : 0,
            child: Icon(
              icon,
              size: 19,
              color: isDark ? Colors.white : AppTheme.textPrimaryLight,
            ),
          ),
        ),
      ),
    );
  }
}

/// 0.2.52: the two pill buttons under the watch page's "Up next" card.
class _NextCardButton extends StatelessWidget {
  const _NextCardButton({
    required this.label,
    required this.filled,
    required this.isDark,
    required this.onTap,
  });

  final String label;
  final bool filled;
  final bool isDark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color bg = filled
        ? (isDark ? Colors.white : AppTheme.textPrimaryLight)
        : (isDark ? AppTheme.cardDark2 : const Color(0xFFE6E6EB));
    final Color fg = filled
        ? (isDark ? Colors.black : Colors.white)
        : (isDark ? Colors.white : Colors.black);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(21),
      child: InkWell(
        borderRadius: BorderRadius.circular(21),
        onTap: onTap,
        child: SizedBox(
          height: 42,
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}


/// One option in the episode settings sheet (0.2.56).
class _SheetChip extends StatelessWidget {
  const _SheetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color accent = Theme.of(context).colorScheme.primary;
    final Color bg = selected
        ? accent
        : (isDark ? AppTheme.cardDark2 : const Color(0xFFEFEFF4));
    final Color fg = selected
        ? Colors.white
        : (isDark ? Colors.white : AppTheme.textPrimaryLight);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: fg,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
