import 'package:budget/database/tables.dart';
import 'package:budget/pages/homePage/homePageWalletList.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryEntry.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/incomeAmountArrow.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryAmount.dart';
import 'package:budget/widgets/walletEntry.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// How amounts and the arrows and names beside them follow the text size. The text scale is the app's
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

  // Returns the width a name needs to stay readable: its own, or four times its font size.
  double readableWidth(String name, double fontSize, FontWeight weight, double textScale) {
    TextPainter whole = TextPainter(
      text: TextSpan(
        text: name,
        style: TextStyle(fontSize: fontSize, fontWeight: weight, fontFamily: textFontFamily()),
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.linear(textScale),
    )..layout();
    double width = whole.width;
    whole.dispose();
    return width < 4 * fontSize * textScale ? width : 4 * fontSize * textScale;
  }

  for (double textScale in textScales) {
    testWidgets('a category keeps its name beside a long amount at text scale $textScale',
        (tester) async {
      await openReviewFixture(tester);
      Widget entry(String pk, String name, double spent, {double? limit}) => CategoryEntry(
            key: ValueKey(pk),
            category: TransactionCategory(
              categoryPk: pk,
              name: name,
              dateCreated: DateTime(2026),
              order: 0,
              income: false,
              archived: false,
            ),
            transactionCount: 1,
            categorySpent: spent,
            totalSpent: 20000,
            onTap: (_, __) {},
            selected: false,
            allSelected: true,
            showIncomeExpenseIcons: limit == null,
            isAbsoluteSpendingLimit: true,
            budgetLimit: 50000,
            categoryBudgetLimit: limit == null
                ? null
                : CategoryBudgetLimit(
                    categoryLimitPk: "limit",
                    categoryFk: pk,
                    budgetFk: "budget",
                    amount: limit,
                    walletFk: reviewWallets.list.first.walletPk,
                  ),
          );
      const Map<String, String> names = {
        "long": "Entertainment and Hobbies",
        "short": "Food",
        "limit": "Household",
      };
      await pumpAndPush(
        tester,
        Scaffold(
          body: ListView(children: [
            entry("long", names["long"]!, -12345.67),
            entry("short", names["short"]!, -98.5),
            entry("limit", names["limit"]!, 12345.67, limit: 25000),
          ]),
        ),
        textScale: textScale,
        size: const Size(360, 900),
      );
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
      Finder inEntry(String pk, Finder matching) =>
          find.descendant(of: find.byKey(ValueKey(pk)), matching: matching);
      Rect amountOf(String pk) => tester.getRect(inEntry(
          pk,
          find.byWidgetPredicate(
              (w) => w is Text && RegExp(r"^(12,345\.67|98\.5)").hasMatch(w.data ?? ""))));
      for (MapEntry<String, String> name in names.entries) {
        Rect text = tester.getRect(inEntry(name.key, find.text(name.value)));
        expect(text.width,
            greaterThanOrEqualTo(readableWidth(name.value, 17, FontWeight.normal, textScale) - 0.5),
            reason: name.key);
        expect(text.deflate(1).overlaps(amountOf(name.key).deflate(1)), isFalse, reason: name.key);
        expect(amountOf(name.key).right, lessThanOrEqualTo(360 - 25 + 0.5), reason: name.key);
      }
      // Without a limit, amounts end at the same edge, on one line or two.
      expect(amountOf("long").right, closeTo(amountOf("short").right, 0.5));
      double lineOf(String pk) =>
          amountOf(pk).center.dy - tester.getCenter(inEntry(pk, find.text(names[pk]!))).dy;
      if (textScale <= 1.3) expect(lineOf("short"), closeTo(0, 2));
      // Five digits share the line of the name at the normal text size.
      if (textScale <= 1) expect(lineOf("long"), closeTo(0, 2));
    });
  }

  for (double textScale in textScales) {
    testWidgets("a category's share stays apart from its count at text scale $textScale",
        (tester) async {
      await openReviewFixture(tester);
      await pumpAndPush(
        tester,
        Scaffold(
          body: ListView(children: [
            CategoryEntry(
              category: TransactionCategory(
                categoryPk: "food",
                name: "Food",
                dateCreated: DateTime(2026),
                order: 0,
                income: false,
                archived: false,
              ),
              transactionCount: 1,
              categorySpent: -98.5,
              totalSpent: -98.5,
              onTap: (_, __) {},
              selected: false,
              allSelected: true,
              showIncomeExpenseIcons: true,
              getPercentageAfterText: (_) => "of outgoing",
            ),
          ]),
        ),
        textScale: textScale,
        size: const Size(360, 900),
      );
      expect(tester.takeException(), isNull);
      Finder share = find.text("100% of outgoing");
      Rect count = tester.getRect(find.text("1 transaction"));
      expect(count.left - tester.getRect(share).right, greaterThanOrEqualTo(9.5));
      expect(count.top, closeTo(tester.getRect(share).top, 0.5));
      // The whole share shows, on a second line when it doesn't fit on one.
      RenderParagraph paragraph = tester.renderObject(
          find.descendant(of: share, matching: find.byType(RichText)));
      expect(paragraph.didExceedMaxLines, isFalse);
    });
  }

  group('the Accounts List', () {
    const Map<String, String> names = {
      "card": "Northbank Everyday Account",
      "cash": "Cash",
      "savings": "Meridian Savings",
    };

    Finder markOf(String walletPk) => find.byKey(ValueKey("balance-mismatch-mark-" + walletPk));

    // Records the balance the bank gave some minutes ago. The latest reading counts, and readings are
    // stored to the second, so two readings of one account need different minutes.
    Future<void> readBank(MatchingFixture f, String accountPk, double balance,
            {int minutesAgo = 5}) =>
        f.db.externalAccountsDao.saveReading(
          accountPk: accountPk,
          amount: balance,
          referenceDate: DateTime.now().subtract(Duration(minutes: minutesAgo)),
        );

    // Shows the list on a 360 dp wide screen, with a balance per account. With `marks`, the bank's
    // balance of every account differs, so each row shows the warning mark.
    Future<MatchingFixture> pumpList(
      WidgetTester tester,
      double textScale,
      Map<String, double> balances, {
      Map<String, dynamic> settings = const {},
      double width = 360,
      bool marks = false,
    }) async {
      MatchingFixture f = await openReviewFixture(tester);
      appStateSettings.addAll(settings);
      await dbWork(tester, () async {
        for (MapEntry<String, double> balance in balances.entries) {
          await (f.db.update(f.db.wallets)..where((w) => w.walletPk.equals(balance.key)))
              .write(WalletsCompanion(
            name: Value(names[balance.key]!),
            homePageWidgetDisplay: const Value([HomePageWidgetDisplay.WalletList]),
          ));
          await f.cashcaval(balance.key, "Salary", balance.value, daysAgo(3), wallet: balance.key);
          if (!marks) continue;
          String accountPk = balance.key == "card"
              ? f.accountPk
              : (await f.db.externalAccountsDao.createAccount(
                  walletPk: balance.key,
                  currency: "ron",
                  name: names[balance.key]!,
                  kind: ExternalAccountKind.bankAccount,
                  matchFrom: daysAgo(60),
                ))
                  .externalAccountPk;
          await readBank(f, accountPk, balance.value - 50);
        }
      });
      await pumpAndPush(
        tester,
        Scaffold(
          body: ListView(children: [
            ListenableProvider<SelectedWalletPk>.value(
              value: SelectedWalletPk(selectedWalletPk: "cash"),
              child: HomePageWalletList(),
            ),
          ]),
        ),
        textScale: textScale,
        size: Size(width, 900),
      );
      await settleIo(tester,
          until: () async =>
              find.byType(WalletEntryRow).evaluate().length == balances.length &&
              (!marks || balances.keys.every((pk) => markOf(pk).evaluate().isNotEmpty)));
      return f;
    }

    Finder rowOf(String walletPk) => find.byWidgetPredicate(
        (w) => w is WalletEntryRow && w.walletWithDetails.wallet.walletPk == walletPk);
    Rect nameOf(WidgetTester tester, String walletPk) => tester.getRect(find.descendant(
        of: rowOf(walletPk),
        matching: find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains(names[walletPk]!))));
    Rect amountOf(WidgetTester tester, String walletPk) => tester.getRect(
        find.descendant(of: rowOf(walletPk), matching: find.byType(AmountAccount)));

    for (double textScale in textScales) {
      testWidgets('keeps the names beside long balances at text scale $textScale', (tester) async {
        await pumpList(tester, textScale, {
          "card": -1234567.89,
          "cash": 98.5,
          "savings": 23456789.01,
        });
        await tester.pump(const Duration(seconds: 3));
        expect(tester.takeException(), isNull);
        Rect list = tester.getRect(find.byType(HomePageWalletList));
        for (String pk in names.keys) {
          Rect name = nameOf(tester, pk);
          Rect amount = amountOf(tester, pk);
          double needed = readableWidth(names[pk]!, 18, FontWeight.bold, textScale);
          expect(name.width, greaterThanOrEqualTo(needed - 0.5), reason: pk);
          // TextFont draws some fonts slightly below their line.
          expect(name.deflate(1).overlaps(amount.deflate(1)), isFalse, reason: pk);
          expect(amount.right, lessThanOrEqualTo(list.right - 13), reason: pk);
          expect(amount.left, greaterThanOrEqualTo(list.left + 13), reason: pk);
          // Every amount ends at the same edge, on one line or two.
          expect(amount.right, closeTo(amountOf(tester, "cash").right, 0.5), reason: pk);
        }
        // A short name and balance stay on one line.
        expect(nameOf(tester, "cash").center.dy,
            closeTo(amountOf(tester, "cash").center.dy, 1.5));
      });
    }

    // Each of these leaves some name too little room only because of the mark, or fits on one line with
    // it.
    const List<Map<String, double>> markedBalances = [
      {"card": 1234567.89, "cash": 12345.67, "savings": 98.5},
      {"card": 12345.67, "cash": 1234.5, "savings": 123456.78},
    ];
    for (double textScale in [...textScales, 2.0]) {
      for (Map<String, double> balances in markedBalances) {
        testWidgets(
            'keeps the names beside a warning mark at text scale $textScale, ${balances["card"]}',
            (tester) async {
          await pumpList(tester, textScale, balances, marks: true);
          await tester.pump(const Duration(seconds: 3));
          expect(tester.takeException(), isNull);
          Rect list = tester.getRect(find.byType(HomePageWalletList));
          for (String pk in names.keys) {
            Rect name = nameOf(tester, pk);
            Rect mark = tester.getRect(markOf(pk));
            Rect amount = amountOf(tester, pk);
            double needed = readableWidth(names[pk]!, 18, FontWeight.bold, textScale);
            expect(name.width, greaterThanOrEqualTo(needed - 0.5), reason: pk);
            // The mark stands on the amount's line, before it.
            expect(mark.center.dy, closeTo(amount.center.dy, 3 * textScale), reason: pk);
            expect(mark.right, lessThan(amount.left), reason: pk);
            expect(name.deflate(1).overlaps(mark.deflate(1)), isFalse, reason: pk);
            expect(mark.left, greaterThanOrEqualTo(list.left + 13), reason: pk);
            expect(amount.right, closeTo(amountOf(tester, "cash").right, 0.5), reason: pk);
          }
        });
      }
    }

    testWidgets('gives the mark room when the balance starts to differ, and takes it back',
        (tester) async {
      MatchingFixture f = await pumpList(tester, 1, {"cash": 98.5, "card": 1234567.89});
      bool onOneLine() =>
          (nameOf(tester, "card").center.dy - amountOf(tester, "card").center.dy).abs() < 2;
      // Without a balance, the account has the clock of a due check.
      expect(find.byKey(const ValueKey("balance-due-mark-card")), findsOneWidget);
      expect(onOneLine(), isFalse);
      await dbWorkBehind(tester, () => f.db.externalAccountsDao.setCheckDays(f.accountPk, 0));
      await settleIo(tester, until: disappears(find.byKey(const ValueKey("balance-due-mark-card"))));
      await tester.pump(const Duration(seconds: 3));
      Finder number = find.descendant(of: rowOf("card"), matching: find.byType(CountNumber));
      State counted = tester.state(number);
      expect(onOneLine(), isTrue);

      await dbWork(tester, () => readBank(f, f.accountPk, 1234500));
      await settleIo(tester, until: appears(markOf("card")));
      expect(onOneLine(), isFalse);
      // The amount stays as it is instead of counting up again.
      expect(tester.state(number), same(counted));

      await dbWork(tester, () => readBank(f, f.accountPk, 1234567.89, minutesAgo: 1));
      await settleIo(tester, until: disappears(markOf("card")));
      expect(onOneLine(), isTrue);
      expect(tester.state(number), same(counted));
    });

    testWidgets('puts only a balance that needs it on a line of its own', (tester) async {
      await pumpList(tester, 1.3, {"card": -1234567.89, "cash": 98.5});
      await tester.pump(const Duration(seconds: 3));
      expect(amountOf(tester, "card").top, greaterThanOrEqualTo(nameOf(tester, "card").bottom - 1));
      expect(tester.getSize(rowOf("card")).height, greaterThan(tester.getSize(rowOf("cash")).height));
    });

    testWidgets('keeps the height of a row while its balance counts up', (tester) async {
      await pumpList(tester, 1.3, {"card": -1234567.89});
      Set<double> heights = {};
      for (int i = 0; i < 30; i++) {
        heights.add(tester.getSize(rowOf("card")).height);
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(heights, hasLength(1));
    });

    testWidgets('shrinks a balance that is wider than the row', (tester) async {
      await pumpList(tester, 1.5, {"card": -123456789012.34}, width: 320);
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull);
      Rect list = tester.getRect(find.byType(HomePageWalletList));
      Rect amount = amountOf(tester, "card");
      expect(amount.left, greaterThanOrEqualTo(list.left + 13 + 18 - 0.5));
      expect(amount.right, lessThanOrEqualTo(list.right - 13 - 18 + 0.5));
    });
  });
}
