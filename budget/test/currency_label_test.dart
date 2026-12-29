import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/homePage/homePageWalletList.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/transactionsAmountBox.dart';
import 'package:budget/widgets/walletEntry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The space between a code and its number, which doesn't break a line.
const String nb = "\u00A0";

// The space that the custom format puts before a symbol.
const String hair = "\u200A\u200A";

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    currenciesJSON = jsonDecode(
        File("assets/static/generated/currencies.json").readAsStringSync());
  });
  tearDownAll(() => currenciesJSON = {});

  // A custom format, which is the same on every machine.
  Map<String, dynamic> format({
    bool code = false,
    bool first = true,
    String delimiter = ",",
    String decimal = ".",
  }) =>
      {
        "selectedWalletPk": "card",
        "customNumberFormat": true,
        "numberFormatDelimiter": delimiter,
        "numberFormatDecimal": decimal,
        "numberFormatCurrencyFirst": first,
        "numberFormatCurrencyCode": code,
      };

  String money(double amount, {String? currency, bool? both}) =>
      convertToMoney(reviewWallets, amount,
          currencyKey: currency, addCurrencyName: both);

  group("an amount", () {
    test("shows the symbol before or after the number", () async {
      await loadTestSettings(format());
      expect(money(123), "lei123");
      expect(money(-1234.56, currency: "eur"), "-€1,234.56");
      await loadTestSettings(format(first: false));
      expect(money(123), "123${hair}lei");
    });

    test("shows the code in the symbol's place", () async {
      await loadTestSettings(format(code: true));
      expect(money(123), "RON${nb}123");
      expect(money(-1234.56, currency: "eur"), "-EUR${nb}1,234.56");
      await loadTestSettings(format(code: true, first: false));
      expect(money(123), "123${nb}RON");
      expect(money(-1234.56, currency: "eur"), "-1,234.56${nb}EUR");
    });

    test("shows both where it asks for both, with either label", () async {
      for (bool code in [false, true]) {
        await loadTestSettings(format(code: code));
        expect(money(140, currency: "eur", both: true), "€140 EUR");
      }
    });

    test("shows the code of a currency without a symbol once", () async {
      await loadTestSettings(format());
      expect(money(5, currency: "kes"), "5 KES");
      await loadTestSettings(format(code: true));
      expect(money(5, currency: "kes"), "KES${nb}5");
    });

    test("keeps a hidden currency hidden", () async {
      await loadTestSettings(format(code: true));
      expect(
          convertToMoney(reviewWallets, 5,
              customSymbol: "", forceHideCurrencyName: true),
          "5");
    });
  });

  test("a code has one space beside the number in the format of each language", () {
    String code(String locale, double amount) => spaceCurrencyCode(
        NumberFormat.currency(locale: locale, symbol: "RON", decimalDigits: 2)
            .format(amount),
        "RON");
    expect(code("en_US", 12), "RON${nb}12.00");
    expect(code("en_US", -12), "-RON${nb}12.00");
    expect(code("ro", 12), "12,00${nb}RON");
    expect(code("ro", -12), "-12,00${nb}RON");
    expect(code("nl", 12), "RON${nb}12,00");
  });

  testWidgets("a zero on a chart's axis follows the format", (tester) async {
    await loadTestSettings(format(first: false));
    late BuildContext context;
    await tester.pumpWidget(Builder(builder: (c) {
      context = c;
      return const SizedBox();
    }));
    expect(getWordedNumber(context, reviewWallets, 0, peak: 100), "0${hair}lei");
    appStateSettings["numberFormatCurrencyCode"] = true;
    expect(getWordedNumber(context, reviewWallets, 0, peak: 100), "0${nb}RON");
  });

  test("a signed amount puts its sign first and keeps every decimal", () async {
    await loadTestSettings(format(decimal: ",", delimiter: "."));
    String signed(double amount, String? currency) =>
        signedMoneyText(reviewWallets, amount, currency: currency);
    expect(signed(-12, "EUR"), "−€12,00");
    expect(signed(9.5, "RON"), "+lei9,50");
    expect(signed(-9.5, null), "−9,50");
    appStateSettings["numberFormatCurrencyCode"] = true;
    expect(signed(-12, "EUR"), "−EUR${nb}12,00");
    expect(signed(-9.5, null), "−9,50");
  });

  test("a rate has four decimals and the user's decimal sign", () async {
    await loadTestSettings(format(decimal: ",", delimiter: "."));
    appStateSettings["shortNumberFormat"] = "compact";
    const RateLabel rate = RateLabel("eur", 4.97, "ron");
    expect(rate.text(reviewWallets), "1 EUR = 4,9700 RON");
    expect(const RateLabel("eur", 5, "ron").text(reviewWallets), "1 EUR = 5,0000 RON");
    // The notes of Export to Cashew don't depend on the setting.
    expect(rate.toString(), "1 EUR = 4.9700 RON");
  });

  test("a balance in the account picker follows the label", () async {
    await loadTestSettings(format());
    TransactionWallet euro = reviewWallets.indexedByPk["euro"]!;
    expect(accountBalanceText(reviewWallets, euro, 140), "€140");
    appStateSettings["numberFormatCurrencyCode"] = true;
    expect(accountBalanceText(reviewWallets, euro, 140), "EUR${nb}140");
  });

  test("a bank row without an amount in the account's currency follows it too", () async {
    MatchingFixture f = MatchingFixture();
    await f.setUp(matchFrom: daysAgo(60));
    addTearDown(() => f.db.close());
    appStateSettings.addAll(format());
    await f.notify([
      MatchingFixture.row(daysAgo(1), -30, "PAYPOINT"),
    ]);
    ExternalTransaction row = await f.external("PAYPOINT");
    ExternalTransaction euros = row.copyWith(
      amount: const Value(null),
      originalAmount: const Value(-12),
      originalCurrency: const Value("EUR"),
    );
    expect(bankRowAmountText(reviewWallets, row, f.account), "−lei30.00");
    expect(bankRowAmountText(reviewWallets, euros, f.account), "−€12.00");
    appStateSettings["numberFormatCurrencyCode"] = true;
    expect(bankRowAmountText(reviewWallets, row, f.account), "−RON${nb}30.00");
    expect(bankRowAmountText(reviewWallets, euros, f.account), "−EUR${nb}12.00");
  });

  group("accounts in two currencies", () {
    Future<MatchingFixture> open(WidgetTester tester, {required bool code}) async {
      MatchingFixture f = await openReviewFixture(tester);
      appStateSettings.addAll(format(code: code));
      await dbWork(tester, () async {
        await (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals("euro")))
            .write(const WalletsCompanion(
          homePageWidgetDisplay: Value([HomePageWidgetDisplay.WalletList]),
        ));
        await f.cashcaval("salary", "Salary", 140, daysAgo(3), wallet: "euro");
      });
      return f;
    }

    Widget withPrimary(Widget child) => ListenableProvider<SelectedWalletPk>.value(
          value: SelectedWalletPk(selectedWalletPk: "card"),
          child: child,
        );

    for (bool code in [false, true]) {
      String label = code ? "Currency Code" : "Symbol";

      testWidgets("Edit Accounts shows the symbol and the code with $label",
          (tester) async {
        await open(tester, code: code);
        await pumpAndPush(tester, withPrimary(EditWalletsPage()));
        await settleIo(tester, until: appears(find.text("€140 EUR")));
        expect(find.text("lei0 RON"), findsWidgets);
      });

      testWidgets("the accounts on the home page follow $label", (tester) async {
        await open(tester, code: code);
        await pumpAndPush(
          tester,
          Scaffold(
            body: ListView(children: [withPrimary(HomePageWalletList())]),
          ),
        );
        await settleIo(tester, until: appears(find.byType(WalletEntryRow)));
        await tester.pump(const Duration(seconds: 3));
        expect(find.text(code ? "EUR${nb}140" : "€140"), findsOneWidget);
        expect(find.text("€140 EUR"), findsNothing);
      });

      testWidgets("a net worth shows the symbol and the code with $label",
          (tester) async {
        await loadTestSettings(format(code: code));
        await pumpAndPush(
          tester,
          Scaffold(
            body: Column(children: [
              for (String? currency in ["ron", null])
                TransactionsAmountBox(
                  label: "Total",
                  totalWithCountStream:
                      Stream.value(TotalWithCount(total: 5192.96, count: 3)),
                  textColor: Colors.black,
                  absolute: false,
                  currencyKey: currency,
                ),
            ]),
          ),
        );
        await tester.pump(const Duration(seconds: 3));
        expect(find.text("lei5,192.96 RON"), findsOneWidget);
        expect(find.text(code ? "RON${nb}5,192.96" : "lei5,192.96"),
            findsOneWidget);
      });
    }
  });

  group("the Number Format sheet", () {
    for (double textScale in [1.0, 1.5]) {
      testWidgets("sets the currency label at text scale $textScale",
          (tester) async {
        await loadAppFonts();
        await loadTestSettings(format());
        await pumpAndPush(
          tester,
          const Scaffold(
            body: SingleChildScrollView(child: SetNumberFormatPopup()),
          ),
          textScale: textScale,
          size: const Size(360, 1400),
        );
        expect(find.text("Currency Label"), findsOneWidget);
        expect(find.text("-lei1,234.56"), findsWidgets);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byType(DropdownSelect));
        await settle(tester);
        await tester.tap(find.text("Currency Code").last);
        await settle(tester);
        expect(appStateSettings["numberFormatCurrencyCode"], isTrue);
        expect(find.text("-RON${nb}1,234.56"), findsWidgets);
        expect(find.text("-lei1,234.56"), findsNothing);
        expect(tester.takeException(), isNull);
        // The label keeps its words whole, beside the picked value or above it.
        RenderParagraph label = tester.renderObject(find.descendant(
            of: find.text("Currency Label"), matching: find.byType(RichText)));
        expect(label.size.height, lessThan(16 * textScale * 1.5 * 2));

        await tester.tap(find.byType(DropdownSelect));
        await settle(tester);
        await tester.tap(find.text("Symbol").last);
        await settle(tester);
        expect(appStateSettings["numberFormatCurrencyCode"], isFalse);
      });
    }
  });
}
