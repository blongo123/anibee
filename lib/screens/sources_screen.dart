import 'package:flutter/material.dart';

import '../models.dart';
import '../settings_store.dart';
import '../theme.dart';

/// Sources: enable/disable providers, drag to reorder, star = preferred.
/// Miruro is preferred by default.
///
/// animetsu look (0.2.5): plain rows on black with a hairline divider —
/// no cards, no blue accent. The star is white when it is the preferred
/// provider, grey when it is not.
class SourcesScreen extends StatelessWidget {
  const SourcesScreen({super.key, required this.store});

  final SettingsStore store;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primaryText = isDark
        ? AppTheme.textPrimaryDark
        : AppTheme.textPrimaryLight;
    final Color secondaryText = isDark
        ? AppTheme.textSecondaryDark
        : AppTheme.textSecondaryLight;
    final Color divider = isDark
        ? AppTheme.dividerDark
        : AppTheme.dividerLight;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Sources'),
        backgroundColor: isDark ? Colors.black : null,
        foregroundColor: isDark ? Colors.white : null,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: ListenableBuilder(
        listenable: store,
        builder: (BuildContext context, Widget? _) {
          final List<ProviderSource> sources = store.sources;
          return Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Choose which providers to use',
                    style: TextStyle(color: secondaryText, fontSize: 13),
                  ),
                ),
              ),
              Expanded(
                child: ReorderableListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: sources.length,
                  onReorderItem: (int oldIndex, int newIndex) async {
                    final List<ProviderSource> next = List<ProviderSource>.of(
                      sources,
                    );
                    final ProviderSource moved = next.removeAt(oldIndex);
                    next.insert(newIndex, moved);
                    await store.setSources(next);
                  },
                  itemBuilder: (BuildContext context, int index) {
                    final ProviderSource source = sources[index];
                    return Container(
                      key: ValueKey<String>(source.name),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: divider)),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.drag_handle_rounded,
                            size: 20,
                            color: secondaryText,
                          ),
                          const SizedBox(width: 10),
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: isDark
                                  ? const Color(0xFF1C1C1F)
                                  : const Color(0xFFEDEDF2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              source.name[0],
                              style: TextStyle(
                                color: primaryText,
                                fontWeight: FontWeight.w800,
                                fontSize: 14,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Row(
                                  children: <Widget>[
                                    Flexible(
                                      child: Text(
                                        source.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: primaryText,
                                          fontWeight: FontWeight.w600,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                    if (source.preferred) ...<Widget>[
                                      const SizedBox(width: 6),
                                      Icon(
                                        Icons.star_rounded,
                                        color: primaryText,
                                        size: 15,
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        'Preferred',
                                        style: TextStyle(
                                          color: secondaryText,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  source.tagline,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: secondaryText,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: Icon(
                              source.preferred
                                  ? Icons.star_rounded
                                  : Icons.star_border_rounded,
                              color: source.preferred
                                  ? primaryText
                                  : secondaryText,
                              size: 22,
                            ),
                            tooltip: 'Make preferred',
                            onPressed: () =>
                                store.setPreferredServer(source.name),
                          ),
                          Switch(
                            value: source.enabled,
                            activeThumbColor: Colors.black,
                            activeTrackColor: Colors.white,
                            inactiveThumbColor: secondaryText,
                            inactiveTrackColor: isDark
                                ? const Color(0xFF2C2C31)
                                : const Color(0xFFE2E2E8),
                            onChanged: (bool value) async {
                              final List<ProviderSource> next =
                                  List<ProviderSource>.of(sources);
                              next[index] = source.copyWith(enabled: value);
                              await store.setSources(next);
                            },
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 24),
                child: Text(
                  'Drag to reorder priority',
                  style: TextStyle(color: secondaryText, fontSize: 12),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
