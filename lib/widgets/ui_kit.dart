import 'package:flutter/material.dart';

import '../theme.dart';
import 'fast_image.dart';

/// The 0.2.37 look — one place for the pieces the redesigned screens
/// share, so Detail, Home, Schedule and Browse stay consistent:
///
///  * [UiCard] — the rounded dark surface everything sits on.
///  * [SectionHeading] — title-case heading with an arrow on the right.
///  * [InfoChip] / [CountPill] — the small grey chips ("TV Show",
///    "24 Episodes", genres, studios).
///  * [PrimaryPill] / [CircleAction] — the white "Watch Now" pill and
///    the round icon buttons beside it.
///  * [TabStrip] / [PillTabStrip] — underlined tabs (top of a page)
///    and pill tabs (inside a page).
///  * [MetaStrip] / [SpecTable] — Average Score / Type / Duration, and
///    the label-value table under it.
///  * [MediaListRow] / [CharacterRow] / [StaffCard] / [TrailerTile] —
///    the list blocks.
///
/// Everything is width-driven: rows flex, nothing has a fixed column
/// count, and text ellipsizes instead of overflowing.

// 0.2.67: the app's two card shapes, sourced from the theme so a new
// surface cannot pick a third radius by accident.
const double kTileRadius = AppTheme.radiusTile;
const double kCardRadius = AppTheme.radiusCard;

/// Theme-aware pair of text colours (dark / light).
class UiColors {
  const UiColors(this.primary, this.secondary, this.card, this.isDark);

  factory UiColors.of(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return UiColors(
      isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight,
      isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight,
      isDark ? AppTheme.cardDark : AppTheme.cardLight,
      isDark,
    );
  }

  final Color primary;
  final Color secondary;
  final Color card;
  final bool isDark;

  // animetsu surfaces: one flat dark grey on black, one light grey.
  Color get chip => isDark ? const Color(0xFF1C1C1F) : const Color(0xFFF0F0F4);
  Color get skeleton =>
      isDark ? const Color(0xFF232326) : const Color(0xFFE6E6EE);
}

/// Network image with the app's placeholder behaviour: the skeleton
/// colour while it loads, the same colour if it fails — never a broken
/// icon or a blank hole.
class NetImage extends StatelessWidget {
  const NetImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.radius = 0,
    this.cacheWidth,
  });

  final String? url;
  final BoxFit fit;
  final double radius;

  /// 0.2.56: decode size for the image. A 1000–1900 px cover art decoded
  /// at full resolution for a 120 pt tile costs several megabytes each —
  /// a grid of them is where the slowdown and the low-memory crashes
  /// came from.
  ///
  /// 0.2.21: it now follows the BOX instead of a flat 700. A 54 pt cast
  /// photo, a 40 pt voice-actor face and a 96 pt thumbnail were all being
  /// decoded at 700 px — ten times the pixels needed, on dozens of
  /// pictures per page. That decode is most of the delay before a block
  /// fills in. Pass a value only to override the box.
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final Widget fallback = ColoredBox(color: c.skeleton);
    final Widget image = (url == null || url!.isEmpty)
        ? fallback
        // 0.2.62: disk-backed — a picture seen once is on the phone, so
        // it is there in the same frame next time instead of a skeleton.
        // 0.2.21: decoded at the size it is drawn at (see [cacheWidth]).
        : LayoutBuilder(
            builder: (BuildContext context, BoxConstraints box) {
              final double width =
                  box.maxWidth.isFinite && box.maxWidth > 0 ? box.maxWidth : 0;
              final int decode = cacheWidth ??
                  (width > 0
                      ? (width * MediaQuery.devicePixelRatioOf(context))
                          .clamp(120, 900)
                          .round()
                      : 700);
              return FastImage(
                url!,
                fit: fit,
                cacheWidth: decode,
                placeholder: fallback,
                errorWidget: fallback,
              );
            },
          );
    // 0.2.67: a picture never repaints the card around it — the shield
    // is what keeps a long list scrolling at the frame rate while the
    // images are still decoding.
    final Widget shielded = RepaintBoundary(child: image);
    if (radius <= 0) return shielded;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: shielded,
    );
  }
}

/// The rounded surface block every section sits in.
class UiCard extends StatelessWidget {
  const UiCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = kCardRadius,
    this.color,
    this.onTap,
  });

  final Widget child;
  final EdgeInsets padding;
  final double radius;
  final Color? color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final Widget body = Container(
      padding: padding,
      // 0.2.5: flat, like animetsu — no border, no shadow, no lift.
      decoration: BoxDecoration(
        color: color ?? c.card,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: child,
    );
    if (onTap == null) return body;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(radius),
      child: body,
    );
  }
}

/// "Popular This Season" + an arrow that opens the full list.
class SectionHeading extends StatelessWidget {
  const SectionHeading({
    super.key,
    required this.title,
    this.onSeeAll,
    this.trailingLabel,
    this.padding = const EdgeInsets.fromLTRB(16, 26, 16, 10),
  });

  final String title;
  final VoidCallback? onSeeAll;
  final String? trailingLabel;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    return Padding(
      padding: padding,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.primary,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                // Bigger headings sit better with the letters pulled in
                // a touch (the reference's display type does this).
                letterSpacing: -0.3,
                height: 1.2,
              ),
            ),
          ),
          if (onSeeAll != null)
            InkWell(
              onTap: onSeeAll,
              borderRadius: BorderRadius.circular(20),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: trailingLabel == null
                    ? Icon(
                        Icons.arrow_forward_rounded,
                        size: 18,
                        color: c.secondary,
                      )
                    : Text(
                        trailingLabel!,
                        style: TextStyle(color: c.secondary, fontSize: 13),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A small chip: grey by default, accent-tinted when [accent].
class InfoChip extends StatelessWidget {
  const InfoChip({
    super.key,
    required this.label,
    this.accent = false,
    this.onTap,
    this.color,
    this.textColor,
    this.muted = false,
  });

  final String label;
  final bool accent;

  /// Tappable chips (studios / genres) get an InkWell and a slight lift.
  final VoidCallback? onTap;
  final Color? color;
  final Color? textColor;

  /// Muted = the unselected state of a filter chip.
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    // 0.2.5: an "accent" chip is a lighter grey, never the blue accent.
    final Color bg =
        color ??
        (accent
            ? Colors.white.withValues(alpha: 0.10)
            : (muted ? Colors.transparent : c.chip));
    final Color fg = textColor ?? c.primary;
    final Widget body = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
    if (onTap == null) return body;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: body,
    );
  }
}

/// "24 Episodes" — the count chip above a list.
class CountPill extends StatelessWidget {
  const CountPill({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: c.chip,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: c.primary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// The big white pill button ("Watch Now" / "Add to List").
class PrimaryPill extends StatelessWidget {
  const PrimaryPill({
    super.key,
    required this.label,
    this.icon = Icons.play_arrow_rounded,
    this.onTap,
    this.accent = false,
    this.dense = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;

  /// Accent-filled (PLAY) instead of white.
  final bool accent;

  /// Slightly smaller, for rows inside cards.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    // 0.2.5: the primary pill is always white on black, like animetsu.
    final Color bg = Colors.white;
    final Color fg = Colors.black;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(30),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: dense ? 14 : 20,
          vertical: dense ? 9 : 13,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(30),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(
                icon,
                size: dense ? 15 : 19,
                color: accent ? fg : Colors.black,
              ),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              maxLines: 1,
              style: TextStyle(
                color: fg,
                fontSize: dense ? 12.5 : 14.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The round icon button beside the watch pill. Either an icon or a
/// short text label (the AniList "AL" and MAL badges).
class CircleAction extends StatelessWidget {
  const CircleAction({
    super.key,
    this.icon,
    this.label,
    this.onTap,
    this.active = false,
    this.size = 44,
    this.foreground,
    this.background,
  });

  final IconData? icon;
  final String? label;
  final VoidCallback? onTap;
  final bool active;
  final double size;
  final Color? foreground;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final Color fg = foreground ?? (active ? Colors.black : c.primary);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(size),
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: background ?? (active ? Colors.white : c.chip),
          shape: BoxShape.circle,
        ),
        child: icon != null
            ? Icon(icon, size: size * 0.45, color: fg)
            : Text(
                label ?? '',
                style: TextStyle(
                  color: fg,
                  fontSize: size * 0.26,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.2,
                ),
              ),
      ),
    );
  }
}

/// Underlined tab row (Overview / Episodes / Related / More like this).
class TabStrip extends StatelessWidget {
  const TabStrip({
    super.key,
    required this.labels,
    required this.index,
    required this.onChanged,
    this.padding = const EdgeInsets.symmetric(horizontal: 8),
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding,
      child: Row(
        children: <Widget>[
          for (int i = 0; i < labels.length; i++)
            InkWell(
              onTap: () => onChanged(i),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text(
                        labels[i],
                        maxLines: 1,
                        style: TextStyle(
                          color: i == index ? c.primary : c.secondary,
                          fontSize: 15,
                          fontWeight: i == index
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    Container(
                      height: 2.5,
                      width: 44,
                      decoration: BoxDecoration(
                        color: i == index ? c.primary : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Pill tab row (the white selected pill the reference uses inside a
/// page: Episodes / Related / More like this / Recently Updated).
class PillTabStrip extends StatelessWidget {
  const PillTabStrip({
    super.key,
    required this.labels,
    required this.index,
    required this.onChanged,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
  });

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding,
      child: Row(
        children: <Widget>[
          for (int i = 0; i < labels.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: InkWell(
                onTap: () => onChanged(i),
                borderRadius: BorderRadius.circular(22),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: i == index ? Colors.white : c.chip,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Text(
                    labels[i],
                    maxLines: 1,
                    style: TextStyle(
                      color: i == index ? Colors.black : c.primary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One cell of [MetaStrip].
typedef MetaCell = ({String label, String value});

/// Average Score / Type / Duration — the three-cell strip under the
/// overview tab.
class MetaStrip extends StatelessWidget {
  const MetaStrip({super.key, required this.cells});

  final List<MetaCell> cells;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final List<MetaCell> shown = cells
        .where((MetaCell m) => m.value.trim().isNotEmpty)
        .toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: UiCard(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
        child: Row(
          children: <Widget>[
            for (final MetaCell m in shown)
              Expanded(
                child: Column(
                  children: <Widget>[
                    Text(
                      m.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.secondary, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      m.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.primary,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A label on the left, a value on the right — the facts table.
class SpecTable extends StatelessWidget {
  const SpecTable({super.key, required this.rows});

  final List<MetaCell> rows;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final List<MetaCell> shown = rows
        .where((MetaCell r) => r.label.trim().isNotEmpty)
        .toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: UiCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Column(
          children: <Widget>[
            for (int i = 0; i < shown.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${shown[i].label}:',
                      style: TextStyle(color: c.secondary, fontSize: 13.5),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        shown[i].value,
                        textAlign: TextAlign.right,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.primary,
                          fontSize: 13.5,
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
    );
  }
}

/// Poster + title + facts, the card the reference uses for Related and
/// More like this. [eyebrow] is the small label above the title
/// (SEQUEL, SIDE STORY); [meta] is the facts line ("TV · 2025").
class MediaListRow extends StatelessWidget {
  const MediaListRow({
    super.key,
    required this.title,
    this.imageUrl,
    this.meta,
    this.eyebrow,
    this.badge,
    this.onTap,
    this.trailing,
    this.imageWidth = 78,
    this.imageHeight = 104,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 10),
  });

  final String title;
  final String? imageUrl;
  final String? meta;
  final String? eyebrow;
  final String? badge;
  final VoidCallback? onTap;
  final Widget? trailing;
  final double imageWidth;
  final double imageHeight;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    return Padding(
      padding: margin,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(kCardRadius),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(kCardRadius),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              SizedBox(
                width: imageWidth,
                height: imageHeight,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    NetImage(url: imageUrl, radius: 10),
                    if (badge != null)
                      Positioned(
                        left: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            badge!,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (eyebrow != null && eyebrow!.isNotEmpty) ...<Widget>[
                      Text(
                        eyebrow!.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.secondary,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(height: 5),
                    ],
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.primary,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    if (meta != null && meta!.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        meta!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.secondary, fontSize: 12.5),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...<Widget>[
                const SizedBox(width: 8),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A season tile (art + a label printed on it), used by the Related tab.
class SeasonTile extends StatelessWidget {
  const SeasonTile({
    super.key,
    required this.label,
    this.imageUrl,
    this.selected = false,
    this.onTap,
  });

  final String label;
  final String? imageUrl;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(kTileRadius),
      child: Container(
        height: 116,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(kTileRadius),
          border: Border.all(
            color: selected ? Colors.white : Colors.transparent,
            width: 2,
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            NetImage(url: imageUrl, radius: kTileRadius - 2),
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(kTileRadius - 2),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Colors.black.withValues(alpha: 0.15),
                    Colors.black.withValues(alpha: 0.72),
                  ],
                ),
              ),
            ),
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Character art → name + role → voice actor + language → actor photo.
class CharacterRow extends StatelessWidget {
  const CharacterRow({
    super.key,
    required this.name,
    required this.role,
    this.imageUrl,
    this.voiceActor,
    this.voiceActorImageUrl,
    this.voiceActorLanguage,
    this.voiceActorEnglish,
    this.voiceActorEnglishImageUrl,
    this.onTap,
  });

  final String name;
  final String role;
  final String? imageUrl;
  final String? voiceActor;
  final String? voiceActorImageUrl;
  final String? voiceActorLanguage;

  /// 0.2.40: the English dub voice, shown under the Japanese one when
  /// AniList has it.
  final String? voiceActorEnglish;
  final String? voiceActorEnglishImageUrl;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final bool hasVa = voiceActor != null && voiceActor!.isNotEmpty;
    final bool hasVaImage =
        voiceActorImageUrl != null && voiceActorImageUrl!.isNotEmpty;
    final bool hasEnglish =
        voiceActorEnglish != null && voiceActorEnglish!.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 96,
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(16),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Row(
              children: <Widget>[
                SizedBox(width: 96, height: 96, child: NetImage(url: imageUrl)),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.primary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          role.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.secondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (hasVa)
                  Padding(
                    padding: EdgeInsets.only(right: hasVaImage ? 12 : 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Text(
                          voiceActor!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.primary, fontSize: 13.5),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          (voiceActorLanguage ?? 'JAPANESE').toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.secondary,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.5,
                          ),
                        ),
                        if (hasEnglish) ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            voiceActorEnglish!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: c.primary, fontSize: 12),
                          ),
                          Text(
                            'ENGLISH',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.secondary,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (hasVaImage)
                  SizedBox(
                    width: 96,
                    height: 96,
                    child: NetImage(url: voiceActorImageUrl),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class StaffCard extends StatelessWidget {
  const StaffCard({
    super.key,
    required this.name,
    required this.role,
    this.imageUrl,
  });

  final String name;
  final String role;
  final String? imageUrl;

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    return SizedBox(
      width: 132,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            height: 132,
            width: 132,
            child: NetImage(url: imageUrl, radius: kTileRadius),
          ),
          const SizedBox(height: 8),
          Text(
            role,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: c.secondary, fontSize: 11.5, height: 1.25),
          ),
          const SizedBox(height: 3),
          Text(
            name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: c.primary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}

/// The 16:9 trailer card with the YouTube play badge.
class TrailerTile extends StatelessWidget {
  const TrailerTile({
    super.key,
    this.imageUrl,
    this.onTap,
    this.label = 'Trailer',
  });

  final String? imageUrl;
  final VoidCallback? onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(kTileRadius),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              NetImage(url: imageUrl, radius: kTileRadius),
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(kTileRadius),
                  color: Colors.black.withValues(alpha: 0.18),
                ),
              ),
              Center(
                child: Container(
                  width: 56,
                  height: 40,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF0000),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 30,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Episode number badge ("Ep 12") used over a thumbnail.
class EpBadge extends StatelessWidget {
  const EpBadge({super.key, required this.number, this.suffix = 'Ep'});

  final int number;
  final String suffix;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.74),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$suffix $number',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
