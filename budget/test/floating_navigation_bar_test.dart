import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:budget/widgets/framework/navigation_bar/navigation_bar.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:flutter/material.dart'
    hide NavigationBar, NavigationDestination;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

const Size phone = Size(412, 900);
const double systemInset = 24;

/// Pumps [body] in the navigation framework's Scaffold, above the bar, on a
/// phone-sized screen with a 24 pixel gesture area.
Future<void> pumpFramework(
  WidgetTester tester, {
  Map<String, dynamic> settings = const {},
  Widget body = const SizedBox.expand(),
}) async {
  await loadTestSettings({
    "customNavBarShortcut0": "home",
    "customNavBarShortcut1": "transactions",
    "customNavBarShortcut2": "allSpending",
    ...settings,
  });
  tester.view.physicalSize = phone;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(bottom: systemInset);
  tester.view.viewPadding = const FakeViewPadding(bottom: systemInset);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: getLightTheme(),
      home: NavigationBarScaffold(
        body: body,
        bottomNavigationBar: BottomNavBar(
          currentNavigationStackedIndex: 0,
          onChanged: (_) {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Records what a page under the bar reads from its context.
class BodyProbe extends StatelessWidget {
  const BodyProbe({required this.onBuild, super.key});
  final void Function(BuildContext context) onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild(context);
    return const SizedBox.expand();
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  group('floating bar rules', () {
    test(
      'the bar floats only with the switch, Android style and no sidebar',
      () {
        Map<String, dynamic> on = {"androidFloatingTabBar": true};
        expect(
          floatingNavigationBarEnabled({}, iOS: false, sideNavigation: false),
          isFalse,
        );
        expect(
          floatingNavigationBarEnabled(on, iOS: false, sideNavigation: false),
          isTrue,
        );
        expect(
          floatingNavigationBarEnabled(on, iOS: true, sideNavigation: false),
          isFalse,
        );
        expect(
          floatingNavigationBarEnabled(on, iOS: false, sideNavigation: true),
          isFalse,
        );
      },
    );

    test('pages add nothing while the bar does not float', () {
      expect(
        floatingNavigationBarInset(floating: false, systemBottomInset: 24),
        0,
      );
    });

    test('pages add the bar and its bottom margin while it floats', () {
      expect(
        floatingNavigationBarInset(floating: true, systemBottomInset: 24),
        80 + 30,
      );
      expect(
        floatingNavigationBarInset(floating: true, systemBottomInset: 48),
        80 + 54,
      );
      // Without a system inset the bar keeps the side margin below it.
      expect(
        floatingNavigationBarInset(floating: true, systemBottomInset: 0),
        80 + 15,
      );
    });

    test('the floating bar keeps 15 pixels from the sides', () {
      EdgeInsetsDirectional margin = floatingNavigationBarMargin(24);
      expect(margin.start, 15);
      expect(margin.end, 15);
      expect(margin.bottom, 30);
    });
  });

  group('bar shape', () {
    testWidgets('the normal bar spans the screen and pads nothing', (
      tester,
    ) async {
      late double bodyPadding;
      late double bodyInset;
      late double fabInset;
      await pumpFramework(
        tester,
        body: BodyProbe(
          onBuild: (context) {
            bodyPadding = MediaQuery.paddingOf(context).bottom;
            bodyInset = floatingNavigationBarInsetOf(context);
            fabInset = getBottomInsetOfFAB(context);
          },
        ),
      );
      expect(find.byType(FloatingNavigationBarCard), findsNothing);
      Rect bar = tester.getRect(find.byType(NavigationBar));
      expect(bar.left, 0);
      expect(bar.right, phone.width);
      expect(bar.bottom, phone.height);
      expect(bar.height, navigationBarHeight + systemInset);
      expect(bodyPadding, 0);
      expect(bodyInset, 0);
      expect(fabInset, 15);
      BuildContext outside = tester.element(find.byType(NavigationBarScaffold));
      expect(getHeightNavigationSidebar(outside), bar.height);
    });

    testWidgets('the floating bar is a rounded card above the gesture area', (
      tester,
    ) async {
      late double bodyPadding;
      late double bodyInset;
      late double fabInset;
      await pumpFramework(
        tester,
        settings: {"androidFloatingTabBar": true},
        body: BodyProbe(
          onBuild: (context) {
            bodyPadding = MediaQuery.paddingOf(context).bottom;
            bodyInset = floatingNavigationBarInsetOf(context);
            fabInset = getBottomInsetOfFAB(context);
          },
        ),
      );
      expect(find.byType(FloatingNavigationBarCard), findsOneWidget);
      Rect bar = tester.getRect(find.byType(NavigationBar));
      expect(bar.left, 15);
      expect(bar.right, phone.width - 15);
      expect(bar.height, navigationBarHeight);
      expect(bar.bottom, phone.height - 30);
      ClipRRect clip = tester.widget<ClipRRect>(
        find
            .descendant(
              of: find.byType(FloatingNavigationBarCard),
              matching: find.byType(ClipRRect),
            )
            .first,
      );
      expect(
        clip.borderRadius,
        BorderRadius.circular(floatingNavigationBarRadius),
      );

      // The Scaffold gives the page the height the helper computes.
      double inset = floatingNavigationBarInset(
        floating: true,
        systemBottomInset: 24,
      );
      expect(bodyPadding, inset);
      expect(bodyInset, inset);
      expect(phone.height - bar.top, inset);
      // Both action buttons sit 15 pixels above the card.
      expect(fabInset, inset + 15);
      BuildContext outside = tester.element(find.byType(NavigationBarScaffold));
      expect(getHeightNavigationSidebar(outside), inset);
    });

    testWidgets('the keyboard opens over the floating bar', (tester) async {
      late double bodyPadding;
      await pumpFramework(
        tester,
        settings: {"androidFloatingTabBar": true},
        body: BodyProbe(
          onBuild: (context) {
            bodyPadding = MediaQuery.paddingOf(context).bottom;
          },
        ),
      );
      Rect before = tester.getRect(find.byType(NavigationBar));
      double paddingBefore = bodyPadding;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(NavigationBar)), before);
      expect(bodyPadding, paddingBefore);
    });

    testWidgets('the iOS bar never floats', (tester) async {
      await pumpFramework(
        tester,
        settings: {"androidFloatingTabBar": true, "iOSEmulate": true},
      );
      expect(find.byType(FloatingNavigationBarCard), findsNothing);
    });

    testWidgets('left-handed access still mirrors the floating bar', (
      tester,
    ) async {
      await pumpFramework(
        tester,
        settings: {"androidFloatingTabBar": true, "leftHandedNavbar": true},
      );
      expect(find.byType(FloatingNavigationBarCard), findsOneWidget);
      expect(
        tester.getCenter(find.text("more").first).dx,
        lessThan(tester.getCenter(find.text("home").first).dx),
      );
      expect(tester.getRect(find.byType(NavigationBar)).left, 15);
    });

    testWidgets('a page list scrolls its last item above the floating bar', (
      tester,
    ) async {
      ScrollController controller = ScrollController();
      await pumpFramework(
        tester,
        settings: {"androidFloatingTabBar": true},
        body: PageFramework(
          title: "page",
          scrollController: controller,
          listWidgets: [
            for (int i = 0; i < 30; i++)
              SizedBox(height: 60, key: ValueKey("row $i")),
          ],
        ),
      );
      // The list estimates its extent until it lays out every row, so jump
      // to the end until the end stops moving.
      double end = -1;
      while (end != controller.position.maxScrollExtent) {
        end = controller.position.maxScrollExtent;
        controller.jumpTo(end);
        await tester.pumpAndSettle();
      }
      Rect last = tester.getRect(find.byKey(ValueKey("row 29")));
      Rect bar = tester.getRect(find.byType(NavigationBar));
      expect(last.bottom, lessThanOrEqualTo(bar.top));
    });

    testWidgets('a list view like Home pads itself above the floating bar', (
      tester,
    ) async {
      await pumpFramework(
        tester,
        settings: {"androidFloatingTabBar": true},
        body: ListView(
          children: [
            for (int i = 0; i < 30; i++)
              SizedBox(height: 60, key: ValueKey("row $i")),
          ],
        ),
      );
      await tester.dragUntilVisible(
        find.byKey(ValueKey("row 29")),
        find.byType(ListView),
        const Offset(0, -300),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      Rect last = tester.getRect(find.byKey(ValueKey("row 29")));
      Rect bar = tester.getRect(find.byType(NavigationBar));
      expect(last.bottom, lessThanOrEqualTo(bar.top));
    });
  });

  group('settings sheet', () {
    BoxDecoration? previewDecoration(WidgetTester tester) {
      return tester
              .widget<AnimatedContainer>(
                find.byKey(ValueKey("navigation-bar-preview")),
              )
              .decoration
          as BoxDecoration?;
    }

    testWidgets('the switch writes the key and rounds the preview', (
      tester,
    ) async {
      await loadTestSettings();
      expect(appStateSettings["androidFloatingTabBar"], isFalse);
      await tester.pumpWidget(cashcavalTestApp(NavigationBarSettings()));
      expect(previewDecoration(tester), isNull);

      await tester.tap(find.text("floating-navigation-bar"));
      await tester.pumpAndSettle();
      expect(appStateSettings["androidFloatingTabBar"], isTrue);
      expect(
        previewDecoration(tester)?.borderRadius,
        BorderRadius.circular(floatingNavigationBarRadius),
      );

      await tester.tap(find.text("floating-navigation-bar"));
      await tester.pumpAndSettle();
      expect(appStateSettings["androidFloatingTabBar"], isFalse);
      expect(previewDecoration(tester), isNull);
    });

    testWidgets('iOS shows no floating switch', (tester) async {
      await loadTestSettings({"iOSEmulate": true});
      await tester.pumpWidget(cashcavalTestApp(NavigationBarSettings()));
      expect(find.text("floating-navigation-bar"), findsNothing);
    });
  });
}
