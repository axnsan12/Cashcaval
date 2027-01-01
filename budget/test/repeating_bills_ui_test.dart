import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/exchangeRateHistory.dart' show loadDatedRates;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/bottomButtonBar.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide Table;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/day_text.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/scheduled_rows.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The pages of a repeating bill and of a side of a transfer: the schedule, paying with other amounts, the cards of
// fees and of the other side, and the questions on a change and a deletion. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "notificationsUpcomingTransactions": false,
        "markAsPaidOnOriginalDay": true,
        "canShowTransactionActionButtonTip": false,
        "canShowBackupReminderPopup": false,
      }));

  // Opens a page on a screen that is 360 dp wide, over a database that `seed` filled.
  Future<FinanceDatabase> openPage(
    WidgetTester tester,
    Future<void> Function(FinanceDatabase db) seed,
    Future<void> Function(BuildContext context, FinanceDatabase db) open, {
    double scale = 1,
  }) async {
    phoneScreen(tester, width: 360, height: 3200);
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (String c in ["0", "phone", "tv", "fees", "games"]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c), name: c == "0" ? "Transfer" : c == "fees" ? "Bank fees" : c, order: 1));
      }
      await seed(db);
    });
    await pumpAndOpen(tester, (context) => open(context, db), textScale: scale);
    await settle(tester);
    return db;
  }

  Future<void> openRow(BuildContext context, FinanceDatabase db, String pk) async => pushRoute(
      context,
      AddTransactionPage(
        transaction: await db.getTransactionFromPk(pk),
        routesToPopAfterDelete: RoutesToPopAfterDelete.One,
      ));

  Finder mainButton(String label) =>
      find.descendant(of: find.byType(BottomButtonBar), matching: find.text(label));

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.pump();
    await tester.tap(find.text(text).last);
    await settle(tester);
  }

  Future<void> enter(WidgetTester tester, Finder field, String amount, {int clear = 6}) async {
    await tester.tap(field);
    await settle(tester);
    for (int i = 0; i < clear; i++) {
      await tester.tap(find.byIcon(Icons.backspace_rounded).last, warnIfMissed: false);
      await tester.pump();
    }
    for (String key in amount.split("")) {
      await tester.tap(find.text(key).last);
      await tester.pump();
    }
    await tester.tap(find.byKey(const Key("addSuccess")).last);
    await settle(tester);
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('a due bill shows its schedule and is paid with another amount, at text scale $scale',
        (tester) async {
      appStateSettings["confirmUpcomingAmount"] = 2;
      late String bill;
      FinanceDatabase db = await openPage(
        tester,
        scale: scale,
        (db) async {
          bill = await addBill(db);
          await addRow(db, "fee", -1.2, category: "fees", to: wholeCompositeKey(bill));
        },
        (context, db) => openCompositeEditor(context, bill),
      );
      expect(find.widgetWithText(ChoiceChip, "Subscription"), findsOneWidget);
      expect(find.text("Repeat every"), findsOneWidget);
      expect(find.text("on day 28"), findsOneWidget);
      expect(find.text("Fees and Refunds"), findsOneWidget);
      expect(find.text("Include Amount").hitTestable(), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey("transaction-action")));
      await settle(tester);
      expect(find.text("Pay?"), findsWidgets);
      await tester.tap(find.text("Pay").last);
      await settle(tester);
      expect(find.byType(AddTransactionPage), findsNothing);
      List<Transaction> items = await dbRun(tester, () => itemsOf(db, bill));
      await enter(tester, find.byKey(ValueKey("paid-item-" + items.last.transactionPk)), "21.2");
      expect(find.textContaining("Scheduled"), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey("paid-confirm")));
      await settle(tester);
      await dbRun(tester, () async {
        expect([for (var i in await billOf(db, bill)) i.$2], [-45, -21.2]);
        expect((await itemsOf(db, bill)).every((t) => t.paid), isTrue);
        expect((await db.getTransactionFromPk("fee")).paid, isTrue);
        expect([for (var i in await billOf(db, updatePredictableKey(bill))) i.$2], [-45, -20]);
      });
      await dismissSnackbars(tester);
    });
  }

  testWidgets('the sheet for what was paid keeps the direction of an amount that was set to 0', (tester) async {
    appStateSettings["confirmUpcomingAmount"] = 2;
    late String bill;
    FinanceDatabase db = await openPage(
      tester,
      (db) async =>
          bill = await addBill(db, items: [billItem("Plan", -45, "phone"), billItem("Discount", 5, "phone")]),
      (context, db) => openCompositeEditor(context, bill),
    );
    await tester.tap(find.byKey(const ValueKey("transaction-action")));
    await settle(tester);
    await tester.tap(find.text("Pay").last);
    await settle(tester);
    List<Transaction> items = await dbRun(tester, () => itemsOf(db, bill));
    Finder discount = find.byKey(ValueKey("paid-item-" + items.last.transactionPk));
    await enter(tester, discount, "0");
    await enter(tester, discount, "3");
    await enter(tester, find.byKey(const ValueKey("paid-total")), "0");
    expect(find.descendant(of: find.byKey(const ValueKey("paid-confirm")), matching: find.text("Pay")), findsOneWidget);
    await enter(tester, find.byKey(const ValueKey("paid-total")), "40");
    await tester.tap(find.byKey(const ValueKey("paid-confirm")));
    await settle(tester);
    expect([for (var i in await dbRun(tester, () => billOf(db, bill))) i.$2], [-43, 3]);
    await dismissSnackbars(tester);
  });

  // Opens the sheet for what was paid for a bill of `items`, and returns the database and the bill's key.
  Future<(FinanceDatabase, String)> openPaidSheet(WidgetTester tester, List<CompositeItemDraft> items,
      {double? total, double scale = 1}) async {
    appStateSettings["confirmUpcomingAmount"] = 2;
    late String bill;
    FinanceDatabase db = await openPage(
      tester,
      scale: scale,
      (db) async => bill = await addBill(db, items: items, total: total),
      (context, db) => openCompositeEditor(context, bill),
    );
    await tester.tap(find.byKey(const ValueKey("transaction-action")));
    await settle(tester);
    await tester.tap(find.text("Pay").last);
    await settle(tester);
    return (db, bill);
  }

  // The texts of a row of that sheet.
  List<String> rowTexts(Finder row) => [
        for (Element e in find.descendant(of: row, matching: find.byType(TextFont)).evaluate())
          (e.widget as TextFont).text,
      ];

  for (double scale in [1.0, 1.5]) {
    testWidgets('the rest follows the total that was paid, key by key, at text scale $scale', (tester) async {
      var (FinanceDatabase db, String bill) = await openPaidSheet(
          tester, [billItem("TV package", -12, "tv"), billItem("", -30, "phone")],
          total: -42, scale: scale);
      List<Transaction> items = await dbRun(tester, () => itemsOf(db, bill));
      Finder tv = find.byKey(ValueKey("paid-item-" + items.first.transactionPk));
      Finder rest = find.byKey(ValueKey("paid-item-" + items.last.transactionPk));
      Finder total = find.byKey(const ValueKey("paid-total"));
      expect(rowTexts(rest), ["phone", contains("30")]);

      // The rows change while the number pad is open.
      await tester.tap(total);
      await settle(tester);
      await tester.tap(find.byIcon(Icons.backspace_rounded).last);
      await tester.pump();
      await tester.tap(find.text("4").last);
      await tester.pump();
      expect(rowTexts(tv), ["TV package", contains("12")]);
      expect(rowTexts(rest), ["phone", contains("Scheduled"), contains("32")]);
      expect(rowTexts(total), ["Total", contains("44")]);

      // Closing the pad without its button brings back what was there.
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(rowTexts(rest), ["phone", contains("30")]);
      expect(rowTexts(total), ["Total", contains("42")]);

      await enter(tester, total, "44");
      expect(rowTexts(rest), ["phone", contains("Scheduled"), contains("32")]);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey("paid-confirm")));
      await settle(tester);
      expect([for (var i in await dbRun(tester, () => billOf(db, bill))) i.$2], [-12, -32]);
      expect([for (var i in await dbRun(tester, () => billOf(db, updatePredictableKey(bill)))) i.$2], [-12, -30]);
      await dismissSnackbars(tester);
    });
  }

  testWidgets('the first digit replaces a scheduled amount, and goes behind a typed one', (tester) async {
    var (FinanceDatabase db, String bill) = await openPaidSheet(
        tester, [billItem("TV package", -12, "tv"), billItem("", -30, "phone")],
        total: -42);
    List<Transaction> items = await dbRun(tester, () => itemsOf(db, bill));
    Finder tv = find.byKey(ValueKey("paid-item-" + items.first.transactionPk));
    Finder rest = find.byKey(ValueKey("paid-item-" + items.last.transactionPk));
    Finder total = find.byKey(const ValueKey("paid-total"));
    await enter(tester, total, "44", clear: 0);
    expect(rowTexts(total), ["Total", contains("−44 ")]);
    expect(rowTexts(rest).last, contains("−32 "));
    await enter(tester, total, "5", clear: 0);
    expect(rowTexts(total), ["Total", contains("−445 ")]);
    await enter(tester, tv, "9", clear: 0);
    expect(rowTexts(tv).last, contains("−9 "));
    await enter(tester, tv, "1", clear: 0);
    expect(rowTexts(tv).last, contains("−91 "));
    expect(tester.takeException(), isNull);
  });

  testWidgets('without a rest, the sheet shows what is added or taken as it is saved', (tester) async {
    var (FinanceDatabase db, String bill) =
        await openPaidSheet(tester, [billItem("Plan", -45, "phone"), billItem("TV", -20, "tv")]);
    List<Transaction> items = await dbRun(tester, () => itemsOf(db, bill));
    Finder plan = find.byKey(ValueKey("paid-item-" + items.first.transactionPk));
    Finder total = find.byKey(const ValueKey("paid-total"));
    Finder added = find.byKey(const ValueKey("paid-added"));
    await enter(tester, total, "63");
    expect(rowTexts(plan), ["Plan", contains("Scheduled"), contains("43")]);
    expect(added, findsNothing);
    await enter(tester, total, "66.2");
    expect(rowTexts(plan), ["Plan", contains("45")]);
    expect(rowTexts(added), ["Not itemized", contains("1.20")]);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey("paid-confirm")));
    await settle(tester);
    expect(await dbRun(tester, () => billOf(db, bill)), [("Plan", -45, "phone"), ("TV", -20, "tv"), ("", -1.2, "phone")]);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('what was paid for a bill in euros is asked in euros, at text scale $scale', (tester) async {
      appStateSettings["confirmUpcomingAmount"] = 2;
      appStateSettings["cachedCurrencyExchange"] = {"eur": 0.9, "ron": 4.5, "usd": 1.0};
      late String bill;
      FinanceDatabase db = await openPage(
        tester,
        scale: scale,
        (db) async {
          currentDatedRates = await loadDatedRates(db);
          bill = (await saveComposite(
              db,
              CompositeDraft(
                name: "Hosting",
                walletPk: "card",
                date: dueDay,
                paid: false,
                schedule: monthly(dueDay),
                currency: TransactionCurrency.atRate(originalAmount: -14, originalCurrency: "eur", rate: 5),
                items: [billItem("Server", -10, "phone"), billItem("Domain", -4, "tv")],
              )))!;
        },
        (context, db) => openCompositeEditor(context, bill),
      );
      addTearDown(() => currentDatedRates = DatedRates.empty());
      await tester.tap(find.byKey(const ValueKey("transaction-action")));
      await settle(tester);
      await tester.tap(find.text("Pay").last);
      await settle(tester);
      Finder total = find.byKey(const ValueKey("paid-total"));
      List<String> texts() => [
            for (Element e in find.descendant(of: total, matching: find.byType(TextFont)).evaluate())
              (e.widget as TextFont).text,
          ];
      expect(texts(), [startsWith("Total"), allOf(startsWith("−"), contains("14")), allOf(startsWith("≈"), contains("70"))]);
      List<Transaction> items = await dbRun(tester, () => itemsOf(db, bill));
      await enter(tester, find.byKey(ValueKey("paid-item-" + items.last.transactionPk)), "5");
      expect(texts(), [startsWith("Total"), contains("15"), allOf(startsWith("≈"), contains("75"))]);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey("paid-confirm")));
      await settle(tester);
      await dbRun(tester, () async {
        expect([for (Transaction t in await itemsOf(db, bill)) (t.originalAmount, t.amount, t.paid)],
            [(-10, -50, true), (-5, -25, true)]);
        expect([for (Transaction t in await itemsOf(db, updatePredictableKey(bill))) t.originalAmount], [-10, -4]);
      });
      await dismissSnackbars(tester);
    });
  }

  for (bool itemized in [true, false]) {
    for (String action in ["Pay", "Skip"]) {
      testWidgets('$action leaves ${itemized ? "a bill" : "a transaction"} as it is when saving fails', (tester) async {
        late String bill;
        FinanceDatabase db = await openPage(
          tester,
          (db) async {
            bill = await addBill(db);
            await addRow(db, "plan", -45, category: "tv");
          },
          (context, db) => itemized ? openCompositeEditor(context, bill) : openRow(context, db, "plan"),
        );
        // Another device deleted the category in the meantime.
        await dbRun(tester, () => db.customStatement("DELETE FROM categories WHERE category_pk = 'tv'"));
        await tester.tap(itemized ? find.byKey(const ValueKey("transaction-action")) : find.text("Pay?"));
        await settle(tester);
        await tester.tap(find.text(action).last);
        await settle(tester);
        expect(find.byType(AddTransactionPage), findsOneWidget);
        expect(find.text("Pay?").hitTestable(), findsOneWidget);
        await dbRun(tester, () async {
          for (Transaction t in await db.select(db.transactions).get()) {
            expect((t.paid, t.skipPaid, t.createdAnotherFutureTransaction), (false, false, false), reason: t.name);
          }
          expect(await db.select(db.transactions).get(), hasLength(3));
        });
        await dismissSnackbars(tester);
      });
    }
  }

  testWidgets('a new day for a bill asks about what is linked to it', (tester) async {
    late String bill;
    FinanceDatabase db = await openPage(
      tester,
      (db) async {
        bill = await addBill(db);
        await addRow(db, "fee", -1.2, category: "fees", to: wholeCompositeKey(bill));
      },
      (context, db) => openCompositeEditor(context, bill),
    );
    await tapText(tester, "Upcoming");
    expect(find.text("Repeat every").hitTestable(), findsNothing);
    await tester.tap(find.byKey(const ValueKey("save-transaction")));
    await settle(tester);
    expect(find.text("Update Fees and Refunds?"), findsOneWidget);
    await tester.tap(find.text("Update All"));
    await settle(tester);
    await dbRun(tester, () async {
      for (Transaction t in [...await itemsOf(db, bill), await db.getTransactionFromPk("fee")]) {
        expect((t.type, t.paid), (TransactionSpecialType.upcoming, false), reason: t.name);
      }
    });
    expect(find.byType(AddTransactionPage), findsNothing);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('a side of a transfer shows its fees and the other side, at text scale $scale', (tester) async {
      await openPage(
        tester,
        scale: scale,
        (db) async {
          await addTransfer(db);
          await addRow(db, "fee", -0.51, category: "fees", to: "out");
          await addRow(db, "arrival", -5, category: "fees", wallet: "cash", to: "in");
        },
        (context, db) => openRow(context, db, "out"),
      );
      expect(find.text("Fees and Refunds"), findsOneWidget);
      expect(find.textContaining("Sent 1,000 RON"), findsOneWidget);
      expect(find.textContaining("net 1,000.51"), findsOneWidget);
      expect(find.byKey(const ValueKey("linked-add-fee")), findsOneWidget);
      expect(find.byKey(const ValueKey("linked-add-refund")), findsOneWidget);
      expect(find.text("Other Side"), findsOneWidget);
      Finder arrival = find.byKey(const ValueKey("refund-row-arrival"));
      expect(find.descendant(of: find.byKey(const ValueKey("other-side-card")), matching: arrival), findsOneWidget);
      expect(find.descendant(of: arrival, matching: find.text("Fee · ${dayText(DateTime(2027, 1, 28))}")), findsOneWidget);
      expect(tester.takeException(), isNull);

      // The card opens the page of the other side.
      await tester.ensureVisible(find.byKey(const ValueKey("other-side-row")));
      await tester.tap(find.byKey(const ValueKey("other-side-row")));
      await settle(tester);
      expect(find.textContaining("Received 1,000 RON"), findsOneWidget);
      expect(find.textContaining("net 995 RON"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for ((String, String, Set<String>) c in [
    ("Delete Only This", "Delete Both", {"fee", "arrival"}),
    ("Delete Only This", "Delete Only This", {"in", "fee", "arrival"}),
    ("Delete All", "Delete Both", {}),
    ("Delete All", "Delete Only This", {"in", "arrival"}),
  ]) {
    testWidgets('deleting a side with "${c.$1}" and "${c.$2}"', (tester) async {
      FinanceDatabase db = await openPage(
        tester,
        (db) async {
          await addTransfer(db);
          await addRow(db, "fee", -0.51, category: "fees", to: "out");
          await addRow(db, "arrival", -5, category: "fees", wallet: "cash", to: "in");
        },
        (context, db) async => deleteTransactionPopup(context,
            transaction: await db.getTransactionFromPk("out"),
            category: null,
            routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      );
      expect(find.text("1 fee or refund (−0.51 RON)"), findsOneWidget);
      await tester.tap(find.text(c.$1));
      await settle(tester);
      await tester.tap(find.text(c.$2));
      await settle(tester);
      List<Transaction> left = await dbRun(tester, () => db.select(db.transactions).get());
      expect({for (Transaction t in left) t.transactionPk}, c.$3);
      expect(await dbRun(tester, () => repairLinks(db)), isFalse);
      for (Transaction t in left) {
        bool mainStays = t.transactionPk == "arrival" && c.$3.contains("in");
        expect(isLinked(t), mainStays, reason: t.transactionPk);
      }
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  }

  // Every way to leave a question without an answer.
  final Map<String, Future<void> Function(WidgetTester tester)> waysOut = {
    "Cancel": (tester) => tester.tap(find.text("Cancel")),
    "Back": (tester) => tester.binding.handlePopRoute(),
    "a tap outside": (tester) => tester.tapAt(const Offset(180, 5)),
  };

  Future<Set<String>> rowsLeft(WidgetTester tester, FinanceDatabase db) async => {
        for (Transaction t in await dbRun(tester, () => db.select(db.transactions).get())) t.transactionPk
      };

  for (MapEntry<String, Future<void> Function(WidgetTester tester)> way in waysOut.entries) {
    for (bool fee in [false, true]) {
      testWidgets(
          'leaving the question about both sides of a transfer ${fee ? "with a fee " : ""}with ${way.key} deletes nothing',
          (tester) async {
        FinanceDatabase db = await openPage(
          tester,
          (db) async {
            await addTransfer(db);
            if (fee) await addRow(db, "fee", -0.51, category: "fees", to: "out");
          },
          (context, db) => openRow(context, db, "out"),
        );
        Set<String> all = {"in", "out", if (fee) "fee"};
        Future<void> askAboutBoth() async {
          await tester.tap(find.byTooltip("Delete transaction"));
          await settle(tester);
          await tester.tap(find.text(fee ? "Delete All" : "Delete"));
          await settle(tester);
          expect(find.text("Delete Both Balance Transfers?"), findsOneWidget);
        }

        await askAboutBoth();
        Color? colorOf(String label) => tester.widget<Button>(find.widgetWithText(Button, label)).color;
        expect(colorOf("Delete Only This"), colorOf("Delete Both"));
        expect(colorOf("Delete Only This"), isNot(colorOf("Cancel")));
        await way.value(tester);
        await settle(tester);
        expect(find.text("Delete Both Balance Transfers?"), findsNothing);
        expect(find.byType(AddTransactionPage), findsOneWidget);
        expect(await rowsLeft(tester, db), all);
        expect((await dbRun(tester, () => db.getTransactionFromPk("out"))).pairedTransactionFk, "in");

        await askAboutBoth();
        await tester.tap(find.text("Delete Both"));
        await settle(tester);
        expect(find.byType(AddTransactionPage), findsNothing);
        expect(await rowsLeft(tester, db), isEmpty);
        expect(tester.takeException(), isNull);
        await dismissSnackbars(tester);
      });
    }
  }

  testWidgets('a deletion of both sides that fails halfway deletes nothing', (tester) async {
    FinanceDatabase db = await openPage(
      tester,
      (db) async {
        await addTransfer(db);
        await addRow(db, "fee", -0.51, category: "fees", to: "out");
        await db.customStatement("CREATE TRIGGER keep_out BEFORE DELETE ON transactions "
            "WHEN old.transaction_pk = 'out' BEGIN SELECT RAISE(ABORT, 'kept'); END");
      },
      (context, db) => openRow(context, db, "out"),
    );
    await tester.tap(find.byTooltip("Delete transaction"));
    await settle(tester);
    await tester.tap(find.text("Delete All"));
    await settle(tester);
    await tester.tap(find.text("Delete Both"));
    await settle(tester);
    expect(await rowsLeft(tester, db), {"in", "out", "fee"});
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('the fees of the other side are asked about before anything is deleted', (tester) async {
    FinanceDatabase db = await openPage(
      tester,
      (db) async {
        await addTransfer(db);
        await addRow(db, "fee", -0.51, category: "fees", to: "out");
      },
      (context, db) => openRow(context, db, "in"),
    );
    for ((String, Set<String>) answer in [("Cancel", {"in", "out", "fee"}), ("Delete Only This", {"fee"})]) {
      await tester.tap(find.byTooltip("Delete transaction"));
      await settle(tester);
      await tester.tap(find.text("Delete"));
      await settle(tester);
      await tester.tap(find.text("Delete Both"));
      await settle(tester);
      expect(find.text("1 fee or refund (−0.51 RON)"), findsOneWidget);
      expect(await rowsLeft(tester, db), {"in", "out", "fee"});
      await tester.tap(find.text(answer.$1));
      await settle(tester);
      expect(await rowsLeft(tester, db), answer.$2);
    }
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a purchase with a fee, a cashback and refunds adds them up, and deletes with one question',
      (tester) async {
    FinanceDatabase db = await openPage(
      tester,
      (db) async {
        await addRow(db, "game", -480, repeats: false);
        await addRow(db, "fee", -2.4, category: "fees", to: "game", repeats: false);
        await addRow(db, "cashback", 4.8, to: "game", type: TransactionLinkType.cashback, repeats: false);
        await addRow(db, "refund", 60, to: "game", type: TransactionLinkType.refund, repeats: false,
            date: dueDay.add(const Duration(days: 9)));
      },
      (context, db) => openRow(context, db, "game"),
    );
    expect(find.text("Fees and Refunds"), findsOneWidget);
    expect(find.text("Paid 480 RON · fees 2.40 RON · back 64.80 RON · net 417.60 RON"), findsOneWidget);
    expect(find.byKey(const ValueKey("linked-add-fee")), findsOneWidget);
    expect(find.byKey(const ValueKey("linked-add-refund")), findsOneWidget);
    deleteTransactionPopup(tester.element(find.byType(AddTransactionPage)),
        transaction: await dbRun(tester, () => db.getTransactionFromPk("game")),
        category: null,
        routesToPopAfterDelete: RoutesToPopAfterDelete.One);
    await settle(tester);
    expect(find.text("3 fees and refunds (net +62.40 RON)"), findsOneWidget);
    await tester.tap(find.text("Delete All"));
    await settle(tester);
    expect(await dbRun(tester, () => db.select(db.transactions).get()), isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('Add Fee starts with the account, day and schedule of the transfer', (tester) async {
    FinanceDatabase db = await openPage(
      tester,
      (db) async {
        await addTransfer(db);
        await addRow(db, "old", -3, repeats: false, date: DateTime(2026));
        await addRow(db, "old fee", -1, category: "fees", to: "old", repeats: false, date: DateTime(2026));
      },
      (context, db) async => openAddFee(context, await db.getTransactionFromPk("in")),
    );
    AddTransactionPage page = tester.widget(find.byType(AddTransactionPage));
    Transaction draft = page.templateTransaction!;
    expect((draft.walletFk, draft.categoryFk, draft.type, draft.reoccurrence, draft.dateCreated.day, draft.paid),
        ("cash", "fees", TransactionSpecialType.repetitive, BudgetReoccurence.monthly, 28, false));
    Finder main = find.byKey(const ValueKey("main-transaction"));
    for (String text in ["Fee for", "in", dayText(DateTime(2027, 1, 28))]) {
      expect(find.descendant(of: main, matching: find.text(text)), findsOneWidget, reason: text);
    }
    expect(tester.takeException(), isNull);
    expect(await dbRun(tester, () => linkedRowsOf(db, "in")), isEmpty, reason: "nothing is saved yet");

    // The page asks for the amount before it adds the fee.
    expect(mainButton("Add Transaction"), findsNothing);
    await tester.tap(mainButton("Enter Amount"));
    await settle(tester);
    await tester.tap(find.text("5").last);
    await tester.pump();
    await tester.tap(find.byKey(const Key("addSuccess")).last);
    await settle(tester);
    await tester.tap(mainButton("Add Transaction"));
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsNothing);
    expect([for (Transaction t in await dbRun(tester, () => linkedRowsOf(db, "in"))) (t.amount, t.linkType)],
        [(-5, TransactionLinkType.fee)]);
    await dismissSnackbars(tester);
  });

  testWidgets('a fee of a bill that varies is 0 when the user types 0, and paying it asks for the amount',
      (tester) async {
    appStateSettings["confirmUpcomingAmount"] = 1;
    late String bill;
    FinanceDatabase db = await openPage(
      tester,
      (db) async {
        bill = await addBill(db);
        await addRow(db, "old", -3, repeats: false, date: DateTime(2026));
        await addRow(db, "old fee", -1, category: "fees", to: "old", repeats: false, date: DateTime(2026));
      },
      (context, db) async => openAddFee(context, (await mainTransaction(db, wholeCompositeKey(bill)))!),
    );
    await tester.tap(mainButton("Enter Amount"));
    await settle(tester);
    await tester.tap(find.text("0").last);
    await tester.pump();
    Navigator.of(tester.element(find.byType(AddTransactionPage))).pop();
    await settle(tester);
    await tester.tap(mainButton("Add Transaction"));
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsNothing);
    await dismissSnackbars(tester);
    Transaction fee =
        (await dbRun(tester, () => linkedRowsOf(db, wholeCompositeKey(bill)))).single;
    expect((fee.amount, fee.type, fee.paid, fee.income), (0, TransactionSpecialType.repetitive, false, false));

    openTransactionActionFromType(navigatorKey.currentContext!, fee);
    await settle(tester);
    await tester.tap(find.text("Pay").last);
    await settle(tester);
    expect(find.text("Enter Amount"), findsWidgets);
    await tester.tap(find.text("3").last);
    await tester.pump();
    await tester.tap(find.byKey(const Key("addSuccess")).last);
    await settle(tester);
    await dbRun(tester, () async {
      Transaction paid = await db.getTransactionFromPk(fee.transactionPk);
      expect((paid.amount, paid.paid), (-3, true));
      expect((await db.getTransactionFromPk(updatePredictableKey(fee.transactionPk))).amount, 0);
    });
    await dismissSnackbars(tester);
  });

  testWidgets('Add Refund asks for the amount when everything came back already', (tester) async {
    await openPage(
      tester,
      (db) async {
        await addRow(db, "game", -480, repeats: false);
        await addRow(db, "refund", 480, to: "game", type: TransactionLinkType.refund, repeats: false);
      },
      (context, db) async => openAddRefund(context, await db.getTransactionFromPk("game")),
    );
    expect(mainButton("Enter Amount"), findsOneWidget);
    expect(mainButton("Add Transaction"), findsNothing);
  });

  testWidgets('Split into Items shows on the edit page of a bill that repeats, and keeps its schedule',
      (tester) async {
    FinanceDatabase db = await openPage(
      tester,
      (db) => addRow(db, "plan", -45, category: "phone"),
      (context, db) => openRow(context, db, "plan"),
    );
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await settle(tester);
    await tapText(tester, "Split into Items");
    CompositeDraft draft =
        tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items.draft;
    expect((draft.schedule.type, draft.schedule.reoccurrence, draft.date, draft.paid),
        (TransactionSpecialType.repetitive, BudgetReoccurence.monthly, dueDay, false));
    expect((await dbRun(tester, () => db.getTransactionFromPk("plan"))).type, TransactionSpecialType.repetitive);
    expect(tester.takeException(), isNull);
  });

  for ((String, bool) c in [("Remove Payment?", false), ("Remove Skip?", true)]) {
    testWidgets('"${c.$1}" names the bill, whichever of its items was tapped', (tester) async {
      late String bill;
      FinanceDatabase db = await openPage(
        tester,
        (db) async => bill = await addBill(db),
        (context, db) async {
          Transaction first = (await itemsOf(db, bill)).first;
          await (c.$2 ? markAsSkipped(transaction: first) : markAsPaid(transaction: first));
          Transaction last = (await itemsOf(db, bill)).last;
          if (context.mounted) openTransactionActionFromType(context, last);
        },
      );
      await dismissSnackbars(tester);
      expect(find.text(c.$1), findsOneWidget);
      expect(find.text("Phone bill"), findsOneWidget);
      expect(find.text("TV"), findsNothing);
      await tester.tap(find.text("Remove"));
      await settle(tester);
      for (Transaction t in await dbRun(tester, () => itemsOf(db, bill))) {
        expect((t.paid, t.skipPaid), (false, false), reason: t.name);
      }
      await dismissSnackbars(tester);
    });
  }

  testWidgets('a fee of 0 has no sign and the colour of an expense', (tester) async {
    await openPage(
      tester,
      (db) async {
        await addRow(db, "game", -480, repeats: false);
        await addRow(db, "fee", -2.4, category: "fees", to: "game", repeats: false);
        await addRow(db, "free", 0, category: "fees", to: "game", repeats: false);
      },
      (context, db) => openRow(context, db, "game"),
    );
    Finder amount(String text) => find.descendant(
        of: find.byType(LinkedCard), matching: find.byWidgetPredicate((w) => w is TextFont && w.text == text));
    expect(amount("+0 RON"), findsNothing);
    expect(tester.widget<TextFont>(amount("0 RON")).textColor,
        tester.widget<TextFont>(amount("−2.40 RON")).textColor);
  });

  testWidgets('the question on a deletion has no sign when the linked ones come to nothing', (tester) async {
    await openPage(
      tester,
      (db) async {
        await addRow(db, "game", -480, repeats: false);
        await addRow(db, "fee", -2.4, category: "fees", to: "game", repeats: false);
        await addRow(db, "cashback", 2.4, to: "game", type: TransactionLinkType.cashback, repeats: false);
      },
      (context, db) async => deleteTransactionPopup(context,
          transaction: await db.getTransactionFromPk("game"),
          category: null,
          routesToPopAfterDelete: RoutesToPopAfterDelete.None),
    );
    expect(find.text("2 fees and refunds (net 0 RON)"), findsOneWidget);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the sheet of an item adds a refund and a fee for the item, at text scale $scale',
        (tester) async {
      late String bill;
      await openPage(
        tester,
        scale: scale,
        (db) async => bill = await addBill(db, repeats: false),
        (context, db) async =>
            openCompositeEditor(context, bill, itemPk: (await itemsOf(db, bill)).last.transactionPk),
      );
      Finder sheet = find.byType(CompositeItemSheet);
      expect(sheet, findsOneWidget);
      // The buttons are 8 apart, beside or under each other, and start where the fields do.
      List<Rect> buttons = [
        for (String action in ["add-fee", "add-refund"])
          tester.getRect(find.byKey(ValueKey("item-$action")))
      ];
      expect(buttons.first.left, 18);
      for (int i = 1; i < buttons.length; i++) {
        bool beside = buttons[i].top == buttons[i - 1].top;
        expect(beside ? buttons[i].left - buttons[i - 1].right : buttons[i].top - buttons[i - 1].bottom, closeTo(8, 0.01));
        if (scale == 1) expect(beside, isTrue);
      }
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey("item-add-fee")));
      await settle(tester);
      AddTransactionPage page = tester.widget(find.byType(AddTransactionPage));
      expect((page.linkTarget?.name, page.linkType), ("TV", TransactionLinkType.fee));
    });
  }
}
