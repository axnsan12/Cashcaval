import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/pages/external/slateIntroSheet.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/struct/initializeBiometrics.dart' show screenLockForTesting;
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceDayText;
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/settle_io.dart' show settleIo;
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// The form that Record Balance and Clean Slate share (docs/features/balance-checks.md, BC-04 to BC-06). The account is the
// card of statement_harness.dart: Cashcaval has −1,000.00 ten days ago and −1,272.10 since five days ago. Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  tearDown(() {
    privateMode.value = const PrivateMode();
    screenLockForTesting = null;
  });

  DateTime daysAgo(int days, [int hour = 0, int minute = 0]) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day - days, hour, minute);
  }

  // With `limit`, the app shows the available credit. Without one, it shows the balance.
  Future<void> seed(WidgetTester tester, {double? limit}) async {
    (db, account) = await openStatementDatabase(tester);
    appStateSettings[slateIntroSeenSetting] = true;
    await run(tester, () async {
      ExternalAccountsDao dao = db.externalAccountsDao;
      for (String pk in ["0", "food"]) {
        await db
            .into(db.categories)
            .insert(CategoriesCompanion.insert(categoryPk: Value(pk), name: pk, order: 0));
      }
      for ((String, double, int) t in [("Groceries", -1000.0, 10), ("Fuel", -272.10, 5)]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(t.$1),
              name: t.$1,
              amount: t.$2,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(daysAgo(t.$3, 12)),
              paid: const Value(true),
            ));
      }
      // A new account has no clean slate.
      await dao.deleteSlate(firstSlateKey(account.externalAccountPk));
      if (limit != null) {
        await dao.saveOffset(
            accountPk: account.externalAccountPk, effectiveFrom: DateTime(2020), amount: limit);
      } else {
        await dao.updateAccount(account.copyWith(shownBalanceMode: ExternalShownBalanceMode.balance));
      }
      account = (await dao.getAccount(account.externalAccountPk))!;
    });
  }

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inKey(String key, String text) =>
      find.descendant(of: byKey(key), matching: find.textContaining(text));

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(byKey(key));
    await tester.pump();
    await tester.tap(byKey(key));
    await settle(tester, rounds: 12);
  }

  Future<void> type(WidgetTester tester, String field, String text) async {
    await tester.enterText(find.descendant(of: byKey(field), matching: find.byType(EditableText)), text);
    await settle(tester, rounds: 8);
  }

  String textOf(WidgetTester tester, String field) => tester
      .widget<EditableText>(find.descendant(of: byKey(field), matching: find.byType(EditableText)))
      .controller
      .text;

  // Picks a time as the pickers do.
  Future<void> setTime(WidgetTester tester, Type sheet, DateTime time) async {
    (tester.state(find.byType(sheet)) as BalanceFormState).setTime(time);
    await settle(tester, rounds: 12);
  }

  Future<void> openRecord(WidgetTester tester, {double textScale = 1}) => pumpAndOpen(
      tester, (context) => openRecordBalanceSheet(context, account),
      textScale: textScale);
  Future<void> openSlate(WidgetTester tester, {double textScale = 1, DateTime? startOf, BalanceRowInput? from}) =>
      pumpAndOpen(
          tester, (context) => openCleanSlateSheet(context, account, startOf: startOf, from: from),
          textScale: textScale);

  Future<List<ExternalBalance>> balances(WidgetTester tester) =>
      run(tester, () => db.select(db.externalBalances).get());

  bool selected(WidgetTester tester, String chip) => tester.widget<ExternalSheetChip>(byKey(chip)).selected;

  for (double scale in [1.0, 1.3]) {
    testWidgets("payments that the bank books later are no difference, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 1400);
      await seed(tester);
      await run(
          tester,
          () => db.into(db.transactions).insert(TransactionsCompanion.insert(
                transactionPk: const Value("repaid"),
                name: "Card repayment",
                amount: 500,
                note: "",
                categoryFk: "food",
                walletFk: const Value("card"),
                dateCreated: Value(daysAgo(2, 12)),
                paid: const Value(true),
              )));
      await openRecord(tester, textScale: scale);
      await type(tester, "balance-reading-value", "-1272.10");
      expect(inKey("balance-reading-not-booked", "Not booked yet"), findsOneWidget);
      expect(inKey("balance-reading-not-booked", "−500.00"), findsOneWidget);
      expect(inKey("balance-reading-comparison", "Difference"), findsNothing);
      // A correction would take the payment out of the account.
      expect(byKey("balance-reading-correct"), findsNothing);
      // Another amount is off, and they explain nothing.
      await type(tester, "balance-reading-value", "-1272.20");
      expect(byKey("balance-reading-not-booked"), findsNothing);
      expect(byKey("balance-reading-correct"), findsOneWidget);
      await type(tester, "balance-reading-value", "-1272.10");
      await tapKey(tester, "balance-reading-save");

      await pumpAndOpen(
          tester, (context) => pushRoute(context, ExternalAccountPage(externalAccountPk: account.externalAccountPk)),
          textScale: scale);
      await settle(tester);
      expect(find.text("Balance matches"), findsOneWidget);
      expect(inKey("balance-card-expected", "−1,272.10"), findsOneWidget);
      expect(inKey("balance-card-not-booked", "+500.00"), findsOneWidget);
      expect(find.textContaining("Matches • 2 transactions • +500.00 not booked yet"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.textContaining("+500.00 not booked yet").last);
      await settle(tester);
      expect(find.textContaining(RegExp(r"Card repayment \+500\.00.*not booked yet")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (bool slate in [false, true]) {
    testWidgets("no day or time in the future can be picked, in ${slate ? "Clean Slate" : "Record Balance"}",
        (tester) async {
      DateTime now = DateTime.now();
      DateTime later = now.add(const Duration(minutes: 2));
      phoneScreen(tester, width: 360, height: 900);
      await seed(tester);
      await (slate ? openSlate(tester) : openRecord(tester));
      BalanceFormState form =
          tester.state(find.byType(slate ? CleanSlateSheet : RecordBalanceSheet)) as BalanceFormState;
      form.pickDay();
      await settle(tester);
      DatePickerDialog days = tester.widget(find.byType(DatePickerDialog));
      expect(DateUtils.dateOnly(days.lastDate), DateUtils.dateOnly(now));
      Navigator.of(tester.element(find.byType(DatePickerDialog))).pop();
      await settle(tester);

      // The last minutes of a day have nothing later.
      if (later.day == now.day) {
        DateTime before = form.time;
        form.pickTime();
        await settle(tester);
        Navigator.of(tester.element(find.byType(TimePickerDialog))).pop(TimeOfDay.fromDateTime(later));
        await settle(tester);
        expect(find.text("The time can't be in the future."), findsOneWidget);
        expect(form.time, before);
      }
      await dismissSnackbars(tester);
    });
  }

  for (double scale in [1.0, 1.3]) {
    testWidgets("both sheets have the same parts in the same order, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      await seed(tester, limit: 5000);
      Map<Type, List<double>> places = {};
      for ((Type, String, List<String>) sheet in [
        (
          RecordBalanceSheet,
          "balance-reading-value",
          ["balance-reading-day", "balance-reading-time", "balance-reading-shown-as", "balance-reading-comparison"]
        ),
        (CleanSlateSheet, "slate-amount", ["slate-date", "slate-time", "slate-shown-as", "slate-effects"]),
      ]) {
        await (sheet.$1 == RecordBalanceSheet ? openRecord : openSlate)(tester, textScale: scale);
        await type(tester, sheet.$2, "3270");
        expect(tester.takeException(), isNull);
        double title = tester.getTopLeft(find.byType(sheet.$1)).dy;
        // The Cashcaval account under the title, with its circle.
        expect(
            find.descendant(of: find.byType(BalanceFormAccount), matching: find.byType(AccountColorDot)),
            findsOneWidget);
        expect(find.text("Available credit in the app"), findsOneWidget);
        expect(find.text("Shown as: available credit"), findsOneWidget);
        places[sheet.$1] = [
          for (String key in [sheet.$2, ...sheet.$3]) tester.getTopLeft(byKey(key)).dy - title,
        ];
        Rect box = tester.getRect(byKey(sheet.$3.last));
        expect(tester.getTopLeft(find.byType(Button).first).dy, greaterThan(box.bottom + 8));
        // What the value stands for comes first in the box.
        expect(inKey(sheet.$3.last, "limit "), findsOneWidget);
        await tester.pumpWidget(Container());
        await settle(tester, rounds: 4);
      }
      List<double> order = places[RecordBalanceSheet]!;
      expect(order, [...order]..sort());
      for (int i = 0; i < order.length; i++) {
        expect(places[CleanSlateSheet]![i], moreOrLessEquals(order[i], epsilon: 0.5));
      }
    });
  }

  testWidgets("a balance of an earlier day starts at its end and is the bank's for that day", (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester, limit: 5000);
    await openRecord(tester);
    expect(find.text("Available credit in the app"), findsOneWidget);
    await setTime(tester, RecordBalanceSheet, slateEndOf(daysAgo(7)));
    // Nothing is typed yet, and what the app shows now says nothing about that day.
    expect(find.text("Balance"), findsOneWidget);
    expect(inKey("balance-reading-day", balanceDayText(daysAgo(7))), findsOneWidget);
    expect(inKey("balance-reading-time", "end of day"), findsOneWidget);
    await type(tester, "balance-reading-value", "-1000");
    expect(inKey("balance-reading-comparison", "Matches Cashcaval"), findsOneWidget);
    expect(byKey("balance-reading-correct"), findsNothing);
    await tapKey(tester, "balance-reading-save");
    ExternalBalance saved = (await balances(tester)).single;
    expect((saved.type, saved.amount, saved.referenceDate, saved.enteredByUser),
        (ExternalBalanceType.closingBooked, -1000.0, slateEndOf(daysAgo(7)), true));
  });

  testWidgets("a typed amount keeps its meaning when the day changes after it", (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester, limit: 5000);
    await openRecord(tester);
    await type(tester, "balance-reading-value", "4000");
    await setTime(tester, RecordBalanceSheet, slateEndOf(daysAgo(7)));
    expect(find.text("Available credit in the app"), findsOneWidget);
    expect(inKey("balance-reading-comparison", "Matches Cashcaval"), findsOneWidget);
    await tapKey(tester, "balance-reading-save");
    ExternalBalance saved = (await balances(tester)).single;
    expect((saved.type, saved.amount), (ExternalBalanceType.reading, 4000.0));
  });

  testWidgets("a balance of a time on an earlier day is a reading", (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester);
    await openRecord(tester);
    for ((DateTime, String) at in [(daysAgo(7, 9, 30), "9:30"), (daysAgo(7), "start of day")]) {
      await setTime(tester, RecordBalanceSheet, at.$1);
      expect(inKey("balance-reading-time", at.$2), findsOneWidget);
    }
    await type(tester, "balance-reading-value", "-1000");
    await tapKey(tester, "balance-reading-save");
    ExternalBalance saved = (await balances(tester)).single;
    expect((saved.type, saved.referenceDate), (ExternalBalanceType.reading, daysAgo(7)));
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets("Correct turns the sheet into Clean Slate with the same amount, day and time, at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      await seed(tester, limit: 5000);
      await openRecord(tester, textScale: scale);
      DateTime at = daysAgo(1, 21);
      await type(tester, "balance-reading-value", "3700");
      await setTime(tester, RecordBalanceSheet, at);
      expect(inKey("balance-reading-comparison", "27.90"), findsWidgets);
      Finder row = byKey("balance-reading-correct");
      expect(find.descendant(of: row, matching: find.textContaining("by −", findRichText: true)), findsOneWidget);
      expect(find.descendant(of: row, matching: find.byType(AccountColorDot)), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tapKey(tester, "balance-reading-correct");
      expect(find.text("Record Balance"), findsNothing);
      expect(find.text("Clean Slate"), findsOneWidget);
      expect(textOf(tester, "slate-amount"), "3700");
      expect(inKey("slate-date", balanceDayText(at)), findsOneWidget);
      expect(inKey("slate-time", "9:00"), findsOneWidget);
      expect(find.text("Shown as: available credit"), findsOneWidget);
      expect(inKey("slate-effect-then", "1,272.10"), findsOneWidget);
      expect(inKey("slate-effect-correction", "27.90"), findsOneWidget);
      expect(inKey("slate-effect-balance", "1,300.00"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tapKey(tester, "slate-save");

      ExternalBalance slate = (await balances(tester)).single;
      expect((slate.cleanSlate, slate.type, slate.amount, slate.referenceDate),
          (true, ExternalBalanceType.reading, 3700.0, at));
      Transaction? correction = await run(
          tester, () => db.tryGetTransactionFromPk(correctionKey(slate.externalBalancePk)));
      expect(correction!.amount, closeTo(-27.90, 1e-9));
    });
  }

  testWidgets("the introduction opens before the first clean slate, also from Record Balance", (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester);
    appStateSettings[slateIntroSeenSetting] = false;
    await openRecord(tester);
    await type(tester, "balance-reading-value", "-1300");
    await tapKey(tester, "balance-reading-correct");
    expect(find.byType(SlateIntroSheet), findsOneWidget);
    // Going back leaves the form as it was.
    await tester.binding.handlePopRoute();
    await settle(tester, rounds: 12);
    expect(textOf(tester, "balance-reading-value"), "-1300");
    await tapKey(tester, "balance-reading-correct");
    await tapKey(tester, "slate-intro-continue");
    expect(find.byType(SlateIntroSheet), findsNothing);
    expect(textOf(tester, "slate-amount"), "-1300");
    expect(await balances(tester), isEmpty);
  });

  testWidgets("a value that looks typed in the wrong form is asked about before it corrects anything",
      (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester, limit: 5000);
    await openRecord(tester);
    await type(tester, "balance-reading-value", "-1300");
    await tapKey(tester, "balance-reading-correct");
    expect(find.byType(ShownFormQuestion), findsOneWidget);
    await tapKey(tester, "balance-ask-no");
    expect(inKey("slate-effect-correction", "27.90"), findsOneWidget);
    expect(find.text("Shown as: the balance"), findsOneWidget);
  });

  testWidgets("the dashed chip leads to where the offset is set, and the form keeps what was typed",
      (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester);
    await openRecord(tester);
    await type(tester, "balance-reading-value", "3700");
    ExternalSheetChip chip = tester.widget(byKey("balance-reading-shown-as"));
    expect((chip.label, chip.dashed), ("Set Balance Offset", true));
    expect(find.text("Balance in the app"), findsOneWidget);
    await tapKey(tester, "balance-reading-shown-as");
    expect(find.byType(ShownBalancePage), findsOneWidget);
    // The queries of the open page need frames, and the writes wait for them.
    bool written = false;
    db.externalAccountsDao
        .saveOffset(accountPk: account.externalAccountPk, effectiveFrom: DateTime(2020), amount: 5000)
        .then((_) => db.externalAccountsDao
            .updateAccount(account.copyWith(shownBalanceMode: ExternalShownBalanceMode.availableCredit)))
        .then((_) => written = true);
    await settleIo(tester, until: () async => written);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(ShownBalancePage), findsNothing);
    expect(textOf(tester, "balance-reading-value"), "3700");
    expect(find.text("Available credit in the app"), findsOneWidget);
    expect(tester.widget<ExternalSheetChip>(byKey("balance-reading-shown-as")).dashed, isFalse);
    // 3,700.00 of 5,000.00 is −1,300.00.
    expect(inKey("balance-reading-comparison", "27.90"), findsWidgets);
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets("Clean Slate starts an earlier day with Cashcaval's balance, at text scale $scale", (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      await seed(tester);
      await openSlate(tester, textScale: scale);
      // For now, only the bank's own value makes sense.
      expect(byKey("slate-as-in-cashcaval"), findsNothing);
      expect(tester.widget<Button>(byKey("slate-save")).disabled, isTrue);
      await setTime(tester, CleanSlateSheet, slateEndOf(daysAgo(7)));
      expect(textOf(tester, "slate-amount"), "-1000.00");
      expect(selected(tester, "slate-as-in-cashcaval"), isTrue);
      expect(inKey("slate-effect-none", "No correction"), findsOneWidget);
      expect(inKey("slate-effect-none", "1,000.00"), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Another day has another balance.
      await setTime(tester, CleanSlateSheet, slateEndOf(daysAgo(2)));
      expect(textOf(tester, "slate-amount"), "-1272.10");
      expect(selected(tester, "slate-as-in-cashcaval"), isTrue);

      // Another amount turns the chip off, and a tap on it takes Cashcaval's balance again.
      await type(tester, "slate-amount", "-1250");
      expect(selected(tester, "slate-as-in-cashcaval"), isFalse);
      expect(inKey("slate-effect-correction", "22.10"), findsOneWidget);
      await tapKey(tester, "slate-as-in-cashcaval");
      expect(textOf(tester, "slate-amount"), "-1272.10");
      await tapKey(tester, "slate-save");
      ExternalBalance slate = (await balances(tester)).single;
      expect((slate.type, slate.cleanSlate, slate.referenceDate),
          (ExternalBalanceType.cashcaval, true, slateEndOf(daysAgo(2))));
    });
  }

  testWidgets("an amount typed for an earlier day stays when the day changes again", (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester);
    await openSlate(tester);
    await setTime(tester, CleanSlateSheet, slateEndOf(daysAgo(7)));
    await type(tester, "slate-amount", "-990");
    await setTime(tester, CleanSlateSheet, slateEndOf(daysAgo(6)));
    expect(textOf(tester, "slate-amount"), "-990");
    await tapKey(tester, "slate-save");
    ExternalBalance slate = (await balances(tester)).single;
    expect((slate.type, slate.amount), (ExternalBalanceType.closingBooked, -990.0));
  });

  testWidgets("a clean slate of an earlier day tells how the balance of today changes", (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester);
    await openSlate(tester);
    await setTime(tester, CleanSlateSheet, slateEndOf(daysAgo(7)));
    await type(tester, "slate-amount", "-990");
    expect(inKey("slate-effect-then", "1,000.00"), findsOneWidget);
    expect(inKey("slate-effect-balance", "990.00"), findsOneWidget);
    expect(inKey("slate-effect-account", "1,262.10"), findsOneWidget);
    expect(inKey("slate-effect-account", "1,272.10"), findsOneWidget);
  });

  testWidgets("a start without a balance has a chip of its own, and an amount turns it off", (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester);
    await openSlate(tester, startOf: daysAgo(7));
    expect(selected(tester, "slate-no-balance"), isTrue);
    expect(textOf(tester, "slate-amount"), "");
    expect(byKey("slate-time"), findsNothing);
    expect(tester.widget<Button>(byKey("slate-save")).disabled, isFalse);
    await type(tester, "slate-amount", "-990");
    expect(selected(tester, "slate-no-balance"), isFalse);
    expect(inKey("slate-time", "end of day"), findsOneWidget);
    await tapKey(tester, "slate-no-balance");
    await tapKey(tester, "slate-save");
    ExternalBalance slate = (await balances(tester)).single;
    expect((slate.type, slate.referenceDate), (ExternalBalanceType.other, daysAgo(7)));
  });

  testWidgets("a line's balance fills the form and can be changed", (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await seed(tester, limit: 5000);
    BalanceRowInput line = BalanceRowInput(
      key: "r1",
      type: ExternalBalanceType.reading,
      amount: 3700,
      referenceDate: daysAgo(1, 21),
      enteredByUser: true,
    );
    await openSlate(tester, from: line);
    expect(textOf(tester, "slate-amount"), "3700.00");
    expect(inKey("slate-time", "9:00"), findsOneWidget);
    await type(tester, "slate-amount", "3710");
    await tapKey(tester, "slate-save");
    ExternalBalance slate = (await balances(tester)).single;
    expect((slate.type, slate.amount, slate.referenceDate),
        (ExternalBalanceType.reading, 3710.0, daysAgo(1, 21)));
  });

  group("in private mode", () {
    testWidgets("a form that opens filled in asks for the screen lock", (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      await seed(tester);
      int asked = 0;
      screenLockForTesting = () async {
        asked++;
        return false;
      };
      privateMode.value = const PrivateMode(hides: HiddenAmounts.all);
      await openSlate(
        tester,
        from: BalanceRowInput(
          key: "r1",
          type: ExternalBalanceType.reading,
          amount: -1300,
          referenceDate: daysAgo(1, 21),
        ),
      );
      expect(asked, 1);
      expect(find.byType(CleanSlateSheet), findsNothing);
    });

    for (bool confirms in [false, true]) {
      testWidgets("Cashcaval's balance of an earlier day ${confirms ? "shows after" : "stays hidden without"} the lock",
          (tester) async {
        phoneScreen(tester, width: 360, height: 900);
        await seed(tester);
        screenLockForTesting = () async => confirms;
        privateMode.value = const PrivateMode(hides: HiddenAmounts.all);
        await openSlate(tester);
        await setTime(tester, CleanSlateSheet, slateEndOf(daysAgo(7)));
        expect(textOf(tester, "slate-amount"), confirms ? "-1000.00" : "");
        // It is chosen either way, and can be saved.
        expect(selected(tester, "slate-as-in-cashcaval"), isTrue);
        expect(find.textContaining("1,000.00"), confirms ? findsWidgets : findsNothing);
        await tapKey(tester, "slate-save");
        ExternalBalance slate = (await balances(tester)).single;
        expect(slate.type, ExternalBalanceType.cashcaval);
      });
    }
  });

  testWidgets("the sheet holds on a phone with the keyboard's room taken", (tester) async {
    phoneScreen(tester, width: 360, height: 480);
    await seed(tester, limit: 5000);
    await openRecord(tester, textScale: 1.3);
    await type(tester, "balance-reading-value", "3700");
    expect(tester.takeException(), isNull);
    expect(find.byType(TextInput), findsOneWidget);
  });
}
