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

class AppChrome extends ChangeNotifier {
  AppChrome._();

  static final AppChrome instance = AppChrome._();

  /// The app's navigator — tapping a tab from a pushed page has to pop
  /// back to the shell first, and `MaterialApp.builder` has no
  /// Navigator above it to ask.
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  int _tab = 0;
  int _hides = 0;
  bool _pageOnTop = true;
  bool _suspended = true;

  /// The selected tab (Home … You).
  int get tab => _tab;

  /// True when the pill should be on screen.
  bool get navVisible => !_suspended && _pageOnTop && _hides == 0;

  void setTab(int index) {
    if (_tab == index) return;
    _tab = index;
    notifyListeners();
  }

  /// A screen asked for the whole display (episode page, full player).
  void hideNav() {
    _hides++;
    notifyListeners();
  }

  /// That screen went away.
  void showNav() {
    if (_hides == 0) return;
    _hides--;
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
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    AppChrome.instance.routeChanged(pageOnTop: _isPage(previousRoute));
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    AppChrome.instance.routeChanged(pageOnTop: _isPage(previousRoute));
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    AppChrome.instance.routeChanged(pageOnTop: _isPage(newRoute));
  }

  /// A null route means "nothing above the shell" — a page.
  bool _isPage(Route<dynamic>? route) => route == null || route is PageRoute<dynamic>;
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
      listenable: Listenable.merge(<Listenable>[AppChrome.instance, store]),
      builder: (BuildContext context, Widget? _) {
        final AppChrome chrome = AppChrome.instance;
        // The keyboard owns the bottom of the screen: the pill would
        // sit on top of the search results, so it steps out until the
        // keyboard closes (same rule the shell used).
        final bool keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
        // 0.2.61: Settings is a full, quiet page with its own back arrow
        // — the pill does not sit over it (it used to cover the last
        // rows of the list). Every other tab keeps it.
        final bool show =
            chrome.navVisible && !keyboard && chrome.tab != kSettingsTab;
        final bool wide = isWideScreen(context);
        final bool isDark = Theme.of(context).brightness == Brightness.dark;
        final Color accent = Theme.of(context).colorScheme.primary;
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
                      child: GlassNavBar(
                        currentIndex: chrome.tab,
                        onTap: chrome.selectTab,
                        accent: accent,
                        isDark: isDark,
                        navStyle: store.navStyle,
                        navTint: store.navTint,
                        // 0.2.61: the pill's avatar is whichever
                        // provider the profile card is showing.
                        avatarUrl: store.profileProvider == 'mal'
                            ? (store.malAvatarUrl ?? store.anilistAvatarUrl)
                            : (store.anilistAvatarUrl ?? store.malAvatarUrl),
                      ),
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
