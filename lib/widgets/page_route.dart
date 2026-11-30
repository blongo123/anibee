import 'package:flutter/cupertino.dart';

/// App-wide push route: the standard iOS push (slide from right) via
/// CupertinoPageRoute, which ALSO gives the native left-edge swipe-back
/// gesture for free — interactive, follows the finger, cancels on
/// release — on every pushed screen (Detail, Player, Settings
/// sub-screens, Lock setup). The back arrow button stays as well.
/// (The old PageRouteBuilder slide+fade had no swipe-back at all.)
class SmoothPageRoute<T> extends CupertinoPageRoute<T> {
  SmoothPageRoute({required super.builder});
}

/// A CROSS-FADE push (0.2.61): no sideways slide, the page simply
/// appears in place.
///
/// It exists for the two moments where a video, not a page, is the
/// thing moving:
///
///  * the mini window growing back into the watch page — the window
///    already covers the exact slot the page paints its video in, so
///    the page fades in around a picture that never jumped, and the
///    window is taken away once the fade finishes;
///  * the full-screen player, which is opened and closed with the
///    picture itself flying between the inline slot and the whole
///    screen (see [kVideoHeroTag]).
class FadePageRoute<T> extends PageRouteBuilder<T> {
  FadePageRoute({required WidgetBuilder builder, super.settings})
    : super(
        transitionDuration: const Duration(milliseconds: 280),
        reverseTransitionDuration: const Duration(milliseconds: 240),
        pageBuilder:
            (
              BuildContext context,
              Animation<double> animation,
              Animation<double> secondaryAnimation,
            ) => builder(context),
        transitionsBuilder:
            (
              BuildContext context,
              Animation<double> animation,
              Animation<double> secondaryAnimation,
              Widget child,
            ) => FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
                reverseCurve: Curves.easeInCubic,
              ),
              child: child,
            ),
      );
}
