import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/linkState.dart' show LinkedEntries;
import 'package:budget/struct/external/links.dart' show entryKey;
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart' show addAsRefund, storedTransaction, wholeCompositeKey;
import 'package:budget/widgets/accountPicker.dart' show AccountChips;
import 'package:budget/widgets/compositeItemSheet.dart' show CompositeItemSheet;
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart' show StartWithItems;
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

// Paying a purchase from several accounts on the add and edit page. One euro is five lei.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    currenciesJSON = jsonDecode(File("assets/static/generated/currencies.json").readAsStringSync());
    await loadAppFonts();
  });
  tearDownAll(() => currenciesJSON = {});
  tearDown(() => privateMode.value = const PrivateMode());

  Finder key(String name) => find.byKey(ValueKey(name));
  Finder within(Finder outer, String text) => find.descendant(of: outer, matching: find.text(text));

  // Opens the database with Garden Depot, 340 from the card.
  Future<void> seed(WidgetTester tester, {Map<String, dynamic> settings = const {}}) async {
    f = await openReviewFixture(tester);
    appStateSettings.addAll({
      "customNumberFormat": true,
      "canShowTransactionActionButtonTip": false,
      "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
      ...settings,
    });
    await dbWork(tester, () async {
      await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
      await f.cashcaval("shop", "Garden Depot", -340, daysAgo(3));
    });
  }

  Future<void> open(WidgetTester tester, Widget page, {double textScale = 1}) =>
      pumpAndRun(tester, (context) async => await pushRoute(context, page),
          size: const Size(360, 2400), textScale: textScale);

  Future<AddTransactionPage> shopPage(WidgetTester tester, {String pk = "shop"}) async {
    Transaction shop = await dbWork(tester, () => f.db.getTransactionFromPk(pk));
    CompositeDraft? draft =
        shop.compositeFk == null ? null : await dbWork(tester, () => loadCompositeDraft(f.db, shop.compositeFk!));
    return AddTransactionPage(
      transaction: draft == null
          ? shop
          : await dbWork(tester, () => storedTransaction(f.db, wholeCompositeKey(shop.compositeFk!))),
      startWithItems: draft == null ? null : StartWithItems(draft: draft),
      routesToPopAfterDelete: RoutesToPopAfterDelete.One,
    );
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder.first);
    await tester.pump();
    await tester.tap(finder.first);
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, String digits, {String button = "Set Amount"}) async {
    for (String digit in digits.split("")) {
      await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text(digit)));
      await tester.pump();
    }
    await tap(tester, find.text(button));
  }

  // Ticks or unticks `accounts` in the picker of the chips that are on top.
  Future<void> pick(WidgetTester tester, List<String> accounts) async {
    await tap(tester, find.descendant(of: find.byType(AccountChips).last, matching: key("browse-box")));
    if (key("account-picker-several").evaluate().isNotEmpty) await tap(tester, key("account-picker-several"));
    for (String account in accounts) {
      await tap(tester, key("picker-row-$account"));
    }
    await tap(tester, key("picker-done"));
  }

  Future<void> save(WidgetTester tester) async {
    await tap(tester, key("save-transaction"));
    await settleIo(tester, until: () async => find.byType(AddTransactionPage).evaluate().isEmpty);
  }

  // The stored rows, by account: the category and the amount, the highest amount first.
  Future<Map<String, List<(String, double)>>> rows(WidgetTester tester) => dbWork(tester, () async {
        Map<String, List<(String, double)>> rows = {};
        for (Transaction t in await (f.db.select(f.db.transactions)..orderBy([(t) => OrderingTerm.desc(t.amount)]))
            .get()) {
          rows.putIfAbsent(t.walletFk, () => []).add((t.categoryFk, t.amount));
        }
        return rows;
      });

  final Finder card = key("paid-from");

  for (double textScale in [1.0, 1.3]) {
    testWidgets("two more accounts pay a purchase that is saved, at $textScale", (tester) async {
      await seed(tester);
      await open(tester, await shopPage(tester), textScale: textScale);
      expect(card, findsNothing);
      await pick(tester, ["Cash", "Euro"]);
      // The card is open for what is left, and the others wait for their amounts.
      expect(within(card, "lei340"), findsOneWidget);
      expect(within(card, "Enter Amount"), findsNWidgets(2));
      expect(find.byType(TransactionItemsBox), findsNothing);
      expect(key("save-transaction"), findsNothing);

      await tap(tester, key("enter-payment"));
      await type(tester, "40");
      expect(within(card, "lei300"), findsOneWidget);
      expect(within(key("payer-cash"), "lei40"), findsOneWidget);

      // An account in another currency has both amounts and the rate, and nothing else to change.
      await tap(tester, key("enter-payment"));
      await type(tester, "20");
      expect(within(key("transfer-amount-from"), "Euro • EUR"), findsOneWidget);
      expect(within(key("transfer-amount-to"), "Card • RON"), findsOneWidget);
      expect(within(key("transfer-rate"), "× 5"), findsOneWidget);
      await tap(tester, within(key("transfer-amount-from"), "Euro • EUR"));
      expect(find.byType(SelectAmount), findsNothing);
      await tap(tester, key("transfer-amounts-done"));
      expect(within(key("payer-euro"), "lei100"), findsOneWidget);
      expect(within(key("payer-euro"), "€20"), findsOneWidget);
      expect(within(card, "lei200"), findsOneWidget);
      // The amount in the account's currency stands under its name.
      expect(tester.getTopLeft(within(key("payer-euro"), "€20")).dx,
          closeTo(tester.getTopLeft(within(key("payer-euro"), "Euro")).dx, 1));
      expect(find.text("lei340"), findsOneWidget);
      expect(tester.takeException(), isNull);

      await save(tester);
      expect(await rows(tester), {
        "card": [("0", 100.0), ("0", 40.0), ("food", -340.0)],
        "cash": [("0", -40.0)],
        "euro": [("0", -20.0)],
      });
    });
  }

  // Saves the purchase with 40 from the cash account, and with 20 euro for 100.
  Future<void> seedPaid(WidgetTester tester, {bool euro = false, Map<String, dynamic> settings = const {}}) async {
    await seed(tester, settings: settings);
    await dbWork(tester, () async {
      CompositeDraft draft = draftFromTransaction(await f.db.getTransactionFromPk("shop"))
        ..items = [
          CompositeItemDraft(amount: -340, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(amount: 40, kind: CompositeItemKind.transfer, transferWalletPk: "cash"),
          if (euro)
            CompositeItemDraft(
                amount: 100, kind: CompositeItemKind.transfer, transferWalletPk: "euro", legAmount: 20),
        ]
        ..total = euro ? -200 : -300;
      await saveComposite(f.db, draft);
    });
  }

  testWidgets("a saved purchase opens with its price, and another price is the main account's", (tester) async {
    await seedPaid(tester);
    await open(tester, await shopPage(tester));
    expect(find.text("lei340"), findsOneWidget);
    expect(find.byType(TransactionItemsBox), findsNothing);
    expect(within(card, "lei300"), findsOneWidget);
    await tap(tester, find.text("lei340"));
    // A digit goes behind the saved amount.
    await type(tester, "0");
    expect(find.text("lei3,400"), findsOneWidget);
    expect(within(card, "lei3,360"), findsOneWidget);
    expect(within(card, "lei40"), findsOneWidget);
    await save(tester);
    expect(await rows(tester), {
      "card": [("0", 40.0), ("food", -3400.0)],
      "cash": [("0", -40.0)],
    });
  });

  testWidgets("a saved payment in another currency keeps its rate, until the user types the other amount",
      (tester) async {
    await seedPaid(tester, euro: true);
    await open(tester, await shopPage(tester));
    await tap(tester, within(key("payer-euro"), "lei100"));
    await tap(tester, within(key("transfer-amount-from"), "€20"));
    await type(tester, "25");
    expect(within(key("transfer-amount-to"), "lei125"), findsOneWidget);
    await tap(tester, within(key("transfer-amount-to"), "lei125"));
    await type(tester, "100");
    expect(within(key("transfer-rate"), "× 4"), findsOneWidget);
    await tap(tester, key("transfer-amounts-done"));
    expect(within(key("payer-euro"), "€25"), findsOneWidget);
    expect(within(key("payer-euro"), "lei100"), findsOneWidget);
    await save(tester);
    expect((await rows(tester))["euro"], [("0", -25.0)]);
  });

  for (var (String what, double amount) in [("an expense", -340), ("an income", 340)]) {
    testWidgets("a transfer item of $what ${amount < 0 ? "only goes to an account" : "goes both ways"}", (tester) async {
      await seed(tester);
      await dbWork(tester, () => f.cashcaval("other", "Garden Depot", amount.toDouble(), daysAgo(2)));
      await open(tester, await shopPage(tester, pk: "other"));
      await tap(tester, find.byIcon(Icons.more_vert_rounded));
      await tap(tester, find.text("Split into Items"));
      await tap(tester, key("add-item"));
      await tap(tester, find.text("Transfer").last);
      Finder sheet = find.byType(CompositeItemSheet);
      expect(within(sheet, "To"), findsOneWidget);
      expect(within(sheet, "From"), amount < 0 ? findsNothing : findsOneWidget);
      await tap(tester, within(sheet, "Savings"));
      expect(find.descendant(of: sheet, matching: find.textContaining("Savings receives +lei340", findRichText: true)),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("an account that paid another amount than its part shows both, and keeps its own", (tester) async {
    await seedPaid(tester);
    await dbWork(tester, () async {
      CompositeDraft draft = (await loadCompositeDraft(f.db, (await f.db.getTransactionFromPk("shop")).compositeFk!))!;
      draft.items.firstWhere((item) => item.isTransfer)
        ..legAmount = 42
        ..unevenSides = true;
      await saveComposite(f.db, draft);
    });
    await open(tester, await shopPage(tester));
    expect(within(key("payer-cash"), "lei40"), findsOneWidget);
    expect(within(key("payer-cash"), "lei42"), findsOneWidget);
    // Another price changes neither of them.
    await tap(tester, find.text("lei340"));
    await type(tester, "0");
    expect(within(key("payer-cash"), "lei42"), findsOneWidget);
    await tap(tester, within(key("payer-cash"), "lei40"));
    await tap(tester, find.descendant(of: key("transfer-amount-to"), matching: find.text("lei40")));
    await type(tester, "50");
    await tap(tester, find.text("Only Current"));
    await tap(tester, key("transfer-amounts-done"));
    expect(within(key("payer-cash"), "lei50"), findsOneWidget);
    expect(within(key("payer-cash"), "lei42"), findsOneWidget);
    expect(within(card, "lei3,350"), findsOneWidget);
    await save(tester);
    expect((await rows(tester))["cash"], [("0", -42.0)]);
  });

  testWidgets("two saved parts of one account each have a row", (tester) async {
    await seedPaid(tester);
    await dbWork(tester, () async {
      CompositeDraft draft = (await loadCompositeDraft(f.db, (await f.db.getTransactionFromPk("shop")).compositeFk!))!;
      draft.items.add(CompositeItemDraft(amount: 25, kind: CompositeItemKind.transfer, transferWalletPk: "cash"));
      draft.total = -275;
      await saveComposite(f.db, draft);
    });
    await open(tester, await shopPage(tester));
    expect(tester.takeException(), isNull);
    expect(within(card, "Cash"), findsNWidgets(2));
    expect(within(card, "lei275"), findsOneWidget);
    expect(within(card, "lei40"), findsOneWidget);
    expect(within(card, "lei25"), findsOneWidget);
  });

  for (var (double back, String sums) in [
    (40, "Paid lei340 · fees lei1.50 · back lei40 · net lei301.50"),
    (340, "Paid lei340 · fees lei1.50 · back lei340 · net lei1.50"),
  ]) {
    testWidgets("fees and refunds add up with the price, and not with what the main account paid: $back back",
        (tester) async {
      await seedPaid(tester);
      await dbWork(tester, () async {
        String purchase = wholeCompositeKey((await f.db.getTransactionFromPk("shop")).compositeFk!);
        await addAsRefund(f.db, purchase, amount: back, walletPk: "cash");
        await addAsRefund(f.db, purchase, amount: 1.5, type: TransactionLinkType.fee, income: false);
      });
      await open(tester, await shopPage(tester));
      expect(within(key("refunds-card"), sums), findsOneWidget);
      expect(find.text("More came back than was paid"), findsNothing);
    });
  }

  testWidgets("without the main account, the next one takes its place", (tester) async {
    await seedPaid(tester, euro: true);
    await open(tester, await shopPage(tester));
    await pick(tester, ["Euro", "Card"]);
    // One account is left, so there is nothing to split.
    expect(card, findsNothing);
    await save(tester);
    expect(await rows(tester), {
      "cash": [("food", -340.0)],
    });
  });

  for (bool linked in [false, true]) {
    testWidgets("without the main account the price stays${linked ? ", also when its part is linked to the bank" : ""}",
        (tester) async {
      await seedPaid(tester);
      CashcavalEntryRef purchase =
          CashcavalEntryRef(compositePk: (await dbWork(tester, () => f.db.getTransactionFromPk("shop"))).compositeFk);
      await open(
          tester,
          Provider<LinkedEntries>.value(
              value: LinkedEntries({if (linked) entryKey(purchase)}, anyAccount: linked), child: await shopPage(tester)));
      await pick(tester, ["Card"]);
      expect(card, findsNothing);
      expect(find.text("lei340"), findsOneWidget);
      await save(tester);
      expect(await rows(tester), {
        "cash": [("food", -340.0)],
      });
    });
  }

  testWidgets("an account in another currency that pays alone pays at the rate of its part", (tester) async {
    await seed(tester);
    await dbWork(tester, () async {
      CompositeDraft draft = draftFromTransaction(await f.db.getTransactionFromPk("shop"))
        ..items = [
          CompositeItemDraft(amount: -340, kind: CompositeItemKind.expense, categoryPk: "food"),
          CompositeItemDraft(amount: 40, kind: CompositeItemKind.transfer, transferWalletPk: "euro", legAmount: 10),
        ]
        ..total = -300;
      await saveComposite(f.db, draft);
    });
    await open(tester, await shopPage(tester));
    await pick(tester, ["Card"]);
    // The price is still 340 lei, at 4 lei for a euro.
    expect(find.text("lei340"), findsOneWidget);
    await save(tester);
    expect(await rows(tester), {
      "euro": [("food", -85.0)],
    });
  });

  for (var (String wallet, double? leg, String shown) in [("cash", null, "lei340"), ("euro", 68.0, "€68")]) {
    testWidgets("a refund starts in the account that paid everything: $wallet", (tester) async {
      await seed(tester);
      await dbWork(tester, () async {
        CompositeDraft draft = draftFromTransaction(await f.db.getTransactionFromPk("shop"))
          ..items = [
            CompositeItemDraft(amount: -340, kind: CompositeItemKind.expense, categoryPk: "food"),
            CompositeItemDraft(amount: 340, kind: CompositeItemKind.transfer, transferWalletPk: wallet, legAmount: leg),
          ]
          ..total = 0;
        await saveComposite(f.db, draft);
        String purchase = wholeCompositeKey((await f.db.getTransactionFromPk("shop")).compositeFk!);
        Transaction refund = await f.db.getTransactionFromPk((await addAsRefund(f.db, purchase))!);
        expect((refund.walletFk, refund.amount), (wallet, leg ?? 340));
        await f.db.deleteTransaction(refund.transactionPk);
      });
      await open(tester, await shopPage(tester));
      await tap(tester, find.text("More Options"));
      await tap(tester, find.text("Add Refund"));
      expect(find.text(shown), findsOneWidget);
    });
  }

  testWidgets("the others can't pay more than the price", (tester) async {
    await seedPaid(tester);
    await open(tester, await shopPage(tester));
    await tap(tester, within(key("payer-cash"), "lei40"));
    await type(tester, "0");
    expect(within(card, "−lei60"), findsOneWidget);
    expect(find.text("The accounts pay more than the total"), findsOneWidget);
    await tester.tap(key("save-transaction"));
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsOneWidget);
  });

  testWidgets("splitting such a purchase lists what was bought, without who paid", (tester) async {
    await seedPaid(tester);
    await open(tester, await shopPage(tester));
    await tap(tester, find.byIcon(Icons.more_vert_rounded));
    await tap(tester, find.text("Split into Items"));
    Finder box = find.byType(TransactionItemsBox);
    expect(box, findsOneWidget);
    expect(within(box, "Not itemized"), findsOneWidget);
    expect(find.descendant(of: box, matching: find.textContaining("340")), findsWidgets);
    expect(find.descendant(of: box, matching: find.textContaining("Cash")), findsNothing);
    expect(card, findsOneWidget);
  });

  testWidgets("the pad of a new transaction takes several accounts, and the page asks for their amounts",
      (tester) async {
    await seed(tester, settings: {
      "askForTransactionTitle": false,
      "askForTransactionCategory": false,
      "askForTransactionAmount": true,
      "addTransactionAfterPrompts": true,
    });
    await open(tester, AddTransactionPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None));
    expect(find.byType(SelectAmount), findsOneWidget);
    expect(find.text("Set Amount"), findsNothing);
    await pick(tester, ["Cash"]);
    await type(tester, "90");
    // Nothing is saved yet, because it isn't known what each account paid.
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(within(card, "lei90"), findsOneWidget);
    expect(within(key("payer-cash"), "Enter Amount"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("a price in another currency: the rate is that of the main account's part", (tester) async {
    await seed(tester);
    await dbWork(tester, () async {
      // 100 euro, for which the card was charged 520 lei.
      await f.cashcaval("trip", "Bistro", -520, daysAgo(2));
      await setTransactionCurrency(
          f.db,
          await f.db.getTransactionFromPk("trip"),
          TransactionCurrency.withAmounts(
              originalAmount: -100, originalCurrency: "eur", accountAmount: 520, source: AccountAmountSource.userAmount));
    });
    await open(tester, await shopPage(tester, pk: "trip"));
    expect(find.text("lei520"), findsOneWidget);
    await pick(tester, ["Cash"]);
    await tap(tester, key("enter-payment"));
    await type(tester, "40");
    // The card pays 60 euro now, which nobody charged yet, so the known rate makes an estimate of it.
    expect(find.text("€100"), findsOneWidget);
    expect(find.text("≈ lei520"), findsOneWidget);
    expect(within(card, "€60"), findsOneWidget);
    expect(within(card, "lei312"), findsOneWidget);
    await tap(tester, key("payment-rate-line"));
    expect(find.text("Card · €60"), findsOneWidget);
    await tester.enterText(find.descendant(of: key("payment-amount-input"), matching: find.byType(TextField)), "315");
    await settle(tester);
    await tap(tester, find.text("Set"));
    expect(within(card, "lei315"), findsOneWidget);
    expect(within(key("payment-rate-line"), "1 EUR = 5.2500 RON"), findsOneWidget);
    await save(tester);
    Map<String, List<(String, double)>> stored = await rows(tester);
    expect(stored["cash"], [("0", -210.0)]);
    expect(stored["card"]!.where((row) => row.$2.abs() != 340), [("0", 210.0), ("food", -525.0)]);
  });

  testWidgets("leaving asks once another account has paid a part", (tester) async {
    await seed(tester);
    await open(tester, await shopPage(tester));
    await pick(tester, ["Cash"]);
    await tap(tester, key("enter-payment"));
    await type(tester, "40");
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Discard Changes?"), findsOneWidget);
  });

  testWidgets("an income, and a loan, have one account", (tester) async {
    await seed(tester);
    await dbWork(tester, () async {
      await f.cashcaval("pay", "Salary", 900, daysAgo(2));
      await f.cashcaval("lent", "Lunch for Ana", -100, daysAgo(3), type: TransactionSpecialType.credit);
    });
    for (String pk in ["pay", "lent"]) {
      await open(tester, await shopPage(tester, pk: pk));
      await tap(tester, find.descendant(of: find.byType(AccountChips), matching: key("browse-box")));
      expect(find.text("Select Account"), findsOneWidget, reason: pk);
      expect(key("account-picker-several"), findsNothing, reason: pk);
      await tester.pumpWidget(Container());
    }
  });

  testWidgets("private mode hides what each account paid", (tester) async {
    await seedPaid(tester, euro: true);
    privateMode.value = const PrivateMode(hides: HiddenAmounts.all);
    await open(tester, await shopPage(tester));
    expect(card, findsOneWidget);
    expect(shownAmounts(tester), isEmpty);
  });
}
