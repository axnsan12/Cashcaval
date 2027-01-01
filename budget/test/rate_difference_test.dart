import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/widgets/paymentRateSheet.dart';
import 'package:budget/widgets/rateDifference.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:budget/widgets/transactionExchangeRate.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart' show testWallet;
import 'helpers/widget_harness.dart';

// How far the chosen rate is from the rate of the day, in the Exchange Rate sheets (TC-04, TC-05 of
// docs/features/transaction-currency.md). One euro is 5.00 lei. Data is invented.
final DateTime day = DateTime(2026, 11, 12, 19);
final DatedRates rates = DatedRates.fromRows(
  snapshotRows: const [("ron", "2026-11-12", 4.5), ("eur", "2026-11-12", 0.9)],
  customRows: const [],
);
final List<TransactionWallet> wallets = [
  testWallet("card", "Card", 0),
  testWallet("euro", "Cash EUR", 1).copyWith(currency: const Value("eur")),
];

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });
  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));
  tearDown(() => currentDatedRates = DatedRates.empty());

  // Shows a sheet on a 360 dp wide screen, as wide as the app shows it.
  Future<void> show(WidgetTester tester, Widget sheet,
      {double textScale = 1, String language = "en", DatedRates? known}) async {
    currentDatedRates = known ?? rates;
    tester.view.physicalSize = const Size(360, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(Container());
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en"), Locale("ro")],
      startLocale: Locale(language),
      saveLocale: false,
      path: "unused",
      assetLoader: const AppTranslations(),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(
                value: AllWallets(list: wallets, indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w})),
            Provider<DatedRates>.value(value: currentDatedRates),
          ],
          child: MaterialApp(
            theme: getLightTheme(),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: Scaffold(body: SingleChildScrollView(child: sheet)),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  final TransactionCurrency dinner =
      TransactionCurrency.atRate(originalAmount: 10, originalCurrency: "eur", rate: 5);
  PaymentRateSheet sheetOf(TransactionCurrency currency) =>
      PaymentRateSheet(currency: currency, accountCurrency: "ron", date: day, income: false);

  // What stands at the end of a row, or null, and whether it is amber.
  String? at(WidgetTester tester, String row) {
    Finder found = find.byKey(ValueKey("rate-difference-" + row));
    return found.evaluate().isEmpty
        ? null
        : tester.widget<TextFont>(find.descendant(of: found, matching: find.byType(TextFont)).first).text;
  }

  bool amber(WidgetTester tester, String row) {
    Finder found = find.byKey(ValueKey("rate-difference-" + row));
    return tester.widget<TextFont>(find.descendant(of: found, matching: find.byType(TextFont)).first).textColor ==
        getColor(tester.element(found), "warningOrange");
  }

  Future<void> type(WidgetTester tester, String field, String text) async {
    await tester.enterText(
        find.descendant(of: find.byKey(ValueKey(field)), matching: find.byType(EditableText)), text);
    await tester.pumpAndSettle();
  }

  test("the difference is a share of the day's rate, with its sign", () {
    expect(rateDifference(5.09, 5), closeTo(0.018, 1e-9));
    for ((double?, double?) c in [(null, 5), (5, null), (0, 5), (5, 0)]) {
      expect(rateDifference(c.$1, c.$2), isNull);
    }
    expect([0.018, -0.0204, 0.0004, -0.0004, 0.2].map(rateDifferenceText), ["+1.8%", "-2.0%", "0%", "0%", "+20.0%"]);
  });

  testWidgets("it follows what the user types, and the rate of the day has none", (tester) async {
    await show(tester, sheetOf(dinner));
    expect(find.byType(RateDifference), findsNothing);
    await type(tester, "payment-rate-input", "5.09");
    expect([at(tester, "typed"), at(tester, "charged")], ["+1.8%", null]);
    expect(amber(tester, "typed"), isFalse);
    await type(tester, "payment-rate-input", "5.6");
    expect((at(tester, "typed"), amber(tester, "typed")), ("+12.0%", true));
    await type(tester, "payment-amount-input", "49");
    expect([at(tester, "typed"), at(tester, "charged")], [null, "-2.0%"]);
    await type(tester, "payment-amount-input", "");
    expect(find.byType(RateDifference), findsNothing);
    await tester.tap(find.text("Rate of the day"));
    await tester.pumpAndSettle();
    expect(find.byType(RateDifference), findsNothing);
  });

  testWidgets("the bank's rate keeps its own while the user picks another", (tester) async {
    for (AccountAmountSource source in [AccountAmountSource.bankPending, AccountAmountSource.bankBooked]) {
      await show(tester, sheetOf(dinner.withAccountAmount(50.9, source: source)));
      expect([at(tester, "bank"), at(tester, "charged")], ["+1.8%", null]);
      await type(tester, "payment-amount-input", "56");
      expect([at(tester, "bank"), at(tester, "charged")], ["+1.8%", "+12.0%"]);
    }
  });

  testWidgets("without a rate of the day, nothing shows", (tester) async {
    await show(tester, sheetOf(dinner.withTypedRate(5.09)), known: DatedRates.empty());
    expect(find.byType(RateDifference), findsNothing);
  });

  testWidgets("a fixed rate of a transaction in its account's currency shows it too", (tester) async {
    Transaction paid(String walletFk, {double? rate, String? currency}) => Transaction(
          transactionPk: "t",
          name: "Hotel",
          amount: -100,
          note: "",
          categoryFk: "food",
          walletFk: walletFk,
          dateCreated: day,
          income: false,
          paid: true,
          skipPaid: false,
          exchangeRate: rate,
          exchangeRateCurrency: currency,
          exchangeRateOrigin: rate == null ? null : FixedRateOrigin.statement,
        );
    await show(tester, ExchangeRateSheet(transaction: paid("euro"), accountCurrency: "eur", primary: "ron"));
    expect(find.byType(RateDifference), findsNothing);
    await type(tester, "fixed-rate-input", "4.9");
    expect(at(tester, "fixed"), "-2.0%");
    await type(tester, "fixed-amount-input", "560");
    expect((at(tester, "fixed"), amber(tester, "fixed")), ("+12.0%", true));
    // The statement's rate reads per euro here too, so its sign means the same.
    await show(
        tester,
        ExchangeRateSheet(
            transaction: paid("card", rate: 1 / 5.09, currency: "eur"), accountCurrency: "ron", primary: "ron"));
    expect(at(tester, "fixed"), "+1.8%");
    await show(tester, ExchangeRateSheet(transaction: paid("euro"), accountCurrency: "eur", primary: "ron"),
        known: DatedRates.empty());
    await type(tester, "fixed-rate-input", "4.9");
    expect(find.byType(RateDifference), findsNothing);
  });

  for (String language in ["en", "ro"]) {
    for (double textScale in [1.0, 1.5]) {
      testWidgets("the rows fit a narrow screen ($language, text scale $textScale)", (tester) async {
        for (TransactionCurrency currency in [
          dinner.withTypedRate(6.25),
          dinner.withAccountAmount(62.5),
          dinner.withAccountAmount(62.5, source: AccountAmountSource.bankPending),
          dinner.withAccountAmount(62.5, source: AccountAmountSource.bankBooked),
        ]) {
          await show(tester, sheetOf(currency), textScale: textScale, language: language);
          expect(tester.takeException(), isNull);
          Finder shown = find.byType(RateDifference);
          expect(shown, findsOneWidget);
          expect(find.descendant(of: shown, matching: find.text("+25.0%")), findsOneWidget);
          expect(tester.getRect(shown).right, lessThanOrEqualTo(360));
          // Every text of the sheet shows whole.
          for (RenderParagraph text in tester.renderObjectList<RenderParagraph>(find.byType(RichText))) {
            expect(text.didExceedMaxLines, isFalse, reason: text.text.toPlainText());
          }
        }
      });
    }
  }
}
