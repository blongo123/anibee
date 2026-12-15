import 'package:flutter/material.dart';

import 'settings_store.dart';
import 'widgets/adaptive.dart';
import 'widgets/glass_nav.dart';

/// App-wide chrome state (0.2.56): the ONE navigation bar and where it
/// belongs.
///
/// The bar used to live inside the tab shell only, so every pushed page
/// (anime page, settings, downloads…) had no navigation at all. It now
/// sits in `MaterialApp.builder`, above every route, and two things can
/// take it away:
///
///  * a SCREEN that is meant to be immersive — the episode page while it
///    plays and the full-screen player call [hideNav] / [showNav];
///  * a ROUTE that is not a page (a dialog, a bottom sheet): those carry
///    their own surface and must not have the pill floating on top, so
///    the observer flips [routeChanged].
///
/// Everything is a counter / a flag, so an odd disposal order can never
/// leave the bar hidden for good.
/// The index of the Settings ("You") tab in the app shell. It is the
/// one tab without the floating navigation pill (0.2.61).
const int kSettingsTab = 4;

/// The animetsu navigation bar (0.2.68): a flat, full-width black bar
/// with icon + label, flush with the bottom edge. It is the default
/// style; the old floating pill styles stay available in Settings.
const String kFlatNavStyle = 'flat';

class AppChrome extends ChangeNotifier {
  AppChrome._();

  static final AppChrome instance = AppChrome._();

  /// The app's navigator — tapping a tab from a pushed page has to pop
  /// back to the shell first, and `MaterialApp.builder` has no
  /// Navigator above it to ask.
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  int _tab = 0;
  bool _pageOnTop = true;
  bool _suspended = true;

  /// 0.2.72 — YouTube-style chrome. The Home page sets this while the
  /// user scrolls: down means the wordmark bar AND the navigation bar
  /// leave the screen, up (or back at the very top) means both return.
  ///
  /// It is its own [ValueNotifier], NOT a [notifyListeners] flag: a
  /// scroll that flips it must repaint the two bars only, not the whole
  /// tab shell and every Home row (that would be a stutter per scroll
  /// direction change).
  final ValueNotifier<bool> scrollHidden = ValueNotifier<bool>(false);

  /// 0.2.68: WHY A SET AND NOT A COUNTER. The bar used to be hidden by a
  /// number that each screen raised in `initState` and lowered in
  /// `dispose`. If any `dispose` skipped its one `showNav` (an exception
  /// in the clean-up above it, or two hides for one show), the number
  /// stayed above zero for the rest of the session — which is exactly the
  /// "navigation bar disappears when you exit a show" report. Now each
  /// screen names itself, so hiding twice is one hide, and showing is
  /// safe to call in any order.
  final Set<Object> _hides = <Object>{};

  /// A hide that no screen owns (tests, one-off calls).
  static final Object _appLevel = Object();

  /// The selected tab (Home … You).
  int get tab => _tab;

  /// True when the bar should be on screen.
  bool get navVisible => !_suspended && _pageOnTop && _hides.isEmpty;

  void setTab(int index) {
    // A new destination always starts with its chrome on screen.
    scrollHidden.value = false;
    if (_tab == index) return;
    _tab = index;
    notifyListeners();
  }

  /// A screen asked for the whole display (episode page, full player).
  /// Pass the caller (`this`) so a second call from the same screen
  /// cannot stack up another hide.
  void hideNav([Object? owner]) {
    if (!_hides.add(owner ?? _appLevel)) return;
    notifyListeners();
  }

  /// That screen went away.
  void showNav([Object? owner]) {
    if (!_hides.remove(owner ?? _appLevel)) return;
    notifyListeners();
  }

  /// Back at the tab shell: nothing can own a hide there, so clear them
  /// all. A safety net for a screen that never reached its `showNav`.
  /// The scroll-hidden bars come back too (0.2.72): a page opened from a
  /// scrolled-down Home must not leave the next page without a bar.
  void resetHides() {
    scrollHidden.value = false;
    if (_hides.isEmpty) return;
    _hides.clear();
    notifyListeners();
  }

  /// Splash / lock screen: no bar at all.
  void suspend() {
    if (_suspended) return;
    _suspended = true;
    notifyListeners();
  }

  void resume() {
    if (!_suspended) return;
    _suspended = false;
    notifyListeners();
  }

  /// The top route changed: only page routes keep the bar.
  void routeChanged({required bool pageOnTop}) {
    if (_pageOnTop == pageOnTop) return;
    _pageOnTop = pageOnTop;
    notifyListeners();
  }

  /// A tab was tapped in the bar: switch, and leave whatever page is
  /// open on top of the shell — YouTube's behaviour when you pick a
  /// destination from a video page.
  void selectTab(int index) {
    scrollHidden.value = false;
    setTab(index);
    final NavigatorState? nav = navigatorKey.currentState;
    if (nav != null && nav.canPop()) {
      nav.popUntil((Route<dynamic> route) => route.isFirst);
    }
  }
}

/// Feeds route changes into [AppChrome]: dialogs and bottom sheets are
/// [PopupRoute]s (the bar steps aside), pages are [PageRoute]s (the bar
/// stays).
class ChromeRouteObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    AppChrome.instance.routeChanged(pageOnTop: _isPage(route));
    // 0.2.72: a page opened from a scrolled-down Home gets its bars
    // back — the scroll-hidden state belongs to Home's list only.
    AppChrome.instance.scrollHidden.value = false;
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    AppChrome.instance.routeChanged(pageOnTop: _isPage(previousRoute));
    // 0.2.68: back at the shell — a hide left behind by the page that
    // just closed must not keep the bar off screen.
    if (previousRoute == null || previousRoute.isFirst) {
      AppChrome.instance.resetHides();
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    AppChrome.instance.routeChanged(pageOnTop: _isPage(previousRoute));
    if (previousRoute == null || previousRoute.isFirst) {
      AppChrome.instance.resetHides();
    }
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    AppChrome.instance.routeChanged(pageOnTop: _isPage(newRoute));
  }

  /// A null route means "nothing above the shell" — a page.
  bool _isPage(Route<dynamic>? route) =>
      route == null || route is PageRoute<dynamic>;
}

/// The floating navigation pill, drawn above every route (0.2.56).
///
/// It slides down and fades out instead of blinking away, so switching
/// into the player and back out feels like one motion.
class GlobalNavBar extends StatelessWidget {
  const GlobalNavBar({super.key, required this.store});

  final SettingsStore store;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // 0.2.72: the scroll flag is a ValueNotifier, so it joins the same
      // listenable — the bar leaves and returns with the scroll without
      // rebuilding the page behind it.
      listenable: Listenable.merge(<Listenable>[
        AppChrome.instance,
        AppChrome.instance.scrollHidden,
        store,
      ]),
      builder: (BuildContext context, Widget? _) {
        final AppChrome chrome = AppChrome.instance;
        // The keyboard owns the bottom of the screen: the bar would
        // sit on top of the search results, so it steps out until the
        // keyboard closes (same rule the shell used).
        final bool keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
        // 0.2.68: the animetsu bar sits on every tab, Settings ("You")
        // included — that is how animetsu looks. Only the old floating
        // pill still steps off the Settings page (0.2.61), because it
        // floated over the last rows of the list.
        final bool flat = store.navStyle == kFlatNavStyle;
        // 0.2.72: scrolling down on Home takes the bar away; a small
        // scroll up brings it back, exactly like YouTube's bottom bar.
        final bool show =
            chrome.navVisible &&
            !keyboard &&
            !chrome.scrollHidden.value &&
            (flat || chrome.tab != kSettingsTab);
        final bool wide = isWideScreen(context);
        final bool isDark = Theme.of(context).brightness == Brightness.dark;
        final Color accent = Theme.of(context).colorScheme.primary;
        final Widget bar = GlassNavBar(
          currentIndex: chrome.tab,
          onTap: chrome.selectTab,
          accent: accent,
          isDark: isDark,
          navStyle: store.navStyle,
          navTint: store.navTint,
          // 0.2.61: the bar's avatar is whichever provider the profile
          // card is showing.
          avatarUrl: store.profileProvider == 'mal'
              ? (store.malAvatarUrl ?? store.anilistAvatarUrl)
              : (store.anilistAvatarUrl ?? store.malAvatarUrl),
        );
        if (flat) {
          // Full width, flush with the bottom edge, over the page (not
          // inside it) — the animetsu bar. It draws its own black
          // surface and its own home-indicator padding.
          return Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              ignoring: !show,
              child: AnimatedSlide(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                offset: show ? Offset.zero : const Offset(0, 1.1),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  opacity: show ? 1 : 0,
                  child: bar,
                ),
              ),
            ),
          );
        }
        return Positioned.fill(
          child: IgnorePointer(
            ignoring: !show,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: AnimatedSlide(
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
                offset: show ? Offset.zero : const Offset(0, 1.6),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                  opacity: show ? 1 : 0,
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: 16,
                      right: 16,
                      bottom: wide ? 24 : 20,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: wide ? 620 : double.infinity,
                      ),
                      child: bar,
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
