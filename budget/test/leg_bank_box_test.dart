import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/reviewActions.dart' show reviewLinkRows;
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/decisions.dart' show linkExternal;
import 'package:budget/struct/external/entryCallbacks.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountPicker.dart' show AccountChips;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/selectAmount.dart' show CalculatorButton;
import 'package:budget/widgets/tappable.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/account_text.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The bank box of the other side of a transfer item (EA-30): in the sheet of the item, and on the page for each account
// that paid a purchase. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;
  late ExternalAccount cash;

  setUpAll(() async {
    await setUpStatementTests();
    registerExternalEntryCallbacks(() => global.database);
  });

  Finder key(String key) => find.byKey(ValueKey(key));
  final Finder empty = key("external-transaction-ghost-chip");
  final Finder linked = key("external-transaction-chip");
  final Finder sheet = find.byType(CompositeItemSheet);
  Finder inSheet(Finder finder) => find.descendant(of: sheet, matching: finder);
  // The box in `boxes` that names the account in `text`, such as "● Cash".
  Finder boxOf(Finder boxes, String text) => find.ancestor(of: findAccountText(text), matching: boxes);

  // Opens the fixture with a second external account, "Southbank card", for the account Cash.
  Future<void> open(WidgetTester tester) async {
    f = await openReviewFixture(tester);
    appStateSettings["notificationsUpcomingTransactions"] = false;
    appStateSettings["canShowTransactionActionButtonTip"] = false;
    await dbWork(tester, () async {
      await f.db.update(f.db.categories).write(const CategoriesCompanion(iconName: Value("image.png")));
      cash = await f.db.externalAccountsDao.createAccount(
        walletPk: "cash",
        currency: "ron",
        name: "Southbank card",
        kind: ExternalAccountKind.card,
        matchFrom: daysAgo(60),
      );
    });
  }

  // Adds a bank row of Cash and returns its key.
  Future<String> bankRow(WidgetTester tester, double amount, String name, {int days = 3}) => dbWork(tester, () async {
        ExternalSource source = await f.db.externalAccountsDao
            .sourceOfKind(cash.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
        await ExternalImporter(f.db).apply(ExternalImportRequest(
          accountPk: cash.externalAccountPk,
          sourcePk: source.externalSourcePk,
          rows: [MatchingFixture.row(daysAgo(days).add(const Duration(hours: 10)), amount, name)],
        ));
        await runMatchingForAccount(f.db, cash.externalAccountPk);
        return (await (f.db.select(f.db.externalTransactions)..where((x) => x.counterparty.equals(name))).getSingle())
            .externalTransactionPk;
      });

  CompositeItemDraft bought(double amount, [String name = ""]) => CompositeItemDraft(
      name: name, amount: amount, kind: CompositeItemKind.expense, categoryPk: "food");
  CompositeItemDraft transfer(String wallet, double amount) =>
      CompositeItemDraft(amount: amount, kind: CompositeItemKind.transfer, transferWalletPk: wallet);

  // Saves a purchase and returns it with the keys of its rows.
  Future<CompositeDraft> purchase(WidgetTester tester, List<CompositeItemDraft> items,
          {int days = 3, bool paid = true}) =>
      dbWork(tester, () async {
        CompositeDraft draft = CompositeDraft(
          name: "Garden Depot",
          walletPk: "card",
          date: daysAgo(days).add(const Duration(hours: 10)),
          total: items.fold<double>(0, (sum, item) => sum + item.amount),
          categoryPk: "food",
          paid: paid,
          skipPaid: paid,
          schedule: paid ? const CompositeSchedule() : const CompositeSchedule(type: TransactionSpecialType.upcoming),
          items: items,
        );
        await saveComposite(f.db, draft);
        return draft;
      });

  // A receipt of the card with a transfer to Cash, and the sheet of that item, which a tap on the row of Cash opens.
  Future<CompositeDraft> receipt(WidgetTester tester, {int days = 3, bool paid = true}) => purchase(
      tester, [bought(-60, "Flowers"), bought(-20, "Soil"), transfer("cash", -40)],
      days: days, paid: paid);

  // 340 at Garden Depot, 300 from the card and 40 from Cash.
  Future<CompositeDraft> shared(WidgetTester tester, {int days = 3, bool paid = true}) =>
      purchase(tester, [bought(-340), transfer("cash", 40)], days: days, paid: paid);

  // Opens what a tap on the row of the other account opens.
  Future<void> openLeg(WidgetTester tester, CompositeDraft draft,
      {double textScale = 1, Size size = const Size(400, 2600)}) async {
    Transaction leg = await dbWork(tester, () => f.db.getTransactionFromPk(draft.items.last.legPk!));
    await pumpAndRun(tester, (context) async => await openStoredTransaction(context, leg),
        size: size, textScale: textScale);
    await settleLong(tester);
  }

  Future<String?> linkedTo(WidgetTester tester, String pk) =>
      dbWork(tester, () async => (await linkOf(f.db, pk))?.key);

  Future<List<Transaction>> rows(WidgetTester tester) => dbWork(
      tester, () => (f.db.select(f.db.transactions)..orderBy([(t) => OrderingTerm.asc(t.amount)])).get());


  testWidgets("the sheet of a transfer item names the bank transaction of the other side", (tester) async {
    await open(tester);
    CompositeDraft draft = await receipt(tester);
    String row = await bankRow(tester, 40, "Garden Depot");
    expect(await linkedTo(tester, row), "t:" + draft.items.last.legPk!, reason: "the fixture links it by itself");
    await openLeg(tester, draft);
    expect(sheet, findsOneWidget);
    expect(boxOf(inSheet(linked), "● Cash"), findsOneWidget);
    await tester.longPress(inSheet(linked));
    await settleLong(tester);
    expect(tester.widget<ExternalTransactionPage>(find.byType(ExternalTransactionPage)).externalTransactionPk, row);
    expect(tester.takeException(), isNull);
  });

  testWidgets("the page of a shared purchase has the bank transaction of each account", (tester) async {
    await open(tester);
    CompositeDraft draft = await shared(tester);
    await bankRow(tester, -40, "Garden Depot");
    await dbWork(tester, () async {
      await f.notify([MatchingFixture.row(daysAgo(3).add(const Duration(hours: 10)), -300, "Garden Depot")]);
      await f.run();
    });
    await openLeg(tester, draft);
    expect(sheet, findsNothing);
    expect(boxOf(linked, "● Card"), findsOneWidget);
    expect(boxOf(linked, "● Cash"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("an empty box links a bank transaction, compared with the amount as edited, and the save keeps it",
      (tester) async {
    await open(tester);
    CompositeDraft draft = await receipt(tester);
    String row = await bankRow(tester, 35, "Corner Kiosk");
    String leg = "t:" + draft.items.last.legPk!;
    expect(await linkedTo(tester, row), isNull);
    await openLeg(tester, draft);
    expect(boxOf(inSheet(empty), "● Cash · Tap to choose"), findsOneWidget);

    await tapKey(tester, "item-amount");
    for (String digit in ["3", "5"]) {
      // The first digit goes behind the saved amount, so it is cleared first.
      if (digit == "3") {
        for (int i = 0; i < 2; i++) {
          await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.byType(Icon)).first);
          await tester.pump();
        }
      }
      await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text(digit)));
      await tester.pump();
    }
    await tester.tap(find.text("Set Amount"));
    await settleLong(tester);
    expect(find.textContaining("Cash receives +35"), findsOneWidget);

    await tester.tap(inSheet(empty));
    await settleLong(tester);
    expect(find.textContaining("Garden Depot · "), findsOneWidget);
    expect(find.textContaining("+35"), findsWidgets, reason: "the sheet has the amount as edited");
    await tapKey(tester, "external-pick-row-" + row);
    await tapKey(tester, "external-pick-link");
    expect(await linkedTo(tester, row), leg, reason: "the box links at once");
    expect(boxOf(inSheet(linked), "● Cash"), findsOneWidget);
    expect([for (Transaction t in await rows(tester)) t.amount], [-60, -40, -20, 40], reason: "nothing else is saved");

    await tester.tap(inSheet(find.text("Done")));
    await settleLong(tester);
    await tapKey(tester, "save-transaction");
    expect((await dbWork(tester, () => f.db.getTransactionFromPk(draft.items.last.legPk!))).amount, 35);
    expect(await linkedTo(tester, row), leg);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("the box goes while another account is chosen, and comes back with the saved one", (tester) async {
    await open(tester);
    CompositeDraft draft = await receipt(tester);
    await bankRow(tester, 40, "Garden Depot");
    await openLeg(tester, draft);
    expect(inSheet(linked), findsOneWidget);
    await tester.tap(inSheet(find.text("Pending reimbursements")));
    await settleLong(tester);
    expect(inSheet(linked), findsNothing);
    expect(inSheet(empty), findsNothing);
    // The first label of the chip doesn't show.
    await tester.tap(inSheet(find.descendant(of: find.byType(AccountChips), matching: find.text("Cash"))).last);
    await settleLong(tester);
    expect(inSheet(linked), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("an item that was never saved has no box", (tester) async {
    await open(tester);
    CompositeDraft draft = CompositeDraft(
      walletPk: "card",
      date: daysAgo(3),
      items: [bought(-60, "Flowers"), transfer("cash", -40)],
    );
    await pumpAndRun(tester, (context) async {
      await openCompositeItemSheet(context, item: draft.items.last, draft: draft, isNew: false);
    }, size: const Size(400, 1200));
    expect(sheet, findsOneWidget);
    expect(inSheet(empty), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets("an account without an external account has no box", (tester) async {
    await open(tester);
    await openLeg(tester, await purchase(tester, [bought(-60, "Flowers"), transfer("savings", -40)]));
    expect(sheet, findsOneWidget);
    expect(inSheet(empty), findsNothing);
  });

  testWidgets("on the page, an empty box names its account and links the part of that account", (tester) async {
    await open(tester);
    CompositeDraft draft = await shared(tester);
    String row = await bankRow(tester, -40, "Corner Kiosk");
    await openLeg(tester, draft);
    expect(empty, findsNWidgets(2));
    expect(boxOf(empty, "● Card · Tap to choose"), findsOneWidget);
    await tester.tap(boxOf(empty, "● Cash · Tap to choose"));
    await settleLong(tester);
    await tapKey(tester, "external-pick-row-" + row);
    await tapKey(tester, "external-pick-link");
    expect(await linkedTo(tester, row), "t:" + draft.items.last.legPk!);
    expect(boxOf(linked, "● Cash"), findsOneWidget);
    expect(empty, findsOneWidget);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets("before the clean slate, an empty box stands under More Options and not in the sheet", (tester) async {
    await open(tester);
    CompositeDraft part = await shared(tester, days: 70);
    await openLeg(tester, part);
    expect(empty, findsNothing);
    await tester.ensureVisible(find.text("More Options"));
    await tester.tap(find.text("More Options"));
    await settleLong(tester);
    expect(boxOf(empty, "● Cash · Tap to choose"), findsOneWidget);
    await tester.pumpWidget(Container());

    await openLeg(tester, await receipt(tester, days: 70));
    expect(sheet, findsOneWidget);
    expect(inSheet(empty), findsNothing);
  });

  testWidgets("nothing can be linked to the other side of a pending transaction", (tester) async {
    await open(tester);
    await openLeg(tester, await receipt(tester, days: 1, paid: false));
    expect(sheet, findsOneWidget);
    expect(inSheet(empty), findsNothing);
    await tester.pumpWidget(Container());

    await openLeg(tester, await shared(tester, days: 1, paid: false));
    expect(boxOf(empty, "● Card · Tap to choose"), findsOneWidget, reason: "the main account's box pays it");
    expect(empty, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("a linked box of a pending transaction opens the bank transaction, and pays nothing", (tester) async {
    await open(tester);
    CompositeDraft draft = await receipt(tester, days: 1);
    String row = await bankRow(tester, 40, "Garden Depot", days: 1);
    await dbWork(tester, () async {
      await linkExternal(f.db, row, CashcavalEntryRef(transactionPk: draft.items.last.legPk));
      draft
        ..paid = false
        ..skipPaid = false
        ..schedule = const CompositeSchedule(type: TransactionSpecialType.upcoming);
      await saveComposite(f.db, draft);
    });
    await openLeg(tester, draft);
    await tester.tap(inSheet(linked));
    await settleLong(tester);
    expect(find.byType(ExternalTransactionPage), findsOneWidget);
    expect((await rows(tester)).any((t) => t.paid), isFalse);
    expect(tester.takeException(), isNull);
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets("the boxes fit on a narrow screen at text scale $textScale", (tester) async {
      await open(tester);
      await openLeg(tester, await shared(tester), size: const Size(360, 3600), textScale: textScale);
      expect(empty, findsNWidgets(2));
      Rect main = tester.getRect(empty.first);
      Rect other = tester.getRect(empty.last);
      expect((main.left, main.right), (other.left, other.right));
      expect(main.bottom, lessThanOrEqualTo(other.top));
      await tester.pumpWidget(Container());

      await openLeg(tester, await receipt(tester), size: const Size(360, 1100), textScale: textScale);
      Rect box = tester.getRect(find.descendant(of: inSheet(empty), matching: find.byType(Tappable)));
      expect((box.left, box.right), (18, 360 - 18), reason: "in line with the fields and buttons");
      expect(tester.getRect(inSheet(empty)).bottom, lessThan(tester.getRect(inSheet(find.text("Done"))).top));
      expect(tester.getRect(inSheet(find.text("Done"))).bottom, lessThan(1100), reason: "the sheet opens in full height");
      expect(tester.takeException(), isNull);
    });
  }

  for (double amount in [-40.0, -42.0]) {
    testWidgets("a bank row of $amount for one account of a pending purchase pays it at its price", (tester) async {
      await open(tester);
      CompositeDraft draft = await shared(tester, days: 1, paid: false);
      String row = await bankRow(tester, amount, "Corner Kiosk", days: 1);
      await pumpAndRun(tester, (context) async {});
      await dbWorkBehind(
          tester,
          () => reviewLinkRows([row], CashcavalEntryRef(transactionPk: draft.items.last.legPk),
              name: "Garden Depot", asPayment: true));
      expect([for (Transaction t in await rows(tester)) (t.amount, t.paid)], [(-340, true), (-40, true), (40, true)]);
      expect(await linkedTo(tester, row), "t:" + draft.items.last.legPk!);
      await dismissSnackbars(tester);
    });
  }
}
