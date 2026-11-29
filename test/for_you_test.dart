import 'package:anibee/models.dart';
import 'package:anibee/services/for_you_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 0.2.39 — For You ranking: more of what you like, none of what you
/// dislike, and none of the titles you are already watching.
void main() {
  Anime anime(int id, String title, List<String> genres) => Anime(
    id: 'anilist-$id',
    anilistId: id,
    title: title,
    rating: 80,
    year: 2026,
    episodeCount: 12,
    genres: genres,
    synopsis: '',
    gradient: const <Color>[],
  );

  test('never recommends a title already in Continue Watching', () {
    final List<Anime> out = rankForYou(
      perSeed: <List<Anime>>[
        <Anime>[anime(1, 'Watched', <String>['Action']), anime(2, 'New', <String>['Action'])],
      ],
      watchedIds: <int>{1},
      excludeIds: <int>{},
      avoidGenres: <String>{},
    );
    expect(out.map((Anime a) => a.anilistId), <int>[2]);
  });

  test('drops disliked titles and anything sharing their genre', () {
    final List<Anime> out = rankForYou(
      perSeed: <List<Anime>>[
        <Anime>[
          anime(1, 'Hated', <String>['Horror']),
          anime(2, 'Horror Two', <String>['Horror', 'Drama']),
          anime(3, 'Comfort', <String>['Comedy']),
        ],
      ],
      watchedIds: <int>{},
      excludeIds: <int>{1},
      avoidGenres: <String>{'horror'},
    );
    expect(out.map((Anime a) => a.title), <String>['Comfort']);
  });

  test('dedupes across seeds and interleaves them', () {
    final List<Anime> out = rankForYou(
      perSeed: <List<Anime>>[
        <Anime>[anime(1, 'A1', <String>[]), anime(2, 'A2', <String>[])],
        <Anime>[anime(3, 'B1', <String>[]), anime(2, 'A2', <String>[])],
      ],
      watchedIds: <int>{},
      excludeIds: <int>{},
      avoidGenres: <String>{},
    );
    expect(out.map((Anime a) => a.title), <String>['A1', 'B1', 'A2']);
  });

  test('respects the limit', () {
    final List<Anime> out = rankForYou(
      perSeed: <List<Anime>>[
        <Anime>[for (int i = 1; i <= 30; i++) anime(i, 'Show $i', <String>[])],
      ],
      watchedIds: <int>{},
      excludeIds: <int>{},
      avoidGenres: <String>{},
      limit: 12,
    );
    expect(out.length, 12);
  });

  test('no seeds, no feed', () {
    expect(
      rankForYou(
        perSeed: const <List<Anime>>[],
        watchedIds: <int>{},
        excludeIds: <int>{},
        avoidGenres: <String>{},
      ),
      isEmpty,
    );
  });
}
