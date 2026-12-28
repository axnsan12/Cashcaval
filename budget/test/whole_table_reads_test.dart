import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/main.dart' show App, pageNavigationFrameworkKey;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/backgroundReads.dart' show backgroundRead;
import 'package:budget/struct/languageMap.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Every row that a query returns becomes an object on the UI thread, unless `runReads` asked for it. So nothing else in
// the app reads all transactions again after a change. This opens the whole app, because parts of it listen without showing anything.

/// The rows that the queries returned, by their text.
class _Rows extends QueryInterceptor {
  final Map<String, int> most = {};

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    List<Map<String, Object?>> rows = await executor.runSelect(statement, args);
    // On a phone, these rows stay in another isolate.
    if (Zone.current[backgroundRead] == true) return rows;
    if (rows.length > (most[statement] ?? 0)) most[statement] = rows.length;
    return rows;
  }
}

const int _transactions = 400;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
    await loadCurrencyJSON();
    await loadLanguageNamesJSON();
  });

  testWidgets("a change reads no whole table of transactions again", (tester) async {
    entireAppLoaded = false;
    await loadTestSettings({
      "hasOnboarded": true,
      "locale": "System",
      "selectedWalletPk": "card",
      "notificationsUpcomingTransactions": false,
    });
    for (String channel in [
      "plugins.flutter.io/quick_actions",
      "com.llfbandit.app_links/messages",
      "com.llfbandit.app_links/events",
    ]) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(channel), (_) async => null);
      addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(channel), null));
    }
    phoneScreen(tester, height: 900);
    _Rows rows = _Rows();
    FinanceDatabase db = await openTestDatabase(tester, interceptor: rows);
    await dbRun(tester, () async {
      DateTime now = DateTime.now();
      await db.batch((b) => b.insertAll(db.transactions, [
            for (int i = 0; i < _transactions; i++)
              TransactionsCompanion.insert(
                transactionPk: Value("t$i"),
                name: "Shop $i",
                amount: -10.0 - i,
                note: "",
                categoryFk: "food",
                walletFk: const Value("card"),
                paid: const Value(true),
                dateCreated: Value(now.subtract(Duration(days: i))),
              ),
          ]));
    });
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en")],
      startLocale: const Locale("en"),
      fallbackLocale: const Locale("en"),
      saveLocale: false,
      path: "unused",
      assetLoader: const EnglishTranslations(),
      child: const App(),
    ));
    await settle(tester);
    // Lets the timeout of the loading bar pass, which the app shows for its work at the start.
    await tester.pump(const Duration(seconds: 6));
    await settle(tester, rounds: 12);
    expect(entireAppLoaded, true);

    // Home, Transactions, and the tabs that stay built below them.
    for (int tab in [0, 1]) {
      pageNavigationFrameworkKey.currentState!.changePage(tab);
      await settle(tester, rounds: 12);
      rows.most.clear();
      await dbRun(tester, () => (db.update(db.transactions)..where((t) => t.transactionPk.equals("t2")))
          .write(TransactionsCompanion(amount: Value(-500.0 - tab))));
      await settle(tester, rounds: 12);
      expect(rows.most, isNotEmpty);
      expect({for (var q in rows.most.entries) if (q.value >= _transactions) q.key: q.value}, isEmpty,
          reason: "on tab $tab");
    }
  });
}
