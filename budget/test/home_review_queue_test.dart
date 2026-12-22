import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/homePage/homePageReviewQueue.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/homeLayoutDefaults.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart' show dismissSnackbars;

// The review queue as a home section (docs/features/external-accounts.md §5.1): its defaults, what a
// stored layout from before the section becomes, and the section on invented rows of "Northbank card".

// The layout of the version before the section: Pinned transactions on and the review queue absent.
Future<Map<String, dynamic>> previousDefaults() async {
  Map<String, dynamic> defaults = await getDefaultPreferences();
  Map<String, dynamic> previous = {...defaults};
  previous.remove("showReviewQueue");
  previous.remove("showReviewQueueFullScreen");
  previous["showPinnedTransactions"] = true;
  for (String key in ["homePageOrder", "homePageOrderFullScreen"]) {
    previous[key] = [
      for (dynamic section in defaults[key])
        if (section != "reviewQueue") section,
    ];
  }
  return previous;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  group('defaults', () {
    test('a new install shows the review queue and not Pinned transactions', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      expect(defaults["showReviewQueue"], isTrue);
      expect(defaults["showReviewQueueFullScreen"], isTrue);
      expect(defaults["showPinnedTransactions"], isFalse);
      expect(defaults["showPinnedTransactionsFullScreen"], isFalse);
      for (String key in ["homePageOrder", "homePageOrderFullScreen"]) {
        List<String> order = List<String>.from(defaults[key]);
        expect(order, contains("reviewQueue"));
        // Pinned transactions stays in the order, so Customize home can switch it on.
        expect(order, contains("pinnedTransactions"));
        expect(order.indexOf("pinnedTransactions"), order.indexOf("reviewQueue") + 1);
      }
    });

    test('every section setting has a default', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      for (String key in homeSectionSettingKeys) {
        expect(defaults[key], isA<bool>(), reason: key);
      }
    });
  });

  group('withReviewQueueHomeDefault', () {
    test('a layout on the old defaults takes the new defaults', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> migrated =
          withReviewQueueHomeDefault(await previousDefaults(), defaults);
      expect(migrated["showReviewQueue"], isTrue);
      expect(migrated["showReviewQueueFullScreen"], isTrue);
      expect(migrated["showPinnedTransactions"], isFalse);
      expect(migrated["homePageOrder"], defaults["homePageOrder"]);
      expect(migrated["homePageOrderFullScreen"], defaults["homePageOrderFullScreen"]);
    });

    test('settings that never stored a section count as the old defaults', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> migrated =
          withReviewQueueHomeDefault({"username": "Ana"}, defaults);
      expect(migrated["showReviewQueue"], isTrue);
      expect(migrated["username"], "Ana");
    });

    test('a layout with another section switched keeps what it shows', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousDefaults();
      stored["showHeatMap"] = true;
      Map<String, dynamic> migrated = withReviewQueueHomeDefault(stored, defaults);
      expect(migrated["showReviewQueue"], isFalse);
      expect(migrated["showReviewQueueFullScreen"], isFalse);
      expect(migrated["showPinnedTransactions"], isTrue);
      expect(migrated["homePageOrder"], stored["homePageOrder"]);
      expect(migrated["homePageOrderFullScreen"], stored["homePageOrderFullScreen"]);
    });

    test('Pinned transactions switched off counts as a customized layout', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousDefaults();
      stored["showPinnedTransactions"] = false;
      Map<String, dynamic> migrated = withReviewQueueHomeDefault(stored, defaults);
      expect(migrated["showReviewQueue"], isFalse);
      expect(migrated["showPinnedTransactions"], isFalse);
    });

    test('a reordered layout keeps its order', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousDefaults();
      List<String> order = List<String>.from(stored["homePageOrder"]);
      order.add(order.removeAt(0));
      stored["homePageOrder"] = order;
      Map<String, dynamic> migrated = withReviewQueueHomeDefault(stored, defaults);
      expect(migrated["showReviewQueue"], isFalse);
      expect(migrated["homePageOrder"], order);
    });

    test('settings that have the section are not touched again', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousDefaults();
      stored["showReviewQueue"] = false;
      stored["showPinnedTransactions"] = true;
      expect(withReviewQueueHomeDefault(stored, defaults), stored);
    });

    test('the section can be added to the order of a customized layout', () async {
      Map<String, dynamic> defaults = await getDefaultPreferences();
      Map<String, dynamic> stored = await previousDefaults();
      stored["showHeatMap"] = true;
      stored["homePageOrder"] = [
        "transactionsList",
        "wallets",
        "pinnedTransactions",
      ];
      appStateSettings = withReviewQueueHomeDefault(stored, defaults);
      fixHomePageOrder(defaults, "homePageOrder");
      List<String> order = List<String>.from(appStateSettings["homePageOrder"]);
      expect(order, contains("reviewQueue"));
      expect(order.indexOf("reviewQueue"), order.indexOf("wallets") + 1);
      expect(appStateSettings["showReviewQueue"], isFalse);
    });
  });

  group('stored settings', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    Future<Map<String, dynamic>> load(Map<String, dynamic>? stored) async {
      SharedPreferences.setMockInitialValues({
        if (stored != null) "userSettings": json.encode(stored),
      });
      global.sharedPreferences = await SharedPreferences.getInstance();
      return getUserSettings();
    }

    test('a first start gets the defaults', () async {
      Map<String, dynamic> settings = await load(null);
      expect(settings["showReviewQueue"], isTrue);
      expect(settings["showPinnedTransactions"], isFalse);
    });

    test('an update on the old defaults gets the review queue', () async {
      Map<String, dynamic> settings = await load(await previousDefaults());
      expect(settings["showReviewQueue"], isTrue);
      expect(settings["showPinnedTransactions"], isFalse);
      expect(settings["homePageOrder"], contains("reviewQueue"));
    });

    test('an update on a customized layout keeps it', () async {
      Map<String, dynamic> stored = await previousDefaults();
      stored["showPieChart"] = true;
      Map<String, dynamic> settings = await load(stored);
      expect(settings["showReviewQueue"], isFalse);
      expect(settings["showPinnedTransactions"], isTrue);
      expect(settings["showPieChart"], isTrue);
    });

    test('the choice made on the first start stays on later starts', () async {
      Map<String, dynamic> stored = await previousDefaults();
      stored["showPieChart"] = true;
      Map<String, dynamic> first = await load(stored);
      // The user switches the section on in Customize home, and the app starts again.
      first["showReviewQueue"] = true;
      Map<String, dynamic> second = await load(first);
      expect(second["showReviewQueue"], isTrue);
      expect(second["showPinnedTransactions"], isTrue);
    });
  });

  group('section', () {
    Widget section() => Scaffold(
          body: ListView(children: const [HomePageReviewQueue()]),
        );

    Future<void> pumpSection(WidgetTester tester,
        {double textScale = 1, Size size = const Size(400, 1600)}) async {
      await pumpAndPush(
        tester,
        section(),
        textScale: textScale,
        size: size,
      );
    }

    testWidgets('invites to link an account and opens the empty list', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.db.externalAccountsDao.unlinkAccount(f.accountPk);
      });
      await pumpSection(tester);
      expect(find.byKey(const ValueKey("home-review-queue-link")), findsOneWidget);
      expect(find.text("Link a Bank Account"), findsOneWidget);
      expect(find.byKey(const ValueKey("home-review-queue")), findsNothing);
      await tapKey(tester, "home-review-queue-link");
      expect(find.byType(ExternalAccountsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows a shortcut to the accounts while nothing needs review', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([MatchingFixture.row(daysAgo(2), -23.40, "ZIPRIDE")]);
        await f.cashcaval("zip", "ZipRide", -23.40, daysAgo(2));
        await f.run();
      });
      await pumpSection(tester);
      expect(find.byKey(const ValueKey("home-review-queue")), findsNothing);
      expect(find.byKey(const ValueKey("home-review-queue-clear")), findsOneWidget);
      expect(find.text("Nothing to review"), findsOneWidget);
      expect(find.text("in 1 external account"), findsOneWidget);
      await tapKey(tester, "home-review-queue-clear");
      expect(find.byType(ExternalAccountsPage), findsOneWidget);
    });

    testWidgets('says the balances match once an account balance matches', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.db.externalAccountsDao.saveReading(
          accountPk: f.accountPk,
          amount: 0,
          referenceDate: DateTime.now().subtract(const Duration(minutes: 5)),
        );
      });
      await pumpSection(tester);
      expect(find.text("Balance matches"), findsOneWidget);
      expect(find.text("in 1 external account"), findsOneWidget);
    });

    testWidgets('shows the count, the segments and the newest suggestion', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([
          MatchingFixture.row(daysAgo(5), -23.40, "ZIPRIDE TRIP"),
          MatchingFixture.row(daysAgo(4), -9.50, "CAFE LUNA"),
          MatchingFixture.row(daysAgo(3), -31.00, "BAKERY ROSE"),
          MatchingFixture.row(daysAgo(2), -77.77, "NO SUCH SHOP"),
        ]);
        await f.cashcaval("taxi", "Taxi home", -23.40, daysAgo(4));
        await f.cashcaval("coffee", "Breakfast", -9.50, daysAgo(4));
        await f.cashcaval("bread", "Bread", -31.00, daysAgo(3));
        await f.run();
      });
      await pumpSection(tester);
      expect(find.text("4 to review"), findsOneWidget);
      expect(find.textContaining("in 1 account"), findsOneWidget);
      expect(find.textContaining("3 suggested"), findsOneWidget);
      expect(find.textContaining("1 unmatched"), findsOneWidget);
      // Only the newest suggestion shows as a card.
      ExternalTransaction bakery = await dbWork(tester, () => f.external("BAKERY ROSE"));
      ExternalTransaction cafe = await dbWork(tester, () => f.external("CAFE LUNA"));
      ExternalTransaction zip = await dbWork(tester, () => f.external("ZIPRIDE"));
      expect(find.byKey(ValueKey("home-review-card-" + bakery.externalTransactionPk)),
          findsOneWidget);
      expect(find.byKey(ValueKey("home-review-card-" + cafe.externalTransactionPk)),
          findsNothing);
      expect(find.byKey(ValueKey("home-review-card-" + zip.externalTransactionPk)),
          findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows only the summary when rows have no suggestion', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([MatchingFixture.row(daysAgo(2), -77.77, "NO SUCH SHOP")]);
        await f.run();
      });
      await pumpSection(tester);
      expect(find.text("1 to review"), findsOneWidget);
      expect(find.textContaining("1 unmatched"), findsOneWidget);
      expect(find.byWidgetPredicate((w) =>
          w.key is ValueKey && (w.key as ValueKey).value.toString().startsWith("home-review-card-")),
          findsNothing);
    });

    testWidgets('Review All opens the combined queue', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([MatchingFixture.row(daysAgo(2), -77.77, "NO SUCH SHOP")]);
        await f.run();
      });
      await pumpSection(tester);
      await tapKey(tester, "home-review-queue-open");
      expect(find.byType(ReviewQueuePage), findsOneWidget);
      ReviewQueuePage page = tester.widget(find.byType(ReviewQueuePage));
      expect(page.externalAccountPk, isNull);
    });

    testWidgets('a decision on a card updates the section', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([MatchingFixture.row(daysAgo(4), -9.50, "CAFE LUNA")]);
        await f.cashcaval("coffee", "Breakfast", -9.50, daysAgo(4));
        await f.run();
      });
      await pumpSection(tester);
      expect(find.text("1 to review"), findsOneWidget);
      await tapKey(tester, "review-card-primary");
      expect(find.byKey(const ValueKey("home-review-queue")), findsNothing);
      expect(find.byKey(const ValueKey("home-review-queue-clear")), findsOneWidget);
      await dismissSnackbars(tester);
    });

    testWidgets('holds at text scale 1.5 on a 360 dp screen', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.notify([
          MatchingFixture.row(daysAgo(5), -1523.40, "ZIPRIDE INTERNATIONAL TRIP AMSTERDAM"),
          MatchingFixture.row(daysAgo(3), 60.00, "TUDOR SAVA", kindHint: "transfer"),
        ]);
        await f.cashcaval(
            "taxi", "Taxi home from the airport after the conference", -1523.40, daysAgo(4));
        await f.run();
      });
      await pumpSection(tester, textScale: 1.5, size: const Size(360, 2400));
      expect(find.byKey(const ValueKey("home-review-queue")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the shortcut cards hold at text scale 1.5 on a 360 dp screen', (tester) async {
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () async {
        await f.db.externalAccountsDao.unlinkAccount(f.accountPk);
      });
      await pumpSection(tester, textScale: 1.5, size: const Size(360, 2400));
      expect(find.byKey(const ValueKey("home-review-queue-link")), findsOneWidget);
      expect(tester.getSize(find.byKey(const ValueKey("home-review-queue-link"))).width, lessThanOrEqualTo(360));
      expect(tester.takeException(), isNull);
    });
  });
}
