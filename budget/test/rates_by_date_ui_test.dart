import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/homePage/homePageRatesByDateCard.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/totalConversionSheet.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/transactionExchangeRate.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk, String currency) => TransactionWallet(
      walletPk: pk,
      name: currency.toUpperCase(),
      dateCreated: DateTime(2025),
      order: int.parse(pk),
      currency: currency,
      decimals: 2,
      archived: false,
    );

final AllWallets allWallets = AllWallets(
  list: [wallet("0", "ron"), wallet("1", "eur")],
  indexedByPk: {"0": wallet("0", "ron"), "1": wallet("1", "eur")},
);

final DatedRates rates = DatedRates.fromRows(
  snapshotRows: const [
    ("eur", "2024-03-02", 0.92),
    ("ron", "2024-03-02", 4.5724),
    ("eur", "2025-03-03", 0.92),
    ("ron", "2025-03-03", 4.554),
    ("eur", "2025-06-10", 0.90),
    ("ron", "2025-06-10", 4.545),
  ],
  customRows: const [],
  todaysRates: {"eur": 0.9, "ron": 4.59},
);

Transaction row(String pk, String walletFk, double amount, DateTime date,
        {double? rate, String? currency, FixedRateOrigin? origin}) =>
    Transaction(
      transactionPk: pk,
      name: pk,
      amount: amount,
      note: "",
      categoryFk: "food",
      walletFk: walletFk,
      dateCreated: date,
      income: amount > 0,
      paid: true,
      skipPaid: false,
      exchangeRate: rate,
      exchangeRateCurrency: currency,
      exchangeRateOrigin: origin,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() => loadTestSettings({
        "selectedWalletPk": "0",
        "exchangeRatesByDate": true,
        "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.59},
      }));

  group('the rate line', () {
    RateLineInfo? info(Transaction t, String currency) => rateLineInfo(t,
        accountCurrency: currency, primary: "ron", rates: rates);

    test('the rate of the day', () {
      RateLineInfo line = info(row("t", "1", -100, DateTime(2025, 3, 3, 12)), "eur")!;
      expect(line.kind, RateLineKind.day);
      expect(line.amount, closeTo(495, 1e-9));
      expect(line.label.toString(), "1 EUR = 4.9500 RON");
    });

    test('a day before the first snapshot uses the earliest rate', () {
      RateLineInfo line = info(row("t", "1", -20, DateTime(2024, 1, 15, 12)), "eur")!;
      expect(line.kind, RateLineKind.dayApproximate);
      expect(line.earliest, isTrue);
      expect(line.rateDay, "2024-03-02");
      expect(line.amount, closeTo(99.4, 1e-9));
    });

    test('a fixed rate the user set', () {
      RateLineInfo line = info(
          row("t", "1", -100, DateTime(2025, 3, 3, 12),
              rate: 4.973, currency: "ron", origin: FixedRateOrigin.user),
          "eur")!;
      expect(line.kind, RateLineKind.fixedByUser);
      expect(line.amount, closeTo(497.3, 1e-9));
    });

    test('a statement rate on a RON transaction shows the EUR amount', () {
      RateLineInfo line = info(
          row("t", "0", -101.8, DateTime(2025, 6, 10, 12),
              rate: 20 / 101.8, currency: "eur", origin: FixedRateOrigin.statement),
          "ron")!;
      expect(line.kind, RateLineKind.fixedByStatement);
      expect(line.amount, closeTo(20, 1e-9));
      expect(line.amountCurrency, "eur");
      expect(line.label.toString(), "1 EUR = 5.0900 RON");
    });

    test('none for a RON transaction without a fixed rate, or with the setting off', () {
      expect(info(row("t", "0", -10, DateTime(2025, 3, 3)), "ron"), isNull);
      expect(
          rateLineInfo(row("t", "1", -10, DateTime(2025, 3, 3)),
              accountCurrency: "eur",
              primary: "ron",
              rates: rates,
              settings: {"exchangeRatesByDate": false}),
          isNull);
    });
  });

  group('the Exchange Rate sheet', () {
    Future<FixedRateChoice?> openSheet(
        WidgetTester tester, Transaction transaction,
        {Future<void> Function()? act, double textScale = 1}) async {
      FixedRateChoice? result;
      bool popped = false;
      await tester.runAsync(() => EasyLocalization.ensureInitialized());
      await tester.runAsync(() => initializeDateFormatting("en"));
      await tester.pumpWidget(EasyLocalization(
        supportedLocales: [Locale("en")],
        startLocale: Locale("en"),
        fallbackLocale: Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const NoTranslations(),
        child: MultiProvider(
        providers: [
          Provider<AllWallets>.value(value: allWallets),
          Provider<DatedRates>.value(value: rates),
        ],
        child: MaterialApp(
          navigatorKey: navigatorKey,
          theme: getLightTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Builder(builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await Navigator.of(context).push<FixedRateChoice>(
                    MaterialPageRoute(
                      builder: (_) => Scaffold(
                        body: SingleChildScrollView(
                          child: ExchangeRateSheet(
                            transaction: transaction,
                            accountCurrency: "eur",
                            primary: "ron",
                          ),
                        ),
                      ),
                    ),
                  );
                  popped = true;
                },
                child: Text("open"),
              ),
            );
          }),
        ),
      )));
      currentDatedRates = rates;
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      await act?.call();
      await tester.pumpAndSettle();
      expect(popped, isTrue);
      return result;
    }

    testWidgets('typing the amount in RON fills the rate, and Set stores it',
        (tester) async {
      tester.view.physicalSize = const Size(500, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      FixedRateChoice? choice = await openSheet(
          tester, row("t", "1", -100, DateTime(2025, 3, 3, 12)), act: () async {
        await tester.enterText(
            find.descendant(
                of: find.byKey(ValueKey("fixed-amount-input")),
                matching: find.byType(EditableText)),
            "497.30");
        await tester.pump();
        EditableText rateField = tester.widget(find.descendant(
            of: find.byKey(ValueKey("fixed-rate-input")),
            matching: find.byType(EditableText)));
        expect(rateField.controller.text, "4.973");
        await tester.tap(find.text("set-rate"));
      });
      expect(choice?.rate, closeTo(4.973, 1e-9));
      expect(choice?.currency, "ron");
      expect(choice?.origin, FixedRateOrigin.user);
    });

    testWidgets('the sheet fits a phone at text scale 2', (tester) async {
      tester.view.physicalSize = const Size(390, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      FixedRateChoice? choice = await openSheet(
          tester,
          row("t", "1", -100, DateTime(2025, 3, 3, 12),
              rate: 4.973, currency: "ron", origin: FixedRateOrigin.statement),
          textScale: 2, act: () async {
        expect(tester.takeException(), isNull);
        await tester.tap(find.text("use-rate-of-the-day"));
      });
      expect(choice?.origin, FixedRateOrigin.user);
    });

    testWidgets('Use Rate of the Day stores origin user with no rate',
        (tester) async {
      tester.view.physicalSize = const Size(500, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      FixedRateChoice? choice = await openSheet(
          tester,
          row("t", "1", -100, DateTime(2025, 3, 3, 12),
              rate: 4.973, currency: "ron", origin: FixedRateOrigin.statement),
          act: () async {
        expect(find.text("statement-rate-explanation"), findsOneWidget);
        await tester.tap(find.text("use-rate-of-the-day"));
      });
      expect(choice?.rate, isNull);
      expect(choice?.origin, FixedRateOrigin.user);
    });
  });

  test('example 3: a EUR budget\'s breakdown', () {
    TotalBreakdown breakdown = totalBreakdown([
      row("museum", "1", -100, DateTime(2025, 3, 3, 12),
          rate: 4.973, currency: "ron", origin: FixedRateOrigin.user),
      row("train", "0", -148.5, DateTime(2025, 3, 3, 12)),
      row("dinner", "1", -50, DateTime(2025, 6, 10, 12)),
      row("boat", "0", -101.8, DateTime(2025, 6, 10, 12),
          rate: 20 / 101.8, currency: "eur", origin: FixedRateOrigin.statement),
    ], allWallets: allWallets, to: "eur", rates: rates);
    expect(breakdown.total, closeTo(-200, 1e-6));
    expect(breakdown.atTodaysRates, closeTo(-150 - 250.3 / 5.1, 1e-6));
    expect(breakdown.hasConversions, isTrue);
    CurrencyBreakdown ron = breakdown.currencies["ron"]!;
    expect([ron.count, ron.dayRateCount, ron.statementCount], [2, 1, 1]);
    expect(ron.lowestRate, closeTo(4.95, 1e-9));
    expect(ron.converted, closeTo(-50, 1e-6));
    expect(breakdown.currencies["eur"]!.converted, -150);
  });

  group('status and the home card', () {
    late FinanceDatabase db;
    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
      for ((String, String) w in [("0", "ron"), ("1", "eur")]) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(w.$1), name: w.$2, order: 0, currency: Value(w.$2)));
      }
    });
    tearDown(() => db.close());

    Future<void> add(String pk, String walletFk, DateTime date) =>
        db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(pk),
              name: pk,
              amount: -10,
              note: "",
              categoryFk: "food",
              walletFk: Value(walletFk),
              dateCreated: Value(date),
            ));

    test('the status counts cached, missing and early days', () async {
      await add("early", "1", DateTime(2024, 1, 15, 12));
      await add("march", "1", DateTime(2025, 3, 3, 12));
      await add("june", "1", DateTime(2025, 6, 10, 12));
      await storeSnapshot(db, "2025-03-03", {"eur": 0.92, "ron": 4.554}, {"eur", "ron"});
      RatesByDateStatus status = await ratesByDateStatus(db,
          primary: "ron",
          cachedCurrencyExchange: {"eur": 0.9, "ron": 4.59},
          now: DateTime(2025, 6, 20, 9));
      expect(status.daysBeforeFirstSnapshot, 1);
      expect(status.neededDays, greaterThanOrEqualTo(4));
      expect(status.cachedDays, 1);
      expect(status.missingDays, status.neededDays - 1);
    });

    test('the home card waits for a past transaction in another currency', () async {
      expect(await watchHasPastForeignTransactions("ron").first, isFalse);
      await add("ron", "0", DateTime(2025, 3, 3, 12));
      expect(await watchHasPastForeignTransactions("ron").first, isFalse);
      await add("eur", "1", DateTime(2025, 3, 3, 12));
      expect(await watchHasPastForeignTransactions("ron").first, isTrue);
    });
  });

  group('the row amount', () {
    Future<void> pumpAmount(WidgetTester tester, Transaction transaction,
        {required bool showOtherCurrency}) async {
      await tester.runAsync(() => EasyLocalization.ensureInitialized());
      await tester.pumpWidget(EasyLocalization(
        supportedLocales: [Locale("en")],
        startLocale: Locale("en"),
        fallbackLocale: Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const NoTranslations(),
        child: MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: allWallets),
            Provider<DatedRates>.value(value: rates),
          ],
          child: MaterialApp(
            theme: getLightTheme(),
            home: Scaffold(
              body: Center(
                child: TransactionEntryAmount(
                  transaction: transaction,
                  showOtherCurrency: showOtherCurrency,
                  unsetCustomCurrency: false,
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('a EUR row shows euros large and the RON conversion small',
        (tester) async {
      await pumpAmount(tester, row("t", "1", -12.34, DateTime(2025, 3, 3, 12)),
          showOtherCurrency: true);
      // 12.34 EUR at 4.95 RON a euro.
      Finder euros = find.textContaining("12.34");
      Finder lei = find.textContaining("61.08");
      expect(euros, findsOneWidget);
      expect(lei, findsOneWidget);
      expect(tester.getTopLeft(euros).dy, lessThan(tester.getTopLeft(lei).dy));
      expect(tester.getSize(euros).height,
          greaterThan(tester.getSize(lei).height));
    });

    testWidgets('a fixed rate converts the small line', (tester) async {
      await pumpAmount(
          tester,
          row("t", "1", -12.34, DateTime(2025, 3, 3, 12),
              rate: 4.973, currency: "ron", origin: FixedRateOrigin.user),
          showOtherCurrency: true);
      expect(find.textContaining("12.34"), findsOneWidget);
      expect(find.textContaining("61.37"), findsOneWidget);
    });

    testWidgets('a row in the primary currency shows one amount', (tester) async {
      await pumpAmount(tester, row("t", "0", -12.34, DateTime(2025, 3, 3, 12)),
          showOtherCurrency: false);
      expect(find.textContaining("12.34"), findsOneWidget);
      expect(find.textContaining("RON"), findsOneWidget);
    });
  });
}

class NoTranslations extends AssetLoader {
  const NoTranslations();

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async => {};
}
