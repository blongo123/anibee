import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models.dart';
import '../services/app_services.dart';
import '../services/miruro_resolver.dart';
import '../settings_store.dart';
import '../widgets/adaptive.dart';
import '../widgets/ui_kit.dart';
import 'trailer_player.dart';

/// How a full-screen player session ended (0.2.47, extended 0.2.49).
enum PlayerExit {
  /// Normal close (back button, end-of-episode card, X).
  closed,

  /// The user dragged down all the way out of the WATCH page: the
  /// episode keeps playing in the mini player instead of stopping.
  mini,

  /// The user dragged down INSIDE the watch page (0.2.49): the video
  /// simply returns to its inline slot and keeps playing — no mini
  /// window until the watch page itself is left, like YouTube.
  inline,
}

/// The ONE YouTube-style floating player, shared app-wide (0.2.47).
///
/// It reuses the [TrailerPlayer] the watch page was already playing,
/// so nothing restarts: the picture simply leaves the page and appears
/// in a small window over whatever the user browses next. 0.2.55 made
/// it YouTube's box: play/pause top-left, X top-right, a tap brings
/// the full watch page back with the same second, and the box only
/// ever goes away when the user closes it — it keeps playing, and it
/// moves on to the next episode by itself.
class MiniPlayerController extends ChangeNotifier {
  static final MiniPlayerController instance = MiniPlayerController();

  MiniPlayerController();

  TrailerPlayer? _player;
  bool _ownsPlayer = false;
  SettingsStore? _store;
  AppServices? _services;
  Anime? _anime;
  Episode? _episodeObj;
  List<Episode> _episodes = const <Episode>[];
  ResolvedStream? _stream;
  String _subDub = 'Sub';
  String? _debrid;
  String _title = '';
  String _subtitle = '';
  bool _visible = false;

  /// Set when an episode finished with autoplay OFF: the window shows
  /// the next episode instead of the picture (no buttons, like
  /// YouTube's small box).
  Episode? _nextUp;
  bool _advancing = false;
  StreamSubscription<bool>? _completedSub;

  /// Installed by the app shell: a tap on the box opens the watch page
  /// for the episode inside it.
  void Function()? onExpand;

  /// Top-left corner of the window inside the free space, as a 0..1
  /// fraction — resolution independent, so a phone and a tablet keep
  /// the window where the user put it.
  double _x = 1;
  double _y = 1;
  double _scale = 1;

  TrailerPlayer? get player => _player;

  /// 0.2.56: a player that was disposed while the box was hidden must
  /// never leave a box on screen that cannot be opened or closed.
  bool get visible =>
      _visible && _player != null && !(_player?.isDisposed ?? true);
  String get title => _title;
  String get subtitle => _subtitle;
  double get x => _x;
  double get y => _y;
  double get scale => _scale;
  Anime? get anime => _anime;
  Episode? get episode => _episodeObj;
  List<Episode> get episodes => _episodes;
  ResolvedStream? get stream => _stream;
  String get subDub => _subDub;
  String? get debrid => _debrid;
  Episode? get nextUp => _nextUp;

  /// Take over a playing session. [owned] means this controller should
  /// dispose the player when the window is closed (the caller has no
  /// other use for it).
  void attach(
    TrailerPlayer player, {
    required String title,
    required String subtitle,
    bool owned = false,
    SettingsStore? store,
    Anime? anime,
    int? episode,
    AppServices? services,
    List<Episode>? episodes,
    ResolvedStream? stream,
    String subDub = 'Sub',
    String? debrid,
  }) {
    _player = player;
    _ownsPlayer = owned;
    _store = store;
    _services = services;
    _anime = anime;
    _episodeObj = episode == null
        ? null
        : _findEpisode(episodes, episode) ??
            Episode(
              number: episode,
              title: 'Episode $episode',
              duration: '24:00',
              synopsis: '',
              airDate: '',
              hasDub: true,
            );
    _episodes = episodes ?? const <Episode>[];
    _stream = stream;
    _subDub = subDub;
    _debrid = debrid;
    _title = title;
    _subtitle = subtitle;
    _visible = true;
    _nextUp = null;
    _x = 1;
    _y = 1;
    _scale = 1;
    _listenForEnd();
    notifyListeners();
  }

  Episode? _findEpisode(List<Episode>? list, int number) {
    if (list == null) return null;
    for (final Episode e in list) {
      if (e.number == number) return e;
    }
    return null;
  }

  void _listenForEnd() {
    _completedSub?.cancel();
    final TrailerPlayer? p = _player;
    if (p == null) return;
    _completedSub = p.player.stream.completed.listen((bool done) {
      if (!done || !_visible || !identical(_player, p)) return;
      unawaited(_onEpisodeFinished());
    });
  }

  /// The next episode in this anime, if the watch page gave us the
  /// list — that is what lets the box continue on its own.
  Episode? _nextEpisode() {
    final Episode? cur = _episodeObj;
    if (cur == null || _episodes.isEmpty) return null;
    Episode? best;
    for (final Episode e in _episodes) {
      if (e.number <= cur.number) continue;
      if (best == null || e.number < best.number) best = e;
    }
    return best;
  }

  Future<void> _onEpisodeFinished() async {
    final Episode? next = _nextEpisode();
    if (next == null) return;
    // Autoplay off (or no way to resolve): show the card, stay put.
    final SettingsStore? store = _store;
    if (store == null || !store.autoplayNext) {
      _nextUp = next;
      notifyListeners();
      return;
    }
    await _advance(next);
  }

  Future<void> _advance(Episode next) async {
    final TrailerPlayer? p = _player;
    final AppServices? services = _services;
    final Anime? anime = _anime;
    final SettingsStore? store = _store;
    if (p == null || services == null || anime == null || store == null) {
      _nextUp = next;
      notifyListeners();
      return;
    }
    if (_advancing) return;
    _advancing = true;
    try {
      final ResolvedStream? stream = await services.resolveEpisode(
        anime: anime,
        episode: next.number,
        subDub: _subDub,
        store: store,
        debrid: _debrid,
        server: store.preferredServer,
      );
      if (!_visible || !identical(_player, p)) return;
      if (stream == null) {
        _nextUp = next;
        notifyListeners();
        return;
      }
      _stream = stream;
      _episodeObj = next;
      _subtitle = 'Episode ${next.number}';
      _nextUp = null;
      notifyListeners();
      await p.loadStream(
        stream,
        muted: false,
        subtitleLanguage: store.subtitleLanguage,
      );
    } finally {
      _advancing = false;
    }
  }

  void expand() {
    onExpand?.call();
  }

  void moveTo(double x, double y) {
    _x = x.clamp(0.0, 1.0);
    _y = y.clamp(0.0, 1.0);
    notifyListeners();
  }

  void setScale(double scale) {
    _scale = scale.clamp(0.65, 1.6);
    notifyListeners();
  }

  /// Hide the window but keep the stream running (the watch page is
  /// about to own the surface again).
  void hide() {
    if (!_visible) return;
    _visible = false;
    notifyListeners();
  }

  /// 0.2.56 — THE DISAPPEARING BOX.
  ///
  /// Tapping the box hides it and opens the watch page around the same
  /// player. When that page was then closed, the hand-off saw "the box
  /// already has this player" and returned without ever making it
  /// visible again: the episode kept playing (audio, progress, next
  /// episode) with no picture, no pause and no close button anywhere.
  /// The hand-off now calls this instead of giving up, so the box
  /// always comes back to the page it belongs to.
  void reshow() {
    final TrailerPlayer? p = _player;
    if (p == null || p.isDisposed) return;
    _visible = true;
    _nextUp = null;
    notifyListeners();
  }

  /// Opening the watch page for a DIFFERENT session: the mini window
  /// must not keep playing in the background.
  Future<void> closeIfOther(TrailerPlayer player) async {
    if (!_visible) return;
    if (identical(_player, player)) {
      hide();
      return;
    }
    await close();
  }

  Future<void> togglePlay() async {
    final TrailerPlayer? p = _player;
    if (p == null) return;
    if (p.player.state.completed) {
      // Finished with autoplay off: play restarts the episode.
      await p.player.play();
      return;
    }
    await p.player.playOrPause();
  }

  /// Stop playback and take the window away. 0.2.49: the exact spot is
  /// recorded first, so closing the mini window still saves where the
  /// user left off — reopening the episode resumes there.
  Future<void> close() async {
    final TrailerPlayer? p = _player;
    final bool owned = _ownsPlayer;
    final SettingsStore? store = _store;
    final Anime? anime = _anime;
    final int? episode = _episodeObj?.number;
    final Duration pos = p?.player.state.position ?? Duration.zero;
    final Duration dur = p?.player.state.duration ?? Duration.zero;
    await _completedSub?.cancel();
    _completedSub = null;
    _player = null;
    _ownsPlayer = false;
    _store = null;
    _services = null;
    _anime = null;
    _episodeObj = null;
    _episodes = const <Episode>[];
    _stream = null;
    _debrid = null;
    _nextUp = null;
    _visible = false;
    notifyListeners();
    if (p == null) return;
    // 0.2.56: let the frame that removes the box's Video widget run
    // before the texture is torn down — stopping a player in the same
    // tick its surface is unmounted is how a close used to leave the
    // app with a dead picture.
    await WidgetsBinding.instance.endOfFrame;
    if (store != null && anime != null && episode != null) {
      if (pos > Duration.zero) {
        await store.setResumeSeconds(
          store.resumeKeyFor(anime, episode),
          pos.inSeconds.toDouble(),
        );
        await store.recordWatch(
          anime: anime,
          episode: episode,
          positionSeconds: pos.inSeconds.toDouble(),
          durationSeconds: dur.inSeconds.toDouble(),
        );
      }
    }
    await p.stop();
    if (owned) p.dispose();
  }
}

/// The floating window itself. Sits above the whole app (installed in
/// MaterialApp.builder), so it follows the user between pages.
class MiniPlayerOverlay extends StatefulWidget {
  const MiniPlayerOverlay({super.key, this.controller});

  final MiniPlayerController? controller;

  @override
  State<MiniPlayerOverlay> createState() => _MiniPlayerOverlayState();
}

class _MiniPlayerOverlayState extends State<MiniPlayerOverlay>
    with TickerProviderStateMixin {
  MiniPlayerController get _c =>
      widget.controller ?? MiniPlayerController.instance;

  double _baseScale = 1;
  double _left = 0;
  double _top = 0;
  bool _pinching = false;

  /// 0.2.59: YouTube's two motions — the window SCALES IN when an
  /// episode shrinks into it, and grows out to the full picture when it
  /// is tapped, so the page underneath never blinks.
  late final AnimationController _appear = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );
  late final AnimationController _grow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );
  bool _rendered = false;
  bool _expanding = false;

  static const double _margin = 12;

  @override
  void initState() {
    super.initState();
    _rendered = _c.visible;
    if (_rendered) _appear.value = 1;
    _c.addListener(_syncVisibility);
  }

  @override
  void dispose() {
    _c.removeListener(_syncVisibility);
    _appear.dispose();
    _grow.dispose();
    super.dispose();
  }

  /// 0.2.61: while the window is growing into the watch page it is not a
  /// floating box any more — it is on its way to becoming that page's
  /// own picture, so the moment it has to go it is simply taken away
  /// instead of shrinking back into the corner.
  bool _handoff = false;

  void _syncVisibility() {
    final bool visible = _c.visible;
    if (visible && !_rendered) {
      setState(() => _rendered = true);
      _appear.forward(from: 0);
      return;
    }
    if (visible || !_rendered) return;
    if (_handoff) {
      // The watch page finished fading in behind us: drop the window in
      // the same frame its own video slot is already painting.
      _handoff = false;
      _appear.value = 0;
      _grow.value = 0;
      setState(() => _rendered = false);
      return;
    }
    _appear.reverse().whenComplete(() {
      if (mounted && !_c.visible) setState(() => _rendered = false);
    });
  }

  /// The watch page's video slot, in screen coordinates: full width (up
  /// to the reading frame on a tablet), 16:9, right under the status
  /// bar — exactly where the page paints its inline picture.
  static Rect _videoSlot(Size screen, EdgeInsets safe) {
    final double width = math.min(screen.width, kReadingWidth);
    final double side = (screen.width - width) / 2;
    return Rect.fromLTWH(side, safe.top, width, width * 9 / 16);
  }

  /// Grow the window out to the slot the watch page is about to paint,
  /// let the page cross-fade in around it, and only then disappear.
  ///
  /// 0.2.61 — the old version stretched the box to the whole PORTRAIT
  /// screen (a tall, wrong-shaped black rectangle) and then swapped the
  /// page in on top: that is the "weird aspect ratio thing" then jump
  /// the user reported. The box now keeps 16:9 the whole way and lands
  /// exactly on the page's picture.
  Future<void> _expandFromBox() async {
    if (_expanding) return;
    _expanding = true;
    await _grow.forward();
    if (!mounted) {
      _expanding = false;
      return;
    }
    _handoff = true;
    _c.expand();
    // The app shell hides the window when the page's fade completes. If
    // nothing took over (no watch page to expand into), put it back.
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    _expanding = false;
    if (!_c.visible || !_rendered) return;
    _handoff = false;
    await _grow.reverse();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (BuildContext context, Widget? _) {
        final TrailerPlayer? player = _c.player;
        if (!_rendered || player == null) return const SizedBox.shrink();
        final Size screen = MediaQuery.sizeOf(context);
        final EdgeInsets safe = MediaQuery.paddingOf(context);
        double width = (screen.width * 0.62).clamp(210.0, 380.0) * _c.scale;
        width = width.clamp(150.0, math.max(150.0, screen.width - _margin * 2));
        final double height = width * 9 / 16;
        final double freeX = math.max(
          0.0,
          screen.width - width - _margin * 2,
        );
        // Leave room for the status bar and the bottom bar.
        final double freeY = math.max(
          0.0,
          screen.height - height - safe.top - safe.bottom - _margin * 2 - 96,
        );
        final double left = _margin + _c.x * freeX;
        final double top = safe.top + _margin + _c.y * freeY;

        final Episode? nextUp = _c.nextUp;
        final Anime? anime = _c.anime;
        final Rect slot = _videoSlot(screen, safe);

        return AnimatedBuilder(
          animation: Listenable.merge(<Listenable>[_appear, _grow]),
          builder: (BuildContext context, Widget? _) {
            final double t = Curves.easeOutCubic.transform(_appear.value);
            final double g = Curves.easeOutCubic.transform(_grow.value);
            final Rect rect = Rect.lerp(
              Rect.fromLTWH(left, top, width, height),
              slot,
              g,
            )!;
            final double radius = 12 * (1 - g);
            final double controlFade = (1 - g * 1.6).clamp(0.0, 1.0);
            return Stack(
              children: <Widget>[
                // The page's arrival: what is behind the box dims as it
                // grows, so the cross-fade to the watch page reads as
                // one motion instead of two.
                if (g > 0.001)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: 0.55 * g),
                      ),
                    ),
                  ),
                Positioned(
                  left: rect.left,
                  top: rect.top,
                  child: Opacity(
                    opacity: t,
                    child: Transform.scale(
                      scale: 0.88 + 0.12 * t,
                      alignment: Alignment.bottomRight,
                      child: GestureDetector(
                        // 0.2.55: a tap on the box brings the watch page
                        // back — same second, same episode, with the
                        // episodes and likes underneath, like YouTube.
                        onTap: () => unawaited(_expandFromBox()),
                        onScaleStart: (ScaleStartDetails d) {
                          _baseScale = _c.scale;
                          _left = left;
                          _top = top;
                          _pinching = d.pointerCount > 1;
                        },
                        onScaleUpdate: (ScaleUpdateDetails d) {
                          if (d.pointerCount > 1) {
                            _pinching = true;
                            _c.setScale(_baseScale * d.scale);
                            return;
                          }
                          _left += d.focalPointDelta.dx;
                          _top += d.focalPointDelta.dy;
                          _c.moveTo(
                            freeX == 0 ? _c.x : (_left - _margin) / freeX,
                            freeY == 0
                                ? _c.y
                                : (_top - safe.top - _margin) / freeY,
                          );
                        },
                        onScaleEnd: (ScaleEndDetails d) {
                          if (_pinching) {
                            _pinching = false;
                            return;
                          }
                          // 0.2.55: dragging the box no longer closes
                          // it — only the X does. It just settles
                          // against the nearer side.
                          _c.moveTo(
                            _left + width / 2 < screen.width / 2 ? 0 : 1,
                            _c.y,
                          );
                        },
                        child: Material(
                          color: Colors.transparent,
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(radius),
                              boxShadow: <BoxShadow>[
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: 0.45 * (1 - g),
                                  ),
                                  blurRadius: 18 * (1 - g),
                                  offset: Offset(0, 6 * (1 - g)),
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(radius),
                              child: SizedBox(
                                width: rect.width,
                                height: rect.height,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: <Widget>[
                                    const ColoredBox(color: Colors.black),
                                    if (nextUp != null)
                                      // Autoplay off: the next episode's
                                      // card, with no buttons under it.
                                      NetImage(
                                        url:
                                            nextUp.thumbnailUrl ??
                                            anime?.posterUrl,
                                      )
                                    else
                                      Video(
                                        controller: player.controller,
                                        controls: NoVideoControls,
                                        fit: BoxFit.contain,
                                      ),
                                    if (nextUp != null)
                                      Positioned(
                                        left: 0,
                                        right: 0,
                                        bottom: 0,
                                        child: Container(
                                          padding: const EdgeInsets.fromLTRB(
                                            8,
                                            14,
                                            8,
                                            6,
                                          ),
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(
                                              begin: Alignment.topCenter,
                                              end: Alignment.bottomCenter,
                                              colors: <Color>[
                                                Colors.transparent,
                                                Colors.black.withValues(
                                                  alpha: 0.85,
                                                ),
                                              ],
                                            ),
                                          ),
                                          child: Text(
                                            'Up next · Episode ${nextUp.number}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                    // Play / pause: top-LEFT, like
                                    // YouTube's box. The controls step out
                                    // as the box becomes the page.
                                    Positioned(
                                      left: 4,
                                      top: 4,
                                      child: Opacity(
                                        opacity: controlFade,
                                        child: StreamBuilder<bool>(
                                          stream: player.player.stream.playing,
                                          initialData:
                                              player.player.state.playing,
                                          builder:
                                              (
                                                BuildContext context,
                                                AsyncSnapshot<bool> snap,
                                              ) {
                                                final bool playing =
                                                    snap.data ?? false;
                                                return _MiniButton(
                                                  icon: playing
                                                      ? Icons.pause_rounded
                                                      : Icons.play_arrow_rounded,
                                                  tooltip: playing
                                                      ? 'Pause'
                                                      : 'Play',
                                                  onTap: () => unawaited(
                                                    _c.togglePlay(),
                                                  ),
                                                );
                                              },
                                        ),
                                      ),
                                    ),
                                    // Close: top-RIGHT.
                                    Positioned(
                                      right: 4,
                                      top: 4,
                                      child: Opacity(
                                        opacity: controlFade,
                                        child: _MiniButton(
                                          icon: Icons.close_rounded,
                                          tooltip: 'Close',
                                          onTap: () =>
                                              unawaited(_c.close()),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _MiniButton extends StatelessWidget {
  const _MiniButton({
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
      child: Material(
        color: Colors.black.withValues(alpha: 0.5),
        shape: const CircleBorder(),
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(icon, color: Colors.white, size: 18),
          ),
        ),
      ),
    );
  }
}
