import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/balanceLineRow.dart';
import 'package:budget/pages/external/deleteExternalSheet.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show ExternalAccountCard;
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/shownBalancePage.dart';
import 'package:budget/pages/homePage/homePageExternalAccounts.dart' show HomeExternalAccountCard;
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart' show ReviewQueue;
import 'package:budget/struct/external/slateKeys.dart' show firstSlateKey;
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceNumbersCard.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont, textFontCapOffset;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/filter_chips.dart';
import 'helpers/check_input.dart';
import 'helpers/slate_fixture.dart';
import 'helpers/statement_harness.dart';
import 'helpers/text_baseline.dart';
import 'helpers/widget_harness.dart' show loadAppFonts;

// The balance card (EA-48, EA-55, EA-59), the balance lines in the list of external transactions (EA-49)
// and their sheet (EA-50), on the card of Example 10 (docs/features/external-accounts.md §7.9.8): an app
// that shows the available credit on a 5,000.00 limit. Data is invented.

// A review queue with rows to review, for a card that shows only how many.
class RowsToReview extends Fake implements ReviewQueue {
  @override
  int get badgeCount => 3;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late ExternalAccount account;

  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  DateTime daysAgo(int days, [int hour = 0, int minute = 0]) {
    DateTime now = DateTime.now();
    return DateTime(now.year, now.month, now.day - days, hour, minute);
  }

  Finder byKey(String key) => find.byKey(ValueKey(key));
  Finder textOf(String key, String text) =>
      find.descendant(of: byKey(key), matching: find.textContaining(text));

  group("the card", () {
    // The numbers of one state: the reading's value in the app, what the bank and the user added, and
    // when.
    BalanceCheckData dataOf({
      double? shown = 3715.40,
      DateTime? readAt,
      List<ExternalRowInput> externals = const [],
      List<CashcavalRowInput> cashcaval = const [],
      ExternalShownBalanceMode mode = ExternalShownBalanceMode.availableCredit,
      List<BalanceRowInput> earlier = const [],
    }) {
      return BalanceCheckData(
        account: account,
        input: BalanceCheckInput(
          shown: ShownBalance(
            mode: mode,
            appliesTo: cardOffsetAppliesTo,
            includesPendingSetting: true,
            offsets: [BalanceOffsetInput(DateTime(2026, 1, 1), 5000)],
          ),
          balances: [
            startOn(daysAgo(30)),
            ...earlier,
            if (shown != null)
              BalanceRowInput(
                key: "reading",
                type: ExternalBalanceType.reading,
                amount: shown,
                referenceDate: readAt ?? DateTime.now().subtract(const Duration(minutes: 40)),
                enteredByUser: true,
              ),
          ],
          externals: externals,
          cashcaval: cashcaval,
        ),
        now: DateTime.now(),
        linkState: AccountLinkState(
          account: account,
          transactions: const {},
          matches: const {},
          decisions: const {},
          links: const {},
          postingDelay: 5,
          posting: const {},
        ),
        balanceRows: const {},
        statementImports: const {},
        entryNames: const {},
        sourceKinds: const {},
        offsets: const [],
      );
    }

    CashcavalRowInput entry(String key, double amount, DateTime date) =>
        CashcavalRowInput(key: key, entryKey: "t:$key", amount: amount, date: date);
    ExternalRowInput row(String key, double amount, DateTime date, {String? link}) =>
        ExternalRowInput(key: key, amount: amount, eventDate: date, timeKnown: true, linkKey: link);

    Color outline(WidgetTester tester) {
      Container box = tester.widget(byKey("balance-card-outline"));
      return ((box.decoration as BoxDecoration).border as Border).top.color;
    }

    Color? colorOf(WidgetTester tester, String key) =>
        (tester.widget(byKey(key)) as dynamic).textColor as Color?;

    for (double scale in [1.0, 1.5]) {
      testWidgets("shows every state at text scale $scale", (tester) async {
        phoneScreen(tester, width: 360);
        (db, account) = await openStatementDatabase(tester);
        DateTime recent = DateTime.now().subtract(const Duration(minutes: 10));
        late BuildContext context;
        Future<void> show(BalanceCheckData data) async {
          await tester.pumpWidget(Container());
          await pumpAndOpen(
            tester,
            (c) => pushRoute(
              c,
              Scaffold(
                body: SingleChildScrollView(
                  child: Builder(builder: (inner) {
                    context = inner;
                    return BalanceNumbersCard(data: data, onRecordBalance: () {});
                  }),
                ),
              ),
            ),
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
          // The icon and the amounts keep their columns in every state.
          List<double> rights = [
            for (String key in ["balance-card-account", "balance-card-transactions"])
              tester.getTopRight(byKey(key)).dx,
          ];
          expect(rights[0], closeTo(rights[1], 0.5));
          expect(tester.getTopLeft(byKey("balance-card-account-name")).dx,
              closeTo(tester.getTopLeft(find.text("Transactions ±")).dx, 0.5));
        }

        CashcavalRowInput right = entry("a", -1284.60, daysAgo(3, 12));
        double middle(Finder f) => tester.getRect(f).center.dy;

        // Everything matches. The Cashcaval account goes by its name, next to its circle.
        await show(dataOf(cashcaval: [right]));
        expect(textOf("balance-card-account-name", "Card"), findsOneWidget);
        expect(find.byType(Image), findsNothing);
        // The middle of the capitals is level with the middle of the icon, in each row.
        double drop = textFontCapOffset(context, 15);
        expect(middle(byKey("balance-card-account-name")) + drop,
            closeTo(middle(find.byType(AccountColorDot)), 0.3));
        Finder scales = find.byWidgetPredicate(
            (w) => w is Icon && (w.icon == Icons.balance_outlined || w.icon == Icons.balance_rounded));
        expect(middle(byKey("balance-card-transactions")) + drop, closeTo(middle(scales), 0.3));
        // The bank icon belongs to Expected balance and "in bank app" together.
        Finder bank = find.byWidgetPredicate((w) =>
            w is Icon &&
            (w.icon == Icons.account_balance_outlined || w.icon == Icons.account_balance_rounded));
        double top = tester.getTopLeft(byKey("balance-card-expected")).dy;
        double bottom = tester.getBottomLeft(byKey("balance-card-in-app")).dy;
        expect((top + bottom) / 2 + drop, closeTo(middle(bank), 0.3));
        expect(textOf("balance-card-result", "Balance matches"), findsOneWidget);
        expect(outline(tester), getColor(context, "incomeAmount"));
        expect(textOf("balance-card-in-app", "3,715.40"), findsOneWidget);
        expect(colorOf(tester, "balance-card-account"), isNull);
        expect(byKey("balance-card-since"), findsNothing);

        // Only the Cashcaval account is off.
        await show(dataOf(cashcaval: [entry("a", -1272.10, daysAgo(3, 12))]));
        expect(textOf("balance-card-account", "≠ "), findsOneWidget);
        expect(colorOf(tester, "balance-card-account"), balanceAmber(context));
        expect(colorOf(tester, "balance-card-transactions"), isNull);
        expect(textOf("balance-card-difference", "12.50"), findsOneWidget);
        expect(outline(tester), balanceAmber(context));

        // Only the external transactions are off.
        await show(dataOf(
          cashcaval: [right],
          earlier: [
            BalanceRowInput(
              key: "before",
              type: ExternalBalanceType.reading,
              amount: 3724.90,
              referenceDate: daysAgo(3, 20),
              enteredByUser: true,
            ),
          ],
          externals: [row("x1", -9.5, daysAgo(2, 8)), row("x2", -9.5, daysAgo(2, 9))],
        ));
        expect(textOf("balance-card-transactions", "≠ "), findsOneWidget);
        expect(textOf("balance-card-transactions", "1,294.10"), findsOneWidget);
        expect(colorOf(tester, "balance-card-account"), isNull);
        // The account matches, so the result is about the transactions: 1,294.10 instead of 1,284.60.
        expect(textOf("balance-card-result", "Transactions difference"), findsOneWidget);
        expect(textOf("balance-card-difference", "9.50"), findsOneWidget);
        expect(colorOf(tester, "balance-card-difference"), balanceAmber(context));
        expect(find.text("Balance matches"), findsNothing);
        expect(outline(tester), balanceAmber(context));

        // Two payments since the balance.
        await show(dataOf(
          cashcaval: [right, entry("b", -20, recent), entry("c", -16.30, recent)],
          externals: [row("x1", -20, recent, link: "t:b"), row("x2", -16.30, recent, link: "t:c")],
        ));
        expect(textOf("balance-card-expected", "1,320.90"), findsOneWidget);
        expect(textOf("balance-card-in-app", "3,679.10"), findsOneWidget);
        expect(textOf("balance-card-since", "1,284.60 RON + 2 transactions"), findsOneWidget);
        expect(outline(tester), getColor(context, "incomeAmount"));

        // The user entered a payment that no source reported yet.
        await show(dataOf(cashcaval: [right, entry("b", -9.50, recent)]));
        expect(textOf("balance-card-result", "Difference"), findsOneWidget);
        expect(textOf("balance-card-waiting", "1 newer transaction"), findsOneWidget);
        expect(outline(tester), isNot(balanceAmber(context)));
        expect(outline(tester), isNot(getColor(context, "incomeAmount")));

        // An old balance, of an app that shows the balance itself.
        await show(dataOf(
          shown: 6404.50,
          readAt: daysAgo(9, 18, 20),
          mode: ExternalShownBalanceMode.balance,
          cashcaval: [entry("a", 6404.50, daysAgo(12))],
        ));
        expect(byKey("balance-card-in-app"), findsNothing);
        expect(colorOf(tester, "balance-card-date"), balanceAmber(context));

        // No balance yet.
        await show(dataOf(shown: null, cashcaval: [entry("a", 6404.50, daysAgo(12))]));
        expect(textOf("balance-card-result", "No balance yet"), findsOneWidget);
        expect(textOf("balance-card-account", "≠"), findsNothing);
      });

      testWidgets("the date stands on the baseline of its label at text scale $scale",
          (tester) async {
        (db, account) = await openStatementDatabase(tester);
        Future<void> show(double width, DateTime readAt) async {
          phoneScreen(tester, width: width);
          await tester.pumpWidget(Container());
          await pumpAndOpen(
            tester,
            (c) => pushRoute(
              c,
              Scaffold(
                body: BalanceNumbersCard(
                  // Small amounts leave the date its place beside the label at large text too.
                  data: dataOf(
                    shown: 4,
                    readAt: readAt,
                    mode: ExternalShownBalanceMode.balance,
                  ),
                  onRecordBalance: () {},
                ),
              ),
            ),
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
        }

        Finder label = find.text("Expected balance");
        Finder date = byKey("balance-card-date");
        // A recent balance shows its time, and an old one its date after a clock, which needs a wider screen.
        for ((DateTime, double) state in [
          (daysAgo(0, 0, 1), scale == 1 ? 360 : 600),
          (daysAgo(9, 18, 20), 600),
        ]) {
          await show(state.$2, state.$1);
          expect(tester.getTopLeft(date).dx, greaterThan(tester.getTopRight(label).dx));
          expectSameBaseline(tester, label, date);
        }

        // Without room beside the label, the date goes under it, and the amount stays beside the label.
        await show(360, daysAgo(9, 18, 20));
        Rect amount = tester.getRect(byKey("balance-card-expected"));
        expect(tester.getTopLeft(date).dy, greaterThanOrEqualTo(tester.getBottomLeft(label).dy - 0.1));
        expect(amount.top, lessThan(tester.getBottomLeft(label).dy));
        // It doesn't reach into the next row.
        expect(tester.getBottomLeft(date).dy,
            lessThan(tester.getTopLeft(find.text("Transactions ±")).dy));
      });
    }

    testWidgets("Home's card has a warning sign exactly while the outline is yellow", (tester) async {
      phoneScreen(tester, width: 360);
      (db, account) = await openStatementDatabase(tester);
      DateTime recent = DateTime.now().subtract(const Duration(minutes: 10));
      CashcavalRowInput right = entry("a", -1284.60, daysAgo(3, 12));
      CashcavalRowInput newer = entry("b", -9.50, recent);
      // The bank's transactions add up to 9.50 more than its balances.
      BalanceRowInput before = BalanceRowInput(
        key: "before",
        type: ExternalBalanceType.reading,
        amount: 3724.90,
        referenceDate: daysAgo(3, 20),
        enteredByUser: true,
      );
      List<ExternalRowInput> twice = [row("x1", -9.5, daysAgo(2, 8)), row("x2", -9.5, daysAgo(2, 9))];
      const String differs = "Balance differs by 12.50";
      const String linesOff = "1 balance doesn't match";
      for (var (String state, BalanceCheckData data, BalanceCheckKind kind, String? warning) in [
        ("matches", dataOf(cashcaval: [right]), BalanceCheckKind.ok, null),
        ("waiting", dataOf(cashcaval: [right, newer]), BalanceCheckKind.timing, null),
        ("difference", dataOf(cashcaval: [entry("a", -1272.10, daysAgo(3, 12))]), BalanceCheckKind.difference, differs),
        (
          "transactions difference",
          dataOf(cashcaval: [right], earlier: [before], externals: twice),
          BalanceCheckKind.ok,
          linesOff
        ),
        (
          "waiting, and a transactions difference",
          dataOf(cashcaval: [right, newer], earlier: [before], externals: twice),
          BalanceCheckKind.timing,
          linesOff
        ),
        ("no balance", dataOf(shown: null, cashcaval: [right]), BalanceCheckKind.cantCheck, null),
      ]) {
        expect(data.check.kind, kind, reason: state);
        late BuildContext context;
        await tester.pumpWidget(Container());
        await pumpAndOpen(
          tester,
          (c) => pushRoute(
            c,
            Scaffold(
              body: Builder(builder: (inner) {
                context = inner;
                return ListView(children: [
                  BalanceNumbersCard(data: data),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: HomeExternalAccountCard(
                      account: account,
                      queue: RowsToReview(),
                      check: data.check,
                      due: null,
                      wallet: null,
                    ),
                  ),
                ]);
              }),
            ),
          ),
        );
        expect(tester.takeException(), isNull, reason: state);
        Finder sign = find.byType(BalanceWarningIcon);
        expect(outline(tester) == balanceAmber(context), warning != null, reason: state);
        expect(sign, warning == null ? findsNothing : findsOneWidget, reason: state);
        expect(find.text("3 to review"), findsOneWidget, reason: state);
        if (warning != null) {
          expect(tester.widget<BalanceWarningIcon>(sign).message.replaceAll("\u00a0", " "), contains(warning),
              reason: state);
        }
      }
    });
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets("the arrow stands midway and level with the account's name at text scale $scale",
        (tester) async {
      phoneScreen(tester, width: 360);
      (db, account) = await openStatementDatabase(tester);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          Scaffold(body: Center(child: ExternalAccountCard(account: account))),
        ),
        textScale: scale,
      );
      expect(tester.takeException(), isNull);
      Finder name = find.byType(LinkedAccountName);
      Rect rectOf(Finder part) => tester.getRect(find.descendant(of: name, matching: part));
      Rect arrow = rectOf(find.byType(Icon));
      Rect dot = rectOf(find.byType(AccountColorDot));
      Rect wallet = rectOf(find.widgetWithText(TextFont, "Card"));
      // The drawing of the arrow leaves a sixth of its box empty on each side.
      double margin = arrow.width / 6;
      double before = arrow.left + margin - tester.getRect(find.text(account.name)).right;
      double after = dot.left - (arrow.right - margin);
      expect(before, closeTo(after, 0.1));
      double capitals = wallet.center.dy + textFontCapOffset(tester.element(name), 14);
      expect(arrow.center.dy, closeTo(capitals, 0.3));
      expect(dot.center.dy, closeTo(capitals, 0.3));
      expectSameBaseline(tester, find.text(account.name), find.descendant(of: name, matching: find.text("Card")));
    });
  }

  group("the lines", () {
    // Example 10, with its last day yesterday.
    Future<void> seed(WidgetTester tester, {double lastReading = 3715.40}) async {
      (db, account) = await openStatementDatabase(tester);
      await run(tester, () async {
        ExternalAccountsDao dao = db.externalAccountsDao;
        ExternalSource bank = await dao.sourceOfKind(
          account.externalAccountPk,
          ExternalSourceKind.psd2,
          label: "Bank",
        );
        await startAccountOn(db, account.externalAccountPk, daysAgo(20));
        await bankListsSince(db, account.externalAccountPk, daysAgo(30));
        await dao.updateAccount(account.copyWith(
          shownBalanceMode: ExternalShownBalanceMode.availableCredit,
          offsetAppliesTo: cardOffsetAppliesTo,
        ));
        account = (await dao.getAccount(account.externalAccountPk))!;
        await dao.saveOffset(
          accountPk: account.externalAccountPk,
          effectiveFrom: DateTime(2026, 1, 1),
          amount: 5000,
        );
        for ((String, double, DateTime) r in [
          ("r1", 3903.60, daysAgo(15, 20)),
          ("r2", 3812.30, daysAgo(5, 8)),
          ("r3", lastReading, daysAgo(1, 9, 30)),
        ]) {
          await dao.saveReading(
            balancePk: r.$1,
            accountPk: account.externalAccountPk,
            amount: r.$2,
            referenceDate: r.$3,
          );
        }
        // The bank reports two values on one day. The expected balance and the available credit rank the
        // same, and on a card the negative one counts.
        for ((ExternalBalanceType, double, int) b in [
          (ExternalBalanceType.expected, -1275.10, 20),
          (ExternalBalanceType.appScreen, 3000, 21),
        ]) {
          await dao.saveSourceBalance(
            accountPk: account.externalAccountPk,
            sourcePk: bank.externalSourcePk,
            type: b.$1,
            amount: b.$2,
            referenceDate: daysAgo(2, b.$3, 40),
          );
        }
        int notified = 1 << ExternalSourceKind.notification.index;
        int booked = 1 << ExternalSourceKind.psd2.index;
        for ((String, String, double, DateTime, int) t in [
          ("fee", "Monthly card fee", -12.50, daysAgo(14), booked),
          ("streambox", "Streambox", -39.99, daysAgo(14), booked),
          ("phone", "Phone bill", -38.81, daysAgo(12), booked),
          ("freshmart", "FreshMart", -64, daysAgo(3), booked),
          ("zipride", "ZipRide", -23.40, daysAgo(2, 18, 42), notified | booked),
          ("luna1", "Café Luna", -9.50, daysAgo(1, 8, 12), notified | booked),
          ("luna2", "Café Luna", -9.50, daysAgo(1, 8, 13), notified),
        ]) {
          await db.into(db.externalTransactions).insert(ExternalTransactionsCompanion.insert(
                externalTransactionPk: t.$1,
                externalAccountFk: account.externalAccountPk,
                status: ExternalRowStatus.booked,
                eventDate: t.$4,
                eventTimeKnown: Value(t.$4.hour != 0),
                amount: Value(t.$3),
                displayName: Value(t.$2),
                sourceKinds: t.$5,
                primaryRowFk: t.$1 + "-row",
                dateCreated: t.$4,
              ));
        }
      });
    }

    Future<void> openList(WidgetTester tester, {double textScale = 1}) => pumpAndOpen(
          tester,
          (context) => pushRoute(context, ExternalTransactionsPage(account: account)),
          textScale: textScale,
        );

    String day(int days) => balanceDayText(daysAgo(days));

    for (double scale in [1.0, 1.5]) {
      testWidgets("stand among the rows, all of one height, at text scale $scale", (tester) async {
        phoneScreen(tester, width: 360, height: 3000);
        await seed(tester);
        await openList(tester, textScale: scale);
        expect(tester.takeException(), isNull);
        // Those of the balances, and the clean slate that the account starts with.
        expect(find.byType(BalanceLineRow), findsNWidgets(5));
        expectSameBaseline(
          tester,
          textOf("external-balance-r3", "Balance"),
          byKey("balance-line-time").first,
        );
        Map<String, String> statuses = {
          "external-balance-r3": "−9.50 • 2 transactions • since ${day(2)}",
          "external-balance-r2": "Matches • 3 transactions • since ${day(15)}",
          // Cashcaval has nothing at all, and the bank had that much from the start.
          "external-balance-r1": "+1,096.40 • no transactions • since ${day(20)}",
          "external-balance-" + firstSlateKey(account.externalAccountPk):
              "Worked back • from ${day(15)}",
        };
        statuses.forEach((key, text) {
          expect(textOf(key, text), findsOneWidget, reason: key);
        });
        expect(find.textContaining("Matches • 2 transactions • since ${day(5)}"), findsOneWidget);
        // The bank's app scan of the same day gets none.
        expect(find.textContaining("2,000.00"), findsNothing);

        Set<double> heights = {
          for (Element e in find.byType(BalanceLineRow).evaluate()) e.size!.height,
        };
        expect(heights, hasLength(1));
        // Nothing is cut off: the status keeps its words and stays inside the row.
        for (Element e in byKey("balance-line-status").evaluate()) {
          RenderBox box = e.renderObject! as RenderBox;
          expect(box.localToGlobal(Offset(box.size.width, 0)).dx, lessThanOrEqualTo(360));
        }
        // The whole heading shows, also at large text.
        expect(find.text("Balance"), findsNWidgets(4));
        expect(find.text("Clean Slate"), findsOneWidget);

        // The newest first: the reading, then the two payments it holds, then the bank's balance.
        List<double> tops = [
          for (Finder f in [
            byKey("external-balance-r3"),
            byKey("external-row-luna2"),
            byKey("external-row-luna1"),
            find.textContaining("since ${day(5)}"),
            byKey("external-row-zipride"),
            byKey("external-row-freshmart"),
            byKey("external-balance-r2"),
            byKey("external-row-phone"),
            byKey("external-balance-r1"),
          ])
            tester.getTopLeft(f).dy,
        ];
        expect(tops, [...tops]..sort());
      });
    }

    testWidgets("have a filter of their own, and hide with the rows that others hide",
        (tester) async {
      phoneScreen(tester, height: 3000);
      await seed(tester);
      await openList(tester);
      await tapChipIn(tester, "external-transactions-filters", "Balances");
      expect(find.byType(BalanceLineRow), findsNWidgets(5));
      expect(find.byType(ExternalTransactionRow), findsNothing);
      await tapChipIn(tester, "external-transactions-filters", "Balances");
      await tapChipIn(tester, "external-transactions-filters", "Notifications");
      expect(find.byType(BalanceLineRow), findsNothing);
      expect(find.byType(ExternalTransactionRow), findsNWidgets(3));
      await tapChipIn(tester, "external-transactions-filters", "Notifications");
      await tester.enterText(find.byType(EditableText).first, "luna");
      await settle(tester);
      expect(find.byType(BalanceLineRow), findsNothing);
      expect(find.byType(ExternalTransactionRow), findsNWidgets(2));
    });

    testWidgets("open a sheet with the calculation and the row that is there twice",
        (tester) async {
      phoneScreen(tester, height: 1600);
      await seed(tester);
      await openList(tester);
      await tester.tap(byKey("external-balance-r3"));
      await settle(tester);
      Finder sheet = find.byType(BalanceLineSheet);
      Finder inSheet(String text) =>
          find.descendant(of: sheet, matching: find.textContaining(text));
      expect(inSheet("1,275.10"), findsOneWidget);
      expect(inSheet("Café Luna, "), findsNWidgets(2));
      expect(inSheet("1,294.10"), findsOneWidget);
      expect(inSheet("1,284.60"), findsOneWidget);
      expect(textOf("balance-line-difference", "−9.50"), findsOneWidget);
      expect(inSheet("Café Luna −9.50 RON • twice on ${day(1)}"), findsOneWidget);
      await tester.tap(byKey("balance-line-cause-action"));
      await settle(tester);
      // The one that only a notification reported is the extra one.
      DeleteExternalSheet asked = tester.widget(find.byType(DeleteExternalSheet));
      expect(asked.rows.single.$1.externalTransactionPk, "luna2");
    });

    testWidgets("a typed balance can be changed from its sheet", (tester) async {
      phoneScreen(tester, height: 1600);
      await seed(tester);
      await openList(tester);
      await tester.tap(byKey("external-balance-r2"));
      await settle(tester);
      expect(find.descendant(of: find.byType(BalanceLineSheet), matching: find.text("✓ Matches")),
          findsOneWidget);
      await tester.ensureVisible(byKey("balance-line-change"));
      await settle(tester);
      await tester.tap(byKey("balance-line-change"));
      await settle(tester);
      expect(find.byType(RecordBalanceSheet), findsOneWidget);
      expect(find.text("Edit Reading"), findsOneWidget);
    });

    testWidgets("a round difference asks whether the limit changed", (tester) async {
      phoneScreen(tester, height: 1600);
      await seed(tester, lastReading: 4705.90);
      await openList(tester);
      await tester.tap(byKey("external-balance-r3"));
      await settle(tester);
      expect(find.text("Round difference • changed credit limit"), findsOneWidget);
      await tester.tap(byKey("balance-line-cause-action"));
      await settle(tester);
      expect(find.byType(ShownBalancePage), findsOneWidget);
    });

    testWidgets("the account page names the balance that doesn't match and opens the list at it",
        (tester) async {
      phoneScreen(tester, height: 1600);
      await seed(tester);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          ExternalAccountPage(externalAccountPk: account.externalAccountPk),
        ),
      );
      expect(find.byType(AccountColorDot), findsNWidgets(2));
      expect(textOf("balance-card-transactions", "≠ "), findsOneWidget);
      expect(find.text("1 balance doesn't match"), findsOneWidget);
      await tester.tap(byKey("balance-lines-off"));
      await settle(tester, rounds: 12);
      expect(find.byType(ExternalTransactionsPage), findsOneWidget);
      expect(byKey("external-balance-r3"), findsOneWidget);
    });

    testWidgets("the balance history lists the same balances", (tester) async {
      phoneScreen(tester, height: 3000);
      await seed(tester);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          BalanceHistoryPage(externalAccountPk: account.externalAccountPk),
        ),
      );
      expect(find.byType(BalanceHistoryRow), findsNWidgets(5));
      expect(find.byKey(const ValueKey("balance-history-r3")), findsOneWidget);
    });

    testWidgets("the explanation of the numbers opens from the check page", (tester) async {
      phoneScreen(tester, height: 2400);
      await seed(tester);
      await pumpAndOpen(tester, (context) => openBalanceCheckPage(context, account));
      await tester.tap(byKey("balance-info"));
      await settle(tester);
      expect(find.text("What the Numbers Mean"), findsOneWidget);
    });
  });
}
