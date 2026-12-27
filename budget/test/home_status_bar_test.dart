import 'package:budget/database/tables.dart';
import 'package:budget/pages/homePage/homePage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Home has no app bar, so a band in the page's colour covers the status bar once it is scrolled. Data is
// invented.

const double statusBar = 30;

final Finder band = find.byKey(const ValueKey("home-status-bar-band"));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card", "hasOnboarded": true});
    // Only the list of transactions, which is long enough to scroll.
    for (String key in [...appStateSettings.keys]) {
      if (key.startsWith("show") && appStateSettings[key] == true) {
        appStateSettings[key] = false;
      }
    }
    appStateSettings["showTransactionsList"] = true;
  });

  Future<void> openHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 731);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(top: statusBar);
    tester.view.padding = const FakeViewPadding(top: statusBar);
    addTearDown(tester.view.reset);
    FinanceDatabase db = await openTestDatabase(tester);
    DateTime now = DateTime.now();
    await dbRun(tester, () async {
      for (int i = 0; i < 30; i++) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              name: "Row $i",
              amount: -10.0 - i,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              paid: const Value(true),
              dateCreated: Value(DateTime(now.year, now.month, now.day)),
            ));
      }
    });
    await pumpExternalApp(tester, const HomePage());
    await settle(tester);
  }

  // Returns the colour of the band.
  Color colorOf(WidgetTester tester) => (tester
          .widget<DecoratedBox>(
              find.descendant(of: band, matching: find.byType(DecoratedBox)))
          .decoration as BoxDecoration)
      .color!;

  testWidgets("a band covers the status bar while Home is scrolled",
      (tester) async {
    await openHome(tester);
    expect(tester.getRect(band), const Rect.fromLTRB(0, 0, 360, statusBar));
    expect(colorOf(tester).a, 0);

    await tester.dragFrom(const Offset(180, 600), const Offset(0, -300));
    await settle(tester);
    expect(tester.getRect(find.text("Row 29")).top, lessThan(731));
    expect(
        colorOf(tester),
        Theme.of(tester.element(find.byType(HomePage)))
            .scaffoldBackgroundColor);

    await tester.dragFrom(const Offset(180, 300), const Offset(0, 500));
    await settle(tester);
    expect(colorOf(tester).a, 0);
  });

  testWidgets("scrolling on builds nothing again", (tester) async {
    await openHome(tester);
    await tester.dragFrom(const Offset(180, 600), const Offset(0, -200));
    await settle(tester);
    int builds = 0;
    RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      bool inBand = element.widget.key == const ValueKey("home-status-bar-band");
      element.visitAncestorElements((parent) {
        inBand |= parent.widget.key == const ValueKey("home-status-bar-band");
        return !inBand;
      });
      if (inBand) builds++;
    };
    TestGesture finger = await tester.startGesture(const Offset(180, 600));
    for (int i = 0; i < 10; i++) {
      await finger.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await finger.up();
    await settle(tester);
    debugOnRebuildDirtyWidget = previous;
    expect(builds, 0);
  });
}
