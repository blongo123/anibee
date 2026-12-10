import 'package:flutter/material.dart';

import '../services/haptics.dart';

/// A tap target that answers the finger (0.2.63).
///
/// While pressed the child dips to [scale] and springs back on release;
/// a tap also fires one light haptic. Wrapping a poster in this makes a
/// grid feel like it is listening, the way a YouTube thumbnail does,
/// without changing the layout: [AnimatedScale] is a transform, so the
/// card keeps its exact slot and nothing below it moves.
class PressScale extends StatefulWidget {
  const PressScale({
    super.key,
    required this.child,
    this.onTap,
    this.scale = 0.96,
    this.duration = const Duration(milliseconds: 130),
  });

  final Widget child;
  final VoidCallback? onTap;

  /// How far down the child dips while the finger is on it.
  final double scale;

  /// In and out animation length.
  final Duration duration;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _down = false;

  void _set(bool value) {
    if (!mounted || _down == value) return;
    setState(() => _down = value);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      onTap: widget.onTap == null
          ? null
          : () {
              Haptics.tap();
              widget.onTap!();
            },
      // 0.2.67: a slightly longer, eased dip — the old linear-ish
      // 110 ms read as a twitch on a fast tap. The child stays a
      // transform, so the grid cell never moves.
      child: AnimatedScale(
        scale: _down ? widget.scale : 1.0,
        duration: widget.duration,
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}
