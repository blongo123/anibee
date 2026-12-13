import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../services/haptics.dart';

/// YouTube's controls for the INLINE episode player (0.2.56).
///
/// The watch page used to show a picture that only knew one gesture:
/// tap = play/pause. Real YouTube gives you, without leaving the page:
///
///  * a tap that shows/hides the controls (and hides itself after a
///    few seconds while the episode plays);
///  * back 10 s / play-pause / forward 10 s in the middle;
///  * a draggable progress bar with the current time and the length;
///  * a gear that opens the episode settings (speed, subtitles, audio,
///    server) and the full-screen button next to it.
///
/// Everything is driven from the shared mpv player, so the controls,
/// the mini window and the full player always agree on the second.
class InlinePlayerControls extends StatefulWidget {
  const InlinePlayerControls({
    super.key,
    required this.player,
    required this.onTogglePlay,
    this.onFullscreen,
    required this.onOpenSettings,
    required this.onBack,
    this.badge,
    this.onAirPlay,
    this.airPlayActive = false,
    this.loading = false,
    this.showBack = true,
  });

  final Player player;
  final VoidCallback onTogglePlay;
  /// 0.2.28: no full-screen button on the picture. It sat in the row the
  /// thumb lands on, so opening an episode could expand it by accident —
  /// the report "it goes full screen when I first open an episode". The
  /// full screen is now reached from the gear menu, on purpose.
  final VoidCallback? onFullscreen;
  final VoidCallback onOpenSettings;
  final VoidCallback onBack;

  /// Small label over the picture ("EP 7").
  final String? badge;

  final VoidCallback? onAirPlay;
  final bool airPlayActive;
  final bool loading;
  final bool showBack;

  @override
  State<InlinePlayerControls> createState() => _InlinePlayerControlsState();
}

class _InlinePlayerControlsState extends State<InlinePlayerControls> {
  bool _visible = true;
  bool _playing = false;
  Timer? _hideTimer;
  StreamSubscription<bool>? _playingSub;

  /// 0.2.57: double-tap feedback, YouTube's "-10 / +10" badge on the
  /// half of the picture that was tapped twice.
  bool? _flashLeft;
  bool? _doubleTapLeft;
  Timer? _flashTimer;

  bool _isLeftHalf(double x) {
    final double width = context.size?.width ?? MediaQuery.sizeOf(context).width;
    return x < width / 2;
  }

  static const Duration _visibleFor = Duration(seconds: 4);

  @override
  void initState() {
    super.initState();
    _playing = widget.player.state.playing;
    _playingSub = widget.player.stream.playing.listen((bool playing) {
      if (!mounted) return;
      setState(() => _playing = playing);
      if (playing) {
        _scheduleHide();
      } else {
        _hideTimer?.cancel();
        setState(() => _visible = true);
      }
    });
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _flashTimer?.cancel();
    _playingSub?.cancel();
    super.dispose();
  }

  /// Flash the seek badge on the tapped side for a moment.
  void _flashSeek(bool left) {
    _flashTimer?.cancel();
    setState(() => _flashLeft = left);
    _flashTimer = Timer(const Duration(milliseconds: 550), () {
      if (mounted) setState(() => _flashLeft = null);
    });
  }

  /// YouTube fades its controls out after a few seconds of playback.
  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_playing) return;
    _hideTimer = Timer(_visibleFor, () {
      if (mounted && _playing) setState(() => _visible = false);
    });
  }

  void _toggleChrome() {
    _hideTimer?.cancel();
    setState(() => _visible = !_visible);
    if (_visible) _scheduleHide();
  }

  Future<void> _skip(int seconds) async {
    final Duration position = widget.player.state.position;
    Duration target = position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    await widget.player.seek(target);
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // The whole picture toggles the chrome — exactly one tap target,
        // so a tap never both pauses and hides.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleChrome,
          onDoubleTapDown: (TapDownDetails details) {
            _doubleTapLeft = _isLeftHalf(details.localPosition.dx);
          },
          onDoubleTap: () {
            final bool left = _doubleTapLeft ?? false;
            // 0.2.63: same knock as the full player, so a skip feels
            // identical whether the episode is inline or full screen.
            Haptics.seek();
            unawaited(_skip(left ? -10 : 10));
            _flashSeek(left);
          },
        ),
        IgnorePointer(
          ignoring: !_visible,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            opacity: _visible ? 1 : 0,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                // Readability scrims, like the player's own.
                const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[Color(0x8C000000), Color(0x00000000)],
                        stops: <double>[0, 0.32],
                      ),
                    ),
                  ),
                ),
                const Align(
                  alignment: Alignment.bottomCenter,
                  child: IgnorePointer(
                    child: SizedBox(
                      height: 88,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: <Color>[Color(0x00000000), Color(0xB3000000)],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // Top row: back, badge, AirPlay, full screen.
                Positioned(
                  left: 4,
                  right: 4,
                  top: 2,
                  child: Row(
                    children: <Widget>[
                      if (widget.showBack)
                        _RoundButton(
                          icon: Icons.keyboard_arrow_down_rounded,
                          tooltip: 'Back',
                          onTap: widget.onBack,
                        )
                      else
                        const SizedBox(width: 4),
                      if (widget.badge != null) ...<Widget>[
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1C1C1F),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            widget.badge!,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (widget.onAirPlay != null)
                        _RoundButton(
                          icon: Icons.airplay_rounded,
                          tooltip: 'AirPlay',
                          active: widget.airPlayActive,
                          onTap: widget.onAirPlay!,
                        ),
                      // 0.2.26: the full-screen button moved to the bottom
                      // row, next to the gear. At the top-right it sat on
                      // the spot most taps land on (the top of the picture,
                      // right under the status bar), so a tap meant for the
                      // page opened the full player instead.
                    ],
                  ),
                ),
                // Middle row: -10 s / play / +10 s.
                Center(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      _SkipButton(
                        icon: Icons.replay_10_rounded,
                        tooltip: 'Back 10 seconds',
                        onTap: () => unawaited(_skip(-10)),
                      ),
                      const SizedBox(width: 26),
                      _BigPlayButton(
                        playing: _playing,
                        loading: widget.loading,
                        onTap: widget.onTogglePlay,
                      ),
                      const SizedBox(width: 26),
                      _SkipButton(
                        icon: Icons.forward_10_rounded,
                        tooltip: 'Forward 10 seconds',
                        onTap: () => unawaited(_skip(10)),
                      ),
                    ],
                  ),
                ),
                // Bottom: timeline + time, with the gear sitting on
                // the same line at the right end (0.2.61). It used to
                // drop onto a second line of its own, which is why it
                // looked like a stray blob floating under the video.
                Positioned(
                  left: 10,
                  right: 4,
                  bottom: 3,
                  child: Row(
                    children: <Widget>[
                      Expanded(child: _SeekBar(player: widget.player)),
                      const SizedBox(width: 2),
                      if (widget.onFullscreen != null)
                        _RoundButton(
                          icon: Icons.fullscreen_rounded,
                          tooltip: 'Full screen',
                          onTap: widget.onFullscreen!,
                        ),
                      _RoundButton(
                        icon: Icons.settings_rounded,
                        tooltip: 'Episode settings',
                        onTap: widget.onOpenSettings,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        // 0.2.57: the "-10 / +10" badge after a double-tap, exactly on
        // the side YouTube puts it.
        if (_flashLeft != null)
          IgnorePointer(
            child: Align(
              alignment: _flashLeft!
                  ? const Alignment(-0.62, 0)
                  : const Alignment(0.62, 0),
              child: Container(
                width: 74,
                height: 74,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.5),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.22),
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      _flashLeft!
                          ? Icons.replay_10_rounded
                          : Icons.forward_10_rounded,
                      color: Colors.white,
                      size: 28,
                    ),
                    Text(
                      '10s',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.9),
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Big centre play/pause with YouTube's translucent disc.
class _BigPlayButton extends StatelessWidget {
  const _BigPlayButton({
    required this.playing,
    required this.loading,
    required this.onTap,
  });

  final bool playing;
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // animetsu: one plain white disc with a black glyph.
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 56,
        height: 56,
        decoration: const BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
        ),
        child: loading
            ? const Padding(
                padding: EdgeInsets.all(16),
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: Colors.black,
                ),
              )
            : Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: Colors.black,
                size: 36,
              ),
      ),
    );
  }
}

class _SkipButton extends StatelessWidget {
  const _SkipButton({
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
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: const Color(0xFF1C1C1F).withValues(alpha: 0.9),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: Colors.white, size: 28),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    // animetsu: flat dark disc; the active one flips to white.
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onTap,
        radius: 22,
        child: Container(
          width: 34,
          height: 34,
          margin: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: active
                ? Colors.white
                : const Color(0xFF1C1C1F).withValues(alpha: 0.9),
            shape: BoxShape.circle,
          ),
          child: Icon(
            icon,
            color: active ? Colors.black : Colors.white,
            size: 19,
          ),
        ),
      ),
    );
  }
}

/// Timeline with its own throttled position subscription: mpv ticks far
/// more often than a slider needs, and rebuilding the whole watch page
/// on every tick is exactly the kind of jank this release removes.
class _SeekBar extends StatefulWidget {
  const _SeekBar({required this.player});

  final Player player;

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double? _dragging;
  DateTime _lastPaint = DateTime.fromMillisecondsSinceEpoch(0);
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;

  @override
  void initState() {
    super.initState();
    _position = widget.player.state.position;
    _duration = widget.player.state.duration;
    _positionSub = widget.player.stream.position.listen((Duration p) {
      if (_dragging != null) return;
      final DateTime now = DateTime.now();
      if (now.difference(_lastPaint).inMilliseconds < 200) return;
      _lastPaint = now;
      if (mounted) setState(() => _position = p);
    });
    _durationSub = widget.player.stream.duration.listen((Duration d) {
      if (mounted) setState(() => _duration = d);
    });
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _durationSub?.cancel();
    super.dispose();
  }

  static String _fmt(Duration d) {
    final int total = d.inSeconds;
    final int h = total ~/ 3600;
    final int m = (total % 3600) ~/ 60;
    final int s = total % 60;
    final String mm = m.toString().padLeft(h > 0 ? 2 : 1, '0');
    final String ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    // animetsu: white progress, grey track, no accent colour.
    const Color accent = Colors.white;
    final double maxMs = math.max(1, _duration.inMilliseconds).toDouble();
    final double value = (_dragging ?? _position.inMilliseconds.toDouble())
        .clamp(0.0, maxMs);
    final Duration shown = _dragging == null
        ? _position
        : Duration(milliseconds: _dragging!.round());
    return Row(
      children: <Widget>[
        Text(
          _fmt(shown),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            shadows: <Shadow>[Shadow(color: Colors.black, blurRadius: 4)],
          ),
        ),
        Expanded(
          child: RepaintBoundary(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2.5,
                activeTrackColor: accent,
                inactiveTrackColor: Colors.white.withValues(alpha: 0.28),
                thumbColor: accent,
                overlayColor: Colors.white.withValues(alpha: 0.16),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                trackShape: const RoundedRectSliderTrackShape(),
              ),
              child: Slider(
                value: value,
                max: maxMs,
                onChangeStart: (double v) => setState(() => _dragging = v),
                onChanged: (double v) => setState(() => _dragging = v),
                onChangeEnd: (double v) {
                  setState(() => _dragging = null);
                  unawaited(
                    widget.player.seek(Duration(milliseconds: v.round())),
                  );
                },
              ),
            ),
          ),
        ),
        Text(
          _fmt(_duration),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            shadows: <Shadow>[Shadow(color: Colors.black, blurRadius: 4)],
          ),
        ),
      ],
    );
  }
}
