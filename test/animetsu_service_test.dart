import 'package:anibee/models.dart';
import 'package:anibee/services/animetsu_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// The animetsu API shapes, as captured live from
/// `api.animetsu.site/api/home` and `/api/anime/21/episodes`.
Map<String, dynamic> _item({
  int anilistId = 195604,
  String english = 'Black Clover Season 2',
  String status = 'RELEASING',
  String format = 'TV',
}) {
  return <String, dynamic>{
    'id': '69895a7ec28575f24b33f1cc',
    'anilist_id': anilistId,
    'mal_id': 61967,
    'title': <String, dynamic>{
      'english': english,
      'romaji': 'Black Clover 2nd Season',
      'native': 'ブラッククローバー 第2期',
    },
    'status': status,
    'format': format,
    'seasonYear': 2026,
    'year': 2026,
    'episodes': 11,
    'averageScore': 88,
    'genres': <String>['Action', 'Fantasy'],
    'cover_image': <String, dynamic>{
      'extraLarge': 'https://s4.anilist.co/cover.jpg',
      'large': 'https://s4.anilist.co/cover-large.jpg',
    },
    'banner_image': 'https://s4.anilist.co/banner.jpg',
    'description': 'Asta and the Magic Knights.',
    'nextAiringEpisode': <String, dynamic>{
      'episode': 12,
      'airingAt': 1797688800,
    },
  };
}

Episode _episode(int number) {
  return Episode(
    number: number,
    title: 'Episode $number',
    duration: '24:00',
    synopsis: '',
    airDate: '',
    hasDub: true,
  );
}

void main() {
  group('animetsuAnime', () {
    test('maps the site item onto Anime with the app conventions', () {
      final Anime? anime = animetsuAnime(_item());
      expect(anime, isNotNull);
      expect(anime!.id, 'anilist-195604');
      expect(anime.anilistId, 195604);
      expect(anime.malId, 61967);
      expect(anime.title, 'Black Clover Season 2');
      expect(anime.posterUrl, 'https://s4.anilist.co/cover.jpg');
      expect(anime.bannerUrl, 'https://s4.anilist.co/banner.jpg');
      expect(anime.year, 2026);
      expect(anime.episodeCount, 11);
      expect(anime.format, 'TV');
      expect(anime.status, 'RELEASING');
      expect(anime.rating, closeTo(4.4, 0.001));
      expect(anime.genres, <String>['Action', 'Fantasy']);
      expect(anime.synopsis, 'Asta and the Magic Knights.');
      expect(anime.nextEpisode, 12);
    });

    test('an item without an AniList id is dropped', () {
      final Map<String, dynamic> broken = _item()..remove('anilist_id');
      expect(animetsuAnime(broken), isNull);
    });
  });

  group('animetsuAnimeList', () {
    test('keeps order and drops repeats and junk', () {
      final List<Anime> row = animetsuAnimeList(<dynamic>[
        _item(anilistId: 1, english: 'First'),
        'not an item',
        _item(anilistId: 2, english: 'Second'),
        _item(anilistId: 1, english: 'First again'),
      ]);
      expect(row.map((Anime a) => a.title).toList(), <String>[
        'First',
        'Second',
      ]);
    });

    test('a non-list answer is an empty row', () {
      expect(animetsuAnimeList(null), isEmpty);
      expect(animetsuAnimeList(<String, dynamic>{}), isEmpty);
    });
  });

  group('AnimetsuEpisode.fromJson', () {
    test('reads the still, title, description, date and dub flag', () {
      final AnimetsuEpisode? episode = AnimetsuEpisode.fromJson(
        <String, dynamic>{
          'ep_num': 1,
          'name': 'I am Luffy!',
          'desc': 'A boy in a barrel.',
          'img': 'https://artworks.thetvdb.com/still.jpg',
          'airDate': '1999-10-20',
          'dub': true,
        },
      );
      expect(episode, isNotNull);
      expect(episode!.number, 1);
      expect(episode.title, 'I am Luffy!');
      expect(episode.synopsis, 'A boy in a barrel.');
      expect(episode.imageUrl, 'https://artworks.thetvdb.com/still.jpg');
      expect(episode.airDate, 'Oct 20, 1999');
      expect(episode.hasDub, isTrue);
    });

    test('falls back to the second set of keys and rejects no number', () {
      final AnimetsuEpisode? episode = AnimetsuEpisode.fromJson(
        <String, dynamic>{
          'number': 4,
          'title': 'Four',
          'description': 'Desc',
          'image': 'https://artworks.thetvdb.com/4.jpg',
          'aired_at': '2026-01-02T14:15:00Z',
        },
      );
      expect(episode!.number, 4);
      expect(episode.title, 'Four');
      expect(episode.airDate, 'Jan 2, 2026');
      expect(episode.hasDub, isFalse);
      expect(AnimetsuEpisode.fromJson(<String, dynamic>{}), isNull);
    });
  });

  group('animetsuAirDate', () {
    test('formats, and gives an empty string for junk', () {
      expect(animetsuAirDate('1999-10-20'), 'Oct 20, 1999');
      expect(animetsuAirDate(''), '');
      expect(animetsuAirDate('soon'), '');
    });
  });

  group('applyAnimetsuEpisodes', () {
    test('puts each still on its own episode', () {
      final List<Episode> base = <Episode>[_episode(1), _episode(2)];
      final List<Episode> merged = applyAnimetsuEpisodes(base, <int,
          AnimetsuEpisode>{
        1: const AnimetsuEpisode(
          number: 1,
          title: 'The first',
          synopsis: 'It starts here.',
          airDate: 'Oct 20, 1999',
          imageUrl: 'https://artworks.thetvdb.com/1.jpg',
        ),
      });
      expect(merged.first.thumbnailUrl, 'https://artworks.thetvdb.com/1.jpg');
      expect(merged.first.title, 'The first');
      expect(merged.first.airDate, 'Oct 20, 1999');
      // No answer for episode 2: it keeps the poster fallback.
      expect(merged[1].thumbnailUrl, isNull);
      expect(merged[1].title, 'Episode 2');
    });

    test('an empty answer leaves the list untouched', () {
      final List<Episode> base = <Episode>[_episode(1)];
      expect(
        applyAnimetsuEpisodes(base, <int, AnimetsuEpisode>{}),
        same(base),
      );
    });
  });

  group('animetsuSeasons', () {
    test('reads the season strip in release order', () {
      final List<AnimetsuSeason> seasons = animetsuSeasons(
        <String, dynamic>{
          'seasons': <dynamic>[
            <String, dynamic>{
              'anilist_id': 2,
              'title': 'Season 2',
              'format': 'TV',
              'status': 'NOT_YET_RELEASED',
              'year': 2026,
              'episodes': 5,
              'img': 'https://s4.anilist.co/s2.jpg',
            },
            <String, dynamic>{
              'anilist_id': 1,
              'title': 'Season 1',
              'format': 'TV',
              'status': 'FINISHED',
              'year': 2025,
              'episodes': 12,
              'img': 'https://s4.anilist.co/s1.jpg',
            },
            <String, dynamic>{'anilist_id': 1, 'title': 'Season 1 again'},
          ],
        },
      );
      expect(seasons.map((AnimetsuSeason s) => s.anilistId), <int>[1, 2]);
      expect(seasons.first.title, 'Season 1');
      expect(seasons.first.coverUrl, 'https://s4.anilist.co/s1.jpg');
      expect(seasons.last.isAiring, isFalse);
      expect(seasons.last.toAnime().anilistId, 2);
    });

    test('no seasons list is an empty answer', () {
      expect(animetsuSeasons(<String, dynamic>{}), isEmpty);
    });
  });
}
