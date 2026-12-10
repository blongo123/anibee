import 'package:flutter/material.dart';

/// aniBee design tokens.
/// Dark mode: SOLID dark cards (no glassy/frosted panels).
/// Liquid glass lives ONLY on the bottom navigation pill.
class AppTheme {
  // Dark surfaces.
  //
  // 0.2.42: the page background is a user choice ("Background" in
  // Settings → Style), so this is a mutable token set by
  // [applyBackground] from the stored style. Everything else still
  // reads it at build time, so the whole app follows.
  static Color bgDark = const Color(0xFF0A0A13);
  static const Color cardDark = Color(0xFF17171F);
  static const Color cardDark2 = Color(0xFF1E1E2A);
  static const Color dividerDark = Color(0x1FFFFFFF);
  static const Color textPrimaryDark = Colors.white;
  static const Color textSecondaryDark = Color(0xFF8E8EA3);

  // Light surfaces.
  static const Color bgLight = Color(0xFFF4F4F8);
  static const Color cardLight = Colors.white;
  static const Color dividerLight = Color(0x1A000000);
  static const Color textPrimaryLight = Color(0xFF111118);
  static const Color textSecondaryLight = Color(0xFF6E6E80);

  static const Color success = Color(0xFF34C759);

  // 0.2.67 — shape + lift tokens. Cards drifted between 12, 14, 16 and
  // 20 pt radii; these three are the only card shapes the app draws, so
  // every surface tightens together instead of one screen at a time.
  // (Animetsu reference: its cards are visibly rounder than AniBee's
  // old 12 pt tiles, and the extra radius is most of the difference a
  // person actually notices.)
  static const double radiusCard = 20;
  static const double radiusTile = 16;
  static const double radiusChip = 12;

  /// The soft lift under a card. In dark mode a near-black card on a
  /// near-black page reads as a hole without it, so it stays a hint of
  /// depth; in light mode it is a real shadow. Cheap: a static
  /// decoration, painted once per card, never animated.
  static List<BoxShadow> cardShadow(bool isDark) => <BoxShadow>[
    BoxShadow(
      color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.07),
      blurRadius: isDark ? 18 : 14,
      offset: const Offset(0, 6),
    ),
  ];

  static ThemeData dark(Color accent) {
    return ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: bgDark,
      colorScheme: ColorScheme.dark(
        primary: accent,
        secondary: accent,
        surface: cardDark,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: bgDark,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: true,
      ),
      cardColor: cardDark,
      dividerColor: dividerDark,
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.all(Colors.white),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? success
              : const Color(0xFF3A3A48),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        inactiveTrackColor: const Color(0xFF3A3A48),
        thumbColor: Colors.white,
      ),
      // 0.2.10: explicit `decoration: none` on every theme text
      // style. No Dart code in the app draws an underline, yet the
      // phone renders a yellow line under text (splash wordmark,
      // then the top banner) — so the style is hardened at the
      // inheritance root: any Text that falls back to the theme can
      // never pick up an underline from DefaultTextStyle.
      textTheme: const TextTheme(
        titleLarge: TextStyle(
          color: textPrimaryDark,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.2,
          height: 1.2,
          decoration: TextDecoration.none,
        ),
        bodyMedium: TextStyle(
          color: textPrimaryDark,
          decoration: TextDecoration.none,
        ),
        bodySmall: TextStyle(
          color: textSecondaryDark,
          decoration: TextDecoration.none,
        ),
      ),
    );
  }

  static ThemeData light(Color accent) {
    return ThemeData(
      brightness: Brightness.light,
      scaffoldBackgroundColor: bgLight,
      colorScheme: ColorScheme.light(
        primary: accent,
        secondary: accent,
        surface: cardLight,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: bgLight,
        foregroundColor: textPrimaryLight,
        elevation: 0,
        centerTitle: true,
      ),
      cardColor: cardLight,
      dividerColor: dividerLight,
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.all(Colors.white),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? success
              : const Color(0xFFD5D5DE),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        inactiveTrackColor: const Color(0xFFD5D5DE),
        thumbColor: Colors.white,
      ),
      // 0.2.10: same hardening as the dark theme (see above).
      textTheme: const TextTheme(
        titleLarge: TextStyle(
          color: textPrimaryLight,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.2,
          height: 1.2,
          decoration: TextDecoration.none,
        ),
        bodyMedium: TextStyle(
          color: textPrimaryLight,
          decoration: TextDecoration.none,
        ),
        bodySmall: TextStyle(
          color: textSecondaryLight,
          decoration: TextDecoration.none,
        ),
      ),
    );
  }
}

/// Accent color choices (Zeus-style theme cards + color picker).
class AccentOption {
  const AccentOption(this.name, this.color);

  final String name;
  final Color color;
}

const List<AccentOption> kAccentOptions = <AccentOption>[
  AccentOption('Violet', Color(0xFF7C5CFF)),
  AccentOption('Blue', Color(0xFF2F7CF6)),
  AccentOption('Pink', Color(0xFFEC5A9E)),
  AccentOption('Green', Color(0xFF34C759)),
  AccentOption('Orange', Color(0xFFF59E0B)),
  // 0.2.42: more room to make it yours.
  AccentOption('Cyan', Color(0xFF22D3EE)),
  AccentOption('Red', Color(0xFFEF4444)),
  AccentOption('Gold', Color(0xFFEAB308)),
  AccentOption('Mint', Color(0xFF2DD4BF)),
  AccentOption('Lilac', Color(0xFFB48CFF)),
  // White is an accent choice too (player accent follows the picker,
  // and white-on-dark is a valid player look).
  AccentOption('White', Colors.white),
];

/// Page background choices (Settings → Style → Background). The dark
/// theme paints its scaffold, bars and route background with the picked
/// colour; light mode ignores it.
class BackgroundOption {
  const BackgroundOption(this.id, this.name, this.color);

  final String id;
  final String name;
  final Color color;
}

const List<BackgroundOption> kBackgroundOptions = <BackgroundOption>[
  BackgroundOption('onyx', 'Onyx', Color(0xFF0A0A13)),
  BackgroundOption('black', 'True black', Color(0xFF000000)),
  BackgroundOption('midnight', 'Midnight', Color(0xFF0B1224)),
];

/// Apply a stored background id. Safe to call on every build — it only
/// swaps one colour.
void applyBackgroundStyle(String id) {
  AppTheme.bgDark = kBackgroundOptions
      .firstWhere(
        (BackgroundOption o) => o.id == id,
        orElse: () => kBackgroundOptions.first,
      )
      .color;
}

/// UI text sizes offered in Settings → Style → Text size.
const List<({String id, String name, double scale})> kTextScaleOptions =
    <({String id, String name, double scale})>[
      (id: 'small', name: 'Small', scale: 0.9),
      (id: 'default', name: 'Default', scale: 1.0),
      (id: 'large', name: 'Large', scale: 1.12),
    ];

/// Subtitle color choices for the player settings preview.
const List<Color> kSubtitleColors = <Color>[
  Colors.white,
  Color(0xFFFFD60A),
  Color(0xFF2F7CF6),
  Color(0xFF34C759),
  Color(0xFFEC5A9E),
];

const List<String> kSubtitleColorNames = <String>[
  'White',
  'Yellow',
  'Blue',
  'Green',
  'Pink',
];
