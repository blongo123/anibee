import 'package:anibee/services/animetsu_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Shapes captured live from `api.animetsu.site/api/search?query=apothecary`.
Map<String, dynamic> _hit({
  int anilistId = 161645,
  String english = 'The Apothecary Diaries',
  String format = 'TV',
  String status = 'FINISHED',
  String season = 'FALL',
  int year = 2023,
  int episodes = 24,
}) {
  return <String, dynamic>{
    'id': '69895a7e49fc83cd10a93f1e',
    'anilist_id': anilistId,
    'mal_id': 54492,
    'title': <String, dynamic>{
      'english': english,
      'romaji': 'Kusuriya no Hitorigoto',
      'native': '薬屋のひとりごと',
    },
    'status': status,
    'format': format,
    'season': season,
    'seasonYear': year,
    'year': year,
    'episodes': episodes,
    'total_eps': episodes,
    'averageScore': 88,
    'genres': <String>['Drama', 'Mystery'],
    'cover_image': <String, dynamic>{
      'extraLarge': 'https://s4.anilist.co/cover.jpg',
    },
  };
}

void main() {
  group('animetsuSearchHits', () {
    test('reads the results list in the site order', () {
      final List<AnimetsuSearchHit> hits = animetsuSearchHits(
        <String, dynamic>{
          'results': <dynamic>[
            _hit(),
            _hit(
              anilistId: 195604,
              english: 'The Apothecary Diaries Season 3',
              status: 'RELEASING',
              year: 2026,
              episodes: 12,
            ),
          ],
        },
      );
      expect(hits, hasLength(2));
      expect(hits.first.anime.title, 'The Apothecary Diaries');
      expect(hits.first.meta, 'TV Show · 24 Episodes · FINISHED');
      expect(hits.first.seasonLine, 'Fall 2023');
      expect(hits.last.meta, 'TV Show · 12 Episodes · AIRING');
      expect(hits.last.seasonLine, 'Fall 2026');
      expect(hits.last.anime.anilistId, 195604);
    });

    test('drops repeats and items with no id', () {
      final Map<String, dynamic> broken = _hit()..remove('anilist_id');
      final List<AnimetsuSearchHit> hits = animetsuSearchHits(
        <String, dynamic>{
          'results': <dynamic>[
            _hit(),
            broken,
            'not an item',
            _hit(),
          ],
        },
      );
      expect(hits, hasLength(1));
    });

    test('a wrong shape is an empty answer, never a crash', () {
      expect(animetsuSearchHits(null), isEmpty);
      expect(animetsuSearchHits(<String, dynamic>{}), isEmpty);
    });
  });

  group('animetsuMetaLine', () {
    test('names the kind, the count and the state', () {
      expect(
        animetsuMetaLine(format: 'TV', episodes: 24, status: 'FINISHED'),
        'TV Show · 24 Episodes · FINISHED',
      );
      expect(
        animetsuMetaLine(format: 'MOVIE', episodes: 1, status: 'FINISHED'),
        'Movie · 1 Episode · FINISHED',
      );
      expect(
        animetsuMetaLine(format: 'ONA', status: 'NOT_YET_RELEASED'),
        'ONA · NOT YET AIRED',
      );
      expect(animetsuMetaLine(), 'TV Show');
    });
  });

  group('animetsuSeasonLine', () {
    test('season and year, or the year alone', () {
      expect(animetsuSeasonLine(season: 'FALL', year: 2023), 'Fall 2023');
      expect(animetsuSeasonLine(season: 'WINTER', year: 2025), 'Winter 2025');
      expect(animetsuSeasonLine(year: 2019), '2019');
      expect(animetsuSeasonLine(), '');
    });
  });
}
