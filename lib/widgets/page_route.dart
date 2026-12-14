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
  /// 0.2.31: [opaque] false keeps the page below painted. The full-screen
  /// player uses it so the page's ONE picture shows through a screen that
  /// draws only the controls.
  FadePageRoute({
    required WidgetBuilder builder,
    super.settings,
    super.opaque = true,
  }) : super(
        transitionDuration: const Duration(milliseconds: 260),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (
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
            ) {
              // 0.2.67: the fade carries a 0.985 → 1.0 settle, the way
              // iOS sheets arrive. It is small enough that nothing looks
              // like it zoomed, but the eye reads the page as arriving
              // rather than blinking into place.
              final CurvedAnimation eased = CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
                reverseCurve: Curves.easeInCubic,
              );
              return FadeTransition(
                opacity: eased,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.985, end: 1.0).animate(eased),
                  child: child,
                ),
              );
            },
      );
}
