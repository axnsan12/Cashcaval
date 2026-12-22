import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryExpandedActions.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:budget/widgets/transactionsListLayoutSheet.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

const String listID = "actions-test";

TransactionWallet wallet = TransactionWallet(
  walletPk: "0",
  name: "Wallet",
  dateCreated: DateTime(2026),
  order: 0,
  currency: "usd",
  decimals: 2,
  archived: false,
);

TransactionCategory category = TransactionCategory(
  categoryPk: "1",
  name: "Food",
  dateCreated: DateTime(2026),
  order: 0,
  income: false,
  archived: false,
);

Transaction transaction(
  String pk, {
  TransactionSpecialType? type,
  bool paid = true,
  bool income = false,
  String categoryFk = "1",
  String? objectiveLoanFk,
  String? pairedTransactionFk,
}) {
  return Transaction(
    transactionPk: pk,
    name: "Row " + pk,
    amount: income ? 5 : -5,
    note: "",
    categoryFk: categoryFk,
    walletFk: "0",
    dateCreated: DateTime(2026, 12, 14, 9),
    income: income,
    paid: paid,
    skipPaid: false,
    type: type,
    objectiveLoanFk: objectiveLoanFk,
    pairedTransactionFk: pairedTransactionFk,
  );
}

Widget row(
  Transaction t, {
  bool? expandedOverride,
  Transaction? transferPartner,
  VoidCallback? onTap,
}) {
  return TransactionEntry(
    key: ValueKey(t.transactionPk),
    listID: listID,
    openPage: Container(),
    transaction: t,
    category: category,
    expandedOverride: expandedOverride,
    transferPartner: transferPartner,
    transferLegRow: transferPartner != null,
    onTap: onTap,
  );
}

// Wraps the rows with the providers they read, a navigator for popups and the
// snackbar the row actions post to.
Widget app(List<Widget> rows) {
  return MultiProvider(
    providers: [
      Provider<AllWallets>.value(
        value: AllWallets(list: [wallet], indexedByPk: {"0": wallet}),
      ),
      Provider<AllTags>.value(
        value: AllTags(list: [], byTransactionPk: {}),
      ),
      Provider<AllPeople>.value(
        value: AllPeople(list: [], byTransactionPk: {}),
      ),
    ],
    child: MaterialApp(
      navigatorKey: navigatorKey,
      theme: getLightTheme(),
      home: Scaffold(
        body: Stack(
          children: [
            SingleChildScrollView(child: Column(children: rows)),
            GlobalSnackbar(key: snackbarKey),
          ],
        ),
      ),
    ),
  );
}

// Sizes the test screen like a phone, where rows have no side label button.
Future<void> usePhoneSize(WidgetTester tester) async {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Finder inRow(String pk, Finder finder) =>
    find.descendant(of: find.byKey(ValueKey(pk)), matching: finder);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() {
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    globalSelectedID.value = {};
    globalExpandedTransactionID.value = {};
  });

  // Lets a snackbar time out while it is mounted, then unmounts the widgets
  // and closes the database inside the fake clock, so drift's cleanup timers
  // run before the test ends.
  Future<void> finish(WidgetTester tester) async {
    for (int i = 0; i < 5; i++) await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    db.close();
    await tester.pump(const Duration(seconds: 1));
  }

  group('setting', () {
    test('defaults to the action button', () async {
      await loadTestSettings();
      expect(appStateSettings["transactionActionType"], 0);
      expect(transactionActionTypeLabel(0), "action-button");
      expect(transactionActionTypeLabel(1), "expand-on-tap");
    });

    testWidgets('the sheet previews both choices', (tester) async {
      await usePhoneSize(tester);
      await loadTestSettings();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<AllWallets>.value(
              value: AllWallets(list: [wallet], indexedByPk: {"0": wallet}),
            ),
            Provider<AllTags>.value(
              value: AllTags(list: [], byTransactionPk: {}),
            ),
            Provider<AllPeople>.value(
              value: AllPeople(list: [], byTransactionPk: {}),
            ),
          ],
          child: cashcavalTestApp(TransactionActionsSheet()),
        ),
      );
      await tester.pump();
      expect(
        find.text("transaction-actions-button-description"),
        findsOneWidget,
      );
      expect(
        find.text("transaction-actions-expand-description"),
        findsOneWidget,
      );
      // The first card shows the button of each type above its row; the
      // second shows the row expanded, with the badge in place of the button.
      expect(
        find.byType(TransactionEntryActionButton),
        findsNWidgets(TransactionSpecialType.values.length + 1),
      );
      expect(find.byType(TransactionEntryTypeBadge), findsOneWidget);
      expect(find.text("pay?"), findsOneWidget);
      expect(find.byTooltip("duplicate"), findsOneWidget);
      expect(find.byTooltip("delete"), findsOneWidget);
      expect(find.byTooltip("edit"), findsOneWidget);
      await finish(tester);
    });

    testWidgets(
      'the List Layout row opens the sheet, and a card writes the choice',
      (tester) async {
        await usePhoneSize(tester);
        await loadTestSettings();
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              Provider<AllWallets>.value(
                value: AllWallets(list: [wallet], indexedByPk: {"0": wallet}),
              ),
              Provider<AllTags>.value(
                value: AllTags(list: [], byTransactionPk: {}),
              ),
              Provider<AllPeople>.value(
                value: AllPeople(list: [], byTransactionPk: {}),
              ),
            ],
            child: cashcavalTestApp(TransactionsListLayoutSheet()),
          ),
        );
        await tester.pump();
        expect(find.text("transaction-actions"), findsOneWidget);
        expect(find.text("action-button"), findsOneWidget);

        await tester.tap(find.text("transaction-actions"));
        await tester.pumpAndSettle();
        expect(
          find.text("transaction-actions-expand-description"),
          findsOneWidget,
        );

        await tester.tap(find.text("transaction-actions-expand-description"));
        await tester.pumpAndSettle();
        expect(appStateSettings["transactionActionType"], 1);
        expect(
          find.text("transaction-actions-expand-description"),
          findsNothing,
        );
        expect(find.text("expand-on-tap"), findsOneWidget);
        await finish(tester);
      },
    );
  });

  group('Action Button', () {
    testWidgets('typed rows keep the round button and do not expand', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 0,
        "use24HourFormat": "24-hour",
      });
      await tester.pumpWidget(
        app([
          row(
            transaction(
              "a",
              type: TransactionSpecialType.upcoming,
              paid: false,
            ),
          ),
        ]),
      );
      await tester.pump();
      expect(find.byType(ActionButton), findsOneWidget);
      expect(find.byType(TransactionEntryTypeBadge), findsNothing);
      expect(find.byType(TransactionEntryExpandedActions), findsNothing);
      await finish(tester);
    });
  });

  group('Expand on Tap', () {
    testWidgets('a tap expands a row and a second tap collapses it', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      await tester.pumpWidget(
        app([
          row(
            transaction(
              "a",
              type: TransactionSpecialType.upcoming,
              paid: false,
            ),
          ),
          row(transaction("b")),
        ]),
      );
      await tester.pump();
      expect(find.byType(TransactionEntryExpandedActions), findsNothing);

      await tester.tap(find.text("Row a"));
      await tester.pumpAndSettle();
      expect(
        inRow("a", find.byType(TransactionEntryExpandedActions)),
        findsOneWidget,
      );
      expect(inRow("a", find.text("pay?")), findsOneWidget);
      expect(inRow("a", find.byTooltip("duplicate")), findsOneWidget);
      expect(inRow("a", find.byTooltip("delete")), findsOneWidget);
      expect(inRow("a", find.byTooltip("edit")), findsOneWidget);

      await tester.tap(find.text("Row a"));
      await tester.pumpAndSettle();
      expect(find.byType(TransactionEntryExpandedActions), findsNothing);
      await finish(tester);
    });

    testWidgets('a tap on another row moves the expansion there', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      await tester.pumpWidget(
        app([
          row(
            transaction(
              "a",
              type: TransactionSpecialType.upcoming,
              paid: false,
            ),
          ),
          row(transaction("b")),
        ]),
      );
      await tester.pump();
      await tester.tap(find.text("Row a"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Row b"));
      await tester.pumpAndSettle();
      expect(find.byType(TransactionEntryExpandedActions), findsOneWidget);
      expect(
        inRow("b", find.byType(TransactionEntryExpandedActions)),
        findsOneWidget,
      );
      // A row without a type shows only Duplicate, Delete and Edit.
      expect(find.byType(TransactionEntryActionPill), findsNothing);
      expect(inRow("b", find.byTooltip("edit")), findsOneWidget);
      await finish(tester);
    });

    testWidgets('the type icon sits on the category icon as a badge', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      await tester.pumpWidget(
        app([
          row(
            transaction(
              "a",
              type: TransactionSpecialType.subscription,
              paid: false,
            ),
          ),
          row(transaction("b")),
        ]),
      );
      await tester.pump();
      expect(find.byType(ActionButton), findsNothing);
      expect(
        inRow("a", find.byType(TransactionEntryTypeBadge)),
        findsOneWidget,
      );
      expect(inRow("b", find.byType(TransactionEntryTypeBadge)), findsNothing);
      await finish(tester);
    });

    testWidgets('each type shows the action its button runs', (tester) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      Map<String, Transaction> rows = {
        "upcoming": transaction(
          "upcoming",
          type: TransactionSpecialType.upcoming,
          paid: false,
        ),
        "subscription": transaction(
          "subscription",
          type: TransactionSpecialType.subscription,
          paid: false,
        ),
        "repetitive": transaction(
          "repetitive",
          type: TransactionSpecialType.repetitive,
          paid: false,
          income: true,
        ),
        "lent": transaction("lent", type: TransactionSpecialType.credit),
        "borrowed": transaction(
          "borrowed",
          type: TransactionSpecialType.debt,
          income: true,
        ),
        "paid": transaction("paid", type: TransactionSpecialType.upcoming),
        "loan": transaction("loan", objectiveLoanFk: "goal"),
      };
      Map<String, String> labels = {
        "upcoming": "pay?",
        "subscription": "pay?",
        "repetitive": "deposit?",
        "lent": "collect?",
        "borrowed": "settle?",
        "paid": "paid",
        "loan": "loan",
      };
      await tester.pumpWidget(
        app([
          for (Transaction t in rows.values) row(t, expandedOverride: true),
          row(transaction("plain"), expandedOverride: true),
        ]),
      );
      await tester.pump();
      for (String pk in labels.keys) {
        expect(
          inRow(pk, find.byType(TransactionEntryActionPill)),
          findsOneWidget,
          reason: pk,
        );
        expect(inRow(pk, find.text(labels[pk]!)), findsOneWidget, reason: pk);
      }
      expect(
        inRow("plain", find.byType(TransactionEntryActionPill)),
        findsNothing,
      );
      expect(find.byTooltip("duplicate"), findsNWidgets(rows.length + 1));
      await finish(tester);
    });

    testWidgets('a long-press still selects the row', (tester) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      await tester.pumpWidget(app([row(transaction("a"))]));
      await tester.pump();
      await tester.longPress(find.text("Row a"));
      await tester.pumpAndSettle();
      expect(globalSelectedID.value[listID], ["a"]);
      expect(find.byType(TransactionEntryExpandedActions), findsNothing);
      await finish(tester);
    });

    testWidgets('after the first long-press, taps add and remove rows', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      await tester.pumpWidget(
        app([row(transaction("a")), row(transaction("b"))]),
      );
      await tester.pump();
      await tester.longPress(find.text("Row a"));
      await tester.pumpAndSettle();

      await tester.tap(find.text("Row b"));
      await tester.pumpAndSettle();
      expect(globalSelectedID.value[listID], ["a", "b"]);
      expect(find.byType(TransactionEntryExpandedActions), findsNothing);

      await tester.tap(find.text("Row a"));
      await tester.pumpAndSettle();
      expect(globalSelectedID.value[listID], ["b"]);

      await tester.tap(find.text("Row b"));
      await tester.pumpAndSettle();
      expect(globalSelectedID.value[listID], isEmpty);

      // With nothing selected, a tap acts as usual again: here it expands.
      await tester.tap(find.text("Row a"));
      await tester.pumpAndSettle();
      expect(globalSelectedID.value[listID], isEmpty);
      expect(
        inRow("a", find.byType(TransactionEntryExpandedActions)),
        findsOneWidget,
      );
      await finish(tester);
    });

    testWidgets('a row with its own tap handler ignores the selection', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      int taps = 0;
      await tester.pumpWidget(
        app([
          row(transaction("a")),
          row(transaction("b"), onTap: () => taps++),
        ]),
      );
      await tester.pump();
      await tester.longPress(find.text("Row a"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Row b"));
      await tester.pumpAndSettle();
      expect(taps, 1);
      expect(globalSelectedID.value[listID], ["a"]);
      await finish(tester);
    });

    testWidgets('rows with their own tap handler keep the action button', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      int taps = 0;
      await tester.pumpWidget(
        app([
          row(
            transaction(
              "a",
              type: TransactionSpecialType.upcoming,
              paid: false,
            ),
            onTap: () => taps++,
          ),
        ]),
      );
      await tester.pump();
      expect(find.byType(ActionButton), findsOneWidget);
      await tester.tap(find.text("Row a"));
      await tester.pumpAndSettle();
      expect(taps, 1);
      expect(find.byType(TransactionEntryExpandedActions), findsNothing);
      await finish(tester);
    });

    testWidgets('Delete asks for confirmation first', (tester) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      await tester.pumpWidget(app([row(transaction("a"))]));
      await tester.pump();
      await tester.tap(find.text("Row a"));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip("delete"));
      await tester.pumpAndSettle();
      expect(find.text("delete-selected-transactions"), findsOneWidget);
      expect(find.text("1 transaction"), findsOneWidget);

      await tester.tap(find.text("cancel"));
      await tester.pumpAndSettle();
      expect(find.text("delete-selected-transactions"), findsNothing);
      expect(find.byType(TransactionEntryExpandedActions), findsOneWidget);
      await finish(tester);
    });

    testWidgets('Delete removes the transaction once confirmed', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      Transaction t = transaction("a");
      await tester.runAsync(() async {
        await db.into(db.transactions).insert(t.toCompanion(true));
      });
      setSelectedListSelection(["a", "other"]);
      // While rows are selected a tap selects, so the row starts expanded.
      await tester.pumpWidget(app([row(t, expandedOverride: true)]));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip("delete"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("delete"));
      await tester.pumpAndSettle();
      List<Transaction> left = (await tester.runAsync(
        () => db.select(db.transactions).get(),
      ))!;
      expect(left, isEmpty);
      expect(globalSelectedID.value[listID], ["other"]);
      expect(globalExpandedTransactionID.value[listID], isNull);
      await finish(tester);
    });

    testWidgets('Duplicate copies the transaction and collapses the row', (
      tester,
    ) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      Transaction t = transaction("a");
      await tester.runAsync(() async {
        await db.into(db.categories).insert(category.toCompanion(true));
        await db.into(db.transactions).insert(t.toCompanion(true));
      });
      await tester.pumpWidget(app([row(t)]));
      await tester.pump();
      await tester.tap(find.text("Row a"));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip("duplicate"));
      await tester.pumpAndSettle();
      List<Transaction> all = (await tester.runAsync(
        () => db.select(db.transactions).get(),
      ))!;
      expect(all.length, 2);
      expect(all.map((t) => t.name), everyElement("Row a"));
      expect(find.text("created-copy"), findsOneWidget);
      expect(find.byType(TransactionEntryExpandedActions), findsNothing);
      await finish(tester);
    });

    testWidgets('a transfer leg acts on both legs of the pair', (tester) async {
      await usePhoneSize(tester);
      await loadTestSettings({
        "transactionActionType": 1,
        "use24HourFormat": "24-hour",
      });
      Transaction outgoing = transaction(
        "out",
        categoryFk: "0",
        pairedTransactionFk: "in",
      );
      Transaction incoming = transaction("in", categoryFk: "0", income: true);
      await tester.pumpWidget(
        app([
          row(outgoing, transferPartner: incoming),
          row(incoming, transferPartner: outgoing),
        ]),
      );
      await tester.pump();
      await tester.tap(find.byKey(ValueKey("in")));
      await tester.pumpAndSettle();
      TransactionEntryExpandedActions actions = tester
          .widget<TransactionEntryExpandedActions>(
            find.byType(TransactionEntryExpandedActions),
          );
      expect(actions.transactionPks, ["in", "out"]);
      expect(
        inRow("in", find.byType(TransactionEntryExpandedActions)),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip("delete"));
      await tester.pumpAndSettle();
      expect(find.text("2 transactions"), findsOneWidget);
      await tester.tap(find.text("cancel"));
      await tester.pumpAndSettle();
      await finish(tester);
    });
  });
}

// Selects [pks] in the test list.
void setSelectedListSelection(List<String> pks) {
  globalSelectedID.value = {listID: pks};
}
