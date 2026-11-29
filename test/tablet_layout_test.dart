import 'package:anibee/widgets/adaptive.dart';
import 'package:anibee/widgets/glass_nav.dart';
import 'package:anibee/widgets/poster.dart';
import 'package:anibee/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Tablet layout (0.2.34): the side rail, the width cap and the
/// width-driven poster grid. Kept free of the player / network so it can
/// run in a plain `flutter test` on any machine.
void main() {
  Widget host({required Size size, required Widget child}) {
    return MediaQuery(
      data: MediaQueryData(size: size),
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(width: size.width, height: size.height, child: child),
        ),
      ),
    );
  }

  testWidgets('phone width keeps the old 3 poster columns', (
    WidgetTester tester,
  ) async {
    const Size phone = Size(390, 844);
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final List<Anime> items = mockCatalogue().take(9).toList();
    await tester.pumpWidget(
      host(
        size: phone,
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 132,
            mainAxisSpacing: 16,
            crossAxisSpacing: 12,
            childAspectRatio: 0.62,
          ),
          itemCount: items.length,
          itemBuilder: (BuildContext context, int i) =>
              PosterCard(anime: items[i], width: double.infinity),
        ),
      ),
    );
    await tester.pump();

    final RenderBox first = tester.renderObject<RenderBox>(
      find.byType(PosterCard).first,
    );
    expect(first.size.width, lessThan(140));
    // Three cards fit across 390 pt: the fourth starts on a new row.
    final Offset fourth = tester.getTopLeft(find.byType(PosterCard).at(3));
    expect(fourth.dy, greaterThan(first.size.height));
  });

  testWidgets('tablet width gets more columns and the side rail fits', (
    WidgetTester tester,
  ) async {
    const Size tablet = Size(1024, 768);
    tester.view.physicalSize = tablet;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final List<Anime> items = mockCatalogue().take(12).toList();
    await tester.pumpWidget(
      host(
        size: tablet,
        child: Row(
          children: <Widget>[
            SideNavRail(
              currentIndex: 2,
              onTap: (_) {},
              accent: const Color(0xFF2F7CF6),
              isDark: true,
            ),
            Expanded(
              child: ContentFrame(
                maxWidth: 1000,
                child: GridView.builder(
                  gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 132,
                        mainAxisSpacing: 16,
                        crossAxisSpacing: 12,
                        childAspectRatio: 0.62,
                      ),
                  itemCount: items.length,
                  itemBuilder: (BuildContext context, int i) =>
                      PosterCard(anime: items[i], width: double.infinity),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    // Rail is a fixed, narrow column; no overflow in either axis.
    final RenderBox rail = tester.renderObject<RenderBox>(
      find.byType(SideNavRail),
    );
    expect(rail.size.width, SideNavRail.width);
    expect(rail.size.height, 768);
    expect(tester.takeException(), isNull);

    // The grid area is 1024 - 96 pt wide: cards stay phone-sized, so
    // the row count is (928 / 132).ceil() = 8 — far more than the
    // phone's 3, and the card itself is NOT stretched.
    final int columns = (928 / 132).ceil();
    expect(columns, greaterThan(3));
    final RenderBox card = tester.renderObject<RenderBox>(
      find.byType(PosterCard).first,
    );
    expect(card.size.width, lessThan(132));
    expect(card.size.width, greaterThan(90));
    // The first card past the columns starts a new row.
    final Offset nextRow = tester.getTopLeft(
      find.byType(PosterCard).at(columns),
    );
    expect(nextRow.dy, greaterThan(card.size.height));
  });

  testWidgets('ContentFrame leaves a phone untouched and caps a tablet', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpWidget(
      host(
        size: const Size(390, 844),
        child: ContentFrame(maxWidth: 860, child: Container(key: const Key('c'))),
      ),
    );
    final RenderBox phone = tester.renderObject<RenderBox>(
      find.byKey(const Key('c')),
    );
    expect(phone.size.width, 390);

    tester.view.physicalSize = const Size(1024, 768);
    await tester.pumpWidget(
      host(
        size: const Size(1024, 768),
        child: ContentFrame(maxWidth: 860, child: Container(key: const Key('c'))),
      ),
    );
    final RenderBox tablet = tester.renderObject<RenderBox>(
      find.byKey(const Key('c')),
    );
    expect(tablet.size.width, 860);
  });
}
