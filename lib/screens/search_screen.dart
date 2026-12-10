import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import '../services/anilist_service.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/poster.dart';
import '../widgets/premium_picker.dart';

/// Browse (the search tab) — animetsu's shape (0.2.5): flat black page,
/// a rounded search bar, white-when-selected filter pills, plain recent
/// search rows, and a poster grid with a grey meta line over a two-line
/// title.
///
/// M2: live AniList GraphQL search (debounced 220 ms) + the local
/// 39-title catalogue as instant fallback. Local results show
/// immediately on every keystroke; remote results merge in below
/// (deduped by title). When AniList is unreachable the local results
/// stay and a note says so — search never shows a dead empty state.
class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.onOpenAnime,
    required this.anilist,
    required this.store,
  });

  final ValueChanged<Anime> onOpenAnime;
  final AniListService anilist;

  /// Owns the recent-searches list (0.2.25).
  final SettingsStore store;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  String _query = '';
  String _genre = 'All';
  // 0.2.11 filters: genre (chips) + year / status / format (pickers).
  // They apply to the live AniList search; locally only genre + year
  // can filter (the bundled catalogue carries no airing status or
  // format field).
  int? _year;
  String _status = 'All';
  String _format = 'All';
  Timer? _debounce;
  List<Anime> _remote = <Anime>[];
  bool _searching = false;
  bool _remoteFailed = false;

  static const List<String> _genres = <String>[
    'All',
    'Action',
    'Romance',
    'Sci-Fi',
    'Fantasy',
    'Horror',
    'Adventure',
  ];

  static const List<String> _statuses = <String>[
    'All',
    'Airing',
    'Finished',
    'Not Yet Aired',
  ];

  static const List<String> _formats = <String>['All', 'TV', 'Movie'];

  /// 0.2.8 — THE PAGE IS A CATALOGUE FIRST (animetsu's /browse).
  /// The site opens Browse on a full AniList list sorted by
  /// "Popularity" (5000 titles for it), with Sort / Format / Year /
  /// Status / Genre filters that work WITHOUT a search word. AniBee
  /// used to show only its own 39 bundled titles until the first
  /// letter was typed, so Browse listed different anime than the site.
  static const List<String> _sorts = <String>[
    'Popularity',
    'Trending',
    'Top Rated',
    'Newest',
  ];
  String _sort = 'Popularity';
  List<Anime> _browse = <Anime>[];
  bool _browseLoading = true;

  String get _sortValue => switch (_sort) {
    'Trending' => 'TRENDING_DESC',
    'Top Rated' => 'SCORE_DESC',
    'Newest' => 'START_DATE_DESC',
    _ => 'POPULARITY_DESC',
  };

  bool get _filtersActive =>
      _genre != 'All' ||
      _year != null ||
      _status != 'All' ||
      _format != 'All' ||
      _sort != 'Popularity';

  String? get _statusFilter => switch (_status) {
    'Airing' => 'RELEASING',
    'Finished' => 'FINISHED',
    'Not Yet Aired' => 'NOT_YET_RELEASED',
    _ => null,
  };

  String? get _formatFilter => switch (_format) {
    'TV' => 'TV',
    'Movie' => 'MOVIE',
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    // The catalogue is already on screen when Browse opens — no word
    // to type, exactly like the site.
    unawaited(_loadBrowse());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  /// The catalogue for the current sort + filters (no search word).
  /// AniList's answer replaces the bundled list; a failed lookup keeps
  /// the bundled list, so Browse is never blank.
  Future<void> _loadBrowse() async {
    if (_query.trim().length >= 2) return;
    final List<Anime> got = await widget.anilist.fetchRanked(
      sort: _sortValue,
      genre: _genre == 'All' ? null : _genre,
      seasonYear: _year,
      status: _statusFilter,
      format: _formatFilter,
      limit: 50,
    );
    if (!mounted) return;
    setState(() {
      _browse = got;
      _browseLoading = false;
    });
  }

  void _onQueryChanged(String value) {
    setState(() => _query = value);
    _debounce?.cancel();
    if (value.trim().length < 2) {
      setState(() {
        _remote = <Anime>[];
        _searching = false;
        _remoteFailed = false;
      });
      return;
    }
    setState(() => _searching = true);
    // 0.2.62: 220 ms, not 400 — results feel like they follow the typing.
    // AniList coalesces identical queries and the response cache covers
    // the rest, so the shorter pause costs nothing.
    _debounce = Timer(
      const Duration(milliseconds: 220),
      () => unawaited(_runRemoteSearch()),
    );
  }

  /// Live AniList search with the current filters. Re-runs when a
  /// filter changes while a query is active.
  ///
  /// 0.2.12: uses [searchAnimeDetailed] so a dead AniList (network
  /// / rate limit) shows "Couldn't reach AniList" instead of a
  /// bare "No anime found" — the old swallowing search made a
  /// failed remote lookup indistinguishable from no results, which
  /// is why movies (local-catalogue has almost none) seemed to
  /// vanish from search whenever the remote call failed.
  Future<void> _runRemoteSearch() async {
    final String q = _controller.text.trim();
    if (q.length < 2) return;
    try {
      final ({List<Anime> results, bool lookupFailed}) r =
          await widget.anilist.searchAnimeDetailed(
        q,
        genre: _genre == 'All' ? null : _genre,
        year: _year,
        status: _statusFilter,
        format: _formatFilter,
      );
      if (!mounted || _controller.text.trim() != q) return;
      setState(() {
        _remote = r.results;
        _searching = false;
        _remoteFailed = r.lookupFailed;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _remoteFailed = true;
      });
    }
  }

  /// 0.2.17: clear (X) button — one tap clears the whole query
  /// and resets results to the empty/search-home state. Cancels
  /// any pending debounce + remote search first.
  void _clearQuery() {
    _debounce?.cancel();
    _controller.clear();
    setState(() {
      _query = '';
      _remote = <Anime>[];
      _searching = false;
      _remoteFailed = false;
    });
  }

  /// 0.2.25: a SUBMITTED search (keyboard Search key) records
  /// the term in recent searches. Typing never records anything —
  /// the debounced live search is not a submission. Runs the
  /// remote search immediately instead of waiting for the
  /// debounce.
  void _submitSearch(String value) {
    final String term = value.trim();
    if (term.length < 2) return;
    unawaited(widget.store.addRecentSearch(term));
    _debounce?.cancel();
    setState(() => _searching = true);
    unawaited(_runRemoteSearch());
  }

  /// 0.2.25: re-run a recent search — fill the field and search
  /// it (same path as typing it again).
  void _runRecentSearch(String term) {
    _controller.text = term;
    _onQueryChanged(term);
  }

  void _onFilterChanged() {
    if (_controller.text.trim().length >= 2) {
      setState(() => _searching = true);
      unawaited(_runRemoteSearch());
    } else {
      // No search word: the filters narrow the catalogue itself.
      setState(() {});
      unawaited(_loadBrowse());
    }
  }

  Future<void> _pickSort(BuildContext context) async {
    final String? picked = await showPremiumPicker<String>(
      context: context,
      title: 'Sort',
      selected: _sort,
      options: <PremiumPickerOption<String>>[
        for (final String s in _sorts)
          PremiumPickerOption<String>(value: s, label: s),
      ],
    );
    if (picked == null) return;
    setState(() {
      _sort = picked;
      // A new order: the old list is the wrong order, so show it loading.
      _browse = <Anime>[];
      _browseLoading = true;
    });
    unawaited(_loadBrowse());
  }

  List<Anime> _localResults() {
    final String q = _query.toLowerCase();
    // 0.2.12: match the season-stripped query too — "Black Clover
    // S2" must find the local "Black Clover" entry (the raw
    // `contains` never matches a suffixed query).
    final String stripped =
        AniListService.stripSeasonSuffix(_query).toLowerCase();
    return mockCatalogue().where((Anime a) {
      final String title = a.title.toLowerCase();
      final bool matchesQuery =
          _query.isEmpty ||
          title.contains(q) ||
          (stripped != q && title.contains(stripped)) ||
          a.genres.any((String g) => g.toLowerCase().contains(q));
      final bool matchesGenre = _genre == 'All' || a.genres.contains(_genre);
      final bool matchesYear = _year == null || a.year == _year;
      return matchesQuery && matchesGenre && matchesYear;
    }).toList();
  }

  List<Anime> _mergedResults(List<Anime> local) {
    if (_query.trim().length < 2) return local;
    final Set<String> seen = local
        .map((Anime a) => a.title.toLowerCase())
        .toSet();
    final List<Anime> merged = List<Anime>.of(local);
    for (final Anime a in _remote) {
      if (seen.add(a.title.toLowerCase())) merged.add(a);
    }
    return merged;
  }

  Future<void> _pickYear(BuildContext context) async {
    final int nowYear = DateTime.now().year;
    final int? picked = await showPremiumPicker<int>(
      context: context,
      title: 'Year',
      selected: _year ?? 0,
      options: <PremiumPickerOption<int>>[
        const PremiumPickerOption<int>(value: 0, label: 'All years'),
        for (int y = nowYear; y >= 2000; y--)
          PremiumPickerOption<int>(value: y, label: '$y'),
      ],
    );
    if (picked == null) return;
    setState(() => _year = picked == 0 ? null : picked);
    _onFilterChanged();
  }

  Future<void> _pickStatus(BuildContext context) async {
    final String? picked = await showPremiumPicker<String>(
      context: context,
      title: 'Status',
      selected: _status,
      options: <PremiumPickerOption<String>>[
        for (final String s in _statuses)
          PremiumPickerOption<String>(value: s, label: s),
      ],
    );
    if (picked == null) return;
    setState(() => _status = picked);
    _onFilterChanged();
  }

  Future<void> _pickFormat(BuildContext context) async {
    final String? picked = await showPremiumPicker<String>(
      context: context,
      title: 'Format',
      selected: _format,
      options: <PremiumPickerOption<String>>[
        for (final String f in _formats)
          PremiumPickerOption<String>(value: f, label: f),
      ],
    );
    if (picked == null) return;
    setState(() => _format = picked);
    _onFilterChanged();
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
    // animetsu's flat surface. Light mode keeps a soft grey so the
    // pills still read as pills.
    final Color surface = isDark ? const Color(0xFF1C1C1F) : const Color(0xFFEDEDF1);
    final Color onSurface = isDark ? Colors.white : Colors.black;

    // 0.2.8: with no search word the page shows the AniList catalogue
    // (animetsu's list), not the bundled 39 titles.
    final List<Anime> results = _query.trim().length >= 2
        ? _mergedResults(_localResults())
        : (_browse.isNotEmpty ? _browse : _localResults());

    return ListView(
      padding: const EdgeInsets.only(bottom: 110),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 56, 16, 12),
          child: Text(
            'Browse',
            style: TextStyle(
              color: primaryText,
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
            ),
          ),
        ),
        // animetsu's search bar: one flat rounded-full field, grey
        // icon and hint, no border, no white box.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Container(
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(999),
            ),
            child: TextField(
              controller: _controller,
              onChanged: _onQueryChanged,
              onSubmitted: _submitSearch,
              textInputAction: TextInputAction.search,
              style: TextStyle(color: primaryText, fontSize: 15),
              cursorColor: primaryText,
              decoration: InputDecoration(
                hintText: 'Search anime...',
                hintStyle: TextStyle(color: secondaryText, fontSize: 15),
                prefixIcon: Icon(Icons.search_rounded, color: secondaryText),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 15),
                suffixIcon: _searching
                    ? Padding(
                        padding: const EdgeInsets.all(14),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: primaryText,
                          ),
                        ),
                      )
                    // 0.2.17: clear (X) button, only while the field
                    // is non-empty (the spinner owns the slot while
                    // a search is in flight).
                    : _query.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear search',
                        onPressed: _clearQuery,
                        icon: Icon(Icons.clear_rounded, color: secondaryText),
                      )
                    : null,
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        // Genre pills: flat surface, white when selected (animetsu's
        // active state), never the accent colour.
        SizedBox(
          height: 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _genres.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (BuildContext context, int index) {
              final String genre = _genres[index];
              final bool selected = genre == _genre;
              return _Pill(
                label: genre,
                selected: selected,
                surface: surface,
                onSurface: onSurface,
                secondaryText: secondaryText,
                onTap: () {
                  setState(() => _genre = genre);
                  _onFilterChanged();
                },
              );
            },
          ),
        ),
        const SizedBox(height: 10),
        // 0.2.11 filters: year / status / format pickers. Each opens
        // the premium picker; 'All' clears that filter.
        // 0.2.8: Sort joins them (animetsu's own Sort control), and a
        // Wrap keeps four buttons on one phone line instead of cutting
        // the last one off at the screen edge.
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _FilterButton(
                label: 'Sort',
                value: _sort,
                active: _sort != 'Popularity',
                surface: surface,
                onSurface: onSurface,
                secondaryText: secondaryText,
                onTap: () => _pickSort(context),
              ),
              _FilterButton(
                label: 'Year',
                value: _year == null ? 'All' : '$_year',
                active: _year != null,
                surface: surface,
                onSurface: onSurface,
                secondaryText: secondaryText,
                onTap: () => _pickYear(context),
              ),
              _FilterButton(
                label: 'Status',
                value: _status,
                active: _status != 'All',
                surface: surface,
                onSurface: onSurface,
                secondaryText: secondaryText,
                onTap: () => _pickStatus(context),
              ),
              _FilterButton(
                label: 'Format',
                value: _format,
                active: _format != 'All',
                surface: surface,
                onSurface: onSurface,
                secondaryText: secondaryText,
                onTap: () => _pickFormat(context),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // 0.2.25: recent searches — only when the query is empty
        // (the section is the search-home state). Tapping a term
        // re-runs it; X removes one term; "Clear all" empties the
        // list. Only SUBMITTED searches are recorded, never
        // keystrokes.
        if (_query.isEmpty && widget.store.recentSearches.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      'Recent searches',
                      style: TextStyle(
                        color: primaryText,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    GestureDetector(
                      onTap: () async {
                        await widget.store.clearRecentSearches();
                        if (mounted) setState(() {});
                      },
                      child: Text(
                        'Clear all',
                        style: TextStyle(
                          color: secondaryText,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                for (final String term in widget.store.recentSearches)
                  Column(
                    children: <Widget>[
                      InkWell(
                        onTap: () => _runRecentSearch(term),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.history_rounded,
                                color: secondaryText,
                                size: 18,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  term,
                                  // Result cards below show real titles
                                  // now, so tests need a stable way to
                                  // reach the recent-search row.
                                  key: ValueKey<String>(
                                    'recent-search-$term',
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: primaryText,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                              GestureDetector(
                                onTap: () async {
                                  await widget.store.removeRecentSearch(term);
                                  if (mounted) setState(() {});
                                },
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Icon(
                                    Icons.close_rounded,
                                    color: secondaryText,
                                    size: 18,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: isDark
                            ? const Color(0xFF232327)
                            : const Color(0xFFE2E2E8),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        if (_query.isNotEmpty || _filtersActive)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              '${results.length} result${results.length == 1 ? '' : 's'}'
              '${_query.isNotEmpty ? " for '$_query'" : ''}'
              '${_searching ? ' • searching AniList…' : ''}',
              style: TextStyle(color: secondaryText, fontSize: 13),
            ),
          ),
        if (_remoteFailed && _query.trim().length >= 2)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              'Couldn\'t reach AniList — showing local results.',
              style: TextStyle(color: secondaryText, fontSize: 12),
            ),
          ),
        // 0.2.13: phone-visible search diagnostic — what the last
        // AniList lookup actually returned ("ok · 12 from AniList"
        // / "failed (HTTP 403) · local only"). A dead lookup and a
        // genuine no-match must never look the same again.
        if (_query.trim().length >= 2 && !_searching)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              'AniList: ${widget.anilist.lastSearchDiagnostic?.summary ?? 'not searched yet'}',
              style: TextStyle(color: secondaryText, fontSize: 12),
            ),
          ),
        if (_query.trim().length < 2 && results.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              '${results.length} titles · $_sort',
              style: TextStyle(color: secondaryText, fontSize: 13),
            ),
          ),
        if (_query.trim().length < 2 && _browseLoading && results.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: primaryText,
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            // 0.2.34: width-driven columns (3 on a phone, more on a
            // tablet) — same poster size everywhere.
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 132,
              mainAxisSpacing: 18,
              crossAxisSpacing: 12,
              childAspectRatio: 0.56,
            ),
            itemCount: results.length,
            itemBuilder: (BuildContext context, int index) {
              final Anime anime = results[index];
              return _ResultCard(
                anime: anime,
                onTap: () {
                  // 0.2.25: acting on a search result records the
                  // search — the user found what they wanted.
                  // Typing alone never records anything.
                  if (_query.trim().length >= 2) {
                    unawaited(widget.store.addRecentSearch(_query.trim()));
                  }
                  widget.onOpenAnime(anime);
                },
              );
            },
          ),
        ),
        if (results.isEmpty && !_searching)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              'No anime found. Try another search.',
              textAlign: TextAlign.center,
              style: TextStyle(color: secondaryText, fontSize: 14),
            ),
          ),
      ],
    );
  }
}

/// animetsu pill: flat surface with grey text, or white with black bold
/// text when it is the selected one.
class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.selected,
    required this.surface,
    required this.onSurface,
    required this.secondaryText,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color surface;
  final Color onSurface;
  final Color secondaryText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? onSurface : surface,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? (onSurface == Colors.white ? Colors.black : Colors.white) : secondaryText,
            fontSize: 13.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

/// One filter pill (0.2.11): "Year · 2024" — tap opens the picker.
/// An active filter turns white with black text, like animetsu.
class _FilterButton extends StatelessWidget {
  const _FilterButton({
    required this.label,
    required this.value,
    required this.active,
    required this.surface,
    required this.onSurface,
    required this.secondaryText,
    required this.onTap,
  });

  final String label;
  final String value;
  final bool active;
  final Color surface;
  final Color onSurface;
  final Color secondaryText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color textColor = active
        ? (onSurface == Colors.white ? Colors.black : Colors.white)
        : Colors.white;
    // 0.2.8: the pills sit in a Wrap, so each one keeps its own width
    // (four share a phone line, or two lines, and none is cut off).
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: active ? onSurface : surface,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '$label · $value',
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: active ? textColor : secondaryText,
                fontSize: 13,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            Icon(
              Icons.keyboard_arrow_down_rounded,
              color: active ? textColor : secondaryText,
              size: 16,
            ),
          ],
        ),
      ),
    );
  }
}

/// animetsu's poster card: artwork, a small grey meta line, then the
/// title on two lines. No score badge, no coloured overlay.
class _ResultCard extends StatelessWidget {
  const _ResultCard({required this.anime, required this.onTap});

  final Anime anime;
  final VoidCallback onTap;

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
    if (anime.year > 0) return '$kind  •  ${anime.year}';
    return kind;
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
              child: PosterArt(anime: anime, borderRadius: 0, showTitle: false),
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
