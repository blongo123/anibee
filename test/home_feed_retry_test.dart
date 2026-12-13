import 'package:anibee/screens/home_screen.dart';
import 'package:anibee/services/anilist_service.dart';
import 'package:anibee/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 0.2.24 — both sources down: the hero says so and offers a retry,
/// instead of spinning for ever (the user's screenshot was a spinner).
///
/// Its own file: the shared on-disk cache future is created once per
/// process, so a second widget test in the same file would await a
/// future from the previous test's zone and never resume.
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

  testWidgets('both sources down: the hero offers a retry, not a spinner', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final SettingsStore store = await SettingsStore.load();
    final AniListService anilist = AniListService(
      client: MockClient((_) async => throw Exception('offline')),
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
    for (int i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text("Couldn't load the home feed"), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });
}
