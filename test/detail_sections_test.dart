import 'package:anibee/models.dart';
import 'package:anibee/services/anilist_service.dart';
import 'package:anibee/services/mal_stats_service.dart';
import 'package:anibee/widgets/detail_sections.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Anime _anime(String title, {int episodes = 12, int year = 2020}) {
  return Anime(
    id: 'anilist-${title.hashCode}',
    anilistId: title.hashCode,
    title: title,
    rating: 4.0,
    year: year,
    episodeCount: episodes,
    genres: const <String>['Action'],
    synopsis: 'Synopsis',
    gradient: const <Color>[Colors.black, Colors.black],
  );
}

Widget _host(Widget child) {
  return MaterialApp(
    theme: ThemeData.dark(),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  group('number + label helpers', () {
    test('compactCount', () {
      expect(compactCount(0), '0');
      expect(compactCount(999), '999');
      expect(compactCount(1200), '1.2K');
      expect(compactCount(15000), '15K');
      expect(compactCount(3200000), '3.2M');
      expect(compactCount(-4), '0');
    });

    test('formatLabel / statusLabel', () {
      expect(formatLabel('TV_SHORT'), 'TV Short');
      expect(formatLabel('MOVIE'), 'Movie');
      expect(formatLabel(null), '');
      expect(statusLabel('RELEASING'), 'Airing');
      expect(statusLabel('FINISHED'), 'Finished');
      expect(statusLabel('WHATEVER'), '');
    });
  });

  testWidgets('stats card shows likes, dislikes and views from MAL', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        MalStatsCard(
          accent: const Color(0xFF7C5CFF),
          stats: const MalStats(
            members: 2500000,
            favorites: 42000,
            watching: 120000,
            completed: 800000,
            likes: 800000,
            dislikes: 6000,
            votes: 806000,
          ),
        ),
      ),
    );
    expect(find.text('LIKES'), findsOneWidget);
    expect(find.text('DISLIKES'), findsOneWidget);
    expect(find.text('VIEWS'), findsOneWidget);
    expect(find.text('800K'), findsOneWidget);
    expect(find.text('6K'), findsOneWidget);
    expect(find.text('920K'), findsOneWidget);
  });

  testWidgets('stats card stays invisible without data', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(const MalStatsCard(stats: null, accent: Colors.purple)),
    );
    expect(find.text('LIKES'), findsNothing);
  });

  testWidgets('related list keeps release order and real titles', (
    WidgetTester tester,
  ) async {
    const List<SeasonInfo> family = <SeasonInfo>[
      SeasonInfo(
        id: 1,
        title: 'Bakemonogatari',
        format: 'TV',
        episodes: 15,
        year: 2009,
        sortKey: 20090703,
        tvIndex: 1,
      ),
      SeasonInfo(
        id: 2,
        title: 'Nekomonogatari: Black',
        format: 'TV',
        episodes: 4,
        year: 2012,
        sortKey: 20121231,
        tvIndex: 2,
      ),
      SeasonInfo(
        id: 3,
        title: 'Kizumonogatari I: Tekketsu',
        format: 'MOVIE',
        episodes: 1,
        year: 2016,
        sortKey: 20160108,
      ),
      SeasonInfo(
        id: 4,
        title: 'Owarimonogatari',
        format: 'TV',
        episodes: 12,
        year: 2015,
        sortKey: 20151003,
        tvIndex: 3,
      ),
    ];
    await tester.pumpWidget(
      _host(
        RelatedSection(
          entries: family,
          currentId: 1,
          accent: const Color(0xFF7C5CFF),
          onSelect: (SeasonInfo _) {},
        ),
      ),
    );
    expect(find.text('RELATED'), findsOneWidget);
    expect(find.text('release order'), findsOneWidget);
    expect(find.text('Bakemonogatari'), findsOneWidget);
    expect(find.text('Kizumonogatari I: Tekketsu'), findsOneWidget);
    expect(find.text('CURRENT'), findsOneWidget);
    // The rows are printed in the order the family was given (already
    // sorted by release date by fetchFamily) — not alphabetical.
    final double first = tester.getTopLeft(find.text('Bakemonogatari')).dy;
    final double movie = tester
        .getTopLeft(find.text('Kizumonogatari I: Tekketsu'))
        .dy;
    final double owar = tester.getTopLeft(find.text('Owarimonogatari')).dy;
    expect(first, lessThan(movie));
    expect(movie, lessThan(owar));
  });

  testWidgets('related list hides for a single entry', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        RelatedSection(
          entries: const <SeasonInfo>[
            SeasonInfo(id: 1, title: 'Only', format: 'TV', episodes: 12),
          ],
          currentId: 1,
          accent: Colors.purple,
          onSelect: (SeasonInfo _) {},
        ),
      ),
    );
    expect(find.text('RELATED'), findsNothing);
  });

  testWidgets('more like this hides when empty and lists when populated', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        MoreLikeThisSection(
          items: const <Anime>[],
          accent: Colors.purple,
          onOpen: (Anime _) {},
        ),
      ),
    );
    expect(find.text('MORE LIKE THIS'), findsNothing);

    await tester.pumpWidget(
      _host(
        MoreLikeThisSection(
          items: <Anime>[_anime('Steins;Gate'), _anime('Erased')],
          accent: Colors.purple,
          onOpen: (Anime _) {},
        ),
      ),
    );
    expect(find.text('MORE LIKE THIS'), findsOneWidget);
    expect(find.text('Steins;Gate'), findsOneWidget);
    expect(find.text('Erased'), findsOneWidget);
  });
}
