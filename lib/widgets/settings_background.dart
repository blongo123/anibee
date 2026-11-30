import 'package:flutter/material.dart';

import '../theme.dart';

/// Settings background (0.2.8, simplified 0.2.61).
///
/// It used to be a heavily blurred collage of twenty-one anime posters
/// behind the cards. The user asked for Settings to read cleaner, so
/// the collage is gone: the page now sits on the app's own background
/// with one very soft accent glow in the corner. Quiet, instant (no
/// network images to load), and the cards are the only thing that
/// catches the eye.
class SettingsBackground extends StatelessWidget {
  const SettingsBackground({super.key});

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color accent = Theme.of(context).colorScheme.primary;
    final Color base = isDark ? AppTheme.bgDark : AppTheme.bgLight;
    return SizedBox.expand(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: base,
          gradient: RadialGradient(
            center: const Alignment(0.95, -0.85),
            radius: 1.5,
            colors: <Color>[
              accent.withValues(alpha: isDark ? 0.16 : 0.10),
              base.withValues(alpha: 0),
            ],
          ),
        ),
      ),
    );
  }
}
