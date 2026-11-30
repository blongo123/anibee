import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/oauth_service.dart';
import '../theme.dart';

/// 0.2.45 — the account surface of Settings, rebuilt around the two
/// providers instead of two anonymous buttons.
///
/// Signing out shows the providers as clear, tappable cards; signing in
/// shows the real profile — banner, picture and name — with the
/// provider named once, the way animetsu's own profile header does it.
/// Every sign-in starts with a small sheet that says what the account
/// is for and links to the provider's own registration page for people
/// who do not have one yet.
enum AccountProvider { anilist, mal }

extension AccountProviderInfo on AccountProvider {
  bool get isAniList => this == AccountProvider.anilist;

  /// Full name for headings and buttons.
  String get name => isAniList ? 'AniList' : 'MyAnimeList';

  /// The short mark drawn in the logo tile.
  String get mark => isAniList ? 'A' : 'MAL';

  Color get color =>
      isAniList ? const Color(0xFF2F7CF6) : const Color(0xFF2E51A2);

  /// The provider's own registration page — opened in the browser so the
  /// account is created on their site, never inside the app.
  String get signupUrl =>
      isAniList ? OAuthService.anilistSignupUrl : OAuthService.malSignupUrl;

  /// What signing in actually buys you, in one line.
  String get blurb => isAniList
      ? 'Sync your watch history, scores and lists with AniList.'
      : 'Sync your watch history and scores with MyAnimeList.';

  /// Public profile page, opened from the signed-in card.
  String profileUrl(String userName) => isAniList
      ? 'https://anilist.co/user/$userName'
      : 'https://myanimelist.net/profile/$userName';
}

/// One provider's account state, as the card needs it.
class AccountProfile {
  const AccountProfile({
    required this.connected,
    this.name,
    this.avatarUrl,
    this.bannerUrl,
  });

  final bool connected;
  final String? name;
  final String? avatarUrl;
  final String? bannerUrl;
}

/// The provider's logo: a rounded tile with its mark, drawn rather than
/// bundled so it stays crisp at every size and needs no asset.
class ProviderMark extends StatelessWidget {
  const ProviderMark({super.key, required this.provider, this.size = 40});

  final AccountProvider provider;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            provider.color,
            Color.lerp(provider.color, Colors.black, 0.28)!,
          ],
        ),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      alignment: Alignment.center,
      child: Text(
        provider.mark,
        style: TextStyle(
          color: Colors.white,
          fontSize: provider.isAniList ? size * 0.52 : size * 0.3,
          fontWeight: FontWeight.w900,
          letterSpacing: provider.isAniList ? 0 : -0.4,
          height: 1,
        ),
      ),
    );
  }
}

/// The account block at the top of Settings.
///
/// 0.2.61: it carries the AniList ⇄ MyAnimeList switch. One tap on the
/// small segmented control in the corner swaps the banner, the picture,
/// the name and the buttons to the other account — no sign-out, no
/// menu. AniList has real banners; MAL has no banner field, so its own
/// profile picture is blurred behind the card instead of a flat colour.
class AccountCard extends StatelessWidget {
  const AccountCard({
    super.key,
    required this.anilist,
    required this.mal,
    required this.configReady,
    required this.onConnect,
    required this.onSignOut,
    this.onOpenProfile,
    this.selected = AccountProvider.anilist,
    this.onSelect,
  });

  final AccountProfile anilist;
  final AccountProfile mal;
  final bool configReady;
  final ValueChanged<AccountProvider> onConnect;
  final ValueChanged<AccountProvider> onSignOut;
  final ValueChanged<AccountProvider>? onOpenProfile;

  /// Which provider's profile is on show.
  final AccountProvider selected;

  /// Tapped one of the two tiny provider pills.
  final ValueChanged<AccountProvider>? onSelect;

  AccountProfile _profileFor(AccountProvider provider) =>
      provider.isAniList ? anilist : mal;

  /// The provider to show: the one the user picked when it is signed in,
  /// otherwise whichever one is signed in.
  AccountProvider? get _shown {
    if (selected.isAniList && anilist.connected) return AccountProvider.anilist;
    if (!selected.isAniList && mal.connected) return AccountProvider.mal;
    if (anilist.connected) return AccountProvider.anilist;
    if (mal.connected) return AccountProvider.mal;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final AccountProvider? shown = _shown;
    if (shown == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        child: _SignedOut(configReady: configReady, onConnect: onConnect),
      );
    }
    final AccountProvider other = shown.isAniList
        ? AccountProvider.mal
        : AccountProvider.anilist;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: _SignedIn(
        provider: shown,
        profile: _profileFor(shown),
        other: _profileFor(other),
        otherProvider: other,
        anilistConnected: anilist.connected,
        malConnected: mal.connected,
        isDark: isDark,
        onSelect: onSelect,
        onSignOut: () => onSignOut(shown),
        onOpenProfile: onOpenProfile == null ? null : () => onOpenProfile!(shown),
        onConnect: onConnect,
      ),
    );
  }
}

class _SignedIn extends StatelessWidget {
  const _SignedIn({
    required this.provider,
    required this.profile,
    required this.other,
    required this.otherProvider,
    required this.anilistConnected,
    required this.malConnected,
    required this.isDark,
    required this.onSignOut,
    required this.onConnect,
    this.onSelect,
    this.onOpenProfile,
  });

  final AccountProvider provider;
  final AccountProfile profile;
  final AccountProfile other;
  final AccountProvider otherProvider;
  final bool anilistConnected;
  final bool malConnected;
  final bool isDark;
  final VoidCallback onSignOut;
  final VoidCallback? onOpenProfile;
  final ValueChanged<AccountProvider> onConnect;
  final ValueChanged<AccountProvider>? onSelect;

  @override
  Widget build(BuildContext context) {
    final Color primaryText =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondaryText =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final Color card = isDark ? AppTheme.cardDark : AppTheme.cardLight;
    final String? avatarUrl = profile.avatarUrl;
    final String userName = profile.name ?? '${provider.name} user';

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          // The banner is the profile's own art, faded into the card so
          // the name below always stays readable.
          SizedBox(
            height: 96,
            width: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                _bannerArt(avatarUrl),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[card.withValues(alpha: 0.05), card],
                    ),
                  ),
                ),
                // 0.2.61: the one-tap switch, sitting on the artwork.
                if (onSelect != null)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: _ProviderSwitch(
                      selected: provider,
                      anilistConnected: anilistConnected,
                      malConnected: malConnected,
                      onSelect: onSelect!,
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Transform.translate(
                  offset: const Offset(0, -26),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      _Avatar(url: avatarUrl, isDark: isDark),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                userName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: primaryText,
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Row(
                                children: <Widget>[
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: provider.color.withValues(
                                        alpha: 0.16,
                                      ),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      provider.name,
                                      style: TextStyle(
                                        color: provider.color,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    profile.connected
                                        ? 'Synced'
                                        : 'Not linked',
                                    style: TextStyle(
                                      color: secondaryText,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Row(
                  children: <Widget>[
                    if (profile.connected && onOpenProfile != null)
                      _SmallButton(
                        label: 'View profile',
                        onTap: onOpenProfile!,
                      ),
                    if (profile.connected) ...<Widget>[
                      const SizedBox(width: 8),
                      _SmallButton(
                        label: 'Sign out',
                        onTap: onSignOut,
                        subtle: true,
                      ),
                    ] else
                      _SmallButton(
                        label: 'Connect ${provider.name}',
                        onTap: () => onConnect(provider),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Divider(
                  height: 1,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
                if (!other.connected)
                  _ConnectRow(
                    provider: otherProvider,
                    onTap: () => onConnect(otherProvider),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Row(
                      children: <Widget>[
                        ProviderMark(provider: otherProvider, size: 22),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${otherProvider.name} · ${other.name ?? 'connected'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: secondaryText,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// AniList sends a real banner. MyAnimeList has no banner field at
  /// all, so its own picture is blown up and blurred underneath the
  /// card — the switch then changes the artwork too, not just the name.
  Widget _bannerArt(String? avatar) {
    final String? banner = profile.bannerUrl;
    if (provider.isAniList && banner != null && banner.isNotEmpty) {
      return Image.network(
        banner,
        key: ValueKey<String>(banner),
        fit: BoxFit.cover,
        errorBuilder: (BuildContext context, Object _, StackTrace? _) =>
            _blurredAvatar(avatar),
      );
    }
    if (avatar != null && avatar.isNotEmpty) return _blurredAvatar(avatar);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            provider.color.withValues(alpha: 0.55),
            provider.color.withValues(alpha: 0.12),
            const Color(0xFF0B0B10).withValues(alpha: 0.4),
          ],
        ),
      ),
    );
  }

  Widget _blurredAvatar(String? avatar) {
    if (avatar == null || avatar.isEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              provider.color.withValues(alpha: 0.55),
              provider.color.withValues(alpha: 0.12),
              const Color(0xFF0B0B10).withValues(alpha: 0.4),
            ],
          ),
        ),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: Image.network(
            avatar,
            fit: BoxFit.cover,
            errorBuilder: (BuildContext context, Object _, StackTrace? _) =>
                const SizedBox.shrink(),
          ),
        ),
        ColoredBox(color: provider.color.withValues(alpha: 0.22)),
      ],
    );
  }
}

/// The AniList ⇄ MAL switch: two tiny pills, the active one filled with
/// its provider's colour. A provider that is not signed in still shows
/// (dimmed) so the card can offer to connect it.
class _ProviderSwitch extends StatelessWidget {
  const _ProviderSwitch({
    required this.selected,
    required this.anilistConnected,
    required this.malConnected,
    required this.onSelect,
  });

  final AccountProvider selected;
  final bool anilistConnected;
  final bool malConnected;
  final ValueChanged<AccountProvider> onSelect;

  @override
  Widget build(BuildContext context) {
    Widget segment(AccountProvider provider) {
      final bool active = provider == selected;
      final bool connected =
          provider.isAniList ? anilistConnected : malConnected;
      return GestureDetector(
        onTap: () => onSelect(provider),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: active
                ? provider.color.withValues(alpha: connected ? 0.95 : 0.4)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ProviderMark(provider: provider, size: 13),
              const SizedBox(width: 5),
              Text(
                provider.isAniList ? 'AniList' : 'MAL',
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.1,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          segment(AccountProvider.anilist),
          segment(AccountProvider.mal),
        ],
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.url, required this.isDark});

  final String? url;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final Widget fallback = Icon(
      Icons.person_rounded,
      color: Colors.white.withValues(alpha: 0.75),
      size: 30,
    );
    return Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDark ? const Color(0xFF1C1C22) : const Color(0xFFE6E6EA),
        border: Border.all(
          color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
          width: 3,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: url == null || url!.isEmpty
          ? fallback
          : Image.network(
              url!,
              fit: BoxFit.cover,
              errorBuilder:
                  (BuildContext context, Object _, StackTrace? _) => fallback,
            ),
    );
  }
}

class _SmallButton extends StatelessWidget {
  const _SmallButton({
    required this.label,
    required this.onTap,
    this.subtle = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool subtle;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primaryText =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondaryText =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Material(
      color: subtle
          ? Colors.transparent
          : (isDark ? Colors.white : Colors.black).withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          child: Text(
            label,
            style: TextStyle(
              color: subtle ? secondaryText : primaryText,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

class _ConnectRow extends StatelessWidget {
  const _ConnectRow({required this.provider, required this.onTap});

  final AccountProvider provider;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondaryText =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 2),
        child: Row(
          children: <Widget>[
            ProviderMark(provider: provider, size: 24),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Connect ${provider.name}',
                style: TextStyle(
                  color: isDark
                      ? AppTheme.textPrimaryDark
                      : AppTheme.textPrimaryLight,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Icon(Icons.add_rounded, size: 18, color: secondaryText),
          ],
        ),
      ),
    );
  }
}

class _SignedOut extends StatelessWidget {
  const _SignedOut({required this.configReady, required this.onConnect});

  final bool configReady;
  final ValueChanged<AccountProvider> onConnect;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primaryText =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondaryText =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final Color card = isDark ? AppTheme.cardDark : AppTheme.cardLight;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'Your profile, everywhere',
            style: TextStyle(
              color: primaryText,
              fontSize: 16,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Sign in to keep your lists, scores and watch history in sync.',
            style: TextStyle(
              color: secondaryText,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              for (final AccountProvider provider
                  in AccountProvider.values) ...<Widget>[
                Expanded(
                  child: _ProviderTile(
                    provider: provider,
                    onTap: () => onConnect(provider),
                  ),
                ),
                if (provider != AccountProvider.values.last)
                  const SizedBox(width: 10),
              ],
            ],
          ),
          if (!configReady)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                'Login setup is still arriving — tap a provider to retry.',
                style: TextStyle(color: secondaryText, fontSize: 11.5),
              ),
            ),
        ],
      ),
    );
  }
}

class _ProviderTile extends StatelessWidget {
  const _ProviderTile({required this.provider, required this.onTap});

  final AccountProvider provider;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondaryText =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Material(
      color: provider.color.withValues(alpha: isDark ? 0.14 : 0.10),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: provider.color.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: <Widget>[
              ProviderMark(provider: provider, size: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      provider.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isDark
                            ? AppTheme.textPrimaryDark
                            : AppTheme.textPrimaryLight,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Sign in',
                      style: TextStyle(
                        color: secondaryText,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The sign-in sheet: one provider, one clear action, and a way out for
/// people who do not have an account yet.
Future<void> showProviderLoginSheet(
  BuildContext context,
  AccountProvider provider, {
  required Future<void> Function() onLogin,
}) async {
  final bool? go = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (BuildContext sheetContext) => _ProviderSheet(provider: provider),
  );
  if (go == true) await onLogin();
}

class _ProviderSheet extends StatelessWidget {
  const _ProviderSheet({required this.provider});

  final AccountProvider provider;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primaryText =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondaryText =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.all(10),
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 20),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF141419) : Colors.white,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 38,
              height: 4,
              margin: const EdgeInsets.only(bottom: 20),
              decoration: BoxDecoration(
                color: secondaryText.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            ProviderMark(provider: provider, size: 54),
            const SizedBox(height: 16),
            Text(
              'Log in to ${provider.name}',
              style: TextStyle(
                color: primaryText,
                fontSize: 19,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              provider.blurb,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: secondaryText,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: provider.color,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(
                  'Log in with ${provider.name}',
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  'New to ${provider.name}?',
                  style: TextStyle(color: secondaryText, fontSize: 12.5),
                ),
                TextButton(
                  onPressed: () async {
                    final Uri url = Uri.parse(provider.signupUrl);
                    await launchUrl(
                      url,
                      mode: LaunchMode.externalApplication,
                    );
                  },
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    'Sign up',
                    style: TextStyle(
                      color: provider.color,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
