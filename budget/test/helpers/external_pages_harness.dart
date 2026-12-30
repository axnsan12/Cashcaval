import 'package:budget/colors.dart';
import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show AllComposites;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/transactionLinks.dart' show AllLinks;
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'settle_io.dart';
import 'widget_harness.dart';

export 'settle_io.dart' show settle;

// Shared setup of the external account screen tests: an in-memory database with two RON accounts,
// "Card" and "Cash", and the app's English strings. Data is invented.

TransactionWallet testWallet(String pk, String name, int order) =>
    TransactionWallet(
      walletPk: pk,
      name: name,
      colour: "#ff0000",
      dateCreated: DateTime(2026),
      order: order,
      currency: "ron",
      decimals: 2,
      archived: false,
    );

final List<TransactionWallet> testWallets = [
  testWallet("card", "Card", 0),
  testWallet("cash", "Cash", 1),
];

final AllWallets testAllWallets = AllWallets(
  list: testWallets,
  indexedByPk: {for (TransactionWallet w in testWallets) w.walletPk: w},
);

// Opens an in-memory database as the app's database, with the two accounts and a category. An
// `interceptor` sees every query.
Future<FinanceDatabase> openTestDatabase(
  WidgetTester tester, {
  QueryInterceptor? interceptor,
}) async {
  QueryExecutor executor = NativeDatabase.memory(setup: registerSearchFunctions);
  if (interceptor != null) executor = executor.interceptWith(interceptor);
  FinanceDatabase db = FinanceDatabase(executor);
  global.database = db;
  await tester.runAsync(() async {
    for (TransactionWallet w in testWallets) {
      await db
          .into(db.wallets)
          .insert(
            WalletsCompanion.insert(
              walletPk: Value(w.walletPk),
              name: w.name,
              order: w.order,
              currency: Value(w.currency),
            ),
          );
    }
    await db
        .into(db.categories)
        .insert(
          CategoriesCompanion.insert(
            categoryPk: Value("food"),
            name: "Food",
            order: 0,
          ),
        );
  });
  addTearDown(() async {
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => db.close());
  });
  return db;
}

// Runs database work outside the fake clock and returns its result.
Future<T> dbRun<T>(WidgetTester tester, Future<T> Function() work) async =>
    (await tester.runAsync(work)) as T;

// Sets a phone-sized screen for the test.
void phoneScreen(
  WidgetTester tester, {
  double width = 400,
  double height = 1800,
}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

// Shows `home` with Cashcaval's strings in `locale`, the accounts and a snackbar host, at `textScale`.
// `allWallets` replaces the two RON accounts. `links` and `composites` are what the app reads of the database.
Future<void> pumpExternalApp(
  WidgetTester tester,
  Widget home, {
  double textScale = 1,
  AllWallets? allWallets,
  AllLinks links = const AllLinks.empty(),
  AllComposites composites = const AllComposites.empty(),
  Locale locale = const Locale("en"),
  // Without it, the caller pumps every frame after the first one itself.
  bool settled = true,
}) async {
  await tester.pumpWidget(
    EasyLocalization(
      supportedLocales: {const Locale("en"), locale}.toList(),
      startLocale: locale,
      fallbackLocale: const Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const AppTranslations(),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: allWallets ?? testAllWallets),
            Provider<AllLinks>.value(value: links),
            Provider<AllComposites>.value(value: composites),
            Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: {}),
            ),
            Provider<AllPeople>.value(
              value: AllPeople(list: [], byTransactionPk: {}),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            theme: getLightTheme(),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: Stack(
                children: [
                  child!,
                  GlobalSnackbar(key: snackbarKey),
                ],
              ),
            ),
            home: home,
          ),
        ),
      ),
    ),
  );
  if (settled) await settle(tester);
}

// Pumps a page with an "open" button that runs `open`, and taps it.
Future<void> pumpAndOpen(
  WidgetTester tester,
  Future<void> Function(BuildContext context) open, {
  double textScale = 1,
  AllWallets? allWallets,
  AllComposites composites = const AllComposites.empty(),
}) async {
  await pumpExternalApp(
    tester,
    Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => open(context),
          child: const Text("open"),
        ),
      ),
    ),
    textScale: textScale,
    allWallets: allWallets,
    composites: composites,
  );
  await tester.tap(find.text("open"));
  await settle(tester);
}

// Links "Meridian Card" to the Card account, with its statement source.
Future<(ExternalAccount, ExternalSource)> seedCardAccount(
  FinanceDatabase db,
) async {
  ExternalAccount account = await db.externalAccountsDao.createAccount(
    walletPk: "card",
    currency: "RON",
    name: "Meridian Card",
    kind: ExternalAccountKind.card,
    institution: "Meridian",
    matchFrom: DateTime(2026, 10, 1),
  );
  ExternalSource source = await db.externalAccountsDao.sourceOfKind(
    account.externalAccountPk,
    ExternalSourceKind.statement,
    label: "Statements",
  );
  return (account, source);
}

// Adds a row of `source`, and its external transaction when `transactionPk` is new.
Future<void> seedRow(
  FinanceDatabase db,
  ExternalSource source,
  String pk,
  String transactionPk,
  double amount, {
  String? importPk,
}) async {
  if (await db.externalAccountsDao.getTransaction(transactionPk) == null) {
    await db
        .into(db.externalTransactions)
        .insert(
          ExternalTransactionsCompanion.insert(
            externalTransactionPk: transactionPk,
            externalAccountFk: source.externalAccountFk,
            status: ExternalRowStatus.booked,
            eventDate: DateTime(2026, 11, 3),
            amount: Value(amount),
            sourceKinds: 1 << source.kind.index,
            primaryRowFk: pk,
            dateCreated: DateTime(2026, 11, 3),
          ),
        );
  }
  await db
      .into(db.externalSourceRows)
      .insert(
        ExternalSourceRowsCompanion.insert(
          externalSourceRowPk: Value(pk),
          externalSourceFk: source.externalSourcePk,
          externalAccountFk: source.externalAccountFk,
          externalImportFk: Value(importPk),
          sourceRef: "s:$pk",
          status: ExternalRowStatus.booked,
          eventDate: DateTime(2026, 11, 3),
          amount: Value(amount),
          externalTransactionFk: Value(transactionPk),
        ),
      );
}

// Adds an applied statement import of Oct 6 – Nov 5, 2026 with one row per amount, each its own
// external transaction.
Future<void> seedImport(
  FinanceDatabase db,
  ExternalSource source,
  String importPk, {
  List<double> amounts = const [-23.4, -9.5],
  String fileName = "meridian-november.csv",
  ExternalTotalsCheck totalsCheck = ExternalTotalsCheck.passed,
}) async {
  await db
      .into(db.externalImports)
      .insert(
        ExternalImportsCompanion.insert(
          externalImportPk: Value(importPk),
          externalSourceFk: source.externalSourcePk,
          externalAccountFk: source.externalAccountFk,
          periodStart: DateTime(2026, 10, 6),
          periodEnd: DateTime(2026, 11, 5),
          complete: true,
          status: ExternalImportStatus.applied,
          totalsCheck: totalsCheck,
          fileName: Value(fileName),
          rowCount: amounts.length,
        ),
      );
  for (int i = 0; i < amounts.length; i++) {
    await seedRow(
      db,
      source,
      "$importPk-r$i",
      "e-$importPk-r$i",
      amounts[i],
      importPk: importPk,
    );
  }
}
