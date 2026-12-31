import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/homePage/homePageExternalAccounts.dart';
import 'package:budget/pages/homePage/homePageReviewQueue.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:budget/widgets/util/rememberedSpace.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/external_pages_harness.dart' show phoneScreen, pumpExternalApp;
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// The page of an external account and the home sections about them don't move under the user's finger while they load.

Finder key(String value) => find.byKey(ValueKey(value));

/// Where `finder` is in each frame until the queries have ended, null in the frames without it.
Future<List<double?>> places(WidgetTester tester, Finder finder, {required Finder until}) async {
  List<double?> seen = [];
  for (int after = 0; after < 20;) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 16));
    seen.add(finder.evaluate().isEmpty ? null : tester.getTopLeft(finder).dy);
    if (until.evaluate().isNotEmpty) after++;
    if (seen.length > 2000) fail("$until never came");
  }
  return seen;
}

/// Where each of `parts` is below `header` in each frame from now on, by name. A part is missing in the frames without it.
Future<List<Map<String, double>>> partsInEachFrame(
  WidgetTester tester,
  Map<String, Finder> parts, {
  required Finder header,
}) async {
  List<Map<String, double>> seen = [];
  for (int after = 0; after < 20;) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 16));
    seen.add({
      for (var MapEntry(key: name, value: part) in parts.entries)
        if (part.evaluate().isNotEmpty) name: tester.getTopLeft(part).dy - tester.getTopLeft(header).dy,
    });
    if (seen.last.length == parts.length) after++;
    if (seen.length > 2000) fail("Only ${seen.last.keys} came");
  }
  return seen;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  // An account with a statement, a clean slate, and something to review before and after it.
  Future<void> fill(MatchingFixture f) async {
    await f.cashcaval("salary", "Salary", 1250.50, daysAgo(30));
    await f.notify([
      MatchingFixture.row(daysAgo(20), -40, "OLD PARKING"),
      MatchingFixture.row(daysAgo(2), -25, "BOOKNOOK"),
    ]);
    await f.statement([MatchingFixture.row(daysAgo(20), -40, "OLD PARKING")], daysAgo(25), daysAgo(15));
    String slate = await f.db.externalAccountsDao.saveSlate(
      accountPk: f.accountPk,
      type: ExternalBalanceType.reading,
      amount: 1200,
      referenceDate: daysAgo(10),
    );
    await runMatchingForAccount(f.db, f.accountPk, correcting: {slate});
  }

  testWidgets("the sections of an account's page show together, and stay where they are", (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => fill(f));
    String slate = await dbWork(tester, () async =>
        (await f.db.select(f.db.externalBalances).get()).firstWhere((b) => b.cleanSlate && b.amount == 1200).externalBalancePk);
    await pumpExternalApp(
      tester,
      ExternalAccountPage(externalAccountPk: f.accountPk, initialAccount: f.account),
      allWallets: reviewWallets,
      settled: false,
    );
    List<Map<String, double>> frames = await partsInEachFrame(
      tester,
      {
        "balance": key("balance-record"),
        "before the slate": key("slate-before-" + slate),
        "review": key("external-account-review"),
        "transactions": key("external-account-transactions"),
        "sources": key("external-account-add-source"),
        "settings": key("external-account-institution"),
      },
      header: key("external-account-header"),
    );
    // However long loading takes, the first frame with one of them has them all, and none moves after it.
    for (Map<String, double> frame in frames.where((parts) => parts.isNotEmpty)) {
      expect(frame, frames.last);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets("a second visit opens complete, with what lies before the clean slate", (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () => fill(f));
    ReviewStore store = ReviewStore.of(f.db);
    await dbWork(tester, () => store.loadForPage(f.accountPk));
    String slate = stretchSlateOf(store.last(accountPk: f.accountPk)!.queues.single)!;
    expect(isSlateCorrection(correctionKey(slate)), true);
    expect(store.last(accountPk: f.accountPk, beforeSlate: slate), isNotNull);
    Map<String, int> before = {...store.computed};
    await dbWork(tester, () => store.loadForPage(f.accountPk));
    expect(store.computed, before);
  });

  Future<List<double?>> openHome(WidgetTester tester) async {
    ValueNotifier<bool> opened = ValueNotifier(false);
    await pumpExternalApp(
      tester,
      Scaffold(
        body: ValueListenableBuilder<bool>(
          valueListenable: opened,
          builder: (context, open, _) => ListView(
            children: [
              if (open) ...const [HomePageReviewQueue(), HomePageExternalAccounts()],
              const SizedBox(key: ValueKey("below"), height: 40),
            ],
          ),
        ),
      ),
      allWallets: reviewWallets,
    );
    opened.value = true;
    await tester.pump();
    double first = tester.getTopLeft(key("below")).dy;
    return [first, ...await places(tester, key("below"), until: key("home-external-account-link"))];
  }

  testWidgets("what stands below the home sections stays in place from the second start on", (tester) async {
    phoneScreen(tester, width: 360, height: 1600);
    late List<double?> starts;
    for (int start = 0; start < 2; start++) {
      // A database that was just opened has nothing in memory, as after a start of the app.
      MatchingFixture f = await openReviewFixture(tester);
      await dbWork(tester, () => fill(f));
      starts = await openHome(tester);
      expect(starts.last, greaterThan(150));
      // The first start knows nothing yet.
      if (start == 0) expect(starts.first, 0);
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
    }
    expect(starts.toSet(), {starts.last});
  });

  testWidgets("a space holds for the width and the text size that it was measured with", (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    Future<double> height(Widget? child, {double scale = 1}) async {
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: const Size(360, 800), textScaler: TextScaler.linear(scale)),
          child: Column(children: [RememberedSpace(id: "test", child: child)]),
        ),
      ));
      await tester.pump();
      double shown = tester.getSize(find.byType(RememberedSpace)).height;
      await tester.pumpWidget(Container());
      return shown;
    }

    expect(await height(null), 0);
    expect(await height(const SizedBox(height: 120)), 120);
    expect(await height(null), 120);
    expect(await height(null, scale: 1.5), 0);
    // A part that is empty now takes no space the next time.
    expect(await height(const SizedBox.shrink()), 0);
    expect(await height(null), 0);
  });

  testWidgets("a part that is empty while it loads keeps its space until it is filled", (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    double shown() => tester.getSize(find.byType(RememberedSpace)).height;
    Future<void> show(double height) async {
      await tester.pumpWidget(MaterialApp(
        home: Column(children: [
          RememberedSpace.untilFilled(id: "test-filled", margin: null, child: SizedBox(height: height)),
        ]),
      ));
      await tester.pump();
    }

    Future<void> restart() => tester.pumpWidget(Container());

    await show(0);
    expect(shown(), 0);
    await show(200);
    expect(shown(), 200);
    await restart();
    // Empty, then a box without its content, then complete.
    for ((double, double) step in [(0, 200), (30, 200), (200, 200), (230, 230), (120, 120)]) {
      await show(step.$1);
      expect(shown(), step.$2);
    }
    await restart();
    // It has less to show than the last time.
    await show(0);
    await show(90);
    expect(shown(), 120);
    await tester.pump(const Duration(milliseconds: 300));
    expect(shown(), 90);
    await restart();
    // It has nothing to show any more.
    await show(0);
    expect(shown(), 90);
    await tester.pump(const Duration(seconds: 2));
    expect(shown(), 0);
    await restart();
    await show(0);
    expect(shown(), 0);
  });
}
