import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'app_chrome.dart';
import 'app_shell.dart';
import 'models.dart';
import 'screens/detail_screen.dart';
import 'player/mini_player.dart';
import 'screens/lock_screen.dart';
import 'services/anilist_service.dart';
import 'services/animetsu_service.dart';
import 'services/app_services.dart';
import 'services/image_cache.dart';
import 'services/provider_config.dart';
import 'settings_store.dart';
import 'theme.dart';
import 'widgets/page_route.dart';
import 'widgets/splash_view.dart';

/// 0.2.60: an airing alert carries `airing:<anilistId>`. Tapping it
/// resolves that id and opens the title's page, so the notification is
/// a door into the episode instead of a dead end.
Future<void> openAiringAlert({
  required AppServices services,
  required SettingsStore store,
  required String payload,
}) async {
  const String prefix = 'airing:';
  if (!payload.startsWith(prefix)) return;
  final int? id = int.tryParse(payload.substring(prefix.length).trim());
  if (id == null) return;
  final Anime? anime = await services.anilist.mediaById(id);
  if (anime == null) return;
  final NavigatorState? nav = AppChrome.instance.navigatorKey.currentState;
  if (nav == null) return;
  await nav.push(
    SmoothPageRoute<void>(
      builder: (BuildContext context) =>
          DetailScreen(anime: anime, store: store, services: services),
    ),
  );
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  // 0.2.62 — the speed pass. Two caches come up in the background and
  // nothing on the first frame waits for them: artwork that is already
  // on the phone, and the last session's AniList answers.
  unawaited(ImageDiskCache.instance.warmUp());
  unawaited(AniListService.attachDiskCache());
  // 0.2.19: the saved Home feed, so Home's first frame is the real feed
  // instead of the bundled catalogue.
  unawaited(AnimetsuService.warmUp());
  final SettingsStore store = await SettingsStore.load();
  // Remote provider config: fetched on launch, bundled fallback when
  // offline (see lib/services/provider_config.dart).
  final ProviderConfigService configService =
      await ProviderConfigService.load();
  // M2 real services: AniList, Miruro resolver, Debrid, OAuth.
  // The config service is passed in so MAL token refresh can use the
  // config's client ID (0.2.3: client IDs live in the remote config,
  // never typed in by the user).
  final AppServices services = AppServices.create(configService: configService);
  runApp(
    AniBeeApp(store: store, configService: configService, services: services),
  );
  // 0.2.62: notification setup, the download-row clean-up and the
  // resume/progress sync used to run BEFORE `runApp` — the app sat on
  // the launch screen while they finished, which is why opening AniBee
  // felt slower than opening YouTube. They still run on every launch,
  // just after the first frame is on screen.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(_startupChores(store: store, services: services));
  });
}

/// Post-first-frame work: real, but never a reason to keep the user
/// waiting at launch.
Future<void> _startupChores({
  required SettingsStore store,
  required AppServices services,
}) async {
  // 0.2.10: local airing alerts — init once, never prompts here
  // (permission is asked once at first use from the Home airing
  // section). A failed init must never break anything.
  try {
    await services.airingNotifications.init(
      onTap: (String payload) => unawaited(
        openAiringAlert(services: services, store: store, payload: payload),
      ),
    );
  } catch (_) {
    // Notifications are best-effort.
  }
  try {
    // 0.2.5: drop download rows the M1 simulation left behind (they
    // claim 'downloaded' but no file was ever saved — tapping them
    // did nothing). Real records + files are untouched.
    await services.downloads.pruneStale(store);
    // 0.2.60: a killed app left downloads "downloading" — mark them
    // paused, then resume them (and pull AniList progress) in the
    // background so launch is never blocked.
    await services.downloads.markInterrupted(store);
  } catch (_) {
    // A broken download record must never take the app down.
  }
  unawaited(services.resumeDownloads(store));
  unawaited(services.pullProgress(store));
}

class AniBeeApp extends StatefulWidget {
  const AniBeeApp({
    super.key,
    required this.store,
    required this.configService,
    required this.services,
  });

  final SettingsStore store;
  final ProviderConfigService configService;
  final AppServices services;

  @override
  State<AniBeeApp> createState() => _AniBeeAppState();
}

/// 0.2.56 — why this is a StatefulWidget now: it used to rebuild the
/// ENTIRE MaterialApp on every store notification, and the store
/// notifies every few seconds while an episode plays (progress, resume
/// spot). That rebuilt every page and every image on the way to the
/// screen — the "AniBee feels slow / stiff" report. Only the handful of
/// appearance settings below are allowed to rebuild the app; everything
/// else listens to the store where it actually needs it.
class _AniBeeAppState extends State<AniBeeApp> {
  late int _accentIndex = widget.store.accentIndex;
  late ThemeMode _themeMode = widget.store.themeMode;
  late String _bgStyle = widget.store.bgStyle;
  late double _textScale = widget.store.uiTextScale;

  @override
  void initState() {
    super.initState();
    applyBackgroundStyle(_bgStyle);
    widget.store.addListener(_onStoreChanged);
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    final SettingsStore store = widget.store;
    if (store.accentIndex == _accentIndex &&
        store.themeMode == _themeMode &&
        store.bgStyle == _bgStyle &&
        store.uiTextScale == _textScale) {
      return;
    }
    setState(() {
      _accentIndex = store.accentIndex;
      _themeMode = store.themeMode;
      _bgStyle = store.bgStyle;
      _textScale = store.uiTextScale;
      applyBackgroundStyle(_bgStyle);
    });
  }

  @override
  Widget build(BuildContext context) {
    final SettingsStore store = widget.store;
    final Color accent =
        kAccentOptions[_accentIndex.clamp(0, kAccentOptions.length - 1)].color;
    return MaterialApp(
      title: 'AniBee',
      debugShowCheckedModeBanner: false,
      navigatorKey: AppChrome.instance.navigatorKey,
      navigatorObservers: <NavigatorObserver>[ChromeRouteObserver()],
      theme: AppTheme.light(accent),
      darkTheme: AppTheme.dark(accent),
      themeMode: _themeMode,
      // Style → Text size, applied app-wide.
      builder: (BuildContext context, Widget? child) {
        final double scale = _textScale.clamp(0.8, 1.4);
        return MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: Stack(
            children: <Widget>[
              child ?? const SizedBox.shrink(),
              // 0.2.56: the navigation bar belongs to the APP, not to
              // one tab — it follows the user onto every page (except
              // the episode page and the full-screen player, which ask
              // for the whole display).
              GlobalNavBar(store: store),
              // 0.2.47: the floating mini player sits above every page
              // (and above the bar), so a minimised episode follows the
              // user.
              const MiniPlayerOverlay(),
            ],
          ),
        );
      },
      home: _RootGate(
        store: store,
        configService: widget.configService,
        services: widget.services,
      ),
    );
  }
}

/// Shows the app lock on launch when enabled + a PIN is set.
class _RootGate extends StatefulWidget {
  const _RootGate({
    required this.store,
    required this.configService,
    required this.services,
  });

  final SettingsStore store;
  final ProviderConfigService configService;
  final AppServices services;

  @override
  State<_RootGate> createState() => _RootGateState();
}

class _RootGateState extends State<_RootGate> {
  bool _unlocked = false;

  /// 0.2.62: an even shorter brand beat. The native launch screen already
  /// shows the logo the moment the icon is tapped, so the in-app splash
  /// only has to cover the hand-off — 0.3 s in, 0.18 s out (0.2.61 held
  /// it 0.62 s + 0.26 s, and 1.4 s before that). Less time staring at a
  /// logo, more time looking at the app.
  bool _showSplash = true;
  double _splashOpacity = 1.0;

  @override
  void initState() {
    super.initState();
    // No navigation over the splash.
    AppChrome.instance.suspend();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Timer(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        setState(() => _splashOpacity = 0);
        Timer(const Duration(milliseconds: 180), () {
          if (!mounted) return;
          setState(() => _showSplash = false);
          final bool locked =
              widget.store.appLockEnabled && widget.store.hasPin && !_unlocked;
          if (!locked) AppChrome.instance.resume();
        });
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool locked =
        widget.store.appLockEnabled && widget.store.hasPin && !_unlocked;
    final Widget content = locked
        ? LockScreen(
            mode: LockMode.unlock,
            store: widget.store,
            onUnlocked: () => setState(() => _unlocked = true),
          )
        : AppShell(
            store: widget.store,
            configService: widget.configService,
            services: widget.services,
          );
    if (!_showSplash) return content;
    return Stack(
      children: <Widget>[
        content,
        SplashView(opacity: _splashOpacity),
      ],
    );
  }
}
