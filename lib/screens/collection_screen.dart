import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reicon_flutter/reicon_flutter.dart';

import '../models.dart';
import '../services/app_services.dart';
import '../settings_store.dart';
import '../theme.dart';
import '../widgets/poster.dart';
import '../widgets/reicon_icon.dart';

/// Collection: the user's anime lists — Watching, Completed, Plan to
/// Watch, Dropped and All Anime. No separate Saved list (a saved title
/// goes into one of them, default Plan to Watch), no Downloads here
/// (Settings → Downloads only), no Continue Watching row (Home only).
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

  /// Jump to the Search tab (used by the empty-state Browse button).
  final VoidCallback onBrowse;

  /// App services for the AniList pull (null in tests that only
  /// check the local lists — no pull happens then).
  final AppServices? services;

  /// Bundled catalogue + AniList-synced titles, deduped: when a
  /// synced title has the same AniList id as a catalogue entry, the
  /// synced entry wins (fresher metadata). Pure — unit-tested.
  /// (Static on the public widget, not the private State, so tests
  /// can reach it.)
  static List<Anime> mergeCatalogue(
    List<Anime> catalogue,
    List<Anime> synced,
  ) {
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

class _CollectionScreenState extends State<CollectionScreen> {
  int _tab = 0;
  bool _syncing = false;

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
    if (!store.anilistConnected && !store.malConnected) return;
    setState(() => _syncing = true);
    try {
      if (store.anilistConnected) {
        await services.pullAnilistList(store: store, force: force);
      }
      if (store.malConnected) {
        await services.pullMalList(store: store, force: force);
      }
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
      // Best-effort: never surface a sync error on the Collection tab.
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  /// The Collection tabs (0.2.32). 'all' is the whole library — every
  /// title with a status, on-hold ones included, A→Z.
  static const List<({String label, String status})> _tabs =
      <({String label, String status})>[
        (label: 'Watching', status: 'watching'),
        (label: 'Completed', status: 'finished'),
        (label: 'Plan to Watch', status: 'plan'),
        (label: 'Dropped', status: 'dropped'),
        (label: 'All Anime', status: 'all'),
      ];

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
            final List<Anime> all = catalogue
                .where((Anime a) => widget.store.statusOf(a) != null)
                .toList();
            all.sort(
              (Anime a, Anime b) =>
                  a.title.toLowerCase().compareTo(b.title.toLowerCase()),
            );
            return all;
          }
          return catalogue
              .where((Anime a) => widget.store.statusOf(a) == status)
              .toList();
        }

        final List<List<Anime>> lists = <List<Anime>>[
          for (int i = 0; i < _tabs.length; i++) inList(_tabs[i].status),
        ];
        final List<Anime> current = lists[_tab];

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
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              // Five tabs no longer fit an iPhone width: scroll the row
              // instead of truncating every label.
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: <Widget>[
                    for (int i = 0; i < _tabs.length; i++)
                      Padding(
                        padding: EdgeInsets.only(
                          right: i == _tabs.length - 1 ? 0 : 8,
                        ),
                        child: _ListTab(
                          label: '${_tabs[i].label} (${lists[i].length})',
                          selected: i == _tab,
                          onTap: () => setState(() => _tab = i),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: current.isEmpty
                  ? _EmptyList(
                      key: ValueKey<String>('empty-${_tabs[_tab].status}'),
                      tab: _tabs[_tab].status,
                      secondaryText: secondaryText,
                      onBrowse: widget.onBrowse,
                    )
                  : Padding(
                      key: ValueKey<String>('grid-${_tabs[_tab].status}'),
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
                              childAspectRatio: 0.62,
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
    required this.selected,
    required this.onTap,
  });

  final String label;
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
        child: Text(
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
      ),
    );
  }
}

class _EmptyList extends StatelessWidget {
  const _EmptyList({
    super.key,
    required this.tab,
    required this.secondaryText,
    required this.onBrowse,
  });

  final String tab;
  final Color secondaryText;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    final String icon;
    final String title;
    final String body;
    switch (tab) {
      case 'finished':
        icon = Reicon.outline.check;
        title = 'Nothing finished yet';
        body =
            'When you finish a series it lands here. '
            'You can also mark any title Finished from its page.';
      case 'plan':
        icon = Reicon.outline.bookmark;
        title = 'Nothing saved yet';
        body =
            'Tap the bookmark on any anime to add it to '
            'your Plan to Watch list.';
      case 'dropped':
        icon = Reicon.outline.bookmark;
        title = 'Nothing dropped';
        body =
            'Anime you stop watching can be marked Dropped from its page, '
            'or arrive here from your AniList / MAL list.';
      case 'all':
        icon = Reicon.outline.bookmark;
        title = 'Your library is empty';
        body =
            'Connect AniList or MyAnimeList in Settings to bring your whole '
            'list into AniBee, or save titles from Search.';
      case 'watching':
      default:
        icon = Reicon.outline.eye;
        title = 'Nothing in progress';
        body =
            'Start watching any anime and it shows up here '
            'with your progress.';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
      child: Column(
        children: <Widget>[
          ReiconIcon(icon, size: 44, color: secondaryText),
          const SizedBox(height: 16),
          Text(
            title,
            style: TextStyle(
              color: Theme.of(context).brightness == Brightness.dark
                  ? AppTheme.textPrimaryDark
                  : AppTheme.textPrimaryLight,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            body,
            textAlign: TextAlign.center,
            style: TextStyle(color: secondaryText, fontSize: 13, height: 1.5),
          ),
          const SizedBox(height: 20),
          // animetsu's white pill with black text.
          FilledButton(
            onPressed: onBrowse,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(
                horizontal: 22,
                vertical: 14,
              ),
              shape: const StadiumBorder(),
            ),
            child: const Text(
              'Browse anime',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }
}
