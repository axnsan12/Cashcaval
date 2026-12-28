import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/bankAccountsMappingPage.dart';
import 'package:budget/pages/external/bankConsentPage.dart';
import 'package:budget/pages/external/enableBankingSetupPage.dart' show ebControlPanelUrl;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebApp.dart';
import 'package:budget/struct/external/enableBanking/ebConsent.dart';
import 'package:budget/struct/external/enableBanking/jwt.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The login at a bank (EA-13): the sheet starts with linking the accounts in the Control Panel for a new
// bank, and goes straight to the login for a renewal. A login that returns no accounts (EA-14) offers
// the sheet again. Every bank and account is invented.

class _Signer implements EbSigner {
  @override
  Future<Uint8List> sign(Uint8List data) async => Uint8List.fromList(List.filled(32, 7));
}

// Answers like Enable Banking for one bank, whose login returns `accounts`.
class _FakeEnableBanking {
  List<Map<String, dynamic>> accounts = [];
  http.Response? sessionFailure;
  http.Response? listFailure;
  // The state of each login that was started, in order.
  List<Map<String, dynamic>> logins = [];

  http.Response json(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {"content-type": "application/json; charset=utf-8"},
      );

  Future<http.Response> answer(http.Request request) async {
    switch (request.url.path) {
      case "/aspsps":
        return listFailure ??
            json({
              "aspsps": [
                {"name": "Northbank", "country": "FI", "maximum_consent_validity": 30 * 86400},
                {"name": "Lumen Bank", "country": "RO", "maximum_consent_validity": 60 * 86400},
                {"name": "Northbank", "country": "RO", "maximum_consent_validity": 90 * 86400},
              ],
            });
      case "/auth":
        logins.add(jsonDecode(request.body) as Map<String, dynamic>);
        return json({
          "url": "https://login.example.com/${logins.length}",
          "authorization_id": "auth-${logins.length}",
        });
      case "/sessions":
        return sessionFailure ??
            json({
              "session_id": "session-${logins.length}",
              "accounts": accounts,
              "aspsp": {"name": "Northbank", "country": "RO"},
              "access": {"valid_until": "2027-06-10T00:00:00Z"},
            });
    }
    return json({"message": "Not found"}, 404);
  }

  EnableBankingClient client() => EnableBankingClient(
        appId: "app-1",
        signer: _Signer(),
        httpClient: MockClient(answer),
      );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  const MethodChannel launcher = MethodChannel("plugins.flutter.io/url_launcher");
  late _FakeEnableBanking bank;
  late List<String> opened;
  late BuildContext home;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    await global.sharedPreferences.clear();
    secretStore = MemorySecretStore();
    await saveEbApp(const EbApp(appId: "app-1", key: EbKeyKind.pem));
    bank = _FakeEnableBanking();
    enableBankingClient = ({http.Client? httpClient}) async => bank.client();
    opened = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(launcher, (call) async {
      if (call.method == "launch") opened.add((call.arguments as Map)["url"] as String);
      return true;
    });
  });

  tearDown(() {
    enableBankingClient = defaultEnableBankingClient;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(launcher, null);
  });

  Future<ExternalAccount> openHome(WidgetTester tester, {double textScale = 1}) async {
    phoneScreen(tester, width: 360, height: 800);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(
      tester,
      () => db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      ),
    );
    await pumpExternalApp(
      tester,
      Builder(builder: (context) {
        home = context;
        return const Scaffold(body: Text("Home"));
      }),
      textScale: textScale,
    );
    await settle(tester);
    return account;
  }

  // Brings the user back from the login that was started last.
  Future<void> returnFromBank(WidgetTester tester) async {
    openBankCallback(home, {"code": "code", "state": bank.logins.last["state"] as String});
    await settle(tester);
  }

  Finder key(String value) => find.byKey(ValueKey(value));

  for (double textScale in [1.0, 1.5]) {
    testWidgets('a new bank is linked in the Control Panel before the login, at $textScale',
        (tester) async {
      ExternalAccount account = await openHome(tester, textScale: textScale);
      openBankConnection(home, account);
      await settle(tester);
      await tester.tap(key("eb-bank-RO-Northbank"));
      await settle(tester);

      expect(find.text("1. Link Your Accounts"), findsOneWidget);
      expect(find.text("2. Log In"), findsOneWidget);
      expect(find.textContaining("its own login at Northbank"), findsOneWidget);
      expect(tester.getRect(key("eb-consent-control-panel")).bottom,
          lessThan(tester.getRect(find.text("2. Log In")).top));
      expect(tester.getRect(key("eb-consent-continue")).bottom, lessThanOrEqualTo(800));
      expect(tester.takeException(), isNull);

      // The Control Panel opens in the browser. The sheet waits for the second step.
      await tester.tap(key("eb-consent-control-panel"));
      await settle(tester);
      expect(opened, [ebControlPanelUrl]);
      expect(bank.logins, isEmpty);
      expect(key("eb-consent-continue"), findsOneWidget);

      await tester.tap(key("eb-consent-continue"));
      await settle(tester);
      expect(opened, [ebControlPanelUrl, "https://login.example.com/1"]);
      expect(bank.logins, hasLength(1));
    });
  }

  testWidgets('a renewal goes straight to the login and keeps its page open', (tester) async {
    ExternalAccount account = await openHome(tester);
    late BuildContext source;
    pushRoute(home, Builder(builder: (context) {
      source = context;
      return const Scaffold(body: Text("Source"));
    }));
    await settle(tester);
    renewBankAccess(source, account, const EbAspsp(name: "Northbank", country: "RO"));
    await settle(tester);
    expect(key("eb-consent-control-panel"), findsNothing);
    expect(find.text("1. Link Your Accounts"), findsNothing);
    await tester.tap(key("eb-consent-continue"));
    await settle(tester);

    bank.accounts = [
      {"uid": "uid-1", "identification_hash": "hash-1", "currency": "RON", "product": "Current"},
    ];
    await returnFromBank(tester);
    expect(key("eb-account-uid-1"), findsOneWidget);
    Navigator.of(tester.element(find.byType(BankAccountsMappingPage))).pop();
    await settle(tester);
    expect(find.text("Source"), findsOneWidget);
  });

  // The longest access that a login asks for, in whole days from now.
  int daysAsked(Map<String, dynamic> login) {
    DateTime until = DateTime.parse((login["access"] as Map)["valid_until"] as String);
    return (until.difference(DateTime.now()).inMinutes / Duration.minutesPerDay).round();
  }

  testWidgets('a renewal asks for no longer than the bank allows', (tester) async {
    ExternalAccount account = await openHome(tester);
    // A source's config names the bank without its limit.
    renewBankAccess(home, account, const EbAspsp(name: "Northbank", country: "RO"));
    await settle(tester);
    expect(find.textContaining("for 90 days"), findsOneWidget);
    await tester.tap(key("eb-consent-continue"));
    await settle(tester);
    expect(daysAsked(bank.logins.single), 89);
  });

  testWidgets('a renewal goes on without the bank list', (tester) async {
    ExternalAccount account = await openHome(tester);
    bank.listFailure = bank.json({"message": "Internal error"}, 500);
    renewBankAccess(home, account, const EbAspsp(name: "Northbank", country: "RO"));
    await settle(tester);
    expect(find.textContaining("for 180 days"), findsOneWidget);
    await tester.tap(key("eb-consent-continue"));
    await settle(tester);
    expect(daysAsked(bank.logins.single), 179);
    expect(opened, ["https://login.example.com/1"]);
  });

  testWidgets('a login without accounts offers the linking and another login', (tester) async {
    ExternalAccount account = await openHome(tester, textScale: 1.3);
    openBankConnection(home, account);
    await settle(tester);
    await tester.tap(key("eb-bank-RO-Northbank"));
    await settle(tester);
    await tester.tap(key("eb-consent-continue"));
    await settle(tester);

    await returnFromBank(tester);
    expect(find.byType(BankListPage), findsNothing);
    expect(find.textContaining("Northbank returned no accounts."), findsOneWidget);
    expect(find.textContaining("shares these accounts"), findsNothing);
    expect(key("eb-accounts-link"), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(key("eb-accounts-retry"));
    await settle(tester);
    expect(key("eb-consent-control-panel"), findsOneWidget);
    await tester.tap(key("eb-consent-continue"));
    await settle(tester);
    expect(bank.logins, hasLength(2));
    // The second login asks for no more than the bank allows, as the first one did.
    expect([for (Map<String, dynamic> login in bank.logins) daysAsked(login)], [89, 89]);

    bank.accounts = [
      {"uid": "uid-1", "identification_hash": "hash-1", "currency": "RON", "product": "Current"},
    ];
    await returnFromBank(tester);
    expect(key("eb-account-uid-1"), findsOneWidget);
    // The page of the first login is gone: closing this one leads back to where the user started.
    expect(find.byType(BankAccountsMappingPage, skipOffstage: false), findsOneWidget);
    Navigator.of(tester.element(find.byType(BankAccountsMappingPage))).pop();
    await settle(tester);
    expect(find.text("Home"), findsOneWidget);
  });

  testWidgets('a refusal for lack of linked accounts names the Control Panel', (tester) async {
    ExternalAccount account = await openHome(tester);
    openBankConnection(home, account);
    await settle(tester);
    await tester.tap(key("eb-bank-RO-Northbank"));
    await settle(tester);
    await tester.tap(key("eb-consent-continue"));
    await settle(tester);
    bank.sessionFailure = bank.json({
      "error": "NO_ACCOUNTS_ADDED",
      "message": "No allowed accounts added to the application",
    }, 422);
    await returnFromBank(tester);
    expect(
      find.text("Link your accounts in the Enable Banking Control Panel first."),
      findsOneWidget,
    );
    await dismissSnackbars(tester);
  });

  test('a login in progress keeps the longest access the bank allows', () {
    EbPendingConsent pending = EbPendingConsent(
      state: "s",
      aspsp: const EbAspsp(
        name: "Northbank",
        country: "RO",
        maximumConsentValidity: Duration(days: 90),
      ),
      validUntil: DateTime(2027, 3, 1),
      startedAt: DateTime(2026, 12, 12),
    );
    EbPendingConsent? read =
        EbPendingConsent.fromJson(jsonDecode(jsonEncode(pending.toJson())));
    expect(read?.aspsp.maximumConsentValidity, const Duration(days: 90));
    // A login saved without it still loads.
    Map<String, Object?> without = pending.toJson()..remove("maximumConsentSeconds");
    expect(EbPendingConsent.fromJson(without)?.aspsp.maximumConsentValidity, isNull);
  });
}
