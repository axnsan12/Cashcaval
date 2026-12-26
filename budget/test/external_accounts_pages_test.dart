import 'package:budget/database/tables.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/pages/external/addSourceSheet.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/linkExternalAccountSheet.dart';
import 'package:budget/pages/external/statementSourcePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/widgets/balanceNumbersCard.dart'
    show AccountColorDot, LinkedAccountName;
import 'package:budget/struct/external/reconcile.dart' show slateEndOf;
import 'package:budget/struct/external/reviewQueue.dart' show ReviewQueue, loadReviewQueue;
import 'package:budget/struct/external/slateKeys.dart' show firstSlateKey;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The external account screens of EA3: the link sheet (EA-03), the account list (EA-04), the account
// page (EA-05), the statement source page (EA-41) and the row of the account editor (EA-02). Data is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  // Opens the link sheet for the Card account on a page of its own and returns what it popped once
  // `act` is done.
  Future<Object?> runLinkSheet(
    WidgetTester tester,
    Future<void> Function() act, {
    double textScale = 1,
  }) async {
    Object? popped;
    await pumpAndOpen(
      tester,
      (context) async => popped = await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            body: SingleChildScrollView(
              child: LinkExternalAccountSheet(wallet: testWallets[0]),
            ),
          ),
        ),
      ),
      textScale: textScale,
    );
    await act();
    await settle(tester);
    return popped;
  }

  testWidgets('the link sheet creates the account and its statement source', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    DateTime now = DateTime.now();
    DateTime first = DateTime(now.year, now.month - 1, 1);
    await dbRun(tester, () async {
      for ((String, double, DateTime) t in [
        ("opening", 100, first.subtract(const Duration(days: 5))),
        ("that-day", -20, first.add(const Duration(hours: 20))),
      ]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(t.$1),
              name: t.$1,
              amount: t.$2,
              note: "",
              categoryFk: "1",
              walletFk: const Value("card"),
              dateCreated: Value(t.$3),
              paid: const Value(true),
            ));
      }
    });
    Object? popped = await runLinkSheet(tester, () async {
      expect(find.text("Link External Account"), findsOneWidget);
      expect(find.text("RON · the currency of Card"), findsOneWidget);
      expect(find.text("Bank connection"), findsOneWidget);
      expect(find.text("Enable Banking · Android"), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey("external-link-institution")),
          matching: find.byType(EditableText),
        ),
        "Meridian",
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey("external-link-kind")),
          matching: find.text("Card"),
        ),
      );
      await settle(tester);
      // The balance as it was in Cashcaval at the end of the first day of last month, picked on the calendar.
      await tester.tap(find.byKey(const ValueKey("external-link-slate-cashcaval")));
      await settle(tester);
      expect(find.text("Today"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("external-link-slate-day")));
      await settle(tester);
      await tester.tap(find.byTooltip("Previous month"));
      await settle(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(DatePickerDialog),
          matching: find.text("1"),
        ),
      );
      await tester.tap(find.text("OK"));
      await settle(tester);
      await tester.tap(
        find.byKey(const ValueKey("external-source-option-statement")),
      );
    });

    expect(popped, isA<LinkedExternalAccount>());
    expect((popped as LinkedExternalAccount).firstSource, ExternalSourceKind.statement);
    await dbRun(tester, () async {
      ExternalAccount account =
          (await db.externalAccountsDao.getAccounts()).single;
      expect(account.name, "Card");
      expect(account.kind, ExternalAccountKind.card);
      expect(account.institution, "Meridian");
      expect(account.currency, "ron");
      expect(account.walletFk, "card");
      expect(account.matchFrom, first);
      ExternalBalance slate = (await db.select(db.externalBalances).get()).single;
      expect(slate.externalBalancePk, firstSlateKey(account.externalAccountPk));
      expect([slate.cleanSlate, slate.type, slate.amount],
          [true, ExternalBalanceType.cashcaval, 80]);
      expect(slate.referenceDate, slateEndOf(first));
      List<ExternalSource> sources = await db.externalAccountsDao.getSources(
        account.externalAccountPk,
      );
      expect(sources.map((s) => s.kind), [ExternalSourceKind.statement]);
    });
  });

  for (bool asInCashcaval in [true, false]) {
    testWidgets("a first clean slate for today is one for now, ${asInCashcaval ? "as in Cashcaval" : "typed"}",
        (tester) async {
      phoneScreen(tester, height: 1600);
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(
          tester,
          () => db.into(db.transactions).insert(TransactionsCompanion.insert(
                name: "Opening",
                amount: 100,
                note: "",
                categoryFk: "1",
                walletFk: const Value("card"),
                dateCreated: Value(DateTime.now().subtract(const Duration(days: 5))),
                paid: const Value(true),
              )));
      await runLinkSheet(tester, () async {
        await tester.tap(find.byKey(ValueKey("external-link-slate-" + (asInCashcaval ? "cashcaval" : "amount"))));
        await settle(tester);
        if (!asInCashcaval) {
          await tester.enterText(
              find.descendant(
                  of: find.byKey(const ValueKey("external-link-slate-value")),
                  matching: find.byType(EditableText)),
              "90");
        }
        await tester.tap(find.byKey(const ValueKey("external-source-option-statement")));
      });
      ExternalBalance slate =
          (await dbRun(tester, () => db.select(db.externalBalances).get())).single;
      expect([slate.type, slate.amount],
          asInCashcaval ? [ExternalBalanceType.cashcaval, 100] : [ExternalBalanceType.reading, 90]);
      // What is paid later today comes after it.
      expect(slate.referenceDate.isAfter(DateTime.now()), isFalse);
    });
  }

  testWidgets('the link sheet holds at large text', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    await openTestDatabase(tester);
    await runLinkSheet(tester, () async {
      expect(find.text("First Source"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text("Other"));
    }, textScale: 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the account page lists the statement source with its last import',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      late ExternalAccount account;
      await dbRun(tester, () async {
        ExternalSource source;
        (account, source) = await seedCardAccount(db);
        await seedImport(db, source, "nov");
      });
      await pumpExternalApp(
        tester,
        ExternalAccountPage(externalAccountPk: account.externalAccountPk),
      );

      Finder header = find.byKey(const ValueKey("external-account-header"));
      for (String text in ["Card · Meridian · ", "mirrors", "Card"]) {
        expect(find.descendant(of: header, matching: find.text(text)), findsOneWidget);
      }
      expect(find.descendant(of: header, matching: find.byType(AccountColorDot)), findsOneWidget);
      expect(find.text("2 transactions"), findsOneWidget);
      expect(find.text("Statements"), findsOneWidget);
      expect(find.text("Oct 6 – Nov 5, 2026 · totals ✓"), findsOneWidget);
      expect(find.text("Add Source"), findsOneWidget);
      expect(find.text("Upload Statement"), findsOneWidget);
      expect(find.text("Automatic · 5 days for now"), findsOneWidget);

      // Renaming the account updates the page through the database.
      await dbRun(
        tester,
        () => db.externalAccountsDao.updateAccount(
          account.copyWith(postingDelayDays: Value(3)),
        ),
      );
      await settle(tester);
      expect(find.text("3 days"), findsOneWidget);
    },
  );

  testWidgets('the account page opens with what the caller knows in its first frame', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    late ExternalAccount account;
    late ReviewQueue queue;
    await dbRun(tester, () async {
      ExternalSource source;
      (account, source) = await seedCardAccount(db);
      await seedImport(db, source, "nov");
      queue = await loadReviewQueue(db, account);
    });
    // The page builds inside a tap, so that no query has answered when its first frame is checked.
    bool shown = false;
    late StateSetter show;
    await pumpExternalApp(
      tester,
      StatefulBuilder(builder: (context, setState) {
        show = setState;
        return shown
            ? ExternalAccountPage(
                externalAccountPk: account.externalAccountPk,
                initialAccount: account,
                initialQueue: queue,
              )
            : const SizedBox.shrink();
      }),
    );
    show(() => shown = true);
    await tester.pump();
    expect(find.byKey(const ValueKey("external-account-header")), findsOneWidget);
    expect(find.text("2 transactions"), findsOneWidget);
    expect(find.byKey(const ValueKey("external-account-review")), findsOneWidget);
    // The generic title and an empty account's text never show.
    expect(find.text("External Account"), findsNothing);
    expect(find.text("No transactions yet"), findsNothing);
    await settle(tester);
    expect(find.text("2 transactions"), findsOneWidget);
  });

  testWidgets('Add Source opens with the account\'s sources already marked', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    late ExternalAccount account;
    await dbRun(tester, () async {
      ExternalSource source;
      (account, source) = await seedCardAccount(db);
      await seedImport(db, source, "nov");
    });
    await pumpExternalApp(
      tester,
      ExternalAccountPage(externalAccountPk: account.externalAccountPk),
    );
    await tester.tap(find.byKey(const ValueKey("external-account-add-source")));
    // The first frame that builds the sheet already marks the statement source as added.
    Finder sheet = find.byType(AddSourceSheet, skipOffstage: false);
    for (int frame = 0; frame < 30 && sheet.evaluate().isEmpty; frame++) {
      await tester.pump();
    }
    expect(sheet, findsOneWidget);
    expect(find.text("Added · last Nov 5, 2026", skipOffstage: false), findsOneWidget);
    await settle(tester);
    expect(find.text("Added · last Nov 5, 2026"), findsOneWidget);
  });

  testWidgets('the account page holds at large text', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    late ExternalAccount account;
    await dbRun(tester, () async {
      ExternalSource source;
      (account, source) = await seedCardAccount(db);
      await seedImport(
        db,
        source,
        "nov",
        totalsCheck: ExternalTotalsCheck.acceptedByUser,
      );
    });
    await pumpExternalApp(
      tester,
      ExternalAccountPage(externalAccountPk: account.externalAccountPk),
      textScale: 2,
    );
    expect(
      find.text("Oct 6 – Nov 5, 2026 · totals not verified"),
      findsOneWidget,
    );
    // Add Source and Upload Statement stack instead of sharing a row.
    Rect add = tester.getRect(
      find.byKey(const ValueKey("external-account-add-source")),
    );
    Rect upload = tester.getRect(
      find.byKey(const ValueKey("external-account-upload-statement")),
    );
    expect(upload.top, greaterThanOrEqualTo(add.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the account list shows each account with its Cashcaval account and status',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () async {
        var (_, source) = await seedCardAccount(db);
        await seedImport(db, source, "nov");
      });
      await pumpExternalApp(tester, const ExternalAccountsPage());
      expect(find.text("Meridian Card"), findsOneWidget);
      // The Cashcaval account shows with its circle.
      Finder name = find.byType(LinkedAccountName);
      expect(
        find.descendant(of: name, matching: find.byType(AccountColorDot)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: name, matching: find.text("Card")),
        findsOneWidget,
      );
      expect(find.text("CSV"), findsOneWidget);
      expect(find.text("Last statement Oct 6 – Nov 5, 2026"), findsOneWidget);
      expect(find.text("Link External Account"), findsOneWidget);
    },
  );

  for (double scale in [1.0, 1.5]) {
    testWidgets('the statement source page lines its titles up with the content at text scale $scale', (
      tester,
    ) async {
      await loadAppFonts();
      phoneScreen(tester, width: 360, height: 1800);
      FinanceDatabase db = await openTestDatabase(tester);
      late ExternalSource source;
      await dbRun(tester, () async {
        source = (await seedCardAccount(db)).$2;
        await seedImport(db, source, "nov");
      });
      await pumpExternalApp(
        tester,
        StatementSourcePage(externalSourcePk: source.externalSourcePk),
        textScale: scale,
      );
      double left = tester.getTopLeft(find.text("Oct 6 – Nov 5, 2026")).dx;
      for (String title in ["Imports", "Password", "Files in Drive"]) {
        expect(tester.getTopLeft(find.text(title)).dx, left, reason: title);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'the statement source page changes the kept copy and removes an import',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      late ExternalSource source;
      await dbRun(tester, () async {
        source = (await seedCardAccount(db)).$2;
        await seedImport(db, source, "nov");
      });
      await pumpExternalApp(
        tester,
        StatementSourcePage(externalSourcePk: source.externalSourcePk),
      );

      expect(find.text("Oct 6 – Nov 5, 2026"), findsOneWidget);
      expect(
        find.text("meridian-november.csv · 2 rows · totals ✓"),
        findsOneWidget,
      );
      expect(
        find.text("Files go to My Drive › Cashcaval › Statements › Meridian Card"),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey("statement-keep-decrypted")));
      await settle(tester);
      ExternalSource stored = (await dbRun(
        tester,
        () => db.externalAccountsDao.getSource(source.externalSourcePk),
      ))!;
      expect(
        keptCopyOf(db.externalAccountsDao.configOf(stored)),
        ExternalKeptCopy.decrypted,
      );
      await tester.tap(find.byKey(const ValueKey("statement-keep-none")));
      await settle(tester);
      expect(find.textContaining("Files go to"), findsNothing);

      await tester.tap(find.text("Oct 6 – Nov 5, 2026"));
      await settle(tester);
      await tester.tap(
        find.byKey(const ValueKey("statement-source-remove-import")),
      );
      await settle(tester);
      expect(
        find.text(
          "Removes its 2 rows. 2 external transactions that only this import saw go, with "
          "their links. Your Cashcaval transactions and the file in Drive stay.",
        ),
        findsOneWidget,
      );
      await tester.tap(find.text("Remove"));
      await settle(tester);

      expect(
        find.text("No statements yet. Upload one to fill this account."),
        findsOneWidget,
      );
      await dbRun(tester, () async {
        expect(await db.select(db.externalImports).get(), isEmpty);
        expect(await db.select(db.externalSourceRows).get(), isEmpty);
        expect(await db.select(db.externalTransactions).get(), isEmpty);
        expect(
          await db.externalAccountsDao.getSource(source.externalSourcePk),
          isNotNull,
        );
      });
    },
  );

  // The account editor queries the database while it shows, so the data is in place before it opens.
  testWidgets(
    'Edit account shows the External Account row, and the linked account',
    (tester) async {
      phoneScreen(tester, height: 2400);
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () => seedCardAccount(db));
      Finder row = find.byKey(const ValueKey("external-account-wallet-row"));

      await pumpExternalApp(
        tester,
        AddWalletPage(
          key: const ValueKey("cash"),
          wallet: testWallets[1],
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
      );
      expect(
        find.descendant(of: row, matching: find.text("External Account")),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: row,
          matching: find.text(
            "Not linked. Mirror a bank account, card statement, bank app or other external API.",
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text("Link")),
        findsOneWidget,
      );

      await pumpExternalApp(
        tester,
        AddWalletPage(
          key: const ValueKey("card"),
          wallet: testWallets[0],
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
      );
      expect(
        find.descendant(of: row, matching: find.text("Meridian Card")),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text("No statements yet")),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text("Link")),
        findsNothing,
      );
    },
  );
}
