import 'package:budget/database/tables.dart';
import 'package:budget/pages/notificationsPage.dart';
import 'package:budget/struct/defaultPreferences.dart' show AppAnimations;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/collapsibleSettings.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/watchAllWallets.dart' show CategoryBuilder;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/scheduled_rows.dart' show addRow;
import 'helpers/settle_io.dart' show appears, disappears, settleIo;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show loadAppFonts;

// The lists of the Notifications page, which start closed: a switch for each scheduled transaction, and a row for the
// balance checks of each shadow account (docs/features/balance-checks.md, BC-10). Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inside(String key, Finder finder) => find.descendant(of: byKey(key), matching: finder);
  const String transactions = "upcoming-transactions-list";
  const String accounts = "balance-checks-list";
  Finder header(String list) => inside(list, find.byType(CollapsibleHeader));
  Finder rows(String list) => inside(list, find.byType(SettingsContainerSwitch));
  Finder text(String list, String text) => inside(list, find.text(text));
  // A row of the transactions asks for its category.
  Finder categories() => inside(transactions, find.byType(CategoryBuilder));

  // The fixture has one shadow account.
  Future<void> addTransactions(MatchingFixture f, int count) async {
    for (int i = 0; i < count; i++) {
      await addRow(f.db, "Bill ${i + 1}", -10.0 - i, category: "food", date: daysAgo(-3 - i));
    }
  }

  Future<void> addAccounts(MatchingFixture f) async {
    for (String wallet in ["savings", "cash"]) {
      await f.db.externalAccountsDao.createAccount(
          walletPk: wallet, currency: "ron", name: "Northbank $wallet", kind: ExternalAccountKind.other);
    }
  }

  Future<void> openPage(WidgetTester tester, {double textScale = 1, Locale locale = const Locale("en")}) async {
    await pumpAndPush(tester, const NotificationsPage(),
        textScale: textScale, size: const Size(360, 2400), locale: locale);
    await settleIo(tester, until: appears(byKey("notifications-balance-checks")));
  }

  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settleLong(tester);
  }

  testWidgets("both lists start closed, and build their rows only while open", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await addTransactions(f, 30);
      await addAccounts(f);
    });
    await openPage(tester);
    await settleIo(tester, until: appears(header(transactions)));
    expect(text(transactions, "30 of 30 on"), findsOneWidget);
    expect(text(accounts, "3 of 3 on"), findsOneWidget);
    expect(rows(transactions), findsNothing);
    expect(rows(accounts), findsNothing);
    expect(categories(), findsNothing);
    // What belongs to the whole section stays in sight.
    expect(byKey("balance-checks-time"), findsOneWidget);

    await tapAndSettle(tester, header(transactions));
    await settleIo(tester, until: appears(rows(transactions)));
    expect(rows(transactions), findsNWidgets(30));
    expect(rows(accounts), findsNothing);

    await tapAndSettle(tester, header(transactions));
    await settleIo(tester, until: disappears(rows(transactions)));
    expect(categories(), findsNothing);

    await tapAndSettle(tester, header(accounts));
    expect(rows(accounts), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets("the header counts the reminders that are on", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await addTransactions(f, 3);
      await addAccounts(f);
    });
    await openPage(tester);
    await settleIo(tester, until: appears(header(transactions)));
    await tapAndSettle(tester, header(transactions));
    await settleIo(tester, until: appears(byKey("upcoming-reminder-Bill 2")));
    Finder second = inside("upcoming-reminder-Bill 2", find.byType(Switch));
    await tester.tap(second);
    await settleIo(tester, until: appears(text(transactions, "2 of 3 on")));
    await settleLong(tester);
    expect(tester.widget<Switch>(second).value, false);
    expect(tester.widget<Switch>(inside("upcoming-reminder-Bill 1", find.byType(Switch))).value, true);
    // A change from elsewhere moves the switch and the count alike.
    await dbWorkBehind(
        tester,
        () => (f.db.update(f.db.transactions)..where((t) => t.transactionPk.equals("Bill 2")))
            .write(const TransactionsCompanion(upcomingTransactionNotification: Value(true))));
    await settleIo(tester, until: appears(text(transactions, "3 of 3 on")));
    expect(tester.widget<Switch>(second).value, true);

    await tapAndSettle(tester, header(accounts));
    await tester.tap(inside("check-reminder-" + f.accountPk, find.byType(Switch)));
    await settleIo(tester, until: appears(text(accounts, "2 of 3 on")));
    expect(tester.takeException(), isNull);
  });

  testWidgets("a closed list keeps the reminder that was just switched", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => addTransactions(f, 2));
    await updateSettings("appAnimations", AppAnimations.disabled.index, updateGlobalState: false);
    await openPage(tester);
    await settleIo(tester, until: appears(header(transactions)));
    await tapAndSettle(tester, header(transactions));
    await settleIo(tester, until: appears(byKey("upcoming-reminder-Bill 1")));
    // The list closes while the switch still waits for the database.
    await tester.tap(inside("upcoming-reminder-Bill 1", find.byType(Switch)));
    await tester.tap(header(transactions));
    await tester.pump();
    expect(rows(transactions), findsNothing);
    await settleIo(tester, until: appears(text(transactions, "1 of 2 on")));
    expect(tester.takeException(), isNull);
  });

  testWidgets("an empty list shows nothing, and a single row has no header", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await openPage(tester);
    expect(header(transactions), findsNothing);
    expect(tester.getSize(byKey(transactions)).height, 0);
    // The one account of the fixture.
    expect(header(accounts), findsNothing);
    expect(rows(accounts), findsOneWidget);

    await dbWorkBehind(tester, () => addTransactions(f, 1));
    await settleIo(tester, until: appears(rows(transactions)));
    expect(header(transactions), findsNothing);
    await dbWorkBehind(tester, () => addRow(f.db, "Another", -5, category: "food", date: daysAgo(-9)));
    await settleIo(tester, until: appears(header(transactions)));
    expect(rows(transactions), findsNothing);
  });

  testWidgets("the section's switch hides the transactions, and the accounts stay", (tester) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await addTransactions(f, 2);
      await addAccounts(f);
    });
    await updateSettings("notificationsUpcomingTransactions", false, updateGlobalState: false);
    await updateSettings("notificationsBalanceChecks", false, updateGlobalState: false);
    await openPage(tester);
    expect(header(transactions), findsNothing);
    expect(header(accounts), findsOneWidget);
  });

  for (AppAnimations animations in [AppAnimations.all, AppAnimations.disabled]) {
    testWidgets("opens ${animations == AppAnimations.all ? "step by step" : "at once without animations"}", (tester) async {
      late StateSetter rebuild;
      await pumpAndPush(
        tester,
        Scaffold(
          body: StatefulBuilder(builder: (context, setState) {
            rebuild = setState;
            return SingleChildScrollView(
              child: CollapsibleSettingsBox(
                key: ValueKey(animations),
                title: "Rows",
                count: 2,
                rows: () => [const SizedBox(height: 100), const SizedBox(height: 100)],
              ),
            );
          }),
        ),
      );
      await updateSettings("appAnimations", animations.index, updateGlobalState: false);
      rebuild(() {});
      await tester.pump();
      double height() => tester.getSize(find.byKey(ValueKey(animations))).height;
      double closed = height();
      await tester.tap(find.byType(CollapsibleHeader));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      if (animations == AppAnimations.all) {
        expect(height(), allOf(greaterThan(closed), lessThan(closed + 200)));
        await tester.pump(collapseDuration);
      }
      expect(height(), closed + 200);
    });
  }

  testWidgets("a screen reader says that the header opens, and whether it is open", (tester) async {
    SemanticsHandle handle = tester.ensureSemantics();
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => addTransactions(f, 2));
    await openPage(tester);
    await settleIo(tester, until: appears(header(transactions)));
    Matcher says({required bool open}) => isSemantics(
          label: "Transactions\n2 of 2 on",
          isButton: true,
          hasTapAction: true,
          hasExpandedState: true,
          isExpanded: open,
          onTapHint: open ? "Collapse" : "Expand",
        );
    expect(tester.getSemantics(header(transactions)), says(open: false));
    await tapAndSettle(tester, header(transactions));
    expect(tester.getSemantics(header(transactions)), says(open: true));
    handle.dispose();
  });

  for (Locale locale in const [Locale("en"), Locale("ro")]) {
    for (double scale in [1.0, 1.5]) {
      testWidgets("the headers fit in ${locale.languageCode}, at text scale $scale", (tester) async {
        MatchingFixture f = await openReviewFixture(tester);
        await dbWork(tester, () async {
          await addTransactions(f, 12);
          await addAccounts(f);
        });
        await openPage(tester, textScale: scale, locale: locale);
        await settleIo(tester, until: appears(header(transactions)));
        bool english = locale.languageCode == "en";
        for ((String, String, String) list in [
          (transactions, english ? "Transactions" : "Tranzacții", english ? "12 of 12 on" : "12 din 12 active"),
          (accounts, english ? "Accounts" : "Conturi", english ? "3 of 3 on" : "3 din 3 active"),
        ]) {
          Rect title = tester.getRect(text(list.$1, list.$2));
          Rect count = tester.getRect(text(list.$1, list.$3));
          Rect arrow = tester.getRect(inside(list.$1, find.byType(AnimatedRotation)));
          Rect box = tester.getRect(header(list.$1));
          // One line each, the count under the title, and the arrow beside them, inside the box.
          expect(title.height, lessThan(32 * scale));
          expect(count.height, lessThan(28 * scale));
          expect(count.left, moreOrLessEquals(title.left, epsilon: 0.5));
          expect(count.top, greaterThanOrEqualTo(title.bottom));
          expect(title.right, lessThanOrEqualTo(arrow.left));
          expect(count.right, lessThanOrEqualTo(arrow.left));
          expect(arrow.right, lessThanOrEqualTo(box.right));
          expect(arrow.center.dy, moreOrLessEquals(box.center.dy, epsilon: 1));
          await tapAndSettle(tester, header(list.$1));
          expect(rows(list.$1), findsWidgets);
          // The open list would move the next header off the screen.
          await tapAndSettle(tester, header(list.$1));
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
