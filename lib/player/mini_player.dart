import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models.dart';
import '../settings_store.dart';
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
/// It reuses the [TrailerPlayer] the full player was already playing,
/// so nothing restarts: the picture simply leaves the fullscreen
/// surface and appears in a small window over the page you landed on.
/// The window can be dragged to any corner, pinched bigger or smaller,
/// paused, closed with the X, or dragged down to close — exactly the
/// YouTube behaviour, on a phone or a tablet.
class MiniPlayerController extends ChangeNotifier {
  static final MiniPlayerController instance = MiniPlayerController();

  MiniPlayerController();

  TrailerPlayer? _player;
  bool _ownsPlayer = false;
  SettingsStore? _store;
  Anime? _anime;
  int? _episode;
  String _title = '';
  String _subtitle = '';
  bool _visible = false;

  /// Top-left corner of the window inside the free space, as a 0..1
  /// fraction — resolution independent, so a phone and a tablet keep
  /// the window where the user put it.
  double _x = 1;
  double _y = 1;
  double _scale = 1;

  TrailerPlayer? get player => _player;
  bool get visible => _visible && _player != null;
  String get title => _title;
  String get subtitle => _subtitle;
  double get x => _x;
  double get y => _y;
  double get scale => _scale;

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
  }) {
    _player = player;
    _ownsPlayer = owned;
    _store = store;
    _anime = anime;
    _episode = episode;
    _title = title;
    _subtitle = subtitle;
    _visible = true;
    _x = 1;
    _y = 1;
    _scale = 1;
    notifyListeners();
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

  /// Hide the window but keep the stream running (the full player is
  /// about to own the surface again).
  void hide() {
    if (!_visible) return;
    _visible = false;
    notifyListeners();
  }

  /// Opening the full player for a DIFFERENT session: the mini window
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
    final int? episode = _episode;
    final Duration pos = p?.player.state.position ?? Duration.zero;
    final Duration dur = p?.player.state.duration ?? Duration.zero;
    _player = null;
    _ownsPlayer = false;
    _store = null;
    _anime = null;
    _episode = null;
    _visible = false;
    notifyListeners();
    if (p == null) return;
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

class _MiniPlayerOverlayState extends State<MiniPlayerOverlay> {
  MiniPlayerController get _c =>
      widget.controller ?? MiniPlayerController.instance;

  double _baseScale = 1;
  double _left = 0;
  double _top = 0;
  double _dragDy = 0;
  bool _pinching = false;

  static const double _margin = 12;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (BuildContext context, Widget? _) {
        final TrailerPlayer? player = _c.player;
        if (!_c.visible || player == null) return const SizedBox.shrink();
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

        return Positioned(
          left: left,
          top: top,
          child: GestureDetector(
            onScaleStart: (ScaleStartDetails d) {
              _baseScale = _c.scale;
              _left = left;
              _top = top;
              _dragDy = 0;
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
              _dragDy += d.focalPointDelta.dy;
              _c.moveTo(
                freeX == 0 ? _c.x : (_left - _margin) / freeX,
                freeY == 0 ? _c.y : (_top - safe.top - _margin) / freeY,
              );
            },
            onScaleEnd: (ScaleEndDetails d) {
              if (_pinching) {
                _pinching = false;
                return;
              }
              // Drag it down and let go: closes, like YouTube.
              if (_dragDy > 110) {
                unawaited(_c.close());
                return;
              }
              // Otherwise settle against the nearer side.
              _c.moveTo(_left + width / 2 < screen.width / 2 ? 0 : 1, _c.y);
            },
            child: Material(
              color: Colors.transparent,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.45),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: width,
                    height: height,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        const ColoredBox(color: Colors.black),
                        Video(
                          controller: player.controller,
                          controls: NoVideoControls,
                          fit: BoxFit.contain,
                        ),
                        Positioned(
                          right: 4,
                          top: 4,
                          child: _MiniButton(
                            icon: Icons.close_rounded,
                            tooltip: 'Close',
                            onTap: () => unawaited(_c.close()),
                          ),
                        ),
                        Positioned(
                          left: 4,
                          bottom: 4,
                          child: StreamBuilder<bool>(
                            stream: player.player.stream.playing,
                            initialData: player.player.state.playing,
                            builder:
                                (
                                  BuildContext context,
                                  AsyncSnapshot<bool> snap,
                                ) {
                                  final bool playing = snap.data ?? false;
                                  return _MiniButton(
                                    icon: playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    tooltip: playing ? 'Pause' : 'Play',
                                    onTap: () => unawaited(_c.togglePlay()),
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
          ),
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
