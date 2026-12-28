import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/navigationFramework.dart' show FadeIndexedStack;
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The work that a transaction row leaves out while a list scrolls: searching the tickers of the whole page when it
// goes, deriving the app's colors again when it comes, and building again when another row flashes.

Transaction _transaction(String pk) => Transaction(
      transactionPk: pk,
      name: "Row " + pk,
      amount: -5,
      note: "",
      categoryFk: "food",
      walletFk: "card",
      dateCreated: DateTime(2026, 12, 14, 9),
      income: false,
      paid: true,
      skipPaid: false,
    );

final TransactionCategory _category = TransactionCategory(
  categoryPk: "food",
  name: "Food",
  dateCreated: DateTime(2026),
  order: 0,
  income: false,
  archived: false,
);

Widget _row(String pk) => TransactionEntry(
      key: ValueKey(pk),
      listID: "row-work-test",
      openPage: const SizedBox.shrink(),
      transaction: _transaction(pk),
      category: _category,
    );

// The list of tickers that the animated widgets of the row register in.
ValueListenable<TickerModeData> _tickersOf(WidgetTester tester, String pk) {
  Iterable<Element> animated = find
      .descendant(of: find.byKey(ValueKey(pk)), matching: find.byType(AnimatedContainer))
      .evaluate();
  expect(animated, isNotEmpty);
  Set<ValueListenable<TickerModeData>> lists = {
    for (Element e in animated) TickerMode.getValuesNotifier(e),
  };
  return lists.single;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    globalSelectedID.value = {};
  });

  testWidgets("each row keeps the list of its own tickers", (tester) async {
    phoneScreen(tester, height: 900);
    await openTestDatabase(tester);
    Widget page({required bool enabled}) => Scaffold(
          body: TickerMode(
            enabled: enabled,
            child: Column(
              children: [
                const SizedBox(key: ValueKey("page"), height: 1),
                _row("a"),
                _row("b"),
              ],
            ),
          ),
        );
    await pumpExternalApp(tester, page(enabled: true));
    ValueListenable<TickerModeData> ofPage =
        TickerMode.getValuesNotifier(tester.element(find.byKey(const ValueKey("page"))));
    expect(_tickersOf(tester, "a"), isNot(same(ofPage)));
    expect(_tickersOf(tester, "a"), isNot(same(_tickersOf(tester, "b"))));
    expect(_tickersOf(tester, "a").value.enabled, true);

    // The rows of a page that is paused are paused too.
    await pumpExternalApp(tester, page(enabled: false));
    expect(_tickersOf(tester, "a").value.enabled, false);
  });

  testWidgets("a saved transaction flashes, and the other rows aren't built again", (tester) async {
    phoneScreen(tester, height: 900);
    await openTestDatabase(tester);
    await pumpExternalApp(tester, Scaffold(body: Column(children: [_row("a"), _row("b")])));
    await settle(tester);

    Set<String> flashed = {};
    Set<Object?> built = {};
    debugOnRebuildDirtyWidget = (element, _) {
      element.visitAncestorElements((row) {
        if (row.widget is! TransactionEntry) return true;
        built.add((row.widget as TransactionEntry).transaction.transactionPk);
        return false;
      });
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    flashTransaction("a");
    for (int i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      for (String pk in ["a", "b"]) {
        FlashingContainer row = tester.widget(
          find.descendant(of: find.byKey(ValueKey(pk)), matching: find.byType(FlashingContainer)).first,
        );
        if (row.isAnimating) flashed.add(pk);
      }
    }
    debugOnRebuildDirtyWidget = null;
    expect(flashed, {"a"});
    expect(built, {"a"});
  });

  testWidgets("the pages of the navigation bar keep their tickers apart", (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => const FadeIndexedStack(
            index: 0,
            children: [SizedBox(key: ValueKey("home")), SizedBox(key: ValueKey("transactions"))],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Element stack = tester.element(find.byType(FadeIndexedStack));
    Element home = tester.element(find.byKey(const ValueKey("home")));
    expect(TickerMode.getValuesNotifier(home), isNot(same(TickerMode.getValuesNotifier(stack))));
  });

  test("the app's color scheme is derived once for the same settings", () async {
    await loadTestSettings({"accentColor": "#3a86ff", "materialYou": true});
    ColorScheme dark = getColorScheme(Brightness.dark);
    expect(getColorScheme(Brightness.dark), same(dark));
    ColorScheme light = getColorScheme(Brightness.light);
    expect(light.brightness, Brightness.light);
    expect(getColorScheme(Brightness.dark), same(dark));

    for ((String, Object) change in [
      ("accentColor", "#ff5733"),
      ("materialYou", false),
      ("forceFullDarkBackground", true),
      ("accentColor", "#808080"),
    ]) {
      ColorScheme before = getColorScheme(Brightness.dark);
      appStateSettings[change.$1] = change.$2;
      expect(getColorScheme(Brightness.dark), isNot(same(before)), reason: change.$1);
    }
    // Gray accents have a scheme of their own.
    expect(getColorScheme(Brightness.dark).primary, getGrayScaleColorScheme(Brightness.dark).primary);
  });

  test("rows under one theme share the theme of their chips", () async {
    await loadTestSettings();
    ThemeData page = ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.green));
    ThemeData chips = withAppColorScheme(page);
    expect(chips.colorScheme.primary, getColorScheme(Brightness.light).primary);
    expect(chips.colorScheme.primary, isNot(page.colorScheme.primary));
    expect(withAppColorScheme(page), same(chips));
    appStateSettings["accentColor"] = "#ff5733";
    expect(withAppColorScheme(page).colorScheme.primary, getColorScheme(Brightness.light).primary);
    expect(withAppColorScheme(page), isNot(same(chips)));
  });
}
