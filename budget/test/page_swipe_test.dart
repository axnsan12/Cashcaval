import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/textInput.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Closing a page with a swipe from the left edge or a drag down, and the touches that must not close it. Android
// takes a touch away from the app when it recognizes its own back gesture, and the app then gets a cancel instead
// of the finger lifting. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  const Offset edge = Offset(5, 500);
  const Offset middle = Offset(200, 500);

  Future<TestGesture> drag(WidgetTester tester, Offset from, Offset by, {TestGesture? finger}) async {
    TestGesture gesture = finger ?? await tester.startGesture(from);
    for (int i = 0; i < 10; i++) {
      await gesture.moveBy(by / 10);
      await tester.pump(const Duration(milliseconds: 16));
    }
    return gesture;
  }

  group("a page", () {
    final Finder page = find.text("Page to close");

    Future<void> open(WidgetTester tester) async {
      phoneScreen(tester, height: 900);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          PageFramework(
            title: "Test",
            dragDownToDismiss: true,
            listWidgets: const [SizedBox(height: 200), Text("Page to close")],
          ),
        ),
      );
      expect(page, findsOneWidget);
    }

    for (var (String name, Offset from, Offset by) in [
      ("swipe back", edge, const Offset(150, 0)),
      ("drag down", middle, const Offset(0, 200)),
    ]) {
      testWidgets("closes with a $name", (tester) async {
        await open(tester);
        TestGesture finger = await drag(tester, from, by);
        expect(isSwipingToDismissPageDown.value, isTrue);
        await finger.up();
        await settle(tester);
        expect(page, findsNothing);
        expect(isSwipingToDismissPageDown.value, isFalse);
      });

      testWidgets("stays after a cancelled $name and a tap", (tester) async {
        await open(tester);
        TestGesture finger = await drag(tester, from, by);
        await finger.cancel();
        expect(isSwipingToDismissPageDown.value, isFalse);
        await settle(tester);
        await tester.tapAt(middle);
        await settle(tester);
        expect(page, findsOneWidget);
        // The page is back in its place.
        await tester.pump(const Duration(seconds: 2));
        double top = tester.getTopLeft(page).dy;
        await tester.pump(const Duration(seconds: 2));
        expect(tester.getTopLeft(page).dy, top);

        // The next swipe closes it as usual.
        await (await drag(tester, from, by)).up();
        await settle(tester);
        expect(page, findsNothing);
      });

      testWidgets("stays when two fingers only make it together: $name", (tester) async {
        await open(tester);
        TestGesture first = await drag(tester, from, by * 0.5);
        TestGesture second = await drag(tester, from + const Offset(0, 60), by * 0.5);
        await first.up();
        await second.up();
        await settle(tester);
        expect(page, findsOneWidget);
      });

      testWidgets("stays when two fingers move at the same time: $name", (tester) async {
        await open(tester);
        TestGesture first = await tester.startGesture(from);
        TestGesture second = await tester.startGesture(from + const Offset(0, 60));
        // Neither finger moves far enough alone.
        for (int i = 0; i < 10; i++) {
          await first.moveBy(by / 20);
          await second.moveBy(by / 20);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await second.up();
        await first.up();
        await settle(tester);
        expect(page, findsOneWidget);
      });

      testWidgets("stays when another finger lifts after the $name", (tester) async {
        await open(tester);
        TestGesture first = await drag(tester, from, by);
        TestGesture second = await tester.startGesture(const Offset(300, 700));
        await second.up();
        await first.up();
        await settle(tester);
        expect(page, findsOneWidget);
      });
    }

    testWidgets("leaves a swipe in Android's own edge to Android", (tester) async {
      await open(tester);
      tester.view.systemGestureInsets = const FakeViewPadding(left: 24, right: 24);
      // A fast swipe can end before Android cancels it, and Android goes back for it as well.
      await (await drag(tester, edge, const Offset(150, 0))).up();
      await settle(tester);
      expect(page, findsOneWidget);
      // Android takes only sideways swipes there, so a drag down still belongs to the page.
      await (await drag(tester, edge, const Offset(0, 200))).up();
      await settle(tester);
      expect(page, findsNothing);
    });
  });

  group("the transaction editor", () {
    final Finder question = find.text("Discard Changes?");

    // Opens a transaction and changes its title.
    Future<void> openChanged(WidgetTester tester) async {
      phoneScreen(tester, height: 900);
      FinanceDatabase db = await openTestDatabase(tester);
      Transaction lunch = await dbRun(tester, () async {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value("lunch"),
              name: "Lunch",
              amount: -25,
              note: "",
              categoryFk: "food",
              walletFk: Value("card"),
              dateCreated: Value(DateTime(2026, 3, 1, 12)),
              paid: Value(true),
            ));
        return db.getTransactionFromPk("lunch");
      });
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          AddTransactionPage(
            transaction: lunch,
            routesToPopAfterDelete: RoutesToPopAfterDelete.One,
          ),
        ),
      );
      Finder title = find.byWidgetPredicate(
          (widget) => widget is TextInput && widget.labelText == "title-placeholder".tr());
      await tester.enterText(
          find.descendant(of: title, matching: find.byType(EditableText)), "Dinner");
      await settle(tester);
    }

    testWidgets("doesn't ask after the swipe that closes the keyboard", (tester) async {
      await openChanged(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      TestGesture finger = await drag(tester, edge, const Offset(150, 0));
      await finger.cancel();
      tester.view.viewInsets = FakeViewPadding.zero;
      await settle(tester);
      expect(question, findsNothing);
      await tester.tap(find.text("Edit Transaction").first, warnIfMissed: false);
      await settle(tester);
      expect(question, findsNothing);
      expect(find.byType(AddTransactionPage), findsOneWidget);
    });

    for (var (String name, Offset from, Offset by) in [
      ("swipe back", edge, const Offset(150, 0)),
      ("drag down", middle, const Offset(0, 200)),
    ]) {
      testWidgets("asks once on a $name", (tester) async {
        await openChanged(tester);
        await (await drag(tester, from, by)).up();
        await settle(tester);
        expect(question, findsOneWidget);
        await tester.tap(find.text("Cancel"));
        await settle(tester);
        await tester.tap(find.text("Edit Transaction").first, warnIfMissed: false);
        await settle(tester);
        expect(question, findsNothing);
        expect(find.byType(AddTransactionPage), findsOneWidget);
      });
    }
  });
}
