import 'package:flutter/material.dart';

import '../theme.dart';

/// Settings list building blocks — animetsu's shape (0.2.4).
///
/// animetsu's settings are a plain black page: a small grey section
/// label, then rows written straight on the background with a hairline
/// between them. No cards, no borders, no shadows. The row leads with a
/// quiet icon, keeps the label at full white, puts the current value and
/// one chevron on the right, so the whole page scans as one list.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 6),
          child: Text(
            title,
            style: TextStyle(
              color: isDark
                  ? const Color(0xFF8E8E96)
                  : AppTheme.textSecondaryLight,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.4,
            ),
          ),
        ),
        Column(children: children),
      ],
    );
  }
}

class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.showChevron = false,
  });

  final String title;
  final String? subtitle;

  /// Leading icon, drawn plain at 20px — animetsu never puts an icon in
  /// a coloured tile. Null = no icon.
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color titleColor = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color subColor = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 13, 20, 13),
        child: Row(
          children: <Widget>[
            if (leading != null) ...<Widget>[
              IconTheme(
                data: IconThemeData(color: titleColor, size: 20),
                child: leading!,
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: TextStyle(
                      color: titleColor,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.1,
                    ),
                  ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: subColor,
                        fontSize: 12.5,
                        height: 1.3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing case final Widget value) ...<Widget>[
              const SizedBox(width: 10),
              value,
            ],
            if (showChevron) ...<Widget>[
              const SizedBox(width: 2),
              Icon(
                Icons.chevron_right_rounded,
                color: subColor.withValues(alpha: 0.75),
                size: 20,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class SettingsDivider extends StatelessWidget {
  const SettingsDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Divider(
      height: 1,
      thickness: 1,
      indent: 20,
      endIndent: 20,
      color: (isDark ? Colors.white : Colors.black).withValues(alpha: 0.07),
    );
  }
}
