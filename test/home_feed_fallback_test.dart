import 'dart:convert';

import 'package:anibee/screens/home_screen.dart';
import 'package:anibee/services/anilist_service.dart';
import 'package:anibee/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 0.2.24 — Home when the catalogue host does not answer.
///
/// The user's report: hero spinner for ever, every animetsu row missing,
/// "Airing Soon" (AniList) still there. Every Home row came from ONE
/// host, so when it answers nothing the page is blank. Home now asks
/// AniList for the same six rows; this proves the rows paint even with
/// the catalogue host dead.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (MethodCall call) async => null,
    );
  });

  http.Response page(List<Map<String, dynamic>> media) {
    return http.Response(
      jsonEncode(<String, dynamic>{
        'data': <String, dynamic>{
          'Page': <String, dynamic>{'media': media},
        },
      }),
      200,
    );
  }

  Map<String, dynamic> media(int id, String title) {
    return <String, dynamic>{
      'id': id,
      'title': <String, dynamic>{'romaji': title, 'english': title},
      'coverImage': <String, dynamic>{
        'large': 'https://cdn.example.com/$id.jpg',
        'extraLarge': 'https://cdn.example.com/$id-xl.jpg',
      },
      'format': 'TV',
      'status': 'RELEASING',
      'episodes': 12,
      'seasonYear': 2026,
      'averageScore': 80,
      'genres': <String>['Action'],
      'description': 'A show.',
    };
  }

  testWidgets('catalogue host down: the rows still paint from AniList', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final SettingsStore store = await SettingsStore.load();
    final AniListService anilist = AniListService(
      client: MockClient((http.Request req) async {
        return page(<Map<String, dynamic>>[
          media(1, 'Fallback Trending'),
          media(2, 'Fallback Second'),
        ]);
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScreen(
            store: store,
            anilist: anilist,
            onOpenAnime: (_) {},
            onWatchNow: (_) {},
          ),
        ),
      ),
    );
    // The catalogue host fails (tests block real HTTP), then the
    // AniList fallback answers. Real async work needs real time.
    for (int i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('Trending Now'), findsOneWidget);
    expect(find.text('Fallback Trending'), findsWidgets);
    // No "couldn't load" card: a source answered.
    expect(find.text('Try again'), findsNothing);
  });
}
