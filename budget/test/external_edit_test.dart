import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/cancelledPairs.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/editExternal.dart';
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/manualMerge.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/external/typedRows.dart';
import 'package:budget/struct/renameRuleService.dart' show saveRenameRule;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/matching_fixture.dart';

// Editing external transactions (EA-72, docs/features/external-accounts.md §7.2.6), in the database: what stays after a
// later import of each kind of source, which rows are found again as the same payment, what happens to links, pairs,
// merges and balances, and the way back. Data is invented. external_edit_sync_test.dart covers several devices.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MatchingFixture f;
  late Map<ExternalSourceKind, ExternalSource> sources;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    f = MatchingFixture();
    await f.setUp(matchFrom: DateTime(2026, 11, 1));
    sources = {
      for (ExternalSourceKind kind in ExternalSourceKind.values)
        kind: await f.db.externalAccountsDao.sourceOfKind(f.accountPk, kind, label: kind.name),
    };
  });
  tearDown(() => f.tearDown());

  DateTime dec(int day, [int hour = 0, int minute = 0]) => DateTime(2026, 12, day, hour, minute);
  ParsedRow row(
    int day,
    double? amount,
    String merchant, {
    String? note,
    bool pending = false,
    double? originalAmount,
    String? originalCurrency,
  }) =>
      ParsedRow(
        eventDate: dec(day),
        bookingDate: pending ? null : dec(day),
        amount: amount,
        originalAmount: originalAmount,
        originalCurrency: originalCurrency,
        counterparty: merchant,
        note: note,
        status: pending ? ExternalRowStatus.pending : ExternalRowStatus.booked,
        lineText: "$merchant $day $amount",
        sourceId: "$merchant:$day:$amount",
      );

  Future<void> import(ExternalSourceKind kind, List<ParsedRow> rows,
      {Set<int> readDays = const {}, Set<int> fullDays = const {}}) async {
    bool statement = kind == ExternalSourceKind.statement;
    await ExternalImporter(f.db).apply(ExternalImportRequest(
      accountPk: f.accountPk,
      sourcePk: sources[kind]!.externalSourcePk,
      rows: rows,
      periodStart: statement || kind == ExternalSourceKind.psd2 ? dec(1) : null,
      periodEnd: statement ? dec(27) : null,
      complete: statement,
      readDays: {for (int day in readDays) dec(day)},
      fullDays: {for (int day in fullDays) dec(day)},
    ));
    await f.run();
  }

  Future<void> scan(List<ParsedRow> rows, {Set<int> readDays = const {}, Set<int> fullDays = const {}}) =>
      import(ExternalSourceKind.scan, rows, readDays: readDays, fullDays: fullDays);

  Future<List<ExternalTransaction>> all() => (f.db.select(f.db.externalTransactions)
        ..orderBy([(x) => OrderingTerm.asc(x.eventDate), (x) => OrderingTerm.asc(x.amount)]))
      .get();
  Future<ExternalTransaction> only() async => (await all()).single;
  Future<List<ExternalSourceRow>> sourceRows() => f.db.select(f.db.externalSourceRows).get();
  Future<ExternalMatchDecision?> decision() async =>
      f.db.externalAccountsDao.decisionOf((await only()).externalTransactionPk);

  // Edits the external transaction that `text` names. What the arguments leave out stays as it is shown.
  Future<String?> edit(
    String text, {
    double? amount,
    double? originalAmount,
    DateTime? date,
    bool? timeKnown,
    String? name,
    String? note,
  }) async {
    String pk = (await f.external(text)).externalTransactionPk;
    TypedTransaction shown = (await editableExternal(f.db, f.account, pk))!.shown;
    return editExternal(
      f.db,
      f.account,
      pk,
      TypedTransaction(
        amount: amount ?? shown.amount,
        originalAmount: originalAmount ?? shown.originalAmount,
        originalCurrency: shown.originalCurrency,
        date: date ?? shown.date,
        timeKnown: timeKnown ?? shown.timeKnown,
        name: name ?? shown.name,
        note: note ?? shown.note,
      ),
    );
  }

  Future<void> backToSource(String text) async => storeEdits(
      f.db, f.account, (await f.external(text)).externalTransactionPk, EditedValues.none);

  group("a sign that a source got wrong", () {
    for (double wrong in [-50, 50]) {
      double right = -wrong;

      test("$wrong stays $right after the same scan, and the scan's row stays as it was", () async {
        await scan([row(3, wrong, "TUDOR SAVA")]);
        await edit("TUDOR", amount: right);
        for (Set<int> readDays in [<int>{}, {2, 3, 4}]) {
          await scan([row(3, wrong, "TUDOR SAVA"), row(3, -8, "KIOSK")], readDays: readDays);
          expect((await f.external("TUDOR")).amount, right);
          expect([for (ExternalSourceRow r in await sourceRows()) if (r.amount != -8) r.amount], [wrong]);
          expect(await all(), hasLength(2));
        }
        await repairExternalAccounts(f.db);
        expect((await f.external("TUDOR")).amount, right);
      });

      // What the bank connection says counts as soon as it reports the payment. The other sources are imperfect.
      for (ExternalSourceKind kind in [
        ExternalSourceKind.notification,
        ExternalSourceKind.statement,
        ExternalSourceKind.psd2,
      ]) {
        test("a ${kind.name} row joins $wrong, edited to $right, whichever of the two it reports", () async {
          for (double reported in [right, wrong]) {
            await scan([row(3, wrong, "TUDOR SAVA")]);
            await edit("TUDOR", amount: right);
            await import(kind, [row(3, reported, "TUDOR SAVA")]);
            ExternalTransaction x = await only();
            expect(x.sourceKinds, 1 << ExternalSourceKind.scan.index | 1 << kind.index);
            expect(x.amount, kind == ExternalSourceKind.psd2 ? reported : right, reason: "$reported");
            expect(x.sourcesDisagree, isFalse);
            // The same rows once more change nothing.
            await import(kind, [row(3, reported, "TUDOR SAVA")]);
            await scan([row(3, wrong, "TUDOR SAVA")], readDays: {2, 3, 4});
            expect((await only()).toJson(), x.toJson());
            for (var table in [f.db.externalSourceRows, f.db.externalMatchDecisions, f.db.externalTransactions]) {
              await f.db.delete(table as TableInfo<Table, dynamic>).go();
            }
          }
        });
      }

      test("$wrong becomes one with the bank's $right that the list already has", () async {
        await import(ExternalSourceKind.psd2, [row(3, right, "TUDOR SAVA")]);
        await scan([row(3, wrong, "TUDOR SAVA")]);
        expect(await all(), hasLength(2));
        ExternalTransaction app = (await all()).firstWhere((x) => x.amount == wrong);
        String? now = await editExternal(
          f.db,
          f.account,
          app.externalTransactionPk,
          TypedTransaction(amount: right, date: dec(3), name: "Tudor Sava"),
        );
        ExternalTransaction x = await only();
        expect((x.externalTransactionPk, x.amount), (now, right));
        expect(await sourceRows(), hasLength(2));
      });
    }

    test("of a payment and its opposite on one statement, the one with the edited sign joins", () async {
      await scan([row(3, -50, "TUDOR SAVA")]);
      await edit("TUDOR", amount: 50);
      String edited = (await only()).externalTransactionPk;
      await import(ExternalSourceKind.statement, [row(3, -50, "TUDOR SAVA"), row(3, 50, "TUDOR SAVA")]);
      expect({for (ExternalTransaction x in await all()) x.amount: x.externalTransactionPk == edited},
          {-50.0: false, 50.0: true});
    });

    test("a scan that reads the sign right later keeps the transaction and its link", () async {
      await scan([row(3, -50, "TUDOR SAVA")]);
      await edit("TUDOR", amount: 50);
      await f.cashcaval("t1", "Lunch money", 50, dec(3));
      await linkExternal(f.db, (await only()).externalTransactionPk, const CashcavalEntryRef(transactionPk: "t1"));
      String pk = (await only()).externalTransactionPk;
      await scan([row(3, 50, "TUDOR SAVA")], readDays: {2, 3, 4});
      ExternalTransaction x = await only();
      expect((x.externalTransactionPk, x.amount), (pk, 50));
      expect([for (ExternalSourceRow r in await sourceRows()) r.amount], [50]);
      expect((await linkOf(f.db, pk))?.key, "t:t1");
      // Nothing is different from the source any more.
      expect((await editableExternal(f.db, f.account, pk))!.isEdited, isFalse);
    });
  });

  // The bank's app and the bank connection name it differently, and the scan shows that no other payment can be it
  // (§7.2.3). The amount and the day are then all that speaks for a pair.
  group("a payment under two names", () {
    for (double wrong in [-500, 500]) {
      test("$wrong becomes one with the bank's ${-wrong} once its sign is edited", () async {
        await scan([row(3, wrong, "Card Refund")], fullDays: {1, 2, 3, 4});
        await import(ExternalSourceKind.psd2, [row(3, -wrong, "ANA MARIN")]);
        expect(await all(), hasLength(2));
        await edit("Card Refund", amount: -wrong);
        expect((await only()).amount, -wrong);
        expect(await sourceRows(), hasLength(2));
      });

      test("$wrong, edited to ${-wrong}, stays apart from the bank's $wrong", () async {
        for (bool edited in [false, true]) {
          await scan([row(3, wrong, "Card Refund")], fullDays: {1, 2, 3, 4});
          if (edited) await edit("Card Refund", amount: -wrong);
          await import(ExternalSourceKind.psd2, [row(3, wrong, "ANA MARIN")]);
          // Without the edit, the two are one.
          expect(await all(), hasLength(edited ? 2 : 1));
          for (var table in [f.db.externalSourceRows, f.db.externalMatchDecisions, f.db.externalTransactions]) {
            await f.db.delete(table as TableInfo<Table, dynamic>).go();
          }
        }
      });
    }

    test("the day that the user gave it counts, and no longer the scan's", () async {
      await scan([row(3, -500, "Card Refund")], fullDays: {1, 2, 3, 4, 5, 6});
      await edit("Card Refund", date: dec(5));
      await import(ExternalSourceKind.psd2, [row(3, -500, "BOGDAN SAVA")]);
      expect(await all(), hasLength(2));
      await import(ExternalSourceKind.psd2, [row(3, -500, "BOGDAN SAVA"), row(5, -500, "ANA MARIN")]);
      expect({for (ExternalTransaction x in await all()) x.eventDate.day}, {3, 5});
      expect(await sourceRows(), hasLength(3));
    });
  });

  group("the other values", () {
    test("name, note, day and amount stay when the source reports the payment again", () async {
      await scan([row(3, -80, "GREEN MARKET 0423", note: "Card •• 4821", pending: true)]);
      await edit("GREEN", amount: -75.5, date: dec(2, 18, 42), timeKnown: true, name: "Groceries", note: "for Ana");
      Future<void> expectEdited(String when) async {
        ExternalTransaction x = await only();
        expect([x.amount, x.eventDate, x.eventTimeKnown, x.displayName, x.note],
            [-75.5, dec(2, 18, 42), true, "Groceries", "for Ana"], reason: when);
        expect((x.counterparty, x.renameRuleFk), ("GREEN MARKET 0423", null), reason: when);
      }

      await expectEdited("after the edit");
      await scan([row(3, -80, "GREEN MARKET 0423", note: "Card •• 4821", pending: true)], readDays: {2, 3, 4});
      await expectEdited("after the same scan");
      // The row itself changes in place.
      await scan([row(3, -80, "GREEN MARKET 0423", note: "Card •• 4821 · Booked")], readDays: {2, 3, 4});
      await expectEdited("after a scan with another note");
      expect((await only()).status, ExternalRowStatus.booked);
      // A rename rule for the merchant leaves the typed name alone.
      await saveRenameRule(
        f.db,
        MerchantRenameRulesCompanion.insert(
            pattern: "GREEN MARKET*", displayName: "Green Market", origin: RenameRuleOrigin.manual),
      );
      await expectEdited("after a rename rule");
    });

    test("a value that the user leaves alone follows the source", () async {
      await scan([row(3, -80, "GREEN MARKET", note: "Card")]);
      await edit("GREEN", name: "Groceries");
      expect((await decision())!.rejectedEntryRefs, ["edit-name:Groceries"]);
      await scan([row(3, -80, "GREEN MARKET", note: "Card •• 4821")]);
      expect(((await only()).note, (await only()).displayName), ("Card •• 4821", "Groceries"));
    });

    test("a note of the source can be removed, and a removed name is the source's again", () async {
      await scan([row(3, -80, "GREEN MARKET", note: "Card")]);
      await edit("GREEN", name: "Groceries", note: "");
      expect(((await only()).note, (await only()).displayName), (null, "Groceries"));
      await edit("GREEN", name: "  ");
      expect((await only()).displayName, "Green Market");
      expect((await decision())!.rejectedEntryRefs, ["edit-note:"]);
    });

    test("another row takes the place of the source's one, also when the user moved the day far", () async {
      await scan([row(20, -80, "GREEN MARKET", pending: true)]);
      await edit("GREEN", date: dec(2));
      String pk = (await only()).externalTransactionPk;
      await scan([row(20, -80, "GREEN MARKET CENTRAL")], readDays: {19, 20, 21});
      ExternalTransaction x = await only();
      expect((x.externalTransactionPk, x.eventDate, x.counterparty), (pk, dec(2), "GREEN MARKET CENTRAL"));
      // Another source may know the day that the user gave it.
      await import(ExternalSourceKind.statement, [row(2, -80, "GREEN MARKET")]);
      expect((await only()).externalTransactionPk, pk);
    });

    test("an amount in another currency, and the account's amount beside it", () async {
      await f.notify([row(3, null, "CAFE AMSTEL", originalAmount: -12, originalCurrency: "EUR")]);
      await edit("AMSTEL", originalAmount: -15);
      ExternalTransaction x = await only();
      expect((x.amount, x.originalAmount, x.originalCurrency), (null, -15, "eur"));
      await edit("AMSTEL", amount: -74.55);
      x = await only();
      expect((x.amount, x.originalAmount), (-74.55, -15));
      // The statement has what the user typed, and joins.
      await import(ExternalSourceKind.statement, [row(4, -74.55, "CAFE AMSTEL")]);
      expect((await only()).externalTransactionPk, x.externalTransactionPk);
    });

    test("the way back leaves nothing of the edit", () async {
      await scan([row(3, -50, "TUDOR SAVA", note: "Card")]);
      ExternalTransaction before = await only();
      await edit("TUDOR", amount: 50, date: dec(5), name: "Tudor", note: "lunch");
      expect((await editableExternal(f.db, f.account, before.externalTransactionPk))!.isEdited, isTrue);
      await backToSource("TUDOR");
      ExternalTransaction after = await only();
      expect(after.copyWith(dateTimeModified: Value(before.dateTimeModified)), before);
      expect((await decision())!.rejectedEntryRefs, isEmpty);
      expect((await editableExternal(f.db, f.account, before.externalTransactionPk))!.isEdited, isFalse);

      // Typing the source's own values does the same.
      await edit("TUDOR", amount: 50);
      await edit("TUDOR", amount: -50);
      expect((await decision())!.rejectedEntryRefs, isEmpty);
    });

    test("what the user turned down for the row stays turned down", () async {
      await scan([row(3, -50, "TUDOR SAVA")]);
      await f.cashcaval("t1", "Tudor Sava", -50, dec(3));
      await f.run();
      await rejectCandidate(f.db, (await only()).externalTransactionPk, const CashcavalEntryRef(transactionPk: "t1"));
      await edit("TUDOR", note: "lunch");
      expect((await decision())!.rejectedEntryRefs, ["t:t1", "edit-note:lunch"]);
      expect(await linkOf(f.db, (await only()).externalTransactionPk), isNull);
    });
  });

  group("the bank connection", () {
    test("what it reported can't be edited, and what only the others reported can", () async {
      for (ExternalSourceKind kind in ExternalSourceKind.values) {
        await import(kind, [row(3 + 3 * kind.index, -10.0 - kind.index, "SHOP ${kind.name.toUpperCase()}")]);
      }
      expect({
        for (ExternalTransaction x in await all())
          for (ExternalSourceKind kind in ExternalSourceKind.values)
            if (x.sourceKinds == 1 << kind.index) kind: canEditExternal(x),
      }, {
        for (ExternalSourceKind kind in ExternalSourceKind.values)
          kind: kind != ExternalSourceKind.psd2 && kind != ExternalSourceKind.api,
      });
    });

    test("its amount and day count once it reports an edited payment, and the name and note stay", () async {
      await scan([row(3, -200, "ROADSIDE FUEL", pending: true)]);
      await edit("ROADSIDE", amount: -143.5, date: dec(2), name: "Fuel", note: "for the trip");
      await import(ExternalSourceKind.psd2, [row(3, -143.5, "ROADSIDE FUEL")]);
      ExternalTransaction x = await only();
      expect([x.amount, x.eventDate, x.displayName, x.note], [-143.5, dec(3), "Fuel", "for the trip"]);
      expect((await editableExternal(f.db, f.account, x.externalTransactionPk))!.isEdited, isTrue);
      await backToSource("ROADSIDE");
      expect(((await only()).displayName, (await only()).note), ("Roadside Fuel", null));
    });

    test("its day counts, and not the day that the scan got wrong", () async {
      await scan([row(3, -50, "GREEN MARKET")]);
      await edit("GREEN", date: dec(5));
      await import(ExternalSourceKind.psd2, [row(5, -50, "GREEN MARKET")]);
      expect((await only()).eventDate, dec(5));
      await repairExternalAccounts(f.db);
      expect((await only()).eventDate, dec(5));
    });

    test("the edited day stays while the bank states only the day of the booking", () async {
      await scan([row(3, -50, "GREEN MARKET")]);
      await edit("GREEN", date: dec(5));
      await import(ExternalSourceKind.psd2, [
        ParsedRow(
          eventDate: dec(7),
          eventDateFromBooking: true,
          bookingDate: dec(7),
          amount: -50,
          counterparty: "GREEN MARKET",
          sourceId: "b1",
        ),
      ]);
      ExternalTransaction x = await only();
      expect((x.eventDate, x.bookingDate), (dec(5), dec(7)));
    });

    test("an API's amount counts, and not the one that a statement got wrong", () async {
      await import(ExternalSourceKind.statement, [row(3, -50, "TUDOR SAVA")]);
      await edit("TUDOR", amount: 50);
      await import(ExternalSourceKind.api, [row(3, 50, "TUDOR SAVA")]);
      ExternalTransaction x = await only();
      expect((x.amount, x.sourcesDisagree), (50, false));
    });

    test("splitting off the scan's row takes the edited sign along", () async {
      await scan([row(3, -50, "TUDOR SAVA")]);
      await edit("TUDOR", amount: 50, name: "Tudor");
      await import(ExternalSourceKind.psd2, [row(3, 50, "TUDOR SAVA")]);
      String pk = (await only()).externalTransactionPk;
      ExternalSourceRow app = (await sourceRows()).firstWhere((r) => r.amount == -50);
      String? created = await splitExternalSources(f.db, pk, {app.externalSourceRowPk});
      Map<String, ExternalTransaction> now = {
        for (ExternalTransaction x in await all()) x.externalTransactionPk: x,
      };
      expect((now[created]!.amount, now[created]!.displayName), (50, "Tudor Sava"));
      expect((now[pk]!.amount, now[pk]!.displayName), (50, "Tudor"));
    });
  });

  group("links", () {
    test("a link stays when the sign turns, the queue asks, and Use Bank Amount turns the entry", () async {
      await scan([row(3, -50, "TUDOR SAVA")]);
      await f.cashcaval("t1", "Tudor Sava", -50, dec(3));
      String pk = (await only()).externalTransactionPk;
      await linkExternal(f.db, pk, const CashcavalEntryRef(transactionPk: "t1"));
      await edit("TUDOR", amount: 50);
      expect((await linkOf(f.db, pk))?.key, "t:t1");
      ReviewQueue queue = await loadReviewQueue(f.db, f.account, now: dec(4));
      expect([for (ConflictCard c in queue.conflicts) c.kind], [ExternalConflict.amountsDiffer]);
      expect(await useBankAmount(f.db, [pk]), isTrue);
      Transaction t = (await f.db.tryGetTransactionFromPk("t1"))!;
      expect((t.amount, t.income), (50, true));
      expect((await loadReviewQueue(f.db, f.account, now: dec(4))).conflicts, isEmpty);
    });

    test("an automatic link becomes the user's, so that the queue can ask about it", () async {
      await scan([row(3, -50, "GREEN MARKET")]);
      await f.cashcaval("t1", "Green Market", -50, dec(3));
      await f.run();
      String pk = (await only()).externalTransactionPk;
      expect((await linkOf(f.db, pk))?.origin, LinkOrigin.automatic);
      await edit("GREEN", amount: -55);
      expect((await linkOf(f.db, pk))?.origin, LinkOrigin.confirmed);
      ReviewQueue queue = await loadReviewQueue(f.db, f.account, now: dec(4));
      expect([for (ConflictCard c in queue.conflicts) c.kind], [ExternalConflict.amountsDiffer]);
    });

    test("a difference that the user accepted counts for the old amount alone", () async {
      await scan([row(3, -50, "GREEN MARKET")]);
      await f.cashcaval("t1", "Green Market", -45, dec(3));
      String pk = (await only()).externalTransactionPk;
      await linkExternal(f.db, pk, const CashcavalEntryRef(transactionPk: "t1"));
      await acceptDifference(f.db, pk);
      await edit("GREEN", note: "lunch");
      expect((await loadReviewQueue(f.db, f.account, now: dec(4))).conflicts, isEmpty);
      await edit("GREEN", amount: -60);
      expect((await loadReviewQueue(f.db, f.account, now: dec(4))).conflicts, hasLength(1));
    });

    test("an open row matches by its edited amount", () async {
      await scan([row(3, -50, "TUDOR SAVA")]);
      await f.cashcaval("t1", "Tudor Sava", 50, dec(3));
      await f.run();
      String pk = (await only()).externalTransactionPk;
      expect(await linkOf(f.db, pk), isNull);
      await edit("TUDOR", amount: 50);
      expect((await linkOf(f.db, pk))?.key, "t:t1");
      await backToSource("TUDOR");
      expect((await loadReviewQueue(f.db, f.account, now: dec(4))).conflicts, hasLength(1));
    });

    test("a payment and its refund let go of each other while they don't cancel out", () async {
      await scan([row(3, -14.12, "ZIPRIDE"), row(4, 14.12, "ZIPRIDE")]);
      List<ExternalTransaction> two = await all();
      await linkPair(f.db, two.first.externalTransactionPk, two.last.externalTransactionPk);
      Future<bool> paired() async => await counterpartOf(f.db, two.first.externalTransactionPk) != null;
      expect(await paired(), isTrue);
      await storeEdits(f.db, f.account, two.first.externalTransactionPk, const EditedValues(amount: -20));
      expect(await paired(), isFalse);
      expect((await loadReviewQueue(f.db, f.account, now: dec(5))).unmatched, hasLength(2));
      await storeEdits(f.db, f.account, two.first.externalTransactionPk, EditedValues.none);
      expect(await paired(), isTrue);
    });

    test("an ignored row stays ignored", () async {
      await scan([row(3, -50, "TUDOR SAVA")]);
      await ignoreExternal(f.db, (await only()).externalTransactionPk, note: "not mine");
      await edit("TUDOR", amount: 50);
      ExternalMatchDecision d = (await decision())!;
      expect((d.kind, d.note), (ExternalDecisionKind.ignored, "not mine"));
    });
  });

  group("merging by hand", () {
    Future<void> twoNames() async {
      await scan([row(3, 500, "Card Refund")]);
      await import(ExternalSourceKind.statement, [row(3, -500, "ANA MARIN", note: "Rent")]);
      expect(await all(), hasLength(2));
    }

    test("the edited sign lets two rows merge, and the typed name goes with the picked title", () async {
      await twoNames();
      List<String> pks = [for (ExternalTransaction x in await all()) x.externalTransactionPk];
      expect((await planManualMerge(f.db, pks))!.refusal, MergeRefusal.direction);
      await edit("Card Refund", amount: -500, name: "Rent for December");
      ManualMergePlan plan = (await planManualMerge(f.db, pks))!;
      String app = (await f.external("Card Refund")).externalTransactionPk;
      expect((plan.refusal, plan.merged.amount, plan.merged.sourcesDisagree), (null, -500, false));
      expect(plan.primaryPk, app);

      Map<String, String> names = {};
      for (String primary in pks) {
        ManualMerge merge = (await mergeExternals(f.db, pks, primaryPk: primary))!;
        ExternalTransaction x = await only();
        expect((x.amount, x.note), (-500, "Rent"));
        names[primary] = x.displayName!;
        await undoManualMerge(f.db, merge);
        expect({for (ExternalTransaction x in await all()) (x.amount, x.displayName)},
            {(-500.0, "Rent for December"), (-500.0, "Ana Marin")});
      }
      expect(names, {
        for (String pk in pks) pk: pk == app ? "Rent for December" : "Ana Marin",
      });
    });

    test("the merged one keeps the edit after the next import of both sources", () async {
      await twoNames();
      await edit("Card Refund", amount: -500);
      List<String> pks = [for (ExternalTransaction x in await all()) x.externalTransactionPk];
      await mergeExternals(f.db, pks, primaryPk: pks.first);
      await scan([row(3, 500, "Card Refund")], readDays: {2, 3, 4});
      await import(ExternalSourceKind.statement, [row(3, -500, "ANA MARIN", note: "Rent")]);
      expect((await only()).amount, -500);
      expect(await sourceRows(), hasLength(2));
    });

    test("a typed note stays with its transaction's title, and an empty one doesn't hide the other's", () async {
      await twoNames();
      await edit("Card Refund", amount: -500, note: "typed");
      List<String> pks = [for (ExternalTransaction x in await all()) x.externalTransactionPk];
      String app = (await f.external("Card Refund")).externalTransactionPk;
      ManualMerge merge = (await mergeExternals(f.db, pks, primaryPk: app))!;
      expect((await only()).note, "typed");
      await backToSource("Card Refund");
      expect((await only()).note, "Rent");
      await undoManualMerge(f.db, merge);
      await mergeExternals(f.db, pks, primaryPk: pks.firstWhere((pk) => pk != app));
      expect((await only()).note, "Rent");
    });
  });

  test("a row that the user inserted and a source joined can be edited, and its own row stays", () async {
    await insertTypedTransaction(
      f.db,
      f.account,
      TypedTransaction(amount: -52, date: dec(3), name: "Kiosk"),
      now: dec(3),
    );
    await f.notify([row(3, -52, "KIOSK 0042")]);
    expect((await only()).sourceKinds,
        1 << ExternalSourceKind.manual.index | 1 << ExternalSourceKind.notification.index);
    await edit("KIOSK", amount: -25);
    expect((await only()).amount, -25);
    expect([for (ExternalSourceRow r in await sourceRows()) r.amount], [-52, -52]);
  });

  test("the balance check counts the edited amount on the edited day", () async {
    // A statement that states only the day the bank booked the payment leaves its own day unsure.
    await import(ExternalSourceKind.statement, [
      ParsedRow(
        eventDate: dec(3),
        eventDateFromBooking: true,
        bookingDate: dec(3),
        amount: -50,
        counterparty: "TUDOR SAVA",
        lineText: "a",
      ),
    ]);
    Future<ExternalRowInput> input() async =>
        (await loadBalanceCheck(f.db, f.account, now: dec(9))).input.externals.single;
    expect(((await input()).amount, (await input()).dateFromBooking), (-50, true));
    await edit("TUDOR", amount: 50, date: dec(5));
    ExternalRowInput x = await input();
    expect((x.amount, x.eventDate, x.dateFromBooking), (50, dec(5), false));
    // The bank can't have booked the payment before the day it was made.
    expect(x.bookingDate, isNull);
  });

  test("the entries of an edit survive other edits of the decision, and other texts are none", () {
    const EditedValues none = EditedValues.none;
    EditedValues edits = EditedValues(
        amount: -12.5, originalAmount: 3, date: dec(5, 7, 30), timeKnown: true, name: "a:b", note: "");
    List<String> said = withEditedValues(["t:1", "title:edit", "note:x"], edits);
    expect(editedValuesOf(said), edits);
    expect(withEditedValues(said, none), ["t:1", "title:edit", "note:x"]);
    expect(editedValuesOf(["t:1", "title:edit-amount:5", "x:edit"]), none);
    expect(editedValuesOf(null), none);
    EditedValues day = EditedValues(date: dec(5));
    expect(editedValuesOf(withEditedValues(null, day)), day);
  });
}
