import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/balanceTransfer.dart' show roundToDecimals;
import 'package:budget/struct/external/cancelledPairs.dart' show noCounterpart;
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/merge.dart';
import 'package:budget/struct/external/statementRates.dart';
import 'package:budget/struct/external/typedRows.dart';
import 'package:drift/drift.dart';

// Editing external transactions (EA-72, docs/features/external-accounts.md §7.2.6). The sources' rows stay as they
// are, so that the next import finds them again. What the user changed is kept in the decision, and every device works
// out the shown values from both.

// Whether the user can edit an external transaction. The bank connection and the APIs are taken at their word.
bool canEditExternal(ExternalTransaction x) => !hasTrustedKind(x.sourceKinds);

// An external transaction that the user edited or may edit.
class EditableExternal {
  const EditableExternal({
    required this.shown,
    required this.source,
    required this.edits,
    required this.decimals,
  });

  // What it shows.
  final TypedTransaction shown;
  // What its sources say.
  final TypedTransaction source;
  // What the user changed.
  final EditedValues edits;
  // Those of the account's currency.
  final int decimals;

  // Whether it shows anything else than what its sources say.
  bool get isEdited => !editsBetween(source, shown, decimals: decimals).isEmpty;
}

// Returns the values of an external transaction for the form that edits it, or null when it is gone.
Future<EditableExternal?> editableExternal(
  FinanceDatabase db,
  ExternalAccount account,
  String externalTransactionPk,
) async =>
    editableFrom(db, account, externalTransactionPk, await db.externalAccountsDao.decisionOf(externalTransactionPk));

// The same for a caller that has read the decision.
Future<EditableExternal?> editableFrom(
  FinanceDatabase db,
  ExternalAccount account,
  String externalTransactionPk,
  ExternalMatchDecision? decision,
) async {
  ExternalImporter importer = ExternalImporter(db);
  MergedValues? source = await importer.sourceValuesOf(externalTransactionPk, account, decision);
  if (source == null) return null;
  EditedValues edits = editedValuesOf(decision?.rejectedEntryRefs);
  return EditableExternal(
    shown: _formOf(source.withEdits(edits)),
    source: _formOf(source),
    edits: edits,
    decimals: await importer.decimalsOf(account),
  );
}

TypedTransaction _formOf(MergedValues v) => TypedTransaction(
      amount: v.amount,
      originalAmount: v.originalAmount,
      originalCurrency: v.originalCurrency,
      date: v.eventDate,
      timeKnown: v.eventTimeKnown,
      name: v.displayName ?? v.counterparty ?? "",
      note: v.note ?? "",
    );

// Returns what `typed` changes about `source`, the values that the sources give. A value that is the same follows the
// sources, also when they change it later.
EditedValues editsBetween(TypedTransaction source, TypedTransaction typed, {required int decimals}) {
  bool same(double? a, double? b, int decimals) =>
      a == b || (a != null && b != null && (a - b).abs() < 0.5 / pow(10, decimals));
  bool sameDate = typed.timeKnown == source.timeKnown &&
      (typed.timeKnown
          ? typed.date.difference(source.date).inSeconds == 0
          : dayGap(typed.date, source.date) == 0);
  String name = typed.name.trim();
  String note = typed.note.trim();
  return EditedValues(
    amount: typed.amount == null || same(typed.amount, source.amount, decimals)
        ? null
        : roundToDecimals(typed.amount!, decimals),
    originalAmount:
        same(typed.originalAmount, source.originalAmount, 2) ? null : typed.originalAmount,
    date: sameDate
        ? null
        : typed.timeKnown
        ? typed.date
        : DateTime(typed.date.year, typed.date.month, typed.date.day),
    timeKnown: !sameDate && typed.timeKnown,
    name: name.isEmpty || name == source.name.trim() ? null : name,
    note: note == source.note.trim() ? null : note,
  );
}

// Gives an external transaction the values that the user typed. Returns the key of the external transaction that has
// its rows afterwards: with its new values, it can be a payment that the list already had. Returns null when it is
// gone.
Future<String?> editExternal(
  FinanceDatabase db,
  ExternalAccount account,
  String externalTransactionPk,
  TypedTransaction typed,
) async {
  EditableExternal? stored = await editableExternal(db, account, externalTransactionPk);
  if (stored == null) return null;
  return storeEdits(db, account, externalTransactionPk, editsBetween(stored.source, typed, decimals: stored.decimals));
}

// Stores `edits` in place of those that an external transaction has, and works out its values, its links and the
// balances again. With EditedValues.none it shows what its sources say. A link stays, also when the amounts no longer
// agree: the review queue then asks about it. An automatic one becomes the user's, because the matching may not make
// it again.
Future<String?> storeEdits(
  FinanceDatabase db,
  ExternalAccount account,
  String externalTransactionPk,
  EditedValues edits,
) async {
  ExternalAccountsDao dao = db.externalAccountsDao;
  if (await dao.getTransaction(externalTransactionPk) == null) return null;
  ExternalMatchDecision? decision = await dao.decisionOf(externalTransactionPk);
  EditedValues before = editedValuesOf(decision?.rejectedEntryRefs);
  if (edits == before) return externalTransactionPk;
  List<ExternalSourceRow> rows = await dao.watchRowsOf(externalTransactionPk).first;
  if (rows.isEmpty) return null;
  EffectiveLink? link = await linkOf(db, externalTransactionPk);
  bool linkedByItself = link?.origin == LinkOrigin.automatic;
  bool sameAmounts = edits.amount == before.amount && edits.originalAmount == before.originalAmount;
  await db.transaction(() async {
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(ExternalMatchDecisionsCompanion(
          externalTransactionFk: Value(externalTransactionPk),
          externalAccountFk: Value(account.externalAccountPk),
          kind: Value(linkedByItself
              ? ExternalDecisionKind.confirmed
              : decision?.kind ?? ExternalDecisionKind.rejected),
          entryRef: Value(linkedByItself ? link!.ref : decision?.entryRef),
          pairedExternalFk: Value(decision?.pairedExternalFk ?? noCounterpart),
          rejectedEntryRefs: Value(withEditedValues(decision?.rejectedEntryRefs, edits)),
          acceptedDifference: Value(sameAmounts && (decision?.acceptedDifference ?? false)),
          dismissedConflicts: Value(decision?.dismissedConflicts ?? 0),
          note: Value(decision?.note),
          dateTimeModified: Value(DateTime.now()),
        ));
    ExternalImporter importer = ExternalImporter(db);
    MergeContext context = await importer.contextFor(account);
    await importer.recompute(externalTransactionPk, context);
    await importer.consolidateAccount(account.externalAccountPk, context: context);
  });
  String? now = await externalOfRow(db, rows.first.externalSourceRowPk);
  if (now != null) await syncStatementRate(db, now);
  await runMatchingForAccount(db, account.externalAccountPk);
  return now;
}
