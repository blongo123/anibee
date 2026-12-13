import 'package:flutter/material.dart';

/// Tablet / wide-screen support (0.2.34).
///
/// The app was laid out for a phone: three fixed poster columns, content
/// edge to edge, and the nav pill pinned to the bottom. On an iPad that
/// meant three very large posters per row, a synopsis running across
/// ~800 pt, and a nav bar a hand-span wide. These helpers keep every
/// layout at a comfortable size on any screen:
///
///  * [isWideScreen] — 700 pt and up: an iPad in portrait or landscape,
///    a big foldable, a phone held sideways.
///  * [kReadingWidth] — the widest a column of text or rows should get;
///    past it the eye loses the line.
///  * [ContentFrame] — centres content and caps its width at
///    [kReadingWidth]. On a phone it returns the child untouched, so
///    the phone layout is exactly what it was.

/// Width at which the app switches to the tablet layout (side rail).
const double kWideBreakpoint = 700;

/// Reading width for text-heavy screens (synopsis, settings, lists).
const double kReadingWidth = 860;

/// True on a tablet-sized screen (either orientation).
///
/// 0.2.25 — A PHONE ON ITS SIDE IS NOT A TABLET.
///
/// This read the WIDTH, and a phone in landscape is ~844 pt wide, so the
/// app believed it was an iPad for as long as the phone stayed sideways.
/// The watch page then skipped its own "go back to portrait" rule (see
/// WatchScreen.didChangeMetrics) and kept the 16:9 picture across the
/// whole screen, with the tablet side rail instead of the tab bar — the
/// page looked like the full-screen player. The SHORT side tells a
/// tablet from a phone in any orientation: a phone is under 700 pt on
/// its short side, an iPad is over it.
bool isWideScreen(BuildContext context) =>
    MediaQuery.sizeOf(context).shortestSide >= kWideBreakpoint;

/// Grid columns for a poster wall: derived from the width so the cards
/// keep their natural size instead of growing with the screen. Expressed
/// through `maxCrossAxisExtent` at the call sites — this is the number
/// for the current width, used by the tests.
int posterColumnsFor(BuildContext context, {double tileWidth = 132}) {
  final double width = MediaQuery.sizeOf(context).width - 32;
  return (width / tileWidth).ceil().clamp(3, 8);
}

/// Centres [child] inside a [maxWidth] column on wide screens.
///
/// Implemented with horizontal padding (not a SizedBox in a Row/Align)
/// so the child keeps the SAME height constraints it had before — a
/// scrolling ListView inside stays exactly as it was, only narrower and
/// centred. Below [maxWidth] it is the child, untouched.
class ContentFrame extends StatelessWidget {
  const ContentFrame({
    super.key,
    required this.child,
    this.maxWidth = kReadingWidth,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final double width = MediaQuery.sizeOf(context).width;
    if (width <= maxWidth) return child;
    final double side = (width - maxWidth) / 2;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: side),
      child: child,
    );
  }
}
