import 'dart:async';

import 'package:flutter/material.dart';

import '../models.dart';
import '../services/airing_format.dart';
import '../services/anilist_service.dart';
import '../services/schedule_service.dart';
import '../theme.dart';
import '../widgets/adaptive.dart';
import '../widgets/ui_kit.dart';

/// SCHEDULE (0.2.39, animetsu look 0.2.5) — "what airs when": a strip of
/// day pills, then the day's episodes as flat cards, soonest first. The
/// first entry that has not aired yet carries the "Airing next!" pill.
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

  /// 0.2.6: the site puts a live clock beside the timezone
  /// ("(GMT-05:00) 12/10/2026, 12:49:01 PM"), so this ticks once a
  /// second and the header repaints with it.
  DateTime _clock = DateTime.now();
  Timer? _clockTimer;

  /// The day strip covers three weeks, like animetsu's own rail.
  static const int _days = 21;

  @override
  void initState() {
    super.initState();
    _load();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (Timer _) {
      if (!mounted) return;
      setState(() => _clock = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    final DateTime start = DateTime(_today.year, _today.month, _today.day);
    // 21 days of real airing data, so every pill in the strip has an
    // honest answer instead of an empty placeholder day. The first week
    // paints on its own (fast first look), then the rest fills in.
    final List<ScheduleEpisode> week = await _service.fetch(
      from: start,
      to: start.add(const Duration(days: 7)),
      pages: 14,
    );
    if (!mounted) return;
    setState(() {
      _all = week;
      _loading = false;
      _failed = week.isEmpty;
    });
    final List<ScheduleEpisode> rest = await _service.fetch(
      from: start.add(const Duration(days: 7)),
      to: start.add(const Duration(days: _days)),
      pages: (_days - 7) * 2,
    );
    if (!mounted || rest.isEmpty) return;
    setState(() => _all = <ScheduleEpisode>[...week, ...rest]);
  }

  DateTime get _dayDate =>
      DateTime(_today.year, _today.month, _today.day).add(Duration(days: _day));

  List<ScheduleEpisode> get _dayEntries => scheduleForDay(_all, _dayDate);

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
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
              // Top bar: title left, refresh right. Flat, no card.
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
                child: Row(
                  children: <Widget>[
                    if (Navigator.of(context).canPop())
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: InkResponse(
                          onTap: () => Navigator.of(context).maybePop(),
                          radius: 22,
                          child: Icon(
                            Icons.arrow_back_rounded,
                            color: c.primary,
                            size: 22,
                          ),
                        ),
                      ),
                    Text(
                      'Schedule',
                      style: TextStyle(
                        color: c.primary,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: Icon(
                        Icons.refresh_rounded,
                        color: c.secondary,
                        size: 22,
                      ),
                      tooltip: 'Refresh',
                      onPressed: _load,
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
                child: Text(
                  'Estimated Schedule',
                  style: TextStyle(
                    color: c.primary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 3, 16, 12),
                child: Text(
                  '(${_gmtOffset()}) ${_stamp(_clock)}',
                  style: TextStyle(color: c.secondary, fontSize: 12.5),
                ),
              ),
              // Day pills: three weeks from today, sideways like
              // animetsu's date strip — weekday over the date.
              SizedBox(
                height: 58,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: _days,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (BuildContext context, int index) {
                    final DateTime date = DateTime(
                      _today.year,
                      _today.month,
                      _today.day,
                    ).add(Duration(days: index));
                    final bool selected = index == _day;
                    return GestureDetector(
                      onTap: () => setState(() => _day = index),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        width: 66,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected ? c.primary : c.card,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Text(
                              _weekday(date),
                              style: TextStyle(
                                color: selected
                                    ? (c.isDark
                                          ? AppTheme.bgDark
                                          : Colors.white)
                                    : c.primary,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${_month(date)} ${date.day}',
                              style: TextStyle(
                                color: selected
                                    ? (c.isDark
                                              ? AppTheme.bgDark
                                              : Colors.white)
                                          .withValues(alpha: 0.65)
                                    : c.secondary,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: _loading
                    ? Center(
                        child: CircularProgressIndicator(color: c.primary),
                      )
                    : RefreshIndicator(
                        color: c.primary,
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
                                        color: c.secondary,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                  if (_failed) ...<Widget>[
                                    const SizedBox(height: 16),
                                    Center(
                                      child: GestureDetector(
                                        onTap: _load,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 22,
                                            vertical: 11,
                                          ),
                                          decoration: BoxDecoration(
                                            color: c.primary,
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                          ),
                                          child: Text(
                                            'Try again',
                                            style: TextStyle(
                                              color: c.isDark
                                                  ? AppTheme.bgDark
                                                  : Colors.white,
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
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
                                  // One bold header per distinct time (to
                                  // the minute), like the site's rail.
                                  final bool firstOfHour =
                                      index == 0 ||
                                      entries[index - 1].airingAt.hour !=
                                          entry.airingAt.hour ||
                                      entries[index - 1].airingAt.minute !=
                                          entry.airingAt.minute;
                                  return _ScheduleCard(
                                    entry: entry,
                                    showHour: firstOfHour,
                                    airingNext:
                                        next?.anilistId == entry.anilistId &&
                                        next?.episode == entry.episode,
                                    aired: !entry.airingAt.isAfter(now),
                                    now: now,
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

  /// "12/10/2026, 12:49:01 PM" — the site's clock format.
  static String _stamp(DateTime d) {
    final int h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final String h = h12.toString().padLeft(2, '0');
    final String m = d.minute.toString().padLeft(2, '0');
    final String s = d.second.toString().padLeft(2, '0');
    return '${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}/'
        '${d.year}, $h:$m:$s ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  /// "02:00 PM" — the air-time half of an entry's line.
  static String _clock12(DateTime d) {
    final int h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final String m = d.minute.toString().padLeft(2, '0');
    final String h = h12.toString().padLeft(2, '0');
    return '$h:$m ${d.hour < 12 ? 'AM' : 'PM'}';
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

/// One airing entry as a flat animetsu card: small poster, title, the
/// episode and time in grey, and a green countdown while it is to come.
class _ScheduleCard extends StatelessWidget {
  const _ScheduleCard({
    required this.entry,
    required this.showHour,
    required this.airingNext,
    required this.aired,
    required this.now,
    required this.onTap,
  });

  final ScheduleEpisode entry;
  final bool showHour;
  final bool airingNext;
  final bool aired;
  final DateTime now;
  final VoidCallback onTap;

  static const Color _green = Color(0xFF4ADE80);

  @override
  Widget build(BuildContext context) {
    final UiColors c = UiColors.of(context);
    final Duration left = entry.airingAt.difference(now);
    final bool soon = !aired && left.inHours < 24;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showHour)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(
              entry.timeLabel,
              style: TextStyle(
                color: c.primary,
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: GestureDetector(
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.card,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 56,
                    height: 80,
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
                            color: aired ? c.secondary : c.primary,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 5),
                        // "Ep 11 aired at 07:31 AM" / "Ep 7 airing at
                        // 02:00 PM" — the site's own wording.
                        Text(
                          'Ep ${entry.episode} '
                          '${aired ? 'aired' : 'airing'} at '
                          '${_ScheduleScreenState._clock12(entry.airingAt)}',
                          style: TextStyle(color: c.secondary, fontSize: 12),
                        ),
                        if (soon) ...<Widget>[
                          const SizedBox(height: 4),
                          Text(
                            formatAiringCountdown(entry.airingAt, now: now),
                            style: const TextStyle(
                              color: _green,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (airingNext)
                    Container(
                      margin: const EdgeInsets.only(left: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: _green.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Text(
                        'Airing next!',
                        style: TextStyle(
                          color: _green,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
