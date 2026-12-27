import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settle_io.dart' as io;
import 'widget_harness.dart';

// Shared setup of the statement upload and external transactions tests: an in-memory database with
// one RON account, "Card", linked to the external account "Meridian Card", and the app's English
// strings. Data is invented.

final TransactionWallet cardWallet = TransactionWallet(
  walletPk: "card",
  name: "Card",
  colour: "#ff0000",
  dateCreated: DateTime(2026),
  order: 0,
  currency: "ron",
  decimals: 2,
  archived: false,
);

final AllWallets cardWallets = AllWallets(
  list: [cardWallet],
  indexedByPk: {"card": cardWallet},
);

// Lets a page settle. The preview of a statement tries the import and its matching in the database, so these pages take
// more rounds than others.
Future<void> settle(WidgetTester tester, {int rounds = 24, Duration step = const Duration(milliseconds: 100)}) =>
    io.settle(tester, rounds: rounds, step: step);

Future<void> setUpStatementTests() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  global.sharedPreferences = await SharedPreferences.getInstance();
  await EasyLocalization.ensureInitialized();
  await initializeDateFormatting("en");
}

// Opens an in-memory database as the app's database, with the Card account and "Meridian Card"
// linked to it. Returns the database and the external account.
Future<(FinanceDatabase, ExternalAccount)> openStatementDatabase(
  WidgetTester tester,
) async {
  await loadTestSettings({"selectedWalletPk": "card"});
  FinanceDatabase db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
  global.database = db;
  ExternalAccount account = (await tester.runAsync(() async {
    await db
        .into(db.wallets)
        .insert(
          WalletsCompanion.insert(
            walletPk: Value("card"),
            name: "Card",
            order: 0,
            currency: Value("ron"),
          ),
        );
    return db.externalAccountsDao.createAccount(
      walletPk: "card",
      currency: "ron",
      name: "Meridian Card",
      kind: ExternalAccountKind.card,
      matchFrom: DateTime(2026, 11, 1),
    );
  }))!;
  addTearDown(() async {
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => db.close());
  });
  return (db, account);
}

// Runs database work outside the fake clock and returns its result.
Future<T> run<T>(WidgetTester tester, Future<T> Function() work) async =>
    (await tester.runAsync(work)) as T;

// Sets a phone-sized screen.
void phoneScreen(
  WidgetTester tester, {
  double width = 400,
  double height = 2000,
}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

// Shows a page with an "open" button that runs `open`, taps it and lets the result settle. The
// app has Cashcaval's English strings, the Card account and a snackbar host, at `textScale`.
Future<void> pumpAndOpen(
  WidgetTester tester,
  Future<void> Function(BuildContext context) open, {
  double textScale = 1,
}) async {
  await tester.pumpWidget(
    EasyLocalization(
      supportedLocales: const [Locale("en")],
      startLocale: const Locale("en"),
      fallbackLocale: const Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const EnglishTranslations(),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: cardWallets),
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
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => open(context),
                  child: const Text("open"),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  await tester.tap(find.text("open"));
  await settle(tester);
}

// Checks how many transactions the preview on screen says its import adds, matches, changes and deletes.
void expectImportCounts({int added = 0, int matched = 0, int changed = 0, int deleted = 0}) {
  for (var (String name, int count) in [
    ("added", added),
    ("matched", matched),
    ("changed", changed),
    ("deleted", deleted),
  ]) {
    expect(
      find.descendant(of: find.byKey(ValueKey("import-count-" + name)), matching: find.text("$count")),
      findsOneWidget,
      reason: name,
    );
  }
}

// Scrolls the page until `finder` is built and visible, then taps it.
Future<void> scrollAndTap(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(finder);
  await settle(tester);
}

StatementFile csvStatement(String name, List<String> lines) => StatementFile(
  name: name,
  bytes: Uint8List.fromList(utf8.encode(lines.join("\n"))),
);

// A November statement whose balance column agrees with its rows.
StatementFile novemberStatement({String name = "meridian-nov.csv"}) =>
    csvStatement(name, [
      "Meridian Bank statement",
      "Date;Details;Debit;Credit;Balance",
      "03.11.2026;ZIPRIDE*TRIP;23,40;;1.204,50",
      "04.11.2026;FRESHMART 0423;84,00;;1.120,50",
      "05.11.2026;SALARY ACME;;5.200,00;6.320,50",
    ]);

// The same statement with balances that leave 20.50 unexplained.
StatementFile brokenStatement() => csvStatement("meridian-broken.csv", [
  "Date;Details;Debit;Credit;Balance",
  "03.11.2026;ZIPRIDE*TRIP;23,40;;1.204,50",
  "04.11.2026;FRESHMART 0423;84,00;;1.100,00",
  "05.11.2026;SALARY ACME;;5.200,00;6.300,00",
]);
