import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';
import '../widgets/poster.dart';

/// 0.2.69 — the arrow next to a Home row opens that row as a full grid:
/// the same AniList order, more titles. Home keeps 20 per row; this page
/// asks for 40.
class CategoryScreen extends StatefulWidget {
  const CategoryScreen({
    super.key,
    required this.title,
    required this.load,
    required this.onOpenAnime,
  });

  final String title;
  final Future<List<Anime>> Function() load;
  final ValueChanged<Anime> onOpenAnime;

  @override
  State<CategoryScreen> createState() => _CategoryScreenState();
}

class _CategoryScreenState extends State<CategoryScreen> {
  List<Anime> _items = const <Anime>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final List<Anime> got = await widget.load();
    if (!mounted) return;
    setState(() {
      _items = got;
      _loading = false;
    });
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
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 16, 8),
              child: Row(
                children: <Widget>[
                  IconButton(
                    icon: Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 20,
                      color: primaryText,
                    ),
                    tooltip: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: primaryText,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _items.isEmpty
                  ? Center(
                      child: Text(
                        'Nothing here yet',
                        style: TextStyle(color: secondaryText, fontSize: 14),
                      ),
                    )
                  : GridView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 132,
                            mainAxisSpacing: 18,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.56,
                          ),
                      itemCount: _items.length,
                      itemBuilder: (BuildContext context, int index) {
                        final Anime anime = _items[index];
                        return _CategoryTile(
                          anime: anime,
                          onTap: () => widget.onOpenAnime(anime),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({required this.anime, required this.onTap});

  final Anime anime;
  final VoidCallback onTap;

  /// "TV  •  2020  •  24 eps" — the same line a Home card shows, with the
  /// episode count added because there is room here.
  String get _meta {
    final String kind = switch (anime.format) {
      'MOVIE' => 'Movie',
      'ONA' => 'ONA',
      'OVA' => 'OVA',
      'SPECIAL' => 'Special',
      'TV_SHORT' => 'TV Short',
      'MUSIC' => 'Music',
      _ => 'TV',
    };
    final StringBuffer out = StringBuffer(kind);
    if (anime.year > 0) out.write('  •  ${anime.year}');
    if (anime.episodeCount > 0 && anime.format != 'MOVIE') {
      out.write('  •  ${anime.episodeCount} eps');
    }
    return out.toString();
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
    return GestureDetector(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusTile),
              child: PosterArt(
                anime: anime,
                borderRadius: 0,
                showTitle: false,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: secondaryText,
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            anime.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: primaryText,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}
