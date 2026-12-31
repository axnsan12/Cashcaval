import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/widgets/transactionItems/itemRows.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The box with the items of a transaction, without the page around it.
void main() {
  TransactionWallet wallet(String pk, String name) => TransactionWallet(
        walletPk: pk,
        name: name,
        colour: "#ff0000",
        dateCreated: DateTime(2026),
        order: 0,
        currency: "usd",
        decimals: 2,
        archived: false,
      );
  TransactionCategory category(String pk, String name) => TransactionCategory(
        categoryPk: pk,
        name: name,
        colour: "#00aa00",
        iconName: "groceries.png",
        dateCreated: DateTime(2026),
        order: 0,
        income: false,
        archived: false,
      );
  CompositeItemDraft item(String name, double amount, {String? category = "food"}) =>
      CompositeItemDraft(
        name: name,
        amount: amount,
        kind: CompositeItemKind.expense,
        categoryPk: category,
      );

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  late List<Object?> calls;

  Future<TransactionItems> pumpBox(WidgetTester tester, CompositeDraft draft,
      {double textScale = 1, int photos = 0, bool loading = false}) async {
    await loadTestSettings({"selectedWalletPk": "card"});
    tester.view.physicalSize = const Size(360, 1400);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    calls = [];
    TransactionItems items = TransactionItems(draft);
    addTearDown(items.dispose);
    List<TransactionWallet> accounts = [wallet("card", "Card"), wallet("savings", "Savings")];
    Map<String, TransactionCategory> categories = {
      if (!loading)
        for (TransactionCategory c in [category("food", "Food"), category("home", "Home")])
          c.categoryPk: c
    };
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en")],
      path: "unused",
      assetLoader: const EnglishTranslations(),
      fallbackLocale: const Locale("en"),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(
              value: AllWallets(
                list: accounts,
                indexedByPk: {for (TransactionWallet w in accounts) w.walletPk: w},
              ),
            ),
            Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
          ],
          child: MaterialApp(
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home: Scaffold(
              body: SingleChildScrollView(
                child: ListenableBuilder(
                  listenable: items,
                  builder: (context, _) => TransactionItemsBox(
                    items: items,
                    categories: categories,
                    onEdit: calls.add,
                    onScan: () => calls.add("scan"),
                    photosToAttach: photos,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await settle(tester);
    return items;
  }

  CompositeDraft bill({double? total, List<CompositeItemDraft>? list}) => CompositeDraft(
        walletPk: "card",
        date: DateTime(2026, 6, 1, 12),
        total: total,
        categoryPk: "food",
        items: list ?? [item("Milk", -6.4), item("Dish soap", -6.9, category: "home"), item("Bread", -10)],
      );

  for (double textScale in [1.0, 1.5]) {
    testWidgets('rows, the open amount and the buttons fit a 360 dp screen, at $textScale', (tester) async {
      await pumpBox(tester, bill(total: -84.2), textScale: textScale, photos: 2);
      expect(tester.takeException(), isNull);
      expect(find.text("3 items · 2 categories"), findsOneWidget);
      expect(find.byType(TransactionItemRow), findsNWidgets(3));
      expect(find.text("Not itemized"), findsOneWidget);
      expect(find.byKey(const ValueKey("receipt-photos-pending")), findsOneWidget);
      // The names start at one line, with and without chips.
      double left(String text) => tester.getTopLeft(find.text(text)).dx;
      expect(left("Milk"), left("Dish soap"));
      for (Element row in find.byType(TransactionItemRow).evaluate()) {
        Rect rect = tester.getRect(find.byWidget(row.widget));
        expect(rect.left, greaterThanOrEqualTo(13));
        expect(rect.right, lessThanOrEqualTo(360 - 13));
      }
    });
  }

  testWidgets('taps reach the page with the item they are about', (tester) async {
    await pumpBox(tester, bill(total: -84.2));
    await tester.tap(find.text("Dish soap"));
    await tester.tap(find.byKey(const ValueKey("add-item")));
    // What is not itemized has the category of the whole transaction, so there is nothing to pick.
    await tester.tap(find.byKey(const ValueKey("not-itemized")), warnIfMissed: false);
    await tester.tap(find.byKey(const ValueKey("scan-receipt")));
    expect(calls, [1, null, "scan"]);
  });

  testWidgets('the open amount names the category of the whole', (tester) async {
    Finder open(String text) =>
        find.descendant(of: find.byKey(const ValueKey("not-itemized")), matching: find.text(text));
    TransactionItems items = await pumpBox(tester, bill(total: -84.2));
    expect((open("Food").evaluate().length, open("Home").evaluate().length), (1, 0));
    items.draft.setRootCategory((categoryPk: "home", subCategoryPk: null));
    items.labelsChanged();
    await tester.pump();
    expect((open("Food").evaluate().length, open("Home").evaluate().length), (0, 1));
  });

  testWidgets('more than the total offers no category', (tester) async {
    await pumpBox(tester, bill(total: -20));
    expect(find.textContaining("Not itemized"), findsNothing);
    await tester.tap(find.byKey(const ValueKey("not-itemized")), warnIfMissed: false);
    expect(calls, isEmpty);
  });

  testWidgets('dragging an item by its handle moves it', (tester) async {
    TransactionItems items = await pumpBox(tester, bill());
    List<String> names() => [for (CompositeItemDraft i in items.draft.items) i.name];
    Future<void> drag(String from, String to, double beyond) async {
      Offset handle(String name) => tester.getCenter(find.descendant(
          of: find.ancestor(of: find.text(name), matching: find.byType(TransactionItemRow)),
          matching: find.byIcon(Icons.drag_indicator_rounded)));
      Offset start = handle(from);
      Offset end = handle(to) + Offset(0, beyond);
      TestGesture gesture = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 200));
      for (int step = 1; step <= 10; step++) {
        await gesture.moveTo(Offset.lerp(start, end, step / 10)!);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await gesture.up();
      await settle(tester);
    }

    await drag("Milk", "Dish soap", 10);
    expect(names(), ["Dish soap", "Milk", "Bread"]);
    await drag("Bread", "Dish soap", -10);
    expect(names(), ["Bread", "Dish soap", "Milk"]);
  });

  testWidgets('Keep Total turns the open amount on and off', (tester) async {
    TransactionItems items = await pumpBox(tester, bill(total: -84.2));
    await tester.tap(find.byKey(const ValueKey("keep-total")));
    await settle(tester);
    expect(find.text("Not itemized"), findsNothing);
    expect(items.total, closeTo(-23.3, 1e-9));
    await tester.tap(find.byKey(const ValueKey("keep-total")));
    await settle(tester);
    expect(find.text("Not itemized"), findsOneWidget);
    expect(items.total, -84.2);
  });
}
