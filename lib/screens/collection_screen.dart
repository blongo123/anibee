import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reicon_flutter/reicon_flutter.dart';

import '../models.dart';
import '../services/app_services.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/poster.dart';
import '../widgets/reicon_icon.dart';

/// Collection: the user's anime lists, in animetsu's order — All,
/// Planning, Watching, On hold, Dropped, Finished, Rewatching — with a
/// "Sort by" control beside the pills and a plain "Nothing here yet :("
/// empty state. No separate Saved list (a saved title goes into one of
/// them, default Planning), no Downloads here (Settings → Downloads
/// only), no Continue Watching row (Home only).
///
/// 0.2.11: the grid is the bundled catalogue PLUS titles pulled
/// from the user's AniList list — synced titles are not in the
/// catalogue, so without the merge a pulled list would be invisible.
///
/// 0.2.32: the WHOLE AniList and MAL libraries are pulled (every
/// status, not just the three active lists), so Collection shows the
/// user's real collection instead of the 39 bundled titles. A title
/// that is only on MAL is listed too; where both services have it,
/// AniList's placement wins. The pull runs when the tab opens
/// (throttled to once per 15 minutes inside the services) and on the
/// refresh button.
///
/// 0.2.6: the tab row is the site's seven lists, bare labels (no
/// "(count)" suffix), plus "Sort by" — Recently added, Title A–Z,
/// Score or Year. "On hold" is the stored 'paused' status (AniList's
/// PAUSED / MAL's on_hold) and "Rewatching" is 'repeating'.
class CollectionScreen extends StatefulWidget {
  const CollectionScreen({
    super.key,
    required this.store,
    required this.onOpenAnime,
    required this.onBrowse,
    this.services,
  });

  final SettingsStore store;
  final ValueChanged<Anime> onOpenAnime;

  /// Jump to the Search tab. Kept in the API for the shell; the site's
  /// My List page has no Browse button, so the empty state no longer
  /// uses it.
  final VoidCallback onBrowse;

  /// App services for the AniList pull (null in tests that only
  /// check the local lists — no pull happens then).
  final AppServices? services;

  /// Bundled catalogue + AniList-synced titles, deduped: when a
  /// synced title has the same AniList id as a catalogue entry, the
  /// synced entry wins (fresher metadata). Pure — unit-tested.
  /// (Static on the public widget, not the private State, so tests
  /// can reach it.)
  static List<Anime> mergeCatalogue(List<Anime> catalogue, List<Anime> synced) {
    final Map<int, Anime> byAnilistId = <int, Anime>{};
    final List<Anime> out = <Anime>[];
    for (final Anime a in catalogue) {
      out.add(a);
      if (a.anilistId != null) byAnilistId[a.anilistId!] = a;
    }
    for (final Anime s in synced) {
      final int? id = s.anilistId;
      if (id != null && byAnilistId.containsKey(id)) {
        final int index = out.indexOf(byAnilistId[id]!);
        out[index] = s;
      } else if (!out.any((Anime a) => a.id == s.id)) {
        out.add(s);
      }
    }
    return out;
  }

  @override
  State<CollectionScreen> createState() => _CollectionScreenState();
}

/// The sort choices behind "Sort by".
enum _SortChoice {
  recent('Recently added'),
  title('Title A–Z'),
  score('Score'),
  year('Year');

  const _SortChoice(this.label);

  final String label;
}

class _CollectionScreenState extends State<CollectionScreen> {
  int _tab = 0;
  bool _syncing = false;

  /// 0.2.20: the one automatic retry after a failed pull.
  bool _retried = false;
  _SortChoice _sort = _SortChoice.recent;

  /// 0.2.16: the funnel beside "Sort by" opens the site's filter
  /// sheet — Format, Status, Country, Genre and Year. Nothing is
  /// picked at the start (= the whole list), and only the values the
  /// library actually holds are offered.
  _Filters _filters = const _Filters();

  /// 0.2.14: the small arrow beside "Sort by" flips the order, like the
  /// site's own direction button.
  bool _descending = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _pullLists());
  }

  /// Pull both lists into Collection (best-effort, silent — a failed
  /// pull leaves the local lists untouched). AniList runs first and
  /// wins for the titles it has; MAL then fills in everything that is
  /// only on the MAL list.
  Future<void> _pullLists({bool force = false}) async {
    final AppServices? services = widget.services;
    final SettingsStore store = widget.store;
    if (services == null || _syncing) return;
    setState(() => _syncing = true);
    try {
      if (store.anilistConnected) {
        await services.pullAnilistList(store: store, force: force);
      }
      if (store.malConnected) {
        await services.pullMalList(store: store, force: force);
      }
      // 0.2.17: Format / Status / Country for titles whose list entry
      // has them blank (all MAL-synced titles lack the country; the
      // bundled catalogue lacks format and status). Without it the
      // filter sheet could only offer Genre and Year. Silent and only
      // runs while something is missing.
      // 0.2.20: in the background. It is a second round trip after the
      // two list pulls, and the grid was held behind it — the list is
      // readable without those three filter values.
      unawaited(services.enrichLibrary(store));
      // Push half (0.2.32): everything AniBee itself holds — a title
      // added here, a move to Dropped, a finished episode — goes back
      // out to AniList and MAL. Runs in the background so the grid is
      // never held up by it; a round is capped in the service and the
      // rest continue on the next sync.
      unawaited(services.pushLocalLists(store: store));
      // List thumbnails (0.2.33): a real frame from the episode the
      // user is on, so the card shows the episode itself. Batched,
      // cached, best-effort — the cover art stays until it lands.
      unawaited(services.refreshCollectionStills(store: store));
    } catch (_) {
      // 0.2.20: a pull that failed used to leave the list short until
      // the 15 minute window expired — the "I had to reopen the app
      // several times" report. One quiet retry covers a bad moment.
      if (mounted && !_retried) {
        _retried = true;
        Timer(const Duration(seconds: 3), () {
          if (mounted) unawaited(_pullLists(force: true));
        });
      }
      // Best-effort: never surface a sync error on the Collection tab.
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  /// The Collection tabs, in animetsu's order. 'all' is the whole
  /// library — every title with a status. 'paused' is On hold and
  /// 'repeating' is Rewatching, the same status values the AniList /
  /// MAL pull writes.
  /// 0.2.14: every pill carries the little icon animetsu draws in it
  /// (list, bookmark, play, pause, cross, tick, repeat).
  static final List<({String label, String status, String icon})> _tabs =
      <({String label, String status, String icon})>[
        (label: 'All', status: 'all', icon: Reicon.outline.list),
        (label: 'Planning', status: 'plan', icon: Reicon.outline.bookmark),
        (label: 'Watching', status: 'watching', icon: Reicon.outline.play),
        (label: 'On hold', status: 'paused', icon: Reicon.outline.pause),
        (label: 'Dropped', status: 'dropped', icon: Reicon.outline.closeCircle),
        (label: 'Finished', status: 'finished', icon: Reicon.outline.check),
        (label: 'Rewatching', status: 'repeating', icon: Reicon.outline.repeat),
      ];


  /// Apply the chosen order to one list. "Recently added" has no
  /// stored timestamp: the merged catalogue keeps insertion order
  /// (bundled titles first, then synced titles in the order the
  /// services added them), so the END of that list is the newest.
  List<Anime> _sorted(List<Anime> items, List<Anime> catalogue) {
    final List<Anime> out = List<Anime>.of(items);
    switch (_sort) {
      case _SortChoice.title:
        out.sort(
          (Anime a, Anime b) =>
              a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
        break;
      case _SortChoice.score:
        out.sort((Anime a, Anime b) => b.rating.compareTo(a.rating));
        break;
      case _SortChoice.year:
        out.sort((Anime a, Anime b) => b.year.compareTo(a.year));
        break;
      case _SortChoice.recent:
        out.sort(
          (Anime a, Anime b) =>
              catalogue.indexOf(b).compareTo(catalogue.indexOf(a)),
        );
        break;
    }
    // 0.2.14: the direction button beside "Sort by" flips the order.
    return _descending ? out : out.reversed.toList();
  }

  /// 0.2.16: the funnel opens animetsu's filter sheet. Taps apply to
  /// the grid at once, so the sheet can stay open while the list
  /// behind it changes.
  Future<void> _openFilter(List<Anime> library) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) => _FilterSheet(
        library: library,
        initial: _filters,
        onChanged: (_Filters next) {
          if (mounted) setState(() => _filters = next);
        },
      ),
    );
  }

  /// 'TV' → 'TV Show', the label animetsu prints.
  static String _formatLabel(String raw) {
    switch (raw) {
      case 'TV':
        return 'TV Show';
      case 'TV_SHORT':
        return 'TV Short';
      case 'MOVIE':
        return 'Movie';
      case 'ONA':
        return 'ONA';
      case 'OVA':
        return 'OVA';
      case 'SPECIAL':
        return 'Special';
      case 'MUSIC':
        return 'Music';
      default:
        return raw;
    }
  }

  Future<void> _pickSort() async {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final _SortChoice? picked = await showModalBottomSheet<_SortChoice>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        final Color surface = isDark ? const Color(0xFF1C1C1F) : Colors.white;
        final Color text = isDark
            ? AppTheme.textPrimaryDark
            : AppTheme.textPrimaryLight;
        final Color grey = isDark
            ? AppTheme.textSecondaryDark
            : AppTheme.textSecondaryLight;
        return SafeArea(
          top: false,
          child: Container(
            margin: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Row(
                    children: <Widget>[
                      Text(
                        'Sort by',
                        style: TextStyle(
                          color: text,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                for (final _SortChoice choice in _SortChoice.values)
                  InkWell(
                    onTap: () => Navigator.of(context).pop(choice),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              choice.label,
                              style: TextStyle(
                                color: choice == _sort ? text : grey,
                                fontSize: 14,
                                fontWeight: choice == _sort
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                          if (choice == _sort)
                            Icon(Icons.check_rounded, size: 18, color: text),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        );
      },
    );
    if (picked != null && mounted) setState(() => _sort = picked);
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

    return ListenableBuilder(
      listenable: widget.store,
      builder: (BuildContext context, Widget? _) {
        final List<Anime> catalogue = CollectionScreen.mergeCatalogue(
          mockCatalogue(),
          widget.store.syncedAnimeList,
        );
        List<Anime> inList(String status) {
          if (status == 'all') {
            return catalogue
                .where((Anime a) => widget.store.statusOf(a) != null)
                .toList();
          }
          return catalogue
              .where((Anime a) => widget.store.statusOf(a) == status)
              .toList();
        }

        // The whole library (what the filter sheet offers and counts),
        // then the tab's list, then the filters, then the order.
        final List<Anime> library = inList('all');
        final List<Anime> base = inList(_tabs[_tab].status);
        final List<Anime> current = _sorted(_filters.apply(base), catalogue);

        return ListView(
          padding: const EdgeInsets.only(bottom: 110),
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 56, 16, 12),
              child: Row(
                children: <Widget>[
                  Text(
                    'My List',
                    style: TextStyle(
                      color: primaryText,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                    ),
                  ),
                  const Spacer(),
                  if (widget.store.anilistConnected ||
                      widget.store.malConnected)
                    _syncing
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : IconButton(
                            icon: Icon(
                              Icons.sync_rounded,
                              color: secondaryText,
                            ),
                            tooltip: 'Sync from AniList / MyAnimeList',
                            onPressed: () => _pullLists(force: true),
                          ),
                ],
              ),
            ),
            // 0.2.14: the pills alone across the width, each with its
            // little icon, like the site.
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: _tabs.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (BuildContext context, int i) {
                  return _ListTab(
                    label: _tabs[i].label,
                    icon: _tabs[i].icon,
                    selected: i == _tab,
                    onTap: () => setState(() => _tab = i),
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
            // The funnel, "Sort by" and the direction arrow, ended to
            // the right — animetsu's second row of controls.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  _IconPill(
                    icon: Reicon.outline.filter,
                    tooltip: 'Filter',
                    active: !_filters.isEmpty,
                    onTap: () => _openFilter(library),
                  ),
                  const SizedBox(width: 8),
                  _SortPill(label: _sort.label, onTap: _pickSort),
                  const SizedBox(width: 8),
                  _IconPill(
                    icon: _descending
                        ? Reicon.outline.arrowDown
                        : Reicon.outline.arrowUp,
                    tooltip: _descending
                        ? 'Newest first — tap for oldest first'
                        : 'Oldest first — tap for newest first',
                    onTap: () => setState(() => _descending = !_descending),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: current.isEmpty
                  ? _EmptyList(
                      key: ValueKey<String>('empty-${_tabs[_tab].status}'),
                      tab: _tabs[_tab].status,
                      filtered: !_filters.isEmpty && base.isNotEmpty,
                      secondaryText: secondaryText,
                      primaryText: primaryText,
                    )
                  : Padding(
                      key: ValueKey<String>(
                        'grid-${_tabs[_tab].status}-${_sort.name}',
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        // 0.2.34: the poster WIDTH drives the column
                        // count — a phone keeps 3, an iPad gets 5–7,
                        // instead of three giant posters per row.
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 132,
                              mainAxisSpacing: 16,
                              crossAxisSpacing: 12,
                              // 0.2.7: the cell is tall enough for the art
                              // AND the two lines of title under it, so a
                              // row can never sit on the row below.
                              childAspectRatio: 0.56,
                            ),
                        itemCount: current.length,
                        itemBuilder: (BuildContext context, int index) {
                          final Anime anime = current[index];
                          // 0.2.33: a LIST card is thumbnail + name
                          // only — no "Ep N • Mmin left" line and no
                          // progress bar (that belongs to Continue
                          // Watching). The artwork is a still from the
                          // episode the user is on when one is cached.
                          return PosterCard(
                            anime: anime,
                            width: double.infinity,
                            showProgress: false,
                            stillUrl: widget.store.stillForProgress(anime),
                            onTap: () => widget.onOpenAnime(anime),
                          );
                        },
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// animetsu pill: the selected list is a white pill with black text,
/// the others are flat #1C1C1F with grey text.
class _ListTab extends StatelessWidget {
  const _ListTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;

  /// Reicon path data drawn before the label (0.2.14).
  final String icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? Colors.white
              : (isDark ? const Color(0xFF1C1C1F) : const Color(0xFFEDEDF2)),
          borderRadius: BorderRadius.circular(999),
        ),
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ReiconIcon(
              icon,
              size: 15,
              color: selected
                  ? Colors.black
                  : (isDark
                        ? AppTheme.textSecondaryDark
                        : AppTheme.textSecondaryLight),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: selected
                    ? Colors.black
                    : (isDark
                          ? AppTheme.textSecondaryDark
                          : AppTheme.textSecondaryLight),
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 0.2.14: a square control pill (funnel, sort direction) beside
/// "Sort by" — the site's two icon buttons.
class _IconPill extends StatelessWidget {
  const _IconPill({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final String icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color fg = active
        ? (isDark ? Colors.black : Colors.white)
        : (isDark
              ? AppTheme.textSecondaryDark
              : AppTheme.textSecondaryLight);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          width: 38,
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? (isDark ? Colors.white : Colors.black)
                : (isDark ? const Color(0xFF1C1C1F) : const Color(0xFFEDEDF2)),
            borderRadius: BorderRadius.circular(999),
          ),
          child: ReiconIcon(icon, size: 17, color: fg),
        ),
      ),
    );
  }
}

/// "Sort by" — the same flat pill, quieter: no white fill even when a
/// non-default order is active, just a chevron, exactly like the site's
/// control beside the list pills.
class _SortPill extends StatelessWidget {
  const _SortPill({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      button: true,
      label: 'Sort by, currently $label',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1C1C1F) : const Color(0xFFEDEDF2),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Sort by',
                style: TextStyle(
                  color: isDark
                      ? AppTheme.textSecondaryDark
                      : AppTheme.textSecondaryLight,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.expand_more_rounded,
                size: 17,
                color: isDark
                    ? AppTheme.textSecondaryDark
                    : AppTheme.textSecondaryLight,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The site's empty state: one grey line, no artwork and no button.
class _EmptyList extends StatelessWidget {
  const _EmptyList({
    super.key,
    required this.tab,
    required this.secondaryText,
    required this.primaryText,
    this.filtered = false,
  });

  final String tab;
  final Color secondaryText;
  final Color primaryText;

  /// The list has titles, but the format filter hides them all
  /// (0.2.14).
  final bool filtered;

  @override
  Widget build(BuildContext context) {
    final String body;
    if (filtered) {
      body = 'No title in this list matches these filters. Tap the '
          'funnel to clear them.';
    } else {
      body = _bodyFor(tab);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 56),
      child: Column(
        children: <Widget>[
          Text(
            'Nothing here yet :(',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: primaryText,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            body,
            textAlign: TextAlign.center,
            style: TextStyle(color: secondaryText, fontSize: 13, height: 1.5),
          ),
        ],
      ),
    );
  }

  static String _bodyFor(String tab) {
    switch (tab) {
      case 'finished':
        return 'Finish a series and it lands here.';
      case 'plan':
        return 'Titles you save for later show up here.';
      case 'dropped':
        return 'Titles you drop show up here.';
      case 'paused':
        return 'Pause a series and it waits here.';
      case 'repeating':
        return 'Titles you rewatch show up here.';
      case 'all':
        return 'Connect AniList or MyAnimeList, or save a title, to fill it.';
      case 'watching':
      default:
        return 'Start watching a title and it lands here.';
    }
  }
}

/// One axis of the filter sheet.
enum _FilterKind { format, status, country, genre, year }

/// 0.2.16: what the funnel holds. Empty sets = nothing picked = the
/// whole list, which is how the sheet opens. Every axis is a set, so a
/// user can pick TV Show and Movie together.
class _Filters {
  const _Filters({
    this.formats = const <String>{},
    this.statuses = const <String>{},
    this.countries = const <String>{},
    this.genres = const <String>{},
    this.years = const <String>{},
  });

  final Set<String> formats;
  final Set<String> statuses;
  final Set<String> countries;
  final Set<String> genres;
  final Set<String> years;

  bool get isEmpty =>
      formats.isEmpty &&
      statuses.isEmpty &&
      countries.isEmpty &&
      genres.isEmpty &&
      years.isEmpty;

  Set<String> forKind(_FilterKind kind) {
    switch (kind) {
      case _FilterKind.format:
        return formats;
      case _FilterKind.status:
        return statuses;
      case _FilterKind.country:
        return countries;
      case _FilterKind.genre:
        return genres;
      case _FilterKind.year:
        return years;
    }
  }

  /// A copy with one value flipped on or off. Pure.
  _Filters withToggled(_FilterKind kind, String value) {
    final Set<String> next = Set<String>.of(forKind(kind));
    if (!next.remove(value)) next.add(value);
    return _Filters(
      formats: kind == _FilterKind.format ? next : formats,
      statuses: kind == _FilterKind.status ? next : statuses,
      countries: kind == _FilterKind.country ? next : countries,
      genres: kind == _FilterKind.genre ? next : genres,
      years: kind == _FilterKind.year ? next : years,
    );
  }

  /// Every picked axis must match: Format TV + Status Finished = the
  /// finished TV shows only. Nothing picked = the list unchanged.
  List<Anime> apply(List<Anime> items) {
    if (isEmpty) return items;
    return items.where((Anime a) {
      if (formats.isNotEmpty && !formats.contains(a.format ?? '')) return false;
      if (statuses.isNotEmpty && !statuses.contains(a.status ?? '')) {
        return false;
      }
      if (countries.isNotEmpty && !countries.contains(a.country)) return false;
      if (genres.isNotEmpty && !a.genres.any(genres.contains)) return false;
      if (years.isNotEmpty && !years.contains(a.year.toString())) return false;
      return true;
    }).toList();
  }
}

/// One row in the sheet: the stored value, the label the user reads and
/// how many titles in the library carry it.
class _FilterOption {
  const _FilterOption(this.value, this.label, this.count);

  final String value;
  final String label;
  final int count;
}

class _FilterSection {
  const _FilterSection(this.kind, this.title, this.options);

  final _FilterKind kind;
  final String title;
  final List<_FilterOption> options;
}

/// The site's filter sheet: Format, Status, Country, Genre and Year as
/// collapsible blocks, each option with its count. An axis with no
/// value in the library is left out completely, so a list with no OVA
/// never offers OVA. Taps apply at once — the sheet stays open.
class _FilterSheet extends StatefulWidget {
  const _FilterSheet({
    required this.library,
    required this.initial,
    required this.onChanged,
  });

  final List<Anime> library;
  final _Filters initial;
  final ValueChanged<_Filters> onChanged;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late _Filters _filters = widget.initial;
  final Set<_FilterKind> _closed = <_FilterKind>{};

  String _countryLabel(String code) {
    switch (code) {
      case 'JP':
        return 'Japan';
      case 'CN':
        return 'China';
      case 'KR':
        return 'South Korea';
      case 'TW':
        return 'Taiwan';
      case 'US':
        return 'United States';
      default:
        return code;
    }
  }

  /// Every value of one axis that the library holds, with its count,
  /// most common first.
  List<_FilterOption> _tally(
    Iterable<String> Function(Anime) values,
    String Function(String) label,
  ) {
    final Map<String, int> counts = <String, int>{};
    for (final Anime a in widget.library) {
      for (final String v in values(a)) {
        if (v.isEmpty) continue;
        counts[v] = (counts[v] ?? 0) + 1;
      }
    }
    final List<String> keys = counts.keys.toList()
      ..sort((String a, String b) {
        final int byCount = counts[b]!.compareTo(counts[a]!);
        if (byCount != 0) return byCount;
        return label(a).toLowerCase().compareTo(label(b).toLowerCase());
      });
    return <_FilterOption>[
      for (final String k in keys) _FilterOption(k, label(k), counts[k]!),
    ];
  }

  List<_FilterSection> _sections() {
    final List<_FilterOption> formats = _tally(
      (Anime a) => <String>[a.format ?? ''],
      _CollectionScreenState._formatLabel,
    );
    // The two states the user asked for: Finished and Airing.
    final List<_FilterOption> statuses = _tally(
      (Anime a) {
        if (a.status == 'FINISHED') return <String>['FINISHED'];
        if (a.status == 'RELEASING') return <String>['RELEASING'];
        return const <String>[];
      },
      (String s) => s == 'FINISHED' ? 'Finished' : 'Airing',
    );
    final List<_FilterOption> countries = _tally(
      (Anime a) => <String>[a.country],
      _countryLabel,
    );
    final List<_FilterOption> genres = _tally(
      (Anime a) => a.genres,
      (String g) => g,
    );
    final List<_FilterOption> years = _tally(
      (Anime a) => a.year > 0 ? <String>['${a.year}'] : const <String>[],
      (String y) => y,
    )..sort((_FilterOption a, _FilterOption b) => b.value.compareTo(a.value));
    return <_FilterSection>[
      _FilterSection(_FilterKind.format, 'Format', formats),
      _FilterSection(_FilterKind.status, 'Status', statuses),
      _FilterSection(_FilterKind.country, 'Country', countries),
      _FilterSection(_FilterKind.genre, 'Genre', genres),
      _FilterSection(_FilterKind.year, 'Year', years),
    ];
  }

  void _toggle(_FilterKind kind, String value) {
    final _Filters next = _filters.withToggled(kind, value);
    setState(() => _filters = next);
    widget.onChanged(next);
  }

  void _clear() {
    setState(() => _filters = const _Filters());
    widget.onChanged(_filters);
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color surface = isDark ? const Color(0xFF1C1C1F) : Colors.white;
    final Color box = isDark ? const Color(0xFF2C2C31) : const Color(0xFFEDEDF2);
    final Color text = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color grey = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(20),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(height: 8),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: isDark ? Colors.white24 : Colors.black26,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
              child: Row(
                children: <Widget>[
                  Text(
                    'Filters',
                    style: TextStyle(
                      color: text,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  if (!_filters.isEmpty)
                    TextButton(
                      onPressed: _clear,
                      child: const Text('Clear all'),
                    ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                children: <Widget>[
                  for (final _FilterSection s in _sections())
                    if (s.options.isNotEmpty)
                      _section(s, box, text, grey),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(
    _FilterSection s,
    Color box,
    Color text,
    Color grey,
  ) {
    final bool open = !_closed.contains(s.kind);
    final Set<String> picked = _filters.forKind(s.kind);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          InkWell(
            onTap: () => setState(() {
              if (open) {
                _closed.add(s.kind);
              } else {
                _closed.remove(s.kind);
              }
            }),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              decoration: BoxDecoration(
                color: box,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      s.title,
                      style: TextStyle(
                        color: text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Icon(
                    open
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 20,
                    color: grey,
                  ),
                ],
              ),
            ),
          ),
          if (open)
            for (final _FilterOption o in s.options)
              InkWell(
                onTap: () => _toggle(s.kind, o.value),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          o.label,
                          style: TextStyle(
                            color: picked.contains(o.value) ? text : grey,
                            fontSize: 14.5,
                            fontWeight: picked.contains(o.value)
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                      Text(
                        '${o.count}',
                        style: TextStyle(
                          color: picked.contains(o.value) ? text : grey,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}
