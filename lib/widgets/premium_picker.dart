import 'package:flutter/material.dart';

import '../theme.dart';

/// One option in a premium selection picker.
class PremiumPickerOption<T> {
  const PremiumPickerOption({
    required this.value,
    required this.label,
    this.subtitle,
    this.icon,
    this.destructive = false,
  });

  final T value;
  final String label;
  final String? subtitle;
  final IconData? icon;

  /// Destructive action (e.g. "Remove from list"): red label, no
  /// checkmark. Not a selection — it is an action that closes the
  /// sheet with this value.
  final bool destructive;
}

/// Premium selection picker (0.2.8): the app-wide replacement for the
/// dull flat SimpleDialog pickers — a bottom sheet in the server-sheet
/// style, with an unmistakable selected state (accent checkmark +
/// accent-tinted row, bold label) and the Settings accent used
/// dynamically, never hardcoded. Returns the picked value, or null
/// when the sheet is dismissed.
Future<T?> showPremiumPicker<T>({
  required BuildContext context,
  required String title,
  required List<PremiumPickerOption<T>> options,
  required T? selected,
  String? subtitle,
}) {
  final bool isDark = Theme.of(context).brightness == Brightness.dark;
  // 0.2.5: white on dark, black on light — animetsu has no blue accent.
  final Color accent = isDark ? Colors.white : Colors.black;
  final Color primaryText = isDark
      ? AppTheme.textPrimaryDark
      : AppTheme.textPrimaryLight;
  final Color secondaryText = isDark
      ? AppTheme.textSecondaryDark
      : AppTheme.textSecondaryLight;
  final Color sheetBg = isDark ? const Color(0xFF1C1C1F) : AppTheme.cardLight;
  return showModalBottomSheet<T>(
    context: context,
    // 0.2.10: scroll-controlled + capped — the old plain Column had
    // NO scroll view and the default sheet cap cut it off, so with
    // 12 ranges (One Piece, 1180 eps) everything below 701-800 was
    // unreachable. The options now scroll inside a 70% cap; the
    // title + drag handle stay fixed at the top.
    isScrollControlled: true,
    backgroundColor: sheetBg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (BuildContext context) {
      final double maxHeight = MediaQuery.of(context).size.height * 0.7;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const SizedBox(height: 8),
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF3A3A48),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                child: Text(
                  title,
                  style: TextStyle(
                    color: primaryText,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    subtitle,
                    style: TextStyle(color: secondaryText, fontSize: 13),
                  ),
                ),
              const SizedBox(height: 4),
              // Scrollable options: shrink-wrapped so a picker with
              // few options renders exactly as before (no empty
              // space); Flexible caps it at the sheet max so a long
              // list scrolls instead of overflowing.
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: <Widget>[
                    for (final PremiumPickerOption<T> option in options)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                        child: _PremiumPickerRow<T>(
                          option: option,
                          isSelected:
                              !option.destructive && option.value == selected,
                          accent: accent,
                          primaryText: primaryText,
                          secondaryText: secondaryText,
                        ),
                      ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _PremiumPickerRow<T> extends StatelessWidget {
  const _PremiumPickerRow({
    required this.option,
    required this.isSelected,
    required this.accent,
    required this.primaryText,
    required this.secondaryText,
  });

  final PremiumPickerOption<T> option;
  final bool isSelected;
  final Color accent;
  final Color primaryText;
  final Color secondaryText;

  @override
  Widget build(BuildContext context) {
    final Color labelColor = option.destructive
        ? Colors.redAccent
        : primaryText;
    return InkWell(
      onTap: () => Navigator.of(context).pop(option.value),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(
          color: isSelected
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.transparent),
        ),
        child: Row(
          children: <Widget>[
            if (option.icon != null) ...<Widget>[
              Icon(
                option.icon,
                size: 20,
                color: isSelected ? accent : secondaryText,
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    option.label,
                    style: TextStyle(
                      color: labelColor,
                      fontSize: 15,
                      fontWeight: isSelected
                          ? FontWeight.w800
                          : FontWeight.w600,
                    ),
                  ),
                  if (option.subtitle != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      option.subtitle!,
                      style: TextStyle(color: secondaryText, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
            if (isSelected) Icon(Icons.check_rounded, color: accent, size: 22),
          ],
        ),
      ),
    );
  }
}
