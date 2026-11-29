import 'dart:convert';

import 'package:anibee/services/anilist_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 0.2.44: the family walk asks for a whole branch per document instead
/// of one entry per request. AniList allows 30 requests a minute, and the
/// old one-request-per-entry walk was regularly cut short by the limit —
/// which is how a franchise's movies / OVAs disappeared from the Related
/// tab (or the whole tab answered "No other seasons" on Jujutsu Kaisen).
void main() {
  group('AniListService.fetchFamily batching', () {
    const Map<int, List<(String, int)>> rels = <int, List<(String, int)>>{
      1: <(String, int)>[('SEQUEL', 2), ('SIDE_STORY', 3)],
      2: <(String, int)>[('PREQUEL', 1), ('SEQUEL', 4)],
      3: <(String, int)>[('PARENT', 1)],
      4: <(String, int)>[('PREQUEL', 2)],
    };

    Map<String, dynamic> base(
      int id,
      String title,
      String format,
      int year,
      int month,
      int day,
    ) {
      return <String, dynamic>{
        'id': id,
        'type': 'ANIME',
        'title': <String, dynamic>{'romaji': title, 'english': title},
        'format': format,
        'episodes': format == 'MOVIE' ? 1 : 12,
        'seasonYear': year,
        'coverImage': <String, dynamic>{
          'large': 'https://cdn.example.com/$id.jpg',
        },
        'startDate': <String, dynamic>{
          'year': year,
          'month': month,
          'day': day,
        },
      };
    }

    final Map<int, Map<String, dynamic>> titles = <int, Map<String, dynamic>>{
      1: base(1, 'First', 'TV', 2020, 1, 1),
      2: base(2, 'Second', 'TV', 2023, 1, 1),
      3: base(3, 'The Movie', 'MOVIE', 2021, 6, 1),
      4: base(4, 'Third', 'TV', 2026, 1, 1),
    };

    Map<String, dynamic> shallow(int id) {
      return <String, dynamic>{
        ...titles[id]!,
        'relations': <String, dynamic>{
          'edges': <Map<String, dynamic>>[
            for (final (String rel, int child) in rels[id] ?? <(String, int)>[])
              <String, dynamic>{'relationType': rel, 'node': titles[child]!},
          ],
        },
      };
    }

    Map<String, dynamic> deep(int id) {
      return <String, dynamic>{
        ...titles[id]!,
        'relations': <String, dynamic>{
          'edges': <Map<String, dynamic>>[
            for (final (String rel, int child) in rels[id] ?? <(String, int)>[])
              <String, dynamic>{'relationType': rel, 'node': shallow(child)},
          ],
        },
      };
    }

    late int requests;

    AniListService serviceWith(MockClient client) {
      requests = 0;
      return AniListService(client: client);
    }

    MockClient graphClient() {
      return MockClient((http.Request req) async {
        requests++;
        final String query =
            (jsonDecode(req.body) as Map<String, dynamic>)['query'] as String;
        final List<int> ids = RegExp(r'Media\(id:(\d+)')
            .allMatches(query)
            .map((RegExpMatch m) => int.parse(m.group(1)!))
            .toList();
        final Map<String, dynamic> data = <String, dynamic>{
          for (int i = 0; i < ids.length; i++) 'm$i': deep(ids[i]),
        };
        return http.Response(jsonEncode(<String, dynamic>{'data': data}), 200);
      });
    }

    test(
      'a chain family costs one document per branch, not per entry',
      () async {
        final ({List<SeasonInfo> entries, bool failed}) family =
            await serviceWith(graphClient()).fetchFamily(1);

        expect(family.failed, isFalse);
        expect(family.entries.map((SeasonInfo s) => s.id).toList(), <int>[
          1,
          3,
          2,
          4,
        ], reason: 'release order: 2020, the 2021 movie, 2023, 2026');
        expect(family.entries[1].format, 'MOVIE');
        expect(family.entries[1].startLabel, 'Jun 1, 2021');
        expect(requests, lessThanOrEqualTo(2));
      },
    );

    test('a single entry is not an error, it is just empty', () async {
      final MockClient empty = MockClient((http.Request req) async {
        return http.Response(
          jsonEncode(<String, dynamic>{
            'data': <String, dynamic>{'m0': titles[1]},
          }),
          200,
        );
      });
      final ({List<SeasonInfo> entries, bool failed}) family =
          await serviceWith(empty).fetchFamily(1);
      expect(family.entries, isEmpty);
      expect(family.failed, isFalse);
    });

    test(
      'a failed document is reported, not shown as "no relatives"',
      () async {
        final MockClient down = MockClient((http.Request req) async {
          return http.Response('{"errors":[{"message":"AniList error"}]}', 500);
        });
        final ({List<SeasonInfo> entries, bool failed}) family =
            await serviceWith(down).fetchFamily(1);
        expect(family.entries, isEmpty);
        expect(family.failed, isTrue);
      },
    );
  });
}
