import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/scrollButtons.dart';
import 'package:budget/widgets/transactionEntries.dart' show FutureTransactionsDivider;
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/large_data_harness.dart';
import 'helpers/settle_io.dart';

// The arrows of Search go through thousands of transactions, with receipts, transfers, headings and future rows, and
// build only a few rows in each frame.

/// The rows that one frame may build when it goes straight to an end: those around the screen, in days that come whole.
const int _mostWithoutAnimations = 60;

void main() {
  useLargeData();

  for (bool collapsed in [false, true]) {
    for (AppAnimations animations in [AppAnimations.all, AppAnimations.minimal]) {
      testWidgets(
          "Search gets to both ends with ${animations.name} animations and ${collapsed ? "collapsed" : "open"} future rows",
          (tester) async {
        appStateSettings["appAnimations"] = animations.index;
        BuildContext context = await pumpLargeApp(tester);
        await settle(tester);
        await tester.runAsync(() async {
          pushRoute(context, const TransactionsSearchPage());
          await pumpEventQueue();
        });
        await settle(tester, rounds: 12, step: const Duration(milliseconds: 400));
        if (collapsed) {
          await tester.tap(find.byType(FutureTransactionsDivider));
          await settle(tester);
        }
        ScrollPosition position = tester
            .state<ScrollableState>(
              find.descendant(of: find.byType(PageFramework).last, matching: find.byType(Scrollable)).first,
            )
            .position;
        for (int i = 0; i < 2; i++) {
          await tester.dragFrom(const Offset(120, 650), const Offset(0, -450));
          await settle(tester);
        }
        expect(position.maxScrollExtent, greaterThan(50000));

        int built = 0;
        RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          if (!builtOnce && element.widget is TransactionEntry) built++;
        };
        try {
          for (bool up in [false, true]) {
            Finder arrow =
                find.descendant(of: find.byType(ScrollToEdgesButton), matching: find.byType(Icon)).at(up ? 0 : 1);
            await tester.tap(arrow);
            int most = 0, frames = 0;
            do {
              built = 0;
              await tester.pump(const Duration(milliseconds: 16));
              if (built > most) most = built;
              expect(++frames, lessThan(200));
            } while (position.isScrollingNotifier.value);
            // A receipt or a transfer builds several rows at once.
            expect(most, lessThanOrEqualTo(animations == AppAnimations.all ? 12 : _mostWithoutAnimations));
            expect(position.pixels, up ? 0 : position.maxScrollExtent);
            expect(find.textContaining("Total cash flow").hitTestable(), up ? findsNothing : findsOneWidget);
            expect(find.byType(TransactionEntry).hitTestable(), findsWidgets);
          }
          expect(find.byType(FutureTransactionsDivider), findsOneWidget);
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
        await tester.pumpWidget(Container());
        await settle(tester, rounds: 5, step: const Duration(seconds: 5));
      });
    }
  }
}
