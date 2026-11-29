import 'dart:convert';

import 'package:anibee/services/anilist_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// One AniList media node as `statsFor` asks for it.
Map<String, dynamic> _media() {
  return <String, dynamic>{
    'favourites': 42000,
    'popularity': 2500000,
    'averageScore': 87,
    'meanScore': 85,
    'trending': 1200,
    'stats': <String, dynamic>{
      'scoreDistribution': <dynamic>[
        <String, dynamic>{'score': 10, 'amount': 3000},
        <String, dynamic>{'score': 20, 'amount': 2000},
        <String, dynamic>{'score': 30, 'amount': 1000},
        <String, dynamic>{'score': 40, 'amount': 4000},
        <String, dynamic>{'score': 50, 'amount': 9000},
        <String, dynamic>{'score': 60, 'amount': 40000},
        <String, dynamic>{'score': 70, 'amount': 100000},
        <String, dynamic>{'score': 80, 'amount': 200000},
        <String, dynamic>{'score': 90, 'amount': 250000},
        <String, dynamic>{'score': 100, 'amount': 200000},
      ],
      'statusDistribution': <dynamic>[
        <String, dynamic>{'status': 'CURRENT', 'amount': 120000},
        <String, dynamic>{'status': 'COMPLETED', 'amount': 800000},
        <String, dynamic>{'status': 'PLANNING', 'amount': 300000},
        <String, dynamic>{'status': 'DROPPED', 'amount': 5000},
        <String, dynamic>{'status': 'PAUSED', 'amount': 9000},
        <String, dynamic>{'status': 'REPEATING', 'amount': 1000},
      ],
    },
  };
}

void main() {
  group('AnimeStats.fromMedia', () {
    test('splits AniList scores into likes / dislikes / views', () {
      final AnimeStats stats = AnimeStats.fromMedia(_media());
      // 70 + 80 + 90 + 100 = 750,000 likes; 10 + 20 + 30 = 6,000 dislikes.
      expect(stats.likes, 750000);
      expect(stats.dislikes, 6000);
      expect(stats.votes, 809000);
      expect(stats.likeRatio, closeTo(750000 / 809000, 0.000001));
      // "Views" = CURRENT + COMPLETED.
      expect(stats.views, 920000);
      expect(stats.watching, 120000);
      expect(stats.completed, 800000);
      expect(stats.planToWatch, 300000);
      expect(stats.dropped, 5000);
      expect(stats.onHold, 9000);
      // Favourites / popularity are AniList's own counts, unscaled.
      expect(stats.favourites, 42000);
      expect(stats.popularity, 2500000);
      expect(stats.trending, 1200);
      // averageScore is 0–100 on AniList; the card shows 0–10.
      expect(stats.score, 8.7);
      expect(stats.meanScore, 8.5);
    });

    test('tolerates a node with no stats block', () {
      final AnimeStats stats = AnimeStats.fromMedia(<String, dynamic>{
        'favourites': 12,
      });
      expect(stats.favourites, 12);
      expect(stats.popularity, 0);
      expect(stats.likes, 0);
      expect(stats.votes, 0);
      expect(stats.likeRatio, 0);
      expect(stats.score, 0);
    });

    test('ignores unknown statuses and zero buckets', () {
      final AnimeStats stats = AnimeStats.fromMedia(<String, dynamic>{
        'averageScore': 0,
        'stats': <String, dynamic>{
          'scoreDistribution': <dynamic>[
            <String, dynamic>{'score': 0, 'amount': 50},
            <String, dynamic>{'score': 80, 'amount': 0},
            <String, dynamic>{'score': 80, 'amount': 10},
          ],
          'statusDistribution': <dynamic>[
            <String, dynamic>{'status': 'WATCHING', 'amount': 99},
          ],
        },
      });
      expect(stats.votes, 10);
      expect(stats.likes, 10);
      expect(stats.watching, 0);
      expect(stats.score, 0);
    });
  });

  group('AniListService.statsFor', () {
    test('parses a GraphQL response', () async {
      final AniListService service = AniListService(
        client: MockClient((http.Request request) async {
          expect(request.url.toString(), AniListService.graphqlUrl);
          final Map<String, dynamic> body =
              jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['query'], contains('scoreDistribution'));
          return http.Response(
            jsonEncode(<String, dynamic>{
              'data': <String, dynamic>{'Media': _media()},
            }),
            200,
          );
        }),
      );
      final AnimeStats? stats = await service.statsFor(1);
      expect(stats, isNotNull);
      expect(stats!.favourites, 42000);
      expect(stats.score, 8.7);
    });

    test('a failed query is soft: null, no throw', () async {
      final AniListService service = AniListService(
        client: MockClient((http.Request request) async {
          return http.Response('boom', 500);
        }),
      );
      expect(await service.statsFor(1), isNull);
    });
  });
}
