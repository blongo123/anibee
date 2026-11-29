import 'package:anibee/widgets/account_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 0.2.45 — the Settings account card: providers when signed out, the
/// real profile (banner, picture, name) when signed in.
void main() {
  Widget host(Widget child) {
    return MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(
        body: SingleChildScrollView(child: child),
      ),
    );
  }

  AccountCard card({
    bool anilist = false,
    bool mal = false,
    String? anilistName,
    String? anilistAvatar,
    String? anilistBanner,
    String? malName,
    String? malAvatar,
    ValueChanged<AccountProvider>? onConnect,
    ValueChanged<AccountProvider>? onSignOut,
    ValueChanged<AccountProvider>? onOpenProfile,
  }) {
    return AccountCard(
      anilist: AccountProfile(
        connected: anilist,
        name: anilistName,
        avatarUrl: anilistAvatar,
        bannerUrl: anilistBanner,
      ),
      mal: AccountProfile(
        connected: mal,
        name: malName,
        avatarUrl: malAvatar,
      ),
      configReady: true,
      onConnect: onConnect ?? (AccountProvider _) {},
      onSignOut: onSignOut ?? (AccountProvider _) {},
      onOpenProfile: onOpenProfile,
    );
  }

  testWidgets('signed out shows both providers, each a real button',
      (WidgetTester tester) async {
    await tester.pumpWidget(host(card()));
    expect(find.text('Your profile, everywhere'), findsOneWidget);
    expect(find.text('AniList'), findsOneWidget);
    expect(find.text('MyAnimeList'), findsOneWidget);
    expect(find.text('Sign in'), findsNWidgets(2));

    final List<AccountProvider> tapped = <AccountProvider>[];
    await tester.pumpWidget(host(card(onConnect: tapped.add)));
    await tester.tap(find.text('MyAnimeList'));
    await tester.pumpAndSettle();
    expect(tapped, <AccountProvider>[AccountProvider.mal]);
  });

  testWidgets('signed in shows the name, provider badge and sign out',
      (WidgetTester tester) async {
    final List<AccountProvider> signedOut = <AccountProvider>[];
    await tester.pumpWidget(
      host(
        card(
          anilist: true,
          anilistName: 'blongo',
          malName: null,
          onSignOut: signedOut.add,
        ),
      ),
    );
    expect(find.text('blongo'), findsOneWidget);
    expect(find.text('AniList'), findsOneWidget);
    expect(find.text('Synced'), findsOneWidget);
    expect(find.text('Connect MyAnimeList'), findsOneWidget);

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(signedOut, <AccountProvider>[AccountProvider.anilist]);
  });

  testWidgets('a connected MAL account becomes the primary profile',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      host(card(mal: true, malName: 'bee', malAvatar: null)),
    );
    expect(find.text('bee'), findsOneWidget);
    expect(find.text('MyAnimeList'), findsOneWidget);
    expect(find.text('Connect AniList'), findsOneWidget);
  });

  testWidgets('the provider sheet offers a way to create an account',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showProviderLoginSheet(
                  context,
                  AccountProvider.anilist,
                  onLogin: () async {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Log in to AniList'), findsOneWidget);
    expect(find.text('Log in with AniList'), findsOneWidget);
    expect(find.text('New to AniList?'), findsOneWidget);
    expect(find.text('Sign up'), findsOneWidget);
  });
}
