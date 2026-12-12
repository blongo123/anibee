import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import '../services/animetsu_service.dart';
import 'poster.dart';

/// 0.2.12 — SEARCH IS A POP-UP, NOT A PAGE.
///
/// animetsu's magnifier opens a sheet over the page you are on: a text
/// field, then its own results underneath, and an X to close. Nothing
/// is fetched until the first two letters are typed. AniBee's Browse
/// tab loaded a whole catalogue the moment it opened, which is the
/// difference the user pointed at.
///
/// The results are animetsu's own search (`/api/search`), with AniList
/// as the fallback when that answer is empty or unavailable, so the
/// sheet still works on a bad connection.
Future<void> showSearchOverlay(
  BuildContext context, {
  required AnimetsuService animetsu,
  required AnilistSearch anilistSearch,
  required ValueChanged<Anime> onOpenAnime,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close search',
    barrierColor: const Color(0xB3000000),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder:
        (
          BuildContext context,
          Animation<double> animation,
          Animation<double> secondary,
        ) {
          return SearchOverlay(
            animetsu: animetsu,
            anilistSearch: anilistSearch,
            onOpenAnime: onOpenAnime,
          );
        },
    transitionBuilder:
        (
          BuildContext context,
          Animation<double> animation,
          Animation<double> secondary,
          Widget child,
        ) {
          return FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeOut,
            ),
            child: child,
          );
        },
  );
}

/// The AniList answer, passed as a plain function so the sheet does not
/// depend on the whole service.
typedef AnilistSearch = Future<List<Anime>> Function(String query);

class SearchOverlay extends StatefulWidget {
  const SearchOverlay({
    super.key,
    required this.animetsu,
    required this.anilistSearch,
    required this.onOpenAnime,
  });

  final AnimetsuService animetsu;
  final AnilistSearch anilistSearch;
  final ValueChanged<Anime> onOpenAnime;

  @override
  State<SearchOverlay> createState() => _SearchOverlayState();
}

class _SearchOverlayState extends State<SearchOverlay> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  Timer? _debounce;
  List<AnimetsuSearchHit> _hits = <AnimetsuSearchHit>[];
  bool _loading = false;
  String _query = '';
  int _request = 0;

  static const Color _sheet = Color(0xFF141416);
  static const Color _field = Color(0xFF232326);

  @override
  void initState() {
    super.initState();
    // The field is ready to type into the moment the sheet appears.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    final String q = value.trim();
    final int request = ++_request;
    _debounce?.cancel();
    if (q.length < 2) {
      setState(() {
        _query = q;
        _hits = <AnimetsuSearchHit>[];
        _loading = false;
      });
      return;
    }
    setState(() {
      _query = q;
      _loading = true;
    });
    // 220 ms: one request per pause in typing, like the site.
    _debounce = Timer(const Duration(milliseconds: 220), () async {
      List<AnimetsuSearchHit> hits = const <AnimetsuSearchHit>[];
      try {
        hits = await widget.animetsu.search(q);
      } catch (_) {
        hits = const <AnimetsuSearchHit>[];
      }
      if (!mounted || request != _request) return;
      if (hits.isEmpty) {
        // AniList keeps the sheet useful when animetsu has no answer.
        try {
          final List<Anime> fallback = await widget.anilistSearch(q);
          if (!mounted || request != _request) return;
          hits = fallback
              .map(
                (Anime anime) => AnimetsuSearchHit(
                  anime: anime,
                  meta: animetsuMetaLine(
                    format: anime.format,
                    episodes: anime.episodeCount,
                    status: anime.status,
                  ),
                  seasonLine: animetsuSeasonLine(year: anime.year),
                ),
              )
              .toList();
        } catch (_) {
          hits = const <AnimetsuSearchHit>[];
        }
      }
      if (!mounted || request != _request) return;
      setState(() {
        _hits = hits;
        _loading = false;
      });
    });
  }

  void _open(Anime anime) {
    final NavigatorState nav = Navigator.of(context);
    nav.pop();
    widget.onOpenAnime(anime);
  }

  @override
  Widget build(BuildContext context) {
    final double keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(10, 44, 10, keyboard > 0 ? 8 : 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                onPressed: () => Navigator.of(context).maybePop(),
                tooltip: 'Close search',
                icon: const Icon(
                  Icons.close_rounded,
                  color: Colors.white,
                  size: 26,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Expanded(
              child: Material(
                color: _sheet,
                borderRadius: BorderRadius.circular(18),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: <Widget>[
                    _searchField(),
                    const Divider(height: 1, color: Color(0x1FFFFFFF)),
                    Expanded(child: _body()),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _searchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      child: Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: _field,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: <Widget>[
            const Icon(Icons.search_rounded, size: 21, color: Colors.white70),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                onChanged: _onChanged,
                textInputAction: TextInputAction.search,
                autocorrect: false,
                style: const TextStyle(color: Colors.white, fontSize: 16),
                cursorColor: Colors.white,
                decoration: const InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: 'Search anime',
                  hintStyle: TextStyle(color: Colors.white38, fontSize: 16),
                ),
              ),
            ),
            if (_controller.text.isNotEmpty)
              GestureDetector(
                onTap: () {
                  _controller.clear();
                  _onChanged('');
                },
                child: const Icon(
                  Icons.cancel_rounded,
                  size: 19,
                  color: Colors.white38,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_query.length < 2) {
      return const _Hint(
        text: 'Type a name to search',
        icon: Icons.search_rounded,
      );
    }
    if (_hits.isEmpty && _loading) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white54),
        ),
      );
    }
    if (_hits.isEmpty) {
      return _Hint(text: 'No results for "$_query"', icon: Icons.search_off_rounded);
    }
    return ListView.builder(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: _hits.length,
      itemBuilder: (BuildContext context, int index) {
        final AnimetsuSearchHit hit = _hits[index];
        return _ResultRow(hit: hit, onTap: () => _open(hit.anime));
      },
    );
  }
}

class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.hit, required this.onTap});

  final AnimetsuSearchHit hit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 56,
                height: 78,
                child: PosterArt(anime: hit.anime, showTitle: false),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      hit.anime.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                      ),
                    ),
                    if (hit.meta.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 7),
                      Text(
                        hit.meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                    if (hit.seasonLine.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 3),
                      Text(
                        hit.seasonLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.text, required this.icon});

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 30, color: Colors.white24),
            const SizedBox(height: 10),
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white54, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}
