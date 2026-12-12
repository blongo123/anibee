import 'package:flutter/material.dart';

import '../models.dart';
import '../services/anilist_service.dart';
import '../services/animetsu_service.dart';
import '../theme.dart';
import 'fast_image.dart';
import 'poster.dart';
import 'ui_kit.dart';

/// The extra blocks the detail page gained in 0.2.35 — the ones the
/// streaming reference sites (animetsu) show above and below the
/// episode list:
///
///  * [StatsCard] — likes / dislikes / views, from AniList.
///  * [OverviewMeta] — status · format · episodes · duration · studio ·
///    source, as one quiet chip line under the overview.
///  * [RelatedSection] — the whole title family in RELEASE order
///    (seasons, movies, OVAs, specials, ONAs — even when the entries
///    have different names), gotaku-style: a numbered list, the current
///    entry highlighted, tapping one opens it.
///  * [MoreLikeThisSection] — AniList recommendations as a poster row.
///
/// Everything here is presentation-only and takes plain data, so the
/// phone and the tablet lay themselves out (the list is a single
/// reading column; the poster row shows more cards on a wider screen
/// without any fixed column count).

/// 1.2K / 12.4K / 3.1M — compact numbers, the way the streaming sites
/// print them. Pure, unit-tested.
String compactCount(int value) {
  if (value < 0) return '0';
  if (value < 1000) return '$value';
  if (value < 10000) {
    final double k = value / 1000;
    return '${_trim(k)}K';
  }
  if (value < 1000000) return '${(value / 1000).round()}K';
  if (value < 10000000) return '${_trim(value / 1000000)}M';
  return '${(value / 1000000).round()}M';
}

String _trim(double v) {
  final String s = v.toStringAsFixed(1);
  return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// "TV" → "TV", "TV_SHORT" → "TV Short", "ONA" stays readable. Pure.
String formatLabel(String? format) {
  if (format == null || format.isEmpty) return '';
  switch (format) {
    case 'TV_SHORT':
      return 'TV Short';
    case 'NOT_YET_RELEASED':
      return 'Upcoming';
    default:
      final String lower = format.toLowerCase();
      if (lower == 'movie') return 'Movie';
      if (lower == 'ona') return 'ONA';
      if (lower == 'ova') return 'OVA';
      return format;
  }
}

/// "RELEASING" → "Airing", "FINISHED" → "Finished". Pure.
String statusLabel(String? status) {
  switch (status) {
    case 'RELEASING':
      return 'Airing';
    case 'FINISHED':
      return 'Finished';
    case 'NOT_YET_RELEASED':
      return 'Upcoming';
    case 'CANCELLED':
      return 'Cancelled';
    case 'HIATUS':
      return 'On hiatus';
    default:
      return '';
  }
}

/// Likes / dislikes / views, animetsu-style: one card, a split bar and
/// three numbers. [stats] null = still loading (or AniList had nothing),
/// which renders a quiet placeholder instead of a broken layout.
class StatsCard extends StatelessWidget {
  const StatsCard({
    super.key,
    required this.stats,
    required this.accent,
    this.loading = false,
  });

  /// AniList stats, null while loading (or when AniList had none).
  final AnimeStats? stats;
  final Color accent;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final AnimeStats? s = stats;
    if (s == null) {
      if (!loading) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        height: 76,
        decoration: BoxDecoration(
          color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
          borderRadius: BorderRadius.circular(14),
        ),
        alignment: Alignment.center,
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: accent),
        ),
      );
    }
    final double ratio = s.likeRatio.clamp(0.0, 1.0);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              _statCell(
                icon: Icons.thumb_up_rounded,
                color: primary,
                label: 'LIKES',
                value: compactCount(s.likes),
                textColor: primary,
                secondary: secondary,
              ),
              const SizedBox(width: 18),
              _statCell(
                icon: Icons.thumb_down_rounded,
                color: secondary,
                label: 'DISLIKES',
                value: compactCount(s.dislikes),
                textColor: primary,
                secondary: secondary,
              ),
              const SizedBox(width: 18),
              _statCell(
                icon: Icons.visibility_rounded,
                color: secondary,
                label: 'VIEWS',
                value: compactCount(s.views),
                textColor: primary,
                secondary: secondary,
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 6,
              child: Row(
                children: <Widget>[
                  Expanded(
                    flex: (ratio * 1000).round().clamp(1, 1000),
                    child: ColoredBox(color: primary),
                  ),
                  Expanded(
                    flex: ((1 - ratio) * 1000).round().clamp(1, 1000),
                    child: ColoredBox(
                      color: isDark
                          ? const Color(0xFF2A2A38)
                          : const Color(0xFFE3E3EA),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'From AniList · ${compactCount(s.popularity)} members · '
            '${compactCount(s.votes)} ratings · '
            '${compactCount(s.favourites)} favourites'
            '${s.score > 0 ? ' · score ${s.score.toStringAsFixed(2)}' : ''}',
            style: TextStyle(color: secondary, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _statCell({
    required IconData icon,
    required Color color,
    required String label,
    required String value,
    required Color textColor,
    required Color secondary,
  }) {
    return Expanded(
      child: Row(
        children: <Widget>[
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: textColor,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: secondary,
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The quiet fact line under OVERVIEW: status, format, episodes,
/// duration, studio and source, from the AniList detail query.
class OverviewMeta extends StatelessWidget {
  const OverviewMeta({
    super.key,
    required this.details,
    required this.anime,
    required this.accent,
  });

  final MediaDetails? details;
  final Anime anime;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final MediaDetails? d = details;
    final List<String> facts = <String>[
      if (statusLabel(d?.status).isNotEmpty) statusLabel(d?.status),
      if (formatLabel(d?.format ?? '').isNotEmpty)
        formatLabel(d?.format ?? ''),
      if (anime.episodeCount > 0) '${anime.episodeCount} eps',
      if ((d?.duration ?? 0) > 0) '${d!.duration} min',
      if (d != null && d.studios.isNotEmpty) d.studios.first,
      if ((d?.source ?? '').isNotEmpty) _sourceLabel(d!.source!),
    ];
    if (facts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          for (final String fact in facts)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                fact,
                style: TextStyle(
                  color: primary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (anime.rating > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(Icons.star_rounded, size: 13, color: accent),
                  const SizedBox(width: 4),
                  Text(
                    anime.rating.toStringAsFixed(2).replaceFirst('.00', ''),
                    style: TextStyle(
                      color: secondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static String _sourceLabel(String raw) {
    final String s = raw.toLowerCase();
    if (s == 'original') return 'Original';
    if (s == 'manga') return 'Manga';
    if (s == 'light_novel') return 'Light novel';
    if (s == 'visual_novel') return 'Visual novel';
    if (s == 'game') return 'Game';
    return raw;
  }
}

/// RELATED — the whole family in release order, the way gotaku lists
/// it: numbered rows, the actual title of each entry (not just
/// "Season 2"), its format and year, and the current entry marked.
/// Movies and OVAs sit exactly where they came out between the seasons
/// because the family is sorted by start date, not by name.
class RelatedSection extends StatelessWidget {
  const RelatedSection({
    super.key,
    required this.entries,
    required this.currentId,
    required this.accent,
    required this.onSelect,
    this.busy = false,
  });

  final List<SeasonInfo> entries;
  final int? currentId;
  final Color accent;
  final ValueChanged<SeasonInfo> onSelect;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    if (entries.length < 2) return const SizedBox.shrink();
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 26, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                'RELATED',
                style: TextStyle(
                  color: secondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'release order',
                style: TextStyle(color: secondary, fontSize: 11),
              ),
              if (busy) ...<Widget>[
                const SizedBox(width: 8),
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              children: <Widget>[
                for (int i = 0; i < entries.length; i++) ...<Widget>[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: 60,
                      color: Theme.of(context).dividerColor,
                    ),
                  _RelatedRow(
                    index: i + 1,
                    info: entries[i],
                    current: entries[i].id == currentId,
                    accent: accent,
                    onTap: () => onSelect(entries[i]),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RelatedRow extends StatelessWidget {
  const _RelatedRow({
    required this.index,
    required this.info,
    required this.current,
    required this.accent,
    required this.onTap,
  });

  final int index;
  final SeasonInfo info;
  final bool current;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final List<String> facts = <String>[
      if (info.year != null && info.year! > 0) '${info.year}',
      if (info.label.isNotEmpty) info.label,
      if (info.episodes > 0)
        info.episodes == 1 ? '1 ep' : '${info.episodes} eps',
    ];
    return InkWell(
      onTap: current ? null : onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 22,
              child: Text(
                index.toString().padLeft(2, '0'),
                style: TextStyle(
                  color: current ? primary : secondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 38,
                height: 52,
                child: info.coverUrl == null
                    ? ColoredBox(
                        color: isDark
                            ? AppTheme.cardDark2
                            : const Color(0xFFE6E6EE),
                      )
                    // 0.2.62: disk-backed cover art.
                    : FastImage(
                        info.coverUrl!,
                        fit: BoxFit.cover,
                        cacheWidth: 120,
                        placeholder: ColoredBox(
                          color: isDark
                              ? AppTheme.cardDark2
                              : const Color(0xFFE6E6EE),
                        ),
                        errorWidget: ColoredBox(
                          color: isDark
                              ? AppTheme.cardDark2
                              : const Color(0xFFE6E6EE),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    info.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: primary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    facts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: secondary, fontSize: 11),
                  ),
                ],
              ),
            ),
            if (current)
              Container(
                margin: const EdgeInsets.only(left: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: primary,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'CURRENT',
                  style: TextStyle(
                    color: Colors.black,
                    fontSize: 8,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.4,
                  ),
                ),
              )
            else
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: secondary,
              ),
          ],
        ),
      ),
    );
  }
}

/// 0.2.11 — one family entry as an [Anime], built from the season row we
/// already hold.
///
/// The Related tiles and the "Next season" card open this at once. They
/// used to wait for a separate AniList lookup first, so on a slow or
/// rate-limited connection the tap did nothing at all (the dead taps the
/// user reported). The full entry still arrives afterwards and fills in
/// the banner, synopsis, score and status.
Anime animeFromSeasonInfo(SeasonInfo info) {
  return Anime(
    id: 'anilist-${info.id}',
    anilistId: info.id,
    title: info.title,
    rating: 0,
    year: info.year ?? 0,
    episodeCount: info.episodes,
    genres: const <String>[],
    synopsis: '',
    posterUrl: info.coverUrl,
    format: info.format.isEmpty ? null : info.format,
    seasonNumber: info.tvIndex > 0 ? info.tvIndex : null,
    gradient: const <Color>[Color(0xFF3B2A6B), Color(0xFF120E24)],
  );
}

/// 0.2.11 — animetsu's season list as the app's [SeasonInfo]s.
///
/// AniList's relation walk has no answer for a brand-new season (no edge
/// yet), after a rate limit, or when the family genuinely is not linked.
/// animetsu lists the same family in one cached request, so the season
/// row and the "Next season" card still appear.
List<SeasonInfo> seasonInfosFromAnimetsu(List<AnimetsuSeason> seasons) {
  final List<SeasonInfo> out = <SeasonInfo>[];
  int tv = 0;
  for (final AnimetsuSeason season in seasons) {
    final bool isTv = season.format == 'TV' || season.format == 'TV_SHORT';
    if (isTv) tv++;
    out.add(
      SeasonInfo(
        id: season.anilistId,
        title: season.title,
        format: season.format,
        episodes: season.episodes,
        year: season.year > 0 ? season.year : null,
        coverUrl: season.coverUrl,
        sortKey: season.year > 0 ? season.year * 10000 : 0,
        tvIndex: isTv ? tv : 0,
      ),
    );
  }
  return out;
}

/// The entry that comes AFTER [anilistId] in the family's release order —
/// the next season, or the movie / OVA that continues the story. Null at
/// the end of the family (or when there is no family), which is when the
/// page offers the next episode instead. Pure — unit-tested.
SeasonInfo? nextFamilyEntry(int? anilistId, List<SeasonInfo> entries) {
  if (anilistId == null || entries.length < 2) return null;
  final int index =
      entries.indexWhere((SeasonInfo s) => s.id == anilistId);
  if (index < 0 || index >= entries.length - 1) return null;
  return entries[index + 1];
}

/// "Next" — the Crunchyroll-style jump card at the bottom of the episode
/// list: the next season / movie / OVA in release order, or the next
/// episode of this one. One tap continues the story (0.2.38).
class NextUpCard extends StatelessWidget {
  const NextUpCard({
    super.key,
    required this.eyebrow,
    required this.title,
    this.meta,
    this.imageUrl,
    this.onTap,
  });

  final String eyebrow;
  final String title;
  final String? meta;
  final String? imageUrl;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isDark ? AppTheme.cardDark : AppTheme.cardLight,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 54,
                height: 72,
                child: NetImage(url: imageUrl, radius: 10),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      eyebrow.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: primary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.7,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: primary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                      ),
                    ),
                    if (meta != null && meta!.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 5),
                      Text(
                        meta!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: secondary, fontSize: 11.5),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.skip_next_rounded,
                  color: Colors.black,
                  size: 22,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// MORE LIKE THIS — AniList recommendations as a poster row. Cards
/// keep a fixed width, so a phone shows two and a half and a tablet
/// shows six; nothing is stretched.
class MoreLikeThisSection extends StatelessWidget {
  const MoreLikeThisSection({
    super.key,
    required this.items,
    required this.accent,
    required this.onOpen,
    this.loading = false,
  });

  final List<Anime> items;
  final Color accent;
  final ValueChanged<Anime> onOpen;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty && !loading) return const SizedBox.shrink();
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: <Widget>[
                Text(
                  'MORE LIKE THIS',
                  style: TextStyle(
                    color: secondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                ),
                if (loading) ...<Widget>[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: accent,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 228,
            child: items.isEmpty
                ? const SizedBox.shrink()
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (BuildContext context, int i) {
                      final Anime a = items[i];
                      return SizedBox(
                        width: 124,
                        child: InkWell(
                          onTap: () => onOpen(a),
                          borderRadius: BorderRadius.circular(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: SizedBox(
                                  width: 124,
                                  height: 172,
                                  child: PosterArt(
                                    anime: a,
                                    borderRadius: 10,
                                    showTitle: false,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                a.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: primary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  height: 1.25,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                <String>[
                                  if (a.year > 0) '${a.year}',
                                  if (formatLabel(_formatOf(a)).isNotEmpty)
                                    formatLabel(_formatOf(a)),
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: secondary,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// [Anime] does not carry the format, so a recommendation that is a
  /// movie shows "Movie" when its episode count gave it away.
  static String _formatOf(Anime a) {
    if (a.episodeCount == 1) return 'Movie';
    return '';
  }
}
