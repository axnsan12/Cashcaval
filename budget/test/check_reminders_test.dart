import 'package:budget/database/tables.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/external/balanceChecksPage.dart';
import 'package:budget/pages/external/checkReminders.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/homePage/homePageBanners.dart';
import 'package:budget/pages/homePage/homePageExternalAccounts.dart';
import 'package:budget/pages/homePage/homePageOverdueBanner.dart';
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show BalanceMark;
import 'package:budget/widgets/balanceDueMark.dart';
import 'package:budget/widgets/collapsibleSettings.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart' show appears, disappears, settleIo;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show loadAppFonts;

// Where the app says that a balance is due to be checked, and where the user sets how often (docs/features/
// balance-checks.md, BC-09 to BC-11 and BC-13). Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder inKey(String key, String text) => find.descendant(
        of: byKey(key),
        matching: find.textContaining(text, findRichText: true),
      );

  // The balance of an account "of" days ago, which Cashcaval agrees with, or which is `off`.
  Future<ExternalAccount> account(MatchingFixture f, String walletPk, String name, {int? days, double off = 0}) async {
    ExternalAccount a = await f.db.externalAccountsDao
        .createAccount(walletPk: walletPk, currency: "ron", name: name, kind: ExternalAccountKind.other);
    await f.cashcaval("in-$walletPk", "Opening", 500, daysAgo(60), wallet: walletPk);
    if (days != null) {
      await f.db.externalAccountsDao.saveReading(
          accountPk: a.externalAccountPk,
          amount: 500 + off,
          referenceDate: daysAgo(days).add(const Duration(hours: 9)));
    }
    await runMatchingForAccount(f.db, a.externalAccountPk);
    return a;
  }

  // "Fresh" was checked yesterday, "Old" is due for 6 days, "Off" is due and differs, and "Empty" has no balance. The
  // account of the fixture has its checks off.
  Future<Map<String, ExternalAccount>> fill(MatchingFixture f) async {
    await f.db.externalAccountsDao.setCheckDays(f.accountPk, 0);
    return {
      "Fresh": await account(f, "savings", "Fresh", days: 1),
      "Old": await account(f, "cash", "Old", days: 20),
      "Empty": await account(f, "euro", "Empty"),
    };
  }

  Future<ExternalAccount> addOff(MatchingFixture f) => account(f, "pending", "Off", days: 20, off: 3);

  Future<int?> daysOf(WidgetTester tester, MatchingFixture f, ExternalAccount a) async =>
      (await dbWorkBehind(tester, () => f.db.externalAccountsDao.getAccount(a.externalAccountPk)))!.checkEveryDays;

  group("the sheet", () {
    for (double scale in [1.0, 1.3]) {
      testWidgets("stores each choice at once, at text scale $scale", (tester) async {
        MatchingFixture f = await openReviewFixture(tester);
        ExternalAccount old = (await dbWork(tester, () => fill(f)))["Old"]!;
        await pumpAndRun(tester, (context) => openCheckReminderSheet(context, old),
            textScale: scale, size: const Size(360, 900));
        await settleIo(tester, until: appears(find.text("Every 2 weeks")));
        expect(tester.takeException(), isNull);
        for (String choice in ["Off", "Every day", "Every week", "Every month", "Every 3 months"]) {
          // The first chip has an unseen copy, which measures the height of the row.
          expect(find.text(choice), findsWidgets);
        }
        expect(find.text("Last checked ${balanceDueDayText(daysAgo(20))}"), findsOneWidget);
        double height = tester.getSize(find.byType(CheckReminderSheet)).height;
        // The chips and the line under them start at the same place.
        Rect firstChip = tester.getRect(find.ancestor(of: find.text("Every 3 months"), matching: find.byType(ChoiceChip)));
        expect(firstChip.left, moreOrLessEquals(tester.getTopLeft(byKey("check-reminder-next")).dx, epsilon: 1));

        await tester.tap(find.text("Every month").last);
        await settleIo(tester, until: appears(find.text("Next check ${balanceDueDayText(daysAgo(-10))}")));
        expect(await daysOf(tester, f, old), 30);
        await tester.tap(find.text("Off").last);
        await settleIo(tester, until: disappears(find.textContaining("Next check")));
        expect(await daysOf(tester, f, old), 0);
        expect(tester.getSize(find.byType(CheckReminderSheet)).height, height);
        // The default is a choice of its own, which a sync with an older version keeps.
        await tester.tap(find.text("Every 2 weeks").last);
        await settleIo(tester, until: appears(find.textContaining("Last checked")));
        expect(await daysOf(tester, f, old), 14);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets("shows a frequency that this version doesn't offer", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      ExternalAccount old = (await dbWork(tester, () => fill(f)))["Old"]!;
      await dbWork(tester, () => f.db.externalAccountsDao.setCheckDays(old.externalAccountPk, 45));
      await pumpAndRun(tester, (context) => openCheckReminderSheet(context, old), size: const Size(360, 900));
      await settleIo(tester, until: appears(find.text("Every 45 days")));
    });

    testWidgets("opens from the settings of the account", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      ExternalAccount fresh = (await dbWork(tester, () => fill(f)))["Fresh"]!;
      await pumpAndPush(tester, ExternalAccountPage(externalAccountPk: fresh.externalAccountPk, initialAccount: fresh),
          size: const Size(360, 2200));
      await settleIo(tester, until: appears(byKey("external-account-check-reminder")));
      expect(inKey("external-account-check-reminder", "Every 2 weeks · next ${balanceDueDayText(daysAgo(-13))}"),
          findsOneWidget);
      await tapKey(tester, "external-account-check-reminder");
      expect(find.byType(CheckReminderSheet), findsOneWidget);
    });
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets("Notifications has a row for each account, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      Map<String, ExternalAccount> accounts = await dbWork(tester, () => fill(f));
      ExternalAccount old = accounts["Old"]!;
      await pumpAndPush(
          tester,
          const Scaffold(body: SingleChildScrollView(child: BalanceChecksNotificationsSettings())),
          textScale: scale,
          size: const Size(360, 1400));
      String row(ExternalAccount a) => "check-reminder-" + a.externalAccountPk;
      await settleIo(tester, until: appears(find.byType(CollapsibleHeader)));
      await tester.tap(find.byType(CollapsibleHeader));
      await settleIo(tester, until: appears(byKey(row(old))));
      expect(tester.takeException(), isNull);
      expect(inKey(row(old), "Every 2 weeks · last ${balanceDueDayText(daysAgo(20))}"), findsOneWidget);
      expect(inKey(row(accounts["Empty"]!), "Every 2 weeks · no balance"), findsOneWidget);
      expect(inKey(row(accounts["Fresh"]!), "next ${balanceDueDayText(daysAgo(-13))}"), findsOneWidget);
      expect(inKey(row(f.account), "Off"), findsOneWidget);
      // Each text fits on one line.
      if (scale == 1) {
        expect({for (ExternalAccount a in [...accounts.values, f.account]) tester.getSize(byKey(row(a))).height},
            hasLength(1));
      }
      // The longest due comes first, and the one without checks last.
      List<double> places = [
        for (ExternalAccount a in [old, accounts["Empty"]!, accounts["Fresh"]!, f.account])
          tester.getTopLeft(byKey(row(a))).dy,
      ];
      expect(places, [...places]..sort());
      expect(byKey("balance-checks-time"), findsOneWidget);

      // The switch of a row turns the checks off, and on again as they were.
      await dbWorkBehind(tester, () => f.db.externalAccountsDao.setCheckDays(old.externalAccountPk, 7));
      await settleIo(tester, until: appears(inKey(row(old), "Every week")));
      Finder rowSwitch = find.descendant(of: byKey(row(old)), matching: find.byType(Switch));
      expect(tester.widget<Switch>(rowSwitch).value, true);
      await tester.tap(rowSwitch);
      await settleIo(tester, until: appears(inKey(row(old), "Off")));
      expect(await daysOf(tester, f, old), 0);
      expect(tester.widget<Switch>(rowSwitch).value, false);
      await tester.tap(rowSwitch);
      await settleIo(tester, until: appears(inKey(row(old), "Every week")));
      expect(await daysOf(tester, f, old), 7);

      // A tap beside the switch asks how often.
      await tester.tap(inKey(row(old), "Cash"));
      await settleLong(tester);
      expect(find.byType(CheckReminderSheet), findsOneWidget);
    });
  }

  group("on Home", () {
    Future<void> pumpHome(WidgetTester tester, {double textScale = 1}) async {
      await pumpAndPush(
        tester,
        Scaffold(
          body: ListView(
            children: [
              const HomePageBanners(),
              const HomePageExternalAccounts(),
              for (String pk in ["savings", "cash", "euro", "pending"])
                BalanceMark(walletPk: pk, builder: (context, mark) => SizedBox(key: ValueKey("mark-$pk"), child: mark)),
            ],
          ),
        ),
        textScale: textScale,
        size: const Size(1400, 900),
      );
    }

    for (double scale in [1.0, 1.3]) {
      testWidgets("a banner and clocks tell of the due checks, at text scale $scale", (tester) async {
        MatchingFixture f = await openReviewFixture(tester);
        late ExternalAccount off;
        Map<String, ExternalAccount> accounts = await dbWork(tester, () async {
          Map<String, ExternalAccount> accounts = await fill(f);
          off = await addOff(f);
          return accounts;
        });
        await pumpHome(tester, textScale: scale);
        await settleIo(tester, until: appears(byKey("home-external-account-" + off.externalAccountPk)));
        await settleIo(tester, until: appears(byKey("balance-due-mark-cash")));
        expect(tester.takeException(), isNull);
        expect(find.text("3 balances to check"), findsOneWidget);
        // The difference takes the place of the clock.
        expect(byKey("balance-mismatch-mark-pending"), findsOneWidget);
        expect(byKey("balance-due-mark-pending"), findsNothing);
        expect(find.descendant(of: byKey("mark-savings"), matching: find.byType(Icon)), findsNothing);
        expect(byKey("balance-due-mark-euro"), findsOneWidget);

        String card(ExternalAccount a) => "home-external-account-" + a.externalAccountPk;
        expect(inKey(card(accounts["Old"]!), "Check due"), findsOneWidget);
        expect(byKey("home-external-due-" + accounts["Old"]!.externalAccountPk), findsOneWidget);
        expect(inKey(card(accounts["Fresh"]!), "Check due"), findsNothing);
        expect(inKey(card(off), "Balance differs"), findsOneWidget);
        expect(byKey("home-external-due-" + off.externalAccountPk), findsNothing);
        // Issues First: what differs, what is due, what has no balance, and the rest.
        List<double> places = [
          for (ExternalAccount a in [off, accounts["Old"]!, accounts["Empty"]!, accounts["Fresh"]!])
            tester.getTopLeft(byKey(card(a))).dx,
        ];
        expect(places, [...places]..sort());
        // The clock is level with the capitals of the amount.
        Finder clock = byKey("home-external-due-" + accounts["Old"]!.externalAccountPk);
        Finder amount = find.descendant(of: byKey(card(accounts["Old"]!)), matching: find.textContaining("500"));
        Rect icon = tester.getRect(find.descendant(of: clock, matching: find.byType(Icon)));
        double capitals = tester.getRect(amount.first).center.dy +
            textFontCapOffset(tester.element(amount.first), 17, fontWeight: FontWeight.bold);
        expect(icon.center.dy, moreOrLessEquals(capitals, epsilon: 1.6));

        await tester.tap(byKey("home-balance-checks-banner"));
        await settleLong(tester);
        expect(find.byType(BalanceChecksPage), findsOneWidget);
      });
    }

    testWidgets("the banner goes with its switch, with the last due check, and with the checks of an archived account",
        (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      Map<String, ExternalAccount> accounts = await dbWork(tester, () => fill(f));
      await pumpHome(tester);
      await settleIo(tester, until: appears(find.text("2 balances to check")));
      await dbWorkBehind(
          tester,
          () => (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals("euro")))
              .write(const WalletsCompanion(archived: Value(true))));
      await settleIo(tester, until: appears(find.text("1 balance to check")));
      await dbWorkBehind(
          tester, () => f.db.externalAccountsDao.setCheckDays(accounts["Old"]!.externalAccountPk, 90));
      await settleIo(tester, until: disappears(byKey("home-balance-checks-banner")));
      expect(byKey("balance-due-mark-cash"), findsNothing);
    });

    testWidgets("Edit Home has its switch", (tester) async {
      await openReviewFixture(tester);
      await pumpAndRun(tester, (context) => openHomePageBannerSettings(context), size: const Size(360, 900));
      expect(appStateSettings["showBalanceChecksBanner"], true);
      await tester.tap(find.text("Balance Checks Banner"));
      await settleLong(tester);
      expect(appStateSettings["showBalanceChecksBanner"], false);
    });

    testWidgets("two banners have a line between them", (tester) async {
      await openReviewFixture(tester);
      await pumpAndPush(
        tester,
        Scaffold(
          body: Column(
            children: [
              HomePageBannerBar(key: const ValueKey("one"), text: "One", onTap: () {}),
              HomePageBannerBar(key: const ValueKey("two"), text: "Two", onTap: () {}, includeTopInset: false, line: true),
            ],
          ),
        ),
        size: const Size(360, 700),
      );
      expect(tester.getRect(byKey("one")).bottom, tester.getRect(byKey("two")).top);
      // Both are of the same height, but for the line.
      expect(tester.getSize(byKey("two")).height - tester.getSize(byKey("one")).height, lessThanOrEqualTo(1));
    });
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets("the Shadow Accounts page says what is due and what waits, at text scale $scale", (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      Map<String, ExternalAccount> accounts = await dbWork(tester, () => fill(f));
      await pumpAndPush(tester, const ExternalAccountsPage(), textScale: scale, size: const Size(360, 1200));
      await settleIo(tester, until: appears(byKey("external-balance-checks")));
      expect(tester.takeException(), isNull);
      expect(inKey("external-balance-checks", "2 due"), findsOneWidget);
      expect(inKey("external-review-all", "Nothing"), findsOneWidget);
      Rect checks = tester.getRect(byKey("external-balance-checks"));
      Rect review = tester.getRect(byKey("external-review-all"));
      expect((checks.top, checks.width, checks.height), (review.top, review.width, review.height));
      expect(checks.left, moreOrLessEquals(360 - review.right, epsilon: 0.5));
      Finder line(ExternalAccount a, String text) =>
          inKey("external-account-card-" + a.externalAccountPk, text);
      expect(line(accounts["Old"]!, "Last checked ${balanceDueDayText(daysAgo(20))}"), findsOneWidget);
      expect(find.descendant(of: byKey("external-account-card-" + accounts["Old"]!.externalAccountPk),
          matching: find.byIcon(balanceDueIcon())), findsOneWidget);
      expect(line(accounts["Empty"]!, "No balance yet"), findsOneWidget);
      expect(line(accounts["Fresh"]!, "Balance matches"), findsOneWidget);
      await tapKey(tester, "external-review-all");
      expect(find.byType(ReviewQueuePage), findsOneWidget);
    });
  }
}
