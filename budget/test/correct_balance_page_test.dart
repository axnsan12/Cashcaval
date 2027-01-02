import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/correctBalancePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/widget_harness.dart';

// The sign of the total on Correct Balance: what the number pad and its switch show is what the page saves. Data is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card", "canShowBackupReminderPopup": false}));

  // Opens the page for an account with the balance `balance`. Its number pad opens with it.
  Future<FinanceDatabase> openPage(WidgetTester tester, {double balance = 0}) async {
    phoneScreen(tester, width: 360, height: 1600);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (String c in ["0", "games"]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(categoryPk: Value(c), name: c, order: 1));
      }
      if (balance != 0) await addRow(db, "before", balance, repeats: false);
    });
    await pumpAndOpen(tester, (context) => pushRoute(context, CorrectBalancePage(wallet: testWallets.first)));
    await settle(tester);
    expect(find.byType(SelectAmount), findsOneWidget);
    return db;
  }

  Finder amount() => find.descendant(
      of: find.byType(SelectAmount), matching: find.byWidgetPredicate((w) => w is TextFont && w.fontSize == 35));
  String shown(WidgetTester tester) => tester.widget<TextFont>(amount().first).text;

  bool negative(WidgetTester tester) => tester.widget<PlatformSwitch>(find.byType(PlatformSwitch)).value;

  Future<void> tapSwitch(WidgetTester tester) async {
    await tester.tap(find.text("Negative Amount"));
    await settle(tester);
  }

  Future<void> paste(WidgetTester tester, String text) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async => call.method == "Clipboard.getData" ? {"text": text} : null);
    addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.longPress(amount().first);
    await settle(tester);
    await tester.tap(find.text("Paste"));
    await settle(tester);
    await dismissSnackbars(tester);
  }

  Future<void> press(WidgetTester tester, String keys) async {
    for (String key in keys.split("")) {
      await tester.tap(find.descendant(of: find.byType(CalculatorButton), matching: find.text(key)));
      await tester.pump();
    }
    await settle(tester);
  }

  // Goes back to the page and saves. Returns the corrections that it added.
  Future<List<double>> save(WidgetTester tester, FinanceDatabase db) async {
    await tester.tap(find.byKey(const Key("addSuccess")).last);
    await settle(tester);
    expect(find.byType(SelectAmount), findsNothing);
    await tester.tap(
        find.descendant(of: find.byType(BottomButtonBar), matching: find.text("Update Total Balance")));
    await settle(tester, rounds: 12);
    await dismissSnackbars(tester);
    expect(tester.takeException(), isNull);
    return dbRun(tester, () async => [
          for (Transaction t in await db.select(db.transactions).get())
            if (t.transactionPk != "before") t.amount
        ]);
  }

  testWidgets("a pasted negative total turns the switch on and is saved as negative", (tester) async {
    FinanceDatabase db = await openPage(tester);
    expect(negative(tester), isFalse);
    await paste(tester, "-120.50");
    expect(negative(tester), isTrue);
    expect(shown(tester), isNot(contains("-")));
    expect(shown(tester), contains("120.50"));
    expect(await save(tester, db), [-120.5]);
  });

  testWidgets("the switch turns a pasted negative total", (tester) async {
    FinanceDatabase db = await openPage(tester);
    await paste(tester, "-120.50");
    await tapSwitch(tester);
    expect(negative(tester), isFalse);
    expect(await save(tester, db), [120.5]);
  });

  testWidgets("a minus typed first turns the switch on, and the next keys go on with the number", (tester) async {
    FinanceDatabase db = await openPage(tester);
    await press(tester, "-12.5");
    expect(negative(tester), isTrue);
    expect(shown(tester), contains("12.5"));
    expect(await save(tester, db), [-12.5]);
  });

  testWidgets("a calculation below zero is saved as the pad shows it", (tester) async {
    FinanceDatabase db = await openPage(tester);
    await press(tester, "50-80");
    expect(shown(tester), contains("-"));
    expect(shown(tester), contains("30"));
    expect(await save(tester, db), [-30]);
  });

  testWidgets("an account below zero starts with the switch on, which a positive number keeps", (tester) async {
    FinanceDatabase db = await openPage(tester, balance: -100);
    expect(negative(tester), isTrue);
    await press(tester, "40");
    expect(negative(tester), isTrue);
    expect(await save(tester, db), [60]);
  });

  testWidgets("the pad opens again with the sign of the total", (tester) async {
    FinanceDatabase db = await openPage(tester);
    await paste(tester, "-120.50");
    await tester.tap(find.byKey(const Key("addSuccess")).last);
    await settle(tester);
    await tester.tap(find.textContaining("120.50").last);
    await settle(tester);
    expect(negative(tester), isTrue);
    expect(shown(tester), isNot(contains("-")));
    expect(await save(tester, db), [-120.5]);
  });
}
