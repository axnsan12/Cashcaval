import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/external/addFromExternal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/account_text.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/widget_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;

// Add and Edit on a bank row (EA-26): the add page shows the row's banner, keeps the linked account
// and records the decision `created` when it saves. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  // Imports a statement row "MONTHLY CARD FEE" and teaches Cashcaval that its name goes in Fees.
  Future<ExternalTransaction> seedFee(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () async {
        await f.statement(
          [MatchingFixture.row(daysAgo(3), -12.50, "MONTHLY CARD FEE")],
          daysAgo(30),
          daysAgo(1),
        );
        ExternalTransaction x = await f.external("MONTHLY CARD FEE");
        await f.db.into(f.db.associatedTitles).insert(
              AssociatedTitlesCompanion.insert(
                title: x.displayName ?? x.counterparty!,
                categoryFk: "fees",
                order: 0,
                isExactMatch: Value(false),
              ),
            );
        return x;
      });

  Finder bannerText(String text) => find.descendant(
        of: find.byKey(const ValueKey("external-add-banner")),
        matching: find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains(text),
        ),
      );

  testWidgets('the page shows the banner, keeps the account and records created on save',
      (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalTransaction fee = await seedFee(tester, f);
    String title = fee.displayName ?? fee.counterparty!;
    await pumpAndRun(
      tester,
      (context) => openAddFromExternal(context, fee.externalTransactionPk),
    );
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(bannerText("From Northbank card"), findsWidgets);
    expect(bannerText("12.50"), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey("external-add-banner-raw")),
        matching: find.text("MONTHLY CARD FEE"),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey("external-add-banner-account")),
        matching: findAccountText("● Card"),
        matchRoot: true,
      ),
      findsOneWidget,
    );
    // The account can't change: the page shows no account chips.
    expect(find.widgetWithText(ChoiceChip, "Cash"), findsNothing);
    expect(find.text("Fees"), findsWidgets);
    expect(
      find.descendant(of: find.byType(TitleInput), matching: find.text(title)),
      findsOneWidget,
    );

    await tester.tap(find.text("Add Transaction").last);
    await settleLong(tester, rounds: 20);
    expect(find.byType(AddTransactionPage), findsNothing);

    ExternalMatchDecision? decision = await dbWork(tester, () => f.decisionOf("MONTHLY CARD FEE"));
    expect(decision?.kind, ExternalDecisionKind.created);
    Transaction added = (await dbWork(
      tester,
      () => f.db.tryGetTransactionFromPk(decision!.entryRef!.transactionPk!),
    ))!;
    expect(added.name, title);
    expect(added.amount, -12.50);
    expect(added.income, isFalse);
    expect(added.walletFk, "card");
    expect(added.categoryFk, "fees");
    expect(added.dateCreated, daysAgo(3).add(const Duration(hours: 12)));
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (bool again in [false, true]) {
    testWidgets('${again ? "a second tap on the button" : "a tap on the category"} while the row is added adds it once',
        (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      ExternalTransaction fee = await seedFee(tester, f);
      int before = (await dbWork(tester, () => f.db.select(f.db.transactions).get())).length;
      await pumpAndRun(tester, (context) => openAddFromExternal(context, fee.externalTransactionPk));
      Finder add = find.text("Add Transaction").last;
      Offset then = tester.getCenter(again ? add : find.text("Fees").first);
      // Another write to the database holds the save up.
      Completer<void> written = Completer();
      Future<void> writing = f.db.transaction(() async {
        await f.db.customStatement("UPDATE categories SET name = name");
        await written.future;
      });
      await tester.pump();
      await tester.tap(add);
      await tester.pump();
      await tester.tapAt(then);
      await tester.pump();
      written.complete();
      await settleLong(tester, rounds: 20);
      await writing;
      expect(find.byType(AddTransactionPage), findsNothing);
      expect(find.byType(SelectCategory), findsNothing);
      expect(await dbWork(tester, () => f.db.select(f.db.transactions).get()), hasLength(before + 1));
      expect((await dbWork(tester, () => f.decisionOf("MONTHLY CARD FEE")))?.kind, ExternalDecisionKind.created);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('a booked row in another currency keeps the amount of the bank', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    addTearDown(() => currentDatedRates = DatedRates.empty());
    String pk = await dbWork(tester, () async {
      appStateSettings["cachedCurrencyExchange"] = {"eur": 1.0, "ron": 4.97};
      currentDatedRates = await loadDatedRates(f.db);
      await f.statement([
        MatchingFixture.row(daysAgo(3), -68, "TAVERNA LISBOA",
            originalAmount: -12, originalCurrency: "EUR"),
      ], daysAgo(30), daysAgo(1));
      await f.db.into(f.db.associatedTitles).insert(
          AssociatedTitlesCompanion.insert(title: "Taverna Lisboa", categoryFk: "food", order: 0));
      return (await f.external("TAVERNA")).externalTransactionPk;
    });
    await pumpAndRun(tester, (context) => openAddFromExternal(context, pk));
    expect(find.text("68 RON"), findsOneWidget);
    expect(find.textContaining("bank's rate"), findsOneWidget);
    await tester.tap(find.text("Add Transaction").last);
    await settleLong(tester, rounds: 20);
    Transaction added = await dbWork(tester, () => f.db.select(f.db.transactions).getSingle());
    expect((added.originalAmount, added.originalCurrency, added.amount, added.amountSource),
        (-12, "eur", -68, AccountAmountSource.bankBooked));
    await dismissSnackbars(tester);
  });

  testWidgets('a changed title still records the row as created', (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    ExternalTransaction fee = await seedFee(tester, f);
    await pumpAndRun(
      tester,
      (context) => openAddFromExternal(context, fee.externalTransactionPk),
    );
    await tester.enterText(
      find.descendant(of: find.byType(TitleInput), matching: find.byType(EditableText)).first,
      "Card fee",
    );
    await settleLong(tester, rounds: 3);
    await tester.tap(find.text("Add Transaction").last);
    await settleLong(tester, rounds: 20);
    ExternalMatchDecision? decision = await dbWork(tester, () => f.decisionOf("MONTHLY CARD FEE"));
    expect(decision?.kind, ExternalDecisionKind.created);
    Transaction added = (await dbWork(
      tester,
      () => f.db.tryGetTransactionFromPk(decision!.entryRef!.transactionPk!),
    ))!;
    expect(added.name, "Card fee");
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });
}
