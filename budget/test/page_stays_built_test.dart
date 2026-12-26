import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:budget/functions.dart' show popRoute, pushRoute;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openContainerNavigation.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// How often pages build while another page opens and closes. A page with a long list takes longer to build than a
// frame lasts on a slow phone, so each needless build is a visible freeze.

// Counts its builds, and reads the theme like nearly every widget of the app.
class _Counted extends StatelessWidget {
  const _Counted(this.onBuild);
  final VoidCallback onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return Text("Counted", style: TextStyle(color: Theme.of(context).colorScheme.primary));
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings());

  testWidgets("a page doesn't build again when another one opens and closes over it", (tester) async {
    phoneScreen(tester, height: 900);
    int builds = 0;
    await pumpExternalApp(
      tester,
      PageFramework(
        title: "Below",
        customScrollViewBuilder: (controller, physics, appBar) {
          builds++;
          return CustomScrollView(
            controller: controller,
            slivers: [
              appBar,
              SliverToBoxAdapter(
                child: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => pushRoute(
                      context,
                      PageFramework(
                        title: "Above",
                        dragDownToDismiss: true,
                        listWidgets: [
                          Builder(
                            builder: (context) => TextButton(
                              onPressed: () => popRoute(context),
                              child: const Text("close"),
                            ),
                          ),
                        ],
                      ),
                    ),
                    child: const Text("open"),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    int before = builds;
    expect(before, greaterThan(0));
    // The first page has no back button.
    expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);

    await tester.tap(find.text("open"));
    await settle(tester);
    expect(find.text("close"), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
    expect(builds, before);

    await tester.tap(find.text("close"));
    await settle(tester);
    expect(find.text("close"), findsNothing);
    expect(builds, before);
  });

  group("a page that grows out of a card", () {
    late int builds;

    Finder page = find.byKey(const ValueKey("page"));

    Future<void> pumpCard(WidgetTester tester) async {
      phoneScreen(tester, height: 800);
      builds = 0;
      await pumpExternalApp(
        tester,
        Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              height: 100,
              child: OpenContainerNavigation(
                borderRadius: 15,
                openPage: Scaffold(
                  key: const ValueKey("page"),
                  body: Column(
                    children: [
                      _Counted(() => builds++),
                      Builder(
                        builder: (context) => TextButton(
                          onPressed: () => popRoute(context),
                          child: const Text("close"),
                        ),
                      ),
                    ],
                  ),
                ),
                button: (open) => TextButton(onPressed: open, child: const Text("card")),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets("builds once, however long it stays open", (tester) async {
      await pumpCard(tester);
      await tester.tap(find.text("card"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(page, findsOneWidget);
      expect(builds, 1);
      // The transition ends.
      await settle(tester);
      expect(builds, 1);

      await tester.tap(find.text("close"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(page, findsOneWidget);
      expect(builds, 1);
      await settle(tester);
      expect(page, findsNothing);
      expect(find.text("card"), findsOneWidget);
    });

    testWidgets("grows from the card's width to the screen, at the screen's layout", (tester) async {
      await pumpCard(tester);
      await tester.tap(find.text("card"));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      // Laid out for the whole screen, and painted as wide as the growing card.
      expect(tester.getSize(page), const Size(400, 800));
      double width = tester.getRect(page).width;
      expect(width, greaterThan(200));
      expect(width, lessThan(400));

      await settle(tester);
      expect(tester.getRect(page), const Rect.fromLTWH(0, 0, 400, 800));
      // The open page follows the screen.
      tester.view.physicalSize = const Size(700, 500);
      await settle(tester);
      expect(tester.getRect(page), const Rect.fromLTWH(0, 0, 700, 500));
      await tester.tap(find.text("close"));
      await settle(tester);
      expect(page, findsNothing);
      expect(tester.takeException(), isNull);
    });

    // Reads the pixels in the middle of the transition of a red page that opens from a small blue button in the
    // bottom right corner.
    testWidgets("fills all of the growing button with the page", (tester) async {
      phoneScreen(tester, height: 800);
      const Color blue = Color(0xff0000ff);
      const Color red = Color(0xffff0000);
      await pumpExternalApp(
        tester,
        Scaffold(
          backgroundColor: Colors.white,
          body: Align(
            alignment: Alignment.bottomRight,
            child: Padding(
              padding: const EdgeInsets.all(15),
              child: SizedBox(
                width: 60,
                height: 60,
                child: OpenContainerNavigation(
                  borderRadius: 15,
                  closedColor: blue,
                  openPage: const ColoredBox(key: ValueKey("page"), color: red),
                  button: (open) => TextButton(onPressed: open, child: const Text("card")),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text("card"));
      await tester.pump();
      // The page has faded in, and still grows.
      for (int elapsed in [180, 220, 260]) {
        await tester.pump(Duration(milliseconds: elapsed == 180 ? 180 : 40));
        Rect shown = tester.getRect(page);
        // The page is as wide as its container, whose height is less than the page's until the end.
        Rect container = Rect.fromLTRB(shown.left, shown.top, shown.right,
            tester.getRect(find.ancestor(of: page, matching: find.byType(Stack)).first).bottom);
        expect(shown.width, inExclusiveRange(100, 400));
        ByteData pixels = (await tester.runAsync(() async {
          ui.Image image = await (tester.binding.renderViews.first.debugLayer! as OffsetLayer)
              .toImage(const Rect.fromLTWH(0, 0, 400, 800));
          return (await image.toByteData())!;
        }))!;
        Color at(Offset p) {
          int i = (p.dy.floor() * 400 + p.dx.floor()) * 4;
          return Color.fromARGB(pixels.getUint8(i + 3), pixels.getUint8(i), pixels.getUint8(i + 1),
              pixels.getUint8(i + 2));
        }

        for (Offset inside in [
          container.center,
          container.centerRight - const Offset(4, 0),
          container.bottomCenter - const Offset(0, 4),
          container.centerLeft + const Offset(4, 0),
        ]) {
          expect(at(inside), red, reason: "$elapsed ms, $inside in $container");
        }
        // Rounded corners cut the page off, and nothing shows outside of the container.
        expect(at(container.topLeft - const Offset(4, 4)), isNot(red));
      }
      await settle(tester);
    });
  });
}
