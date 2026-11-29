import 'package:anibee/services/mal_stats_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('MalStats.parse', () {
    test('turns MAL ratings into likes / dislikes / views', () {
      final MalStats? stats = MalStats.parse(
        api: <String, dynamic>{
          'members': 2500000,
          'favorites': 42000,
          'score': 8.72,
          'scored_by': 900000,
          'rank': 15,
          'popularity': 3,
        },
        stats: <String, dynamic>{
          'watching': 120000,
          'completed': 800000,
          'dropped': 5000,
          'on_hold': 9000,
          'plan_to_watch': 300000,
          'scores': <String, dynamic>{
            '1': <String, dynamic>{'count': 2000},
            '2': <String, dynamic>{'count': 1000},
            '3': <String, dynamic>{'count': 3000},
            '4': <String, dynamic>{'count': 4000},
            '5': <String, dynamic>{'count': 6000},
            '6': <String, dynamic>{'count': 40000},
            '7': <String, dynamic>{'count': 50000},
            '8': <String, dynamic>{'count': 200000},
            '9': <String, dynamic>{'count': 250000},
            '10': <String, dynamic>{'count': 300000},
          },
        },
      );
      expect(stats, isNotNull);
      // 7 + 8 + 9 + 10 = 800,000 likes; 1 + 2 + 3 = 6,000 dislikes.
      expect(stats!.likes, 800000);
      expect(stats.dislikes, 6000);
      // Every rating cast: 806,000 in the 1–10 buckets.
      expect(stats.votes, 856000);
      expect(stats.likeRatio, closeTo(800000 / 856000, 0.000001));
      // "Views" = MAL watching + completed.
      expect(stats.views, 920000);
      expect(stats.members, 2500000);
      expect(stats.favorites, 42000);
      expect(stats.score, 8.72);
      expect(stats.rank, 15);
    });

    test('is null when neither payload arrived', () {
      expect(MalStats.parse(api: null, stats: null), isNull);
    });

    test('works with only one payload and missing numbers', () {
      final MalStats? stats = MalStats.parse(
        api: <String, dynamic>{'members': 10},
      );
      expect(stats, isNotNull);
      expect(stats!.members, 10);
      expect(stats.likes, 0);
      expect(stats.likeRatio, 0);
    });
  });

  group('MalStats.scoreCounts', () {
    test('accepts numeric keys and plain numbers', () {
      final Map<int, int> counts = MalStats.scoreCounts(<dynamic, dynamic>{
        1: 5,
        '2': <String, dynamic>{'count': 7},
        '11': 99,
        'x': 3,
      });
      expect(counts, <int, int>{1: 5, 2: 7});
    });

    test('empty / null input gives an empty map', () {
      expect(MalStats.scoreCounts(null), isEmpty);
      expect(MalStats.scoreCounts('nope'), isEmpty);
    });
  });

  group('MalStatsService', () {
    int calls = 0;

    MockClient client({int apiStatus = 200, int statsStatus = 200}) {
      return MockClient((http.Request request) async {
        calls++;
        final String path = request.url.path;
        if (path.endsWith('/statistics')) {
          if (statsStatus != 200) {
            return http.Response('nope', statsStatus);
          }
          return http.Response(
            '{"data":{"watching":10,"completed":20,"dropped":1,'
            '"scores":{"10":{"count":90},"1":{"count":10}}}}',
            200,
          );
        }
        if (apiStatus != 200) return http.Response('nope', apiStatus);
        return http.Response(
          '{"data":{"members":1000,"favorites":50,"score":8.1}}',
          200,
        );
      });
    }

    test('fetches both endpoints once, then serves the cache', () async {
      calls = 0;
      final MalStatsService service = MalStatsService(client: client());
      final MalStats? first = await service.forMalId(16498);
      expect(first, isNotNull);
      expect(first!.members, 1000);
      expect(first.likes, 90);
      expect(first.dislikes, 10);
      expect(calls, 2);

      final MalStats? second = await service.forMalId(16498);
      expect(second, same(first));
      expect(calls, 2);
      expect(service.cached(16498), same(first));
    });

    test('concurrent callers share one round trip', () async {
      calls = 0;
      final MalStatsService service = MalStatsService(client: client());
      final List<MalStats?> both = await Future.wait(<Future<MalStats?>>[
        service.forMalId(7),
        service.forMalId(7),
      ]);
      expect(both.first, same(both.last));
      expect(calls, 2);
    });

    test('a failed request is soft: null, no throw', () async {
      calls = 0;
      final MalStatsService service = MalStatsService(
        client: client(apiStatus: 500, statsStatus: 500),
      );
      expect(await service.forMalId(5), isNull);
      expect(service.cached(5), isNull);
    });

    test('one dead endpoint still yields the other half', () async {
      calls = 0;
      final MalStatsService service = MalStatsService(
        client: client(apiStatus: 500),
      );
      final MalStats? stats = await service.forMalId(6);
      expect(stats, isNotNull);
      expect(stats!.likes, 90);
      expect(stats.members, 0);
    });
  });
}
