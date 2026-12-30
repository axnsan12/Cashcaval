import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/morePageTiles.dart';
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/settingsSearch/settingsEntries.dart'
    show SettingsActionEntry, SettingsPageEntry;
import 'package:budget/pages/settingsSearch/settingsSearchView.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/morePageEntries.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:budget/widgets/framework/navigation_bar/navigation_bar.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart' show getIsFullScreen;
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart' show NavigationTab;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide NavigationBar, NavigationDestination;
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/settings_search.dart';
import 'helpers/widget_harness.dart';

// The search on the More page: the field above the tiles, and what it finds.

final Finder field = find.byType(TextFormField);
final Finder tiles = find.byType(SettingsContainerOutlined);
final Finder resultRows = find.byType(SettingsSearchResultRow);

String fieldText(WidgetTester tester) =>
    tester.widget<TextFormField>(field).controller!.text;

Future<GlobalKey<MoreActionsPageState>> openMore(
  WidgetTester tester, {
  double width = 360,
  double height = 760,
  double textScale = 1,
  Locale locale = const Locale("en"),
  Widget Function(Widget page)? around,
}) async {
  phoneScreen(tester, width: width, height: height);
  await openTestDatabase(tester);
  GlobalKey<MoreActionsPageState> key = GlobalKey();
  Widget page = MoreActionsPage(key: key);
  await pumpExternalApp(
    tester,
    around?.call(page) ?? page,
    textScale: textScale,
    locale: locale,
  );
  return key;
}

/// Presses Back. Returns whether something on the page took it.
Future<bool> back(WidgetTester tester) async {
  bool taken = await navigatorKey.currentState!.maybePop();
  await settle(tester);
  return taken;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    // A text that an earlier test loaded never arrives in the fake time of a later one.
    rootBundle.clear();
    secretStore = MemorySecretStore();
    await loadTestSettings({"selectedWalletPk": "card"});
  });

  group('the field', () {
    testWidgets('is above the tiles, and the results take their place', (tester) async {
      await openMore(tester);
      expect(field, findsOneWidget);
      expect(find.text("Search pages and settings"), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);
      Rect first = tester.getRect(tiles.first);
      expect(tester.getRect(field).bottom, lessThanOrEqualTo(first.top));

      await search(tester, "header height");
      expect(tiles, findsNothing);
      expect(results(tester), [("Header Height", "Theme & Style")]);

      await tester.tap(find.byKey(const ValueKey("settings-search-clear")));
      await settle(tester);
      expect(resultRows, findsNothing);
      expect(tester.getRect(tiles.first), first);
    });

    testWidgets('says when nothing matches', (tester) async {
      await openMore(tester);
      await search(tester, "zzz");
      expect(find.byType(NoResults), findsOneWidget);
      expect(find.text("No pages or settings found."), findsOneWidget);
    });

    testWidgets('leaves the tiles where they are when it gets the keyboard', (tester) async {
      await openMore(tester);
      Rect first = tester.getRect(tiles.first);
      Rect before = tester.getRect(field);
      await tester.tap(field);
      await settle(tester);
      expect(tester.testTextInput.isVisible, isTrue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await settle(tester);
      expect(tester.getRect(tiles.first), first);
      expect(tester.getRect(field), before);
    });

    testWidgets('is not there while the page is edited, and is empty after', (tester) async {
      await openMore(tester);
      await search(tester, "goals");
      await tester.tap(find.byTooltip("Edit Page"));
      await settle(tester);
      expect(find.byType(MorePagesEditor), findsOneWidget);
      expect(field, findsNothing);
      await tester.tap(find.byTooltip("Done"));
      await settle(tester);
      expect(fieldText(tester), "");
      expect(tiles, findsWidgets);
    });

    testWidgets('is one field with side navigation, above the tiles and the settings', (
      tester,
    ) async {
      await openMore(tester, width: 1300, height: 1400);
      expect(field, findsOneWidget);
      expect(find.byType(SettingsRootCards), findsOneWidget);
      double bottom = tester.getRect(field).bottom;
      expect(bottom, lessThanOrEqualTo(tester.getRect(tiles.first).top));
      expect(
        tester.getRect(tiles.last).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(SettingsCard).first).top),
      );
      await search(tester, "tags");
      expect(tiles, findsNothing);
      expect(find.byType(SettingsRootCards), findsNothing);
      expect(results(tester).first, ("Tags", "General"));
      // The settings are on this page.
      await search(tester, "settings & customization");
      expect(titles(tester), isNot(contains("Settings & Customization")));
    });

    // With a screen reader on, the web app's text field loses its text when the
    // field moves in the accessibility tree.
    testWidgets('stays in its own group for screen readers', (tester) async {
      SemanticsHandle semantics = tester.ensureSemantics();
      List<(int, String)> nodes() {
        List<(int, String)> found = [];
        SemanticsNode? node = tester.getSemantics(find.byType(EditableText)).parent;
        while (node != null) {
          found.add((node.id, node.label));
          node = node.parent;
        }
        return found;
      }

      await openMore(tester);
      List<(int, String)> first = nodes();
      await search(tester, "goals");
      expect(titles(tester), isNotEmpty);
      expect(nodes(), first);
      await search(tester, "goalz");
      expect(find.byType(NoResults), findsOneWidget);
      expect(nodes(), first);
      semantics.dispose();
    });
  });

  group('the results', () {
    // What a user sees on a tile, and the page that the tile opens.
    for (String language in ["en", "ro"]) {
      for (double width in [360, 1300]) {
        testWidgets('have each tile by its name, in $language at $width', (tester) async {
          await loadTestSettings({
            "selectedWalletPk": "card",
            for (String key in defaultMorePageOrder)
              if (key != "morePageSettings") key: false,
          });
          await openMore(tester, width: width, height: 4000, locale: Locale(language));
          BuildContext context = tester.element(field);
          for (String key in defaultMorePageOrder) {
            if (key == "morePageTransactions") continue;
            if (key == "morePageSettings" && getIsFullScreen(context)) continue;
            String label = morePageEntryLabel(key);
            await search(tester, label);
            List<SettingsSearchResult> found = [
              for (SettingsSearchResultRow row
                  in tester.widgetList<SettingsSearchResultRow>(resultRows))
                row.result,
            ];
            Widget? page = morePageEntryPage(key);
            bool opensTheSame(SettingsSearchResult result) => switch (result.entry) {
              // A button of the page, such as Add Shadow Account, is another result.
              SettingsActionEntry _ => false,
              SettingsPageEntry entry when page != null =>
                entry.page().runtimeType == page.runtimeType,
              // The sync tile, and the tiles that open a sheet or a website.
              _ => page == null && result.title.toLowerCase() == label.toLowerCase(),
            };
            // One tile, one result.
            expect(found.where(opensTheSame).length, 1, reason: label);
          }
        });
      }
    }

    testWidgets('of one letter are many, and only those near the screen are built', (tester) async {
      await openMore(tester);
      await search(tester, "s");
      SettingsCard card = tester.widget(find.byType(SettingsCard));
      expect(card.children.length, greaterThan(100));
      expect(resultRows.evaluate().length, inInclusiveRange(10, 40));
      // The rows below come while the list scrolls.
      for (int i = 0; i < 60 && find.byWidget(card.children.last).evaluate().isEmpty; i++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
        await settle(tester);
      }
      expect(find.byWidget(card.children.last), findsOneWidget);
    });

    testWidgets('have the settings that a tile also opens once', (tester) async {
      await openMore(tester, height: 2400);
      await search(tester, "accounts");
      expect(results(tester).first, ("Accounts", ""));
      expect(results(tester), isNot(contains(("Accounts", "General"))));
      await search(tester, "feedback");
      expect(titles(tester).where((title) => title == "Feedback"), hasLength(1));
      expect(results(tester).first, ("Feedback", ""));
      await search(tester, "faq");
      expect(results(tester), [("FAQ", "")]);
      // They have no tile, only a place in Edit Data.
      for (String label in ["Tags", "People", "Merchant Names", "Receipt Items"]) {
        await search(tester, label);
        expect(results(tester).where((result) => result.$1 == label), [(label, "General")]);
      }
      // Another page than the tile's: the editor of the goals.
      await search(tester, "goals");
      expect(results(tester).take(2), [("Goals", ""), ("Goals", "General")]);
    });

    testWidgets('tell a list of budgets from their editor', (tester) async {
      await loadTestSettings({"customNavBarShortcut2": "goals"});
      await openMore(tester);
      await search(tester, "budgets");
      expect(results(tester).take(2), [("Budgets", ""), ("Budgets", "General")]);
      appStateSettings["customNavBarShortcut2"] = "budgets";
      await search(tester, "budget");
      expect(results(tester), contains(("Budgets", "")));
      expect(results(tester), isNot(contains(("Budgets", "General"))));
    });

    testWidgets('match other words for a tile', (tester) async {
      await openMore(tester, height: 2400);
      for ((String, String) word in [
        ("debts", "Loans"),
        ("recurring", "Subscriptions"),
        ("overdue", "Scheduled"),
        ("help", "FAQ"),
        ("savings", "Goals"),
        ("hashtags", "Tags"),
        ("reports", "All Spending Summary"),
        ("find transactions", "Search"),
      ]) {
        await search(tester, word.$1);
        expect(titles(tester), contains(word.$2), reason: word.$1);
      }
    });

    testWidgets('open a page that the user hid, and the search stays for the way back', (
      tester,
    ) async {
      await loadTestSettings({"selectedWalletPk": "card", "morePageGoals": false});
      await openMore(tester);
      expect(find.text("Goals"), findsNothing);
      await search(tester, "goals");
      await tester.tap(resultRows.first);
      await settle(tester);
      expect(find.byType(ObjectivesListPage), findsOneWidget);
      expect(await back(tester), isTrue);
      expect(find.byType(ObjectivesListPage), findsNothing);
      expect(fieldText(tester), "goals");
      expect(results(tester).first, ("Goals", ""));
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets('open the sheet of a tile without a page', (tester) async {
      await openMore(tester);
      await search(tester, "edit data");
      expect(results(tester), [("Edit Data", "")]);
      await tester.tap(resultRows.first);
      await settle(tester);
      expect(find.byType(EditDataGrid), findsOneWidget);
      expect(find.byType(EditWalletsPage), findsNothing);
    });
  });

  group('leaving the search', () {
    testWidgets('Back empties the field, then leaves the page', (tester) async {
      await openMore(tester);
      expect(await back(tester), isFalse);
      await tester.tap(field);
      await search(tester, "goals");
      expect(await back(tester), isTrue);
      expect(fieldText(tester), "");
      expect(tiles, findsWidgets);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(await back(tester), isFalse);
    });

    testWidgets('Back is not taken while another tab is in front', (tester) async {
      ValueNotifier<bool> shown = ValueNotifier(true);
      await openMore(
        tester,
        around: (page) => NavigationTab(shown: shown, child: page),
      );
      await search(tester, "goals");
      shown.value = false;
      await settle(tester);
      expect(await back(tester), isFalse);
      expect(fieldText(tester), "goals");
      shown.value = true;
      await settle(tester);
      expect(await back(tester), isTrue);
      expect(fieldText(tester), "");
    });

    testWidgets('a second tap on More shows the start of the page', (tester) async {
      GlobalKey<MoreActionsPageState> page = await openMore(tester);
      double top = tester.getRect(field).top;
      await search(tester, "a");
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
      await settle(tester);
      expect(tester.getRect(field).top, lessThan(top));
      page.currentState!.scrollToTop();
      await settle(tester);
      expect(fieldText(tester), "");
      expect(tester.getRect(field).top, top);
      expect(tiles, findsWidgets);
    });
  });

  group('the layout', () {
    for (String language in ["en", "ro"]) {
      for (double scale in [1.0, 1.5]) {
        testWidgets('at 360 dp in $language, text scale $scale', (tester) async {
          await openMore(
            tester,
            height: 2400,
            textScale: scale,
            locale: Locale(language),
          );
          // In line with the tiles, and then with the results.
          Rect box = tester.getRect(field);
          expect(box.left, tester.getRect(tiles.first).left);
          expect(box.right, tester.getRect(tiles.first).right);
          Finder hint = find.text("search-pages-and-settings".tr());
          expect(tester.getRect(hint).right, lessThanOrEqualTo(box.right - 13));
          expect(tester.getRect(hint).height, lessThan(box.height));

          await search(tester, language == "en" ? "bills" : "facturi");
          expect(results(tester).length, greaterThan(2));
          expect(tester.getRect(field), box);
          Rect clear = tester.getRect(find.byKey(const ValueKey("settings-search-clear")));
          expect(clear.right, lessThanOrEqualTo(box.right));
          double previous = box.bottom;
          for (Element element in resultRows.evaluate()) {
            Rect row = tester.getRect(find.byWidget(element.widget));
            expect(row.left, box.left);
            expect(row.right, box.right);
            expect(row.top, greaterThanOrEqualTo(previous));
            previous = row.bottom;
          }
        });
      }
    }

    testWidgets('ends the results above a floating navigation bar', (tester) async {
      await loadTestSettings({
        "selectedWalletPk": "card",
        "androidFloatingTabBar": true,
        "customNavBarShortcut0": "home",
        "customNavBarShortcut1": "transactions",
        "customNavBarShortcut2": "allSpending",
      });
      await openMore(
        tester,
        around: (page) => NavigationBarScaffold(
          body: page,
          bottomNavigationBar: BottomNavBar(
            currentNavigationStackedIndex: 3,
            onChanged: (_) {},
          ),
        ),
      );
      await search(tester, "a");
      // The list estimates its end until it lays out the last widget.
      ScrollPosition position = tester
          .state<ScrollableState>(
            find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
          )
          .position;
      double end = -1;
      while (end != position.maxScrollExtent) {
        end = position.maxScrollExtent;
        position.jumpTo(end);
        await settle(tester);
      }
      expect(
        tester.getRect(resultRows.last).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(NavigationBar)).top),
      );
    });
  });
}
