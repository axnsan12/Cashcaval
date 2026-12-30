import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/main.dart' show cashcavalBackgroundMain;
import 'package:budget/pages/activityPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/backgroundJobs.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/logging.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/itemized_page.dart';
import 'helpers/widget_harness.dart';

// What reaches the log of the system, which a bug report of the phone includes. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  // Runs `body` and returns the lines that left it for the system's log.
  Future<List<String>> systemLogOf(FutureOr<void> Function() body) async {
    List<String> lines = [];
    await runZoned(
      () async => await body(),
      zoneSpecification: ZoneSpecification(print: (self, parent, zone, line) => lines.add(line)),
    );
    return lines;
  }

  group('a released app', () {
    setUp(() {
      logService = LogService();
      addTearDown(() => logService = LogService());
    });

    // Prints a line and throws an error that nothing catches, as code of the app may do.
    Future<void> printAndThrow() async {
      Completer<void> done = Completer();
      captureLogs(() {
        print("Paid 12.50 to Eastside Market");
        Timer.run(() {
          Timer.run(done.complete);
          throw StateError("Eastside Market");
        });
      });
      await done.future;
    }

    for (bool debugLogging in [false, true]) {
      test('writes nothing to the log of the system, Debug Logging ${debugLogging ? "on" : "off"}', () async {
        appStateSettings["logging"] = debugLogging;
        logService.printsToSystemLog = false;
        expect(await systemLogOf(printAndThrow), isEmpty);
        // The page of Debug Logging still has them.
        String kept = logService.exportLogs();
        expect(kept, contains("Error: Bad state: Eastside Market"));
        expect(kept.contains("Paid 12.50"), debugLogging);
      });
    }

    test('writes nothing from a background job either', () async {
      logService.printsToSystemLog = false;
      Completer<Object?> done = Completer();
      TestDefaultBinaryMessenger messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(backgroundChannel, (call) async {
        if (call.method == "task") throw PlatformException(code: "error", message: "Paid 12.50 to Eastside Market");
        if (call.method == "done") done.complete(call.arguments);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(backgroundChannel, null));
      List<String> lines = await systemLogOf(() async {
        cashcavalBackgroundMain();
        await done.future;
      });
      expect(await done.future, {"ok": false});
      expect(lines, isEmpty);
    });

    test('a build for development keeps the lines', () async {
      appStateSettings["logging"] = false;
      expect(await systemLogOf(printAndThrow), [
        "Paid 12.50 to Eastside Market",
        startsWith("Error: Bad state: Eastside Market"),
      ]);
    });
  });

  // The lines stay free of data in a build for development too, and on the page of Debug Logging.
  testWidgets('saving and deleting a transaction prints nothing of it', (tester) async {
    phoneScreen(tester, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(
      tester,
      () => db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("lunch"),
            name: "Harbour Grill",
            amount: -25.75,
            note: "with Maria",
            categoryFk: "food",
            walletFk: Value("card"),
            dateCreated: Value(DateTime(2026, 3, 1, 12)),
          )),
    );
    Transaction lunch = await dbRun(tester, () => db.getTransactionFromPk("lunch"));
    List<String> lines = await systemLogOf(() async {
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          AddTransactionPage(transaction: lunch, routesToPopAfterDelete: RoutesToPopAfterDelete.One),
        ),
      );
      await tester.tap(saveButton);
      await settle(tester);
      expect(find.byType(AddTransactionPage), findsNothing);
      await dbRun(tester, () async => db.deleteTransaction("lunch"));
      await settle(tester);
    });
    expect([for (var deleted in recentlyDeletedTransactions) deleted.key], contains("lunch"));
    expect(lines, isNotEmpty);
    for (String data in ["Harbour", "Maria", "25.75"]) {
      expect(lines.where((line) => line.contains(data)), isEmpty);
    }
    await dismissSnackbars(tester);
  });
}
