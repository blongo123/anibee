import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:liquid_glass_bottom_nav/liquid_glass_bottom_nav.dart';
import 'package:reicon_flutter/reicon_flutter.dart';

import '../services/haptics.dart';
import 'app_logo.dart';
import 'fast_image.dart';
import 'reicon_icon.dart';

/// The bottom navigation pill — the ONLY liquid-glass surface in the app.
/// Dark mode cards everywhere else are solid; this pill is translucent blur.
/// Positioned talks directly to the Stack (never wrap in Transform/Padding).
///
/// [navStyle] (Settings → Appearance): 'glass' = Liquid Glass — the REAL
/// `liquid_glass_bottom_nav` 0.0.14 package (same forked package Zeus
/// uses, vendored at packages/liquid_glass_bottom_nav); 'blurry' = the
/// frosted BackdropFilter look. (0.2.12: 'glass' only copied the
/// package's blur/surface VALUES into a hand-rolled pill, so the phone
/// saw plain transparency — the liquid-glass look comes from the
/// package's shader refraction, not from values. 0.2.13 uses the
/// package itself.)
class GlassNavBar extends StatelessWidget {
  const GlassNavBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
    required this.accent,
    required this.isDark,
    this.navStyle = 'glass',
    this.navTint = 'auto',
    this.avatarUrl,
  });

  final int currentIndex;
  final ValueChanged<int> onTap;
  final Color accent;
  final bool isDark;
  final String navStyle;

  /// Pill colour (0.2.48): 'auto' | 'dark' | 'light' | 'accent'.
  final String navTint;

  /// The signed-in AniList / MAL avatar (0.2.48). When present the last
  /// destination shows the user's picture instead of a gear, and it
  /// opens the profile page (the You / Settings tab) — exactly how
  /// animetsu does it.
  final String? avatarUrl;

  /// Frosted design values — the blur sigma 4 of the 0.2.9–0.2.11
  /// 'glass' look, kept as the 'blurry' option (the default). The
  /// old blurry (colour-matrix + blur 18 over 0x38) is retired.
  ///
  /// 0.2.15: the dark surface is FULLY OPAQUE (0xFF181C20 — same
  /// RGB as the old 0x0A181C20, alpha 1.0). The user reported the
  /// poster grid bleeding through the pill behind the nav icons
  /// ("navigation k andar k icon ka reflect naho") — the old 4%
  /// fill let scrolling content show through. Readability wins
  /// over the see-through effect: no content may show behind the
  /// icons in either style.
  static const double blurryBlurSigma = 4.0;
  static const Color blurrySurfaceDark = Color(0xFF181C20);

  /// Pill geometry, shared by both styles so switching nav styles
  /// never moves the pill: 63 pt tall (the package's fixed height),
  /// radius 32 (AniBee's stadium pill), 16 pt side margins from the
  /// app shell's Positioned.
  static const double pillRadius = 32.0;

  /// Height of the Liquid Glass pill — the package bar's fixed
  /// 63 pt. The glass branch is built on a SizedBox of exactly this
  /// height (0.2.14) so the nav can NEVER collapse to zero height.
  static const double glassPillHeight = 63.0;

  // Navigation icons are Reicon Outline (reicon.dev, MIT) — no generic
  // Material icons on the nav pill.
  // 0.2.14: animetsu's five destinations, in the site's order — Home,
  // Schedule, Browse, My List, You. Schedule moved here from the top
  // right of Home, and Collection is now My List. Downloads is not a
  // destination on the site; it lives in Settings → Downloads.
  static final List<_NavItem> _items = <_NavItem>[
    _NavItem(Reicon.outline.home, 'Home'),
    _NavItem(Reicon.outline.calendar, 'Schedule'),
    // 0.2.13: the site's third destination is Browse, not Search —
    // search itself is the pop-up on Home and on a title page.
    _NavItem(Reicon.outline.grid, 'Browse'),
    _NavItem(Reicon.outline.chart, 'My List'),
    _NavItem(Reicon.outline.settings, 'You'),
  ];

  /// A destination was tapped: one selection tick (0.2.63), then the
  /// tab actually switches.
  void _select(int index) {
    Haptics.select();
    onTap(index);
  }

  /// Height of the flat (animetsu) bar, above the home-indicator area.
  static const double flatBarHeight = 58.0;

  @override
  Widget build(BuildContext context) {
    if (navStyle == 'flat') return _buildFlat(context);
    if (navStyle == 'glass') return _buildLiquidGlass(context);
    return _buildBlurry(clear: navStyle == 'clear');
  }

  /// The animetsu bar (0.2.68): a flat surface across the full width, a
  /// hairline along its top edge, five icon + label destinations and no
  /// rounding, blur or floating margin. Active destination is white
  /// (dark mode) with a heavier label; the rest are grey. The bar pads
  /// itself for the home indicator and sits flush with the bottom edge.
  Widget _buildFlat(BuildContext context) {
    final Color surface = isDark ? const Color(0xFF000000) : Colors.white;
    final Color hairline = isDark
        ? Colors.white.withValues(alpha: 0.09)
        : Colors.black.withValues(alpha: 0.09);
    return Container(
      decoration: BoxDecoration(
        color: surface,
        border: Border(top: BorderSide(color: hairline, width: 0.7)),
      ),
      padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
      child: SizedBox(
        height: flatBarHeight,
        child: Row(
          children: <Widget>[
            for (int i = 0; i < _items.length; i++)
              Expanded(
                child: _FlatNavButton(
                  item: _items[i],
                  selected: i == currentIndex,
                  isDark: isDark,
                  avatarUrl: i == 4 ? avatarUrl : null,
                  onTap: () => _select(i),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The pill's colour for the frosted / clear styles (0.2.48), so the
  /// bar can be theme-default, dark, light or the user's accent.
  Color get _surface {
    switch (navTint) {
      case 'dark':
        return const Color(0xFF12161A);
      case 'light':
        return const Color(0xFFF2F4F8);
      case 'accent':
        return accent;
      default:
        return isDark ? blurrySurfaceDark : Colors.white;
    }
  }

  /// Liquid Glass (0.2.13, fixed 0.2.14): the real package bar — the
  /// same `LiquidGlassNavBar` Zeus renders. Its dark-mode pill is the
  /// clear one (4% fill); its light-mode pill is milky (76% white
  /// fill), so on light themes the bar is handed a dark brightness
  /// (Zeus's `clearNavGlassFor`) to get the same clear glass, and
  /// the icons use the dark set. A thin white 0.18 rim is overlaid
  /// on the pill's exact outline (Zeus's `_NavPillRim`). The shell
  /// already insets the pill 16 pt on each side, so the package's
  /// own `insets` is 0.
  ///
  /// 0.2.14 REGRESSION FIX (user 2026-11-24 01:00: "navigation hi
  /// gayeb?"): the package bar's build returns a `Positioned`
  /// (left/right/bottom, no top/height) — it is designed as a DIRECT
  /// child of the screen Stack, as in Zeus. 0.2.13 wrapped it in an
  /// intermediate `Stack` whose children were BOTH positioned (the
  /// bar + the rim's `Positioned.fill`), so that Stack sized to 0x0
  /// and its default `Clip.hardEdge` clipped the whole nav away on
  /// the phone. Fixed three ways, all in this method:
  /// (1) the branch is a `SizedBox` of exactly `glassPillHeight` and
  /// its first child is the frosted pill as a NON-positioned base
  /// layer, so the Stack takes its height from it — the nav can never
  /// collapse to zero height again;
  /// (2) the package bar is handed a MediaQuery with bottom padding
  /// zeroed, so its internal `Positioned(bottom: padding.bottom)` is
  /// bottom: 0 and the pill fills this box exactly, bottom-aligned
  /// with the blurry pill (the shell's bottom: 20 already handles
  /// the home indicator);
  /// (3) the base layer has no BackdropFilter — the glass shader does
  /// the refraction over it, and if the shader ever paints nothing on
  /// a device the plain pill + border still show. `clipBehavior:
  /// Clip.none` is belt and braces so the nav can never be clipped
  /// away again.
  ///
  /// 0.2.16: the base layer is BACKGROUND-ONLY (surface + border +
  /// sheen, no buttons — see `_buildPill`'s `includeButtons`). It
  /// used to render the same five `_NavButton`s the package bar
  /// renders, so every icon + label appeared TWICE, slightly offset
  /// — the "reflection" the user saw on 0.2.15 (the base copy showed
  /// through the package bar's translucent fill). The package bar is
  /// now the ONLY item renderer in the 'glass' style.
  Widget _buildLiquidGlass(BuildContext context) {
    final LiquidGlassNavBar bar = LiquidGlassNavBar(
      items: <LiquidGlassNavItem>[
        for (int i = 0; i < _items.length; i++)
          LiquidGlassNavItem(
            id: _items[i].label,
            label: _items[i].label,
            // No explicit colour — ReiconIcon falls back to the
            // package's IconTheme, so the package drives the
            // active (accent) / inactive colours.
            iconWidget: i == 4 && avatarUrl != null
                ? _AvatarDot(url: avatarUrl!)
                : ReiconIcon(_items[i].icon, size: 24),
          ),
      ],
      selectedIndex: currentIndex,
      onTap: _select,
      activeColor: accent,
      inactiveColor: isDark
          ? const Color(0xFFC7C7D1)
          : const Color(0xFF6E6E80),
      iconSize: 24,
      labelStyle: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        // 0.2.59: the phone renders a yellow line under these labels
        // even though nothing draws one (same artefact 0.2.10 fixed
        // for the splash and the toast) — harden the style here.
        decoration: TextDecoration.none,
        decorationColor: Colors.transparent,
        // Clear glass over a poster: a soft light halo keeps the
        // label readable without tinting the pill (Zeus).
        shadows: <Shadow>[
          Shadow(color: Color(0xCCFFFFFF), blurRadius: 4),
        ],
      ),
      insets: 0,
      borderRadius: pillRadius,
    );
    final Widget glass = isDark
        ? bar
        : Theme(
            data: Theme.of(context).copyWith(brightness: Brightness.dark),
            child: bar,
          );
    // Zero the bottom padding for the package bar only (see the
    // 0.2.14 note above) — the shell's bottom: 20 is the only offset.
    final MediaQueryData mediaQuery = MediaQuery.of(context);
    final Widget glassInBox = MediaQuery(
      data: mediaQuery.copyWith(
        padding: mediaQuery.padding.copyWith(bottom: 0.0),
      ),
      child: glass,
    );
    return SizedBox(
      height: glassPillHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          // BASE LAYER (0.2.16): background ONLY — surface + border +
          // sheen, NO buttons. The pill without blur, non-positioned
          // so the Stack takes its 63 pt height from it. It must
          // never render the nav items: the package bar below is the
          // only item renderer, and a second copy of the icons +
          // labels (slightly offset) is the "reflection" the user
          // saw on 0.2.15.
          _buildPill(
            height: glassPillHeight,
            blurred: false,
            includeButtons: false,
            opacity: navTint == 'auto'
                ? (isDark ? 0.10 : 0.28)
                : 0.45,
          ),
          glassInBox,
          // Thin neutral rim on the pill's exact outline, above the
          // glass so it reads on every theme. IgnorePointer so taps
          // still land on the bar.
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(pillRadius),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.18),
                    width: 1,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Frosted (the default): plain blur sigma 4 over the opaque
  /// surface (0xFF181C20 dark / solid white light). The blur is
  /// kept for the frosted edge treatment; the surface itself is
  /// opaque (0.2.15) so no scrolling content shows behind the icons.
  Widget _buildBlurry({bool clear = false}) {
    return _buildPill(height: 64, blurred: true, clearSurface: clear);
  }

  /// The pill's painted content (surface + border + sheen), shared
  /// by both styles so switching nav styles never moves the pill.
  /// [blurred] wraps it in the BackdropFilter for the frosted look;
  /// the glass base layer (0.2.14) skips the blur so the package
  /// shader refracts a clean pill — a blurred base would fog the
  /// liquid-glass look. [includeButtons] adds the five icon buttons
  /// (the 'blurry' style, which has no package bar, needs them);
  /// the glass base layer passes false (0.2.16) — the package bar
  /// renders the items, and a second copy in the base layer is the
  /// ghost "reflection" the user saw on 0.2.15.
  ///
  /// 0.2.15: the surface is FULLY OPAQUE in both styles (dark
  /// 0xFF181C20 / solid white light). The glass base layer is the
  /// same pill, so the package bar's own translucent fill can no
  /// longer let the poster grid bleed through behind the icons —
  /// the opaque base sits behind it and blocks everything.
  Widget _buildPill({
    required double height,
    required bool blurred,
    bool includeButtons = true,
    bool clearSurface = false,
    double? opacity,
  }) {
    final ImageFilter filter = ImageFilter.blur(
      sigmaX: blurryBlurSigma,
      sigmaY: blurryBlurSigma,
    );
    // 0.2.48: tinted surfaces; 'clear' keeps the same hue but lets the
    // backdrop through (the blur behind it is what makes it readable).
    final Color base = _surface;
    final Color bgColor = opacity != null
        ? base.withValues(alpha: opacity)
        : clearSurface
        ? base.withValues(alpha: isDark ? 0.30 : 0.42)
        : base;
    final Color borderColor = Colors.white.withValues(
      alpha: isDark ? 0.28 : 0.45,
    );
    final double sheenAlpha = isDark ? 0.08 : 0.20;
    final Widget pill = Container(
      height: height,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(pillRadius),
        border: Border.all(color: borderColor),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Colors.white.withValues(alpha: sheenAlpha),
            Colors.white.withValues(alpha: 0.0),
          ],
        ),
      ),
      child: includeButtons
          ? Row(
              children: <Widget>[
                for (int i = 0; i < _items.length; i++)
                  Expanded(
                    child: _NavButton(
                      item: _items[i],
                      selected: i == currentIndex,
                      accent: accent,
                      isDark: isDark,
                      // The last destination is the profile itself.
                      avatarUrl: i == 4 ? avatarUrl : null,
                      onTap: () => _select(i),
                    ),
                  ),
              ],
            )
          : null,
    );
    if (!blurred) return pill;
    return ClipRRect(
      borderRadius: BorderRadius.circular(pillRadius),
      child: BackdropFilter(
        filter: filter,
        child: pill,
      ),
    );
  }
}

/// The tablet / wide-screen navigation (0.2.34): the same five
/// destinations as the bottom pill, as a vertical rail down the left
/// edge — the shape an iPad expects, instead of a phone pill stretched
/// across 1000 pt. Active destination = accent-tinted rounded tile.
class SideNavRail extends StatelessWidget {
  const SideNavRail({
    super.key,
    required this.currentIndex,
    required this.onTap,
    required this.accent,
    required this.isDark,
  });

  final int currentIndex;
  final ValueChanged<int> onTap;
  final Color accent;
  final bool isDark;

  /// Width of the rail; the tab area takes everything else.
  static const double width = 96;

  @override
  Widget build(BuildContext context) {
    final Color surface = isDark ? const Color(0xFF12121A) : Colors.white;
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: surface,
        border: Border(
          right: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : Colors.black.withValues(alpha: 0.07),
          ),
        ),
      ),
      child: SafeArea(
        right: false,
        child: Column(
          children: <Widget>[
            const SizedBox(height: 22),
            AppLogo(size: 36, borderRadius: 10),
            const SizedBox(height: 20),
            for (int i = 0; i < GlassNavBar._items.length; i++)
              _RailButton(
                item: GlassNavBar._items[i],
                selected: i == currentIndex,
                accent: accent,
                isDark: isDark,
                onTap: () {
                  // 0.2.63: a tab change ticks, like the pill on iOS.
                  Haptics.select();
                  onTap(i);
                },
              ),
            const Spacer(),
          ],
        ),
      ),
    );
  }
}

/// One destination in the side rail: icon over a small label, on an
/// accent-tinted tile when it is the current tab.
class _RailButton extends StatelessWidget {
  const _RailButton({
    required this.item,
    required this.selected,
    required this.accent,
    required this.isDark,
    required this.onTap,
  });

  final _NavItem item;
  final bool selected;
  final Color accent;
  final bool isDark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color color = selected
        ? accent
        : (isDark ? const Color(0xFFC7C7D1) : const Color(0xFF6E6E80));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: isDark ? 0.18 : 0.12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ReiconIcon(item.icon, size: 22, color: color),
              const SizedBox(height: 4),
              Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 10,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  decoration: TextDecoration.none,
                  decorationColor: Colors.transparent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  const _NavItem(this.icon, this.label);

  /// Reicon outline path data (see Reicon.outline.*).
  final String icon;
  final String label;
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.item,
    required this.selected,
    required this.accent,
    required this.isDark,
    required this.onTap,
    this.avatarUrl,
  });

  final _NavItem item;
  final bool selected;
  final Color accent;
  final bool isDark;
  final VoidCallback onTap;

  /// Profile picture for the last destination (0.2.48).
  final String? avatarUrl;

  @override
  Widget build(BuildContext context) {
    // Unselected icons are light grey (dark mode) so every icon is
    // clearly visible on the pill; selected = accent colour.
    final Color color = selected
        ? accent
        : (isDark ? const Color(0xFFC7C7D1) : const Color(0xFF6E6E80));
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          if (avatarUrl != null)
            _AvatarDot(url: avatarUrl!, color: color, selected: selected)
          else
            ReiconIcon(item.icon, size: 24, color: color),
          const SizedBox(height: 2),
          Text(
            item.label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              // 0.2.59: no underline under the nav labels.
              decoration: TextDecoration.none,
              decorationColor: Colors.transparent,
            ),
          ),
        ],
      ),
    );
  }
}

/// One destination in the flat (animetsu) bar: icon over a small label,
/// centred, white when it is the current destination and grey when not.
class _FlatNavButton extends StatelessWidget {
  const _FlatNavButton({
    required this.item,
    required this.selected,
    required this.isDark,
    required this.onTap,
    this.avatarUrl,
  });

  final _NavItem item;
  final bool selected;
  final bool isDark;
  final VoidCallback onTap;
  final String? avatarUrl;

  @override
  Widget build(BuildContext context) {
    final Color active = isDark ? Colors.white : const Color(0xFF111118);
    final Color color = selected ? active : const Color(0xFF8A8A94);
    return InkWell(
      onTap: onTap,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          if (avatarUrl != null)
            _AvatarDot(url: avatarUrl!, color: color, selected: selected)
          else
            ReiconIcon(item.icon, size: 23, color: color),
          const SizedBox(height: 4),
          Text(
            item.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              height: 1.0,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              // 0.2.59: no underline under the nav labels.
              decoration: TextDecoration.none,
              decorationColor: Colors.transparent,
            ),
          ),
        ],
      ),
    );
  }
}

/// A small round profile picture for the nav bar (0.2.48). Falls back to
/// the plain person glyph while the image loads or if the URL is dead,
/// so the tab is never blank.
class _AvatarDot extends StatelessWidget {
  const _AvatarDot({
    required this.url,
    this.color,
    this.selected = false,
  });

  final String url;
  final Color? color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final Color ring = color ?? Colors.white;
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? ring : ring.withValues(alpha: 0.55),
          width: selected ? 2 : 1,
        ),
      ),
      child: ClipOval(
        // 0.2.62: the avatar is on disk after the first load, so the bar
        // never waits on the network to draw the profile tab.
        child: FastImage(
          url,
          fit: BoxFit.cover,
          cacheWidth: 78,
          placeholder: Icon(Icons.person_rounded, size: 16, color: ring),
          errorWidget: Icon(Icons.person_rounded, size: 16, color: ring),
        ),
      ),
    );
  }
}
