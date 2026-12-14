import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anibee_mpv_pip/anibee_mpv_pip.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../app_chrome.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models.dart';
import '../player/mini_player.dart';
import '../player/subtitle_style.dart';
import '../player/trailer_player.dart';
import '../services/anilist_service.dart';
import '../services/airplay_service.dart';
import '../services/aniskip_service.dart';
import '../services/cast_relay.dart';
import '../services/cast_service.dart';
import '../services/download_service.dart';
import '../services/haptics.dart';
import '../services/miruro_resolver.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/episode_card.dart';
import '../widgets/poster.dart';
import '../widgets/server_sheet.dart';
import '../widgets/subtitle_overlay.dart';
import '../widgets/top_notification.dart';
import '../widgets/ui_kit.dart';

/// Right-side slide-over panel kind (0.2.4, Zeus style).
enum _PanelKind { sources, audio, subtitles, quality, sleep }

/// Sleep timer mode (0.2.11): off, stop at the end of the current
/// episode, or stop after N minutes.
enum _SleepMode { off, end, min15, min30, min60 }

/// Full-screen player (Zeus feature set, AniBee accent).
///
/// - Opens in LANDSCAPE, returns to portrait on close.
/// - Never blank: the anime poster sits behind the video; a loading
///   spinner while the stream buffers; a real error state (poster +
///   message + Retry) when the stream fails to load.
/// - Play/pause, seek bar with times, double-tap seek, swipe gestures
///   (seek / brightness / volume), playback speed, audio track picker,
///   subtitle track picker + in-player subtitle edit + delay, episode
///   picker (prev/next + list), Skip Intro chip, quality picker,
///   PiP (native iOS window via the Zeus frame-tap mechanism), autoplay
///   next episode, resume from last position, hwdec from Settings,
///   pinch zoom (0.5–3.0, double-tap resets to fit).
/// - Accent: every highlight (seek bar, Skip Intro chip, selected rows,
///   radios, episode selection) uses the accent color selected in
///   Settings → Appearance (`Theme.colorScheme.primary`) — never a
///   hardcoded gold/amber/white.
///
/// M2: [stream] is the resolved real stream for [initialEpisode]
/// (Miruro/Anikoto or a Debrid direct link). When the user switches
/// episode inside the player, [onResolveEpisode] resolves the new
/// episode's stream (null = keep playing the current episode).
/// There is no sample fallback any more (0.2.4) — a stream that
/// cannot be resolved shows the error dialog, never a placeholder.
/// The episode after [currentNumber] in [episodes], or null when
/// there is none. Pure — unit-tested. Lookup is BY EPISODE NUMBER,
/// never by identity: `Episode` has no `==` override, so
/// `indexOf(_currentEpisode)` is identity-based, and Detail rebuilds
/// its episode list (0.2.9 thumbnails) while the stream resolves —
/// by push time the initial object may no longer be identical to any
/// list element, `indexOf` returns -1, and the Up-next card never
/// shows (0.2.10: EP 2 restarted at EOF instead of advancing).
Episode? nextEpisodeAfter(List<Episode> episodes, int currentNumber) {
  final int i = episodes.indexWhere((Episode e) => e.number == currentNumber);
  if (i < 0 || i + 1 >= episodes.length) return null;
  return episodes[i + 1];
}

/// Wait until the player reports a real duration (HLS playlist
/// loaded), polling [readDuration]. False on timeout — the caller
/// seeks anyway (best-effort). Pure except for the injected reader,
/// so tests can drive it with a fake.
///
/// 0.2.12 (PiP restart): `_enterPip` used to seek the PiP player
/// immediately after `open`, before the HLS stream had loaded, so
/// the seek didn't stick and playback started at 0. Now it waits
/// for a real duration first, then seeks, then reads the position
/// back and re-seeks once if [seekNeedsRetry] says it didn't stick.
Future<bool> waitForDuration(
  Future<Duration> Function() readDuration, {
  Duration timeout = const Duration(seconds: 10),
  Duration pollInterval = const Duration(milliseconds: 200),
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await readDuration() > Duration.zero) return true;
    await Future<void>.delayed(pollInterval);
  }
  return await readDuration() > Duration.zero;
}

/// Whether a seek to [target] needs a retry: after the seek the
/// player still reports [position]. A seek only "stuck" if the
/// player is near the target — when the target is well into the
/// episode but the player sits near 0, the pre-load seek was
/// dropped and must be issued again. Pure — unit-tested.
bool seekNeedsRetry({
  required Duration target,
  required Duration position,
}) {
  return target > const Duration(seconds: 5) &&
      position < const Duration(seconds: 2);
}

class FullPlayerScreen extends StatefulWidget {
  const FullPlayerScreen({
    super.key,
    required this.trailer,
    required this.store,
    required this.anime,
    required this.episodes,
    required this.initialEpisode,
    this.onEpisodeChanged,
    this.stream,
    this.onResolveEpisode,
    this.resolver,
    this.onServerChanged,
    this.subDub = 'Sub',
    this.currentDebrid,
    this.anilist,
    this.aniSkip,
    this.downloads,
    this.castService,
    this.castRelay,
    this.onFailover,
    this.onSeasonEnd,
    this.pictureInPage = false,
    this.pictureFit,
    this.pictureScale,
  });

  /// 0.2.31: the episode is drawn by the watch page's ONE picture layer,
  /// and this screen draws only its controls. Nothing is handed over,
  /// nothing is written to mpv, and no second picture exists — see
  /// `_WatchScreenState._buildPictureLayer`.
  final bool pictureInPage;

  /// 0.2.31: the fit and zoom of that one picture. The aspect button and
  /// the pinch gesture of this screen drive these, so they still work.
  final ValueNotifier<BoxFit>? pictureFit;
  final ValueNotifier<double>? pictureScale;

  final TrailerPlayer trailer;
  final SettingsStore store;
  final Anime anime;
  final List<Episode> episodes;
  final Episode initialEpisode;

  /// Download service for auto-delete (0.2.11): when an episode is
  /// watched to completion and auto-delete is on, its downloaded
  /// file is removed. Null in tests — the store record is cleared
  /// directly instead.
  final DownloadService? downloads;

  /// AniList service (0.2.4): resolves malId for AniSkip when the
  /// anime has an anilistId but no malId (the local catalogue). Null
  /// in tests — AniSkip is then skipped.
  final AniListService? anilist;

  /// AniSkip service (0.2.4): real Skip Intro/Outro data. Injected
  /// for tests; a real one is created when not passed in.
  final AniSkipService? aniSkip;

  /// 0.2.7: the last episode of this season ended and a next season /
  /// movie / OVA exists. The caller closes this screen and starts it;
  /// null when there is nothing after this entry.
  final VoidCallback? onSeasonEnd;

  /// Fired when the user jumps to another episode inside the player
  /// (Detail marks progress + list status).
  final ValueChanged<Episode>? onEpisodeChanged;

  /// Resolved real stream for the initial episode (M2).
  final ResolvedStream? stream;

  /// Resolve the stream for a newly selected episode (M2).
  final Future<ResolvedStream?> Function(Episode episode, String subDub)?
  onResolveEpisode;

  /// 0.2.60: mid-episode failover. When the stream stalls for too long
  /// the watch page re-resolves the SAME episode from the next provider
  /// and seeks back to this spot; the player only reports the stall.
  final Future<void> Function()? onFailover;

  /// Miruro resolver (shared with Detail) — used to fetch English
  /// subtitles when the playing stream has none. Created on the spot
  /// when not passed in.
  final MiruroResolver? resolver;

  /// Fired when the user picks another server in the player (server
  /// icon in the bottom-right row). Detail updates its preferred
  /// server / debrid choice; the player then re-resolves the current
  /// episode through [onResolveEpisode].
  final Future<void> Function(String server, String subDub, String? debrid)?
  onServerChanged;

  /// Sub/Dub of the current stream + the debrid choice in use (from
  /// Detail) — shown in the in-player server sheet.
  final String subDub;
  final String? currentDebrid;

  /// Cast backend (0.2.19). Injected for tests; null in the app
  /// means "create the real GoogleCastService lazily on first Cast
  /// tap" — never at construction, so a missing plugin can never
  /// break player startup.
  final CastService? castService;

  /// Local Cast relay (0.2.22). Injected for tests; null in the app
  /// means "create the real CastRelay lazily when a Referer-gated
  /// stream is cast" — same pattern as [castService].
  final CastRelay? castRelay;

  @override
  State<FullPlayerScreen> createState() => _FullPlayerScreenState();
}

class _FullPlayerScreenState extends State<FullPlayerScreen>
    with WidgetsBindingObserver {
  Player get _player => widget.trailer.player;
  SettingsStore get _store => widget.store;

  late Episode _currentEpisode;
  bool _controlsVisible = true;
  Timer? _hideTimer;

  /// The stream currently playing (M2, null = no stream loaded yet).
  ResolvedStream? _currentStream;

  /// True while a new episode's stream is resolving.
  bool _resolving = false;

  /// Which audio the episode is playing in (0.2.33): 'Sub' | 'Dub'.
  /// Initialised from Detail's pick; changed by the SUB / DUB pills in
  /// the Sources panel, which reload in place.
  late String _audioLang = widget.subDub == 'Dub' ? 'Dub' : 'Sub';

  /// 0.2.35 — AirPlay. The picture leaves mpv and goes to the TV
  /// through the native AVPlayer bridge; mpv pauses so the two never
  /// play over each other.
  final AirPlayService _airplay = AirPlayService();
  bool _airplayActive = false;

  /// 0.2.67 — set while the TV session is being closed on purpose, so
  /// [_onAirPlayClosed] can hand its last position to the reload that
  /// asked for it (see [_tvPositionBeforeStop]).
  Completer<int>? _tvStopWait;

  /// 0.2.65: the TV's own name ("[LG] webOS TV UM6900PUA") once it is
  /// connected, so the button says where the picture is going.
  String? _airplayTvName;
  StreamSubscription<void>? _airplayStartedSub;
  StreamSubscription<void>? _airplayClosedSub;
  StreamSubscription<String>? _airplayFailedSub;
  StreamSubscription<int>? _airplayFinishedSub;

  /// 0.2.47: true while the episode is being handed to the mini
  /// player — the route is closing but playback must survive it.
  bool _handedOff = false;

  /// 0.2.27: true while a reconnect (re-resolve after pause +
  /// background, or a manual Retry) is in flight — the resolving
  /// overlay reads "Reconnecting…" instead of "Finding sources…".
  bool _reconnecting = false;

  /// 0.2.27: guards the reconnect against running twice (the
  /// lifecycle resume and the Retry button can both fire it).
  bool _reconnectInFlight = false;

  /// 0.2.27: set when the app is backgrounded (pause +
  /// background is the phone-proven repro for the mid-playback
  /// "Couldn't load episode": the signed URLs / mpv connection
  /// die while the app is suspended, and the error must NOT greet
  /// the user on return — the stream is re-resolved instead).
  bool _wasBackgrounded = false;

  /// 0.2.27: whether the player was playing when the app went
  /// to the background — a reconnect restores the prior state
  /// (stays paused if he paused; resumes playing if it was
  /// playing), never silently starts audio he paused.
  bool _wasPlayingBeforeBackground = false;
  /// 0.2.31: with the picture in the page's layer, this IS that layer's
  /// zoom notifier, so one pinch moves the one picture.
  late final ValueNotifier<double> _videoScale =
      widget.pictureScale ?? ValueNotifier<double>(1.0);

  /// Animated gesture HUD state (volume / brightness / seek).
  final ValueNotifier<_HudState?> _hud = ValueNotifier<_HudState?>(null);
  Timer? _hudHideTimer;

  /// Brightness 0..100 as an overlay dim layer (100 = full bright, no
  /// overlay; 0 = darkest). mpv's `brightness` property is a no-op on
  /// iOS under hwdec (videotoolbox), so the picture is dimmed with a
  /// black overlay instead — it visibly works on every stream.
  final ValueNotifier<double> _brightnessLevel = ValueNotifier<double>(100);
  double _rate = 1.0;

  StreamSubscription<Duration>? _positionSub;
  // 0.2.60: mid-episode failover bookkeeping.
  StreamSubscription<bool>? _stallSub;
  Timer? _stallTimer;
  int _failoverTries = 0;
  // 0.2.9: the AniSkip fetch is deferred until the real duration is
  // known — this subscription retries it the moment the duration
  // arrives, instead of waiting for the next position tick (which
  // may be seconds away, or never come if playback stalls).
  StreamSubscription<Duration>? _durationSub;
  // 0.2.10: end-of-episode — fires when mpv reports the media
  // completed, so the end card shows even if no position tick lands
  // in the last 3 s (HLS position jumps) or autoplay is off.
  StreamSubscription<bool>? _completedSub;
  bool _resumeApplied = false;
  // 0.2.28: the open-time resume seek's target, so _onPosition can
  // verify it stuck and re-seek once if the pre-load seek was
  // dropped (same rule as the PiP path's seekNeedsRetry). Cleared
  // on episode switch / reconnect, whose seeks are handled inline.
  double? _resumeTarget;
  DateTime? _resumeSeekAt;
  bool _resumeSeekRetried = false;
  bool _autoplayShown = false;
  Timer? _autoplayTimer;
  int _autoplayCountdown = 5;

  /// Sleep timer (0.2.11): 'off' | 'end' (stop at the end of the
  /// current episode) | 15 / 30 / 60 minutes. A timed sleep pauses
  /// playback when it fires; 'end' stops at EOF instead of
  /// autoplaying. Per-session — not persisted.
  _SleepMode _sleepMode = _SleepMode.off;
  Timer? _sleepTimer;

  /// True while the sleep timer is set to "end of episode" — the
  /// EOF handler and the duration−3s autoplay trigger both check
  /// this so the timer never fights autoplay.
  bool get _sleepAtEpisodeEnd => _sleepMode == _SleepMode.end;

  /// Episode number the completion push/auto-delete already ran for
  /// (0.2.11): `_saveProgress` can hit the completion branch more
  /// than once per episode (30 s saves + EOF), so the push/delete
  /// run exactly once per episode.
  int? _completedPushEpisode;

  /// 0.2.10: the Up-next card is visible independently of the
  /// countdown timer — with autoplay OFF there is no timer, the
  /// player is paused and the card waits for the user. True from
  /// the moment the card is shown until Cancel / Play now / an
  /// episode switch hides it.
  bool _autoplayVisible = false;

  /// 0.2.10: the user explicitly cancelled the card. The
  /// end-of-playback handler must NOT re-show it — Cancel means
  /// "stay on this episode", not "ask me again at EOF".
  bool _autoplayCancelled = false;

  /// 0.2.52: the "More episodes" carousel opened by the pill in the
  /// bottom-left of the full-screen controls — the full-screen way to
  /// browse and switch episodes without leaving the video.
  bool _episodesPanelOpen = false;
  ScrollController? _episodeScroll;

  // PiP (software-rendered player + native window).
  Player? _pipPlayer;
  // Retained (never read): the controller owns the native texture —
  // dropping it would kill the frames feeding the PiP window.
  // ignore: unused_field
  VideoController? _pipController;
  AnibeeMpvPip? _pipBridge;
  bool _inPip = false;
  bool _pipBusy = false;
  DateTime _lastPipUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  // Chromecast (0.2.19): while casting the TV plays and the phone
  // is the remote — the local mpv player is paused, and play/pause,
  // seek and volume route to the TV. [_castService] is the real
  // backend, created lazily on the first Cast tap — the injected
  // widget service wins in tests (mock).
  CastService? _castService;
  // 0.2.21: the local relay server, created lazily when a
  // Referer-gated stream is cast — the TV loads from the phone
  // instead of the CDN (see cast_relay.dart). Null when no relay
  // is running.
  CastRelay? _castRelay;

  /// True when the last cast URL went through the relay (0.2.22)
  /// — the load-failure diagnostic line only applies then; a
  /// direct cast has no relay to diagnose. Set by [_castUrlFor]
  /// and by [_onCastButton] (which starts the relay before the
  /// picker opens), so it is never stale when the picker reads it.
  bool _lastCastUsedRelay = false;

  /// The relay to use: the injected one in tests, else the lazily
  /// created real one. The instance is RETAINED after the server
  /// stops (0.2.22) — its diagnostics record is what the player
  /// reads after a failed load.
  CastRelay get _relayInstance =>
      widget.castRelay ?? (_castRelay ??= CastRelay());

  /// The relay instance if one exists, without creating it.
  CastRelay? get _currentRelay => widget.castRelay ?? _castRelay;
  bool _casting = false;
  bool _castConnecting = false;
  String? _castDeviceName;
  CastMediaState _castState = const CastMediaState(
    playing: false,
    position: Duration.zero,
    duration: Duration.zero,
    volume: 1,
    ended: false,
  );
  StreamSubscription<bool>? _castConnectionSub;
  StreamSubscription<CastMediaState>? _castMediaSub;

  /// True once the disconnect-resume has started — guards it
  /// against running twice (the connection listener and the Cast
  /// button both fire it when a session ends).
  bool _castEndHandled = false;

  CastService get _cast =>
      widget.castService ?? (_castService ??= GoogleCastService());

  // Gesture state.
  Duration? _dragStartPosition;
  Duration? _dragHintTarget;
  double _dragAccumDx = 0;
  double _dragAccumDy = 0;

  // Pinch zoom is tracked with a raw Listener (pointer events), NOT
  // with a ScaleGestureRecognizer: the scale recognizer competes with
  // the drag recognizers in the gesture arena and swallows
  // single-finger drags. The Listener never joins the arena, so
  // vertical/horizontal drags always reach their handlers.
  final Map<int, Offset> _activePointers = <int, Offset>{};
  bool _pinching = false;
  double _pinchBaseDistance = 0;
  double _pinchBaseScale = 1.0;

  /// Hold-to-2x (0.2.8): tap and hold the RIGHT side plays at 2x while
  /// held, releasing restores the previously selected speed. Tracked
  /// in the same raw Listener as pinch zoom (never the gesture
  /// arena), so it cannot disturb double-tap seek or the volume /
  /// brightness swipes: 2x only engages when the finger stays down
  /// without moving for a short hold threshold (400ms), and a quick
  /// second tap is still the +10s seek.
  Timer? _holdTimer;
  Offset? _holdDownPosition;
  int? _holdPointer;
  double? _rateBeforeHold;
  bool _hold2x = false;

  /// When a hold releases, the pointer-up also completes a tap — and
  /// that tap must NOT toggle the controls overlay. The tap fires
  /// within milliseconds of the release (possibly after the
  /// double-tap window), so the toggle ignores any tap inside 500ms
  /// of a hold release.
  DateTime? _holdReleasedAt;

  // 0.2.3 Zeus-layout player state.
  /// Controls locked (lock icon): only the unlock button shows.
  bool _controlsLocked = false;

  /// Video fit, cycled by the aspect-ratio button: Fit → Fill → Stretch.
  /// 0.2.31: when the page owns the picture, this mirrors that layer's
  /// fit (see [_cycleAspect]).
  late BoxFit _videoFit = widget.pictureFit?.value ?? BoxFit.contain;

  /// Double-tap seek flash: which side + how much, shown briefly.
  /// null side = center play/pause flash.
  bool _seekFlashVisible = false;
  bool? _seekFlashLeft;
  int _seekFlashAmount = 10;
  Timer? _seekFlashTimer;

  /// X of the last double-tap down (onDoubleTap carries no position).
  double _lastDoubleTapX = 0;

  /// English-subtitle fetch (0.2.3): one attempt per loaded stream.
  bool _englishFetchTried = false;

  /// Real AniSkip data for the current episode (0.2.4): null = no
  /// data (not fetched yet, or AniSkip has none for this episode) —
  /// the player then shows NO Skip button at all, never the old
  /// hardcoded 85s jump.
  SkipTimes? _skipTimes;
  int? _skipTimesEpisode;
  int? _resolvedMalId;

  /// 0.2.9: true when a Skip fetch was deferred because the episode
  /// duration was still unknown (stream not loaded yet). `_onPosition`
  /// retries the fetch once the real duration first arrives.
  bool _skipTimesAwaitingDuration = false;

  /// Right-side slide-over panel (0.2.4, Zeus style): null = closed.
  _PanelKind? _panelKind;

  AniSkipService get _aniSkip => widget.aniSkip ?? _fallbackAniSkip;
  late final AniSkipService _fallbackAniSkip;

  /// Test seam: hide the controls overlay without a tap, so a test
  /// can prove a double-tap leaves them hidden.
  @visibleForTesting
  void hideControlsForTest() {
    if (mounted) setState(() => _controlsVisible = false);
  }

  /// Test seam (0.2.19): show the controls overlay — the 3 s
  /// auto-hide may have hidden it while a test waited on real time
  /// (Cast connect / disconnect round-trips).
  @visibleForTesting
  void showControlsForTest() {
    if (mounted) setState(() => _controlsVisible = true);
  }

  /// Test seams (0.2.19): casting state for the Cast widget tests.
  @visibleForTesting
  bool get castingForTest => _casting;

  @visibleForTesting
  String? get castDeviceForTest => _castDeviceName;

  @visibleForTesting
  CastMediaState get castStateForTest => _castState;

  @visibleForTesting
  bool get castConnectingForTest => _castConnecting;

  /// Test seam (0.2.21): whether the local relay is serving right
  /// now — true while a relayed stream is being cast to the TV.
  @visibleForTesting
  bool get castRelayRunningForTest => _currentRelay?.isRunning ?? false;

  /// Test seam (0.2.22): the relay diagnostics for the last cast
  /// attempt — the relay URL, LAN IP/interface, request count and
  /// last upstream status, as the player shows them.
  @visibleForTesting
  CastRelayDiagnostics? get castRelayDiagnosticsForTest =>
      _currentRelay?.snapshot();

  /// Test seam: whether the controls overlay is currently visible.
  @visibleForTesting
  bool get controlsVisibleForTest => _controlsVisible;

  /// Test seam (0.2.17): lock the controls without tapping the lock
  /// button, so a test can prove the unlock button survives the
  /// 3 s auto-hide and still unlocks.
  @visibleForTesting
  void lockControlsForTest() {
    if (mounted) setState(() => _controlsLocked = true);
  }

  /// Test seam (0.2.17): whether the controls are currently locked.
  @visibleForTesting
  bool get controlsLockedForTest => _controlsLocked;

  /// Test seam (0.2.17): the current brightness level (0–100) — the
  /// overlay dim layer, changed only by a left-half vertical swipe.
  @visibleForTesting
  double get brightnessLevelForTest => _brightnessLevel.value;

  /// Test seam (0.2.17): the current player volume (0–100) — changed
  /// only by a right-half vertical swipe.
  @visibleForTesting
  double get volumeForTest => _player.state.volume;

  /// Test seam: whether the double-tap seek flash is currently shown.
  @visibleForTesting
  bool get seekFlashVisibleForTest => _seekFlashVisible;

  /// Test seam: whether hold-to-2x is currently engaged.
  @visibleForTesting
  bool get hold2xForTest => _hold2x;

  /// Test seam: the current playback rate (1.0 normally, 2.0 while
  /// holding the right side).
  @visibleForTesting
  double get rateForTest => _rate;

  /// Test seam: show the autoplay-next overlay immediately (the real
  /// trigger is the position stream near the end of an episode).
  @visibleForTesting
  void showAutoplayForTest() {
    if (mounted) _showAutoplayOverlay();
  }

  /// Test seam: drive the end-of-playback path (the real trigger is
  /// mpv's `completed` stream at EOF). The player pauses and the
  /// Up-next card shows — the episode must NOT restart.
  @visibleForTesting
  void simulateEndForTest() {
    if (mounted) _onPlaybackCompleted();
  }

  /// Test seam: whether the autoplay-next overlay is currently shown.
  @visibleForTesting
  bool get autoplayVisibleForTest => _autoplayVisible;

  /// Test seam: the current video scale (pinch zoom, 1.0 = fit).
  @visibleForTesting
  double get videoScaleForTest => _videoScale.value;

  /// Test seam: the episode currently playing.
  @visibleForTesting
  int get currentEpisodeForTest => _currentEpisode.number;

  /// Test seam: whether a Skip Intro/Outro fetch is deferred, waiting
  /// for the episode duration to become known (0.2.9).
  @visibleForTesting
  bool get skipTimesAwaitingDurationForTest => _skipTimesAwaitingDuration;

  /// Test seam: the loaded Skip Intro/Outro data (null = none).
  @visibleForTesting
  SkipTimes? get skipTimesForTest => _skipTimes;

  /// Last periodic progress save (Continue Watching + resume).
  DateTime _lastProgressSave = DateTime.fromMillisecondsSinceEpoch(0);

  MiruroResolver get _resolver => widget.resolver ?? _fallbackResolver;
  late final MiruroResolver _fallbackResolver;

  /// Canonical resume key: the same title opened from Home and from
  /// Search shares one key (see SettingsStore.keyFor).
  String get _resumeKey =>
      _store.resumeKeyFor(widget.anime, _currentEpisode.number);

  Episode? get _nextEpisode =>
      nextEpisodeAfter(widget.episodes, _currentEpisode.number);

  /// 0.2.57: the episode BEFORE the current one — the left arrow in the
  /// full-screen controls.
  Episode? get _previousEpisode {
    Episode? best;
    for (final Episode episode in widget.episodes) {
      if (episode.number >= _currentEpisode.number) continue;
      if (best == null || episode.number > best.number) best = episode;
    }
    return best;
  }

  @override
  void initState() {
    super.initState();
    // 0.2.56: no navigation bar in full screen.
    AppChrome.instance.hideNav(this);
    // 0.2.47: the full player owns the picture again. A mini window
    // of ANOTHER session must not keep playing behind it.
    unawaited(MiniPlayerController.instance.closeIfOther(widget.trailer));
    WidgetsBinding.instance.addObserver(this);
    // 0.2.50: the native side reports through SHARED streams (the
    // watch page owns the same channel while the player sits on top).
    _airplayStartedSub = AirPlayService.started.listen(
      (void _) => _onAirPlayStarted(),
    );
    _airplayClosedSub = AirPlayService.closed.listen(_onAirPlayClosed);
    _airplayFailedSub = AirPlayService.failed.listen(_onAirPlayFailed);
    // 0.2.64: the TV reached the end of the episode — advance instead of
    // letting our own (paused) player replay it.
    _airplayFinishedSub = AirPlayService.finished.listen(_onAirPlayFinished);
    // 0.2.9: a TV may already have the picture (this screen was opened
    // while the TV kept playing). Take that state over at once, so the
    // same episode does not start here as well.
    _airplayActive = AirPlayService.onTv.value;
    _airplayTvName = AirPlayService.tvName.value;
    if (_airplayActive) unawaited(_player.pause());
    _currentEpisode = widget.initialEpisode;
    _rate = _player.state.rate;
    _fallbackResolver = MiruroResolver();
    _fallbackAniSkip = AniSkipService();

    // Landscape + immersive, like YouTube's full screen.
    //
    // 0.2.30: the landscape request waits for the fade — see
    // [_turnLandscape]. Asking inside initState (0.2.29) is a request in
    // the middle of a route transition, and iOS drops it: the player
    // stayed upright, a black screen with the picture as a stripe.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 0.2.34 — THE PHONE DECIDES THE SHAPE WHEN THIS IS THE PAGE'S
    // PICTURE.
    //
    // Opened from the episode page, the player follows the device: the
    // page opens it when the phone lies sideways and closes it when the
    // phone is upright again (WatchScreen._followOrientation). Asking
    // for landscape from here as well was a second request for the same
    // window, and when iOS dropped it the player stayed upright with the
    // picture as a stripe. Opened on its own (pictureInPage == false), it
    // still turns the phone itself, as before.
    if (!widget.pictureInPage) _turnLandscape();

    // 0.2.31: THE PICTURE DID NOT MOVE, SO NOTHING IS HANDED OVER.
    //
    // 0.2.25–0.2.30 handed the picture to this screen: [expandToFull]
    // wrote the volume, the playlist mode and a play(), and
    // [_reprimePicture] paused and played it again. Every one of those was
    // a write to mpv at the exact moment the picture changed size — and on
    // the phone the picture stopped painting there (the sound ran on).
    // With the page's one picture layer, this screen owns no picture at
    // all: mpv is left completely alone and only the controls change.
    if (!widget.pictureInPage) {
      unawaited(widget.trailer.expandToFull(play: !_airplayActive));
      // 0.2.30: one pause/play once the surface is up — see
      // [_reprimePicture].
      _reprimePicture();
    }
    // 0.2.22: this call no longer touches a running stream — the player
    // writes the decoder setting just before the next stream opens
    // (see TrailerPlayer.applyHwdec). Re-applying it here was freezing
    // the picture on the frame it was on, with the audio still going.
    unawaited(widget.trailer.applyHwdec(_store.hwDecoding));
    _applySubtitlePipeline();
    // 0.2.20: start Cast discovery when the player opens, not at
    // picker-open. flutter_chrome_cast 1.2.9's iOS startDiscovery is
    // a no-op (its native method-channel handler is empty) and the
    // plugin stops discovery on every app-backgrounding with no
    // restart path — so discovery must get its head start in the
    // foreground, and the picker reads the cached device list.
    unawaited(_initCastEarly());
    // M2: load the resolved real stream (unmuted) once the surface
    // is ours; the trailer path loads nothing extra.
    if (widget.stream != null) {
      _currentStream = widget.stream;
      unawaited(_loadStream(widget.stream!));
    }

    _positionSub = _player.stream.position.listen(_onPosition);
    _durationSub = _player.stream.duration.listen((Duration d) {
      if (d > Duration.zero) _maybeRetrySkipTimes();
    });
    // 0.2.10: the end-of-episode card must show even when no
    // position tick lands in the last 3 s (HLS jumps) or autoplay
    // is off — mpv's `completed` fires exactly once at EOF.
    _completedSub = _player.stream.completed.listen((bool done) {
      if (done) _onPlaybackCompleted();
    });
    _watchForStalls();
    _scheduleHide();
    // 0.2.4: real AniSkip data for the first episode (best-effort,
    // silent — no data simply means no Skip button).
    unawaited(_loadSkipTimes(_currentEpisode));
  }

  /// 0.2.30 — THE PLAYER TURNS THE PHONE, WHEN THE FADE IS DONE.
  ///
  /// iOS ignores a rotation asked for while a route is still animating,
  /// and a window that turns while a video surface is being laid out can
  /// leave the picture on one frame. So the request waits for the fade
  /// (~320 ms). If the phone is still upright 450 ms later it is asked
  /// once more, and once again with a single direction — some devices only
  /// answer on the second ask, after the view controller has settled.
  void _turnLandscape() {
    unawaited(_askLandscape());
  }

  Future<void> _askLandscape() async {
    await Future<void>.delayed(const Duration(milliseconds: 320));
    if (!mounted) return;
    await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    if (!mounted) return;
    if (MediaQuery.of(context).orientation != Orientation.portrait) return;
    await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.landscapeRight,
    ]);
    if (!mounted) return;
    await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  /// 0.2.30 — A FRESH FRAME ON THE NEW SURFACE.
  ///
  /// This screen's video surface is built after initState, and on iOS mpv
  /// can hand it the frame it was on and then stop painting: the picture
  /// sits still while the sound runs on. That is the freeze reported on
  /// the phone through 0.2.22–0.2.29 (a Hero flight, a keyed widget, a
  /// seek and a silent hand-over all changed nothing). One pause/play, 450
  /// ms in, makes mpv rebuild its video output and paint again. Nothing is
  /// reloaded, the position is kept, and the cost is one blink.
  void _reprimePicture() {
    Timer(const Duration(milliseconds: 450), () async {
      if (!mounted) return;
      if (!widget.trailer.loaded || widget.trailer.isDisposed) return;
      if (!_player.state.playing) return;
      await _player.pause();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (!mounted) return;
      await _player.play();
    });
  }

  /// 0.2.60: "invisible failover". A stream that buffers for 12 s with
  /// the picture stuck asks the watch page for another provider at the
  /// same spot, twice at most per episode — never a spinner forever.
  /// 0.2.60: the next three episodes, right where the episode list
  /// opens — one tap continues the series without hunting for the
  /// number you stopped on.
  Widget _upNextStrip() {
    final List<Episode> sorted = List<Episode>.of(widget.episodes)
      ..sort((Episode a, Episode b) => a.number.compareTo(b.number));
    final List<Episode> next = sorted
        .where((Episode e) => e.number > _currentEpisode.number)
        .take(3)
        .toList();
    if (next.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 2),
      child: Row(
        children: <Widget>[
          const Text(
            'UP NEXT',
            style: TextStyle(
              color: Colors.white54,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(width: 8),
          for (final Episode e in next)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: GestureDetector(
                onTap: () {
                  Navigator.of(context).pop();
                  _selectEpisode(e);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white12,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    'EP ${e.number}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // 0.2.23 — THE "WATCHDOG" THAT FROZE THE PICTURE IS GONE.
  //
  // 0.2.11 added a timer that, every 3 seconds, read the video texture id
  // and its reported rectangle and — when iOS had not filled them in yet
  // (a texture reports 1 x 1 until its first frame lands) — "repaired"
  // the output by writing mpv's `vid` off and on again. Writing `vid`
  // tears the video output down and rebuilds it on the frame it sits on:
  // the picture stays FROZEN while the audio keeps playing. That is
  // exactly the freeze reported on the phone, and it fired on a healthy
  // picture as well as a dead one. Nothing in the player writes `vid`
  // during playback any more; a stream that truly dies is re-resolved by
  // the failover/Retry path instead.

  void _watchForStalls() {
    _stallSub?.cancel();
    _stallSub = _player.stream.buffering.listen((bool buffering) {
      if (!buffering) {
        _stallTimer?.cancel();
        _stallTimer = null;
        return;
      }
      if (_stallTimer != null) return;
      _stallTimer = Timer(const Duration(seconds: 12), () {
        _stallTimer = null;
        final Future<void> Function()? failover = widget.onFailover;
        if (failover == null) return;
        if (_failoverTries >= 2) return;
        if (_player.state.position < const Duration(seconds: 10)) return;
        _failoverTries++;
        unawaited(failover());
      });
    });
  }

  @override
  void dispose() {
    // 0.2.68: restore the bar FIRST — a failure later in this clean-up
    // must never leave the user without navigation.
    AppChrome.instance.showNav(this);
    _stallTimer?.cancel();
    _stallSub?.cancel();
    // 0.2.9: a TV that has the picture KEEPS it when this screen closes —
    // the user asked to keep using the app while the episode plays on the
    // TV. The session ends from the AirPlay button, the TV's own remote or
    // Control Center (which reports `closed` like any other stop).
    if (!_airplayActive) unawaited(_airplay.stop());
    WidgetsBinding.instance.removeObserver(this);
    _positionSub?.cancel();
    _durationSub?.cancel();
    _completedSub?.cancel();
    _castConnectionSub?.cancel();
    _castMediaSub?.cancel();
    _airplayStartedSub?.cancel();
    _airplayClosedSub?.cancel();
    _airplayFailedSub?.cancel();
    _airplayFinishedSub?.cancel();
    _hideTimer?.cancel();
    _holdTimer?.cancel();
    _autoplayTimer?.cancel();
    _episodeScroll?.dispose();
    _sleepTimer?.cancel();
    _seekFlashTimer?.cancel();
    _hudHideTimer?.cancel();
    if (widget.pictureScale == null) _videoScale.dispose();
    _brightnessLevel.dispose();
    _hud.dispose();
    // 0.2.19: leaving the player while casting — record the TV's
    // last position (Continue Watching + resume) and end the
    // session. No local resume: the player is closing.
    if (_casting) {
      _saveCastProgress(_castState.position);
      final CastService? cast = widget.castService ?? _castService;
      if (cast != null) unawaited(cast.disconnect());
    } else if (!_airplayActive) {
      // 0.2.67: while a TV has the picture the local player is paused at
      // the hand-off point — saving that would pull the resume spot back
      // to where the picture left the phone. The TV's position was saved
      // when its session ended (_onAirPlayClosed).
      _saveProgress();
    }
    // 0.2.21: never leave the relay server running after the
    // player closes (it only ever runs while casting, but stop it
    // unconditionally — cheap and leak-proof).
    unawaited(_stopCastRelay());
    _teardownPip();
    // 0.2.47: a drag-down hand-off keeps the stream alive for the
    // mini player — only a real close stops it.
    // 0.2.31: the page's picture kept playing the whole time this screen
    // was open, so there is nothing to hand back and nothing to stop.
    if (!_handedOff && !widget.pictureInPage) {
      unawaited(widget.trailer.backToInline());
    }
    // 0.2.29: this screen turned the phone, so it turns it back upright on
    // the way out (what 0.2.11–0.2.27 did, and what YouTube does).
    // 0.2.34: not when it opened as the page's picture — the page owns
    // the window shape there, and it hands the choice back to the device.
    if (!widget.pictureInPage) {
      unawaited(
        SystemChrome.setPreferredOrientations(<DeviceOrientation>[
          DeviceOrientation.portraitUp,
        ]),
      );
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // 0.2.56: back to the normal chrome once the player is gone (the
    // call at the top of this method already did it; removing again is
    // harmless).
    AppChrome.instance.showNav(this);
    super.dispose();
  }

  /// 0.2.47 — shrink back onto the watch page. 0.2.49: this is the
  /// YouTube behaviour — dragging down INSIDE the watch page only puts
  /// the video back in its inline slot (still playing, same position);
  /// the floating mini window belongs to leaving the watch page, which
  /// is where the mini is now created. Nothing stops here.
  void _minimise() {
    if (_handedOff || !mounted) return;
    // While casting the TV already owns the picture — there is no
    // local video to shrink.
    if (_casting) return;
    _handedOff = true;
    Navigator.of(context).pop(PlayerExit.inline);
  }

  /// The little grab bar at the top of the player (0.2.47): drag it
  /// down and the episode becomes the mini player, like YouTube.
  Widget _buildMinimiseHandle() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragEnd: (DragEndDetails details) {
        if ((details.primaryVelocity ?? 0) > 200) _minimise();
      },
      child: Tooltip(
        message: 'Drag down to keep watching on the page',
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 48),
          child: Container(
            width: 46,
            height: 5,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- resume

  void _onPosition(Duration position) {
    final Duration duration = _player.state.duration;
    if (!_resumeApplied && duration.inSeconds > 20) {
      _resumeApplied = true;
      final double? saved = _store.resumePositionFor(
        widget.anime,
        _currentEpisode.number,
      );
      if (saved != null && saved > 10 && saved < duration.inSeconds - 20) {
        // 0.2.28: remember the target so the seek can be verified
        // below, and stamp the progress-save clock NOW — the ticks
        // arriving before this seek lands still report the pre-seek
        // position, and the periodic save would otherwise overwrite
        // the good resume value with ~0 on the first tick
        // (_lastProgressSave starts at the epoch).
        _resumeTarget = saved;
        _resumeSeekAt = DateTime.now();
        _resumeSeekRetried = false;
        _lastProgressSave = DateTime.now();
        unawaited(_player.seek(Duration(seconds: saved.round())));
      }
    }
    // 0.2.28: verify the resume seek stuck — if the player is
    // still near 0 a couple of seconds after the seek, the
    // pre-load seek was dropped; re-issue it once.
    if (_resumeTarget != null &&
        !_resumeSeekRetried &&
        _resumeSeekAt != null &&
        DateTime.now().difference(_resumeSeekAt!).inSeconds >= 2 &&
        seekNeedsRetry(
          target: Duration(seconds: _resumeTarget!.round()),
          position: position,
        )) {
      _resumeSeekRetried = true;
      unawaited(_player.seek(Duration(seconds: _resumeTarget!.round())));
    }
    // 0.2.8: keep the AirPlay hand-off player on this second, so a TV
    // picked from the Lock Screen / Control Center card continues here
    // instead of restarting the episode (throttled in the service).
    if (position.inSeconds > 5) {
      unawaited(_airplay.syncPosition(position.inMilliseconds));
    }
    // Periodic progress save (Continue Watching + resume): every
    // 10 s while playing, so a background kill / crash doesn't
    // lose the position — dispose() alone was not enough.
    // 0.2.28: 30 s -> 10 s (a killed app lost up to ~30 s of
    // progress, and the HLS seek lands up to ~10 s early — the
    // two stacked into the ~1 min behind the user reported), and
    // never save before the resume seek has been applied: the
    // pre-seek ticks report ~0 and would clobber the saved value.
    if (_resumeApplied &&
        _player.state.playing &&
        position.inSeconds > 5 &&
        DateTime.now().difference(_lastProgressSave).inSeconds >= 10) {
      _lastProgressSave = DateTime.now();
      _saveProgress();
    }
    // 0.2.9: the AniSkip fetch was deferred until the real duration
    // was known — retry once now that it has arrived.
    _maybeRetrySkipTimes();
    // Autoplay-next countdown near the end of a real episode.
    // 0.2.11: a sleep timer set to "end of episode" suppresses this
    // — the timer must not fight autoplay by advancing anyway.
    if (!_autoplayShown &&
        !_sleepAtEpisodeEnd &&
        _store.autoplayNext &&
        _nextEpisode != null &&
        duration.inSeconds > 10 &&
        position >= duration - const Duration(seconds: 3)) {
      _autoplayShown = true;
      _showAutoplayOverlay();
    }
    // Keep the native PiP window's scrubber in sync (throttled).
    if (_inPip && _pipBridge != null) {
      final DateTime now = DateTime.now();
      if (now.difference(_lastPipUpdate).inMilliseconds > 500) {
        _lastPipUpdate = now;
        unawaited(
          _pipBridge!.updateState(
            position: _pipPlayer?.state.position ?? position,
            duration: duration,
            playing: _pipPlayer?.state.playing ?? _player.state.playing,
            rate: _rate,
          ),
        );
      }
    }
  }

  /// Save the current position: resume key (canonical — Home and
  /// Search share it) + the real Continue Watching entry. Called on
  /// pause, periodically while playing, on episode switch and on exit.
  ///
  /// 0.2.5: three cases, so the episode list can show real progress:
  /// - mid-episode: save resume position + duration + CW entry.
  /// - watched to the end (last 20 s): clear the resume, mark the
  ///   episode completed, CW entry at 100%.
  /// - barely started: clear the resume, mark nothing.
  void _saveProgress() {
    _saveProgressAt(_player.state.position, _player.state.duration);
  }

  /// The three cases of [_saveProgress], for an explicit
  /// position/duration — used for the TV position on cast
  /// disconnect, where the local player's position is the stale
  /// pause point from when casting started.
  void _saveProgressAt(Duration pos, Duration dur) {
    if (dur.inSeconds <= 30) {
      // Too short to judge: only a mid position counts, never
      // completed.
      if (pos.inSeconds > 10 && pos < dur - const Duration(seconds: 20)) {
        _saveInProgress(pos, dur);
      }
      return;
    }
    if (pos.inSeconds > 10 && pos < dur - const Duration(seconds: 20)) {
      _saveInProgress(pos, dur);
    } else if (pos >= dur - const Duration(seconds: 20)) {
      unawaited(_store.clearResumeSeconds(_resumeKey));
      unawaited(_store.clearResumeDuration(_resumeKey));
      unawaited(_store.markEpisodeCompleted(_resumeKey));
      unawaited(
        _store.recordWatch(
          anime: widget.anime,
          episode: _currentEpisode.number,
          positionSeconds: dur.inSeconds.toDouble(),
          durationSeconds: dur.inSeconds.toDouble(),
        ),
      );
      // 0.2.11: episode watched to completion — push the episode
      // number to AniList + auto-delete the download (once per
      // episode; this branch can run on repeated 30 s saves).
      unawaited(_onEpisodeCompleted(_currentEpisode));
    } else {
      unawaited(_store.clearResumeSeconds(_resumeKey));
    }
  }

  /// Record the TV's last position (Continue Watching + resume)
  /// when a cast ends. The duration comes from the local player
  /// when known, else the TV-reported one.
  void _saveCastProgress(Duration pos) {
    final Duration dur = _player.state.duration > Duration.zero
        ? _player.state.duration
        : _castState.duration;
    _saveProgressAt(pos, dur);
  }

  /// Episode watched to completion (0.2.11): push the episode
  /// number as progress to AniList (CURRENT, or COMPLETED on the
  /// last episode) and, when auto-delete is on, delete the downloaded
  /// file. Runs once per episode — `_saveProgress` can hit the
  /// completion branch repeatedly near the end.
  Future<void> _onEpisodeCompleted(Episode episode) async {
    if (_completedPushEpisode == episode.number) return;
    _completedPushEpisode = episode.number;
    final Anime anime = widget.anime;
    final int? anilistId = anime.anilistId;
    if (_store.anilistConnected && anilistId != null) {
      final bool isLast =
          anime.episodeCount > 0 && episode.number >= anime.episodeCount;
      // 0.2.60: farthest wins — never send a number that is behind
      // what another device (or an earlier session) already pushed.
      if (episode.number > _store.syncedEpisodeFor(anilistId) || isLast) {
        try {
          final bool ok = await widget.anilist!.saveListEntry(
            _store.anilistToken!,
            anilistId,
            isLast ? 'COMPLETED' : 'CURRENT',
            progress: episode.number,
          );
          if (ok) await _store.setSyncedEpisode(anilistId, episode.number);
        } catch (_) {
          // Best-effort: a failed push never breaks playback.
        }
      }
      await _store.markProgress(anime, episode.number);
    }
    if (_store.autoDeleteDownloads) {
      final String key = '${anime.id}:${episode.number}';
      if (_store.downloadStatus[key] == 'downloaded') {
        final DownloadService? downloads = widget.downloads;
        if (downloads != null) {
          await downloads.removeDownload(key, _store);
        } else {
          await _store.removeDownloadRecord(key);
          await _store.removeDownload(key);
        }
      }
    }
  }

  void _saveInProgress(Duration pos, Duration dur) {
    unawaited(_store.setResumeSeconds(_resumeKey, pos.inSeconds.toDouble()));
    unawaited(_store.setResumeDuration(_resumeKey, dur.inSeconds.toDouble()));
    unawaited(
      _store.recordWatch(
        anime: widget.anime,
        episode: _currentEpisode.number,
        positionSeconds: pos.inSeconds.toDouble(),
        durationSeconds: dur.inSeconds.toDouble(),
      ),
    );
  }

  // ------------------------------------------------------- subtitle styling

  /// Best-effort mpv property set (Zeus pattern): the public Player has
  /// no setProperty — the native platform player does. Never throws, so
  /// a styling/brightness set can never break playback. Returns false
  /// when the set did not go through (not a NativePlayer, or the
  /// platform call threw) so the caller can retry.
  static Future<bool> _setMpvProperty(
    Player player,
    String key,
    String value,
  ) async {
    final PlatformPlayer? platform = player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty(key, value);
        return true;
      } catch (_) {
        // Best-effort only.
        return false;
      }
    }
    return false;
  }

  /// Builds the mpv subtitle pipeline map from the current store
  /// values: only `sub-delay` and `sub-codepage` are ever written
  /// to mpv now (0.2.7 — see the header of
  /// `lib/player/subtitle_style.dart` for why the other `sub-*`
  /// options can never affect the picture).
  Map<String, String> _subtitlePipelineProps() {
    return buildSubtitlePipelineProperties(
      subDelayMs: _store.subDelayMs,
      subEncoding: _store.subEncoding,
    );
  }

  /// 0.2.7: the subtitle style lives in the Flutter overlay
  /// (`SubtitleOverlay`, driven by the store — no mpv write can
  /// change it), so the only mpv writes left are the pipeline ones:
  /// `sub-delay` (proven on the VM with real mpv: it shifts the
  /// `sub-text` emission the overlay reads) and `sub-codepage`
  /// (read when the subtitle file is (re)loaded). Best-effort;
  /// never throws, never touches the UI.
  void _applySubtitlePipeline() {
    unawaited(_applySubtitlePipelineOnce());
  }

  Future<void> _applySubtitlePipelineOnce() async {
    try {
      final Map<String, String> props = _subtitlePipelineProps();
      await Future.wait(<Future<bool>>[
        for (final MapEntry<String, String> entry in props.entries)
          _setMpvProperty(_player, entry.key, entry.value),
      ]);
    } catch (_) {
      // Best-effort only.
    }
  }

  /// Re-select the current subtitle track so a new sub-codepage takes
  /// effect: mpv only reads the encoding when the subtitle file is
  /// (re)loaded, so changing Encoding mid-playback otherwise does
  /// nothing until the next episode. Best-effort; playback continues
  /// either way.
  Future<void> _reloadSubtitleTrack() async {
    final SubtitleTrack current = _player.state.track.subtitle;
    if (current.id == 'no' || current.id == 'auto') return;
    try {
      await _player.setSubtitleTrack(SubtitleTrack.no());
      await _player.setSubtitleTrack(current);
      _applySubtitlePipeline();
    } catch (_) {
      // Best-effort only.
    }
  }

  /// The overlay's style + position, from the current store values
  /// (same values the panel preview shows, so the panel and the
  /// picture can never drift apart).
  TextStyle _subtitleOverlayStyle() {
    final Color color =
        kSubtitleColors[_store.subColorIndex.clamp(
          0,
          kSubtitleColors.length - 1,
        )];
    return buildSubtitleOverlayStyle(
      subSize: _store.subSize,
      subFont: _store.subFont,
      subColor: color,
      subOpacity: _store.subOpacity,
      subBold: _store.subBold,
      subOutline: _store.subOutline,
      subBackgroundMode: _store.subBackgroundMode,
    );
  }

  Alignment _subtitleOverlayAlignment() {
    return subtitleOverlayAlignment(
      subPosition: _store.subPosition,
      subAutoAdjust: _store.subAutoAdjust,
      subManualPercent: _store.subManualPercent,
      controlsVisible: _controlsVisible,
    );
  }

  /// The on-screen subtitle overlay (0.2.7): the app renders
  /// `player.stream.subtitle` itself, styled from the store.
  /// Rebuilds live when the store changes (ListenableBuilder) and
  /// when the controls show/hide (parent setState re-runs the
  /// builder). Never blocks input.
  Widget _buildSubtitleOverlay() {
    return IgnorePointer(
      child: ListenableBuilder(
        listenable: _store,
        builder: (BuildContext context, Widget? _) {
          return StreamBuilder<List<String>>(
            stream: _player.stream.subtitle,
            initialData: _player.state.subtitle,
            builder: (BuildContext context, AsyncSnapshot<List<String>> snap) {
              if (_player.state.track.subtitle.id == 'no') {
                return const SizedBox.shrink();
              }
              return SubtitleOverlay(
                lines: snap.data ?? _player.state.subtitle,
                style: _subtitleOverlayStyle(),
                alignment: _subtitleOverlayAlignment(),
              );
            },
          );
        },
      ),
    );
  }

  // -------------------------------------------- subtitle diagnostics (0.2.7)

  /// Diagnostic readout shown in the Subtitles panel (0.2.7): the
  /// active track, its codec as mpv reports it, and the mpv
  /// rendering state — the only way the next phone test can tell
  /// whether the subtitle pipeline is what the panel claims.
  /// The mpv readback runs only once the player is actually running
  /// (duration known): `getProperty` before init passes a null
  /// handle to native code and segfaults (0.2.6), and it is
  /// time-boxed so it can never stall the UI. '—' = not available.
  String _diagTrack = '—';
  String _diagCodec = '—';
  String _diagSubVisibility = '—';
  String _diagSubAss = '—';

  Future<void> _loadSubtitleDiagnostics() async {
    final SubtitleTrack current = _player.state.track.subtitle;
    final String trackLine = current.id == 'no'
        ? 'Off'
        : '${current.title ?? 'Subtitle'}'
              ' (${current.language ?? '?'}) · ${_shortId(current.id)}';
    if (mounted) setState(() => _diagTrack = trackLine);
    if (_player.state.duration <= Duration.zero) return;
    final PlatformPlayer? platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      final String vis = await platform
          .getProperty('sub-visibility')
          .timeout(const Duration(seconds: 2));
      final String ass = await platform
          .getProperty('sub-ass')
          .timeout(const Duration(seconds: 2));
      String codec = '—';
      try {
        final String trackList = await platform
            .getProperty('track-list')
            .timeout(const Duration(seconds: 2));
        codec = _codecFromTrackList(trackList, current);
      } catch (_) {
        // Codec stays '—'.
      }
      if (!mounted) return;
      setState(() {
        _diagSubVisibility = vis;
        _diagSubAss = ass;
        _diagCodec = codec;
      });
    } catch (_) {
      // Readback unavailable — the track line above still shows.
    }
  }

  static String _shortId(String id) {
    if (id.length <= 40) return id;
    return '…${id.substring(id.length - 40)}';
  }

  /// Codec of the active subtitle track from mpv's `track-list`
  /// JSON: prefer the entry whose title matches the current track,
  /// else the first subtitle entry, else '—'. mpv track ids are
  /// ints; media_kit external-track ids are URLs, so the match is
  /// by title, not id.
  static String _codecFromTrackList(String json, SubtitleTrack current) {
    try {
      final dynamic decoded = jsonDecode(json);
      if (decoded is! List) return '—';
      final List<Map<String, dynamic>> subs = <Map<String, dynamic>>[
        for (final dynamic e in decoded)
          if (e is Map<String, dynamic> && e['type'] == 'sub') e,
      ];
      if (subs.isEmpty) return '—';
      final String title = (current.title ?? '').trim().toLowerCase();
      for (final Map<String, dynamic> e in subs) {
        final String t = (e['title'] as String? ?? '').trim().toLowerCase();
        if (title.isNotEmpty && t == title) {
          return (e['codec'] as String? ?? '—').toString();
        }
      }
      return (subs.first['codec'] as String? ?? '—').toString();
    } catch (_) {
      return '—';
    }
  }

  // ---------------------------------------------------------- AniSkip (0.2.4)

  /// Fetch real Skip Intro / Skip Outro segments for an episode.
  /// AniSkip needs a MAL id: the anime's own, else resolved from its
  /// AniList id (one GraphQL call, cached for the title). No id, no
  /// service, or no AniSkip data -> null, and the player shows no
  /// Skip button. Never throws.
  ///
  /// 0.2.9: (1) AniSkip 400s without `episodeLength` ("Validation
  /// failed: episodeLength NaN"), and the duration is usually still
  /// 0 when this runs at init / episode switch — so the fetch is now
  /// DEFERRED until the real duration is known and never sent
  /// without it; `_onPosition` retries once the duration arrives.
  /// (2) Most catalogue titles have neither a malId nor an
  /// anilistId, so the fetch never started at all — the AniList id
  /// is now resolved by title first (same helper as the season
  /// selector), then the MAL id from it.
  Future<void> _loadSkipTimes(Episode episode) async {
    if (_skipTimesEpisode == episode.number && _skipTimes != null) return;
    _skipTimesEpisode = episode.number;
    int? malId = widget.anime.malId ?? _resolvedMalId;
    if (malId == null) {
      int? anilistId = widget.anime.anilistId;
      anilistId ??= await widget.anilist?.resolveId(widget.anime.title);
      if (anilistId != null) {
        try {
          final Anime? full = await widget.anilist?.mediaById(anilistId);
          malId = full?.malId;
          if (malId != null) _resolvedMalId = malId;
        } catch (_) {
          malId = null;
        }
      }
    }
    if (malId == null) return;
    final int duration = _player.state.duration.inSeconds;
    if (duration <= 0) {
      // Duration not known yet (stream still loading): do NOT fetch
      // without episodeLength — AniSkip 400s. `_onPosition` retries
      // once the duration arrives.
      _skipTimesAwaitingDuration = true;
      return;
    }
    _skipTimesAwaitingDuration = false;
    final SkipTimes? times = await _aniSkip.fetchSkipTimes(
      malId: malId,
      episode: episode.number,
      episodeLength: duration,
    );
    if (!mounted || _skipTimesEpisode != episode.number) return;
    setState(() => _skipTimes = times);
  }

  /// 0.2.9: the AniSkip fetch was deferred until the real duration
  /// was known — retry once now that it has arrived. Called from
  /// `_onPosition` (every position update carries the duration).
  void _maybeRetrySkipTimes() {
    if (_skipTimesAwaitingDuration &&
        _player.state.duration.inSeconds > 0) {
      _skipTimesAwaitingDuration = false;
      unawaited(_loadSkipTimes(_currentEpisode));
    }
  }

  // ------------------------------------------------------------- controls

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 3000), () {
      if (mounted && _player.state.playing) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  /// Single-tap toggle (0.2.5): one tap hides ALL controls, the next
  /// shows them again. The root GestureDetector already
  /// disambiguates: onTap fires only once the double-tap window has
  /// passed, so a double-tap's first tap never toggles. Showing
  /// restarts the 3 s auto-hide; hiding cancels it — hidden stays
  /// hidden until the next tap.
  ///
  /// 0.2.8: a tap that ends a hold-to-2x is ignored — the release
  /// itself is the "stop 2x" action, not a request to toggle the
  /// overlay (see [_holdReleasedAt]).
  void _toggleControls() {
    if (_holdReleasedAt != null &&
        DateTime.now().difference(_holdReleasedAt!).inMilliseconds < 500) {
      _holdReleasedAt = null;
      return;
    }
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      _pokeControls();
    }
  }

  /// Cancel a pending hold-to-2x (finger moved, second finger down,
  /// or a drag started).
  void _cancelHold() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _holdDownPosition = null;
    _holdPointer = null;
  }

  /// Engage 2x: only when the same single finger is still down on
  /// the right side after the hold threshold.
  void _engageHold2x() {
    _holdTimer = null;
    if (_controlsLocked) return;
    if (_hold2x || _pinching || _activePointers.length != 1) return;
    final Offset? down = _holdDownPosition;
    if (down == null) return;
    final double w = MediaQuery.of(context).size.width;
    if (down.dx <= w / 2) return;
    _rateBeforeHold = _rate;
    setState(() {
      _rate = 2.0;
      _hold2x = true;
    });
    // 0.2.63: the picture just jumped to double speed — say so once.
    Haptics.impact();
    unawaited(_player.setRate(2.0));
  }

  /// Release 2x: restore the speed the user had selected before the
  /// hold — never a hardcoded 1x.
  void _disengageHold2x() {
    if (!_hold2x) return;
    final double restore = _rateBeforeHold ?? 1.0;
    _rateBeforeHold = null;
    _holdReleasedAt = DateTime.now();
    setState(() {
      _rate = restore;
      _hold2x = false;
    });
    unawaited(_player.setRate(restore));
  }

  /// Show the controls overlay (single tap, button taps, episode
  /// switches). Double-tap handlers pass `showControls: false`:
  /// a double-tap must ONLY seek / play-pause and leave the overlay
  /// exactly as was (0.2.4 — the old code called this from
  /// _seekBy/_togglePlay, so every double-tap flashed the overlay).
  void _pokeControls({bool showControls = true}) {
    if (showControls && !_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleHide();
  }

  Future<void> _togglePlay({bool showControls = true}) async {
    _pokeControls(showControls: showControls);
    // 0.2.19: while casting, the toggle goes to the TV — the local
    // player stays paused until the cast ends.
    if (_casting) {
      if (_castState.playing) {
        await _cast.pause();
      } else {
        await _cast.play();
      }
      return;
    }
    if (_player.state.playing) {
      await _player.pause();
      // Pausing saves progress right away (Continue Watching + resume).
      _saveProgress();
    } else {
      await _player.play();
    }
  }

  Future<void> _seekBy(
    int seconds, {
    bool showFlash = false,
    bool showControls = true,
  }) async {
    // 0.2.19: while casting, the seek goes to the TV — the local
    // player position is frozen at the cast-start pause point.
    if (_casting) {
      Duration target = _castState.position + Duration(seconds: seconds);
      if (target < Duration.zero) target = Duration.zero;
      final Duration dur = _castState.duration;
      if (dur > Duration.zero && target > dur) target = dur;
      if (showFlash) _flashSeek(seconds < 0, seconds.abs());
      _pokeControls(showControls: showControls);
      await _cast.seek(target);
      return;
    }
    final Duration pos = _player.state.position;
    final Duration dur = _player.state.duration;
    Duration target = pos + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (target > dur) target = dur;
    // Feedback FIRST, seek second: the flash is the user's proof the
    // tap worked, and it must not wait on the seek round-trip (a
    // slow network stream would otherwise leave the tap feeling
    // dead). The seek itself stays best-effort below.
    if (showFlash) _flashSeek(seconds < 0, seconds.abs());
    _pokeControls(showControls: showControls);
    // Best-effort: a rejected seek (no media yet, live edge) must
    // never break the gesture — the flash is the feedback either way.
    try {
      await _player.seek(target);
    } catch (_) {}
  }

  /// Double-tap seek flash: a brief "-10s" / "+10s" badge on the
  /// tapped side (center = play/pause flash). This is what makes the
  /// double-tap feel like it worked — 0.2.1 sought silently.
  void _flashSeek(bool left, int amount) {
    _seekFlashTimer?.cancel();
    setState(() {
      _seekFlashVisible = true;
      _seekFlashLeft = left;
      _seekFlashAmount = amount;
    });
    _seekFlashTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _seekFlashVisible = false);
    });
  }

  void _flashPlayPause() {
    _seekFlashTimer?.cancel();
    setState(() {
      _seekFlashVisible = true;
      _seekFlashLeft = null;
    });
    _seekFlashTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => _seekFlashVisible = false);
    });
  }

  void _cycleSpeed() {
    const List<double> rates = <double>[1.0, 1.25, 1.5, 2.0, 0.5];
    final int i = rates.indexOf(_rate);
    final double next = rates[(i + 1) % rates.length];
    setState(() => _rate = next);
    // 0.2.19: while casting, the rate goes to the TV.
    if (_casting) {
      unawaited(_cast.setRate(next));
    } else {
      unawaited(_player.setRate(next));
    }
    _pokeControls();
  }

  /// Load a resolved stream into the shared player (unmuted).
  ///
  /// 0.2.67: [startAt] carries the position the reload must continue
  /// from (a Sub ↔ Dub switch, another server, the TV's own second).
  /// The target is fed into the same resume machinery the open path
  /// uses, so the verify-and-retry rule in [_onPosition] applies to it
  /// as well — a seek that mpv drops no longer restarts the episode.
  Future<void> _loadStream(ResolvedStream stream, {Duration? startAt}) async {
    // 0.2.11 — THE PICTURE THAT IS ALREADY THERE IS NOT RE-OPENED.
    //
    // The watch page hands this screen the very stream its own player is
    // already showing, through the same mpv instance. Re-opening it here
    // tore the video output down and let it come back on its own: the
    // full screen went BLACK (sound kept playing) and the episode
    // restarted at 00:00 — and the wait for the new open is exactly the
    // "slow" the user feels when the picture should just grow.
    //
    // Same URL, loaded, healthy, and no jump asked for = nothing to load.
    // Every other case (another episode, Sub ⇄ Dub, another server, a
    // retry after an error, a resume target) still re-opens.
    final bool alreadyLive = widget.trailer.loaded &&
        !widget.trailer.isDisposed &&
        widget.trailer.loadError == null &&
        widget.trailer.url == stream.url &&
        (startAt == null || startAt <= const Duration(seconds: 5));
    if (alreadyLive) {
      _currentStream = stream;
      _englishFetchTried = false;
      unawaited(_maybeFetchEnglishSubtitles(stream));
      unawaited(_applyDubSubtitles());
      unawaited(_prepareAirPlay(stream, positionMs: null));
      return;
    }
    if (startAt != null && startAt > const Duration(seconds: 5)) {
      _resumeApplied = true;
      _resumeTarget = startAt.inSeconds.toDouble();
      _resumeSeekAt = DateTime.now();
      _resumeSeekRetried = false;
      _lastProgressSave = DateTime.now();
    }
    await widget.trailer.loadStream(
      stream,
      subtitleLanguage: _store.subtitleLanguage,
      startAt: startAt ?? Duration.zero,
    );
    // 0.2.9: a TV already has the picture — this screen must not play the
    // same episode as well (two sounds). The native side reports the TV
    // state again on every prepare; this makes sure the local picture is
    // silent even if that report lands before the stream does.
    if (AirPlayService.onTv.value) unawaited(_player.pause());
    _englishFetchTried = false;
    unawaited(_maybeFetchEnglishSubtitles(stream));
    // 0.2.35: a dub keeps (or drops) its captions per the setting, and
    // an active AirPlay session follows the new episode/stream.
    unawaited(_applyDubSubtitles());
    // 0.2.49: every loaded episode is AirPlay-ready, so choosing the TV
    // from Now Playing goes straight to the TV (and an active session
    // follows the new episode/stream).
    // 0.2.67: at the same second, not at 00:00.
    unawaited(
      _prepareAirPlay(
        stream,
        positionMs: startAt != null && startAt > Duration.zero
            ? startAt.inMilliseconds
            : null,
      ),
    );
  }

  /// 0.2.65 — the caption track the phone is showing, as a URL the TV
  /// can be given. Only external tracks (mpv stores their URL in `id`)
  /// can be published; "off"/"auto" and embedded tracks return null.
  ({String url, String label, String language})? _activeSubtitleForTv() {
    final SubtitleTrack track = _player.state.track.subtitle;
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
    // returned nothing, so the TV was given no caption track at all. The
    // stream's own caption file is used instead.
    final List<SubtitleInfo> files =
        _currentStream?.subtitles ?? const <SubtitleInfo>[];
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

  /// 0.2.10 — the audio the phone is playing, for the TV. A dub used to
  /// reach the television in Japanese: the hand-off carried the caption
  /// language only, so the TV kept the stream's own default audio. The
  /// app player's current audio track wins; the SUB / DUB choice is the
  /// fallback when the track names no language.
  ({String language, String label}) _activeAudioForTv() {
    final AudioTrack track = _player.state.track.audio;
    return airPlayAudioForTv(
      trackLanguage: track.language,
      trackTitle: track.title,
      subDub: _audioLang,
    );
  }

  /// Register [stream] (plus the caption track on screen) for AirPlay.
  /// [positionMs] overrides the local player's position — a reload
  /// knows its start second before the player does (0.2.67).
  Future<void> _prepareAirPlay(ResolvedStream stream, {int? positionMs}) async {
    final ({String url, String label, String language})? sub =
        _activeSubtitleForTv();
    final ({String language, String label}) audio = _activeAudioForTv();
    await _airplay.prepare(
      url: stream.url,
      headers: stream.headers,
      language: sub?.language ?? 'en',
      positionMs: positionMs ?? _player.state.position.inMilliseconds,
      subtitleUrl: sub?.url,
      subtitleLabel: sub?.label ?? 'English',
      durationMs: _player.state.duration.inMilliseconds,
      // 0.2.67: the TV gets the same Delay the phone's captions use.
      subtitleDelayMs: _store.subDelayMs,
      // 0.2.10: the TV plays the phone's audio (the dub, not Japanese).
      audioLanguage: audio.language,
      audioLabel: audio.label,
    );
  }

  /// 0.2.35 — "Subtitles on dub". Honours the Settings switch whenever
  /// the audio is a dub: on = an English caption track is selected (or
  /// the current one kept), off = captions go away on dub playback.
  /// Runs after every load, so a SUB -> DUB switch applies it too.
  Future<void> _applyDubSubtitles() async {
    if (_audioLang != 'Dub') return;
    try {
      if (!_store.subsOnDub) {
        await _player.setSubtitleTrack(SubtitleTrack.no());
        if (mounted) setState(() {});
        return;
      }
      final SubtitleTrack current = _player.state.track.subtitle;
      if (current.id != 'no' && current.id != 'auto') return;
      final List<SubtitleTrack> candidates = <SubtitleTrack>[
        ..._player.state.tracks.subtitle.where(
          (SubtitleTrack t) => t.id != 'no' && t.id != 'auto',
        ),
        ...widget.trailer.streamSubtitles,
      ];
      SubtitleTrack? english;
      for (final SubtitleTrack t in candidates) {
        if (MiruroResolver.isEnglishLabel('${t.title} ${t.language}')) {
          english = t;
          break;
        }
      }
      if (english == null) return;
      await _player.setSubtitleTrack(english);
      if (mounted) setState(() {});
      _syncTvCaptions();
    } catch (_) {
      // Captions are best-effort; playback continues without them.
    }
  }

  /// 0.2.35, reworked 0.2.45 — AirPlay.
  ///
  /// mpv draws into a Flutter texture, so iOS can only send its AUDIO
  /// to a TV. The old hand-off waited for the audio route to read as
  /// AirPlay and then started a bare `AVPlayer`; in practice the phone
  /// kept playing the picture while the TV got the sound.
  ///
  /// Now the tap opens the native player (`AVPlayerViewController`,
  /// external playback on) playing this exact stream. The AirPlay
  /// button in ITS controls sends the whole player — picture, sound and
  /// the stream's caption tracks — to the TV. Dismissing it resumes mpv
  /// here, at the same episode.
  Future<void> _onAirPlayTap() async {
    if (_airplayActive) {
      await _airplay.stop();
      return;
    }
    final ResolvedStream? stream = _currentStream;
    if (stream == null) {
      _snack('Nothing to send to the TV yet');
      return;
    }
    final ({String url, String label, String language})? sub =
        _activeSubtitleForTv();
    final int positionMs = _player.state.position.inMilliseconds;
    final int durationMs = _player.state.duration.inMilliseconds;
    // 0.2.65 — ONE TAP WHEN THE TV IS ALREADY CONNECTED. The old flow
    // always opened Apple's list, even with the TV already picked, so
    // "play on my TV" looked like "choose a TV again". A connected TV
    // now gets the picture straight away.
    if (await _airplay.isActive()) {
      final ({String language, String label}) audio = _activeAudioForTv();
      final bool sent = await _airplay.play(
        url: stream.url,
        headers: stream.headers,
        language: sub?.language ?? 'en',
        positionMs: positionMs,
        subtitleUrl: sub?.url,
        subtitleLabel: sub?.label ?? 'English',
        durationMs: durationMs,
        subtitleDelayMs: _store.subDelayMs,
        audioLanguage: audio.language,
        audioLabel: audio.label,
      );
      if (!mounted) return;
      if (sent) {
        _snack(_airplayTvName == null
            ? 'Playing on your TV'
            : 'Playing on $_airplayTvName');
        return;
      }
    }
    // 0.2.50: the button only asks WHICH TV. Picking one hands the
    // episode over automatically — the app keeps its own screen.
    // 0.2.53: awaited, and with the current position — the picker
    // needs the loopback stream registered BEFORE it opens, and the
    // TV should continue where the phone is, not at 00:00.
    await _prepareAirPlay(stream);
    if (!mounted) return;
    final bool shown = await _airplay.showPicker();
    if (!mounted) return;
    if (!shown) _snack('AirPlay is not available on this device');
  }

  /// The TV started playing the episode: pause the local picture (the
  /// audio would double otherwise) and mark the button active.
  void _onAirPlayStarted() {
    if (!mounted) return;
    final bool firstTime = !_airplayActive;
    unawaited(_player.pause());
    setState(() => _airplayActive = true);
    // 0.2.65: name the TV it is playing on, so the button reads like
    // "your TV" rather than a generic AirPlay icon.
    unawaited(
      _airplay.currentRouteName().then((String? name) {
        if (mounted && name != null && name.isNotEmpty) {
          setState(() => _airplayTvName = name);
        }
      }),
    );
    // 0.2.9: one notice per hand-off. The native side repeats `started`
    // when a new episode is handed to a TV that already has the picture,
    // and a second notice for every episode would be noise.
    if (!firstTime) return;
    _snack(_airplayTvName == null
        ? 'Playing on your TV'
        : 'Playing on $_airplayTvName');
  }

  /// 0.2.9 — WHAT THE PHONE SHOWS WHILE THE TV PLAYS.
  ///
  /// The local picture is paused during a hand-off, and iOS let the phone
  /// go dark on top of that: the user could not see or use the app while
  /// the episode played on the TV. The video itself is skipped from the
  /// tree while a TV has it (the poster behind it shows instead), and this
  /// card says where the picture is and offers the way back.
  Widget _buildTvStage() {
    final String name = _airplayTvName?.trim() ?? '';
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.airplay_rounded,
              color: Colors.white,
              size: 40,
            ),
            const SizedBox(height: 12),
            Text(
              name.isEmpty ? 'Playing on your TV' : 'Playing on $name',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'You can keep using the app — the episode stays on the TV.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: () => unawaited(_airplay.stop()),
              icon: const Icon(Icons.stop_circle_outlined, size: 18),
              label: const Text('Stop the TV'),
              style: TextButton.styleFrom(foregroundColor: Colors.white),
            ),
          ],
        ),
      ),
    );
  }

  void _onAirPlayFailed(String message) {
    if (!mounted) return;
    setState(() {
      _airplayActive = false;
      _airplayTvName = null;
    });
    unawaited(_player.play());
    // 0.2.66: add what the relay saw. "The TV never reached this phone"
    // and "the source refused this phone" look the same on screen but
    // need opposite fixes.
    final String? note = _airplay.lastHandOffNote();
    _snack(note == null ? message : '$message $note');
  }

  /// 0.2.10 — the AUDIO track changed while a TV has the picture: send
  /// the same choice to the television, so a Sub → Dub move in this
  /// screen is not heard only on the phone.
  void _syncTvAudio() {
    final ResolvedStream? stream = _currentStream;
    if (!_airplayActive || stream == null) return;
    unawaited(_prepareAirPlay(stream));
  }

  /// 0.2.66 — the caption track changed while a TV has the picture:
  /// publish the new one to the relay, so the TV's next hand-off (and
  /// its caption menu) carries the captions the phone is showing.
  void _syncTvCaptions() {
    final ResolvedStream? stream = _currentStream;
    if (!_airplayActive || stream == null) return;
    unawaited(_prepareAirPlay(stream));
  }

  /// The TV stopped (route lost, or the user stopped AirPlay): come
  /// back to the in-app player instead of leaving it paused forever.
  ///
  /// 0.2.64: at the TV's own position. The phone used to resume at the
  /// hand-off point — usually the start — which looked like the same
  /// episode playing again.
  void _onAirPlayClosed(int positionMs) {
    if (!mounted) return;
    setState(() {
      _airplayActive = false;
      _airplayTvName = null;
    });
    // 0.2.67: store the TV's position — the local player is paused at
    // the hand-off point, so without this the next open of this episode
    // (Continue Watching, Sub ↔ Dub) restarted at the old spot.
    if (positionMs > 5000) {
      final Duration at = Duration(milliseconds: positionMs);
      final Duration dur = _player.state.duration;
      _saveProgressAt(at, dur > Duration.zero ? dur : at);
    }
    // A deliberate stop (a reload is waiting for this number): hand the
    // position over and leave the seek/play to the caller.
    final Completer<int>? wait = _tvStopWait;
    _tvStopWait = null;
    if (wait != null) {
      if (!wait.isCompleted) wait.complete(positionMs);
      return;
    }
    if (positionMs > 5000) {
      _resumeApplied = true;
      unawaited(_player.seek(Duration(milliseconds: positionMs)));
    }
    unawaited(_player.play());
  }

  /// 0.2.67 — where the TV really was, asked BEFORE its session ends.
  /// A reload (Sub ↔ Dub, another server) must continue at the TV's
  /// second, but the phone's own player is paused at the hand-off point
  /// while the TV plays. Closing the TV session reports its position
  /// through `AirPlayService.closed`; this waits for that one number.
  /// Zero when no TV is playing (or the answer never came).
  Future<Duration> _tvPositionBeforeStop() async {
    if (!_airplayActive) return Duration.zero;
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

  /// 0.2.27 — the pause + background repro (user, 2026-11-25
  /// 02:30): watch → PAUSE → switch to the chat app (AniBee
  /// backgrounded) → return → "Couldn't load episode" over the
  /// frame that had been playing fine. While the app is suspended
  /// iOS kills mpv's connections, so the dead stream must be
  /// re-resolved on return — never greeted with a fatal error.
  /// (Signed-URL expiry was ruled out by live probe: the
  /// original variant + segment URLs still serve at +10 and +15
  /// min for both Miruro and AniKoto.) Recorded on
  /// backgrounding; the resume branch reconnects only when the
  /// trailer is actually in the error state.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _wasBackgrounded = true;
      _wasPlayingBeforeBackground = _player.state.playing;
      _saveProgress();
    } else if (state == AppLifecycleState.resumed) {
      if (!_wasBackgrounded) return;
      _wasBackgrounded = false;
      if (_casting || _reconnectInFlight) return;
      if (widget.trailer.loadError != null) {
        unawaited(_reconnectCurrentEpisode());
      }
    }
  }

  /// 0.2.27 — re-resolve the CURRENT episode (fresh signed
  /// URLs) and reload it at the saved position, with a brief
  /// "Reconnecting…" state. Only if the re-resolve ALSO fails
  /// does the error screen stay up (the trailer's loadError is
  /// left untouched on a null resolve, and a failed load sets it
  /// again). Prior play state is restored: stays paused if he
  /// paused, resumes playing if it was playing — [forcePlay]
  /// (manual Retry) always resumes playing.
  Future<void> _reconnectCurrentEpisode({bool forcePlay = false}) async {
    if (_reconnectInFlight || !mounted) return;
    _reconnectInFlight = true;
    // 0.2.28: the reconnect seeks inline to resumeAt — drop any
    // stale open-time resume target so _onPosition can't re-seek
    // to it after the reload.
    _resumeTarget = null;
    _resumeSeekAt = null;
    _resumeSeekRetried = false;
    // Capture the position before the dead stream is replaced.
    final Duration resumeAt = _player.state.position;
    final bool wasPlaying = forcePlay || _wasPlayingBeforeBackground;
    setState(() {
      _reconnecting = true;
      _resolving = true;
    });
    try {
      ResolvedStream? stream;
      if (widget.onResolveEpisode != null) {
        stream = await widget.onResolveEpisode!(_currentEpisode, _audioLang);
      }
      if (!mounted) return;
      if (stream == null) return;
      _currentStream = stream;
      await _loadStream(stream);
      if (!mounted) return;
      if (resumeAt > const Duration(seconds: 5)) {
        unawaited(_player.seek(resumeAt));
      }
      if (wasPlaying) unawaited(_player.play());
    } finally {
      if (mounted) {
        setState(() {
          _reconnecting = false;
          _resolving = false;
        });
      }
      _reconnectInFlight = false;
    }
  }

  /// 0.2.27 — the error screen's Retry re-resolves FRESH URLs
  /// instead of replaying the dead one (`trailer.retry()` only
  /// re-opens the same signed URL that just died). Without a
  /// resolver (tests / trailer-only playback) it falls back to
  /// the old same-URL retry.
  Future<void> _retryLoad() async {
    if (_reconnectInFlight) return;
    if (_casting || widget.onResolveEpisode == null) {
      unawaited(widget.trailer.retry());
      return;
    }
    await _reconnectCurrentEpisode(forcePlay: true);
  }

  /// When the playing stream carries no English subtitles (0.2.1:
  /// JJK's stream had Arabic only), fetch English tracks for the
  /// episode from the justanime providers and add the first one.
  /// Best-effort and silent — the sheet keeps working either way.
  Future<void> _maybeFetchEnglishSubtitles(ResolvedStream stream) async {
    if (_englishFetchTried) return;
    _englishFetchTried = true;
    final String lang = _store.subtitleLanguage;
    if (lang == 'off' || (lang != 'auto' && lang != 'en')) return;
    if (stream.subtitles.any(
      (SubtitleInfo s) => MiruroResolver.isEnglishLabel(s.label),
    )) {
      return;
    }
    // Let mpv's own (HLS rendition) tracks arrive first.
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted) return;
    final bool mpvHasEnglish = _player.state.tracks.subtitle.any(
      (SubtitleTrack t) =>
          MiruroResolver.isEnglishLabel(t.title) ||
          (t.language ?? '').toLowerCase().startsWith('en'),
    );
    if (mpvHasEnglish) return;
    final List<SubtitleInfo> fetched = await _resolver.fetchSubtitlesOnly(
      anime: widget.anime,
      episodeNumber: _currentEpisode.number,
    );
    if (!mounted) return;
    final SubtitleInfo? english = fetched
        .where((SubtitleInfo s) => MiruroResolver.isEnglishLabel(s.label))
        .firstOrNull;
    if (english == null) return;
    if (_player.state.tracks.subtitle.any(
      (SubtitleTrack t) => MiruroResolver.isEnglishLabel(t.title),
    )) {
      return;
    }
    await widget.trailer.addExternalSubtitle(english);
    if (mounted) setState(() {});
  }

  void _selectEpisode(Episode episode) {
    if (episode.number == _currentEpisode.number) return;
    final Episode previous = _currentEpisode;
    // Save the old episode's position before leaving it. While a TV has
    // the picture our own player is paused at the hand-off point, so its
    // position is meaningless — the TV's finish was already recorded.
    if (!_airplayActive) _saveProgress();
    setState(() {
      _currentEpisode = episode;
      _autoplayShown = false;
      _autoplayVisible = false;
      _autoplayCancelled = false;
      _autoplayTimer?.cancel();
      _autoplayTimer = null;
      _completedPushEpisode = null;
      _resumeApplied = true; // resume handled inline below
      // 0.2.28: drop any stale open-time resume target — the
      // inline seek below owns the new episode's position.
      _resumeTarget = null;
      _resumeSeekAt = null;
      _resumeSeekRetried = false;
    });
    widget.onEpisodeChanged?.call(episode);
    // 0.2.4: real AniSkip data for the new episode.
    unawaited(_loadSkipTimes(episode));
    // M2: a real stream per episode — resolve the new one. Failure
    // keeps the current episode playing (never a blank screen).
    if (widget.onResolveEpisode != null) {
      unawaited(_switchToEpisode(episode, previous));
      return;
    }
    final double? saved = _store.resumePositionFor(
      widget.anime,
      episode.number,
    );
    unawaited(
      _player.seek(
        saved != null && saved > 10
            ? Duration(seconds: saved.round())
            : Duration.zero,
      ),
    );
    if (!_airplayActive) unawaited(_player.play());
    _pokeControls();
  }

  Future<void> _switchToEpisode(Episode episode, Episode previous) async {
    setState(() => _resolving = true);
    final ResolvedStream? stream = await widget.onResolveEpisode!(
      episode,
      _audioLang,
    );
    if (!mounted) return;
    if (stream == null) {
      setState(() {
        _currentEpisode = previous;
        _resolving = false;
      });
      _snack('Could not find sources for episode ${episode.number}');
      return;
    }
    _currentStream = stream;
    // 0.2.19: while casting, the new episode loads on the TV —
    // the local player stays paused. A cast-only stream (TV-side
    // play state) has no local resume to seek to.
    if (_casting) {
      await _castLoadCurrent();
      if (!mounted) return;
      setState(() => _resolving = false);
      _pokeControls();
      return;
    }
    // 0.2.67: the episode's own saved spot travels with the load, so the
    // seek can be verified instead of silently dropped.
    final double? saved = _store.resumePositionFor(
      widget.anime,
      episode.number,
    );
    await _loadStream(
      stream,
      startAt: saved != null && saved > 10
          ? Duration(seconds: saved.round())
          : Duration.zero,
    );
    if (!mounted) return;
    setState(() => _resolving = false);
    // 0.2.64: a TV has this episode — the phone stays paused so the
    // sound does not double under the TV.
    if (!_airplayActive) unawaited(_player.play());
    _pokeControls();
  }

  /// End of playback (mpv `completed` at EOF, 0.2.10): the player
  /// PAUSES and the Up-next card shows — the episode NEVER restarts.
  /// (Before this, `PlaylistMode.single` looped the media, so EP 2
  /// silently replayed from 00:00 and no card ever appeared.)
  /// - The early card is already up (autoplay ON, countdown
  ///   running): nothing to do — the timer advances as usual.
  /// - The user cancelled the early card: respect it, stay paused
  ///   with no card.
  /// - Otherwise (autoplay OFF, or the early trigger never fired):
  ///   show the card — WITH the 5 s countdown when autoplay is on,
  ///   paused with NO countdown when it is off, waiting for the user.
  /// - No next episode (last one): just pause, no card.
  void _onPlaybackCompleted() {
    if (!mounted) return;
    unawaited(_player.pause());
    _saveProgress();
    _handleEpisodeEnd();
  }

  /// Shared end-of-episode behaviour, for the phone and for the TV.
  void _handleEpisodeEnd() {
    if (!mounted) return;
    _pokeControls();
    // 0.2.11: sleep timer set to "end of episode" — stop here. No
    // Up-next card, no advance; the timer is spent.
    if (_sleepAtEpisodeEnd) {
      _sleepMode = _SleepMode.off;
      _snack('Sleep timer — playback stopped.');
      return;
    }
    if (_autoplayShown || _autoplayCancelled) return;
    if (_nextEpisode == null) {
      // 0.2.7 — THE SEASON IS OVER. The last episode of a season is not
      // the end of the story: with autoplay on, the caller takes over and
      // starts the next season / movie / OVA instead of stopping here.
      if (_store.autoplayNext && widget.onSeasonEnd != null) {
        widget.onSeasonEnd!();
      }
      return;
    }
    _autoplayShown = true;
    _showAutoplayOverlay(withCountdown: _store.autoplayNext);
  }

  /// 0.2.64 — the TV finished the episode (AirPlay).
  ///
  /// The phone's own player is PAUSED while a TV plays, so it never sees
  /// the end of the episode; the TV's end used to leave the app with
  /// nothing to do, the AirPlay session dropped, and the phone replayed
  /// the episode it had just watched with the sound still going to the
  /// TV. Now the finish is recorded here and the same up-next path the
  /// phone uses takes over — with autoplay on, the next episode loads
  /// and the TV keeps going.
  void _onAirPlayFinished(int positionMs) {
    if (!mounted) return;
    unawaited(_player.pause());
    final int endMs = positionMs > 0
        ? positionMs
        : _player.state.duration.inMilliseconds;
    if (endMs > 0) {
      final Duration at = Duration(milliseconds: endMs);
      _saveProgressAt(at, at);
    }
    // 0.2.67 — THE TV'S END IS THE END. The phone's player is paused at
    // the hand-off point, so the "3 s before the end" trigger that opens
    // the up-next card never fired on the phone; on a second episode it
    // could also already be marked shown. Start the card fresh here, or
    // the TV simply stopped between episodes (the report: "it doesn't
    // auto play to the next episode on AirPlay").
    _autoplayTimer?.cancel();
    _autoplayTimer = null;
    _autoplayShown = false;
    _handleEpisodeEnd();
  }

  void _showAutoplayOverlay({bool withCountdown = true}) {
    // 0.2.11: the countdown comes from Settings → Player (3/5/10 s),
    // not the old hardcoded 5.
    _autoplayCountdown = _store.autoplayCountdownSeconds;
    _autoplayTimer?.cancel();
    _autoplayTimer = null;
    if (withCountdown) {
      _autoplayTimer = Timer.periodic(const Duration(seconds: 1), (Timer t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        if (_autoplayCountdown <= 1) {
          t.cancel();
          final Episode? next = _nextEpisode;
          if (next != null) _selectEpisode(next);
        } else {
          setState(() => _autoplayCountdown -= 1);
        }
      });
    }
    _autoplayVisible = true;
    setState(() {});
  }

  // ------------------------------------------------------------------- PiP

  /// 0.2.9: the ONE short line the user ever sees when PiP fails.
  /// The raw native diagnostic (PGPegasusErrorDomain … + the diag
  /// counters) goes to the log only — never to the banner.
  static const String _pipFailedMessage = 'PiP nahi khula — dobara try karo.';

  /// Test seam: the short PiP-failure line (the raw native diagnostic
  /// must never reach the user).
  @visibleForTesting
  String get pipFailedMessageForTest => _pipFailedMessage;

  /// 0.2.12: PiP seek-after-ready helpers live at top level
  /// ([waitForDuration], [seekNeedsRetry]) so tests can drive them
  /// directly — the old `@visibleForTesting` statics sat on the
  /// private state class and were unreachable from tests.


  Future<void> _enterPip() async {
    if (_pipBusy || _pipPlayer != null) return;
    // 0.2.19: PiP and Cast both take the video away from this
    // screen — one at a time. Casting already owns the stream.
    if (_casting) {
      _snack('Casting is on — stop casting first.');
      return;
    }
    final String? url = widget.trailer.url;
    if (url == null) {
      _snack('No video loaded yet');
      return;
    }
    if (!await AnibeeMpvPip.isSupported) {
      _snack('Picture-in-Picture is not available on this device');
      return;
    }
    _pipBusy = true;
    final Duration pos = _player.state.position;
    final Duration dur = _player.state.duration;
    // The main player keeps playing until the PiP layer is primed —
    // pausing it first would freeze the picture for the whole wait.
    final bool wasPlaying = _player.state.playing;
    final AnibeeMpvPip bridge = AnibeeMpvPip();
    Player? pipPlayerForCleanup;
    try {
      final Player pipPlayer = Player();
      pipPlayerForCleanup = pipPlayer;
      // Software renderer: the fork's frame tap feeds the native window.
      final VideoController pipController = VideoController(
        pipPlayer,
        configuration: const VideoControllerConfiguration(
          enableHardwareAcceleration: false,
          hwdec: 'videotoolbox-copy',
        ),
      );
      await _setMpvProperty(pipPlayer, 'hwdec', 'videotoolbox-copy');
      await pipPlayer.open(
        Media(
          url,
          httpHeaders: _currentStream?.headers ?? const <String, String>{},
        ),
      );
      // 0.2.12: NEVER seek before the HLS has loaded. The old code
      // sought immediately after open, while duration was still 0 —
      // mpv drops that seek and playback starts at 0 (user report:
      // "PiP on karne se episode start se chalu hota hai"). Wait for
      // a real duration first, seek, then read the position back and
      // re-seek once if it didn't stick.
      await waitForDuration(() async => pipPlayer.state.duration);
      await pipPlayer.seek(pos);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (seekNeedsRetry(
        target: pos,
        position: pipPlayer.state.position,
      )) {
        await pipPlayer.seek(pos);
      }
      await pipPlayer.setVolume(_player.state.volume);
      await pipPlayer.setRate(_rate);
      await pipPlayer.play();

      bridge.onPipStarted = () {
        if (mounted) setState(() => _inPip = true);
      };
      bridge.onPipStopped = (bool restored) async {
        await _restoreFromPip();
      };
      bridge.onPipFailed = (String reason) async {
        debugPrint('Anibee PiP failed: $reason');
        if (mounted) _snack(_pipFailedMessage);
        await _restoreFromPip();
      };
      bridge.onPipSetPlaying = (bool playing) {
        if (playing) {
          unawaited(pipPlayer.play());
        } else {
          unawaited(pipPlayer.pause());
        }
      };
      bridge.onPipSkip = (int seconds) {
        unawaited(
          pipPlayer.seek(pipPlayer.state.position + Duration(seconds: seconds)),
        );
      };
      await bridge.prepare(
        position: pos,
        duration: dur,
        playing: true,
        rate: _rate,
      );
      // 0.2.9: do NOT enter until the layer holds a frame. The Swift
      // side polls only ~3 s for `possible`, and the pip player's
      // first frame (HLS open + seek + decode) routinely takes
      // longer — the old code entered immediately and failed with
      // primed=false / ingest=0. Wait here (main player still
      // playing); on timeout fail short and leave the main player
      // exactly as it was.
      if (!await bridge.waitForPrime()) {
        String diag = '';
        try {
          diag = await bridge.diag;
        } catch (_) {}
        debugPrint('Anibee PiP never primed: $diag');
        await bridge.dispose();
        await pipPlayer.dispose();
        if (mounted) _snack(_pipFailedMessage);
        return;
      }
      await _player.pause();
      // Refresh the scrubber position: it advanced while we waited.
      await bridge.updateState(
        position: _player.state.position,
        duration: _player.state.duration,
        playing: true,
        rate: _rate,
      );
      final bool ok = await bridge.enterPiP();
      if (!ok) {
        // Start refused even primed: resume the main player — the
        // old code left it paused with no window.
        await bridge.dispose();
        await pipPlayer.dispose();
        if (wasPlaying) await _player.play();
        if (mounted) _snack(_pipFailedMessage);
        return;
      }
      _pipPlayer = pipPlayer;
      _pipController = pipController;
      _pipBridge = bridge;
    } catch (e) {
      debugPrint('Anibee PiP failed: $e');
      await bridge.dispose();
      await pipPlayerForCleanup?.dispose();
      if (wasPlaying && !_player.state.playing) {
        await _player.play();
      }
      if (mounted) _snack(_pipFailedMessage);
      await _restoreFromPip();
    } finally {
      _pipBusy = false;
    }
  }

  Future<void> _restoreFromPip() async {
    final Player? pipPlayer = _pipPlayer;
    if (pipPlayer == null) return;
    final Duration pos = pipPlayer.state.position;
    final bool wasPlaying = pipPlayer.state.playing;
    await _pipBridge?.suspend();
    _pipPlayer = null;
    _pipController = null;
    _pipBridge = null;
    _inPip = false;
    await pipPlayer.dispose();
    await _player.seek(pos);
    if (wasPlaying) await _player.play();
    if (mounted) setState(() {});
  }

  void _teardownPip() {
    final Player? pipPlayer = _pipPlayer;
    _pipPlayer = null;
    _pipController = null;
    final AnibeeMpvPip? bridge = _pipBridge;
    _pipBridge = null;
    _inPip = false;
    if (bridge != null) unawaited(bridge.exitPiP());
    if (pipPlayer != null) unawaited(pipPlayer.dispose());
  }

  // ------------------------------------------------------------ Chromecast
  // 0.2.19: Google Cast (default receiver CC1AD845) — the TV plays
  // while the phone is the remote. The player talks to the Cast SDK
  // only through [CastService] (injected for tests, real
  // GoogleCastService lazily otherwise). One short plain Hinglish
  // line is all the user ever sees for a Cast failure; the raw
  // diagnostic goes to the log only (see cast_service.dart).
  //
  // Honest limits (user was told): subtitles do NOT show on the TV
  // (Flutter overlay); local downloads (file://) cannot be cast.
  // 0.2.21: Referer-gated HLS (Miruro/AniKoto — the CDN 403s the
  // TV's direct fetch) goes through the local relay
  // (cast_relay.dart): the phone fetches with the Referer and
  // re-serves the stream to the TV. The relay only runs while a
  // cast is active and the app is in the foreground — background
  // the app and the TV stalls; the load-verdict / idle-error
  // handling ends the cast cleanly if it persists. A failed TV
  // load stays local and shows one short line.

  /// One short line the user sees when a Cast device cannot be
  /// reached (connection timeout, device gone).
  static const String _castConnectFailedMessage =
      'Could not connect to the TV — please try again.';

  /// One short line when the TV rejects the stream (expired signed
  /// link, referer-gated source).
  static const String _castLoadFailedMessage =
      'Could not play on TV — this link does not open on the TV.';

  /// One short line when the current video cannot be cast at all
  /// (local download).
  static const String _castNotCastableMessage =
      'This video cannot be played on TV.';

  /// One short line when the Cast button is tapped with no video.
  static const String _castNoVideoMessage = 'No video is playing right now.';

  /// Best-effort early Cast init (0.2.20): never throws, never
  /// blocks the player — a failed init just means the picker-open
  /// init reports it then.
  Future<void> _initCastEarly() async {
    try {
      await _cast.ensureInitialized();
    } on CastException catch (e) {
      debugPrint('Anibee Cast early init failed: $e');
    }
  }

  /// Cast button tap: already casting → stop and resume local;
  /// connecting → ignore; otherwise check the stream can be cast
  /// and open the device picker.
  Future<void> _onCastButton() async {
    if (_casting) {
      await _endCastAndResumeLocal();
      return;
    }
    if (_castConnecting) return;
    final ResolvedStream? stream = _currentStream;
    final String? url = stream?.url ?? widget.trailer.url;
    if (url == null || url.isEmpty) {
      _snack(_castNoVideoMessage);
      return;
    }
    if (!isCastableUrl(url)) {
      _snack(_castNotCastableMessage);
      return;
    }
    // 0.2.22: start the relay BEFORE the picker opens when this
    // stream needs it, so the picker can show the live relay URL
    // (the user can open it in another phone's browser to test
    // reachability) — or the reason it did not start. Starting is
    // fast (LAN IP + bind, no network fetch yet); picking a device
    // reuses the running relay.
    _lastCastUsedRelay = needsCastRelay(url);
    if (_lastCastUsedRelay) {
      await _castUrlFor(url);
    }
    _showCastPicker();
  }

  /// Device picker (0.2.20): frosted dark-glass sheet (same glass
  /// pattern as the nav pill — BackdropFilter blur + thin light
  /// border), drag-handle pill straddling the top edge, compact
  /// content-sized height. Discovery runs while it is open. The
  /// empty state first shows 'Searching…' while discovery is still
  /// running, then 'No Cast devices found' — the two must never be
  /// confused.
  ///
  /// Discovery note (0.2.20, phone-proven 2026-11-24): the user's
  /// DishHome stick is visible to official YouTube on the same
  /// iPhone, but AniBee 0.2.19 showed nothing. Root cause, from the
  /// flutter_chrome_cast 1.2.9 plugin source: its iOS discovery
  /// method-channel handler is EMPTY — Dart start/stopDiscovery are
  /// no-ops that never reach GCKDiscoveryManager — and the plugin
  /// stops discovery on every app-backgrounding with no restart
  /// path. The app therefore starts Cast discovery when the player
  /// opens (see initState) and the picker reads the cached device
  /// list; the Dart devices stream itself replays fine
  /// (BehaviorSubject) and the plist/permission are correct.
  Future<void> _showCastPicker() async {
    final CastService cast = _cast;
    await cast.ensureInitialized();
    if (!mounted) return;
    unawaited(cast.startDiscovery());
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        // 0.2.22: the relay URL (or its start-failure reason) for
        // this stream — the relay was started before the picker
        // opened, so this is final, not a guess.
        final String? relayLine = _castPickerRelayLine();
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF1C1C1F),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.08),
                      ),
                    ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            const Text(
                              'Cast to TV',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'TV and phone must be on the same Wi-Fi.',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 16),
                            // 0.2.22: relay diagnostics line — the
                            // live relay URL (open it in another
                            // phone's browser to test reachability)
                            // or the reason the relay did not start.
                            // Only for Referer-gated streams; direct
                            // casts show nothing here.
                            if (relayLine != null) ...<Widget>[
                              Text(
                                relayLine,
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 12),
                            ],
                            StreamBuilder<List<CastDevice>>(
                              stream: cast.devices,
                              initialData: cast.currentDevices,
                              builder: (
                                BuildContext context,
                                AsyncSnapshot<List<CastDevice>> snapshot,
                              ) {
                                final List<CastDevice> devices =
                                    snapshot.data ?? const <CastDevice>[];
                                if (devices.isEmpty) {
                                  return const Center(
                                    child: _CastPickerEmptyState(),
                                  );
                                }
                                return ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxHeight: 300,
                                  ),
                                  child: ListView.builder(
                                    shrinkWrap: true,
                                    padding: EdgeInsets.zero,
                                    itemCount: devices.length,
                                    itemBuilder:
                                        (BuildContext context, int index) {
                                      final CastDevice device =
                                          devices[index];
                                      // Transparent Material: the glass
                                      // Container is a DecoratedBox with a
                                      // background color, so without this
                                      // the ListTile ink splashes would be
                                      // hidden (and Flutter asserts).
                                      return Material(
                                        color: Colors.transparent,
                                        child: ListTile(
                                          contentPadding: EdgeInsets.zero,
                                          leading: const Icon(
                                            Icons.cast_rounded,
                                            color: Colors.white70,
                                          ),
                                          title: Text(
                                            device.name,
                                            style: const TextStyle(
                                              color: Colors.white,
                                            ),
                                          ),
                                          subtitle: device.model == null
                                              ? null
                                              : Text(
                                                  device.model!,
                                                  style: const TextStyle(
                                                    color: Colors.white54,
                                                  ),
                                                ),
                                          onTap: () {
                                            Navigator.of(context).pop();
                                            unawaited(_connectAndCast(device));
                                          },
                                        ),
                                      );
                                    },
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                ),
                // Drag-handle pill straddling the sheet's top edge.
                Positioned(
                  top: -7,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      width: 40,
                      height: 5,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    unawaited(cast.stopDiscovery());
    // Picker dismissed without a pick: stop the relay started for
    // it — unless a cast is starting. The device tap sets
    // `_castConnecting` synchronously (before the sheet finishes
    // closing), so a true value here means a cast is on its way
    // and the relay must stay up.
    if (!_castConnecting && !_casting) {
      await _stopCastRelay();
    }
  }

  /// Connect to [device], then load the current stream on the TV at
  /// the current position. A connect failure or a TV load failure
  /// shows one short line and stays local.
  Future<void> _connectAndCast(CastDevice device) async {
    if (_castConnecting || _casting) return;
    setState(() => _castConnecting = true);
    bool connected = false;
    try {
      connected = await _cast.connect(device);
    } on CastException catch (e) {
      debugPrint('Anibee Cast connect failed: $e');
    }
    if (!mounted) return;
    if (!connected) {
      setState(() => _castConnecting = false);
      // The relay started for the picker is not needed — no cast.
      await _stopCastRelay();
      _snack(_castConnectFailedMessage);
      return;
    }
    final bool loaded = await _startCasting();
    if (!mounted) return;
    setState(() => _castConnecting = false);
    if (!loaded) {
      unawaited(_cast.disconnect());
      _snack(_castLoadFailedMessage, detail: _castLoadDiagnostic());
    }
  }

  /// Small grey diagnostics line for the Cast picker (0.2.22): the
  /// live relay URL when the relay is running (the user can open it
  /// in another phone's browser to test reachability), or the reason
  /// the relay did not start. Null when this stream casts directly
  /// (no relay) — the picker stays unchanged there.
  String? _castPickerRelayLine() {
    if (!_lastCastUsedRelay) return null;
    final CastRelay? relay = _currentRelay;
    if (relay == null) return null;
    final CastRelayDiagnostics d = relay.snapshot();
    if (d.startFailureReason != null) {
      return 'Relay off: ${d.startFailureReason}';
    }
    final String? url = d.relayUrl;
    if (url == null) return null;
    return 'Relay: $url';
  }

  /// Diagnostic detail for a failed Cast load, computed from the
  /// relay's own observations (0.2.22) — never guessed. Null when
  /// the stream casts directly (no relay involved): the load-failed
  /// line stands alone there. The three cases:
  /// - relay needed but never started → its start-failure reason;
  /// - relay running, zero requests → the TV could not reach the
  ///   phone at all;
  /// - relay reached, upstream fetch failed → the CDN's status.
  /// 0.2.23: the relay-reached lines carry the request count
  /// ("· 12 req") — a count that stays at 1 means the TV fetched
  /// only the master and gave up; a growing count means segments
  /// were flowing.
  String? _castLoadDiagnostic() {
    if (!_lastCastUsedRelay) return null;
    final CastRelay? relay = _currentRelay;
    if (relay == null) return 'Relay did not start: unknown';
    final CastRelayDiagnostics d = relay.snapshot();
    if (d.startFailureReason != null) {
      return 'Relay did not start: ${d.startFailureReason}';
    }
    if (d.requestCount == 0) {
      return 'TV never reached the phone';
    }
    if (d.lastUpstreamStatus != null && d.lastUpstreamStatus != 200) {
      return 'Relay reached, upstream failed ${d.lastUpstreamStatus} · ${d.requestCount} req';
    }
    if (d.lastUpstreamError != null) {
      return 'Relay reached, upstream ${d.lastUpstreamError} · ${d.requestCount} req';
    }
    return 'Relay was reached, upstream OK · ${d.requestCount} req';
  }

  /// Pick the URL the TV should load for [url]: the local relay
  /// when the host is Referer-gated (the TV cannot send a Referer
  /// — see cast_relay.dart), the original URL otherwise. Starting
  /// the relay can fail (no Wi-Fi LAN IP, bind failure) — then the
  /// direct URL is used and the existing load-verdict path reports
  /// the failure; never a crash. The relay instance is RETAINED on
  /// failure (0.2.22) — its failure reason is the diagnosis.
  Future<String> _castUrlFor(String url) async {
    if (!needsCastRelay(url)) {
      _lastCastUsedRelay = false;
      await _stopCastRelay();
      return url;
    }
    _lastCastUsedRelay = true;
    final CastRelay relay = _relayInstance;
    final String? relayUrl = await relay.start(
      sourceUrl: url,
      referer: castRelayRefererForUrl(url),
    );
    if (relayUrl == null) {
      debugPrint('Anibee Cast relay unavailable — casting direct');
      return url;
    }
    return relayUrl;
  }

  /// Stop the relay server (cast end / load failure / dispose /
  /// picker dismissed). Never throws. The instance is kept (its
  /// diagnostics record survives for the failure line).
  Future<void> _stopCastRelay() async {
    final CastRelay? relay = _currentRelay;
    if (relay != null) {
      await relay.stop();
    }
  }

  /// Load the current episode's stream on the TV at the current
  /// local position, pause the local player and flip the screen
  /// into remote mode. Returns false when the TV load fails (the
  /// caller disconnects and stays local).
  Future<bool> _startCasting() async {
    final ResolvedStream? stream = _currentStream;
    final String? url = stream?.url ?? widget.trailer.url;
    if (url == null || !isCastableUrl(url)) return false;
    final Duration position = _player.state.position;
    _castEndHandled = false;
    final String castUrl = await _castUrlFor(url);
    try {
      await _cast.loadMedia(
        url: castUrl,
        position: position,
        title: widget.anime.title,
        subtitle: 'Episode ${_currentEpisode.number}',
        posterUrl: widget.anime.posterUrl,
        // 0.2.23: a relay cast waits 30 s for the TV to start
        // (segments arrive through the phone); a direct cast keeps
        // the 10 s verdict.
        isRelayCast: _lastCastUsedRelay,
      );
    } on CastException catch (e) {
      debugPrint('Anibee Cast load failed: $e');
      await _stopCastRelay();
      return false;
    }
    _subscribeCastStreams();
    // Fire-and-forget, best-effort: the local player may be wedged
    // (no media loaded yet, expired stream) — a slow local pause
    // must never delay the cast start. In the normal case it lands
    // in milliseconds and the phone goes quiet as the TV starts.
    unawaited(
      _player.pause().catchError((Object e) {
        debugPrint('Anibee Cast local pause failed: $e');
      }),
    );
    if (!mounted) {
      // Screen gone mid-load: the TV session (if any) is the
      // caller's problem, but the relay server must not leak.
      await _stopCastRelay();
      return false;
    }
    setState(() {
      _casting = true;
      _castDeviceName = _cast.connectedDeviceName;
      _castState = _cast.currentMediaState;
    });
    _snack('Playing on TV');
    return true;
  }

  /// Load the CURRENT stream on the TV at the TV's current
  /// position (episode switch / quality change while casting).
  /// On failure the cast ends and local playback resumes at the
  /// last known TV position.
  Future<void> _castLoadCurrent() async {
    final ResolvedStream? stream = _currentStream;
    final String? url = stream?.url ?? widget.trailer.url;
    if (url == null || !isCastableUrl(url)) {
      await _endCastAndResumeLocal();
      return;
    }
    final String castUrl = await _castUrlFor(url);
    try {
      await _cast.loadMedia(
        url: castUrl,
        position: _castState.position,
        title: widget.anime.title,
        subtitle: 'Episode ${_currentEpisode.number}',
        posterUrl: widget.anime.posterUrl,
        isRelayCast: _lastCastUsedRelay,
      );
    } on CastException catch (e) {
      debugPrint('Anibee Cast reload failed: $e');
      _snack(_castLoadFailedMessage, detail: _castLoadDiagnostic());
      await _endCastAndResumeLocal();
    }
  }

  /// Subscribe to the TV's connection + media state. A remote
  /// disconnect (TV app closed, network drop) ends the cast and
  /// resumes local playback at the TV's last position, same as
  /// tapping the Cast button.
  void _subscribeCastStreams() {
    _castConnectionSub?.cancel();
    _castMediaSub?.cancel();
    _castConnectionSub = _cast.connectionStream.listen((bool connected) {
      if (!connected && _casting && !_castEndHandled) {
        unawaited(_endCastAndResumeLocal());
      }
    });
    _castMediaSub = _cast.mediaStateStream.listen((CastMediaState state) {
      if (!mounted) return;
      setState(() => _castState = state);
      if (state.ended && _casting && !_castEndHandled) {
        unawaited(_endCastAndResumeLocal(fromTvEnd: true));
      } else if (state.error && _casting && !_castEndHandled) {
        // 0.2.20: the TV gave up on the media (idle + error — e.g.
        // the signed/referer-gated HLS 403s when the receiver
        // fetches it). End the cast, resume local, say so — never
        // sit with a dead remote and a dead center button.
        // 0.2.22: the detail line says what the relay observed.
        _snack(_castLoadFailedMessage, detail: _castLoadDiagnostic());
        unawaited(_endCastAndResumeLocal());
      }
    });
  }

  /// End the cast and resume LOCAL playback at the TV's last
  /// reported position. The TV position is recorded first
  /// (Continue Watching + resume) — the local player's position is
  /// the stale pause point from when casting started.
  /// [fromTvEnd]: the TV finished the episode — seek to
  /// duration−3s and play, so the local EOF card / autoplay fires
  /// instead of the episode silently restarting.
  Future<void> _endCastAndResumeLocal({bool fromTvEnd = false}) async {
    if (_castEndHandled) return;
    _castEndHandled = true;
    final Duration tvPosition = _castState.position;
    _castConnectionSub?.cancel();
    _castMediaSub?.cancel();
    _castConnectionSub = null;
    _castMediaSub = null;
    if (!mounted) return;
    _saveCastProgress(tvPosition);
    await _cast.disconnect();
    // The TV session is over — stop the relay server (the TV
    // stops fetching the moment the session ends).
    await _stopCastRelay();
    if (!mounted) return;
    setState(() {
      _casting = false;
      _castDeviceName = null;
      _castState = const CastMediaState(
        playing: false,
        position: Duration.zero,
        duration: Duration.zero,
        volume: 1,
        ended: false,
      );
    });
    if (fromTvEnd) {
      final Duration dur = _player.state.duration;
      final Duration target = dur > const Duration(seconds: 3)
          ? dur - const Duration(seconds: 3)
          : Duration.zero;
      // Fire-and-forget (same reason as the pause in
      // _startCasting): a wedged local player must never freeze the
      // cast end. Seek-then-play order is preserved inside the
      // block; in the normal case both land in milliseconds.
      unawaited(_resumeLocal(target));
    } else {
      unawaited(_resumeLocal(tvPosition));
    }
  }

  /// Seek the local player to [target] and play — the local resume
  /// after a cast ends. Best-effort: the local stream may have
  /// expired while the TV was playing.
  Future<void> _resumeLocal(Duration target) async {
    try {
      await _player.seek(target);
      await _player.play();
    } catch (e) {
      debugPrint('Anibee Cast local resume failed: $e');
    }
  }

  /// [detail] is the smaller second line under the message
  /// (TopNotification's `detail`) — used for the Cast load-failure
  /// diagnostic (0.2.22).
  void _snack(String message, {String? detail}) {
    TopNotification.show(context, message, detail: detail);
  }

  // ---------------------------------------------------------------- sheets

  // ---------------------------------------------------------------- panels
  // 0.2.4: Sources / Audio / Subtitles / Quality open as RIGHT-SIDE
  // slide-over panels (Zeus style, ~42% width, dark glossy), not
  // bottom sheets. Volume + Episode stay bottom sheets. Opening a
  // panel keeps the controls visible — no auto-hide while it is open.

  void _openPanel(_PanelKind kind) {
    setState(() {
      _panelKind = kind;
      _controlsVisible = true;
    });
    _hideTimer?.cancel();
    if (kind == _PanelKind.subtitles) {
      unawaited(_loadSubtitleDiagnostics());
    }
  }

  void _closePanel() {
    setState(() => _panelKind = null);
    _scheduleHide();
  }

  void _showAudioPanel() => _openPanel(_PanelKind.audio);

  void _showSubtitlesPanel() => _openPanel(_PanelKind.subtitles);

  void _showSourcesPanel() => _openPanel(_PanelKind.sources);

  /// 0.2.57: YouTube's CC button. One tap turns captions off; another
  /// turns them back on with the language the user picked in Settings
  /// — for a SUB and for a DUB alike, so the button never does nothing.
  /// The full track list is still in the settings sheet.
  Future<void> _toggleCaptions() async {
    final bool on = _player.state.track.subtitle.id != 'no';
    if (on) {
      await _player.setSubtitleTrack(SubtitleTrack.no());
    } else {
      final List<SubtitleTrack> tracks = <SubtitleTrack>[
        ...widget.trailer.streamSubtitles,
        ..._player.state.tracks.subtitle.where(
          (SubtitleTrack t) => t.id != 'no' && t.id != 'auto',
        ),
      ];
      if (tracks.isEmpty) {
        _snack('No captions in this stream');
      } else {
        final SubtitleTrack picked =
            pickSubtitleTrack(tracks, _store.subtitleLanguage) ?? tracks.first;
        await _player.setSubtitleTrack(picked);
      }
    }
    if (mounted) setState(() {});
    _syncTvCaptions();
    _pokeControls();
  }

  void _showQualityPanel() => _openPanel(_PanelKind.quality);

  void _showSleepPanel() => _openPanel(_PanelKind.sleep);

  /// Sleep timer (0.2.11): pick the mode, then close the panel. A
  /// timed mode starts the countdown; 'end' stops at EOF instead of
  /// autoplaying (see `_onPlaybackCompleted` + the duration−3s
  /// trigger guard in `_onPosition`).
  void _setSleepMode(_SleepMode mode) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    setState(() => _sleepMode = mode);
    if (mode == _SleepMode.min15 ||
        mode == _SleepMode.min30 ||
        mode == _SleepMode.min60) {
      final int minutes = switch (mode) {
        _SleepMode.min15 => 15,
        _SleepMode.min30 => 30,
        _SleepMode.min60 => 60,
        _ => 0,
      };
      _sleepTimer = Timer(
        Duration(minutes: minutes),
        _onSleepTimerFired,
      );
      _snack('Sleep timer: $minutes min me playback ruk jayega.');
    } else if (mode == _SleepMode.end) {
      _snack('Sleep timer: episode khatam hote hi ruk jayega.');
    }
    _closePanel();
  }

  /// A timed sleep timer fired: pause, hide any Up-next card, clear
  /// the mode. Never advances to the next episode.
  void _onSleepTimerFired() {
    _sleepTimer = null;
    if (!mounted) return;
    setState(() => _sleepMode = _SleepMode.off);
    _autoplayTimer?.cancel();
    _autoplayTimer = null;
    _autoplayVisible = false;
    unawaited(_player.pause());
    _snack('Sleep timer — playback stopped.');
  }

  Widget _buildSleepPanelContent(Color accent) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 12),
      children: <Widget>[
        _panelSectionHeader('STOP PLAYBACK'),
        _panelTrackRow(
          label: 'Off',
          selected: _sleepMode == _SleepMode.off,
          accent: accent,
          onTap: () => _setSleepMode(_SleepMode.off),
        ),
        _panelTrackRow(
          label: 'End of episode',
          selected: _sleepMode == _SleepMode.end,
          accent: accent,
          onTap: () => _setSleepMode(_SleepMode.end),
        ),
        _panelTrackRow(
          label: 'After 15 minutes',
          selected: _sleepMode == _SleepMode.min15,
          accent: accent,
          onTap: () => _setSleepMode(_SleepMode.min15),
        ),
        _panelTrackRow(
          label: 'After 30 minutes',
          selected: _sleepMode == _SleepMode.min30,
          accent: accent,
          onTap: () => _setSleepMode(_SleepMode.min30),
        ),
        _panelTrackRow(
          label: 'After 60 minutes',
          selected: _sleepMode == _SleepMode.min60,
          accent: accent,
          onTap: () => _setSleepMode(_SleepMode.min60),
        ),
      ],
    );
  }

  /// The right-side slide-over panel: a dim scrim on the left (tap
  /// to close) and the dark glossy panel on the right. Rendered above
  /// the controls in the build stack, independent of the controls'
  /// auto-hide.
  Widget _buildSidePanel(Color accent) {
    final _PanelKind kind = _panelKind!;
    final String title = switch (kind) {
      _PanelKind.sources => 'Sources',
      _PanelKind.audio => 'Audio',
      _PanelKind.subtitles => 'Subtitles',
      _PanelKind.quality => 'Quality',
      _PanelKind.sleep => 'Sleep Timer',
    };
    final Widget content = switch (kind) {
      _PanelKind.sources => _buildSourcesPanelContent(),
      _PanelKind.audio => _buildAudioPanelContent(accent),
      _PanelKind.subtitles => _buildSubtitlesPanelContent(accent),
      _PanelKind.quality => _buildQualityPanelContent(accent),
      _PanelKind.sleep => _buildSleepPanelContent(accent),
    };
    return Positioned.fill(
      child: Row(
        children: <Widget>[
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closePanel,
              child: Container(color: Colors.black.withValues(alpha: 0.35)),
            ),
          ),
          Container(
            width: MediaQuery.of(context).size.width * 0.42,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[Color(0xFF23232F), Color(0xFF121218)],
              ),
              border: Border(
                left: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white70,
                        ),
                        onPressed: _closePanel,
                        tooltip: 'Close',
                      ),
                    ],
                  ),
                ),
                const Divider(color: Color(0x14FFFFFF), height: 1),
                Expanded(child: content),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Sources panel: the same server picker as the detail screen's
  /// bottom sheet, as a single-column list (ServerSheetBody compact).
  Widget _buildSourcesPanelContent() {
    final String? currentDebrid = _currentStream?.source == 'TorBox'
        ? 'torbox'
        : _currentStream?.source == 'Real-Debrid'
        ? 'realdebrid'
        : widget.currentDebrid;
    return ServerSheetBody(
      store: _store,
      currentServer: _store.preferredServer,
      subDub: _audioLang,
      currentDebrid: currentDebrid,
      compact: true,
      // 0.2.33: SUB / DUB reloads this episode right away, on the
      // server that is already selected.
      onAudioChanged: (String lang) {
        _closePanel();
        unawaited(_switchAudio(lang));
      },
      onPick: (({String server, String subDub, String? debrid}) result) {
        _closePanel();
        unawaited(_applyServerPick(result));
      },
      onClose: _closePanel,
    );
  }

  /// In-player server switch (server icon in the bottom row): pick
  /// another server (or debrid) for THIS episode, then re-resolve the
  /// current episode through Detail's resolver and reload it at the
  /// same position.
  Future<void> _applyServerPick(
    ({String server, String subDub, String? debrid}) picked,
  ) async {
    final String currentServer = _store.preferredServer;
    final String? currentDebrid = _currentStream?.source == 'TorBox'
        ? 'torbox'
        : _currentStream?.source == 'Real-Debrid'
        ? 'realdebrid'
        : widget.currentDebrid;
    final String nextAudio = picked.subDub == 'Dub' ? 'Dub' : 'Sub';
    final bool sameServer =
        picked.server == currentServer && picked.debrid == currentDebrid;
    // 0.2.33: an AUDIO-only change (same server, Sub → Dub) used to be
    // dropped here — that is why switching language seemed to need a
    // different server too. It now reloads this episode in the new
    // audio on the server that is already playing.
    if (sameServer && nextAudio == _audioLang) return;
    final String previousAudio = _audioLang;
    // 0.2.10: a TV that is playing should play the NEW audio too, not go
    // dark the moment the episode is re-resolved for the dub.
    final bool wasOnTv = _airplayActive;
    // 0.2.67: while a TV has the picture the phone's player is paused at
    // the hand-off point — the TV's own second is the one to continue
    // from, so it is asked before the session is replaced.
    final Duration tvAt = await _tvPositionBeforeStop();
    final Duration pos = tvAt > const Duration(seconds: 1)
        ? tvAt
        : _player.state.position;
    await widget.onServerChanged?.call(picked.server, nextAudio, picked.debrid);
    if (!mounted || widget.onResolveEpisode == null) return;
    setState(() {
      _resolving = true;
    });
    // 0.2.23 — THE AUDIO THE USER PICKED TRAVELS WITH THE RESOLVE.
    //
    // It did not before. The callback carried the episode only, so it
    // resolved with the WATCH PAGE's own Sub/Dub — still "Sub" — and the
    // player then renamed that same sub stream "Dub". A Dub tap in the
    // Sources panel reloaded Japanese audio and said it was the dub.
    final ResolvedStream? stream = await widget.onResolveEpisode!(
      _currentEpisode,
      nextAudio,
    );
    if (!mounted) return;
    setState(() => _resolving = false);
    if (stream == null) {
      setState(() => _audioLang = previousAudio);
      _snack(
        sameServer
            ? 'No $nextAudio audio on ${picked.server} — try another source'
            : 'Could not find sources on ${picked.server}',
      );
      return;
    }
    _currentStream = stream;
    // 0.2.23 — THE LABEL FOLLOWS THE AUDIO THAT REALLY CAME BACK. Every
    // source tries the dub and falls back to the sub in silence, so a
    // dub-less episode used to keep a "Dub" pill over Japanese audio.
    final String actualAudio =
        stream.audio == 'Sub' || stream.audio == 'Dub'
        ? stream.audio!
        : nextAudio;
    setState(() => _audioLang = actualAudio);
    if (actualAudio == nextAudio) {
      unawaited(_store.setAudioPreference(nextAudio.toLowerCase()));
    } else {
      _snack(
        nextAudio == 'Dub'
            ? 'This episode has no dub — playing with subtitles.'
            : 'No subtitle track on this source — playing the dub.',
      );
    }
    // 0.2.67: the start position travels with the load (a bare seek right
    // after it could be dropped by mpv — the episode restarted at 00:00).
    await _loadStream(stream, startAt: pos);
    if (!mounted) return;
    // Never unmute this phone's sound under a TV that has the picture.
    if (!_airplayActive) unawaited(_player.play());
    _pokeControls();
    // 0.2.10: the TV was playing this episode — put the new audio back on
    // it (the native side re-hand-offs on prepare; this covers a route
    // that dropped with the old session).
    if (wasOnTv && !_airplayActive) unawaited(_onAirPlayTap());
  }

  /// Switch SUB ↔ DUB in place (0.2.33): re-resolve the current episode
  /// in the chosen audio on the server already selected, then carry on
  /// from the same position.
  Future<void> _switchAudio(String lang) async {
    final String next = lang == 'Dub' ? 'Dub' : 'Sub';
    if (next == _audioLang) return;
    await _applyServerPick((
      server: _store.preferredServer,
      subDub: next,
      debrid: _currentStream?.source == 'TorBox'
          ? 'torbox'
          : _currentStream?.source == 'Real-Debrid'
          ? 'realdebrid'
          : widget.currentDebrid,
    ));
  }

  /// Audio panel: Auto + the stream's audio tracks + Off, with an
  /// accent radio for the selected one. Picking a track applies it
  /// immediately and keeps the panel open.
  Widget _buildAudioPanelContent(Color accent) {
    final Tracks tracks = _player.state.tracks;
    final String currentId = _player.state.track.audio.id;
    final List<AudioTrack> list = tracks.audio
        .where((AudioTrack t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final List<({String id, String label, AudioTrack track})> entries =
        <({String id, String label, AudioTrack track})>[
          (id: 'auto', label: 'Auto', track: AudioTrack.auto()),
          ...list.map(
            (AudioTrack t) => (
              id: t.id,
              label: _trackLabel(t.title, t.language, 'Track'),
              track: t,
            ),
          ),
          (id: 'no', label: 'Off', track: AudioTrack.no()),
        ];
    return ListView(
      children: <Widget>[
        _panelSectionHeader('TRACKS'),
        for (final entry in entries)
          _panelTrackRow(
            label: entry.label,
            selected: entry.id == currentId,
            accent: accent,
            onTap: () async {
              await _player.setAudioTrack(entry.track);
              if (mounted) setState(() {});
              // 0.2.10: the TV changes track with the phone.
              _syncTvAudio();
              _pokeControls();
            },
          ),
      ],
    );
  }

  /// Subtitles panel (Zeus style): track list (Off + every mpv /
  /// fetched track) + "Load subtitle file" + the full style editor
  /// (size, colour, font, bold, background, outline, position,
  /// opacity, encoding, auto-adjust, manual position, delay) with a
  /// live preview. Every style option drives the app's own subtitle
  /// overlay directly (0.2.7 — mpv never renders subtitles with
  /// libass: false, so the old sub-* writes could never change the
  /// picture); only Delay (sub-delay shifts the sub-text timing)
  /// and Encoding (sub-codepage) still write to mpv.
  Widget _buildSubtitlesPanelContent(Color accent) {
    return ListenableBuilder(
      listenable: _store,
      builder: (BuildContext context, Widget? _) {
        final Tracks tracks = _player.state.tracks;
        final String currentId = _player.state.track.subtitle.id;
        // mpv's own tracks (incl. HLS rendition subtitles) + the
        // tracks the resolver fetched for this episode (e.g. English
        // when the stream only carried Arabic) — deduped by VISIBLE
        // LABEL, not by id (0.2.12): the same language arrives under
        // several ids — one per HLS rendition variant, plus the
        // resolver-fetched copy — and the old id-only dedup listed
        // "English" 3x / "Portuguese" 3x. Two rows showing the same
        // label are the same track to the user (mpv reports ISO
        // 639-2 codes like 'eng', resolver tracks carry no language
        // at all, so the label is the only reliable key).
        final List<SubtitleTrack> list = dedupSubtitleTracks(<SubtitleTrack>[
          ...tracks.subtitle.where(
            (SubtitleTrack t) => t.id != 'auto' && t.id != 'no',
          ),
          ...widget.trailer.streamSubtitles,
        ]);
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // 0.2.35: captions on dub, right where the tracks are.
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                value: _store.subsOnDub,
                activeThumbColor: accent,
                title: const Text(
                  'Subtitles on dub',
                  style: TextStyle(color: Colors.white, fontSize: 14),
                ),
                subtitle: const Text(
                  'Keep captions while the audio is English',
                  style: TextStyle(color: Colors.white54, fontSize: 11),
                ),
                onChanged: (bool value) async {
                  await _store.setSubsOnDub(value);
                  await _applyDubSubtitles();
                  if (mounted) setState(() {});
                },
              ),
              _panelSectionHeader('TRACKS'),
              _panelTrackRow(
                label: 'Off',
                selected: currentId == 'no',
                accent: accent,
                onTap: () async {
                  await _player.setSubtitleTrack(SubtitleTrack.no());
                  if (mounted) setState(() {});
                  _syncTvCaptions();
                },
              ),
              for (final SubtitleTrack t in list)
                _panelTrackRow(
                  // Stable key per visible label (0.2.12): without
                  // keys, Flutter reuses row elements by position
                  // when the track list mutates mid-playback (HLS
                  // variant switches), which mis-assigns labels and
                  // renders rows on top of each other.
                  key: ValueKey<String>(
                    'subtitle-${subtitleDedupKey(t)}',
                  ),
                  label: _trackLabel(t.title, t.language, 'Subtitle'),
                  selected: t.id == currentId,
                  accent: accent,
                  onTap: () async {
                    await _player.setSubtitleTrack(t);
                    if (mounted) setState(() {});
                    _syncTvCaptions();
                    unawaited(_loadSubtitleDiagnostics());
                  },
                ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                leading: Icon(Icons.upload_file_rounded, color: accent),
                title: const Text(
                  'Load subtitle file',
                  style: TextStyle(color: Colors.white, fontSize: 14),
                ),
                subtitle: const Text(
                  '.srt / .ass / .vtt from Files',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                onTap: () => unawaited(_loadSubtitleFile()),
              ),
              const Divider(color: Color(0x14FFFFFF)),
              _panelSectionHeader('SUBTITLE STYLE'),
              _buildSubtitlePreview(),
              const SizedBox(height: 6),
              _stepperRow(
                label: 'Text size',
                value: _store.subSize.round().toString(),
                onMinus: () {
                  unawaited(
                    _store.setSubSize((_store.subSize - 1).clamp(12, 28)),
                  );
                },
                onPlus: () {
                  unawaited(
                    _store.setSubSize((_store.subSize + 1).clamp(12, 28)),
                  );
                },
              ),
              _dropdownRow<int>(
                label: 'Text colour',
                value: _store.subColorIndex,
                items: <DropdownMenuItem<int>>[
                  for (int i = 0; i < kSubtitleColors.length; i++)
                    DropdownMenuItem<int>(
                      value: i,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: kSubtitleColors[i],
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.4),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(kSubtitleColorNames[i]),
                        ],
                      ),
                    ),
                ],
                onChanged: (int? i) {
                  if (i == null) return;
                  unawaited(_store.setSubColorIndex(i));
                },
              ),
              _dropdownRow<String>(
                label: 'Font',
                value: _store.subFont,
                items: <DropdownMenuItem<String>>[
                  for (final String f in <String>[
                    'Inter Semibold',
                    'System',
                    'Rounded',
                    'Mono',
                  ])
                    DropdownMenuItem<String>(value: f, child: Text(f)),
                ],
                onChanged: (String? f) {
                  if (f == null) return;
                  unawaited(_store.setSubFont(f));
                },
              ),
              _toggleRow(
                label: 'Bold',
                value: _store.subBold,
                accent: accent,
                onChanged: (bool v) {
                  unawaited(_store.setSubBold(v));
                },
              ),
              _dropdownRow<String>(
                label: 'Background',
                value: _store.subBackgroundMode,
                items: const <DropdownMenuItem<String>>[
                  DropdownMenuItem<String>(value: 'off', child: Text('Off')),
                  DropdownMenuItem<String>(value: 'dark', child: Text('Dark')),
                  DropdownMenuItem<String>(
                    value: 'solid',
                    child: Text('Solid'),
                  ),
                ],
                onChanged: (String? m) {
                  if (m == null) return;
                  unawaited(_store.setSubBackgroundMode(m));
                },
              ),
              _dropdownRow<String>(
                label: 'Outline',
                value: _store.subOutline,
                items: const <DropdownMenuItem<String>>[
                  DropdownMenuItem<String>(value: 'none', child: Text('None')),
                  DropdownMenuItem<String>(value: 'thin', child: Text('Thin')),
                  DropdownMenuItem<String>(
                    value: 'medium',
                    child: Text('Medium'),
                  ),
                  DropdownMenuItem<String>(
                    value: 'thick',
                    child: Text('Thick'),
                  ),
                ],
                onChanged: (String? o) {
                  if (o == null) return;
                  unawaited(_store.setSubOutline(o));
                },
              ),
              _dropdownRow<String>(
                label: 'Position',
                value: _store.subPosition,
                items: const <DropdownMenuItem<String>>[
                  DropdownMenuItem<String>(
                    value: 'Bottom',
                    child: Text('Bottom'),
                  ),
                  DropdownMenuItem<String>(
                    value: 'Middle',
                    child: Text('Middle'),
                  ),
                  DropdownMenuItem<String>(value: 'Top', child: Text('Top')),
                ],
                onChanged: (String? p) {
                  if (p == null) return;
                  unawaited(_store.setSubPosition(p));
                },
              ),
              _stepperRow(
                label: 'Text opacity',
                value: '${_store.subOpacity}%',
                onMinus: () {
                  unawaited(_store.setSubOpacity(_store.subOpacity - 5));
                },
                onPlus: () {
                  unawaited(_store.setSubOpacity(_store.subOpacity + 5));
                },
              ),
              _dropdownRow<String>(
                label: 'Encoding',
                value: _store.subEncoding,
                items: const <DropdownMenuItem<String>>[
                  DropdownMenuItem<String>(value: 'auto', child: Text('Auto')),
                  DropdownMenuItem<String>(
                    value: 'utf-8',
                    child: Text('UTF-8'),
                  ),
                  DropdownMenuItem<String>(
                    value: 'windows-1252',
                    child: Text('Windows-1252'),
                  ),
                  DropdownMenuItem<String>(
                    value: 'windows-1251',
                    child: Text('Windows-1251'),
                  ),
                  DropdownMenuItem<String>(
                    value: 'iso-8859-1',
                    child: Text('ISO-8859-1'),
                  ),
                  DropdownMenuItem<String>(
                    value: 'shift_jis',
                    child: Text('Shift_JIS'),
                  ),
                ],
                onChanged: (String? e) {
                  if (e == null) return;
                  unawaited(_store.setSubEncoding(e));
                  _applySubtitlePipeline();
                  // sub-codepage only takes effect when the subtitle
                  // file is (re)loaded — re-select the track so the
                  // new encoding applies live.
                  unawaited(_reloadSubtitleTrack());
                },
              ),
              _toggleRow(
                label: 'Auto-Adjust',
                value: _store.subAutoAdjust,
                accent: accent,
                onChanged: (bool v) {
                  unawaited(_store.setSubAutoAdjust(v));
                },
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Row(
                  children: <Widget>[
                    const Expanded(
                      child: Text(
                        'Manual position',
                        style: TextStyle(color: Colors.white, fontSize: 14),
                      ),
                    ),
                    Text(
                      '${_store.subManualPercent.round()}%',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () {
                        unawaited(_store.setSubManualPercent(0));
                      },
                      child: Text(
                        'Reset',
                        style: TextStyle(color: accent, fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
              Slider(
                value: _store.subManualPercent,
                min: 0,
                max: 100,
                activeColor: accent,
                // 0.2.5: always draggable — dragging IS manual mode,
                // so it turns Auto-Adjust off. Before, the slider
                // was disabled while auto-adjust was on (the
                // default), so out of the box it could not be moved
                // at all — the "manual slider nahi chalrha" report.
                onChanged: (double v) {
                  if (_store.subAutoAdjust) {
                    unawaited(_store.setSubAutoAdjust(false));
                  }
                  unawaited(_store.setSubManualPercent(v));
                },
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Delay: ${(_store.subDelayMs / 1000).toStringAsFixed(1)}s',
                  style: const TextStyle(color: Colors.white70, fontSize: 14),
                ),
              ),
              Slider(
                value: _store.subDelayMs.toDouble(),
                min: -5000,
                max: 5000,
                divisions: 100,
                activeColor: accent,
                onChanged: (double v) {
                  unawaited(_store.setSubDelayMs(v.round()));
                  // sub-delay shifts the sub-text timing the overlay
                  // reads (proven with real mpv) — the one panel
                  // option that still writes to mpv.
                  _applySubtitlePipeline();
                },
              ),
              const Divider(color: Color(0x14FFFFFF)),
              _panelSectionHeader('DIAGNOSTICS'),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _diagLine('Track', _diagTrack),
                    _diagLine('Codec', _diagCodec),
                    _diagLine('mpv sub-visibility', _diagSubVisibility),
                    _diagLine('mpv sub-ass', _diagSubAss),
                    _diagLine(
                      'Renderer',
                      'Flutter overlay — mpv rendering is off, so '
                          'this panel drives the text above the video',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }

  /// Live preview of the current subtitle style (sample text, styled
  /// like the mpv output: size, colour + opacity, bold, background).
  Widget _buildSubtitlePreview() {
    final Color color =
        kSubtitleColors[_store.subColorIndex.clamp(
          0,
          kSubtitleColors.length - 1,
        )];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: Text(
          'This is a subtitle preview',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: _store.subSize,
            fontWeight: _store.subBold ? FontWeight.w700 : FontWeight.w500,
            color: color.withValues(
              alpha: _store.subOpacity.clamp(0, 100) / 100,
            ),
            backgroundColor: switch (_store.subBackgroundMode) {
              'solid' => Colors.black,
              'dark' => Colors.black54,
              _ => Colors.transparent,
            },
          ),
        ),
      ),
    );
  }

  /// Pick a .srt / .ass / .vtt file from Files and load it as an
  /// external subtitle track on the playing stream (via the shared
  /// TrailerPlayer — the track then appears in the list above).
  Future<void> _loadSubtitleFile() async {
    // file_picker 13: static pickFiles, returns the files directly
    // (empty list = cancelled) — no FilePickerResult wrapper.
    final List<PlatformFile> files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: <String>['srt', 'ass', 'vtt'],
    );
    if (files.isEmpty) return;
    final PlatformFile file = files.first;
    String? path = file.path;
    if (path == null) {
      final File tmp = File(
        '${Directory.systemTemp.path}/anibee-sub-${file.name}',
      );
      await tmp.writeAsBytes(await file.readAsBytes());
      path = tmp.path;
    }
    await widget.trailer.addExternalSubtitle(
      SubtitleInfo(label: file.name, url: path),
    );
    if (!mounted) return;
    setState(() {});
    _snack('Loaded subtitle: ${file.name}');
  }

  /// Quality panel: stream variants first (1080p / 720p …), then the
  /// mpv video tracks. Picking a variant reloads the same stream at
  /// that rendition, keeping the position.
  Widget _buildQualityPanelContent(Color accent) {
    final ResolvedStream? stream = _currentStream;
    final List<Widget> children = <Widget>[];
    if (stream != null && stream.variants.isNotEmpty) {
      children.add(_panelSectionHeader('QUALITY'));
      for (final StreamVariant v in stream.variants) {
        children.add(
          _panelTrackRow(
            label: v.qualityLabel,
            selected: v.url == stream.url,
            accent: accent,
            onTap: () => unawaited(_applyQualityVariant(v)),
          ),
        );
      }
      children.add(const SizedBox(height: 8));
    }
    final Tracks tracks = _player.state.tracks;
    final String currentId = _player.state.track.video.id;
    final List<VideoTrack> list = tracks.video
        .where((VideoTrack t) => t.id != 'auto' && t.id != 'no')
        .toList();
    children.add(_panelSectionHeader('VIDEO TRACKS'));
    children.add(
      _panelTrackRow(
        label: list.isEmpty ? 'Auto (single quality)' : 'Auto',
        selected: currentId == 'auto',
        accent: accent,
        onTap: () async {
          await _player.setVideoTrack(VideoTrack.auto());
          if (mounted) setState(() {});
        },
      ),
    );
    for (final VideoTrack t in list) {
      children.add(
        _panelTrackRow(
          label: _trackLabel(t.title, null, 'Quality'),
          selected: t.id == currentId,
          accent: accent,
          onTap: () async {
            await _player.setVideoTrack(t);
            if (mounted) setState(() {});
          },
        ),
      );
    }
    return ListView(children: children);
  }

  Future<void> _applyQualityVariant(StreamVariant variant) async {
    final ResolvedStream? stream = _currentStream;
    if (stream == null || variant.url == stream.url) return;
    final Duration pos = _player.state.position;
    _currentStream = ResolvedStream(
      url: variant.url,
      label: '${stream.source} ${variant.qualityLabel}',
      source: stream.source,
      headers: stream.headers,
      variants: stream.variants,
      subtitles: stream.subtitles,
    );
    // 0.2.19: while casting, the new quality loads on the TV at the
    // TV's position — the local player stays paused.
    if (_casting) {
      await _castLoadCurrent();
      setState(() {});
      return;
    }
    await _loadStream(_currentStream!);
    if (!mounted) return;
    unawaited(_player.seek(pos));
    unawaited(_player.play());
    setState(() {});
  }

  String _trackLabel(String? title, String? language, String fallback) {
    if (title != null && title.isNotEmpty) return title;
    if (language != null && language.isNotEmpty) return language;
    return fallback;
  }

  // ---------------------------------------------------------- panel pieces

  Widget _panelSectionHeader(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  /// One diagnostics row in the Subtitles panel (0.2.7): small grey
  /// label + value, unobtrusive.
  Widget _diagLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        '$label: $value',
        style: const TextStyle(color: Colors.white54, fontSize: 12),
      ),
    );
  }

  /// One selectable row in a panel: label + an accent radio when
  /// selected (never a hardcoded gold).
  Widget _panelTrackRow({
    Key? key,
    required String label,
    required bool selected,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return ListTile(
      key: key,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      title: Text(
        label,
        style: const TextStyle(color: Colors.white, fontSize: 14),
      ),
      trailing: _PanelRadio(selected: selected, accent: accent),
      onTap: onTap,
    );
  }

  Widget _stepperRow({
    required String label,
    required String value,
    required VoidCallback onMinus,
    required VoidCallback onPlus,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
          _StepperButton(icon: Icons.remove_rounded, onTap: onMinus),
          SizedBox(
            width: 56,
            child: Text(
              value,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          _StepperButton(icon: Icons.add_rounded, onTap: onPlus),
        ],
      ),
    );
  }

  Widget _dropdownRow<T>({
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
          DropdownButton<T>(
            value: value,
            dropdownColor: const Color(0xFF1C1C1F),
            style: const TextStyle(color: Colors.white, fontSize: 14),
            underline: const SizedBox.shrink(),
            // 0.2.8: the selected value carries an accent checkmark in
            // the menu, like the premium pickers — the current choice
            // is obvious at a glance instead of a flat list. The
            // accent comes from the theme (the Settings accent
            // picker), never hardcoded.
            items: <DropdownMenuItem<T>>[
              for (final DropdownMenuItem<T> item in items)
                DropdownMenuItem<T>(
                  value: item.value,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      item.child,
                      if (item.value == value) ...<Widget>[
                        const SizedBox(width: 10),
                        Icon(
                          Icons.check_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                      ],
                    ],
                  ),
                ),
            ],
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _toggleRow({
    required String label,
    required bool value,
    required Color accent,
    required ValueChanged<bool> onChanged,
  }) {
    // 0.2.28: the knob must read as a knob. The old code set only
    // activeThumbColor: accent, so ON was a green thumb on a green
    // track — one flat green pill with no visible knob (user
    // screenshot, 2026-11-25: "pura green chotasa"). Clean switch:
    // white knob on the accent track when ON, white knob on a
    // muted track when OFF.
    return SwitchListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      title: Text(
        label,
        style: const TextStyle(color: Colors.white, fontSize: 14),
      ),
      value: value,
      activeThumbColor: Colors.black,
      activeTrackColor: Colors.white,
      inactiveThumbColor: Colors.white,
      inactiveTrackColor: Colors.white24,
      onChanged: onChanged,
    );
  }

  /// Set the volume on the TV while casting, else on the local
  /// player. Volume is 0..100 everywhere in this screen; the Cast
  /// service takes 0..1.
  void _setVolumeBoth(double v) {
    if (_casting) {
      unawaited(_cast.setVolume(v / 100));
    } else {
      unawaited(_player.setVolume(v));
    }
  }

  /// Volume sheet: slider + mute toggle, opened from the volume icon.
  Future<void> _showVolumeSheet() async {
    const Color accent = Colors.white;
    double volume = _casting
        ? _castState.volume * 100
        : _player.state.volume;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1F),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheet) {
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text(
                      'Volume',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: <Widget>[
                        IconButton(
                          icon: Icon(
                            volume == 0
                                ? Icons.volume_off_rounded
                                : Icons.volume_down_rounded,
                            color: Colors.white,
                          ),
                          onPressed: () {
                            setSheet(() => volume = 0);
                            _setVolumeBoth(0);
                          },
                        ),
                        Expanded(
                          child: Slider(
                            value: volume,
                            min: 0,
                            max: 100,
                            activeColor: accent,
                            onChanged: (double v) {
                              setSheet(() => volume = v);
                              _setVolumeBoth(v);
                            },
                          ),
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.volume_up_rounded,
                            color: Colors.white,
                          ),
                          onPressed: () {
                            setSheet(() => volume = 100);
                            _setVolumeBoth(100);
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    _pokeControls();
  }

  /// Aspect ratio cycle: Fit → Fill → Stretch (cover).
  void _cycleAspect() {
    setState(() {
      _videoFit = _videoFit == BoxFit.contain
          ? BoxFit.cover
          : _videoFit == BoxFit.cover
          ? BoxFit.fill
          : BoxFit.contain;
    });
    // 0.2.31: the picture lives in the page's layer — set it there too.
    widget.pictureFit?.value = _videoFit;
    _pokeControls();
  }

  String get _aspectLabel => _videoFit == BoxFit.contain
      ? 'Fit'
      : _videoFit == BoxFit.cover
      ? 'Fill'
      : 'Stretch';

  /// 0.2.52: how wide one episode card is in the full-screen carousel.
  double get _episodeCardWidth {
    final double w = MediaQuery.of(context).size.width;
    return (w * 0.34).clamp(170.0, 300.0);
  }

  /// Open the "More episodes" carousel, already scrolled to the
  /// episode that is playing, with the end card and any countdown
  /// cleared.
  void _openEpisodesPanel() {
    _autoplayTimer?.cancel();
    _autoplayTimer = null;
    final int index = widget.episodes.indexWhere(
      (Episode e) => e.number == _currentEpisode.number,
    );
    final double cardWidth = _episodeCardWidth;
    final double start = index <= 0
        ? 0
        : (index * (cardWidth + 12)) - (cardWidth * 0.55);
    _episodeScroll?.dispose();
    _episodeScroll = ScrollController(
      initialScrollOffset: start < 0 ? 0 : start,
    );
    setState(() {
      _episodesPanelOpen = true;
      _autoplayVisible = false;
      _autoplayCancelled = true;
    });
  }

  void _closeEpisodesPanel() {
    _episodeScroll?.dispose();
    _episodeScroll = null;
    setState(() => _episodesPanelOpen = false);
  }

  Future<void> _showEpisodeSheet() async {
    const Color accent = Colors.white;
    // 0.2.10: CONTENT-DRIVEN height, capped at 0.55. The 0.2.9 sheet
    // was a fixed 0.55 box PLUS SafeArea/chrome on top, so it
    // rendered ~0.63 tall on the phone — and for a short anime (11
    // eps = 3 grid rows) most of that height was empty space. Now
    // the sheet shrink-wraps to its content: a short anime gets a
    // SHORT sheet, and only a long list grows to the cap and scrolls.
    // 0.2.11: short anime (<= 12 eps) show the Detail-style episode
    // CARDS (thumbnail + EP badge + title + 2-line synopsis + date,
    // scrollable list) — the 0.2.10 single row of number boxes was
    // not what the user asked for. Long anime keep the 5-column
    // number grid. Title is one line with ellipsis.
    final bool showCards = widget.episodes.length <= 12;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1C1C1F),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (BuildContext context) {
        final double maxHeight =
            MediaQuery.of(context).size.height * 0.55;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                  child: Text(
                    'Episodes — ${widget.anime.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                _upNextStrip(),
                Flexible(
                  child: showCards
                      ? Theme(
                          // The sheet is dark-styled regardless of
                          // the app theme (like the number cells
                          // below) — force dark so the cards render
                          // dark like on Detail.
                          data: Theme.of(context).copyWith(
                            brightness: Brightness.dark,
                          ),
                          child: ListView.builder(
                            padding: const EdgeInsets.only(top: 6, bottom: 12),
                            shrinkWrap: true,
                            itemCount: widget.episodes.length,
                            itemBuilder: (BuildContext context, int index) {
                              final Episode ep = widget.episodes[index];
                              return EpisodeCard(
                                anime: widget.anime,
                                episode: ep,
                                store: _store,
                                selected:
                                    ep.number == _currentEpisode.number,
                                onTap: () {
                                  Navigator.of(context).pop();
                                  _selectEpisode(ep);
                                },
                              );
                            },
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(12),
                          shrinkWrap: true,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 5,
                                mainAxisSpacing: 8,
                                crossAxisSpacing: 8,
                                childAspectRatio: 1.6,
                              ),
                          itemCount: widget.episodes.length,
                          itemBuilder: (BuildContext context, int index) {
                            final Episode ep = widget.episodes[index];
                            return _EpisodeCell(
                              episode: ep,
                              selected:
                                  ep.number == _currentEpisode.number,
                              accent: accent,
                              onTap: () {
                                Navigator.of(context).pop();
                                _selectEpisode(ep);
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    const Color accent = Colors.white;
    return Scaffold(
      // 0.2.31: with the picture in the page's layer, this screen is only
      // the controls. A transparent background lets the one picture
      // underneath show through.
      backgroundColor: widget.pictureInPage
          ? Colors.transparent
          : Colors.black,
      body: ListenableBuilder(
        listenable: widget.trailer,
        builder: (BuildContext context, Widget? _) {
          final bool hasError = widget.trailer.loadError != null;
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // Poster behind everything: the screen is never blank. When
              // the page draws the one picture, the poster would paint OVER
              // it (this route is transparent) — so it stays only for the
              // error state, which replaces the picture anyway.
              if (!widget.pictureInPage || hasError)
                PosterArt(anime: widget.anime, showTitle: false),
              if (!widget.pictureInPage && !hasError && !_airplayActive)
                ValueListenableBuilder<double>(
                  valueListenable: _videoScale,
                  builder: (BuildContext context, double scale, Widget? _) {
                    return Transform.scale(
                      scale: scale,
                      // 0.2.31: the Hero flight is gone. It existed to fly
                      // the picture between two screens, and that flight
                      // was the hand-over the phone froze on. The page's
                      // layer is the picture now.
                      child: Video(
                        controller: widget.trailer.controller,
                        fit: _videoFit,
                        // 0.2.7: the built-in subtitle overlay is OFF.
                        // With the default PlayerConfiguration
                        // (libass: false) mpv never renders subtitles
                        // and media_kit_video shows its SubtitleView
                        // overlay with a FIXED default style — no
                        // sub-* property could ever change it (the
                        // 0.2.5 + 0.2.6 "nothing works" bug). The app
                        // renders its own overlay below
                        // (_buildSubtitleOverlay), styled from the
                        // settings store.
                        subtitleViewConfiguration: const SubtitleViewConfiguration(
                          visible: false,
                        ),
                        // No built-in controls: the vendored media_kit_video
                        // defaults to AdaptiveVideoControls, whose bottom
                        // bar (duplicate time + fullscreen button) renders
                        // UNDER the custom controls — the extra strip the
                        // user reported (0.2.1, Chainsaw Man EP 2).
                        // `NoVideoControls` is `null`, which disables the
                        // built-in controls entirely.
                        controls: NoVideoControls,
                      ),
                    );
                  },
                ),
              // Brightness dim layer (0.2.3): a black overlay whose
              // opacity follows the left-swipe brightness level. It sits
              // above the video but below the gestures/controls/HUD, so
              // it dims the picture (and the poster) without blocking
              // input. mpv's `brightness` property is a no-op under
              // hwdec on iOS, so this overlay IS the brightness control.
              if (!hasError)
                ValueListenableBuilder<double>(
                  valueListenable: _brightnessLevel,
                  builder: (BuildContext context, double level, Widget? _) {
                    final double opacity = ((100 - level) / 100 * 0.75).clamp(
                      0,
                      0.75,
                    );
                    if (opacity <= 0) return const SizedBox.shrink();
                    return IgnorePointer(
                      child: Container(
                        color: Colors.black.withValues(alpha: opacity),
                      ),
                    );
                  },
                ),
              if (!hasError)
                StreamBuilder<bool>(
                  stream: _player.stream.buffering,
                  initialData: _player.state.buffering,
                  builder: (BuildContext context, AsyncSnapshot<bool> snap) {
                    if (snap.data == true) {
                      return const Center(
                        child: CircularProgressIndicator(color: Colors.white),
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),
              // 0.2.7: the app's own subtitle overlay (styled from
              // the settings store). Above the video + brightness
              // dim, below the controls/HUD — and IgnorePointer, so
              // it never eats a tap or a swipe.
              if (!hasError) _buildSubtitleOverlay(),
              if (hasError)
                _ErrorState(
                  accent: accent,
                  onRetry: () => unawaited(_retryLoad()),
                ),
              if (_resolving)
                Container(
                  color: Colors.black54,
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        // 0.2.27: a reconnect says what it is doing.
                        _reconnecting ? 'Reconnecting…' : 'Finding sources…',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              if (!hasError) _buildPinchListener(child: _buildGestures()),
              // 0.2.9: the TV owns the picture — say so on the phone, above
              // the gesture layer so its Stop button answers a tap.
              if (!hasError && _airplayActive) _buildTvStage(),
              if (!hasError && _controlsVisible && !_controlsLocked)
                _buildControls(accent),
              // 0.2.52: the full-screen "More episodes" carousel.
              if (!hasError && _episodesPanelOpen)
                _EpisodesCarouselOverlay(
                  anime: widget.anime,
                  episodes: widget.episodes,
                  currentNumber: _currentEpisode.number,
                  cardWidth: _episodeCardWidth,
                  controller: _episodeScroll,
                  onClose: _closeEpisodesPanel,
                  onPick: (Episode ep) {
                    _closeEpisodesPanel();
                    _selectEpisode(ep);
                  },
                ),
              // 0.2.47: drag this handle down to shrink the episode into
              // the floating mini player (YouTube's swipe-down).
              if (!hasError && !_controlsLocked && !_casting)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: SafeArea(
                    bottom: false,
                    child: Center(child: _buildMinimiseHandle()),
                  ),
                ),
              // 0.2.17: the unlock button lives OUTSIDE the
              // _controlsVisible gate, in its own top layer above the
              // gesture layer. It used to live inside _buildControls,
              // so the 3 s auto-hide removed it from the tree while
              // playing and a locked player could never be unlocked,
              // no matter how many taps. Auto-hide can no longer
              // touch it: while locked it is always present.
              if (!hasError && _controlsLocked) _buildUnlockButton(accent),
              // 0.2.4: right-side slide-over panel (Sources / Audio /
              // Subtitles / Quality) — above the controls, independent
              // of their auto-hide.
              if (_panelKind != null) _buildSidePanel(accent),
              if (_seekFlashVisible) _buildSeekFlash(),
              ValueListenableBuilder<_HudState?>(
                valueListenable: _hud,
                builder: (BuildContext context, _HudState? state, Widget? _) {
                  // 0.2.18: IgnorePointer — the HUD is display-only
                  // and must NEVER absorb a touch. Before this it
                  // kept the last shown state in an invisible
                  // (opacity 0) decorated Container centred on the
                  // screen; once ANY HUD had shown (volume /
                  // brightness / drag-seek), that invisible box
                  // swallowed every later centre tap — including on
                  // the unlock button — so the player looked locked
                  // forever. The seek flash is already IgnorePointer;
                  // this is the same rule for the HUD.
                  return IgnorePointer(
                    child: _GestureHud(state: state, accent: accent),
                  );
                },
              ),
              // 0.2.8: the "2x" indicator while hold-to-2x is engaged.
              // Top-center so it shows even when the controls are
              // hidden (the hold works with the overlay hidden).
              if (_hold2x)
                Positioned(
                  top: 48,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        key: const ValueKey('hold2x-indicator'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.fast_forward_rounded,
                              size: 16,
                              color: Colors.white,
                            ),
                            SizedBox(width: 4),
                            Text(
                              '2x',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (_autoplayVisible)
                _NextEpisodeOverlay(
                  countdown: _autoplayTimer != null ? _autoplayCountdown : null,
                  next: _nextEpisode,
                  animeTitle: widget.anime.title,
                  posterUrl: widget.anime.posterUrl,
                  accent: accent,
                  onPlayNext: () {
                    _autoplayTimer?.cancel();
                    _autoplayTimer = null;
                    _autoplayVisible = false;
                    final Episode? next = _nextEpisode;
                    if (next != null) _selectEpisode(next);
                    setState(() {});
                  },
                  onClose: () {
                    // 0.2.52: Close means "stay on this episode" AND
                    // open the episode carousel, so the user picks
                    // what plays next instead of being told.
                    _autoplayTimer?.cancel();
                    _autoplayTimer = null;
                    _autoplayVisible = false;
                    _autoplayCancelled = true;
                    setState(() {});
                    _openEpisodesPanel();
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  /// Pinch zoom lives in a raw Listener, NOT in the GestureDetector:
  /// a ScaleGestureRecognizer competes with the drag recognizers in
  /// the arena and swallows single-finger drags. The Listener only
  /// observes raw pointer events, so it never steals a drag.
  Widget _buildPinchListener({required Widget child}) {
    return Listener(
      // 0.2.8: opaque — the Listener must be in the hit path even
      // where the video texture itself does not hit-test; deferToChild
      // left it out of the path on some spots.
      behavior: HitTestBehavior.opaque,
      onPointerDown: (PointerDownEvent event) {
        // 0.2.17: while locked, pinch zoom and hold-to-2x are off —
        // the pointer is not even tracked, so no pinch or hold can
        // start from it. Only double-tap ±10 s seek still works.
        if (_controlsLocked) return;
        _activePointers[event.pointer] = event.position;
        if (_activePointers.length == 2) {
          final List<Offset> points = _activePointers.values.toList();
          _pinchBaseDistance = (points[0] - points[1]).distance;
          _pinchBaseScale = _videoScale.value;
          _pinching = true;
          // Second finger: a pinch, never a hold.
          _cancelHold();
          _disengageHold2x();
        } else if (_activePointers.length == 1) {
          // Hold-to-2x (0.2.8): arm the hold only for the RIGHT side,
          // and only when gestures are enabled. The timer fires at
          // 400ms only if the finger is still down without moving —
          // a quick tap or a double-tap never arms it.
          _cancelHold();
          final double w = MediaQuery.of(context).size.width;
          if (_store.gestures && event.position.dx > w / 2) {
            _holdDownPosition = event.position;
            _holdPointer = event.pointer;
            _holdTimer = Timer(
              const Duration(milliseconds: 400),
              _engageHold2x,
            );
          }
        }
      },
      onPointerMove: (PointerMoveEvent event) {
        if (!_activePointers.containsKey(event.pointer)) return;
        _activePointers[event.pointer] = event.position;
        if (_pinching && _activePointers.length == 2) {
          final List<Offset> points = _activePointers.values.toList();
          final double distance = (points[0] - points[1]).distance;
          if (_pinchBaseDistance > 0) {
            // 0.2.10: pinch zoom is 1x–3x ONLY. The old 0.5 floor
            // shrank the video to half size and exposed the poster
            // behind it ("background araha" on pinch-out, 2026-11-23
            // video) — zoom-out now stops exactly at fit.
            _videoScale.value =
                (_pinchBaseScale * distance / _pinchBaseDistance).clamp(
                  1.0,
                  3.0,
                );
          }
        }
        // Hold-to-2x: the finger moved — a swipe is starting, not a
        // hold. Cancel the pending timer, or disengage if 2x is on.
        if (_holdDownPosition != null && event.pointer == _holdPointer) {
          final Offset delta = event.position - _holdDownPosition!;
          if (delta.distance > 12) {
            _cancelHold();
            _disengageHold2x();
          }
        }
      },
      onPointerUp: (PointerUpEvent event) {
        _activePointers.remove(event.pointer);
        if (_activePointers.length < 2) _pinching = false;
        if (event.pointer == _holdPointer) {
          _cancelHold();
          _disengageHold2x();
        }
      },
      onPointerCancel: (PointerCancelEvent event) {
        _activePointers.remove(event.pointer);
        if (_activePointers.length < 2) _pinching = false;
        if (event.pointer == _holdPointer) {
          _cancelHold();
          _disengageHold2x();
        }
      },
      child: child,
    );
  }

  /// Show the animated gesture HUD (volume / brightness / seek).
  void _showHud(_HudState state) {
    _hudHideTimer?.cancel();
    _hud.value = state;
  }

  /// Fade the HUD out shortly after the drag ends.
  void _hideHudSoon() {
    _hudHideTimer?.cancel();
    _hudHideTimer = Timer(const Duration(milliseconds: 700), () {
      _hud.value = null;
    });
  }

  /// 0.2.17: while [_controlsLocked], ONLY double-tap left/right
  /// ±10 s seek is allowed (the user asked for exactly that).
  /// Everything else is inert: single-tap does NOT toggle the
  /// overlay (the unlock button is the only way back), vertical
  /// swipes do NOT change volume/brightness, horizontal drags do
  /// NOT seek, center double-tap does NOT play/pause, and the
  /// center double-tap does NOT reset the zoom.
  Widget _buildGestures() {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _controlsLocked ? null : _toggleControls,
      onDoubleTapDown: (TapDownDetails details) {
        _lastDoubleTapX = details.globalPosition.dx;
        // Zoomed in: center double-tap resets to fit. Side double-taps
        // always seek, even when zoomed (0.2.1 reset the zoom on ANY
        // double-tap, which felt broken).
        final double w = MediaQuery.of(context).size.width;
        final double x = details.globalPosition.dx;
        if (!_controlsLocked &&
            _videoScale.value != 1.0 &&
            x > w / 3 &&
            x < w * 2 / 3) {
          _videoScale.value = 1.0;
        }
      },
      onDoubleTap: () {
        final double w = MediaQuery.of(context).size.width;
        final double x = _lastDoubleTapX;
        // 0.2.4: showControls: false — a double-tap must NEVER show
        // the player details/controls overlay. It only seeks (with
        // the flash) or play/pauses; the overlay stays as it was.
        if (x < w / 3) {
          // 0.2.63: a skip is a real move of the picture — one knock.
          Haptics.seek();
          unawaited(
            _seekBy(
              -_store.doubleTapSeek,
              showFlash: true,
              showControls: false,
            ),
          );
        } else if (x > w * 2 / 3) {
          Haptics.seek();
          unawaited(
            _seekBy(_store.doubleTapSeek, showFlash: true, showControls: false),
          );
        } else if (!_controlsLocked) {
          Haptics.tap();
          _flashPlayPause();
          unawaited(_togglePlay(showControls: false));
        }
      },
      onHorizontalDragStart: (DragStartDetails details) {
        if (_controlsLocked) return;
        // A drag starting means the finger moved: never a hold.
        _cancelHold();
        _disengageHold2x();
        if (!_store.gestures || _pinching) return;
        _dragStartPosition = _player.state.position;
        _dragAccumDx = 0;
      },
      onHorizontalDragUpdate: (DragUpdateDetails details) {
        if (_controlsLocked) return;
        if (!_store.gestures || _dragStartPosition == null || _pinching) {
          return;
        }
        _dragAccumDx += details.delta.dx;
        final int seconds = (_dragAccumDx / 10).round();
        _dragHintTarget = _dragStartPosition! + Duration(seconds: seconds);
        _showHud(_HudState.seek(label: '${seconds >= 0 ? '+' : ''}$seconds s'));
      },
      onHorizontalDragEnd: (DragEndDetails details) {
        if (_controlsLocked) return;
        if (!_store.gestures || _dragStartPosition == null) return;
        final Duration start = _dragStartPosition!;
        final Duration target = _dragHintTarget ?? start;
        _dragStartPosition = null;
        _dragHintTarget = null;
        _hideHudSoon();
        final Duration dur = _player.state.duration;
        Duration clamped = target;
        if (clamped < Duration.zero) clamped = Duration.zero;
        if (clamped > dur) clamped = dur;
        // 0.2.63: buzz on the LANDING, never on every drag update (a
        // swipe fires dozens of those and would turn the phone into a
        // rattle). A drag that ends where it started stays silent.
        if (target != start) Haptics.seek();
        unawaited(_player.seek(clamped));
        _pokeControls();
      },
      onVerticalDragStart: (DragStartDetails details) {
        if (_controlsLocked) return;
        // A drag starting means the finger moved: never a hold.
        _cancelHold();
        _disengageHold2x();
        _dragAccumDy = 0;
      },
      onVerticalDragUpdate: (DragUpdateDetails details) {
        if (_controlsLocked) return;
        // 0.2.55: vertical swipes no longer change the volume or the
        // brightness at all (the user asked for that to be gone) —
        // they are ONLY the "go back to the page" gesture below.
        _dragAccumDy += details.delta.dy;
      },
      onVerticalDragEnd: (DragEndDetails details) {
        if (_controlsLocked) return;
        // 0.2.55: drag DOWN anywhere on the picture and the player
        // returns to the watch page — the episode never stops, it
        // simply plays inline again with the episodes and likes
        // underneath, like YouTube.
        if (_dragAccumDy > 70 || (details.primaryVelocity ?? 0) > 700) {
          _dragAccumDy = 0;
          // 0.2.63: the player is folding away — one light tap.
          Haptics.tap();
          _minimise();
          return;
        }
        _dragAccumDy = 0;
      },
      child: const SizedBox.expand(),
    );
  }

  /// The unlock button (0.2.17): rendered by the Stack on its own
  /// layer while [_controlsLocked], never inside [_buildControls] —
  /// see the note at the call site. It unlocks on pointer-DOWN
  /// (0.2.18), not on tap-up: any touch on the button unlocks
  /// instantly and brings the full controls back (via
  /// [_pokeControls]), even if the touch becomes a double-tap or
  /// a drag.
  Widget _buildUnlockButton(Color accent) {
    return Center(
      child: _RoundButton(
        icon: Icons.lock_open_rounded,
        size: 56,
        iconSize: 28,
        accentIcon: true,
        accent: accent,
        tooltip: 'Unlock controls',
        onTapDown: (_) {
          setState(() => _controlsLocked = false);
          _pokeControls();
        },
      ),
    );
  }

  /// Zeus/Steps layout (0.2.3): NO top bar, NO bottom bar — every
  /// control floats directly over the video. Buttons are flat icons
  /// with no circular background (0.2.5), accent color from Settings.
  ///
  /// 0.2.4: a Stack, not a Column — the center cluster sits at the
  /// EXACT vertical center of the screen (the old Column centered it
  /// in the space between the bars, which lands above center because
  /// the bottom bar is taller than the top bar). Top bar pinned to
  /// the top, Skip + bottom bar pinned to the bottom.
  Widget _buildControls(Color accent) {
    return AnimatedOpacity(
      opacity: _controlsVisible ? 1 : 0,
      duration: const Duration(milliseconds: 250),
      child: Stack(
        children: <Widget>[
          Positioned(top: 0, left: 0, right: 0, child: _buildTopBar(accent)),
          // Exact vertical center of the screen.
          Center(child: _buildCenterControls(accent)),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                StreamBuilder<Duration>(
                  stream: _player.stream.position,
                  initialData: _player.state.position,
                  builder:
                      (BuildContext context, AsyncSnapshot<Duration> snap) {
                        final Duration pos = snap.data ?? Duration.zero;
                        final double posSeconds = pos.inMilliseconds / 1000.0;
                        // 0.2.4: REAL AniSkip segments — "Skip Intro"
                        // only while the position is inside the OP
                        // segment, "Skip Outro" only inside the ED
                        // segment. 0.2.11 adds "Skip Recap" the same
                        // way. No AniSkip data -> no button at
                        // all, never the old hardcoded 85s jump.
                        final SkipInterval? op = _skipTimes?.op;
                        final SkipInterval? ed = _skipTimes?.ed;
                        final SkipInterval? recap = _skipTimes?.recap;
                        final bool showIntro =
                            _store.skipIntro &&
                            op != null &&
                            op.contains(posSeconds);
                        final bool showRecap =
                            _store.skipIntro &&
                            recap != null &&
                            recap.contains(posSeconds);
                        final bool showOutro =
                            _store.skipIntro &&
                            ed != null &&
                            ed.contains(posSeconds);
                        // (label, seek target). Flow analysis: a true
                        // showIntro/showRecap/showOutro implies its
                        // interval is non-null, so the accesses below
                        // are safe.
                        final (String, double)? skip = showIntro
                            ? ('Skip Intro', op.endTime)
                            : showRecap
                            ? ('Skip Recap', recap.endTime)
                            : showOutro
                            ? ('Skip Outro', ed.endTime)
                            : null;
                        if (skip == null) {
                          return const SizedBox.shrink();
                        }
                        final String skipLabel = skip.$1;
                        final double target = skip.$2;
                        return Align(
                          alignment: Alignment.centerRight,
                          child: Padding(
                            padding: const EdgeInsets.only(
                              right: 16,
                              bottom: 12,
                            ),
                            child: ElevatedButton(
                              onPressed: () {
                                unawaited(
                                  _player.seek(
                                    Duration(
                                      milliseconds: (target * 1000).round(),
                                    ),
                                  ),
                                );
                                _pokeControls();
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              child: Text(
                                skipLabel,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                ),
                _buildBottomBar(accent),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Center cluster: medium flat buttons — -10s / play-pause /
  /// +10s (the red-circled area of the reference). No circles (0.2.5).
  Widget _buildCenterControls(Color accent) {
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _RoundButton(
            icon: Icons.replay_10_rounded,
            size: 48,
            iconSize: 26,
            accent: accent,
            tooltip: 'Back 10 seconds',
            onTap: () => unawaited(_seekBy(-10, showFlash: true)),
          ),
          const SizedBox(width: 28),
          // 0.2.19: while casting, the center button mirrors the TV
          // state — the local player's stream is frozen.
          StreamBuilder<bool>(
            stream: _casting
                ? _cast.mediaStateStream.map((CastMediaState s) => s.playing)
                : _player.stream.playing,
            initialData: _casting
                ? _castState.playing
                : _player.state.playing,
            builder: (BuildContext context, AsyncSnapshot<bool> snap) {
              final bool playing = snap.data ?? false;
              return _RoundButton(
                icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 60,
                iconSize: 34,
                accent: accent,
                tooltip: playing ? 'Pause' : 'Play',
                onTap: _togglePlay,
              );
            },
          ),
          const SizedBox(width: 28),
          _RoundButton(
            icon: Icons.forward_10_rounded,
            size: 48,
            iconSize: 26,
            accent: accent,
            tooltip: 'Forward 10 seconds',
            onTap: () => unawaited(_seekBy(10, showFlash: true)),
          ),
        ],
      ),
    );
  }

  /// Double-tap seek feedback: a brief dark badge on the tapped side
  /// ("-10s" / "+10s") or a play/pause flash in the center.
  Widget _buildSeekFlash() {
    final bool? left = _seekFlashLeft;
    final Alignment alignment = left == null
        ? Alignment.center
        : left
        ? const Alignment(-0.55, 0)
        : const Alignment(0.55, 0);
    final Widget child = left == null
        ? Icon(
            // 0.2.19: while casting, the flash mirrors the TV.
            (_casting ? _castState.playing : _player.state.playing)
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded,
            color: Colors.white,
            size: 36,
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                left ? Icons.replay_10_rounded : Icons.forward_10_rounded,
                color: Colors.white,
                size: 30,
              ),
              const SizedBox(height: 2),
              Text(
                '${left ? '-' : '+'}$_seekFlashAmount s',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          );
    return IgnorePointer(
      child: Align(
        alignment: alignment,
        child: Container(
          width: 76,
          height: 76,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.55),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
          ),
          alignment: Alignment.center,
          child: child,
        ),
      ),
    );
  }

  /// Top row, floating over the video (0.2.40 redesign): a soft scrim
  /// instead of bare text, an EP chip beside the episode title, and the
  /// actions grouped in one quiet pill. Tap the title block to open the
  /// episode list.
  Widget _buildTopBar(Color accent) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xD9000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 2, 10, 18),
          child: Row(
            children: <Widget>[
              IconButton(
                icon: const Icon(
                  Icons.arrow_back_rounded,
                  color: Colors.white,
                  size: 26,
                ),
                // 0.2.50: the back arrow returns to the watch page
                // still playing, exactly like the swipe down.
                onPressed: _minimise,
              ),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _showEpisodeSheet,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        widget.anime.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.1,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              'EP ${_currentEpisode.number}',
                              style: const TextStyle(
                                color: Colors.black,
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              _currentEpisode.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.24),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _RoundButton(
                      icon: Icons.playlist_play_rounded,
                      size: 38,
                      iconSize: 21,
                      accent: accent,
                      active: _store.autoplayNext,
                      tooltip: _store.autoplayNext
                          ? 'Autoplay is on'
                          : 'Autoplay is off',
                      onTap: () {
                        _store.setAutoplayNext(!_store.autoplayNext);
                        setState(() {});
                        _pokeControls();
                      },
                    ),
                    _RoundButton(
                      icon: Icons.closed_caption_rounded,
                      size: 38,
                      iconSize: 21,
                      accent: accent,
                      active: _player.state.track.subtitle.id != 'no',
                      tooltip: 'Closed captions',
                      onTap: () => unawaited(_toggleCaptions()),
                    ),
                    _RoundButton(
                      icon: _airplayActive
                          ? Icons.airplay_rounded
                          : Icons.airplay,
                      size: 38,
                      iconSize: 21,
                      accent: accent,
                      active: _airplayActive,
                      tooltip: _airplayActive
                          ? 'Stop AirPlay${_airplayTvName == null ? '' : ' — $_airplayTvName'}'
                          : 'Play on your TV',
                      onTap: _onAirPlayTap,
                    ),
                    _RoundButton(
                      icon: Icons.settings_rounded,
                      size: 38,
                      iconSize: 21,
                      accent: accent,
                      tooltip: 'Video settings',
                      onTap: () => unawaited(_showPlayerToolsSheet()),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Bottom, floating over the video (0.2.40 redesign): one scrim, a
  /// clean seek row, then a SINGLE row of controls — captions / audio /
  /// server on the left, speed / playback tools / lock / next on the
  /// right. Volume, sleep timer, aspect ratio and quality moved into
  /// the tools sheet, so the bar no longer crams ten glyphs into the
  /// corner. Nothing here changed what the buttons DO.
  Widget _buildBottomBar(Color accent) {
    // The "More episodes" pill needs room beside the other buttons; a
    // narrow (portrait) full screen keeps the old row untouched.
    final bool showMorePill = MediaQuery.of(context).size.width >= 520;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: <Color>[Color(0xE6000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 12, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              StreamBuilder<Duration>(
                stream: _casting
                    ? _cast.mediaStateStream.map(
                        (CastMediaState s) => s.position,
                      )
                    : _player.stream.position,
                initialData: _casting
                    ? _castState.position
                    : _player.state.position,
                builder:
                    (BuildContext context, AsyncSnapshot<Duration> snap) {
                  final Duration pos = snap.data ?? Duration.zero;
                  final Duration dur = _casting
                      ? _castState.duration
                      : _player.state.duration;
                  final double max = dur.inMilliseconds.toDouble().clamp(
                    1,
                    double.infinity,
                  );
                  return Row(
                    children: <Widget>[
                      Text(
                        _formatDuration(pos),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          fontFeatures: <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: accent,
                            inactiveTrackColor: Colors.white24,
                            thumbColor: accent,
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 14,
                            ),
                          ),
                          child: Slider(
                            value: pos.inMilliseconds.toDouble().clamp(
                              0,
                              max,
                            ),
                            max: max,
                            onChanged: (double v) {
                              if (_casting) {
                                unawaited(
                                  _cast.seek(
                                    Duration(milliseconds: v.round()),
                                  ),
                                );
                              } else {
                                unawaited(
                                  _player.seek(
                                    Duration(milliseconds: v.round()),
                                  ),
                                );
                              }
                            },
                          ),
                        ),
                      ),
                      Text(
                        _formatDuration(dur),
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          fontFeatures: <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 2),
              Row(
                children: <Widget>[
                  if (showMorePill) ...<Widget>[
                    _MoreEpisodesPill(
                      thumbUrl:
                          (_nextEpisode ?? _currentEpisode).thumbnailUrl ??
                          widget.anime.posterUrl,
                      onTap: _openEpisodesPanel,
                    ),
                    const SizedBox(width: 8),
                  ],
                  _RoundButton(
                    icon: Icons.lock_rounded,
                    size: 38,
                    iconSize: 19,
                    accent: accent,
                    tooltip: 'Lock controls',
                    onTap: () => setState(() => _controlsLocked = true),
                  ),
                  const Spacer(),
                  if (_previousEpisode != null)
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _RoundButton(
                          icon: Icons.skip_previous_rounded,
                          size: 38,
                          iconSize: 22,
                          accent: accent,
                          tooltip: 'Previous episode',
                          onTap: () => _selectEpisode(_previousEpisode!),
                        ),
                        Text(
                          'EP ${_previousEpisode!.number}',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7),
                            fontSize: 8.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(width: 10),
                  if (_nextEpisode != null)
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _RoundButton(
                          icon: Icons.skip_next_rounded,
                          size: 38,
                          iconSize: 22,
                          accent: accent,
                          tooltip: 'Next episode',
                          onTap: () => _selectEpisode(_nextEpisode!),
                        ),
                        Text(
                          'NEXT · EP ${_nextEpisode!.number}',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7),
                            fontSize: 8.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The gear sheet (0.2.40, rebuilt 0.2.61).
  ///
  /// The old version was a fixed-height card of nine rows inside a Column
  /// that could not scroll: on a phone it ran off the bottom of the
  /// screen, so the last sections (subtitles, audio, cast, lock) could
  /// not be reached at all, and the rows were uneven because every row
  /// carried a chevron but no right-hand value.
  ///
  /// This is YouTube's sheet: a grab handle, compact one-line rows with
  /// the current value on the right, quiet section labels, and a list
  /// that scrolls when the screen is short — so every control is
  /// reachable, on a phone and on a tablet.
  Future<void> _showPlayerToolsSheet() async {
    final String rateLabel =
        '${_rate.toStringAsFixed(_rate.truncateToDouble() == _rate ? 0 : 2)}x';
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        final bool isDark =
            Theme.of(sheetContext).brightness == Brightness.dark;
        const Color accent = Colors.white;
        final Color text = isDark ? Colors.white : const Color(0xFF101014);
        final Color muted =
            isDark ? const Color(0xFF9797AB) : const Color(0xFF6E6E80);
        final Color surface = isDark ? const Color(0xFF16161B) : Colors.white;
        final Color line = (isDark ? Colors.white : Colors.black)
            .withValues(alpha: 0.07);
        final double maxHeight = MediaQuery.sizeOf(sheetContext).height * 0.82;

        Widget row(
          IconData icon,
          String label,
          String value,
          VoidCallback onTap, {
          bool active = false,
        }) {
          return InkWell(
            onTap: onTap,
            child: SizedBox(
              height: 50,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: <Widget>[
                    Icon(
                      icon,
                      size: 20,
                      color: active ? accent : text.withValues(alpha: 0.88),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active ? accent : text,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.1,
                        ),
                      ),
                    ),
                    if (value.isNotEmpty)
                      Text(
                        value,
                        style: TextStyle(
                          color: muted,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    const SizedBox(width: 6),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 19,
                      color: muted.withValues(alpha: 0.8),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        Widget header(String label) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 2),
          child: Text(
            label,
            style: TextStyle(
              color: muted,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.1,
            ),
          ),
        );

        Widget divider() => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Divider(height: 1, color: line),
        );

        return SafeArea(
          top: false,
          child: Container(
            constraints: BoxConstraints(maxHeight: maxHeight),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const SizedBox(height: 8),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: muted.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 4),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 14),
                    children: <Widget>[
                      header('PLAYBACK'),
                      row(
                        Icons.high_quality_rounded,
                        'Quality',
                        'Auto',
                        () {
                          Navigator.of(sheetContext).pop();
                          _showQualityPanel();
                        },
                      ),
                      row(
                        Icons.speed_rounded,
                        'Playback speed',
                        rateLabel,
                        () {
                          Navigator.of(sheetContext).pop();
                          _cycleSpeed();
                        },
                      ),
                      row(
                        Icons.volume_up_rounded,
                        'Volume',
                        '',
                        () {
                          Navigator.of(sheetContext).pop();
                          unawaited(_showVolumeSheet());
                        },
                      ),
                      row(
                        Icons.aspect_ratio_rounded,
                        'Aspect ratio',
                        _aspectLabel,
                        () {
                          Navigator.of(sheetContext).pop();
                          _cycleAspect();
                        },
                      ),
                      row(
                        Icons.bedtime_rounded,
                        'Sleep timer',
                        '',
                        () {
                          Navigator.of(sheetContext).pop();
                          _showSleepPanel();
                        },
                      ),
                      divider(),
                      header('SUBTITLES'),
                      row(
                        Icons.closed_caption_rounded,
                        'Subtitles',
                        _player.state.track.subtitle.id == 'no' ? 'Off' : 'On',
                        () {
                          Navigator.of(sheetContext).pop();
                          _showSubtitlesPanel();
                        },
                        active: _player.state.track.subtitle.id != 'no',
                      ),
                      divider(),
                      header('AUDIO & SOURCE'),
                      row(
                        Icons.music_note_rounded,
                        'Audio',
                        _audioLang,
                        () {
                          Navigator.of(sheetContext).pop();
                          _showAudioPanel();
                        },
                      ),
                      row(
                        Icons.storage_rounded,
                        'Server',
                        widget.store.preferredServer,
                        () {
                          Navigator.of(sheetContext).pop();
                          _showSourcesPanel();
                        },
                      ),
                      divider(),
                      header('CONNECT'),
                      row(
                        Icons.cast_rounded,
                        'Cast to TV',
                        _casting ? 'On' : 'Off',
                        () {
                          Navigator.of(sheetContext).pop();
                          unawaited(_onCastButton());
                        },
                        active: _casting,
                      ),
                      row(
                        Icons.airplay,
                        'AirPlay',
                        _airplayActive ? 'On' : 'Off',
                        () {
                          Navigator.of(sheetContext).pop();
                          unawaited(_onAirPlayTap());
                        },
                        active: _airplayActive,
                      ),
                      row(
                        Icons.picture_in_picture_alt_rounded,
                        'Picture in picture',
                        _inPip ? 'On' : 'Off',
                        () {
                          Navigator.of(sheetContext).pop();
                          final AnibeeMpvPip? bridge = _pipBridge;
                          if (_inPip && bridge != null) {
                            unawaited(bridge.exitPiP());
                          } else {
                            unawaited(_enterPip());
                          }
                        },
                        active: _inPip,
                      ),
                      divider(),
                      header('CONTROLS'),
                      row(
                        Icons.lock_rounded,
                        'Lock controls',
                        '',
                        () {
                          Navigator.of(sheetContext).pop();
                          setState(() => _controlsLocked = true);
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _formatDuration(Duration d) {
    final int h = d.inHours;
    final String m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final String s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}

/// One player control button — FLAT floating icon (0.2.5): the icon
/// (or the speed label) floats directly over the video with NO
/// circular background — no glossy gradient, no border, no circle,
/// no shadow blob. Only a soft drop shadow under the glyph itself,
/// so it stays readable over bright video (same trick as the title
/// text above it). The tap hit area stays the same size as before;
/// only the visible circle goes. The icon turns the Settings accent
/// color when the control is active (e.g. subtitles on) — the player
/// color follows the accent picker, never a hardcoded color.
class _RoundButton extends StatelessWidget {
  const _RoundButton({
    this.icon,
    required this.size,
    this.iconSize = 22,
    required this.accent,
    this.active = false,
    this.accentIcon = false,
    this.tooltip,
    this.onTap,
    this.onTapDown,
  });

  final IconData? icon;
  final double size;
  final double iconSize;
  final Color accent;
  final bool active;
  final bool accentIcon;
  final String? tooltip;
  final VoidCallback? onTap;

  /// 0.2.18: fire on pointer-DOWN instead of tap-up. Only the
  /// unlock button uses this — it must unlock the instant it is
  /// touched, with no tap-up / gesture-arena wait, even if the
  /// touch becomes a double-tap or a drag.
  final GestureTapDownCallback? onTapDown;

  @override
  Widget build(BuildContext context) {
    final bool useAccent = active || accentIcon;
    final Color iconColor = useAccent ? accent : Colors.white;
    final Widget content = SizedBox(
      width: size,
      height: size,
      child: Center(
        child: _ShadowIcon(icon: icon!, size: iconSize, color: iconColor),
      ),
    );
    final Widget button = InkWell(
      onTap: onTap,
      onTapDown: onTapDown,
      borderRadius: BorderRadius.circular(10),
      child: content,
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// An icon with a soft drop shadow and no background of its own:
/// the glyph twice, a dark copy offset 1px down behind the real one.
class _ShadowIcon extends StatelessWidget {
  const _ShadowIcon({
    required this.icon,
    required this.size,
    required this.color,
  });

  final IconData icon;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        Transform.translate(
          offset: const Offset(0, 1),
          child: Icon(
            icon,
            size: size,
            color: Colors.black.withValues(alpha: 0.45),
          ),
        ),
        Icon(icon, size: size, color: color),
      ],
    );
  }
}

/// Accent radio used for the selected row in a side panel (0.2.4):
/// filled accent circle with a white dot when selected, outlined
/// when not. Never a hardcoded gold.
class _PanelRadio extends StatelessWidget {
  const _PanelRadio({required this.selected, required this.accent});

  final bool selected;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? accent : Colors.transparent,
        border: Border.all(color: selected ? accent : Colors.white38, width: 2),
      ),
      alignment: Alignment.center,
      child: selected
          ? Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            )
          : null,
    );
  }
}

/// Small round - / + button for the panel steppers (size, opacity).
class _StepperButton extends StatelessWidget {
  const _StepperButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: 0.08),
          border: Border.all(color: Colors.white.withValues(alpha: 0.20)),
        ),
        child: Icon(icon, color: Colors.white, size: 16),
      ),
    );
  }
}

enum _HudKind { volume, brightness, seek }

/// One gesture-HUD state: volume / brightness carry a 0..1 value for
/// the animated bar; seek carries only a label ("+12 s").
class _HudState {
  // 0.2.55: vertical swipes no longer change volume/brightness, so the
  // HUD is only used for the horizontal seek hint now.
  const _HudState.seek({required this.label})
    : kind = _HudKind.seek,
      value = null;

  final _HudKind kind;
  final double? value;
  final String label;
}

/// Centered animated gesture HUD (MX Player / VLC style): big icon +
/// label + a smoothly animated progress bar for volume/brightness.
/// Fades in while swiping, fades out shortly after the swipe ends.
/// The last state is kept during the fade-out so it doesn't vanish
/// abruptly.
class _GestureHud extends StatefulWidget {
  const _GestureHud({required this.state, required this.accent});

  final _HudState? state;
  final Color accent;

  @override
  State<_GestureHud> createState() => _GestureHudState();
}

class _GestureHudState extends State<_GestureHud> {
  _HudState? _last;

  @override
  void didUpdateWidget(_GestureHud oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.state != null) _last = widget.state;
  }

  @override
  Widget build(BuildContext context) {
    final _HudState? shown = widget.state ?? _last;
    final bool visible = widget.state != null;
    return Center(
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 250),
        child: shown == null
            ? const SizedBox.shrink()
            : Container(
                width: 176,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 18,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.15),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(_iconFor(shown), color: Colors.white, size: 36),
                    const SizedBox(height: 10),
                    Text(
                      shown.label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (shown.value != null) ...<Widget>[
                      const SizedBox(height: 12),
                      TweenAnimationBuilder<double>(
                        tween: Tween<double>(end: shown.value),
                        duration: const Duration(milliseconds: 150),
                        builder:
                            (BuildContext context, double value, Widget? _) {
                              return Container(
                                width: 136,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: Colors.white24,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                                alignment: Alignment.centerLeft,
                                child: Container(
                                  width: 136 * value.clamp(0, 1),
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: widget.accent,
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              );
                            },
                      ),
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  IconData _iconFor(_HudState state) {
    switch (state.kind) {
      case _HudKind.volume:
        final double v = state.value ?? 0;
        if (v <= 0) return Icons.volume_off_rounded;
        if (v < 0.5) return Icons.volume_down_rounded;
        return Icons.volume_up_rounded;
      case _HudKind.brightness:
        return Icons.wb_sunny_rounded;
      case _HudKind.seek:
        return state.label.startsWith('-')
            ? Icons.fast_rewind_rounded
            : Icons.fast_forward_rounded;
    }
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.accent, required this.onRetry});

  final Color accent;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black87,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.error_outline_rounded,
                color: Colors.white70,
                size: 44,
              ),
              const SizedBox(height: 16),
              const Text(
                "Couldn't load episode",
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'The video could not load. Check your connection and '
                'try again.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: 14),
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: onRetry,
                style: ElevatedButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 0.2.52: YouTube's end-of-video card, full screen. Autoplay OFF
/// waits here with Close / Play next; autoplay ON runs the countdown
/// under the episode name. Close opens the "More episodes" carousel,
/// so the user chooses what plays next instead of being told.
class _NextEpisodeOverlay extends StatelessWidget {
  const _NextEpisodeOverlay({
    required this.countdown,
    required this.next,
    required this.animeTitle,
    required this.posterUrl,
    required this.accent,
    required this.onPlayNext,
    required this.onClose,
  });

  /// Seconds left on the autoplay countdown, or null when the player
  /// is paused at the end with autoplay OFF — the card then waits for
  /// the user instead of counting down.
  final int? countdown;
  final Episode? next;
  final String animeTitle;
  final String? posterUrl;
  final Color accent;
  final VoidCallback onPlayNext;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final String? thumb = next?.thumbnailUrl ?? posterUrl;
    final double width = MediaQuery.of(context).size.width;
    final double thumbWidth = (width * 0.42).clamp(150.0, 420.0);
    return Positioned.fill(
      child: ColoredBox(
        color: const Color(0xF2000000),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Text(
                      'Up next',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: onClose,
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                // Tapping the episode block closes the card too (the
                // 0.2.9 rule: a near-miss on a small target must not
                // swallow the tap).
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onClose,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: thumbWidth,
                          child: AspectRatio(
                            aspectRatio: 16 / 9,
                            child: NetImage(url: thumb),
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              'Up next: Episode ${next?.number ?? ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              next?.title ?? animeTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              animeTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 12.5,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              countdown != null
                                  ? 'Playing in $countdown s'
                                  : 'Paused at the end',
                              style: TextStyle(
                                color: countdown != null ? accent : Colors.white70,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _EndCardButton(
                        label: 'Close',
                        filled: false,
                        onTap: onClose,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _EndCardButton(
                        label: 'Play next',
                        filled: true,
                        onTap: onPlayNext,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-width pill button under the end card (YouTube's Close / Play).
class _EndCardButton extends StatelessWidget {
  const _EndCardButton({
    required this.label,
    required this.filled,
    required this.onTap,
  });

  final String label;
  final bool filled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: filled ? Colors.white : const Color(0xFF2A2A32),
      borderRadius: BorderRadius.circular(26),
      child: InkWell(
        borderRadius: BorderRadius.circular(26),
        onTap: onTap,
        child: SizedBox(
          height: 50,
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: filled ? Colors.black : Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The "More episodes" pill in the bottom-left of the full-screen
/// controls: label + the upcoming episode's thumbnail, like YouTube's
/// "More videos". Opens [_EpisodesCarouselOverlay].
class _MoreEpisodesPill extends StatelessWidget {
  const _MoreEpisodesPill({required this.thumbUrl, required this.onTap});

  final String? thumbUrl;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(19),
      child: InkWell(
        borderRadius: BorderRadius.circular(19),
        onTap: onTap,
        child: SizedBox(
          height: 38,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(width: 13),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 112),
                child: const Text(
                  'More episodes',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 7),
              Padding(
                padding: const EdgeInsets.all(4),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 50,
                    height: 28,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        NetImage(url: thumbUrl),
                        Center(
                          child: Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white.withValues(alpha: 0.92),
                            size: 17,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 0.2.52: the full-screen episode browser — a horizontal carousel of
/// episode cards, opened from the "More episodes" pill or the end
/// card's Close. Full screen only; the watch page keeps its list.
class _EpisodesCarouselOverlay extends StatelessWidget {
  const _EpisodesCarouselOverlay({
    required this.anime,
    required this.episodes,
    required this.currentNumber,
    required this.cardWidth,
    required this.controller,
    required this.onClose,
    required this.onPick,
  });

  final Anime anime;
  final List<Episode> episodes;
  final int currentNumber;
  final double cardWidth;
  final ScrollController? controller;
  final VoidCallback onClose;
  final ValueChanged<Episode> onPick;

  @override
  Widget build(BuildContext context) {
    // 0.2.54 — YouTube's phone "More videos" sheet. The episode keeps
    // playing: the picture stays visible behind a dim scrim, and the
    // episodes sit in a sheet at the bottom, so the anime shows above
    // and behind it. There is no chip/filter row on purpose — this
    // only ever lists this anime's own episodes.
    final double rowHeight = (cardWidth * 9 / 16) + 66;
    return Positioned.fill(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // Dim, never hide, the live picture. A tap on the video above
          // the sheet closes the browser, like YouTube.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const <double>[0.0, 0.5, 1.0],
                  colors: <Color>[
                    Colors.black.withValues(alpha: 0.32),
                    Colors.black.withValues(alpha: 0.58),
                    Colors.black.withValues(alpha: 0.84),
                  ],
                ),
              ),
            ),
          ),
          // The sheet: title row + the horizontal episode row, anchored
          // at the bottom so the playing picture is not covered.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 10, 0, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 6, 0),
                        child: Row(
                          children: <Widget>[
                            const Text(
                              'More episodes',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 21,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                anime.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Close',
                              onPressed: onClose,
                              icon: const Icon(
                                Icons.close_rounded,
                                color: Colors.white,
                                size: 26,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 2),
                      SizedBox(
                        height: rowHeight,
                        child: ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                          itemCount: episodes.length,
                          separatorBuilder: (BuildContext context, int _) =>
                              const SizedBox(width: 12),
                          itemBuilder: (BuildContext context, int i) {
                            final Episode ep = episodes[i];
                            final bool current = ep.number == currentNumber;
                            return SizedBox(
                              width: cardWidth,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => onPick(ep),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(12),
                                      child: AspectRatio(
                                        aspectRatio: 16 / 9,
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: <Widget>[
                                            NetImage(
                                              url: ep.thumbnailUrl ??
                                                  anime.posterUrl,
                                            ),
                                            if (current)
                                              ColoredBox(
                                                color: Colors.black.withValues(
                                                  alpha: 0.45,
                                                ),
                                              ),
                                            Positioned(
                                              left: 8,
                                              bottom: 8,
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: current
                                                      ? const Color(0xFFF06292)
                                                      : Colors.black
                                                          .withValues(
                                                          alpha: 0.7,
                                                        ),
                                                  borderRadius:
                                                      BorderRadius.circular(5),
                                                ),
                                                child: Text(
                                                  'EP ${ep.number}',
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w800,
                                                  ),
                                                ),
                                              ),
                                            ),
                                            if (current)
                                              const Center(
                                                child: Icon(
                                                  Icons
                                                      .play_circle_fill_rounded,
                                                  color: Colors.white,
                                                  size: 32,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      ep.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        height: 1.25,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      current ? 'Now playing' : anime.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: current
                                            ? const Color(0xFFF06292)
                                            : Colors.white54,
                                        fontSize: 11.5,
                                        fontWeight: current
                                            ? FontWeight.w700
                                            : FontWeight.w400,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One episode cell in the in-player chooser sheet (0.2.10): the
/// accent-filled selected cell + tap-to-select, shared by the grid
/// and the single row so both look and behave the same.
class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.episode,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final Episode episode;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? accent : const Color(0xFF1C1C1F),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          '${episode.number}',
          style: TextStyle(
            color: selected ? Colors.black : Colors.white70,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// (The 0.2.10 single horizontal episode row was removed in 0.2.11:
/// short anime now show Detail-style episode CARDS in the chooser.)

/// Empty state of the Cast picker (0.2.20): while discovery is still
/// running with no devices yet, a spinner + 'Searching…' — so
/// "still looking" is distinguishable from "nothing found". After
/// [kSearchWindow] with no device, the pink cast icon in a soft
/// pink circle + 'No Cast devices found'.
class _CastPickerEmptyState extends StatefulWidget {
  const _CastPickerEmptyState();

  static const Duration kSearchWindow = Duration(seconds: 8);

  @override
  State<_CastPickerEmptyState> createState() => _CastPickerEmptyStateState();
}

class _CastPickerEmptyStateState extends State<_CastPickerEmptyState> {
  Timer? _timer;
  bool _searchedLongEnough = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_CastPickerEmptyState.kSearchWindow, () {
      if (mounted) setState(() => _searchedLongEnough = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_searchedLongEnough) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Color(0xFFF06292),
              ),
            ),
            SizedBox(width: 10),
            Text(
              'Searching…',
              style: TextStyle(color: Colors.white70, fontSize: 15),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFFF06292).withValues(alpha: 0.18),
            ),
            child: const Icon(
              Icons.cast_rounded,
              color: Color(0xFFF06292),
              size: 34,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'No Cast devices found',
            style: TextStyle(color: Colors.white70, fontSize: 15),
          ),
        ],
      ),
    );
  }
}
