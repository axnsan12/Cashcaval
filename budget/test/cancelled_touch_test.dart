import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/pullDownToRefreshSync.dart';
import 'package:budget/widgets/transactionEntry/swipeToSelectTransactions.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// Android can take a touch away from the app in the middle of a drag, such as for its back gesture or to open the
// notifications. The app then gets a cancel instead of the finger lifting, and the drag must leave nothing behind.
// page_swipe_test.dart covers the drags that close a page.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"hasSignedIn": true, "backupSync": true}));

  Future<void> cancelledDrag(WidgetTester tester, Offset from, double down) async {
    TestGesture finger = await tester.startGesture(from);
    for (int i = 0; i < 10; i++) {
      await finger.moveBy(Offset(0, down / 10));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await finger.cancel();
  }

  testWidgets("a snackbar still times out", (tester) async {
    GlobalKey<GlobalSnackbarState> key = GlobalKey();
    await tester.pumpWidget(cashcavalTestApp(
        SizedBox(height: 500, child: GlobalSnackbar(key: key))));
    key.currentState!.post(SnackbarMessage(title: "Saved"));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    Finder message = find.text("Saved");
    expect(tester.getTopLeft(message).dy, greaterThan(0));

    await cancelledDrag(tester, tester.getCenter(message), 30);
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(tester.getTopLeft(message).dy, lessThan(0));
  });

  testWidgets("selecting transactions by swiping ends", (tester) async {
    addTearDown(() => selectingTransactionsActive = 0);
    await tester.pumpWidget(cashcavalTestApp(const SwipeToSelectTransactions(
      listID: "test",
      child: ColoredBox(color: Colors.white, child: SizedBox(height: 300, width: 300)),
    )));
    TestGesture finger = await tester.startGesture(const Offset(100, 100));
    // A long press on a transaction starts the selection.
    selectingTransactionsActive = 1;
    await finger.cancel();
    expect(selectingTransactionsActive, 0);
  });

  testWidgets("pulling down to sync goes back", (tester) async {
    googleUser = GoogleUser(email: "someone@example.com");
    addTearDown(() => googleUser = null);
    ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PullDownToRefreshSync(
          scrollController: controller,
          child: ListView(controller: controller, children: const [Text("First row")]),
        ),
      ),
    ));
    Finder row = find.text("First row");
    double top = tester.getTopLeft(row).dy;
    TestGesture finger = await tester.startGesture(const Offset(100, 200));
    for (int i = 0; i < 10; i++) {
      await finger.moveBy(const Offset(0, 8));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.getTopLeft(row).dy, greaterThan(top));
    await finger.cancel();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.getTopLeft(row).dy, top);
  });
}
