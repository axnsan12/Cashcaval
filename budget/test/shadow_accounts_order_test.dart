import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/homePage/homeExternalSettings.dart';
import 'package:budget/pages/homePage/homePageExternalAccounts.dart';
import 'package:budget/pages/homePage/homePageReviewQueue.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/externalMatchCard.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/passing_time.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/slate_fixture.dart' show bankListsSince;
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars, loadAppFonts;

// The order of the shadow accounts and the options of the Review Queue section (docs/features/balance-checks.md, BC-12,
// BC-13 and BC-15). Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  Future<ExternalAccount> link(MatchingFixture f, String walletPk, String name) =>
      f.db.externalAccountsDao.createAccount(
        walletPk: walletPk,
        currency: walletPk == "euro" ? "eur" : "ron",
        name: name,
        kind: ExternalAccountKind.bankAccount,
      );

  Future<void> read(MatchingFixture f, ExternalAccount a, double amount, {int minutesAgo = 5}) =>
      f.db.externalAccountsDao.saveReading(
        accountPk: a.externalAccountPk,
        amount: amount,
        referenceDate: DateTime.now().subtract(Duration(minutes: minutesAgo)),
      );

  // Five accounts, in the custom order: "Calm" matches, "Empty" has no balance, "Queue" has a row to review, "Lines" has
  // a balance that its transactions don't add up to, and "Off" differs.
  Future<Map<String, ExternalAccount>> fill(MatchingFixture f) async {
    Map<String, ExternalAccount> accounts = {
      "Queue": f.account.copyWith(storedName: "Queue", order: 2),
      "Calm": await link(f, "cash", "Calm"),
      "Empty": await link(f, "pending", "Empty"),
      "Lines": await link(f, "savings", "Lines"),
      "Off": await link(f, "euro", "Off"),
    };
    await f.db.externalAccountsDao.updateAccount(accounts["Queue"]!);
    await f.db.externalAccountsDao.reorderAccounts([
      for (String name in ["Calm", "Empty", "Queue", "Lines", "Off"]) accounts[name]!.externalAccountPk,
    ]);
    await f.notify([MatchingFixture.row(daysAgo(2), -23.40, "ZIPRIDE")]);
    await read(f, accounts["Calm"]!, 0);
    await f.cashcaval("salary", "Salary", 1000, daysAgo(3), wallet: "savings");
    await bankListsSince(f.db, accounts["Lines"]!.externalAccountPk, daysAgo(60));
    await read(f, accounts["Lines"]!, 900, minutesAgo: 60);
    await read(f, accounts["Lines"]!, 1000);
    await read(f, accounts["Off"]!, 12.5);
    await f.run();
    return accounts;
  }

  List<String> namesOnHome(WidgetTester tester) => [
        for (HomeExternalAccountCard card
            in tester.widgetList<HomeExternalAccountCard>(find.byType(HomeExternalAccountCard)))
          card.account.storedName,
      ];

  Future<void> pumpHome(WidgetTester tester) async {
    await pumpAndPush(
      tester,
      Scaffold(body: ListView(children: const [HomePageExternalAccounts()])),
    );
    await settleIo(tester, until: appears(find.byType(HomeExternalAccountCard)));
  }

  group('the cards on Home', () {
    test('Issues First is the default', () async {
      expect((await getDefaultPreferences())["externalAccountsOrder"], "issues");
    });

    testWidgets('stand with the issues first', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () => fill(f));
      await pumpHome(tester);
      expect(namesOnHome(tester), ["Off", "Lines", "Queue", "Empty", "Calm"]);
    });

    testWidgets('keep the custom order between equal ones', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        ExternalAccount second = await link(f, "cash", "Second");
        ExternalAccount first = await link(f, "savings", "First");
        await f.db.externalAccountsDao.reorderAccounts(
            [first.externalAccountPk, second.externalAccountPk, f.accountPk]);
      });
      await pumpHome(tester);
      expect(namesOnHome(tester), ["First", "Second", "Northbank card"]);
    });

    testWidgets('stand like their Cashcaval accounts', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () => fill(f));
      appStateSettings["externalAccountsOrder"] = "accounts";
      await pumpHome(tester);
      // Card, Cash, Pending reimbursements, Savings, Euro.
      expect(namesOnHome(tester), ["Queue", "Calm", "Empty", "Lines", "Off"]);
    });

    testWidgets('stand in the custom order', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () => fill(f));
      appStateSettings["externalAccountsOrder"] = "custom";
      await pumpHome(tester);
      expect(namesOnHome(tester), ["Calm", "Empty", "Queue", "Lines", "Off"]);
    });

    testWidgets('an order that this version does not know shows the issues first', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () => fill(f));
      appStateSettings["externalAccountsOrder"] = "somethingNew";
      await pumpHome(tester);
      expect(namesOnHome(tester).first, "Off");
    });
  });

  group('the order sheet', () {
    for (double scale in [1.0, 1.3]) {
      testWidgets('stores the choice, at text scale $scale', (tester) async {
        await openReviewFixture(tester);
        await pumpAndRun(tester, openShadowAccountsHomeSettings,
            textScale: scale, size: const Size(360, 760));
        expect(find.text("Differences, reviews, due checks"), findsOneWidget);
        expect(
          tester.widget<RadioItems<Object?>>(find.byWidgetPredicate((w) => w is RadioItems)).initial.toString(),
          contains("issues"),
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text("Like Accounts"));
        await settleLong(tester);
        expect(appStateSettings["externalAccountsOrder"], "accounts");
        expect(find.text("Like Accounts"), findsNothing);
      });
    }

    testWidgets('has a pencil that opens the page with the custom order', (tester) async {
      await openReviewFixture(tester);
      await pumpAndRun(tester, openShadowAccountsHomeSettings, size: const Size(360, 760));
      await tapKey(tester, "external-accounts-order-edit");
      expect(find.byType(ExternalAccountsPage), findsOneWidget);
      expect(appStateSettings["externalAccountsOrder"], "issues");
    });

    testWidgets('opens from Edit Home', (tester) async {
      await openReviewFixture(tester);
      await pumpAndPush(tester, EditHomePage(), size: const Size(400, 2400));
      await settleIo(tester, until: appears(find.text("Shadow Accounts")));
      await tester.tap(find.text("Shadow Accounts"));
      await settleLong(tester);
      expect(find.text("Issues First"), findsOneWidget);
    });
  });

  group('the page', () {
    Finder handle(ExternalAccount a) =>
        find.byKey(ValueKey("external-account-handle-" + a.externalAccountPk));
    Finder card(ExternalAccount a) =>
        find.byKey(ValueKey("external-account-card-" + a.externalAccountPk));

    for (double scale in [1.0, 1.3]) {
      testWidgets('a drag stores the new order, at text scale $scale', (tester) async {
        MatchingFixture f = await openReviewFixture(tester);
        ExternalAccount second = await dbWork(
            tester, () => link(f, "cash", "Wallet with a name that takes two lines"));
        ExternalAccount third = await dbWork(tester, () => link(f, "savings", "Third"));
        await pumpAndPush(tester, const ExternalAccountsPage(),
            textScale: scale, size: const Size(360, 1200));
        await settleIo(tester, until: appears(handle(third)));
        expect(tester.takeException(), isNull);

        for (ExternalAccount a in [f.account, second, third]) {
          Rect whole = tester.getRect(card(a));
          Rect grip = tester.getRect(find.descendant(of: handle(a), matching: find.byType(Icon)));
          // The handle is centered in the card's height, and no text reaches it.
          expect(grip.center.dy, moreOrLessEquals(whole.center.dy, epsilon: 0.6));
          expect(whole.right - grip.right, 12);
          for (RenderParagraph text
              in tester.renderObjectList<RenderParagraph>(find.descendant(
                  of: card(a), matching: find.byWidgetPredicate((w) => w is RichText)))) {
            Rect at = text.localToGlobal(Offset.zero) & text.size;
            if (at.overlaps(grip) && at != grip) expect(at.size, grip.size);
          }
        }

        TestGesture finger = await tester.startGesture(tester.getCenter(handle(third)));
        await tester.pump(const Duration(milliseconds: 100));
        for (int i = 0; i < 10; i++) {
          await finger.moveBy(Offset(0, -tester.getSize(card(f.account)).height / 3));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await finger.up();
        await settleLong(tester);
        List<ExternalAccount> stored =
            await dbWork(tester, f.db.externalAccountsDao.getAccounts);
        expect([for (ExternalAccount a in stored) a.storedName],
            ["Third", "Northbank card", "Wallet with a name that takes two lines"]);
        expect([for (ExternalAccount a in stored) a.order], [0, 1, 2]);
        // The page shows it too.
        expect(tester.getTopLeft(card(third)).dy, lessThan(tester.getTopLeft(card(f.account)).dy));
      });
    }

    testWidgets('a single account has no handle', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await pumpAndPush(tester, const ExternalAccountsPage(), size: const Size(360, 760));
      await settleIo(tester, until: appears(card(f.account)));
      expect(handle(f.account), findsNothing);
    });
  });

  group('the stored order', () {
    late MatchingFixture f;
    setUp(() async {
      f = MatchingFixture();
      await f.setUp();
    });
    tearDown(() => f.tearDown());

    test('changes only the rows that move', () async {
      ExternalAccount b = await link(f, "cash", "B");
      ExternalAccount c = await link(f, "savings", "C");
      await letTimePass([f.db]);
      List<ExternalAccount> before = await f.db.externalAccountsDao.getAccounts();
      await f.db.externalAccountsDao
          .reorderAccounts([f.accountPk, c.externalAccountPk, b.externalAccountPk]);
      List<ExternalAccount> stored = await f.db.externalAccountsDao.getAccounts();
      expect([for (ExternalAccount a in stored) a.storedName], ["Northbank card", "C", "B"]);
      expect(stored[0].dateTimeModified, before[0].dateTimeModified);
      expect(stored[1].dateTimeModified, isNot(before[2].dateTimeModified));
      expect(stored[2].dateTimeModified, isNot(before[1].dateTimeModified));
    });

    test('keeps an account that the list does not know, at the end', () async {
      ExternalAccount b = await link(f, "cash", "B");
      ExternalAccount c = await link(f, "savings", "C");
      await f.db.externalAccountsDao.reorderAccounts([c.externalAccountPk, f.accountPk]);
      List<ExternalAccount> stored = await f.db.externalAccountsDao.getAccounts();
      expect([for (ExternalAccount a in stored) a.externalAccountPk],
          [c.externalAccountPk, f.accountPk, b.externalAccountPk]);
    });

    test('a new account comes last, also after another one was removed', () async {
      ExternalAccount b = await link(f, "cash", "B");
      await link(f, "savings", "C");
      await f.db.externalAccountsDao.unlinkAccount(b.externalAccountPk);
      await link(f, "pending", "D");
      List<ExternalAccount> stored = await f.db.externalAccountsDao.getAccounts();
      expect([for (ExternalAccount a in stored) a.storedName], ["Northbank card", "C", "D"]);
      expect({for (ExternalAccount a in stored) a.order}, hasLength(3));
    });
  });

  group('the Review Queue section', () {
    Future<void> pumpSection(WidgetTester tester, {double textScale = 1}) => pumpAndPush(
          tester,
          Scaffold(
            body: Builder(
              builder: (context) => ListView(children: [
                const HomePageReviewQueue(),
                TextButton(
                  onPressed: () => pushRoute(context, EditHomePage()),
                  child: const Text("below"),
                ),
              ]),
            ),
          ),
          textScale: textScale,
          size: const Size(360, 2600),
        );

    Future<void> suggestions(MatchingFixture f, int count) async {
      for (int i = 0; i < count; i++) {
        await f.notify([MatchingFixture.row(daysAgo(4 + i), -9.50 - i, "CAFE LUNA $i")]);
        await f.cashcaval("coffee$i", "Breakfast $i", -9.50 - i, daysAgo(4 + i));
      }
      await f.run();
    }

    for ((int, int) c in [(0, 0), (1, 1), (3, 3)]) {
      testWidgets('shows ${c.$1} suggestions', (tester) async {
        MatchingFixture f = await openReviewFixture(tester);
        await dbWork(tester, () => suggestions(f, 4));
        appStateSettings["homeReviewQueueCards"] = c.$1;
        await pumpSection(tester);
        expect(find.byKey(const ValueKey("home-review-queue")), findsOneWidget);
        expect(find.text("4 to review"), findsOneWidget);
        expect(find.byType(ExternalSuggestionCard), findsNWidgets(c.$2));
      });
    }

    testWidgets('shows 1 suggestion by default, and with a value it does not know', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () => suggestions(f, 2));
      expect((await tester.runAsync(getDefaultPreferences))!["homeReviewQueueCards"], 1);
      appStateSettings["homeReviewQueueCards"] = "many";
      await pumpSection(tester);
      expect(find.byType(ExternalSuggestionCard), findsOneWidget);
    });

    testWidgets('Hide When Empty leaves it out until something waits for review', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      appStateSettings["homeReviewQueueHideEmpty"] = true;
      await pumpSection(tester);
      expect(find.byKey(const ValueKey("home-review-queue-clear")), findsNothing);
      expect(tester.getSize(find.byType(HomePageReviewQueue, skipOffstage: false)).height, 0);
      await dbWorkBehind(tester, () => suggestions(f, 1));
      await settleIo(tester, until: appears(find.byKey(const ValueKey("home-review-queue"))));
      expect(find.text("1 to review"), findsOneWidget);
      await dismissSnackbars(tester);
    });

    testWidgets('Hide When Empty hides the invitation too', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () => f.db.externalAccountsDao.unlinkAccount(f.accountPk));
      appStateSettings["homeReviewQueueHideEmpty"] = true;
      await pumpSection(tester);
      expect(tester.getSize(find.byType(HomePageReviewQueue, skipOffstage: false)).height, 0);
    });

    for (double scale in [1.0, 1.3]) {
      testWidgets('says how many balances differ, at text scale $scale', (tester) async {
        MatchingFixture f = await openReviewFixture(tester);
        await dbWork(tester, () async {
          Map<String, ExternalAccount> accounts = await fill(f);
          await f.db.externalAccountsDao.unlinkAccount(accounts["Queue"]!.externalAccountPk);
        });
        await pumpSection(tester, textScale: scale);
        // "Off", and "Lines", whose transactions don't add up to its balances.
        expect(find.text("2 balances differ"), findsOneWidget);
        expect(find.text("1 matches"), findsOneWidget);
        expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tapKey(tester, "home-review-queue-differs");
        expect(find.byType(ExternalAccountsPage), findsOneWidget);
      });
    }

    for (double scale in [1.0, 1.3]) {
      testWidgets('its options are stored, at text scale $scale', (tester) async {
        await openReviewFixture(tester);
        await pumpAndRun(tester, openReviewQueueHomeSettings,
            textScale: scale, size: const Size(360, 760));
        expect(tester.takeException(), isNull);
        await tester.tap(find.text("Suggestions on Home"));
        await settleLong(tester);
        await tester.tap(find.text("None").last);
        await settleLong(tester);
        expect(appStateSettings["homeReviewQueueCards"], 0);
        await tester.tap(find.text("Hide When Empty"));
        await settleLong(tester);
        expect(appStateSettings["homeReviewQueueHideEmpty"], isTrue);
        await tester.tap(find.text("Open Review Queue"));
        await settleLong(tester);
        expect(find.byType(ReviewQueuePage), findsOneWidget);
      });
    }
  });
}
