import 'package:budget/database/tables.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:budget/widgets/selectedTransactionsAppBar.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/settle_io.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The tags, the people and the declined words of a transaction go to its copies, to the next instance of
// a repeating one, and to the item that a split makes of it. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({
        "selectedWalletPk": "card",
        "notificationsUpcomingTransactions": false,
      }));

  Future<Transaction> seed(FinanceDatabase db, {TransactionSpecialType? type}) async {
    await db.into(db.tags).insert(TagsCompanion.insert(tagPk: Value("trip"), name: "trip", order: 0));
    await db.into(db.people).insert(PeopleCompanion.insert(personPk: Value("ana"), name: "Ana", order: 0));
    await db.into(db.transactions).insert(
          TransactionsCompanion.insert(
            transactionPk: Value("lunch"),
            name: "Lunch",
            amount: -30,
            note: "#trip with @Ana and @bob",
            categoryFk: "food",
            walletFk: Value("card"),
            paid: Value(true),
            type: Value(type),
            reoccurrence: Value(type == null ? null : BudgetReoccurence.monthly),
            periodLength: Value(type == null ? null : 1),
            createdAnotherFutureTransaction: Value(false),
            dateCreated: Value(DateTime(2026, 3, 1, 12)),
          ),
        );
    await db.setTransactionTags("lunch", ["trip"]);
    await db.setTransactionPeople("lunch", ["ana"]);
    await db.setDismissedHashtags("lunch", HashtagKind.person, ["bob"]);
    return db.getTransactionFromPk("lunch");
  }

  Future<void> expectLabels(FinanceDatabase db, String pk) async {
    expect(await db.getTagPksOfTransaction(pk), ["trip"]);
    expect(await db.getPersonPksOfTransaction(pk), ["ana"]);
    expect(await db.getDismissedTokens(pk, HashtagKind.person), {"bob"});
    expect(await db.getDismissedTokens(pk, HashtagKind.tag), isEmpty);
  }

  testWidgets('a duplicate keeps them', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await seed(db);
      Transaction? copy =
          await duplicateTransaction(null, "lunch", showDuplicatedMessage: false);
      await expectLabels(db, copy!.transactionPk);
      await expectLabels(db, "lunch");
    });
  });

  testWidgets('a bulk copy keeps them', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      await seed(db);
      List<String> copies = await duplicateMultipleTransactions(null, ["lunch"]);
      await expectLabels(db, copies.single);
      await expectLabels(db, "lunch");
    });
  });

  testWidgets('the next instance of a repeating transaction keeps them', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction lunch =
        await dbRun(tester, () => seed(db, type: TransactionSpecialType.repetitive));
    await pumpAndOpen(tester, (context) => markAsPaid(transaction: lunch));
    await settle(tester);
    await dbRun(tester, () async {
      List<Transaction> rows = await db.select(db.transactions).get();
      Transaction next = rows.singleWhere((t) => t.transactionPk != "lunch");
      expect(next.dateCreated, DateTime(2026, 4, 1, 12));
      await expectLabels(db, next.transactionPk);
      await expectLabels(db, "lunch");
    });
    // Lets the snackbar time out and slide away.
    for (int i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
  });

  testWidgets('splitting keeps the tags and the people on the original', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    Transaction lunch = await dbRun(tester, () => seed(db));
    await pumpAndOpen(tester, (context) => openSplitEditor(context, lunch));
    await settle(tester);
    CompositeDraft draft =
        tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items.draft;
    expect([draft.tagPks, draft.personPks, draft.offWords], [["trip"], ["ana"], {"@bob"}]);
    draft.items.add(CompositeItemDraft(
      name: "Tea",
      amount: -5,
      kind: CompositeItemKind.expense,
      categoryPk: "food",
    ));
    await tester.tap(find.byKey(const ValueKey("save-transaction")));
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
    await dbRun(tester, () async {
      expect(await db.select(db.transactions).get(), hasLength(2));
      expect(await db.getTagPksOfTransaction("lunch"), ["trip"]);
      expect(await db.getPersonPksOfTransaction("lunch"), ["ana"]);
      // The word that was turned off moved to the receipt with the note.
      CompositeTransaction header = await db.select(db.compositeTransactions).getSingle();
      expect((header.note, header.dismissedHashtags), ("#trip with @Ana and @bob", '["@bob"]'));
      expect(await db.select(db.people).get(), hasLength(1));
    });
  });
}
