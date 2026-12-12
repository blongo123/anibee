import 'package:anibee/models.dart';
import 'package:anibee/services/anilist_service.dart';
import 'package:anibee/services/animetsu_service.dart';
import 'package:anibee/widgets/detail_sections.dart';
import 'package:flutter_test/flutter_test.dart';

/// The season taps and the "Next season" card switch the page from the
/// family row alone (0.2.11), so these two helpers carry the whole tap.
void main() {
  const SeasonInfo seasonTwo = SeasonInfo(
    id: 5114,
    title: 'Fullmetal Alchemist: Brotherhood',
    format: 'TV',
    episodes: 64,
    year: 2009,
    coverUrl: 'https://s4.anilist.co/s2.jpg',
    tvIndex: 2,
    startLabel: 'Apr 5, 2009',
  );

  group('animeFromSeasonInfo', () {
    test('builds a playable entry with no network round trip', () {
      final Anime anime = animeFromSeasonInfo(seasonTwo);
      expect(anime.id, 'anilist-5114');
      expect(anime.anilistId, 5114);
      expect(anime.title, 'Fullmetal Alchemist: Brotherhood');
      expect(anime.posterUrl, 'https://s4.anilist.co/s2.jpg');
      expect(anime.year, 2009);
      expect(anime.episodeCount, 64);
      expect(anime.format, 'TV');
      // The resolvers need the chain position to tell S2 from S1.
      expect(anime.seasonNumber, 2);
    });

    test('a movie carries no season number', () {
      const SeasonInfo movie = SeasonInfo(
        id: 1,
        title: 'A Movie',
        format: 'MOVIE',
        episodes: 1,
        year: 2024,
      );
      expect(animeFromSeasonInfo(movie).seasonNumber, isNull);
    });
  });

  group('seasonInfosFromAnimetsu', () {
    test('numbers the TV entries and keeps the release order', () {
      final List<SeasonInfo> infos = seasonInfosFromAnimetsu(
        <AnimetsuSeason>[
          const AnimetsuSeason(
            anilistId: 10,
            title: 'Season 1',
            year: 2024,
            episodes: 12,
            coverUrl: 'https://s4.anilist.co/1.jpg',
          ),
          const AnimetsuSeason(
            anilistId: 11,
            title: 'A Movie',
            format: 'MOVIE',
            year: 2025,
            episodes: 1,
          ),
          const AnimetsuSeason(
            anilistId: 12,
            title: 'Season 2',
            year: 2026,
            episodes: 5,
            coverUrl: 'https://s4.anilist.co/2.jpg',
          ),
        ],
      );
      expect(infos.map((SeasonInfo s) => s.id), <int>[10, 11, 12]);
      expect(infos.first.tvIndex, 1);
      expect(infos.first.label, 'Season 1');
      expect(infos[1].tvIndex, 0);
      expect(infos[1].label, 'Movie');
      expect(infos.last.tvIndex, 2);
      expect(infos.last.episodes, 5);
      expect(infos.last.year, 2026);
    });
  });

  group('nextFamilyEntry with a converted family', () {
    test('the bottom card finds the next season', () {
      final List<SeasonInfo> infos = seasonInfosFromAnimetsu(
        <AnimetsuSeason>[
          const AnimetsuSeason(anilistId: 10, title: 'Season 1', year: 2024),
          const AnimetsuSeason(anilistId: 12, title: 'Season 2', year: 2026),
        ],
      );
      expect(nextFamilyEntry(10, infos)?.id, 12);
      expect(nextFamilyEntry(12, infos), isNull);
    });
  });
}
