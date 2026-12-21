import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/bankAccountsMappingPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebConsent.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The accounts page of a bank login (EA-14): each bank account shows the bank's product name and
// masked IBAN, the Cashcaval account that already reads it is preselected, and the account picker lists
// the Cashcaval accounts like Cashew's, with Don't Link first. Every account is invented.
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
    });
    EbConsentResult result = EbConsentResult(
      EbSession(
        sessionId: "session-1",
        aspspName: "Northbank",
        aspspCountry: "RO",
        validUntil: DateTime(2027, 6, 10),
        accounts: const [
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
        ],
      ),
      EbPendingConsent(
        state: "s",
        aspsp: const EbAspsp(name: "Northbank", country: "RO"),
        validUntil: DateTime(2027, 6, 10),
        startedAt: DateTime(2026, 12, 12),
      ),
    );
    await pumpExternalApp(tester, BankAccountsMappingPage(result: result), textScale: 1.3);
    await settle(tester);

    expect(find.text("Northbank Card"), findsOneWidget);
    expect(find.text("Northbank Current"), findsOneWidget);
    expect(find.text("Andrei Ionescu · RO••4821 · RON · CARD"), findsOneWidget);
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
    expect(find.text("Cash"), findsOneWidget);
    await tester.tap(find.text("Cash"));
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
    await tester.tap(find.text("Don't link"));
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
}
