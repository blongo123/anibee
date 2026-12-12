import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:reicon_flutter/reicon_flutter.dart';

import '../app_chrome.dart';
import '../models.dart';
import '../services/animetsu_service.dart';
import 'poster.dart';
import 'reicon_icon.dart';

/// 0.2.13 — SEARCH IS A SMALL POP-UP, NOT A PAGE.
///
/// animetsu's magnifier opens a compact card near the top of the page:
/// a text field, a hairline under it, and only as much list as the
/// answer needs. Nothing is fetched until the first two letters are
/// typed. The rest of the page stays visible behind a blurred, darkened
/// backdrop. AniBee's 0.2.12 sheet filled the whole screen with an
/// empty box, which is the "too big and bulky" the user reported.
///
/// The results are animetsu's own search (`/api/search`), with AniList
/// as the fallback when that answer is empty or unavailable, so the card
/// still works on a bad connection.
Future<void> showSearchOverlay(
  BuildContext context, {
  required AnimetsuService animetsu,
  required AnilistSearch anilistSearch,
  required ValueChanged<Anime> onOpenAnime,
  VoidCallback? onOpenBrowse,
}) {
  final VoidCallback browse =
      onOpenBrowse ??
      () {
        // Close the card, then land on the Browse tab (which also
        // leaves whatever page is under it).
        Navigator.of(context).pop();
        // 0.2.14: Browse is the third destination now that Schedule sits
        // in the bar (Home, Schedule, Browse, My List, You).
        AppChrome.instance.selectTab(2);
      };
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
            onOpenBrowse: browse,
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

/// The AniList answer, passed as a plain function so the card does not
/// depend on the whole service.
typedef AnilistSearch = Future<List<Anime>> Function(String query);

/// The pop-up when it is a dialog of its own (the title pages): the same
/// card, with an X above it, over the blurred page.
class SearchOverlay extends StatelessWidget {
  const SearchOverlay({
    super.key,
    required this.animetsu,
    required this.anilistSearch,
    required this.onOpenAnime,
    required this.onOpenBrowse,
  });

  final AnimetsuService animetsu;
  final AnilistSearch anilistSearch;
  final ValueChanged<Anime> onOpenAnime;
  final VoidCallback onOpenBrowse;

  @override
  Widget build(BuildContext context) {
    final double keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 6, top: 4),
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
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(10, 2, 10, keyboard > 0 ? 8 : 0),
            child: SearchPanel(
              animetsu: animetsu,
              anilistSearch: anilistSearch,
              onOpenAnime: onOpenAnime,
              onOpenBrowse: onOpenBrowse,
            ),
          ),
        ],
      ),
    );
  }
}

/// The search card itself: field, hairline, then the answer.
///
/// The card is as tall as its content — one line when nothing is typed,
/// a short capped list when there is an answer — so it reads like
/// animetsu's small pop-up and never like a full page.
class SearchPanel extends StatefulWidget {
  const SearchPanel({
    super.key,
    required this.animetsu,
    required this.anilistSearch,
    required this.onOpenAnime,
    required this.onOpenBrowse,
    this.autofocus = true,
  });

  final AnimetsuService animetsu;
  final AnilistSearch anilistSearch;
  final ValueChanged<Anime> onOpenAnime;

  /// Tapping the little bar under the field goes to Browse and closes
  /// the search, the way animetsu does it.
  final VoidCallback onOpenBrowse;

  final bool autofocus;

  @override
  State<SearchPanel> createState() => _SearchPanelState();
}

class _SearchPanelState extends State<SearchPanel> {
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
    // The field is ready to type into the moment the card appears.
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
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
        // AniList keeps the card useful when animetsu has no answer.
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
    widget.onOpenAnime(anime);
  }

  @override
  Widget build(BuildContext context) {
    // animetsu's card: full width inside a small margin, rounded, flat
    // near-black surface, and never taller than half the screen.
    final double maxList = (MediaQuery.sizeOf(context).height * 0.46)
        .clamp(180.0, 420.0);
    return Material(
      color: _sheet,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _searchField(),
          _browseStrip(),
          Flexible(child: _body(maxList)),
        ],
      ),
    );
  }

  Widget _searchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: _field,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: <Widget>[
            const Icon(Icons.search_rounded, size: 20, color: Colors.white70),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                onChanged: _onChanged,
                onSubmitted: (String v) {
                  final String q = v.trim();
                  if (q.length >= 2) _focus.unfocus();
                },
                textInputAction: TextInputAction.search,
                autocorrect: false,
                style: const TextStyle(color: Colors.white, fontSize: 15.5),
                cursorColor: Colors.white,
                decoration: const InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: 'Start searching...',
                  hintStyle: TextStyle(color: Colors.white38, fontSize: 15.5),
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
            const SizedBox(width: 6),
            // 0.2.15: the funnel in the right corner of the field, the
            // same control the site's search bar carries. Tap it to
            // leave search and land on Browse.
            Tooltip(
              message: 'Browse',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpenBrowse,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: ReiconIcon(
                    Reicon.outline.filter,
                    size: 19,
                    color: Colors.white70,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The little bar under the field: tap it to leave search and land on
  /// Browse, like the site.
  Widget _browseStrip() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onOpenBrowse,
      child: Column(
        children: <Widget>[
          const Divider(height: 1, thickness: 1, color: Color(0x1FFFFFFF)),
          SizedBox(
            height: 24,
            child: Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(double maxList) {
    if (_query.length < 2) {
      return _Line(text: 'What do you wanna watch today?', height: 96);
    }
    if (_hits.isEmpty && _loading) {
      return const _Line(height: 96, spinner: true);
    }
    if (_hits.isEmpty) {
      return _Line(text: 'No results for "$_query"', height: 96);
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxList),
      child: ListView.builder(
        shrinkWrap: true,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: 6),
        itemCount: _hits.length,
        itemBuilder: (BuildContext context, int index) {
          final AnimetsuSearchHit hit = _hits[index];
          return _ResultRow(hit: hit, onTap: () => _open(hit.anime));
        },
      ),
    );
  }
}

/// One centred line — animetsu's empty state, spinner or "no results".
class _Line extends StatelessWidget {
  const _Line({required this.height, this.text, this.spinner = false});

  final double height;
  final String? text;
  final bool spinner;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: Center(
        child: spinner
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: Colors.white54,
                ),
              )
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22),
                child: Text(
                  text ?? '',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white54, fontSize: 14),
                ),
              ),
      ),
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
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 52,
                height: 72,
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
                      const SizedBox(height: 6),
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
                      const SizedBox(height: 2),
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

/// animetsu's blurred backdrop: the page stays readable but out of the
/// way while the card is open.
class SearchBackdrop extends StatelessWidget {
  const SearchBackdrop({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: const ColoredBox(color: Color(0x99000000)),
      ),
    );
  }
}
