import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:reicon_flutter/reicon_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_chrome.dart';
import '../models.dart';
import '../services/app_services.dart';
import '../services/backup_service.dart';
import '../services/oauth_service.dart';
import '../services/provider_config.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/account_card.dart';
import '../widgets/fast_image.dart';
import '../widgets/oauth_webview.dart';
import '../widgets/page_route.dart';
import '../widgets/premium_picker.dart';
import '../widgets/reicon_icon.dart';
import '../widgets/settings_background.dart';
import '../widgets/settings_row.dart';
import '../widgets/top_notification.dart';
import 'downloads_screen.dart';
import 'lock_screen.dart';
import 'player_settings_screen.dart';
import 'sources_screen.dart';

/// Settings — the full list, matching the approved mockup:
/// Accounts, Appearance, Player, Servers, Downloads, Debrid, App Lock.
/// Every row carries a matching Reicon icon (reicon.dev, MIT).
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.store,
    required this.configService,
    required this.services,
    this.onPlayDownload,
  });

  final SettingsStore store;
  final ProviderConfigService configService;
  final AppServices services;

  /// Tapping a downloaded row plays the local file (wired from
  /// AppShell, which owns the player navigation).
  final ValueChanged<String>? onPlayDownload;

  /// Row icons: white in dark mode, accent in light mode — full
  /// contrast on the tinted tile (the M1.1 icons rendered dark-on-dark
  /// because the Reicon colour never reached the stroke; see
  /// ReiconIcon's colorFilter fix).
  Widget _icon(String pathData, BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return ReiconIcon(
      pathData,
      size: 18,
      color: isDark ? Colors.white : Theme.of(context).colorScheme.primary,
    );
  }

  /// Appearance choices that need more than a trailing label (0.2.61):
  /// a title, an optional line of explanation, then the choices on their
  /// own full-width row. The old version squeezed three or four pills
  /// into the right edge of a row, where they ran into the title on a
  /// narrow phone and were hard to hit.
  Widget _chooser(
    BuildContext context, {
    required String title,
    String? subtitle,
    required Widget choices,
  }) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primaryText = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color secondaryText = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 13, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: TextStyle(
              color: primaryText,
              fontSize: 15,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (subtitle != null) ...<Widget>[
            const SizedBox(height: 3),
            Text(
              subtitle,
              style: TextStyle(color: secondaryText, fontSize: 12.5),
            ),
          ],
          const SizedBox(height: 10),
          choices,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primaryText = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color secondaryText = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    final Color accent = Theme.of(context).colorScheme.primary;

    // 0.2.4: the numbers animetsu puts under the profile — minutes
    // watched, episodes watched, titles started. All three come from
    // the real watch history on this device, never a guess.
    final int watchedMinutes = store.watchHistory.fold<int>(
      0,
      (int sum, WatchEntry e) => sum + e.positionSeconds.round(),
    ) ~/
        60;
    final int watchedEpisodes = store.watchHistory.length;
    final int watchedTitles = store.watchHistory
        .map((WatchEntry e) => e.animeId)
        .toSet()
        .length;

    final List<_StripItem> historyItems = <_StripItem>[
      for (final WatchEntry e in store.watchHistory.take(10))
        _StripItem(
          title: e.title,
          note: 'EP ${e.episode}',
          posterUrl: e.posterUrl,
        ),
    ];

    final List<_StripItem> watchlistItems = <_StripItem>[
      for (final Anime a in store.syncedAnimeList
          .where((Anime a) => store.listStatus.containsKey(a.id))
          .take(10))
        _StripItem(title: a.title, posterUrl: a.posterUrl),
    ];

    Widget pillRow(List<Widget> pills) =>
        Wrap(spacing: 6, runSpacing: 6, children: pills);

    Widget tintSwatches() {
      final List<(String, String, Color)> options =
          <(String, String, Color)>[
            (
              'auto',
              'Auto',
              isDark ? const Color(0xFF3A3F4B) : const Color(0xFFD8DBE4),
            ),
            ('dark', 'Dark', const Color(0xFF12161A)),
            ('light', 'Light', const Color(0xFFF2F4F8)),
            ('accent', 'Accent', accent),
          ];
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final (String, String, Color) option in options)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Tooltip(
                message: option.$2,
                child: GestureDetector(
                  onTap: () => store.setNavTint(option.$1),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: option.$3,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: store.navTint == option.$1
                            ? accent
                            : Colors.white24,
                        width: store.navTint == option.$1 ? 2.4 : 1,
                      ),
                    ),
                    child: store.navTint == option.$1
                        ? Icon(
                            Icons.check_rounded,
                            size: 15,
                            color: option.$1 == 'light'
                                ? Colors.black
                                : Colors.white,
                          )
                        : null,
                  ),
                ),
              ),
            ),
        ],
      );
    }

    return ListenableBuilder(
      listenable: store,
      builder: (BuildContext context, Widget? _) {
        return Stack(
          children: <Widget>[
            // 0.2.4: animetsu's pages are flat black — no gradient, no
            // glass sheet behind the list.
            if (isDark)
              const ColoredBox(color: Color(0xFF000000))
            else
              const SettingsBackground(),
            SafeArea(
              bottom: false,
              child: ListView(
                // 0.2.68: room for the flat bar, which stays on this page.
                padding: const EdgeInsets.only(bottom: 120),
                children: <Widget>[
                  // 0.2.61: Settings has its own header with a way back
                  // to Home, because it is the one page without the
                  // navigation pill.
                  // 0.2.4: animetsu's page top — a back arrow and the
                  // page name, nothing else. The profile block below is
                  // the title of this page.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 6, 20, 2),
                    child: Row(
                      children: <Widget>[
                        IconButton(
                          tooltip: 'Back to Home',
                          onPressed: () => AppChrome.instance.selectTab(0),
                          icon: Icon(
                            Icons.arrow_back_rounded,
                            size: 22,
                            color: primaryText,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Text(
                          'You',
                          style: TextStyle(
                            color: primaryText,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 0.2.45: one account card, not a card plus an ACCOUNTS
                  // list that repeated the same two buttons.
                  // 0.2.61: the card carries the AniList ⇄ MAL switch —
                  // one tap swaps the picture and the banner.
                  ListenableBuilder(
                    listenable: configService,
                    builder: (BuildContext context, Widget? _) {
                      return AccountCard(
                        anilist: AccountProfile(
                          connected: store.anilistConnected,
                          name: store.anilistUsername,
                          avatarUrl: store.anilistAvatarUrl,
                          bannerUrl: store.anilistBannerUrl,
                        ),
                        mal: AccountProfile(
                          connected: store.malConnected,
                          name: store.malUsername,
                          avatarUrl: store.malAvatarUrl,
                        ),
                        selected: store.profileProvider == 'mal'
                            ? AccountProvider.mal
                            : AccountProvider.anilist,
                        onSelect: (AccountProvider provider) => unawaited(
                          store.setProfileProvider(
                            provider.isAniList ? 'anilist' : 'mal',
                          ),
                        ),
                        configReady:
                            configService.config.anilistClientId.isNotEmpty &&
                            configService.config.malClientId.isNotEmpty,
                        onConnect: (AccountProvider provider) =>
                            unawaited(_connect(context, provider)),
                        onSignOut: (AccountProvider provider) => unawaited(
                          _logoutAccount(
                            context,
                            provider.isAniList ? 'AniList' : 'MyAnimeList',
                          ),
                        ),
                        onOpenProfile: (AccountProvider provider) => unawaited(
                          _openInBrowser(
                            provider.profileUrl(
                              (provider.isAniList
                                      ? store.anilistUsername
                                      : store.malUsername) ??
                                  '',
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  // 0.2.4: animetsu's three numbers, then History and
                  // Watchlist — the real ones, with their own posters.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 22, 20, 0),
                    child: Row(
                      children: <Widget>[
                        _Stat(
                          value: '$watchedMinutes+',
                          label: 'Minutes\nWatched',
                        ),
                        _Stat(
                          value: '$watchedEpisodes',
                          label: 'Episode\nWatched',
                        ),
                        _Stat(value: '$watchedTitles', label: 'Total\nAnime'),
                      ],
                    ),
                  ),
                  _PosterStrip(
                    title: 'History',
                    items: historyItems,
                    emptyText: "Nothing's here yet",
                    onViewAll: () => AppChrome.instance.selectTab(0),
                  ),
                  _PosterStrip(
                    title: 'Watchlist',
                    items: watchlistItems,
                    emptyText: "Nothing's here yet",
                    onViewAll: () => AppChrome.instance.selectTab(2),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 30, 20, 0),
                    child: Text(
                      'Settings',
                      style: TextStyle(
                        color: primaryText,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                  // 0.2.6: animetsu's settings page leads with a row of
                  // pills (My Account / Anime / Playback / …) and shows
                  // only that tab's rows. The same six-shape strip is
                  // here, mapped onto AniBee's own sections: Account,
                  // Playback, Servers, Downloads and App.
                  _SettingsGroups(
                    labels: const <String>[
                      'Account',
                      'Playback',
                      'Servers',
                      'Downloads',
                      'App',
                    ],
                    // One entry per section below, in the same order.
                    groupOf: const <int>[0, 1, 1, 2, 3, 4, 4],
                    sections: <Widget>[
                  SettingsSection(
                    title: 'ACCOUNT',
                    children: <Widget>[
                      SettingsTile(
                        title: 'Airing episode alerts',
                        subtitle: store.anilistConnected
                            ? 'Notify 15 minutes before a followed anime airs'
                            : 'Connect AniList to enable',
                        leading: _icon(Reicon.outline.bell, context),
                        trailing: Switch(
                          value: store.airingNotifications,
                          onChanged: store.anilistConnected
                              ? (bool value) async {
                                  await store.setAiringNotifications(value);
                                  if (!value) {
                                    await services.airingNotifications
                                        .cancelAll();
                                  }
                                }
                              : null,
                        ),
                      ),
                    ],
                  ),
                  SettingsSection(
                    title: 'WATCHING',
                    children: <Widget>[
                      SettingsTile(
                        title: 'Player settings',
                        subtitle: 'Subtitles, gestures, speed, decoding',
                        leading: _icon(Reicon.outline.play, context),
                        showChevron: true,
                        onTap: () => Navigator.of(context).push(
                          SmoothPageRoute<void>(
                            builder: (BuildContext context) =>
                                PlayerSettingsScreen(store: store),
                          ),
                        ),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Skip intro',
                        subtitle:
                            'Automatically skip intros and outros when '
                            'possible',
                        leading: _icon(Reicon.outline.fastForward, context),
                        trailing: Switch(
                          value: store.skipIntro,
                          onChanged: store.setSkipIntro,
                        ),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Autoplay next episode',
                        subtitle:
                            'Play the next episode automatically when the '
                            'current one finishes',
                        leading: _icon(Reicon.outline.arrowRight, context),
                        trailing: Switch(
                          value: store.autoplayNext,
                          onChanged: store.setAutoplayNext,
                        ),
                      ),
                    ],
                  ),
                  SettingsSection(
                    title: 'APPEARANCE',
                    children: <Widget>[
                      SettingsTile(
                        title: 'Theme',
                        subtitle: 'Dark, light, or follow the device',
                        leading: _icon(Reicon.outline.moon, context),
                        trailing: Text(
                          switch (store.themeMode) {
                            ThemeMode.dark => 'Dark',
                            ThemeMode.light => 'Light',
                            ThemeMode.system => 'System',
                          },
                          style: TextStyle(
                            color: secondaryText,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        showChevron: true,
                        onTap: () => _pickTheme(context),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Accent colour',
                        subtitle: kAccentOptions[store.accentIndex].name,
                        leading: _icon(Reicon.outline.palette, context),
                        trailing: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: kAccentOptions[store.accentIndex].color,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.4),
                            ),
                          ),
                        ),
                        showChevron: true,
                        onTap: () => _pickAccent(context),
                      ),
                      const SettingsDivider(),
                      _chooser(
                        context,
                        title: 'Text size',
                        subtitle: 'Everything in the app scales with this',
                        choices: pillRow(<Widget>[
                          for (final ({String id, String name, double scale})
                              option
                              in kTextScaleOptions)
                            _NavStylePill(
                              label: option.name,
                              selected:
                                  (store.uiTextScale - option.scale).abs() <
                                  0.01,
                              onTap: () => store.setUiTextScale(option.scale),
                            ),
                        ]),
                      ),
                      const SettingsDivider(),
                      _chooser(
                        context,
                        title: 'Background',
                        subtitle: 'The base colour behind every page',
                        choices: pillRow(<Widget>[
                          for (final BackgroundOption option
                              in kBackgroundOptions)
                            _NavStylePill(
                              label: option.name,
                              selected: store.bgStyle == option.id,
                              onTap: () => store.setBgStyle(option.id),
                            ),
                        ]),
                      ),
                      const SettingsDivider(),
                      _chooser(
                        context,
                        title: 'Navigation style',
                        subtitle: 'The bar at the bottom of the app',
                        choices: pillRow(<Widget>[
                          _NavStylePill(
                            label: 'Flat',
                            selected: store.navStyle == 'flat',
                            onTap: () => store.setNavStyle('flat'),
                          ),
                          _NavStylePill(
                            label: 'Liquid Glass',
                            selected: store.navStyle == 'glass',
                            onTap: () => store.setNavStyle('glass'),
                          ),
                          _NavStylePill(
                            label: 'Blurry',
                            selected: store.navStyle == 'blurry',
                            onTap: () => store.setNavStyle('blurry'),
                          ),
                          _NavStylePill(
                            label: 'Clear',
                            selected: store.navStyle == 'clear',
                            onTap: () => store.setNavStyle('clear'),
                          ),
                        ]),
                      ),
                      const SettingsDivider(),
                      _chooser(
                        context,
                        title: 'Navigation colour',
                        subtitle: 'Shade of the bar',
                        choices: tintSwatches(),
                      ),
                    ],
                  ),
                  SettingsSection(
                    title: 'SOURCES',
                    children: <Widget>[
                      SettingsTile(
                        title: 'Preferred server',
                        subtitle: 'The source an episode starts on',
                        leading: _icon(Reicon.outline.server, context),
                        trailing: Text(
                          store.preferredServer,
                          style: TextStyle(
                            color: secondaryText,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        showChevron: true,
                        onTap: () => _pickServer(context),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Fallback providers',
                        subtitle: 'Try the next source when one fails',
                        leading: _icon(Reicon.outline.refresh, context),
                        trailing: Switch(
                          value: store.fallbackProviders,
                          onChanged: store.setFallbackProviders,
                        ),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Sources',
                        subtitle: 'Which providers to use, and in what order',
                        leading: _icon(Reicon.outline.globe, context),
                        showChevron: true,
                        onTap: () => Navigator.of(context).push(
                          SmoothPageRoute<void>(
                            builder: (BuildContext context) =>
                                SourcesScreen(store: store),
                          ),
                        ),
                      ),
                      const SettingsDivider(),
                      _DebridTile(
                        name: 'TorBox',
                        icon: Reicon.outline.key,
                        apiKey: store.torboxApiKey,
                        verified: store.torboxVerified,
                        account: store.torboxAccount,
                        onTap: () => _editDebridKey(
                          context,
                          name: 'TorBox',
                          currentKey: store.torboxApiKey,
                          onSave: (String? key) async {
                            await store.setTorboxApiKey(key);
                            if (!context.mounted) return;
                            await _verifyDebrid(context, 'TorBox', key);
                          },
                        ),
                      ),
                      const SettingsDivider(),
                      _DebridTile(
                        name: 'Real-Debrid',
                        icon: Reicon.outline.key,
                        apiKey: store.realDebridApiKey,
                        verified: store.realDebridVerified,
                        account: store.realDebridAccount,
                        onTap: () => _editDebridKey(
                          context,
                          name: 'Real-Debrid',
                          currentKey: store.realDebridApiKey,
                          onSave: (String? key) async {
                            await store.setRealDebridApiKey(key);
                            if (!context.mounted) return;
                            await _verifyDebrid(context, 'Real-Debrid', key);
                          },
                        ),
                      ),
                    ],
                  ),
                  SettingsSection(
                    title: 'DOWNLOADS',
                    children: <Widget>[
                      SettingsTile(
                        title: 'Downloads',
                        subtitle: 'Everything saved on this device',
                        leading: _icon(Reicon.outline.download, context),
                        showChevron: true,
                        onTap: () => Navigator.of(context).push(
                          SmoothPageRoute<void>(
                            builder: (BuildContext context) => DownloadsScreen(
                              store: store,
                              services: services,
                              onPlayDownload: onPlayDownload,
                            ),
                          ),
                        ),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Download quality',
                        subtitle: 'The resolution saved to this device',
                        leading: _icon(Reicon.outline.film, context),
                        trailing: Text(
                          store.downloadQuality,
                          style: TextStyle(
                            color: secondaryText,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        showChevron: true,
                        onTap: () => _pickQuality(context),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Wi-Fi only',
                        subtitle: 'Never download over mobile data',
                        leading: _icon(Reicon.outline.wifi, context),
                        trailing: Switch(
                          value: store.wifiOnly,
                          onChanged: store.setWifiOnly,
                        ),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Auto-delete watched downloads',
                        subtitle:
                            'Remove an episode file after you finish watching '
                            'it',
                        leading: _icon(Reicon.outline.trash, context),
                        trailing: Switch(
                          value: store.autoDeleteDownloads,
                          onChanged: store.setAutoDeleteDownloads,
                        ),
                      ),
                    ],
                  ),
                  SettingsSection(
                    title: 'PRIVACY',
                    children: <Widget>[
                      SettingsTile(
                        title: 'App Lock',
                        subtitle: 'Ask for a PIN or Face ID on launch',
                        leading: _icon(Reicon.outline.lock, context),
                        trailing: Switch(
                          value: store.appLockEnabled,
                          onChanged: (bool value) =>
                              _toggleAppLock(context, value),
                        ),
                      ),
                      if (store.appLockEnabled) ...<Widget>[
                        const SettingsDivider(),
                        SettingsTile(
                          title: 'Face ID',
                          subtitle: 'Unlock with Face ID instead of the passcode',
                          leading: _icon(Reicon.outline.shieldCheck, context),
                          trailing: Switch(
                            value: store.faceIdEnabled,
                            onChanged: store.setFaceIdEnabled,
                          ),
                        ),
                        const SettingsDivider(),
                        SettingsTile(
                          title: 'Change passcode',
                          subtitle: 'Set a new code for this device',
                          leading: _icon(Reicon.outline.fingerprint, context),
                          showChevron: true,
                          onTap: () => _changePasscode(context),
                        ),
                      ],
                    ],
                  ),
                  SettingsSection(
                    title: 'BACKUP',
                    children: <Widget>[
                      SettingsTile(
                        title: 'Export backup',
                        subtitle: 'Save your lists and settings to a file',
                        leading: _icon(Reicon.outline.upload, context),
                        showChevron: true,
                        onTap: () => _exportBackup(context),
                      ),
                      const SettingsDivider(),
                      SettingsTile(
                        title: 'Import backup',
                        leading: _icon(Reicon.outline.download, context),
                        subtitle: 'Restore lists and settings from a file',
                        showChevron: true,
                        onTap: () => _importBackup(context),
                      ),
                    ],
                  ),
                    ],
                  ),
                  // 0.2.12 footer: Developer Toji + tappable GitHub
                  // link + the REAL build version (package_info_plus
                  // reads it from the bundle — never a hardcoded
                  // string that drifts between releases).
                  const SettingsFooter(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: Center(
                      child: ListenableBuilder(
                        listenable: configService,
                        builder: (BuildContext context, Widget? _) {
                          return Text(
                            'Provider config v${configService.version} '
                            '• ${configService.source.name}',
                            style: TextStyle(
                              color: secondaryText,
                              fontSize: 11,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 0.2.8: every message in the app is a top notification now —
  /// no bottom SnackBar anywhere (see lib/widgets/top_notification.dart).
  void _notify(
    BuildContext context,
    String message, {
    bool success = false,
    String? detail,
  }) {
    TopNotification.show(context, message, success: success, detail: detail);
  }

  /// Shorten a diagnostic URL for the notification's detail line.
  String _shortUrl(String url) {
    return url.length <= 90 ? url : '${url.substring(0, 90)}…';
  }

  // ---------------------------------------------------------- accounts

  /// 0.2.45: tapping a provider logo opens its sign-in sheet first, so
  /// the account (and the way to create one) is explained before the
  /// browser opens.
  Future<void> _connect(BuildContext context, AccountProvider provider) async {
    await showProviderLoginSheet(
      context,
      provider,
      onLogin: () => provider.isAniList
          ? _loginAnilist(context)
          : _loginMal(context),
    );
  }

  /// Opens a link outside the app (the provider's site).
  Future<void> _openInBrowser(String url) async {
    if (url.isEmpty) return;
    try {
      await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // No browser / bad URL: nothing to recover from here.
    }
  }

  /// AniList login (0.2.3): one tap opens the bottom-sheet webview
  /// with AniList's own authorize page — no client ID dialog anywhere.
  /// The client ID comes from the remote provider config (set by the
  /// app developer); until it is configured, the button shows a
  /// "setup in progress" state instead of asking the user for it.
  /// Implicit grant — the token comes back in the redirect fragment.
  ///
  /// 0.2.8 (Zeus-mirror): the redirect is `http://localhost`.
  /// 0.2.9: the token parser is host-agnostic, so the client's
  /// registered Redirect URL no longer has to match anything — the
  /// user's client 57814 has "anibee:// anilist-auth" (with a space)
  /// and that URL now parses fine. The webview intercepts the
  /// redirect three ways; if every automatic path fails, the sheet's
  /// paste fallback returns the token the user copied off the PIN
  /// page. Every failure shows the last URL the webview reached, so
  /// the next phone test proves where the flow died instead of
  /// another blind "no token returned".
  Future<void> _loginAnilist(BuildContext context) async {
    // 0.2.4: pick up client IDs the moment they land in the remote
    // config — no rebuild, no restart. A failed refresh keeps the
    // last-good config, so login still works with what we have.
    try {
      await configService.refresh();
    } catch (_) {}
    if (!context.mounted) return;
    final String clientId = configService.config.anilistClientId;
    if (clientId.isEmpty) {
      _notify(
        context,
        'AniList login is being set up — please try again soon.',
      );
      return;
    }
    if (!context.mounted) return;
    final OAuthLoginResult result = await showOAuthLogin(
      context: context,
      title: 'Log in to AniList',
      authUrl: OAuthService.anilistAuthUrl(clientId),
      redirectScheme: 'anibee',
      domain: 'anilist.co',
      subtitle: 'Sign in to AniList to sync what you watch.',
      pasteLabel: 'Token paste karo',
    );
    final Uri? redirect = result.redirect;
    if (redirect == null) {
      if (!context.mounted) return;
      // Closed before any redirect: only report when the flow got
      // past the authorize page — a plain Close stays silent, but a
      // mid-flow death shows its last page.
      final String? lastUrl = result.lastUrl;
      final String authUrl = OAuthService.anilistAuthUrl(clientId);
      if (lastUrl != null && lastUrl != authUrl) {
        _notify(
          context,
          'AniList login poora nahi hua.',
          detail: 'Last page: ${_shortUrl(lastUrl)}',
        );
      }
      return;
    }
    final String? token = OAuthService.parseAnilistRedirect(redirect);
    if (token == null) {
      if (!context.mounted) return;
      final String detail = 'Last page: ${_shortUrl(redirect.toString())}';
      // The provider may have redirected with an error instead of a
      // token (fragment: #error=unsupported_grant_type&...): show the
      // readable reason, not the generic "no token" line.
      final String? error = Uri.splitQueryString(redirect.fragment)['error'];
      if (error != null && error.isNotEmpty) {
        _notify(
          context,
          OAuthService.readableOAuthError(provider: 'AniList', error: error),
          detail: detail,
        );
      } else if (OAuthService.isAnilistPinUrl(redirect)) {
        // 0.2.6: Authorize was tapped and AniList reached the PIN
        // page but no token arrived — name the step so the user
        // knows it got that far instead of a generic failure.
        _notify(
          context,
          'AniList login complete hua lekin token nahi mila — dobara try karo.',
          detail: detail,
        );
      } else {
        _notify(
          context,
          'AniList login failed — no token returned.',
          detail: detail,
        );
      }
      return;
    }
    try {
      final ({int id, String name}) viewer = await services.anilist.viewer(
        token,
      );
      await store.setAnilistSession(token, viewer.name);
      // 0.2.45: the profile card needs the picture + banner, not just
      // the name — fetched right here so Settings is complete on the
      // way back from the browser.
      final ({String name, String? avatar, String? banner})? profile =
          await services.anilist.viewerProfile(token);
      if (profile != null) {
        await store.setAnilistProfile(
          avatar: profile.avatar,
          banner: profile.banner,
        );
      }
      // 0.2.11: pull the AniList list right after login — AniList
      // wins on this first sync, so Collection fills with the
      // user's real list immediately.
      int synced = 0;
      try {
        synced = await services.pullAnilistList(
          store: store,
          force: true,
          firstSync: true,
        );
      } catch (_) {
        synced = 0;
      }
      if (!context.mounted) return;
      _notify(
        context,
        'Connected to AniList as ${viewer.name}.'
        '${synced > 0 ? ' $synced titles synced.' : ''}',
        success: true,
      );
    } catch (e) {
      if (!context.mounted) return;
      // 0.2.9: the raw exception goes to the log only — the user
      // sees one short line, never a technical dump.
      debugPrint('AniList login failed: $e');
      _notify(context, 'AniList login failed — dobara try karo.');
    }
  }

  /// MAL login (0.2.3): one tap opens the bottom-sheet webview with
  /// MAL's own authorize page. Client ID from the remote provider
  /// config; "setup in progress" until it is configured. Authorization
  /// Code + PKCE plain.
  ///
  /// 0.2.8: same Zeus-mirror as AniList — redirect
  /// `http://localhost`, intercepted three ways, same last-URL
  /// diagnostic, same paste fallback (the code, copied from the
  /// sheet's last-URL line). 0.2.9: the code parser is host-agnostic
  /// like AniList's, so the registered Redirect URL shape no longer
  /// matters. The MAL client ID is still empty in the remote config,
  /// so this cannot be phone-verified until the user sends a real one.
  Future<void> _loginMal(BuildContext context) async {
    // 0.2.4: same remote-config refresh as AniList (see above).
    try {
      await configService.refresh();
    } catch (_) {}
    if (!context.mounted) return;
    final String clientId = configService.config.malClientId;
    if (clientId.isEmpty) {
      _notify(
        context,
        'MyAnimeList login is being set up — please try again soon.',
      );
      return;
    }
    if (!context.mounted) return;
    final String verifier = OAuthService.generateVerifier();
    final String state = OAuthService.generateVerifier().substring(0, 16);
    final OAuthLoginResult result = await showOAuthLogin(
      context: context,
      title: 'Log in to MyAnimeList',
      authUrl: OAuthService.malAuthUrl(
        clientId: clientId,
        verifier: verifier,
        state: state,
      ),
      redirectScheme: 'anibee',
      domain: 'myanimelist.net',
      subtitle: 'Sign in to MyAnimeList to sync what you watch.',
      pasteLabel: 'Code paste karo',
      malState: state,
    );
    final Uri? redirect = result.redirect;
    if (redirect == null) {
      if (!context.mounted) return;
      final String? lastUrl = result.lastUrl;
      final String authUrl = OAuthService.malAuthUrl(
        clientId: clientId,
        verifier: verifier,
        state: state,
      );
      if (lastUrl != null && lastUrl != authUrl) {
        _notify(
          context,
          'MyAnimeList login poora nahi hua.',
          detail: 'Last page: ${_shortUrl(lastUrl)}',
        );
      }
      return;
    }
    final String? code = OAuthService.parseMalRedirect(redirect, state);
    if (code == null) {
      if (!context.mounted) return;
      final String detail = 'Last page: ${_shortUrl(redirect.toString())}';
      final String? error = redirect.queryParameters['error'];
      if (error != null && error.isNotEmpty) {
        _notify(
          context,
          OAuthService.readableOAuthError(
            provider: 'MyAnimeList',
            error: error,
          ),
          detail: detail,
        );
      } else {
        _notify(
          context,
          'MyAnimeList login failed — no code returned.',
          detail: detail,
        );
      }
      return;
    }
    try {
      final MalTokens tokens = await services.oauth.exchangeMalCode(
        clientId: clientId,
        code: code,
        verifier: verifier,
      );
      if (!tokens.isValid) {
        if (!context.mounted) return;
        _notify(context, 'MyAnimeList login failed — bad token response.');
        return;
      }
      final String name = await services.oauth.malMe(tokens.accessToken);
      await store.setMalSession(
        accessToken: tokens.accessToken,
        refreshToken: tokens.refreshToken,
        expiry: DateTime.now().add(Duration(seconds: tokens.expiresInSeconds)),
        username: name,
      );
      // 0.2.45: MAL's picture for the same profile card.
      final ({String name, String? avatar})? profile =
          await services.oauth.malProfile(tokens.accessToken);
      if (profile != null) {
        await store.setMalProfile(avatar: profile.avatar);
      }
      if (!context.mounted) return;
      _notify(context, 'Connected to MyAnimeList as $name.', success: true);
    } catch (e) {
      if (!context.mounted) return;
      // 0.2.9: the raw exception goes to the log only — the user
      // sees one short line, never a technical dump.
      debugPrint('MyAnimeList login failed: $e');
      _notify(context, 'MyAnimeList login failed — dobara try karo.');
    }
  }

  Future<void> _logoutAccount(BuildContext context, String name) async {
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text('Log out of $name?'),
        content: const Text('Your local lists stay on this device.'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    if (name == 'AniList') {
      await store.setAnilistSession(null, null);
    } else {
      await store.setMalSession();
    }
    if (!context.mounted) return;
    _notify(context, 'Logged out of $name.');
  }

  // ------------------------------------------------------------ debrid

  /// Verify a saved Debrid key with a real API call and store the
  /// verified state — "Connected" means the key actually works.
  Future<void> _verifyDebrid(
    BuildContext context,
    String name,
    String? key,
  ) async {
    if (key == null || key.isEmpty) return;
    _notify(context, 'Verifying $name…');
    final String? account = name == 'TorBox'
        ? await services.debrid.verifyTorbox(key)
        : await services.debrid.verifyRealDebrid(key);
    if (!context.mounted) return;
    if (account != null) {
      if (name == 'TorBox') {
        await store.setTorboxVerified(true, account);
      } else {
        await store.setRealDebridVerified(true, account);
      }
      if (!context.mounted) return;
      _notify(context, '$name connected as $account.', success: true);
    } else {
      if (name == 'TorBox') {
        await store.setTorboxVerified(false, null);
      } else {
        await store.setRealDebridVerified(false, null);
      }
      if (!context.mounted) return;
      _notify(
        context,
        '$name key did not verify — check the key and try again.',
      );
    }
  }

  Future<void> _pickTheme(BuildContext context) async {
    final ThemeMode? picked = await showPremiumPicker<ThemeMode>(
      context: context,
      title: 'Theme',
      selected: store.themeMode,
      options: const <PremiumPickerOption<ThemeMode>>[
        PremiumPickerOption(
          value: ThemeMode.dark,
          label: 'Dark',
          icon: Icons.dark_mode_rounded,
        ),
        PremiumPickerOption(
          value: ThemeMode.light,
          label: 'Light',
          icon: Icons.light_mode_rounded,
        ),
        PremiumPickerOption(
          value: ThemeMode.system,
          label: 'System',
          icon: Icons.devices_rounded,
        ),
      ],
    );
    if (picked != null) await store.setThemeMode(picked);
  }

  /// 0.2.42: the accent row used to draw every swatch inline, which
  /// stops working past a handful of colours. It opens the same picker
  /// as the other appearance rows now.
  Future<void> _pickAccent(BuildContext context) async {
    final int? picked = await showPremiumPicker<int>(
      context: context,
      title: 'Accent color',
      subtitle: 'Used for buttons, highlights and the player.',
      selected: store.accentIndex,
      options: <PremiumPickerOption<int>>[
        for (int i = 0; i < kAccentOptions.length; i++)
          PremiumPickerOption<int>(
            value: i,
            label: kAccentOptions[i].name,
            icon: Icons.circle,
          ),
      ],
    );
    if (picked != null) await store.setAccentIndex(picked);
  }

  Future<void> _pickServer(BuildContext context) async {
    final String? picked = await showPremiumPicker<String>(
      context: context,
      title: 'Preferred server',
      subtitle: 'The first server tried for every episode.',
      selected: store.preferredServer,
      options: <PremiumPickerOption<String>>[
        for (final s in store.sources.where((s) => s.enabled))
          PremiumPickerOption<String>(
            value: s.name,
            label: s.name,
            icon: Icons.bolt_rounded,
          ),
      ],
    );
    if (picked != null) await store.setPreferredServer(picked);
  }

  Future<void> _pickQuality(BuildContext context) async {
    final String? picked = await showPremiumPicker<String>(
      context: context,
      title: 'Download quality',
      selected: store.downloadQuality,
      options: const <PremiumPickerOption<String>>[
        PremiumPickerOption(value: '480p', label: '480p'),
        PremiumPickerOption(value: '720p', label: '720p'),
        PremiumPickerOption(value: '1080p', label: '1080p'),
      ],
    );
    if (picked != null) await store.setDownloadQuality(picked);
  }

  /// Backup export (0.2.11): write the versioned JSON to a temp
  /// file and open the iOS share sheet so the user can save it in
  /// Files / send it anywhere. No tokens, keys or PIN in the file.
  Future<void> _exportBackup(BuildContext context) async {
    try {
      final File file = await BackupService.exportToFile(store);
      if (!context.mounted) return;
      await SharePlus.instance.share(
        ShareParams(
          files: <XFile>[XFile(file.path)],
          subject: 'AniBee backup',
          text: 'AniBee backup — watch history + settings.',
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      _notify(context, 'Backup export nahi hua — dobara try karo.');
    }
  }

  /// Backup import (0.2.11): pick the .json from Files, validate
  /// the version, restore lists + positions + settings.
  Future<void> _importBackup(BuildContext context) async {
    final PlatformFile? picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: <String>['json'],
    );
    final String? path = picked?.path;
    if (path == null) return;
    final Map<String, dynamic>? data =
        BackupService.parseBackupText(await File(path).readAsString());
    if (data == null) {
      if (!context.mounted) return;
      _notify(context, 'Ye backup file padhi nahi gayi.');
      return;
    }
    final ({bool ok, String message, int lists}) result =
        await BackupService.importBackup(store, data);
    if (!context.mounted) return;
    _notify(
      context,
      result.message,
      success: result.ok,
      detail: result.ok ? '${result.lists} list entries restored.' : null,
    );
  }

  Future<void> _editDebridKey(
    BuildContext context, {
    required String name,
    required String? currentKey,
    required Future<void> Function(String?) onSave,
  }) async {
    final TextEditingController controller = TextEditingController(
      text: currentKey ?? '',
    );
    final String? result = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text('$name API key'),
        content: TextField(
          controller: controller,
          obscureText: true,
          decoration: const InputDecoration(hintText: 'Paste your API key'),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(''),
            child: const Text('Clear'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result != null) {
      await onSave(result.isEmpty ? null : result.trim());
    }
  }

  Future<void> _toggleAppLock(BuildContext context, bool enable) async {
    if (!enable) {
      await store.setAppLockEnabled(false);
      return;
    }
    if (store.hasPin) {
      await store.setAppLockEnabled(true);
      return;
    }
    final bool? set = await Navigator.of(context).push<bool>(
      SmoothPageRoute<bool>(
        builder: (BuildContext context) =>
            LockScreen(mode: LockMode.setup, store: store),
      ),
    );
    if (set == true) {
      await store.setAppLockEnabled(true);
    }
  }

  Future<void> _changePasscode(BuildContext context) async {
    await Navigator.of(context).push(
      SmoothPageRoute<void>(
        builder: (BuildContext context) =>
            LockScreen(mode: LockMode.setup, store: store),
      ),
    );
  }
}

/// Small pill for the Navigation Style choice (Liquid Glass / Blurry).
class _NavStylePill extends StatelessWidget {
  const _NavStylePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    // animetsu's choice pill: the active one is white with black text,
    // the others sit quiet on dark grey. No accent colour is used here
    // so the page stays black, white and grey.
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? (isDark ? Colors.white : Colors.black)
              : (isDark ? const Color(0xFF1C1C1F) : const Color(0xFFEDEDF0)),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected
                ? (isDark ? Colors.black : Colors.white)
                : (isDark
                      ? AppTheme.textSecondaryDark
                      : AppTheme.textSecondaryLight),
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// The "log in" card at the top of Settings (0.2.40): one obvious
/// place with both providers, whether or not either is connected.
class _DebridTile extends StatelessWidget {
  const _DebridTile({
    required this.name,
    required this.icon,
    required this.apiKey,
    required this.verified,
    required this.account,
    required this.onTap,
  });

  final String name;
  final String icon;
  final String? apiKey;

  /// True only when the key passed a real API verify call.
  final bool verified;
  final String? account;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final bool hasKey = apiKey != null && apiKey!.isNotEmpty;
    return SettingsTile(
      title: name,
      leading: ReiconIcon(
        icon,
        size: 18,
        color: isDark ? Colors.white : Theme.of(context).colorScheme.primary,
      ),
      subtitle: verified
          ? 'Connected${account != null ? ' as $account' : ''}'
          : hasKey
          ? 'Key saved • not verified — tap to retry'
          : 'Not connected • Tap to add API key',
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: verified
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: verified
              ? null
              : Border.all(color: Colors.white.withValues(alpha: 0.18)),
        ),
        child: Text(
          verified ? 'Connected' : 'Add key',
          style: TextStyle(
            color: verified
                ? (isDark ? Colors.white : Colors.black)
                : (isDark
                      ? AppTheme.textSecondaryDark
                      : AppTheme.textSecondaryLight),
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      onTap: onTap,
    );
  }
}

/// Settings footer (0.2.12): Developer Toji, a tappable GitHub link,
/// and the real build version. The version comes from the bundle
/// via package_info_plus — `version` is the pubspec version
/// (0.2.12) and `buildNumber` the build (16) — never a hardcoded
/// string. [versionLabel] is a test seam: when given, it is shown
/// as-is instead of loading PackageInfo (no platform channel in
/// widget tests).
class SettingsFooter extends StatefulWidget {
  const SettingsFooter({super.key, this.versionLabel});

  final String? versionLabel;

  @override
  State<SettingsFooter> createState() => _SettingsFooterState();
}

class _SettingsFooterState extends State<SettingsFooter> {
  String _versionLabel = '';

  @override
  void initState() {
    super.initState();
    if (widget.versionLabel != null) {
      _versionLabel = widget.versionLabel!;
      return;
    }
    PackageInfo.fromPlatform().then((PackageInfo info) {
      if (mounted) {
        setState(() {
          _versionLabel = '${info.version}+${info.buildNumber}';
        });
      }
    }).catchError((Object _) {
      // No version available (e.g. platform channel missing) —
      // the footer still shows developer + GitHub without it.
    });
  }

  Future<void> _openGitHub() async {
    try {
      await launchUrl(
        Uri.parse('https://github.com/sezkc16'),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // Best-effort: a failed launch must never crash Settings.
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondary = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 32, 16, 0),
      child: Column(
        children: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ReiconIcon(
                Reicon.outline.infoCircle,
                size: 14,
                color: secondary,
              ),
              const SizedBox(width: 6),
              Text(
                _versionLabel.isEmpty
                    ? 'AniBee • Personal build'
                    : 'AniBee $_versionLabel • Personal build',
                style: TextStyle(color: secondary, fontSize: 11),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Developer Toji',
            style: TextStyle(
              color: secondary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          InkWell(
            onTap: _openGitHub,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                'github.com/sezkc16',
                style: TextStyle(
                  color: secondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One of animetsu's three numbers: the value at full white, the label
/// small and grey under it.
class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Expanded(
      child: Column(
        children: <Widget>[
          Text(
            value,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: isDark
                  ? AppTheme.textPrimaryDark
                  : AppTheme.textPrimaryLight,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: isDark
                  ? AppTheme.textSecondaryDark
                  : AppTheme.textSecondaryLight,
              fontSize: 11.5,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}

/// One poster in a strip: the real cover, the title under it, and an
/// optional note ("EP 3").
class _StripItem {
  const _StripItem({required this.title, this.note, this.posterUrl});

  final String title;
  final String? note;
  final String? posterUrl;
}

/// animetsu's History / Watchlist block: the title with a quiet
/// "View all" pill on the right, then the posters, or the centred grey
/// line when there is nothing yet.
class _PosterStrip extends StatelessWidget {
  const _PosterStrip({
    required this.title,
    required this.items,
    required this.emptyText,
    required this.onViewAll,
  });

  final String title;
  final List<_StripItem> items;
  final String emptyText;
  final VoidCallback onViewAll;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primaryText = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color secondaryText = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 30, 16, 0),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: primaryText,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Material(
                color: isDark
                    ? const Color(0xFF1C1C1F)
                    : const Color(0xFFEDEDF0),
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: onViewAll,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Text(
                      'View all',
                      style: TextStyle(
                        color: secondaryText,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 44, 20, 26),
            child: Center(
              child: Text(
                emptyText,
                style: TextStyle(color: secondaryText, fontSize: 13.5),
              ),
            ),
          )
        else
          SizedBox(
            height: 196,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (BuildContext context, int index) =>
                  _StripPoster(item: items[index]),
            ),
          ),
      ],
    );
  }
}

class _StripPoster extends StatelessWidget {
  const _StripPoster({required this.item});

  final _StripItem item;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondaryText = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    final String? url = item.posterUrl;
    final Widget fallback = ColoredBox(
      color: isDark ? const Color(0xFF1C1C1F) : const Color(0xFFE6E6EA),
      child: Center(
        child: Icon(
          Icons.movie_creation_outlined,
          size: 22,
          color: secondaryText.withValues(alpha: 0.6),
        ),
      ),
    );
    return SizedBox(
      width: 112,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 112,
              height: 156,
              child: url == null || url.isEmpty
                  ? fallback
                  : FastImage(
                      url,
                      fit: BoxFit.cover,
                      cacheWidth: 300,
                      errorWidget: fallback,
                    ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            item.note == null ? item.title : '${item.note} · ${item.title}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: secondaryText,
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// The Settings pill strip (0.2.6): animetsu's settings page opens with a
/// row of tabs — My Account / Anime / Playback / Import List / Devices —
/// and only the chosen tab's rows are on the page. This maps AniBee's
/// sections onto the same shape without touching any handler: every
/// section stays built, the strip only decides which ones are drawn.
class _SettingsGroups extends StatefulWidget {
  const _SettingsGroups({
    required this.labels,
    required this.groupOf,
    required this.sections,
  });

  /// Pill labels, left to right.
  final List<String> labels;

  /// Which pill each entry of [sections] belongs to (same length).
  final List<int> groupOf;

  /// One entry per settings section / block, in page order.
  final List<Widget> sections;

  @override
  State<_SettingsGroups> createState() => _SettingsGroupsState();
}

class _SettingsGroupsState extends State<_SettingsGroups> {
  int _selected = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                for (int i = 0; i < widget.labels.length; i++)
                  Padding(
                    padding: EdgeInsets.only(
                      right: i == widget.labels.length - 1 ? 0 : 8,
                    ),
                    child: _SettingsPill(
                      label: widget.labels[i],
                      selected: i == _selected,
                      onTap: () => setState(() => _selected = i),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        for (int i = 0; i < widget.sections.length; i++)
          if (widget.groupOf[i] == _selected) widget.sections[i],
      ],
    );
  }
}

/// animetsu pill: the selected tab is white with black text, the rest are
/// flat #1C1C1F with grey text. Same shape as the My List tabs.
class _SettingsPill extends StatelessWidget {
  const _SettingsPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? Colors.white
              : (isDark ? const Color(0xFF1C1C1F) : const Color(0xFFEDEDF2)),
          borderRadius: BorderRadius.circular(999),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            color: selected
                ? Colors.black
                : (isDark
                      ? AppTheme.textSecondaryDark
                      : AppTheme.textSecondaryLight),
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
