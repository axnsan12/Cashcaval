import 'package:budget/database/tables.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/widgets/categoryEntry.dart';
import 'package:budget/widgets/transactionEntry/incomeAmountArrow.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/walletEntry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// How amounts and the arrows beside them follow the text size. The text scale is the app's
// Text Size times the system's, so 0.72 is 85 % in both. Data is invented.

const List<double> textScales = [0.72, 0.85, 1.0, 1.3, 1.5];

const IconData arrow = Icons.arrow_drop_down_rounded;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  group('the arrow before an amount', () {
    // Shows `place` once per text scale and returns, for each scale, the icon's size, how far the
    // icon's middle lies before the text's start, and how far it lies below the text's middle, all as
    // fractions of the text's height.
    Future<Map<double, (double, double, double)>> proportions(
        WidgetTester tester, Widget Function() place) async {
      await pumpAndPush(
        tester,
        Scaffold(
          body: Column(
            children: [
              for (double textScale in textScales)
                Builder(
                  builder: (context) => MediaQuery(
                    key: ValueKey(textScale),
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: TextScaler.linear(textScale)),
                    child: place(),
                  ),
                ),
            ],
          ),
        ),
        size: const Size(700, 800),
      );
      await settleIo(tester, until: appears(find.byIcon(arrow)));
      await tester.pump(const Duration(seconds: 3));
      Finder inScale(double textScale, Finder matching) =>
          find.descendant(of: find.byKey(ValueKey(textScale)), matching: matching);
      return {
        for (double textScale in textScales)
          textScale: () {
            Rect text = tester.getRect(inScale(textScale,
                find.byWidgetPredicate((w) => w is Text && (w.data ?? "").startsWith("123.45"))));
            Finder icon = inScale(textScale, find.byIcon(arrow));
            Offset middle = tester.getCenter(icon);
            return (
              tester.getSize(icon).height / text.height,
              (text.left - middle.dx) / text.height,
              (middle.dy - text.center.dy) / text.height,
            );
          }(),
      };
    }

    Map<String, Widget Function()> places = {
      'an account': () => AmountAccount(
            walletWithDetails: WalletWithDetails(
              wallet: reviewWallets.list.first,
              totalSpent: -123.45,
              numberTransactions: 1,
            ),
            textAlign: TextAlign.start,
            fontSize: 17,
          ),
      'a transaction': () => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TransactionEntryAmount(
                transaction: Transaction(
                  transactionPk: "t",
                  name: "Bakery",
                  amount: -123.45,
                  note: "",
                  categoryFk: "food",
                  walletFk: reviewWallets.list.first.walletPk,
                  dateCreated: DateTime(2026, 5, 4),
                  income: false,
                  paid: true,
                  skipPaid: false,
                ),
                showOtherCurrency: false,
                unsetCustomCurrency: false,
              ),
            ],
          ),
      'a total': () => const AmountWithColorAndArrow(
            showIncomeArrow: true,
            totalSpent: -123.45,
            fontSize: 30,
            iconSize: 30,
            iconWidth: 20,
          ),
      'a side of a transfer': () => TransferAccountCard(
            wallet: reviewWallets.list.first,
            signedAmount: -123.45,
            onTap: () {},
            onAmountTap: () {},
          ),
      'a category': () => CategoryEntry(
            category: TransactionCategory(
              categoryPk: "food",
              name: "Food",
              dateCreated: DateTime(2026),
              order: 0,
              income: false,
              archived: false,
            ),
            transactionCount: 1,
            categorySpent: -123.45,
            totalSpent: -123.45,
            onTap: (_, __) {},
            selected: false,
            allSelected: true,
            showIncomeExpenseIcons: true,
          ),
    };
    for (MapEntry<String, Widget Function()> place in places.entries) {
      testWidgets('keeps its proportions to the text of ${place.key}', (tester) async {
        await openReviewFixture(tester);
        Map<double, (double, double, double)> at = await proportions(tester, place.value);
        var (double size, double gap, double drop) = at[1.0]!;
        for (double textScale in textScales) {
          var (double s, double g, double d) = at[textScale]!;
          // Text lays out at whole pixels, which is up to 5 % of a small line.
          expect(s, closeTo(size, size * 0.05), reason: "size at $textScale");
          expect(g, closeTo(gap, 0.05), reason: "gap at $textScale");
          expect(d, closeTo(drop, 0.05), reason: "middle at $textScale");
        }
      });
    }

    testWidgets('keeps its size beside a graph', (tester) async {
      await openReviewFixture(tester);
      await pumpAndPush(
        tester,
        const Scaffold(
          body: Center(
            child: IncomeOutcomeArrow(isIncome: true, iconSize: 28, scaleWithText: false),
          ),
        ),
        textScale: 1.5,
      );
      expect(tester.getSize(find.byIcon(arrow)), const Size(28, 28));
    });
  });
}
