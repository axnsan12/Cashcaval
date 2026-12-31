import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/unlinkSheets.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/account_text.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The unlink sheet (EA-36), the remove source sheet (EA-37), the account delete notice and the
// merge question, with what each leaves in the database. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    // Unlinking clears the account from this store, and real file access hangs under fake async.
    aiSuggestionStore = AiSuggestionStore(storage: MemorySuggestionStorage());
  });

  // Adds a Cashcaval transaction on Card, created from the external transaction `fromPk`, and an
  // account rename rule.
  Future<void> seedCashcavalSide(
    FinanceDatabase db,
    ExternalAccount account,
    String fromPk,
  ) async {
    await db
        .into(db.transactions)
        .insert(
          TransactionsCompanion.insert(
            transactionPk: Value("t1"),
            name: "ZipRide",
            amount: -23.4,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            dateCreated: Value(DateTime(2026, 11, 3)),
          ),
        );
    await db
        .into(db.externalMatchDecisions)
        .insert(
          ExternalMatchDecisionsCompanion.insert(
            externalTransactionFk: fromPk,
            externalAccountFk: account.externalAccountPk,
            kind: ExternalDecisionKind.created,
          ),
        );
    await db.externalAccountsDao.saveRule(
      MerchantRenameRulesCompanion.insert(
        merchantRenameRulePk: Value("rule"),
        pattern: "ZIPRIDE*",
        displayName: "ZipRide",
        externalAccountFk: Value(account.externalAccountPk),
        origin: RenameRuleOrigin.manual,
      ),
    );
  }

  testWidgets(
    'the unlink sheet states the counts; Remove keeps Cashcaval transactions',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      late ExternalAccount account;
      await dbRun(tester, () async {
        ExternalSource source;
        (account, source) = await seedCardAccount(db);
        await seedImport(db, source, "nov");
        await seedCashcavalSide(db, account, "e-nov-r0");
      });
      bool? unlinked;
      await pumpAndOpen(tester, (context) async {
        unlinked = await openUnlinkAccountSheet(context, account);
      });

      expect(find.text("Remove Shadow Account?"), findsOneWidget);
      expect(findAccountText("● Card"), findsOneWidget);
      expect(find.text("This removes from Cashcaval:"), findsOneWidget);
      expect(find.text("the shadow account and its source"), findsOneWidget);
      expect(
        find.text("2 bank transactions and their links"),
        findsOneWidget,
      );
      expect(
        find.text(
          "Your Cashcaval transactions stay, including the one created from it. "
          "The statement files stay. "
          "Its rename rule stays and applies to all accounts: ZIPRIDE* → ZipRide.",
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey("external-danger-action")));
      await settle(tester);
      expect(unlinked, isTrue);
      await dbRun(tester, () async {
        expect(await db.externalAccountsDao.getAccounts(), isEmpty);
        expect(await db.select(db.externalTransactions).get(), isEmpty);
        expect(await db.select(db.externalSourceRows).get(), isEmpty);
        expect(
          (await db.select(db.transactions).get()).map((t) => t.transactionPk),
          ["t1"],
        );
        expect(
          (await db.externalAccountsDao.getRules()).single.externalAccountFk,
          isNull,
        );
      });
      // The snackbar that confirms the unlink comes and goes.
      expect(find.text("Shadow account removed"), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('Cancel leaves the account linked', (tester) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = (await dbRun(
      tester,
      () => seedCardAccount(db),
    )).$1;
    bool? unlinked;
    await pumpAndOpen(tester, (context) async {
      unlinked = await openUnlinkAccountSheet(context, account);
    });
    // An account without rows lists only itself and its source.
    expect(find.text("the shadow account and its source"), findsOneWidget);
    expect(find.textContaining("bank transaction"), findsNothing);
    await tester.tap(find.text("Cancel"));
    await settle(tester);
    expect(unlinked, isFalse);
    expect(
      await dbRun(tester, () => db.externalAccountsDao.getAccounts()),
      hasLength(1),
    );
  });

  testWidgets(
    'removing a source states the counts and keeps what other sources saw',
    (tester) async {
      phoneScreen(tester);
      FinanceDatabase db = await openTestDatabase(tester);
      late ExternalSource statements;
      late ExternalSource notifications;
      await dbRun(tester, () async {
        ExternalAccount account;
        (account, statements) = await seedCardAccount(db);
        notifications = await db.externalAccountsDao.sourceOfKind(
          account.externalAccountPk,
          ExternalSourceKind.notification,
          label: "Notifications",
        );
        await seedImport(db, statements, "nov");
        // The notification saw the second statement row's purchase too.
        await seedRow(db, notifications, "n1", "e-nov-r1", -9.5);
      });
      bool? removed;
      await pumpAndOpen(tester, (context) async {
        removed = await openRemoveSourceSheet(context, statements);
      });

      expect(find.text("Remove This Source?"), findsOneWidget);
      expect(find.text("Removes 2 rows from the shadow account."), findsOneWidget);
      expect(
        find.text(
          "1 of these transactions was also seen by another source. It stays.",
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          "1 bank transaction was seen only by this source. It goes, with its links.",
        ),
        findsOneWidget,
      );
      expect(find.text("Your Cashcaval transactions stay."), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey("external-danger-action")));
      await settle(tester);
      expect(removed, isTrue);
      await dbRun(tester, () async {
        ExternalAccountsDao dao = db.externalAccountsDao;
        expect(await dao.getSource(statements.externalSourcePk), isNull);
        List<ExternalTransaction> left = await db
            .select(db.externalTransactions)
            .get();
        expect(left.map((t) => t.externalTransactionPk), ["e-nov-r1"]);
        // The survivor merges again from the notification row alone.
        expect(
          left.single.sourceKinds,
          1 << ExternalSourceKind.notification.index,
        );
        expect(await db.select(db.externalImports).get(), isEmpty);
      });
    },
  );

  testWidgets(
    'deleting a linked Cashcaval account states the unlink with its counts',
    (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await pumpExternalApp(tester, const SizedBox());
      await dbRun(tester, () async {
        var (account, source) = await seedCardAccount(db);
        await seedImport(db, source, "nov");
        await seedCashcavalSide(db, account, "e-nov-r0");
      });
      String? notice = await dbRun(
        tester,
        () => externalUnlinkNoticeOfWallet("card"),
      );
      expect(
        notice,
        "Its shadow account is removed too. "
        "This removes from Cashcaval: the shadow account and its source; "
        "2 bank transactions and their links. "
        "The statement files stay. "
        "Its rename rule stays and applies to all accounts: ZIPRIDE* → ZipRide.",
      );
      expect(
        await dbRun(tester, () => externalUnlinkNoticeOfWallet("cash")),
        isNull,
      );
    },
  );

  testWidgets('merging two linked accounts asks which external account stays', (
    tester,
  ) async {
    phoneScreen(tester);
    FinanceDatabase db = await openTestDatabase(tester);
    late ExternalAccount onCard, onCash;
    await dbRun(tester, () async {
      onCard = (await seedCardAccount(db)).$1;
      onCash = await db.externalAccountsDao.createAccount(
        walletPk: "cash",
        currency: "RON",
        name: "Pocket",
        kind: ExternalAccountKind.other,
        matchFrom: DateTime(2026, 10, 1),
      );
    });
    bool? keepMoved;
    await pumpAndOpen(tester, (context) async {
      keepMoved = await askExternalAccountToKeep(
        context,
        from: testWallets[1],
        to: testWallets[0],
      );
    });
    expect(find.text("Keep Which Shadow Account?"), findsOneWidget);
    // Each has the name of its Cashcaval account, and its bank.
    Finder rowOf(ExternalAccount a) => find.byKey(ValueKey("external-keep-" + a.externalAccountPk));
    expect(find.descendant(of: rowOf(onCard), matching: findAccountText("● Card")), findsOneWidget);
    expect(find.descendant(of: rowOf(onCard), matching: find.text("Meridian")), findsOneWidget);
    expect(find.descendant(of: rowOf(onCash), matching: findAccountText("● Cash")), findsOneWidget);
    await tester.tap(rowOf(onCash));
    await settle(tester);
    expect(keepMoved, isTrue);

    await dbRun(tester, () async {
      await db.externalAccountsDao.moveAccountsToWallet(
        "cash",
        "card",
        keepMoved: true,
      );
      List<ExternalAccount> accounts = await db.externalAccountsDao
          .getAccounts();
      expect(accounts.map((a) => (a.externalAccountPk, a.walletFk)), [
        (onCash.externalAccountPk, "card"),
      ]);
    });
  });

  testWidgets(
    'merging into an account without an external account asks nothing',
    (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () => seedCardAccount(db));
      bool? keepMoved;
      await pumpAndOpen(tester, (context) async {
        keepMoved = await askExternalAccountToKeep(
          context,
          from: testWallets[0],
          to: testWallets[1],
        );
      });
      expect(find.text("Keep Which Shadow Account?"), findsNothing);
      expect(keepMoved, isFalse);
    },
  );
}
