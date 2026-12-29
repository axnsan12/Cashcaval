import 'package:budget/database/tables.dart';
import 'package:budget/struct/bulkEdit.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/widgets/util/showTimePicker.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

Transaction transaction({
  double amount = -1,
  bool? income,
  String categoryFk = "1",
  TransactionSpecialType? type,
}) {
  return Transaction(
    transactionPk: "t",
    name: "",
    amount: amount,
    note: "",
    categoryFk: categoryFk,
    walletFk: "0",
    dateCreated: DateTime(2026, 12, 14),
    income: income ?? amount > 0,
    paid: true,
    skipPaid: false,
    type: type,
  );
}

// The modification time of every inserted transaction.
final DateTime inserted = DateTime(2026, 1, 1);

Future<void> insert(
  FinanceDatabase db,
  String pk, {
  double amount = -1,
  bool? income,
  String categoryFk = "1",
  TransactionSpecialType? type,
  bool paid = true,
  String note = "",
  String? pairedTransactionFk,
  DateTime? dateCreated,
}) async {
  await db.into(db.transactions).insert(TransactionsCompanion.insert(
        transactionPk: Value(pk),
        name: pk,
        amount: amount,
        note: note,
        categoryFk: categoryFk,
        income: Value(income ?? amount > 0),
        type: Value(type),
        paid: Value(paid),
        pairedTransactionFk: Value(pairedTransactionFk),
        dateCreated: Value(dateCreated ?? DateTime(2026, 12, 1, 9, 30)),
        dateTimeModified: Value(inserted),
      ));
}


Future<String> addTag(FinanceDatabase db, String name) async {
  await db.createOrUpdateTag(
    Tag(
        tagPk: "-1",
        name: name,
        dateCreated: DateTime.now(),
        order: 0,
        archived: false),
    insert: true,
  );
  return (await db.select(db.tags).get())
      .firstWhere((tag) => tag.name == name)
      .tagPk;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('onDayKeepingTime', () {
    test('keeps the wall-clock time across a daylight saving change', () {
      // The span covers the spring change in both Europe and North America.
      DateTime original = DateTime(2026, 3, 1, 10, 30, 15);
      DateTime moved = onDayKeepingTime(original, DateTime(2026, 4, 2));
      expect([moved.year, moved.month, moved.day], [2026, 4, 2]);
      expect([moved.hour, moved.minute, moved.second], [10, 30, 15]);
      expect(moved.isUtc, isFalse);
    });
    test('ignores the time of the chosen day', () {
      expect(
          onDayKeepingTime(
              DateTime(2026, 12, 1, 7, 5), DateTime(2026, 12, 20, 23, 59)),
          DateTime(2026, 12, 20, 7, 5));
    });
    test('keeps a UTC time in UTC', () {
      DateTime moved = onDayKeepingTime(
          DateTime.utc(2026, 10, 20, 22, 0), DateTime(2026, 10, 30));
      expect(moved, DateTime.utc(2026, 10, 30, 22, 0));
    });
  });

  group('withAbsoluteAmount', () {
    test('an expense stays negative', () {
      expect(withAbsoluteAmount(transaction(amount: -5), 12).amount, -12);
      expect(withAbsoluteAmount(transaction(amount: -5), -12).amount, -12);
    });
    test('an income stays positive', () {
      expect(withAbsoluteAmount(transaction(amount: 5), 12).amount, 12);
      expect(withAbsoluteAmount(transaction(amount: 5), -12).amount, 12);
    });
    test('0 stays 0, never -0', () {
      double amount = withAbsoluteAmount(transaction(amount: -5), 0).amount;
      expect(amount, 0);
      expect(amount.isNegative, isFalse);
    });
  });

  group('withIncome', () {
    test('an expense becomes an income', () {
      Transaction result = withIncome(transaction(amount: -5), true);
      expect(result.income, isTrue);
      expect(result.amount, 5);
    });
    test('an income becomes an expense', () {
      Transaction result = withIncome(transaction(amount: 5), false);
      expect(result.income, isFalse);
      expect(result.amount, -5);
    });
    test('a zero amount keeps no sign', () {
      Transaction result =
          withIncome(transaction(amount: 0, income: true), false);
      expect(result.income, isFalse);
      expect(result.amount.isNegative, isFalse);
    });
  });

  group('bulk edit checks', () {
    test('canBulkSetIncome rejects loans and balance corrections', () {
      expect(canBulkSetIncome(transaction()), isTrue);
      expect(
          canBulkSetIncome(
              transaction(type: TransactionSpecialType.upcoming)),
          isTrue);
      expect(
          canBulkSetIncome(
              transaction(type: TransactionSpecialType.subscription)),
          isTrue);
      expect(
          canBulkSetIncome(
              transaction(type: TransactionSpecialType.repetitive)),
          isTrue);
      expect(canBulkSetIncome(transaction(type: TransactionSpecialType.credit)),
          isFalse);
      expect(canBulkSetIncome(transaction(type: TransactionSpecialType.debt)),
          isFalse);
      expect(canBulkSetIncome(transaction(categoryFk: "0")), isFalse);
    });
    test('canBulkSetIncluded accepts only the Default type', () {
      expect(canBulkSetIncluded(transaction()), isTrue);
      expect(canBulkSetIncluded(transaction(categoryFk: "0")), isTrue);
      for (TransactionSpecialType type in TransactionSpecialType.values) {
        expect(canBulkSetIncluded(transaction(type: type)), isFalse,
            reason: type.toString());
      }
    });
    test('sharedValue returns the common value only', () {
      expect(sharedValue(["a", "a"]), "a");
      expect(sharedValue(["a", "b"]), isNull);
      expect(sharedValue(<String>[]), isNull);
      expect(sharedValue<String?>(["usd", null]), isNull);
    });
  });

  group('database', () {
    late FinanceDatabase db;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
    });

    setUp(() async {
      await loadTestSettings();
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
    });
    tearDown(() => db.close());

    Future<Transaction> get(String pk) => db.getTransactionFromPk(pk);

    test('a date with keepTime keeps each time of day', () async {
      await insert(db, "a", dateCreated: DateTime(2026, 3, 1, 8, 15, 20));
      await insert(db, "b", dateCreated: DateTime(2026, 3, 5, 21, 40));
      await db.updateDateTimeCreatedOfTransactions(
          await db.getTransactionsFromPk(["a", "b"]), DateTime(2026, 4, 10),
          keepTime: true);
      expect((await get("a")).dateCreated, DateTime(2026, 4, 10, 8, 15, 20));
      expect((await get("b")).dateCreated, DateTime(2026, 4, 10, 21, 40));
      expect((await get("a")).dateTimeModified, isNot(inserted));
    });

    test('a date without keepTime gives one time, a second apart', () async {
      await insert(db, "a", dateCreated: DateTime(2026, 3, 1, 8, 15, 20));
      await insert(db, "b", dateCreated: DateTime(2026, 3, 5, 21, 40));
      await db.updateDateTimeCreatedOfTransactions(
          await db.getTransactionsFromPk(["a", "b"]),
          DateTime(2026, 4, 10, 12, 0));
      expect(
          [(await get("a")).dateCreated, (await get("b")).dateCreated],
          unorderedEquals(
              [DateTime(2026, 4, 10, 12, 0), DateTime(2026, 4, 10, 12, 0, 1)]));
    });

    test('a note and an amount apply to all, and amounts keep their sign',
        () async {
      await insert(db, "expense", amount: -5, note: "old");
      await insert(db, "income", amount: 7);
      List<Transaction> both =
          await db.getTransactionsFromPk(["expense", "income"]);
      await db.changeTransactionsNote(both, "new note");
      both = await db.getTransactionsFromPk(["expense", "income"]);
      await db.changeTransactionsAmount(both, 12);
      expect((await get("expense")).amount, -12);
      expect((await get("income")).amount, 12);
      expect((await get("expense")).note, "new note");
      expect((await get("income")).note, "new note");
      expect((await get("income")).dateTimeModified, isNot(inserted));
    });

    test('income or expense skips loans and corrections and counts changes',
        () async {
      await insert(db, "expense", amount: -5);
      await insert(db, "already-income", amount: 3);
      await insert(db, "upcoming",
          amount: -4, type: TransactionSpecialType.upcoming);
      await insert(db, "lent",
          amount: -10, type: TransactionSpecialType.credit);
      await insert(db, "correction", amount: -2, categoryFk: "0");
      List<String> pks = [
        "expense",
        "already-income",
        "upcoming",
        "lent",
        "correction"
      ];
      int changed = await db.setTransactionsIncome(
          await db.getTransactionsFromPk(pks), true);
      expect(changed, 2);
      expect((await get("expense")).amount, 5);
      expect((await get("expense")).income, isTrue);
      expect((await get("upcoming")).amount, 4);
      expect((await get("already-income")).dateTimeModified, inserted);
      expect((await get("lent")).amount, -10);
      expect((await get("lent")).income, isFalse);
      expect((await get("correction")).amount, -2);

      changed = await db.setTransactionsIncome(
          await db.getTransactionsFromPk(pks), false);
      expect(changed, 3);
      expect((await get("already-income")).amount, -3);
    });

    test('include or exclude changes only Default transactions', () async {
      await insert(db, "included", paid: true);
      await insert(db, "excluded", paid: false);
      await insert(db, "upcoming",
          paid: false, type: TransactionSpecialType.upcoming);
      await insert(db, "lent", paid: true, type: TransactionSpecialType.credit);
      List<String> pks = ["included", "excluded", "upcoming", "lent"];

      int changed = await db.setTransactionsIncluded(
          await db.getTransactionsFromPk(pks), false);
      expect(changed, 1);
      expect((await get("included")).paid, isFalse);
      expect((await get("lent")).paid, isTrue);

      changed = await db.setTransactionsIncluded(
          await db.getTransactionsFromPk(pks), true);
      expect(changed, 2);
      expect((await get("included")).paid, isTrue);
      expect((await get("excluded")).paid, isTrue);
      expect((await get("upcoming")).paid, isFalse);
    });

    test('duplicating several copies tags and pairs copied transfer legs',
        () async {
      String groceries = await addTag(db, "groceries");
      String work = await addTag(db, "work");
      await insert(db, "out", amount: -50, categoryFk: "0");
      await insert(db, "in",
          amount: 50, categoryFk: "0", pairedTransactionFk: "out");
      await insert(db, "tagged", amount: -3);
      await insert(db, "other-out", amount: -20, categoryFk: "0");
      await insert(db, "lone-in",
          amount: 20, categoryFk: "0", pairedTransactionFk: "other-out");
      await db.setTransactionTags("tagged", [groceries, work]);

      List<String> copyPks = await duplicateMultipleTransactions(
          null, ["out", "in", "tagged", "lone-in"]);
      expect(copyPks.length, 4);
      Map<String, Transaction> copyByName = {
        for (Transaction copy in await db.getTransactionsFromPk(copyPks))
          copy.name: copy
      };
      expect(copyByName.keys,
          unorderedEquals(["out", "in", "tagged", "lone-in"]));
      expect(copyByName["in"]!.pairedTransactionFk,
          copyByName["out"]!.transactionPk);
      expect(copyByName["out"]!.pairedTransactionFk, isNull);
      expect(copyByName["lone-in"]!.pairedTransactionFk, isNull);
      expect(copyByName["tagged"]!.dateCreated,
          DateTime(2026, 12, 1, 9, 30, 1));
      expect(
          await db
              .getTagPksOfTransaction(copyByName["tagged"]!.transactionPk),
          unorderedEquals([groceries, work]));
      expect(await db.getTagPksOfTransaction("tagged"),
          unorderedEquals([groceries, work]));
      expect((await get("in")).pairedTransactionFk, "out");
    });

    test('duplicating one copies its tags and returns the copy', () async {
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value("1"), name: "Food", order: 0));
      String groceries = await addTag(db, "groceries");
      await insert(db, "coffee", amount: -3);
      await db.setTransactionTags("coffee", [groceries]);

      Transaction? copy = await duplicateTransaction(null, "coffee",
          showDuplicatedMessage: false);
      expect(copy, isNotNull);
      expect(copy!.transactionPk, isNot("coffee"));
      expect(copy.amount, -3);
      expect(copy.dateCreated, DateTime(2026, 12, 1, 9, 30, 1));
      expect(await db.getTagPksOfTransaction(copy.transactionPk), [groceries]);
    });
  });

  group('EditSelectedTransactionsPopup', () {
    const List<String> allLabels = [
      "date",
      "title",
      "note",
      "tags",
      "people",
      "Category",
      "amount",
      "account",
      "budget",
      "goal",
      "loan",
    ];

    Offset tilePosition(WidgetTester tester, String label) {
      return tester.getTopLeft(find.byWidgetPredicate((widget) =>
          widget is EditSelectedTransactionsContainer && widget.text == label));
    }

    List<String> tileLabels(WidgetTester tester) => tester
        .widgetList<EditSelectedTransactionsContainer>(
            find.byType(EditSelectedTransactionsContainer))
        .map((tile) => tile.text)
        .toList();

    void expectRows(WidgetTester tester, List<String> labels) {
      for (int i = 0; i < labels.length; i++) {
        Offset position = tilePosition(tester, labels[i]);
        Offset rowStart = tilePosition(tester, labels[i - i % 3]);
        expect(position.dy, rowStart.dy, reason: labels[i]);
        if (i % 3 > 0) {
          expect(position.dx,
              greaterThan(tilePosition(tester, labels[i - 1]).dx),
              reason: labels[i]);
        }
        if (i >= 3) {
          expect(position.dy,
              greaterThan(tilePosition(tester, labels[i - 3]).dy),
              reason: labels[i]);
          expect(position.dx, tilePosition(tester, labels[i - 3]).dx,
              reason: labels[i]);
        }
      }
    }

    testWidgets('lays out every tile three per row in order', (tester) async {
      await loadTestSettings();
      await tester.pumpWidget(cashcavalTestApp(EditSelectedTransactionsPopup(
        numTransactions: 2,
        onSelected: (_) {},
      )));
      expect(tileLabels(tester), allLabels);
      expectRows(tester, allLabels);
      expect(find.text("2 transactions selected"), findsOneWidget);
    });

    testWidgets('hides the account, budget, goal and loan tiles per flag',
        (tester) async {
      await loadTestSettings();
      await tester.pumpWidget(cashcavalTestApp(EditSelectedTransactionsPopup(
        numTransactions: 1,
        showAccount: false,
        showBudget: false,
        showLoan: false,
        onSelected: (_) {},
      )));
      List<String> expected = [
        "date",
        "title",
        "note",
        "tags",
        "people",
        "Category",
        "amount",
        "goal"
      ];
      expect(tileLabels(tester), expected);
      expectRows(tester, expected);
      expect(find.text("1 transaction selected"), findsOneWidget);

      await tester.pumpWidget(cashcavalTestApp(EditSelectedTransactionsPopup(
        numTransactions: 1,
        showGoal: false,
        onSelected: (_) {},
      )));
      expect(tileLabels(tester),
          allLabels.where((label) => label != "goal").toList());
    });

    testWidgets('a tap closes the sheet and reports the action',
        (tester) async {
      await loadTestSettings();
      List<EditSelectedTransactionsAction> selected = [];
      await tester.pumpWidget(cashcavalTestApp(Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => Scaffold(
              body: EditSelectedTransactionsPopup(
                numTransactions: 1,
                onSelected: selected.add,
              ),
            ),
          )),
          child: Text("open"),
        ),
      )));
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("amount"));
      await tester.pumpAndSettle();
      expect(selected, [EditSelectedTransactionsAction.amount]);
      expect(find.byType(EditSelectedTransactionsPopup), findsNothing);
    });
  });

  group('showCustomTimePicker', () {
    Future<void> openPicker(WidgetTester tester,
        {required void Function(TimeOfDay?) onResult,
        VoidCallback? onSkip}) async {
      await tester.pumpWidget(cashcavalTestApp(Builder(
        builder: (context) => TextButton(
          onPressed: () async => onResult(await showCustomTimePicker(
            context,
            TimeOfDay(hour: 9, minute: 30),
            onSkip: onSkip,
            skipLabel: onSkip == null ? null : "keep-times",
          )),
          child: Text("open"),
        ),
      )));
      await tester.tap(find.text("open"));
      await tester.pumpAndSettle();
    }

    testWidgets('the skip button calls onSkip and closes the picker',
        (tester) async {
      await loadTestSettings();
      bool skipped = false;
      List<TimeOfDay?> results = [];
      await openPicker(tester,
          onResult: results.add, onSkip: () => skipped = true);
      expect(find.text("keep-times"), findsOneWidget);
      await tester.tap(find.text("keep-times"));
      await tester.pumpAndSettle();
      expect(skipped, isTrue);
      expect(results, [null]);
      expect(find.byType(TimePickerDialog), findsNothing);
    });

    testWidgets('shows no skip button without onSkip', (tester) async {
      await loadTestSettings();
      await openPicker(tester, onResult: (_) {});
      expect(find.byType(TimePickerDialog), findsOneWidget);
      expect(find.text("keep-times"), findsNothing);
    });
  });
}
