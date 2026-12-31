import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/bankAccountPicker.dart' show BankIban;
import 'package:budget/pages/external/bankAccountsMappingPage.dart';
import 'package:budget/pages/external/bankConsentPage.dart';
import 'package:budget/pages/external/bankSourcePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebConsent.dart';
import 'package:budget/struct/external/enableBanking/ebSources.dart';
import 'package:budget/struct/external/iban.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/radioItems.dart' show RadioMark;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/account_text.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The accounts page of a bank login (EA-14): each bank account shows the bank's product name and
// full IBAN, the Cashcaval account that already reads it is preselected, and the account picker lists
// the Cashcaval accounts with Don't Link first. Every account is invented.

// A login at Northbank that returned `accounts`.
EbConsentResult loginWith(List<EbAccount> accounts) => EbConsentResult(
      EbSession(
        sessionId: "session-1",
        aspspName: "Northbank",
        aspspCountry: "RO",
        validUntil: DateTime(2027, 6, 10),
        accounts: accounts,
      ),
      EbPendingConsent(
        state: "s",
        aspsp: const EbAspsp(name: "Northbank", country: "RO"),
        validUntil: DateTime(2027, 6, 10),
        startedAt: DateTime(2026, 12, 12),
      ),
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    secretStore = MemorySecretStore();
  });

  test('a country code gives its flag', () {
    expect(countryFlag("RO"), "\u{1F1F7}\u{1F1F4}");
    expect(countryFlag("fi"), "\u{1F1EB}\u{1F1EE}");
    expect(countryFlag("XYZ"), "");
    expect(countryLabel("RO"), "\u{1F1F7}\u{1F1F4} RO");
    expect(countryLabel("1"), "1");
  });

  test('a search lists the selected country first, then the other countries', () {
    List<EbAspsp> banks = const [
      EbAspsp(name: "Northbank", country: "RO"),
      EbAspsp(name: "Société Bancaire", country: "RO"),
      EbAspsp(name: "Northbank", country: "FI"),
      EbAspsp(name: "Fjord Bank", country: "FI"),
      EbAspsp(name: "Alpine Bank", country: "AT"),
    ];
    var all = bankListSections(banks, country: "RO", query: "");
    expect([for (EbAspsp b in all.local) b.name], ["Northbank", "Société Bancaire"]);
    expect(all.elsewhere, isEmpty);

    var north = bankListSections(banks, country: "RO", query: "north");
    expect([for (EbAspsp b in north.local) "${b.country} ${b.name}"], ["RO Northbank"]);
    expect([for (EbAspsp b in north.elsewhere) "${b.country} ${b.name}"], ["FI Northbank"]);

    var bank = bankListSections(banks, country: "FI", query: "BANK");
    expect([for (EbAspsp b in bank.local) b.name], ["Fjord Bank", "Northbank"]);
    expect([for (EbAspsp b in bank.elsewhere) "${b.country} ${b.name}"],
        ["AT Alpine Bank", "RO Northbank"]);

    // Diacritics don't count.
    var societe = bankListSections(banks, country: "FI", query: "societe");
    expect(societe.local, isEmpty);
    expect([for (EbAspsp b in societe.elsewhere) b.name], ["Société Bancaire"]);
  });

  testWidgets('a known account is preselected, and the picker lists Cashcaval accounts', (tester) async {
    phoneScreen(tester, width: 360, height: 1800);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      ExternalAccount card = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      await db.externalAccountsDao.updateAccount(
        card.copyWith(identificationHash: const Value("hash-card")),
      );
      await db.into(db.wallets).insertOnConflictUpdate(
          testWallet("cash", "Cash", 1).copyWith(currency: const Value("eur")));
      await db.into(db.wallets).insert(testWallet("savings", "Savings", 2));
    });
    EbConsentResult result = loginWith(const [
      EbAccount(
        uid: "uid-card",
        identificationHash: "hash-card",
        iban: "RO00TEST0000000000004821",
        name: "Andrei Ionescu",
        currency: "RON",
        cashAccountType: "CARD",
        product: "Northbank Card",
      ),
      EbAccount(
        uid: "uid-current",
        identificationHash: "hash-current",
        iban: "RO00TEST0000000000007730",
        name: "Andrei Ionescu",
        currency: "RON",
        cashAccountType: "CACC",
        raw: {"details": "Northbank Current"},
      ),
    ]);
    await pumpExternalApp(tester, BankAccountsMappingPage(result: result), textScale: 1.3);
    await settle(tester);

    expect(find.text("Northbank Card"), findsOneWidget);
    expect(find.text("Northbank Current"), findsOneWidget);
    expect(find.text("RO00 TEST 0000 0000 0000 4821"), findsOneWidget);
    expect(find.text("Andrei Ionescu · RON · CARD"), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey("eb-account-choice-uid-card")),
        matching: find.text("Card"),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey("eb-account-choice-uid-current")),
        matching: find.text("Don't link"),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey("eb-account-choice-uid-current")));
    await settle(tester);
    expect(find.text("Select Account"), findsOneWidget);
    // Don't Link shows on the card and as the picker's first item.
    expect(find.text("Don't link"), findsNWidgets(2));
    // The accounts in the bank account's currency come first, and the others say theirs.
    double top(String name) => tester.getRect(find.byKey(ValueKey("picker-row-" + name))).top;
    expect(top("Don't link"), lessThan(top("Savings")));
    expect(top("Savings"), lessThan(top("Cash")));
    expect(find.text("In EUR"), findsOneWidget);
    expect(
      tester
          .widget<RadioMark>(find.descendant(
            of: find.byKey(const ValueKey("picker-row-Don't link")),
            matching: find.byType(RadioMark),
          ))
          .selected,
      isTrue,
    );
    await tester.tap(find.byKey(const ValueKey("picker-row-Cash")));
    await settle(tester);
    expect(find.text("Select Account"), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey("eb-account-choice-uid-current")),
        matching: find.text("Cash"),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey("eb-account-choice-uid-current")));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("picker-row-Don't link")));
    await settle(tester);
    expect(find.text("Select Account"), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey("eb-account-choice-uid-current")),
        matching: find.text("Don't link"),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  test('an IBAN is grouped by four', () {
    expect(groupIban("RO00TEST0000000000004821"), "RO00 TEST 0000 0000 0000 4821");
    expect(groupIban("MT00TEST000000000000000000ABC12"), "MT00 TEST 0000 0000 0000 0000 00AB C12");
    expect(groupIban("RO00 TEST 0000 0000 0000 4821"), "RO00 TEST 0000 0000 0000 4821");
    expect(groupIban("NO00TEST0000000"), "NO00 TEST 0000 000");
  });

  // An IBAN of Romania's length, and the 31 characters of Malta's.
  const String romanian = "RO00TEST0000000000004821";
  const String maltese = "MT00TEST000000000000000000ABC12";
  const EbAccount current = EbAccount(
    uid: "uid-current",
    identificationHash: "hash-current",
    iban: romanian,
    name: "Andrei Ionescu",
    currency: "RON",
    cashAccountType: "CACC",
    product: "Northbank Current",
  );
  const EbAccount long = EbAccount(
    uid: "uid-long",
    identificationHash: "hash-long",
    iban: maltese,
    currency: "EUR",
    cashAccountType: "SVGS",
    product: "Northbank International Premium Savings Account for the Whole Family",
  );
  const EbAccount card = EbAccount(
    uid: "uid-card",
    identificationHash: "hash-card",
    name: "Andrei Ionescu",
    currency: "RON",
    cashAccountType: "CARD",
    product: "Northbank Card",
  );

  testWidgets('the picker leaves out the accounts that the other bank accounts go to', (tester) async {
    phoneScreen(tester, width: 360, height: 1800);
    await openTestDatabase(tester);
    await pumpExternalApp(tester, BankAccountsMappingPage(result: loginWith(const [current, card])));
    await settle(tester);
    Finder row(String name) => find.byKey(ValueKey("picker-row-" + name));
    Future<void> choose(EbAccount a, String name) async {
      await tester.tap(find.byKey(ValueKey("eb-account-choice-${a.uid}")));
      await settle(tester);
      expect(row(name), findsOneWidget);
      await tester.tap(row(name));
      await settle(tester);
    }

    await choose(current, "Card");
    await tester.tap(find.byKey(const ValueKey("eb-account-choice-uid-card")));
    await settle(tester);
    expect(row("Card"), findsNothing);
    expect(row("Cash"), findsOneWidget);
    await tester.tap(row("Cash"));
    await settle(tester);
    // The bank account's own choice stays in its list, and an account that it gives up is free for the other one.
    await tester.tap(find.byKey(const ValueKey("eb-account-choice-uid-current")));
    await settle(tester);
    expect(row("Card"), findsOneWidget);
    expect(row("Cash"), findsNothing);
    await tester.tap(row("Don't link"));
    await settle(tester);
    await choose(card, "Card");
    expect(tester.takeException(), isNull);
  });

  testWidgets('one Cashcaval account gets one shadow account and one bank connection', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    Future<List<ExternalSource>> login(Map<String, EbAccountChoice> choices) =>
        linkBankAccounts(db, loginWith(const [current, card]), choices, deviceId: "device-1");
    await dbRun(tester, () async {
      const EbAccountChoice onCard = EbAccountChoice.newOn("card");
      expect(await login({current.uid: onCard, card.uid: onCard}), hasLength(1));
      ExternalAccount account = (await db.externalAccountsDao.getAccounts()).single;
      expect((account.storedName, account.identificationHash), ("Card", "hash-current"));
      // The same choices, after another device's shadow account came with a sync.
      EbAccountChoice linked = EbAccountChoice.link(account.externalAccountPk);
      expect(await login({current.uid: onCard, card.uid: linked}), hasLength(1));
      expect(await db.externalAccountsDao.getAccounts(), hasLength(1));
      expect(await db.select(db.externalSources).get(), hasLength(1));
    });
  });

  // Expects the whole IBAN on lines of its own inside `area`, broken only between its groups.
  void expectWholeIban(WidgetTester tester, String iban, Finder area) {
    String text = groupIban(iban);
    Finder shown = find.descendant(of: area, matching: find.text(text));
    expect(shown, findsOneWidget);
    RenderParagraph paragraph =
        tester.renderObject(find.descendant(of: shown, matching: find.byType(RichText)));
    expect(paragraph.didExceedMaxLines, isFalse, reason: iban);
    for (RegExpMatch group in RegExp(r'\S+').allMatches(text)) {
      expect(
        paragraph.getBoxesForSelection(
            TextSelection(baseOffset: group.start, extentOffset: group.end)),
        hasLength(1),
        reason: "${group[0]} of $iban",
      );
    }
    Rect box = tester.getRect(shown);
    Rect around = tester.getRect(area);
    expect(box.left, greaterThanOrEqualTo(around.left));
    expect(box.right, lessThanOrEqualTo(around.right));
    expect(box.bottom, lessThanOrEqualTo(around.bottom));
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets('the accounts page and its picker show the full IBAN at text scale $textScale',
        (tester) async {
      phoneScreen(tester, width: 360, height: 1800);
      await openTestDatabase(tester);
      await pumpExternalApp(
        tester,
        BankAccountsMappingPage(result: loginWith(const [current, long, card])),
        textScale: textScale,
      );
      await settle(tester);
      for (EbAccount a in [current, long]) {
        expectWholeIban(tester, a.iban!, find.byKey(ValueKey("eb-account-${a.uid}")));
      }
      // The lines of an account without one are the name and the facts.
      Finder withoutIban = find.byKey(const ValueKey("eb-account-uid-card"));
      expect(find.descendant(of: withoutIban, matching: find.byType(BankIban)), findsNothing);
      expect(find.descendant(of: withoutIban, matching: find.text("Andrei Ionescu · RON · CARD")),
          findsOneWidget);
      expect(tester.takeException(), isNull);

      for (EbAccount a in [current, long, card]) {
        await tester.tap(find.byKey(ValueKey("eb-account-choice-${a.uid}")));
        await settle(tester);
        Finder sheet = find.byType(PopupFramework);
        expect(find.descendant(of: sheet, matching: find.text(a.product!)), findsOneWidget);
        if (a.iban == null) {
          expect(find.descendant(of: sheet, matching: find.byType(BankIban)), findsNothing);
        } else {
          expectWholeIban(tester, a.iban!, sheet);
        }
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey("picker-row-Don't link")));
        await settle(tester);
      }
    });
  }

  testWidgets('the source page and the stored config mask the IBAN', (tester) async {
    phoneScreen(tester, width: 360, height: 1800);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalSource source = await dbRun(
      tester,
      () async => (await linkBankAccounts(
        db,
        loginWith(const [current]),
        {current.uid: const EbAccountChoice.newOn("card")},
        deviceId: "device-1",
      ))
          .single,
    );
    ExternalSource stored = (await dbRun(
      tester,
      () => (db.select(db.externalSources)
            ..where((s) => s.externalSourcePk.equals(source.externalSourcePk)))
          .getSingle(),
    ));
    expect(EbSourceConfig.of(db.externalAccountsDao.configOf(stored))!.maskedIban, "RO••4821");
    expect(stored.config, isNot(contains(romanian)));

    await pumpExternalApp(tester, BankSourcePage(externalSourcePk: source.externalSourcePk));
    await settle(tester);
    expect(findAccountText("● Card · Northbank Current · RO••4821"), findsOneWidget);
    expect(find.textContaining("TEST"), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
