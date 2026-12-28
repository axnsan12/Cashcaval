import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/statementColumnsPage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/external/statementTableParser.dart';
import 'package:budget/struct/recognizedLanguages.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/recognizedLanguagesSetting.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'helpers/settle_io.dart' show appears, disappears, settleIo;
import 'helpers/statement_harness.dart' hide settle;
import 'helpers/widget_harness.dart' show loadTestSettings;

// The languages that app scans and statements read dates in: the setting and its guess, the row and its sheet,
// and the columns page of a statement whose months are in a language that isn't on.
void main() {
  setUpAll(setUpStatementTests);
  setUp(() => loadTestSettings({}));

  void phoneIn(WidgetTester tester, List<Locale> locales) {
    tester.platformDispatcher.localesTestValue = locales;
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  }

  // Opens the sheet from the row, taps `languages`, and closes it.
  Future<void> pick(WidgetTester tester, List<String> languages) async {
    await scrollAndTap(tester, find.byType(RecognizedLanguagesSetting).first);
    Finder sheet = find.byKey(const ValueKey("recognized-languages"));
    await settleIo(tester, until: appears(sheet));
    for (String language in languages) {
      Finder item = find.descendant(of: sheet, matching: find.text(language));
      await tester.scrollUntilVisible(
        item,
        300,
        scrollable: find.ancestor(of: sheet, matching: find.byType(Scrollable)).first,
      );
      await tester.tap(item);
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.binding.handlePopRoute();
    await settleIo(tester, until: disappears(sheet));
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('every row shows the languages, and the sheet of one changes them all, at text scale $scale',
        (tester) async {
      phoneIn(tester, const [Locale("en", "RO")]);
      tester.view.physicalSize = const Size(360, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      List<List<String>> changes = [];
      await pumpAndOpen(
        tester,
        (context) => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: ListView(
              children: [
                RecognizedLanguagesSetting(onChanged: changes.add),
                const RecognizedLanguagesSetting(),
              ],
            ),
          ),
        )),
        textScale: scale,
      );
      expect(find.text("en, ro"), findsNWidgets(2));
      await pick(tester, ["ro", "de"]);
      expect(changes, [["en", "de"]]);
      expect(appStateSettings[recognizedLanguagesKey], ["en", "de"]);
      expect(find.text("en, de"), findsNWidgets(2));
      expect(tester.takeException(), isNull);
      // With nothing ticked, the guess is back.
      await pick(tester, ["en", "de"]);
      expect(appStateSettings[recognizedLanguagesKey], isNull);
      expect(changes.last, ["en", "ro"]);
      expect(find.text("en, ro"), findsNWidgets(2));
      // Closing the sheet as it was changes nothing.
      await pick(tester, []);
      expect(changes, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the guess follows the phone and the accounts until the user picks languages', (tester) async {
    TransactionWallet account(String currency) => TransactionWallet(
          walletPk: currency,
          name: currency,
          dateCreated: DateTime(2026),
          order: 0,
          currency: currency,
          decimals: 2,
          archived: false,
        );
    Future<List<String>> languages(List<Locale> phone, [List<String> currencies = const []]) async {
      phoneIn(tester, phone);
      await tester.pumpWidget(Provider<AllWallets>.value(
        value: AllWallets(list: [for (String currency in currencies) account(currency)], indexedByPk: const {}),
        child: const SizedBox(key: ValueKey("page")),
      ));
      return recognizedLanguages(tester.element(find.byKey(const ValueKey("page"))));
    }

    Future<void> save(List<String> languages) => tester.runAsync(
        () => saveRecognizedLanguages(tester.element(find.byKey(const ValueKey("page"))), languages));

    expect(await languages(const [Locale("en", "RO")]), ["en", "ro"]);
    expect(await languages(const [Locale("en", "US"), Locale("hu", "RO")]), ["en", "hu", "ro"]);
    // The phone names no country of the bank, but the account's currency does.
    expect(await languages(const [Locale("en", "GB")], ["eur", "ron", "btc"]), ["en", "ro"]);
    await save(["en", "de"]);
    expect(await languages(const [Locale("en", "RO")], ["pln"]), ["en", "de"]);
    // The guessed languages in another order are the guess.
    await languages(const [Locale("fr", "FR")]);
    await save(["fr", "en"]);
    expect(appStateSettings[recognizedLanguagesKey], isNull);
    appStateSettings[recognizedLanguagesKey] = ["xx"];
    expect(await languages(const [Locale("fr", "FR")]), ["en", "fr"]);
  });

  testWidgets('a statement with German months finds its date column once German is on', (tester) async {
    tester.view.physicalSize = const Size(360, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var (FinanceDatabase db, ExternalAccount account) = await openStatementDatabase(tester);
    appStateSettings[recognizedLanguagesKey] = ["en"];
    StatementFile file = csvStatement("meridian-dez.csv", [
      "Date,Description,Amount",
      "3. Dez. 2025,Cafe Luna,-9.50",
      "14. März 2025,Green Market,-140.25",
      "21. Okt. 2025,Salary,4250.00",
    ]);
    ExternalSource source = await run(
      tester,
      () => db.externalAccountsDao
          .sourceOfKind(account.externalAccountPk, ExternalSourceKind.statement, label: "Statements"),
    );
    DateWords english = DateWords.of(const ["en"]);
    StatementSetup setup = await run(
      tester,
      () => setupStatement(db, source, readStatementTables(file), locale: "en", words: english),
    );
    StatementUploadFlow flow = StatementUploadFlow(
      account: account,
      source: source,
      file: file,
      setup: setup,
      preferDayFirst: true,
      words: english,
      locale: "en",
    );
    await pumpAndOpen(
      tester,
      (context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => StatementColumnsPage(flow: flow))),
      textScale: 1.3,
    );
    expect(setup.template.columns[StatementColumn.date], isNull);
    expect(find.text("Dates in Another Language"), findsOneWidget);
    expect(find.text("de"), findsOneWidget);
    await pick(tester, ["de"]);
    expect(find.text("Dates in Another Language"), findsNothing);
    expect(find.text("en, de"), findsOneWidget);
    expect(flow.setup.template.columns[StatementColumn.date], 0);
    expect(flow.words.languages, ["en", "de"]);
    StatementPreview preview = await run(
      tester,
      () => previewStatement(db, account: account, source: source, file: file, setup: flow.setup, locale: "en", words: flow.words),
    );
    expect([for (var row in preview.parse.rows) row.eventDate].toSet(),
        {DateTime(2025, 12, 3), DateTime(2025, 3, 14), DateTime(2025, 10, 21)});
    expect(appStateSettings[recognizedLanguagesKey], ["en", "de"]);
    expect(tester.takeException(), isNull);
  });
}
