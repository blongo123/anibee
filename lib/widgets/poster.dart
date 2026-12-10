import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';
import 'fast_image.dart';
import 'press_scale.dart';

/// Real cover art (M1.1): the anime's poster from the network (AniList CDN
/// or TMDB), cached in Flutter's in-memory ImageCache, with the gradient
/// art as the local fallback while loading or when offline / on error.
class PosterArt extends StatelessWidget {
  const PosterArt({
    super.key,
    required this.anime,
    this.borderRadius = AppTheme.radiusTile,
    this.showTitle = true,
    this.stillUrl,
  });

  final Anime anime;
  final double borderRadius;
  final bool showTitle;

  /// A frame from the episode the user is on (0.2.33). Painted OVER
  /// the cover art, which stays underneath — while the still loads (or
  /// if it has no URL) the cover is what you see, never a blank tile.
  final String? stillUrl;

  @override
  Widget build(BuildContext context) {
    final String initials = anime.title
        .split(RegExp(r'\s+'))
        .where((String w) => w.isNotEmpty)
        .take(2)
        .map((String w) => w[0])
        .join()
        .toUpperCase();
    final String? url = anime.posterUrl;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: anime.gradient,
        ),
      ),
      // 0.2.67: the art is its own repaint layer — a poster row can
      // slide past without redrawing a single decoded image.
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              if (url != null)
                // 0.2.62: disk-backed artwork. Every poster used to be
                // re-downloaded on each launch; now the one you have
                // already seen fills in from the phone itself. Decoded at
                // tile size (0.2.56) so a grid stays light.
                FastImage(
                  url,
                  fit: BoxFit.cover,
                  cacheWidth: 600,
                  // While the poster loads (or if it fails), the gradient
                  // underneath shows — never a blank tile.
                  placeholder: const SizedBox.shrink(),
                  errorWidget: const SizedBox.shrink(),
                ),
              // 0.2.33: the episode still on top of the cover.
              if (stillUrl != null && stillUrl!.isNotEmpty)
                FastImage(
                  stillUrl!,
                  fit: BoxFit.cover,
                  cacheWidth: 600,
                  placeholder: const SizedBox.shrink(),
                  errorWidget: const SizedBox.shrink(),
                ),
              if (url == null)
                Positioned(
                  right: 8,
                  top: 8,
                  child: Text(
                    initials,
                    style: TextStyle(
                      fontSize: 44,
                      fontWeight: FontWeight.w900,
                      color: Colors.white.withValues(alpha: 0.18),
                    ),
                  ),
                ),
              if (showTitle)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Colors.transparent,
                          Colors.black.withValues(
                            alpha: url == null ? 0 : 0.55,
                          ),
                        ],
                      ),
                    ),
                    child: Text(
                      anime.title.toUpperCase(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                        height: 1.15,
                      ),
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

/// One poster card: art + title + optional Continue Watching progress.
class PosterCard extends StatelessWidget {
  const PosterCard({
    super.key,
    required this.anime,
    required this.width,
    this.onTap,
    this.showProgress = false,
    this.stillUrl,
  });

  final Anime anime;
  final double width;
  final VoidCallback? onTap;

  /// 0.2.57: a card shows the anime and its name ONLY. The old
  /// "Ep 7 • 9min left" line is gone from Search and Home (it was
  /// noise under every poster); pass true only on a surface that
  /// deliberately wants watch progress.
  final bool showProgress;

  /// Episode still for the artwork (Collection lists).
  final String? stillUrl;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    // 0.2.3: the poster height used to be `width * 1.35` where callers
    // passed width: double.infinity (Search + Collection grids) — that
    // is an INFINITE height, so every card failed layout and the grid
    // rendered blank ("20 results" with nothing below). The poster now
    // flexes into whatever height the parent gives the card (grid cell
    // / fixed-height row, like Home's _GridCard) and the width is the
    // real cell width measured here — never infinity.
    // 0.2.63: press-scale + one haptic tap, so a poster answers the
    // finger before the page changes (the YouTube/animetsu touch).
    // PressScale is a transform, so the grid cell never shifts.
    return PressScale(
      onTap: onTap,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double cardWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : width;
          return SizedBox(
            width: cardWidth,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Container(
                    width: cardWidth,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusTile),
                      border: Border.all(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.08)
                            : Colors.black.withValues(alpha: 0.08),
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(AppTheme.radiusTile),
                      // 0.2.7: no title printed ON the art. It was drawn
                      // along the tile's bottom edge and the tile cropped
                      // it, so every card showed a half-cut title plus the
                      // real title below it. The card's own title is the
                      // only one now, like animetsu.
                      child: PosterArt(
                        anime: anime,
                        stillUrl: stillUrl,
                        showTitle: false,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  anime.title.toUpperCase(),
                  // 0.2.7: two lines, so a long title ("YUUSHA-KEI NI
                  // SHOSU: CHOU...") is readable instead of cut after a
                  // handful of letters.
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark
                        ? AppTheme.textPrimaryDark
                        : AppTheme.textPrimaryLight,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.1,
                    height: 1.2,
                  ),
                ),
                if (showProgress && anime.currentEpisode != null) ...<Widget>[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: anime.progress,
                      minHeight: 4,
                      backgroundColor: isDark
                          ? const Color(0xFF2A2A38)
                          : const Color(0xFFD5D5DE),
                      valueColor: AlwaysStoppedAnimation<Color>(
                        isDark ? Colors.white : Colors.black,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Ep ${anime.currentEpisode} • '
                    '${anime.minutesLeft ?? 0}min left',
                    style: TextStyle(
                      color: isDark
                          ? AppTheme.textSecondaryDark
                          : AppTheme.textSecondaryLight,
                      fontSize: 11,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// A titled horizontal poster row ("Trending Now" + See All).
class AnimeRow extends StatelessWidget {
  const AnimeRow({
    super.key,
    required this.title,
    required this.items,
    required this.onTapAnime,
  });

  final String title;
  final List<Anime> items;
  final ValueChanged<Anime> onTapAnime;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(
                title,
                style: TextStyle(
                  color: isDark
                      ? AppTheme.textPrimaryDark
                      : AppTheme.textPrimaryLight,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
              ),
              Text(
                'See All',
                style: TextStyle(
                  color: isDark
                      ? AppTheme.textSecondaryDark
                      : AppTheme.textSecondaryLight,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 230,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (BuildContext context, int index) {
              final Anime anime = items[index];
              return PosterCard(
                anime: anime,
                width: 128,
                onTap: () => onTapAnime(anime),
              );
            },
          ),
        ),
      ],
    );
  }
}
