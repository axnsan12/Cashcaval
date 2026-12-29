import 'dart:ui' show Tristate;

import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// What a screen reader finds in a list of transactions, stop by stop. Flutter keeps a tree of these stops while any
// app's accessibility service is on, and sends Android each row that a scroll moves in every frame. So a row must have
// no more stops than it needs.

/// Returns the stops in reading order. A stop has a text or an action. "[Pay?]" is a button, "# Monday" a heading, and "*"
/// marks a row that is selected.
List<String> screenReaderStops(WidgetTester tester) {
  List<String> stops = [];
  void visit(SemanticsNode node) {
    SemanticsData data = node.getSemanticsData();
    String text = [
      data.label.replaceAll("\n", ", ").replaceAll("\u202f", " "),
      if (data.tooltip != "") "(${data.tooltip})",
    ].where((t) => t != "").join(" ");
    bool hasTap = data.hasAction(SemanticsAction.tap);
    bool scrollsSideways = data.hasAction(SemanticsAction.scrollLeft) || data.hasAction(SemanticsAction.scrollRight);
    if (!node.isMergedIntoParent && (text != "" || hasTap || scrollsSideways)) {
      if (text == "") text = "unnamed";
      if (data.flagsCollection.isButton) text = "[$text]";
      if (data.flagsCollection.isHeader) text = "# $text";
      if (data.flagsCollection.isSelected == Tristate.isTrue) text = "* $text";
      if (scrollsSideways) text += " <scrolls sideways>";
      stops.add(text);
    }
    node.debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder).forEach(visit);
  }

  visit(tester.getSemantics(find.byType(CustomScrollView)));
  return stops;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late String compositePk;
  final DateTime day = DateTime(2026, 5, 4);
  TransactionWallet wallet(String pk, String name) => TransactionWallet(
        walletPk: pk,
        name: name,
        dateCreated: DateTime(2026),
        order: 0,
        currency: "usd",
        decimals: 2,
        archived: false,
      );
  final AllWallets wallets = AllWallets(
    list: [wallet("card", "Card"), wallet("savings", "Savings")],
    indexedByPk: {"card": wallet("card", "Card"), "savings": wallet("savings", "Savings")},
  );

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() async {
    globalExpandedComposites.value = {};
    globalSelectedID.value = {};
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    for (String w in ["card", "savings"]) {
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(w), name: wallets.indexedByPk[w]!.name, order: 0, currency: Value("usd")));
    }
    for ((String, String) c in [("0", "Balance Correction"), ("food", "Food"), ("home", "Home")]) {
      await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value(c.$1), name: c.$2, order: 0));
    }
  });
  tearDown(() => db.close());

  Future<void> add(String pk, String name, double amount, int hour,
      {String wallet = "card", String category = "food", String? pair, TransactionSpecialType? type}) {
    return db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: name,
          amount: amount,
          note: "",
          categoryFk: category,
          walletFk: Value(wallet),
          income: Value(amount > 0),
          paid: Value(type == null),
          type: Value(type),
          pairedTransactionFk: Value(pair),
          dateCreated: Value(day.add(Duration(hours: hour))),
        ));
  }

  Future<void> pumpList(WidgetTester tester) async {
    await loadTestSettings({"selectedWalletPk": "card", "showAccountLabelTagInTransactionEntry": true});
    AllComposites composites = (await tester.runAsync(() => loadAllComposites(db)))!;
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en")],
      path: "unused",
      assetLoader: const EnglishTranslations(),
      fallbackLocale: const Locale("en"),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: wallets),
            Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
            Provider<AllPeople>.value(value: AllPeople(list: [], byTransactionPk: {})),
            Provider<AllComposites>.value(value: composites),
          ],
          child: MaterialApp(
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  TransactionEntries(null, null, listID: "list", renderType: TransactionEntriesRenderType.slivers),
                ],
              ),
            ),
          ),
        ),
      ),
    ));
    await settle(tester, rounds: 10);
    addTearDown(() async {
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets("a row is one stop, and its button another", (tester) async {
    await tester.runAsync(() async {
      await add("coffee", "Coffee", -3, 9);
      await add("rent", "Rent", -500, 8, type: TransactionSpecialType.upcoming);
    });
    await pumpList(tester);
    expect(screenReaderStops(tester), [
      allOf(startsWith("# "), endsWith(", -3 USD")),
      "Coffee, Card, 9:00 AM, 3 USD",
      "Rent, Card, 8:00 AM, 500 USD",
      "[Pay?]",
    ]);
    SemanticsData row = tester.getSemantics(find.text("Coffee")).getSemanticsData();
    expect(row.hasAction(SemanticsAction.tap), true);
    expect(row.hasAction(SemanticsAction.longPress), true);
  });

  testWidgets("a list keeps one entry in the tree for each day and each row", (tester) async {
    await tester.runAsync(() async {
      for (int i = 0; i < 5; i++) {
        await add("tea$i", "Tea", -2, 8);
      }
    });
    await pumpList(tester);
    int entries = 0;
    void count(SemanticsNode node) {
      node.visitChildren((child) {
        entries++;
        count(child);
        return true;
      });
    }

    count(tester.getSemantics(find.text("Tea").first).parent!);
    expect(entries, 1 + 5);
  });

  testWidgets("a transfer", (tester) async {
    await tester.runAsync(() async {
      await add("out", "Saving", -20, 9, category: "0", pair: "in");
      await add("in", "Saving", 20, 9, wallet: "savings", category: "0", pair: "out");
    });
    await pumpList(tester);
    expect(screenReaderStops(tester), [
      startsWith("# "),
      "Saving, 9:00 AM, Card, 20 USD",
      "Savings, 20 USD",
    ]);
  });

  testWidgets("a receipt with its items", (tester) async {
    await tester.runAsync(() async {
      CompositeDraft draft = CompositeDraft(
        name: "Supermarket",
        walletPk: "card",
        date: day.add(const Duration(hours: 9)),
        items: [
          CompositeItemDraft(name: "Bread", amount: -4, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(name: "Soap", amount: -5, kind: CompositeItemKind.expense, categoryPk: "home"),
        ],
      );
      await saveComposite(db, draft);
      compositePk = draft.compositePk!;
    });
    await pumpList(tester);
    expect(
      screenReaderStops(tester),
      unorderedEquals([
        startsWith("# "),
        "Supermarket, Card, Home, Food, 9:00 AM, 9 USD",
        "[Expand, 2 items]",
      ]),
    );
    toggleCompositeExpanded(compositePk);
    await settle(tester, rounds: 10);
    expect(
      screenReaderStops(tester),
      unorderedEquals([
        startsWith("# "),
        "Supermarket, Card, Home, Food, 9:00 AM, 9 USD",
        "[Collapse, 2 items]",
        "Bread, Food, 4 USD",
        "Soap, 5 USD",
      ]),
    );
  });

  testWidgets("a selection", (tester) async {
    await tester.runAsync(() async {
      await add("coffee", "Coffee", -3, 9);
      await add("tea", "Tea", -2, 8);
    });
    await pumpList(tester);
    await tester.longPress(find.text("Coffee"));
    await settle(tester);
    expect(screenReaderStops(tester).skip(1), [
      "* Coffee, Card, 9:00 AM, 3 USD",
      "Tea, Card, 8:00 AM, 2 USD",
    ]);
  });

  testWidgets("the button of a row takes a screen reader's tap once", (tester) async {
    int taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: ActionButton(
        dealtWith: false,
        message: "Pay?",
        onTap: () => taps++,
        containerColor: null,
        iconColor: Colors.green,
        iconData: Icons.payments,
        padding: EdgeInsetsDirectional.zero,
      ),
    ));
    tester.semantics.tap(find.semantics.byLabel("Pay?"));
    await tester.pump();
    expect(taps, 1);
  });
}
