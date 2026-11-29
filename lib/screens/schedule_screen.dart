import 'package:flutter/material.dart';

import '../models.dart';
import '../services/anilist_service.dart';
import '../services/schedule_service.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/ui_kit.dart';

/// SCHEDULE (0.2.39) — "what airs when": seven day chips, then the
/// day's episodes on a time rail, soonest first. The first entry that
/// has not aired yet carries the "Airing next!" pill.
class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({
    super.key,
    required this.anilist,
    required this.onOpenAnime,
    this.service,
  });

  final AniListService anilist;
  final void Function(Anime anime) onOpenAnime;

  /// Injected in tests.
  final ScheduleService? service;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  late final ScheduleService _service =
      widget.service ?? ScheduleService(anilist: widget.anilist);
  final DateTime _today = DateTime.now();
  int _day = 0;
  List<ScheduleEpisode> _all = <ScheduleEpisode>[];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    final List<ScheduleEpisode> entries = await _service.fetchWeek();
    if (!mounted) return;
    setState(() {
      _all = entries;
      _loading = false;
      _failed = entries.isEmpty;
    });
  }

  DateTime get _dayDate =>
      DateTime(_today.year, _today.month, _today.day).add(Duration(days: _day));

  List<ScheduleEpisode> get _dayEntries => scheduleForDay(_all, _dayDate);

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    final Color accent = Theme.of(context).colorScheme.primary;
    final List<ScheduleEpisode> entries = _dayEntries;
    final DateTime now = DateTime.now();
    ScheduleEpisode? next;
    for (final ScheduleEpisode e in entries) {
      if (e.airingAt.isAfter(now)) {
        next = e;
        break;
      }
    }

    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ContentFrame(
          maxWidth: 900,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
                child: Row(
                  children: <Widget>[
                    IconButton(
                      icon: Icon(Icons.arrow_back_rounded, color: primary),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: Icon(
                        Icons.refresh_rounded,
                        color: secondary,
                        size: 22,
                      ),
                      tooltip: 'Refresh',
                      onPressed: _load,
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Text(
                  'Estimated Schedule',
                  style: TextStyle(
                    color: primary,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                child: Text(
                  '(${_gmtOffset()} ) ${_stamp(now)}',
                  style: TextStyle(color: secondary, fontSize: 13.5),
                ),
              ),
              // Day chips: today + 6.
              SizedBox(
                height: 62,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: 7,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (BuildContext context, int index) {
                    final DateTime date = DateTime(
                      _today.year,
                      _today.month,
                      _today.day,
                    ).add(Duration(days: index));
                    final bool selected = index == _day;
                    return InkWell(
                      onTap: () => setState(() => _day = index),
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        width: 78,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected ? primary : UiColors.of(context).card,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Text(
                              _weekday(date),
                              style: TextStyle(
                                color: selected ? AppTheme.bgDark : primary,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${_month(date)} ${date.day}',
                              style: TextStyle(
                                color: selected
                                    ? AppTheme.bgDark.withValues(alpha: 0.7)
                                    : secondary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _loading
                    ? Center(
                        child: CircularProgressIndicator(color: accent),
                      )
                    : RefreshIndicator(
                        color: accent,
                        onRefresh: _load,
                        child: entries.isEmpty
                            ? ListView(
                                children: <Widget>[
                                  const SizedBox(height: 90),
                                  Center(
                                    child: Text(
                                      _failed
                                          ? 'Could not load the schedule — pull down to retry.'
                                          : 'Nothing scheduled for this day.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: secondary,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.only(
                                  bottom: 120,
                                  top: 4,
                                ),
                                itemCount: entries.length,
                                itemBuilder: (BuildContext context, int index) {
                                  final ScheduleEpisode entry = entries[index];
                                  final bool firstOfHour =
                                      index == 0 ||
                                      entries[index - 1].airingAt.hour !=
                                          entry.airingAt.hour;
                                  return _ScheduleRow(
                                    entry: entry,
                                    showTime: firstOfHour,
                                    airingNext: next?.anilistId ==
                                            entry.anilistId &&
                                        next?.episode == entry.episode,
                                    aired: !entry.airingAt.isAfter(now),
                                    accent: accent,
                                    onTap: () => widget.onOpenAnime(
                                      entry.asAnime(),
                                    ),
                                  );
                                },
                              ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _weekday(DateTime d) => const <String>[
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ][d.weekday - 1];

  static String _month(DateTime d) => const <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ][d.month - 1];

  static String _stamp(DateTime d) {
    final String h = d.hour.toString().padLeft(2, '0');
    final String m = d.minute.toString().padLeft(2, '0');
    final String s = d.second.toString().padLeft(2, '0');
    return '${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}/'
        '${d.year},  $h:$m:$s ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  /// "(GMT-05:00)" for the device's current zone.
  static String _gmtOffset() {
    final Duration off = DateTime.now().timeZoneOffset;
    final String sign = off.isNegative ? '-' : '+';
    final Duration abs = off.abs();
    final String h = abs.inHours.toString().padLeft(2, '0');
    final String m = (abs.inMinutes % 60).toString().padLeft(2, '0');
    return 'GMT$sign$h:$m';
  }
}

class _ScheduleRow extends StatelessWidget {
  const _ScheduleRow({
    required this.entry,
    required this.showTime,
    required this.airingNext,
    required this.aired,
    required this.accent,
    required this.onTap,
  });

  final ScheduleEpisode entry;
  final bool showTime;
  final bool airingNext;
  final bool aired;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color primary =
        isDark ? AppTheme.textPrimaryDark : AppTheme.textPrimaryLight;
    final Color secondary =
        isDark ? AppTheme.textSecondaryDark : AppTheme.textSecondaryLight;
    const double railWidth = 64;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            width: railWidth,
            child: Column(
              children: <Widget>[
                if (showTime) ...<Widget>[
                  const SizedBox(height: 14),
                  Text(
                    entry.timeLabel,
                    style: TextStyle(
                      color: primary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ),
          // The rail itself.
          Container(
            width: 2,
            color: isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.08),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10, right: 16),
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(14),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: UiColors.of(context).card,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        children: <Widget>[
                          SizedBox(
                            width: 80,
                            height: 58,
                            child: NetImage(url: entry.coverUrl, radius: 10),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  entry.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: aired
                                        ? secondary
                                        : primary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    height: 1.25,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Ep ${entry.episode} airing at '
                                  '${entry.timeLabel}',
                                  style: TextStyle(
                                    color: secondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (airingNext)
                      Positioned(
                        top: -8,
                        right: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFC24B),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Text(
                            'Airing next!',
                            style: TextStyle(
                              color: Color(0xFF2A1B00),
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
