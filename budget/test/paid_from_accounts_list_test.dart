import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/transactionEntry/transferPairHeader.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/shown_amounts.dart';
import 'helpers/widget_harness.dart';

// A purchase that several accounts paid, in lists of all accounts and of some of them.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    currenciesJSON = jsonDecode(File("assets/static/generated/currencies.json").readAsStringSync());
    await loadAppFonts();
  });
  tearDownAll(() => currenciesJSON = {});
  setUp(() {
    globalExpandedComposites.value = {};
    globalSelectedID.value = {};
  });
  tearDown(() => privateMode.value = const PrivateMode());

  CompositeItemDraft bought(double amount, [String name = ""]) => CompositeItemDraft(
      name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: "food");
  CompositeItemDraft paidFrom(String wallet, double amount, {double? leg}) => CompositeItemDraft(
      amount: amount, kind: CompositeItemKind.transfer, transferWalletPk: wallet, legAmount: leg);

  // Saves a purchase of the card and shows the list of `accounts`, or of all of them. Returns the purchase.
  Future<CompositeDraft> show(
    WidgetTester tester, {
    required double paidByCard,
    required List<CompositeItemDraft> items,
    String name = "Garden Depot",
    List<String>? accounts,
    List<String>? categories,
    double textScale = 1,
    Future<void> Function(MatchingFixture f)? also,
  }) async {
    MatchingFixture f = await openReviewFixture(tester);
    CompositeDraft draft = CompositeDraft(
        name: name, walletPk: "card", date: daysAgo(3), total: paidByCard, categoryPk: "food", items: items);
    AllComposites composites = await dbWork(tester, () async {
      appStateSettings.addAll({
        "customNumberFormat": true,
        "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
      });
      await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
      await saveComposite(f.db, draft);
      await also?.call(f);
      return loadAllComposites(f.db);
    });
    await pumpAndRun(
      tester,
      (context) => Navigator.of(context).push(MaterialPageRoute(
        builder: (context) => Provider<AllComposites>.value(
          value: composites,
          child: Scaffold(
            body: SingleChildScrollView(
              child: TransactionEntries(null, null,
                  walletFks: accounts ?? const [],
                  categoryFks: categories,
                  renderType: TransactionEntriesRenderType.nonSlivers,
                  listID: "list"),
            ),
          ),
        ),
      )),
      size: const Size(360, 900),
      textScale: textScale,
    );
    return draft;
  }

  // The texts of the amounts in `row`, from the top down.
  List<String> amounts(WidgetTester tester, Finder row) {
    Finder found = find.descendant(of: row, matching: find.byType(TransactionEntryAmount));
    List<(double, String)> shown = [
      for (int i = 0; i < found.evaluate().length; i++)
        if (find.descendant(of: found.at(i), matching: find.byType(RichText)) case Finder texts
            when texts.evaluate().isNotEmpty)
          (
            tester.getTopLeft(found.at(i)).dy,
            [
              for (Element text in texts.evaluate())
                if ((text.widget as RichText).text.toPlainText() case String plain when plain.contains(RegExp(r"\d")))
                  plain
            ].join(" "),
          ),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return [for (var (_, String text) in shown) text];
  }

  // The names of the chips in `row`, in reading order.
  List<String> chips(WidgetTester tester, Finder row) {
    Finder found = find.descendant(
        of: row, matching: find.byWidgetPredicate((w) => w is TransactionTag || w is AccountTag));
    Map<String, double> places = {};
    for (int i = 0; i < found.evaluate().length; i++) {
      Widget tag = tester.widget(found.at(i));
      Offset place = tester.getTopLeft(found.at(i));
      places[tag is AccountTag ? tag.name : (tag as TransactionTag).name] = place.dy * 1000 + place.dx;
    }
    return [...places.keys]..sort((a, b) => places[a]!.compareTo(places[b]!));
  }

  final Finder header = find.byType(CompositeHeaderRow);
  final Finder row = find.byType(TransactionEntry);

  for (double textScale in [1.0, 1.3]) {
    testWidgets("all accounts: the price, and a line for each account, at $textScale", (tester) async {
      await show(tester, paidByCard: -300, items: [bought(-340), paidFrom("cash", 40)], textScale: textScale);
      expect((header.evaluate().length, row.evaluate().length), (1, 0));
      expect(find.descendant(of: header, matching: find.text("Garden Depot")), findsOneWidget);
      expect(amounts(tester, header), ["lei340", "lei300", "lei40"]);
      expect(chips(tester, header), ["Card", "Cash"]);
      // The chips stand level with their amounts, below the price.
      expect(tester.getCenter(find.text("Cash")).dy, closeTo(tester.getCenter(find.text("lei40")).dy, 6));
      expect(find.byType(CompositeItemRow), findsNothing);
      expect(find.textContaining("item"), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets("four accounts, one of them in euro, with items, at $textScale", (tester) async {
      CompositeDraft draft = await show(tester, paidByCard: -150, textScale: textScale, items: [
        bought(-90, "Flowers"),
        bought(-70, "Soil"),
        bought(-280),
        paidFrom("cash", 40),
        paidFrom("euro", 100, leg: 20),
        paidFrom("savings", 150),
      ]);
      expect((header.evaluate().length, row.evaluate().length), (1, 0));
      expect(amounts(tester, header), ["lei440", "lei150", "lei40", "€20", "lei150"]);
      // The accounts have no chip beside the title, whose only chip is that of the items.
      expect(chips(tester, header), ["2 items", "Card", "Cash", "Euro", "Savings"]);
      await tester.tap(find.byKey(ValueKey("composite-chevron-${draft.compositePk}")));
      await settle(tester);
      // What is not itemized has no row.
      List<String> items = [
        for (CompositeItemRow item in tester.widgetList<CompositeItemRow>(find.byType(CompositeItemRow)))
          item.item.name
      ];
      expect(items, ["Flowers", "Soil"]);
      expect(tester.getTopLeft(find.text("Flowers")).dy, greaterThan(tester.getBottomLeft(find.text("Savings")).dy));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("the main account alone: what it paid, and the others in chips", (tester) async {
    await show(tester,
        paidByCard: -300, accounts: ["card"], items: [bought(-90, "Flowers"), bought(-250), paidFrom("cash", 40)]);
    expect(amounts(tester, header), ["lei300"]);
    expect(chips(tester, header), ["Card", "← Cash", "1 item"]);
    expect(tester.takeException(), isNull);
  });

  testWidgets("another account alone: the purchase, with its own account first", (tester) async {
    await show(tester, paidByCard: -300, accounts: ["cash"], items: [bought(-340), paidFrom("cash", 40)]);
    expect((header.evaluate().length, row.evaluate().length), (0, 1));
    expect(find.descendant(of: row, matching: find.text("Garden Depot")), findsOneWidget);
    expect(amounts(tester, row), ["lei40"]);
    expect(chips(tester, row), ["Cash", "→ Card"]);
  });

  testWidgets("some of the accounts: their lines, and the one left out in a chip", (tester) async {
    await show(tester,
        paidByCard: -150,
        accounts: ["card", "cash"],
        items: [bought(-340), paidFrom("cash", 40), paidFrom("savings", 150)]);
    expect(amounts(tester, header), ["lei190", "lei150", "lei40"]);
    expect(chips(tester, header), ["← Savings", "Card", "Cash"]);
  });

  for (var (String what, List<String>? accounts, String item, String title) in [
    ("in all accounts", null, "", "Food"),
    ("in the main account", ["card"], "", "Food"),
    ("in another account", ["cash"], "", "Food"),
    ("with items", null, "Flowers", "Receipt"),
  ]) {
    testWidgets("a purchase without a title $what is called $title", (tester) async {
      await show(tester,
          name: "", paidByCard: -300, accounts: accounts, items: [bought(-340, item), paidFrom("cash", 40)]);
      Finder entry = accounts?.single == "cash" ? row : header;
      expect(find.descendant(of: entry, matching: find.text(title)), findsOneWidget);
      if (title != "Receipt") expect(find.text("Receipt"), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  CompositeItemDraft inFees(String name) =>
      CompositeItemDraft(name: name, amount: -20, kind: CompositeItemKind.expense, categoryPk: "fees");
  for (var (String what, List<CompositeItemDraft> items, String? line) in [
    ("items in its own category", [bought(-90, "Flowers"), bought(-210)], null),
    ("an item in another category", [inFees("Delivery"), bought(-280)], "Food, Fees"),
    ("a transfer to an account", [
      CompositeItemDraft(name: "Ana", amount: -100, kind: CompositeItemKind.transfer, transferWalletPk: "savings"),
      bought(-200),
    ], "Food, 1 transfer"),
  ]) {
    testWidgets("the line of categories shows when it adds something to the icon: $what", (tester) async {
      await show(tester, paidByCard: -300, items: items);
      expect(find.byKey(const ValueKey("composite-category-dot")), line == null ? findsNothing : findsWidgets);
      expect(find.descendant(of: header, matching: find.text(line ?? "Food")), line == null ? findsNothing : findsOneWidget);
    });
  }

  testWidgets("an account that paid nothing has no line", (tester) async {
    await show(tester, paidByCard: 0, items: [bought(-340), paidFrom("cash", 340)]);
    expect(amounts(tester, header), ["lei340", "lei340"]);
    expect(chips(tester, header), ["Cash"]);
  });

  testWidgets("a list of one category has the whole purchase in a plain row", (tester) async {
    await show(tester, paidByCard: -300, categories: ["food"], items: [bought(-340), paidFrom("cash", 40)]);
    expect((header.evaluate().length, row.evaluate().length), (0, 1));
    expect(find.descendant(of: row, matching: find.text("Garden Depot")), findsOneWidget);
    expect(amounts(tester, row), ["lei340"]);
  });

  testWidgets("selecting the purchase selects what each account paid", (tester) async {
    CompositeDraft draft =
        await show(tester, paidByCard: -300, items: [bought(-340), paidFrom("cash", 40)]);
    await tester.longPress(find.text("Garden Depot"));
    await settle(tester);
    expect(globalSelectedID.value["list"], unorderedEquals([
      for (CompositeItemDraft item in draft.items) ...[item.transactionPk, ?item.legPk],
    ]));
    expect(tester.widget<CompositeHeaderRow>(header).selected, isTrue);
    await tester.tap(find.text("Garden Depot"));
    await settle(tester);
    expect(globalSelectedID.value["list"], isEmpty);
  });

  testWidgets("private mode hides what every account paid", (tester) async {
    privateMode.value = const PrivateMode(hides: HiddenAmounts.all);
    await show(tester, paidByCard: -300, items: [
      bought(-340),
      paidFrom("cash", 20),
      paidFrom("euro", 20, leg: 4),
    ]);
    expect(find.descendant(of: header, matching: find.byType(TransactionEntryAmount)), findsNWidgets(4));
    expect(shownAmounts(tester), isEmpty);
  });

  for (var (String account, List<String> shown) in [
    ("card", ["Card", "→ Savings"]),
    ("savings", ["Savings", "← Card"]),
  ]) {
    testWidgets("a transfer alone in the list of $account names the other account second", (tester) async {
      Future<void> transfer(MatchingFixture f) async {
        await f.cashcaval("out", "Pocket money", -50, daysAgo(2), category: "0", paired: "in");
        await f.cashcaval("in", "Pocket money", 50, daysAgo(2), wallet: "savings", category: "0", paired: "out");
      }

      await show(tester,
          paidByCard: -10, items: [bought(-10, "Seeds")], accounts: [account], categories: ["0"], also: transfer);
      expect(row, findsOneWidget);
      expect(chips(tester, row), shown);
    });
  }

  testWidgets("a transfer with both accounts in the list has no such chip", (tester) async {
    await show(tester, paidByCard: -10, items: [bought(-10, "Seeds")], categories: ["0"], also: (f) async {
      await f.cashcaval("out", "Pocket money", -50, daysAgo(2), category: "0", paired: "in");
      await f.cashcaval("in", "Pocket money", 50, daysAgo(2), wallet: "savings", category: "0", paired: "out");
    });
    expect(find.byType(TransferPairHeader), findsOneWidget);
    expect(find.textContaining("→"), findsNothing);
    expect(find.textContaining("←"), findsNothing);
  });
}
