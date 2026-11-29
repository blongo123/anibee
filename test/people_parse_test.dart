import 'package:anibee/services/anilist_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// 0.2.40 — the characters block must carry BOTH voice casts, because
/// the overview shows "character · JP VA · EN VA". Pinned on a real
/// AniList-shaped payload.
void main() {
  test('MediaPeople maps characters with Japanese and English casts', () {
    final MediaPeople people = MediaPeople.fromMedia(<String, dynamic>{
      'characters': <String, dynamic>{
        'edges': <dynamic>[
          <String, dynamic>{
            'role': 'MAIN',
            'node': <String, dynamic>{
              'name': <String, dynamic>{'full': 'Luffy Monkey'},
              'image': <String, dynamic>{'large': 'char.png'},
            },
            'voiceActors': <dynamic>[
              <String, dynamic>{
                'name': <String, dynamic>{'full': 'Mayumi Tanaka'},
                'image': <String, dynamic>{'large': 'jp.png'},
                'languageV2': 'Japanese',
              },
            ],
            'voiceActorsEnglish': <dynamic>[
              <String, dynamic>{
                'name': <String, dynamic>{'full': 'Colleen Clinkenbeard'},
                'image': <String, dynamic>{'large': 'en.png'},
              },
            ],
          },
        ],
      },
      'staff': <String, dynamic>{
        'edges': <dynamic>[
          <String, dynamic>{
            'role': 'Director',
            'node': <String, dynamic>{
              'name': <String, dynamic>{'full': 'Konosuke Uda'},
              'image': <String, dynamic>{'large': 'staff.png'},
            },
          },
        ],
      },
    });

    expect(people.characters, hasLength(1));
    expect(people.characters.single.name, 'Luffy Monkey');
    expect(people.characters.single.voiceActor, 'Mayumi Tanaka');
    expect(people.characters.single.voiceActorEnglish, 'Colleen Clinkenbeard');
    expect(people.characters.single.voiceActorLanguage, 'Japanese');
    expect(people.staff.single.role, 'Director');
    expect(people.isEmpty, isFalse);
  });
}
