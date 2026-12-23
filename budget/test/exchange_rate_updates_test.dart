import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/exchangeRatesPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/exchangeRateUpdates.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The automatic updates of the exchange rates, and what the Exchange Rates page shows of them. A fake
// API answers, and the fake clock of testWidgets runs the timers. Rates and transactions are invented.

class FakeRatesApi {
  bool offline = false;
  int? status;
  Map<String, dynamic> latest = {"eur": 0.9, "ron": 4.59, "gbp": 0.75, "usd": 1};
  // The days asked for, "latest" included, once per day.
  final List<String> asked = [];

  late final MockClient client = MockClient((request) async {
    String day = RegExp(r"latest|\d{4}-\d{2}-\d{2}").firstMatch(request.url.toString())!.group(0)!;
    if (request.url.host == "cdn.jsdelivr.net") asked.add(day);
    if (offline) throw http.ClientException("offline");
    if (status != null) return http.Response("busy", status!);
    return http.Response(
        json.encode({
          "date": day,
          "usd": day == "latest" ? latest : {"eur": 0.92, "ron": 4.554, "gbp": 0.8},
        }),
        200);
  });

  int get latestRequests => asked.where((day) => day == "latest").length;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late FinanceDatabase db;
  late FakeRatesApi api;
  late DateTime now;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    api = FakeRatesApi();
    now = DateTime(2026, 12, 14, 9);
  });

  Future<void> addWallet(String pk, String currency) =>
      db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value(pk),
          name: currency.toUpperCase(),
          order: int.parse(pk),
          currency: Value(currency)));

  Future<void> addTransaction(String pk, String walletPk, DateTime date) =>
      db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: "Row " + pk,
          amount: -10,
          note: "",
          categoryFk: "0",
          walletFk: Value(walletPk),
          dateCreated: Value(date)));

  Future<Map<String, double>> rowsOf(String day) async => {
        for (DatedExchangeRate rate in await (db.select(db.exchangeRates)
              ..where((r) => r.day.equals(day)))
            .get())
          rate.currency: rate.unitsPerUsd,
      };

  // Starts the updates, runs `body` and ends with no timer left.
  Future<void> withUpdates(
      WidgetTester tester, Future<void> Function(ExchangeRateUpdates updates) body) async {
    ExchangeRateUpdates updates = ExchangeRateUpdates(db, client: api.client, now: () => now);
    updates.start();
    await tester.pump();
    await tester.pump();
    await body(updates);
    updates.stop();
    await tester.pump(const Duration(seconds: 1));
    await db.close();
  }

  // Lets the wall clock of the updates and the timers move together.
  Future<void> pass(WidgetTester tester, Duration duration) async {
    now = now.add(duration);
    await tester.pump(duration);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('the first start fetches rates without an account, and a new account gets its row',
      (tester) async {
    await loadTestSettings({"selectedWalletPk": "0"});
    await withUpdates(tester, (updates) async {
      expect(appStateSettings["cachedCurrencyExchange"], api.latest);
      expect(latestRatesRetrieved(appStateSettings), now);
      expect(json.decode(global.sharedPreferences.getString("userSettings")!)["cachedCurrencyExchange"],
          api.latest);
      expect(await rowsOf("2026-12-14"), isEmpty);
      await addWallet("0", "ron");
      await addWallet("1", "eur");
      await pass(tester, rateChangeDebounce);
      expect(await rowsOf("2026-12-14"), {"ron": 4.59, "eur": 0.9});
      expect(api.latestRequests, 1);
    });
  });

  testWidgets('a restored backup\'s old rates are replaced, and its days downloaded', (tester) async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": {"eur": 0.95, "ron": 4.4},
      ratesRetrievedSetting: DateTime(2026, 6, 1).toString(),
      "customCurrencyAmounts": {"eur": 0.85},
    });
    await addWallet("0", "ron");
    await addWallet("1", "eur");
    await setCustomRate(db, "eur", 0.85);
    for (int day = 1; day <= 70; day++) {
      await addTransaction("t$day", "1", DateTime(2026, 9, day, 12));
    }
    int refreshes = 0;
    var watched = db
        .tableUpdates(TableUpdateQuery.onTable(db.exchangeRates))
        .listen((_) => refreshes++);
    await withUpdates(tester, (updates) async {
      // Each refresh runs every total on screen again.
      expect(refreshes, 1);
      watched.cancel();
      expect(appStateSettings["cachedCurrencyExchange"]["eur"], 0.9);
      expect(await rowsOf("2026-12-14"), {"ron": 4.59, "eur": 0.9});
      expect(await rowsOf("2026-09-01"), {"ron": 4.554, "eur": 0.92});
      expect(await rowsOf(dayOf(DateTime(2026, 9, 70))), {"ron": 4.554, "eur": 0.92});
      expect(updates.lastCheckFailed, isFalse);
      expect(updates.progress.value, isNull);
      expect(appStateSettings["customCurrencyAmounts"], {"eur": 0.85});
      expect((await db.select(db.customRates).get()).single.unitsPerUsd, 0.85);
    });
  });

  testWidgets('an offline start keeps the rates and retries later by itself', (tester) async {
    Map<String, dynamic> before = {"eur": 0.95, "ron": 4.4};
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": before,
      ratesRetrievedSetting: DateTime(2026, 12, 13, 9).toString(),
    });
    await addWallet("0", "ron");
    await addWallet("1", "eur");
    api.offline = true;
    await withUpdates(tester, (updates) async {
      expect(updates.lastCheckFailed, isTrue);
      expect(appStateSettings["cachedCurrencyExchange"], before);
      expect(await rowsOf("2026-12-14"), isEmpty);
      expect(api.latestRequests, 1);
      await pass(tester, const Duration(minutes: 1));
      expect(api.latestRequests, 2);
      await pass(tester, const Duration(minutes: 4));
      expect(api.latestRequests, 2);
      api.offline = false;
      await pass(tester, const Duration(minutes: 1));
      expect(api.latestRequests, 3);
      expect(updates.lastCheckFailed, isFalse);
      expect(appStateSettings["cachedCurrencyExchange"], api.latest);
    });
  });

  testWidgets('changes to the data while offline do not stretch the wait', (tester) async {
    await loadTestSettings({"selectedWalletPk": "0"});
    await addWallet("0", "ron");
    api.offline = true;
    await withUpdates(tester, (updates) async {
      await pass(tester, const Duration(seconds: 10));
      await addWallet("1", "eur");
      await pass(tester, rateChangeDebounce);
      expect(api.latestRequests, 2);
      api.offline = false;
      await pass(tester, const Duration(minutes: 1));
      expect(api.latestRequests, 3);
      expect(await rowsOf("2026-12-14"), {"ron": 4.59, "eur": 0.9});
    });
  });

  testWidgets('an answer that is not rates never replaces good rates', (tester) async {
    Map<String, dynamic> before = {"eur": 0.95, "ron": 4.4};
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": before,
      ratesRetrievedSetting: DateTime(2026, 12, 13, 9).toString(),
    });
    api.latest = {};
    await withUpdates(tester, (updates) async {
      expect(appStateSettings["cachedCurrencyExchange"], before);
      expect(updates.lastCheckFailed, isTrue);
      api.status = 503;
      await updates.check();
      expect(appStateSettings["cachedCurrencyExchange"], before);
    });
  });

  testWidgets('a currency in use that the API drops keeps its last rate', (tester) async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": {"eur": 0.95, "ron": 4.4, "hrk": 7, "abc": 5},
      ratesRetrievedSetting: DateTime(2026, 12, 13, 9).toString(),
    });
    await addWallet("0", "ron");
    await addWallet("1", "hrk");
    await withUpdates(tester, (updates) async {
      expect(appStateSettings["cachedCurrencyExchange"], {...api.latest, "hrk": 7});
      expect(await rowsOf("2026-12-14"), {"ron": 4.59, "hrk": 7});
    });
  });

  testWidgets('an app left open and a resumed app fetch rates once they are old', (tester) async {
    await loadTestSettings({"selectedWalletPk": "0"});
    await withUpdates(tester, (updates) async {
      expect(api.latestRequests, 1);
      updates.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(api.latestRequests, 1);
      await pass(tester, const Duration(hours: 5));
      expect(api.latestRequests, 1);
      await pass(tester, const Duration(hours: 1));
      expect(api.latestRequests, 2);
      // Midnight comes 9 hours later, so the app fetches at 21:00 and at 00:00.
      await pass(tester, const Duration(hours: 6));
      expect(api.latestRequests, 3);
      await pass(tester, const Duration(hours: 3));
      expect(api.latestRequests, 4);
      now = now.add(const Duration(days: 2));
      updates.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(api.latestRequests, 5);
    });
  });

  testWidgets('new rates of today rebuild what converts with the accounts, and nothing else',
      (tester) async {
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": {"eur": 0.95, "ron": 4.4},
      ratesRetrievedSetting: DateTime(2026, 12, 13, 9).toString(),
    });
    await addWallet("0", "ron");
    await addWallet("1", "eur");
    int others = 0;
    await tester.pumpWidget(WatchAllWallets(
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Column(children: [
          Builder(builder: (context) => Text(
              amountRatioToPrimaryCurrency(Provider.of<AllWallets>(context), "eur")
                  .toStringAsFixed(3))),
          Builder(builder: (context) => Text("other ${++others}")),
        ]),
      ),
    ));
    await tester.pump();
    await tester.pump();
    // 1 EUR in RON: 4.4 / 0.95, then 4.59 / 0.9.
    expect(find.text("4.632"), findsOneWidget);
    await withUpdates(tester, (updates) async {
      await tester.pump();
      await tester.pump();
      expect(find.text("5.100"), findsOneWidget);
      expect(others, 1);
      await tester.pumpWidget(Container());
    });
  });

  testWidgets('imported transactions get the rates of their days', (tester) async {
    await loadTestSettings({"selectedWalletPk": "0"});
    await addWallet("0", "ron");
    await withUpdates(tester, (updates) async {
      expect(api.asked, ["latest"]);
      await addWallet("1", "eur");
      await addTransaction("t1", "1", DateTime(2026, 12, 3, 12));
      await addTransaction("t2", "1", DateTime(2026, 12, 5, 12));
      await tester.pump(const Duration(seconds: 1));
      expect(api.asked, ["latest"]);
      await pass(tester, rateChangeDebounce);
      expect(api.asked, ["latest", "2026-12-05", "2026-12-03"]);
      expect(await rowsOf("2026-12-03"), {"ron": 4.554, "eur": 0.92});
      // The next change has nothing to download.
      await addTransaction("t3", "1", DateTime(2026, 12, 5, 13));
      await pass(tester, rateChangeDebounce);
      expect(api.asked, hasLength(3));
    });
  });

  testWidgets('with rates by date off, only today\'s rates arrive', (tester) async {
    await loadTestSettings({"selectedWalletPk": "0", "exchangeRatesByDate": false});
    await addWallet("0", "ron");
    await addWallet("1", "eur");
    await addTransaction("t1", "1", DateTime(2026, 12, 3, 12));
    await withUpdates(tester, (updates) async {
      expect(api.asked, ["latest"]);
    });
  });

  testWidgets('a cancelled download stays off until the user starts it', (tester) async {
    await loadTestSettings({"selectedWalletPk": "0"});
    await addWallet("0", "ron");
    await addWallet("1", "eur");
    await addTransaction("t1", "1", DateTime(2026, 12, 3, 12));
    ExchangeRateUpdates updates = ExchangeRateUpdates(db, client: api.client, now: () => now);
    updates.cancelHistory();
    await updates.check();
    expect(api.asked, ["latest"]);
    expect(updates.lastCheckFailed, isFalse);
    await updates.downloadHistory();
    expect(api.asked, ["latest", "2026-12-03"]);
    updates.stop();
    await db.close();
  });

  group('the Exchange Rates page', () {
    AllWallets wallets() {
      TransactionWallet wallet(String pk, String currency) => TransactionWallet(
            walletPk: pk,
            name: currency.toUpperCase(),
            dateCreated: DateTime(2025),
            order: int.parse(pk),
            currency: currency,
            decimals: 2,
            archived: false,
          );
      List<TransactionWallet> list = [wallet("0", "ron"), wallet("1", "eur")];
      return AllWallets(list: list, indexedByPk: {for (var w in list) w.walletPk: w});
    }

    Future<ExchangeRateUpdates> openPage(WidgetTester tester, {double textScale = 1}) async {
      tester.view.physicalSize = const Size(360, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await loadTestSettings({
        "selectedWalletPk": "0",
        "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.59, "gbp": 0.75},
        ratesRetrievedSetting: now.toString(),
      });
      await addWallet("0", "ron");
      await addWallet("1", "eur");
      await addTransaction("t1", "1", DateTime(2026, 12, 3, 12));
      await addTransaction("t2", "1", DateTime(2026, 12, 5, 12));
      ExchangeRateUpdates updates = ExchangeRateUpdates(db, client: api.client, now: () => now);
      exchangeRateUpdates = updates;
      await tester.runAsync(() => EasyLocalization.ensureInitialized());
      await tester.pumpWidget(EasyLocalization(
        supportedLocales: const [Locale("en")],
        startLocale: const Locale("en"),
        fallbackLocale: const Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const EnglishTranslations(),
        child: Provider<AllWallets>.value(
          value: wallets(),
          child: Builder(
            builder: (context) => MaterialApp(
              theme: getLightTheme(),
              localizationsDelegates: context.localizationDelegates,
              supportedLocales: context.supportedLocales,
              locale: context.locale,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
              home: const ExchangeRatesPage(),
            ),
          ),
        ),
      ));
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      return updates;
    }

    Future<void> close(WidgetTester tester, ExchangeRateUpdates updates) async {
      updates.stop();
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      await db.close();
    }

    for (double textScale in [1.0, 1.5, 2.0]) {
      testWidgets('shows a running download, then what is left, at text scale $textScale',
          (tester) async {
        await tester.runAsync(loadAppFonts);
        ExchangeRateUpdates updates = await openPage(tester, textScale: textScale);
        updates.progress.value = (40, 112);
        await tester.pump();
        expect(find.text("Downloading rates · 40 of 112 days"), findsOneWidget);
        expect(find.text("Cancel"), findsOneWidget);
        RenderParagraph source = tester.renderObject(find.descendant(
            of: find.textContaining("Cashcaval downloads them"),
            matching: find.byType(RichText)));
        expect(source.didExceedMaxLines, isFalse);
        expect(find.textContaining("Download 2 Days"), findsNothing);
        await tester.tap(find.text("Cancel"));
        updates.progress.value = null;
        await tester.pump();
        expect(updates.historyCancelled, isTrue);
        expect(find.textContaining("Download 2 Days"), findsOneWidget);
        expect(find.textContaining("will try again"), findsNothing);
        expect(tester.takeException(), isNull);
        await close(tester, updates);
      });
    }

    testWidgets('a failed download says so, and the button downloads the days', (tester) async {
      ExchangeRateUpdates updates = await openPage(tester);
      api.offline = true;
      await tester.tap(find.textContaining("Download 2 Days"));
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining("will try again"), findsOneWidget);
      api.offline = false;
      await tester.tap(find.textContaining("Download 2 Days"));
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining("will try again"), findsNothing);
      expect(find.textContaining("Rates for 2 of 2 days"), findsOneWidget);
      expect(find.textContaining("Download 2 Days"), findsNothing);
      await close(tester, updates);
    });

    testWidgets('follows new rates while it is open', (tester) async {
      ExchangeRateUpdates updates = await openPage(tester);
      // 1 RON in GBP: 0.75 / 4.59, then 0.9 / 4.5.
      expect(find.textContaining("0.1633986", findRichText: true), findsOneWidget);
      api.latest = {"eur": 0.9, "ron": 4.5, "gbp": 0.9};
      now = now.add(const Duration(days: 1));
      await updates.check();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining("0.1633986", findRichText: true), findsNothing);
      await close(tester, updates);
    });
  });

  testWidgets('stopped updates write nothing more', (tester) async {
    Map<String, dynamic> before = {"eur": 0.95, "ron": 4.4};
    await loadTestSettings({
      "selectedWalletPk": "0",
      "cachedCurrencyExchange": before,
      ratesRetrievedSetting: DateTime(2026, 12, 13, 9).toString(),
    });
    await addWallet("0", "ron");
    ExchangeRateUpdates updates = ExchangeRateUpdates(db, client: api.client, now: () => now);
    updates.start();
    updates.stop();
    await tester.pump();
    await tester.pump(const Duration(hours: 7));
    expect(appStateSettings["cachedCurrencyExchange"], before);
    expect(await db.select(db.exchangeRates).get(), isEmpty);
    await updates.check();
    expect(api.latestRequests, 1);
    await db.close();
  });
}
