import 'dart:convert';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, ResolvedEntry, resolveEntry;
import 'package:budget/struct/databaseErrors.dart';
import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:budget/struct/external/datedAmounts.dart';
import 'package:budget/struct/external/deletedRows.dart';
import 'package:budget/struct/external/editedValues.dart';
import 'package:budget/struct/external/merge.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/cancelledPairs.dart' show namesCounterpart, noCounterpart;
import 'package:budget/struct/external/linkState.dart' show postingDelayPairs;
import 'package:budget/struct/external/links.dart' show EffectiveLink, LinkOrigin, effectiveLink;
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAll;
import 'package:budget/struct/external/pickedTexts.dart';
import 'package:budget/struct/external/postingDelay.dart';
import 'package:budget/struct/external/replacement.dart';
import 'package:budget/struct/external/scannedDays.dart';
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:drift/drift.dart';

// Applies imports of external rows to the database (docs/features/external-accounts.md §7.2, §7.3):
// one import runs in one database transaction that upserts and deletes the source's rows, merges
// the new rows into external transactions, recomputes their merged values and consolidates the
// account. Machine code writes a row only when a value changes, so devices that run the same steps
// on the same data don't keep re-uploading each other's output.

// A statement's own figures, as the preview checked them.
class ImportTotals {
  const ImportTotals({
    this.openingBalance,
    this.closingBalance,
    this.totalDebits,
    this.totalCredits,
    this.check = ExternalTotalsCheck.notApplicable,
  });
  final double? openingBalance;
  final double? closingBalance;
  final double? totalDebits;
  final double? totalCredits;
  final ExternalTotalsCheck check;
}

// One run of a source: the rows it read and what it covers.
class ExternalImportRequest {
  const ExternalImportRequest({
    required this.accountPk,
    required this.sourcePk,
    required this.rows,
    this.periodStart,
    this.periodEnd,
    this.complete = false,
    this.readDays = const {},
    this.fullDays = const {},
    this.shownUntil,
    this.totals = const ImportTotals(),
    this.fileName,
    this.fileSha256,
    this.parserId,
    this.keptCopy = ExternalKeptCopy.none,
    this.choices = ImportChoices.all,
  });
  final String accountPk;
  final String sourcePk;
  final List<ParsedRow> rows;
  // First and last covered day. A statement import replaces its source's rows in this period.
  final DateTime? periodStart;
  final DateTime? periodEnd;
  final bool complete;
  // The days a scan read in full, at midnight. A scan import replaces its source's rows on these days
  // and only adds and updates rows on its other days.
  final Set<DateTime> readDays;
  // The days of which a scan shows every payment, at midnight, and the moment up to which it does so for its own
  // day. They prove that a payment of the bank's is one that the scan lists (§7.2.3).
  final Set<DateTime> fullDays;
  final DateTime? shownUntil;
  final ImportTotals totals;
  final String? fileName;
  final String? fileSha256;
  final String? parserId;
  final ExternalKeptCopy keptCopy;
  final ImportChoices choices;
}

// What the user left out of an import. What is stored stays as it is there.
class ImportChoices {
  const ImportChoices({this.leftOut = const {}, this.kept = const {}});

  static const ImportChoices all = ImportChoices();

  // The positions of the rows that are not imported.
  final Set<int> leftOut;
  // The keys of the external transactions that the import doesn't change or delete.
  final Set<String> kept;
}

class ExternalImportResult {
  const ExternalImportResult({
    this.importPk,
    this.inserted = 0,
    this.updated = 0,
    this.deleted = 0,
    this.newTransactions = 0,
    this.joinedStored = false,
    this.refs = const [],
  });
  // Null when the import changed no rows and wrote no import row.
  final String? importPk;
  final int inserted;
  final int updated;
  final int deleted;
  final int newTransactions;
  // Whether a scan without new or changed rows proved that stored transactions are one.
  final bool joinedStored;
  // The reference of each row of the import, in order.
  final List<String> refs;

  bool get changedNothing => inserted == 0 && updated == 0 && deleted == 0 && !joinedStored;
}

// What an import does to one external transaction. `matched` was there before and shows the same values
// afterwards.
enum ImportChange { added, matched, changed, deleted }

// An external transaction before and after an import. `before` is null for a new one, `after` for a deleted
// one.
class ImportedTransaction {
  const ImportedTransaction({
    required this.change,
    this.before,
    this.after,
    this.leftOut = false,
    this.inCashcaval = false,
  });
  final ImportChange change;
  final ExternalTransaction? before;
  final ExternalTransaction? after;
  // The import does nothing for it, because the user left it out.
  final bool leftOut;
  // The matching links it with a Cashcaval entry by itself, so it doesn't wait for a review.
  final bool inCashcaval;
}

// What an import does to the account's external transactions.
class ImportEffect {
  const ImportEffect({required this.rows, required this.others, this.listed = const {}});
  // One per row of the import, in order.
  final List<ImportedTransaction> rows;
  // The changed and deleted transactions that no row of the import belongs to, by date.
  final List<ImportedTransaction> others;
  // The keys of the transactions that were there before and that a row of the import belongs to.
  final Set<String> listed;

  bool get changesNothing => [...rows, ...others].every((t) => t.leftOut || t.change == ImportChange.matched);

  int count(ImportChange change) =>
      [...rows, ...others].where((t) => !t.leftOut && t.change == change).length;

  // How many of the new transactions the matching links by itself.
  int get newInCashcaval =>
      rows.where((t) => !t.leftOut && t.change == ImportChange.added && t.inCashcaval).length;
}

class _RolledBack implements Exception {
  const _RolledBack();
}

// Returns the modified time of a new version of a row whose last one is from `previous`: now, or a second after
// `previous` when that is later. Times are stored in whole seconds, and a sync keeps the version it has unless
// the other one is newer.
DateTime _newerThan(DateTime? previous) {
  DateTime now = DateTime.now();
  DateTime? next = previous?.add(const Duration(seconds: 1));
  return next != null && next.isAfter(now) ? next : now;
}

// Whether two versions of an external transaction look the same in a list: their name, amount, day and status.
bool _looksSame(ExternalTransaction a, ExternalTransaction b) =>
    a.displayName == b.displayName &&
    a.amount == b.amount &&
    a.originalAmount == b.originalAmount &&
    a.originalCurrency == b.originalCurrency &&
    dayGap(a.eventDate, b.eventDate) == 0 &&
    a.status == b.status;

// Returns the rule engine's view of a stored rename rule.
RenameRule renameRuleOf(MerchantRenameRule r) => RenameRule(
      pk: r.merchantRenameRulePk,
      pattern: r.pattern,
      displayName: r.displayName,
      categoryFk: r.categoryFk,
      subCategoryFk: r.subCategoryFk,
      externalAccountFk: r.externalAccountFk,
      appliesTo: r.appliesTo,
      origin: r.origin,
      enabled: r.enabled,
      priority: r.priority,
      examples: r.examples ?? const [],
      dateCreated: r.dateCreated,
    );

// Returns the merge's view of a stored source row.
MergeRow mergeRowOf(ExternalSourceRow r, ExternalSourceKind kind) => MergeRow(
      pk: r.externalSourceRowPk,
      sourcePk: r.externalSourceFk,
      sourceKind: kind,
      status: r.status,
      eventDate: r.eventDate,
      eventTimeKnown: r.eventTimeKnown,
      eventDateFromBooking: r.eventDateFromBooking,
      bookingDate: r.bookingDate,
      amount: r.amount,
      originalAmount: r.originalAmount,
      originalCurrency: r.originalCurrency,
      counterparty: r.counterparty,
      merchantKey: r.merchantKey,
      note: r.note,
      mcc: r.mcc,
      firstSeen: r.firstSeen,
    );

DateTime _midnight(DateTime d) => DateTime(d.year, d.month, d.day);

double _round(double value, int decimals) {
  num factor = pow(10, decimals);
  return (value * factor).roundToDouble() / factor;
}

class ExternalImporter {
  ExternalImporter(this.db, {this.convert});
  final FinanceDatabase db;
  // Converts original amounts for soft matches. Null for the rates of the app.
  final AmountConverter? convert;

  ExternalAccountsDao get dao => db.externalAccountsDao;

  // Returns the merge context of an account: its decimals, posting delay and merchant names.
  Future<MergeContext> contextFor(ExternalAccount account) async {
    List<(DateTime, DateTime)> pairs = await postingDelayPairs(db, account.externalAccountPk);
    return MergeContext(
      decimals: await decimalsOf(account),
      postingDelayDays: postingDelay(userDays: account.postingDelayDays, pairs: pairs),
      convert: convert ?? datedConverter(account.currency),
      linkedWorth: await _linkedWorth(account),
      scanned: await _scannedDays(account.externalAccountPk),
      names: await _namesFor(account),
    );
  }

  // Returns the function that gives a row of an account its display name.
  Future<MerchantName Function(MergeRow row)> _namesFor(ExternalAccount account) async {
    List<RenameRule> rules = (await dao.getRules()).map(renameRuleOf).toList();
    return (MergeRow row) {
      // What the user typed is a name already, not the text of a merchant.
      if (row.typed) return MerchantName((row.counterparty ?? "").trim() == "" ? null : row.counterparty);
      RenameRule? rule = winningRule(row.merchantKey ?? "", account.externalAccountPk,
          renameRuleAppliesToExternalRows, rules);
      if (rule != null) return MerchantName(rule.displayName, ruleFk: rule.pk);
      String counterparty = (row.counterparty ?? "").trim();
      return MerchantName(counterparty == "" ? null : fallbackMerchantName(counterparty));
    };
  }

  // Returns what the payments in another currency say that the external transactions linked to them are worth, for
  // those that have no amount in the account's currency.
  Future<Map<String, double>> _linkedWorth(ExternalAccount account) async {
    List<ExternalTransaction> open = await (db.select(db.externalTransactions)
          ..where((x) =>
              x.externalAccountFk.equals(account.externalAccountPk) &
              x.amount.isNull() &
              x.originalAmount.isNotNull()))
        .get();
    Map<String, double> worth = {};
    for (ExternalTransaction x in open) {
      CashcavalEntryRef? ref = (await linkOf(db, x.externalTransactionPk))?.ref;
      ResolvedEntry? entry = ref == null ? null : await resolveEntry(db, ref);
      if (entry != null && entry.estimated) worth[x.externalTransactionPk] = entry.total;
    }
    return worth;
  }

  // Returns the days that the account's scans read in full.
  Future<ScannedDays> _scannedDays(String accountPk) async {
    ExternalSource? scan = await (db.select(db.externalSources)
          ..where((s) => s.externalAccountFk.equals(accountPk) & s.kind.equalsValue(ExternalSourceKind.scan))
          ..limit(1))
        .getSingleOrNull();
    return scan == null ? ScannedDays.none : ScannedDays.fromConfig(dao.configOf(scan)[scannedDaysKey]);
  }

  Future<int> decimalsOf(ExternalAccount account) async =>
      (await db.getWalletInstanceOrNull(account.walletFk))?.decimals ?? 2;

  // Adds `days` to those that the scan source read in full, and `until` for the day of the scan. Returns whether
  // that says more than was known.
  Future<bool> _learnScannedDays(ExternalSource source, Set<DateTime> days, DateTime? until) async {
    ScannedDays known = ScannedDays.fromConfig(dao.configOf(source)[scannedDaysKey]);
    ScannedDays learned = known.including(days, until: until);
    if (days.every(known.contains) && learned.until == known.until) return false;
    await dao.setSourceConfig(source.externalSourcePk, scannedDaysKey, learned.toConfig());
    return true;
  }

  Future<Map<String, ExternalSourceKind>> _sourceKinds(String accountPk) async => {
        for (ExternalSource s in await dao.getSources(accountPk)) s.externalSourcePk: s.kind,
      };

  Future<Map<String, ListingImport>> _importsOf(String sourcePk) async => {
        for (ExternalImport i in await (db.select(db.externalImports)
              ..where((i) => i.externalSourceFk.equals(sourcePk)))
            .get())
          i.externalImportPk:
              ListingImport(
                pk: i.externalImportPk,
                periodStart: i.periodStart,
                periodEnd: i.periodEnd,
                openingBalance: i.totalsCheck == ExternalTotalsCheck.passed ? i.openingBalance : null,
                closingBalance: i.totalsCheck == ExternalTotalsCheck.passed ? i.closingBalance : null,
              ),
      };

  Future<List<ExternalSourceRow>> _rowsOf(String externalTransactionPk) =>
      (db.select(db.externalSourceRows)
            ..where((r) => r.externalTransactionFk.equals(externalTransactionPk)))
          .get();

  // Returns the decisions of an account that can hold a title or a note that the user picked, or an edit.
  Future<Map<String, ExternalMatchDecision>> _saidByUser(String accountPk) async => {
        for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
              ..where((d) => d.externalAccountFk.equals(accountPk) & d.rejectedEntryRefs.isNotNull()))
            .get())
          d.externalTransactionFk: d,
      };

  // Returns what the sources of an external transaction say about it, under the title that the user picked in its
  // `decision`, without what the user edited. Null when it has no rows.
  Future<MergedValues?> sourceValuesOf(
    String externalTransactionPk,
    ExternalAccount account,
    ExternalMatchDecision? decision,
  ) async {
    Map<String, ExternalSourceKind> kinds = await _sourceKinds(account.externalAccountPk);
    List<MergeRow> rows = _mergeRows(await _rowsOf(externalTransactionPk), kinds);
    if (rows.isEmpty) return null;
    return mergeValues(
      rows,
      names: await _namesFor(account),
      decimals: await decimalsOf(account),
      picked: pickedTextsOf(decision),
    );
  }

  MergedValues _sourceValues(List<MergeRow> rows, MergeContext context, ExternalMatchDecision? decision) =>
      mergeValues(rows, names: context.names, decimals: context.decimals, picked: pickedTextsOf(decision));

  EditedValues _editsOf(ExternalMatchDecision? decision) => editedValuesOf(decision?.rejectedEntryRefs);

  // Returns the source rows of an account by their external transaction.
  Future<Map<String, List<ExternalSourceRow>>> _rowsByTransaction(String accountPk) async {
    Map<String, List<ExternalSourceRow>> rows = {};
    for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
          ..where((r) => r.externalAccountFk.equals(accountPk) & r.externalTransactionFk.isNotNull()))
        .get()) {
      rows.putIfAbsent(r.externalTransactionFk!, () => []).add(r);
    }
    return rows;
  }

  // Applies one import. Returns what changed; an import that changes nothing writes nothing.
  Future<ExternalImportResult> apply(ExternalImportRequest request) {
    return db.transaction(() async {
      ExternalAccount account = (await dao.getAccount(request.accountPk))!;
      ExternalSource source = (await dao.getSource(request.sourcePk))!;
      bool scan = source.kind == ExternalSourceKind.scan;
      // A day of which the user left a row out isn't one that the app lists in full.
      Set<DateTime> leftOutDays = {
        for (int i in request.choices.leftOut) _midnight(request.rows[i].eventDate),
      };
      DateTime? until = request.shownUntil;
      bool learned = scan &&
          await _learnScannedDays(source, request.fullDays.difference(leftOutDays),
              until == null || leftOutDays.contains(_midnight(until)) ? null : until);
      // Rows that two devices stored each on their own go first, so that no step below meets one that is
      // about to go.
      await _dropRepeatedRows(account.externalAccountPk);
      MergeContext context = await contextFor(account);
      Map<String, ExternalSourceKind> kinds = await _sourceKinds(account.externalAccountPk);
      int decimals = context.decimals;
      List<ParsedRow> rows = [
        for (ParsedRow row in request.rows)
          row..amount = row.amount == null ? null : _round(row.amount!, decimals),
      ];
      List<ExternalSourceRow> stored = await dao.rowsOfSource(source.externalSourcePk);
      Map<String, ExternalSourceRow> storedByPk = {
        for (ExternalSourceRow s in stored) s.externalSourceRowPk: s,
      };
      Map<String, ListingImport> imports = source.kind == ExternalSourceKind.statement
          ? await _importsOf(source.externalSourcePk)
          : const {};
      List<StoredSourceRow> storedRefs = [
        for (ExternalSourceRow s in stored) _storedRow(s, imports[s.externalImportFk]),
      ];
      ListingImport? statement = source.kind == ExternalSourceKind.statement &&
              request.periodStart != null &&
              request.periodEnd != null
          ? ListingImport(
              pk: "",
              periodStart: request.periodStart!,
              periodEnd: request.periodEnd!,
              openingBalance:
                  request.totals.check == ExternalTotalsCheck.passed ? request.totals.openingBalance : null,
              closingBalance:
                  request.totals.check == ExternalTotalsCheck.passed ? request.totals.closingBalance : null,
            )
          : null;
      List<String> refs = sourceRefs(source.kind, rows, decimals: decimals);
      if (statement != null) {
        var beside =
            statementsBeside(stored: storedRefs, rows: rows, statement: statement, decimals: decimals);
        refs = statementRefs(
            stored: storedRefs, rows: rows, statement: statement, beside: beside, decimals: decimals);
        // The plan leaves the payments of these statements alone.
        storedRefs = [
          for (StoredSourceRow s in storedRefs)
            if (!beside.before.contains(s.listedBy?.pk) && !beside.after.contains(s.listedBy?.pk)) s,
        ];
      }
      List<(String, ParsedRow)> incoming = [
        for (int i = 0; i < rows.length; i++) (refs[i], rows[i]),
      ];
      ReplacementPlan plan = statement != null
          ? planStatementReplacement(
              stored: storedRefs,
              incoming: incoming,
              periodStart: statement.periodStart,
              periodEnd: statement.periodEnd,
            )
          : source.kind == ExternalSourceKind.scan
          ? planScanReplacement(
              stored: storedRefs,
              incoming: incoming,
              readDays: request.readDays,
            )
          : source.kind == ExternalSourceKind.psd2 && request.periodStart != null
          ? planBankReplacement(
              stored: storedRefs,
              incoming: incoming,
              periodStart: request.periodStart!,
            )
          : planUpsert(stored: storedRefs, incoming: incoming);
      // The plan covers every row that the source lists. What the user left out then drops out of it, so that a
      // stored row that belongs to a left out one doesn't go as one that the source no longer lists.
      Set<String> leftOut = {for (int i in request.choices.leftOut) refs[i]};
      bool kept(String storedPk) =>
          request.choices.kept.contains(storedByPk[storedPk]!.externalTransactionFk);
      if (leftOut.isNotEmpty || request.choices.kept.isNotEmpty) {
        plan = ReplacementPlan(
          updates: [
            for ((String, String, ParsedRow) u in plan.updates)
              if (!leftOut.contains(u.$2) && !kept(u.$1)) u,
          ],
          inserts: [
            for ((String, ParsedRow) i in plan.inserts)
              if (!leftOut.contains(i.$1)) i,
          ],
          deletes: [
            for (String pk in plan.deletes)
              if (!kept(pk)) pk,
          ],
        );
      }

      List<(String, String, ParsedRow)> changedUpdates = [
        for ((String, String, ParsedRow) u in plan.updates)
          if (!_sameValues(storedByPk[u.$1]!, _companionOf(u.$3, u.$2, source, account)))
            u,
      ];
      // The scan's rows to delete in transactions that the bank's own books confirm, by transaction. The app no
      // longer lists such a payment, which says nothing against those books, so a row of them goes only when a
      // new one takes its place.
      Map<String, ExternalSourceRow> confirmed = scan
          ? await _confirmedByBank([for (String pk in plan.deletes) storedByPk[pk]!], kinds)
          : const {};
      // The rows of deleted transactions that the source no longer lists, by transaction. They stay, because the source
      // may list them again, and go when a new row takes their place, such as the booked one of a pending payment.
      Map<String, DateTime> deletedAt = await _deletionTimes(account.externalAccountPk);
      Set<String> listed = {for ((String, String, ParsedRow) u in plan.updates) u.$1};
      Map<String, List<ExternalSourceRow>> held = {};
      for (ExternalSourceRow row in stored) {
        String? pk = row.externalTransactionFk;
        if (deletedAt[pk] == null || confirmed[pk]?.externalSourceRowPk == row.externalSourceRowPk) continue;
        if (plan.deletes.contains(row.externalSourceRowPk) ||
            (!listed.contains(row.externalSourceRowPk) && _isMissing(row, source, request.periodStart))) {
          held.putIfAbsent(pk!, () => []).add(row);
        }
      }
      List<String> deletes = [
        for (String pk in plan.deletes)
          if (confirmed[storedByPk[pk]!.externalTransactionFk]?.externalSourceRowPk != pk &&
              !held.containsKey(storedByPk[pk]!.externalTransactionFk))
            pk,
      ];
      if (plan.inserts.isEmpty && deletes.isEmpty && changedUpdates.isEmpty) {
        // The scan may still prove that two stored transactions are one.
        return ExternalImportResult(
          joinedStored: learned &&
              await consolidateAccount(account.externalAccountPk, context: context, kinds: kinds) > 0,
          refs: refs,
        );
      }

      DateTime now = DateTime.now();
      String importPk = uuid.v4();
      await db.into(db.externalImports).insert(ExternalImportsCompanion.insert(
            externalImportPk: Value(importPk),
            externalSourceFk: source.externalSourcePk,
            externalAccountFk: account.externalAccountPk,
            periodStart: request.periodStart ?? _earliest(rows) ?? now,
            periodEnd: request.periodEnd ?? _latest(rows) ?? now,
            complete: request.complete,
            status: ExternalImportStatus.applied,
            openingBalance: Value(request.totals.openingBalance),
            closingBalance: Value(request.totals.closingBalance),
            totalDebits: Value(request.totals.totalDebits),
            totalCredits: Value(request.totals.totalCredits),
            totalsCheck: request.totals.check,
            fileName: Value(request.fileName),
            fileSha256: Value(request.fileSha256),
            parserId: Value(request.parserId),
            rowCount: rows.length - leftOut.length,
            keptCopy: Value(request.keptCopy),
            dateTimeModified: Value(now),
          ));

      // Rows the source no longer lists go, each with a delete log. Their external transactions
      // remember the rows they lost, so the new rows can rejoin them first.
      Map<String, List<ExternalSourceRow>> lost = {};
      for (String pk in deletes) {
        ExternalSourceRow row = storedByPk[pk]!;
        if (row.externalTransactionFk != null) {
          lost.putIfAbsent(row.externalTransactionFk!, () => []).add(row);
        }
        await db.createDeleteLog(DeleteLogType.ExternalSourceRow, pk);
        await (db.delete(db.externalSourceRows)
              ..where((r) => r.externalSourceRowPk.equals(pk)))
            .go();
      }

      Set<String> touched = {
        ...lost.keys,
        for ((String, String, ParsedRow) u in changedUpdates) ?storedByPk[u.$1]!.externalTransactionFk,
      };
      List<String> newPks = [for (int i = 0; i < plan.inserts.length; i++) uuid.v4()];
      // A statement has hundreds of rows, so they are written in batches, not one by one.
      await db.batch((batch) {
        for ((String, String, ParsedRow) u in changedUpdates) {
          batch.update(
            db.externalSourceRows,
            _companionOf(u.$3, u.$2, source, account).copyWith(
              externalImportFk: Value(importPk),
              dateTimeModified: Value(now),
            ),
            where: (r) => r.externalSourceRowPk.equals(u.$1),
          );
        }
        batch.insertAll(db.externalSourceRows, [
          for (var (int i, (String, ParsedRow) entry) in plan.inserts.indexed)
            _companionOf(entry.$2, entry.$1, source, account).copyWith(
              externalSourceRowPk: Value(newPks[i]),
              externalImportFk: Value(importPk),
              firstSeen: Value(now),
              dateTimeModified: Value(now),
            ),
        ]);
      });
      Map<String, ExternalSourceRow> written = {
        if (newPks.isNotEmpty)
          for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
                ..where((r) => r.externalImportFk.equals(importPk)))
              .get())
            r.externalSourceRowPk: r,
      };
      List<MergeRow> newRows = [for (String pk in newPks) mergeRowOf(written[pk]!, source.kind)];

      int founded = 0;
      int replaced = 0;
      if (newRows.isNotEmpty) {
        DateTime from = newRows.map((r) => r.eventDate).reduce((a, b) => a.isBefore(b) ? a : b);
        DateTime to = newRows.map((r) => r.eventDate).reduce((a, b) => a.isAfter(b) ? a : b);
        Map<String, ExternalMatchDecision> said = await _saidByUser(account.externalAccountPk);
        // A transaction that the user gave another day can be far from the day that its sources know.
        List<String> redated = [
          for (ExternalMatchDecision d in said.values)
            if (_editsOf(d).date != null) d.externalTransactionFk,
        ];
        List<ExternalTransaction> nearby = await (db.select(db.externalTransactions)
              ..where((t) =>
                  t.externalAccountFk.equals(account.externalAccountPk) &
                  (t.externalTransactionPk.isIn(redated) |
                      t.eventDate.isBiggerOrEqualValue(
                              from.subtract(const Duration(days: mergeCandidateDays + 1))) &
                          t.eventDate.isSmallerOrEqualValue(
                              to.add(const Duration(days: mergeCandidateDays + 1))))))
            .get();
        List<MergeCandidate> candidates = [];
        List<MergeCandidate> preferred = [];
        // The new rows have no transaction yet, so none of them is among these.
        Map<String, List<ExternalSourceRow>> rowsByTx = await _rowsByTransaction(account.externalAccountPk);
        // Half of a split takes new rows while the other halves have all of theirs. When one lost a row in this import,
        // a new row may come in its place under another name, and this half would swallow that payment. One whose other
        // half is gone, or unknown, stays closed for the same reason. So do all while any locked one lost a row, which
        // may be a part that the keys don't name.
        bool losing(String pk) => lost.containsKey(pk) || held.containsKey(pk) || confirmed.containsKey(pk);
        bool open(String pk) =>
            !nearby.any((t) => t.mergeLocked && t.externalTransactionPk != pk && losing(t.externalTransactionPk)) &&
            (otherHalvesOf(pk, {...rowsByTx.keys, ...lost.keys})?.every((half) => !losing(half)) ?? false);
        for (ExternalTransaction t in nearby) {
          List<ExternalSourceRow> current = (rowsByTx[t.externalTransactionPk] ?? const <ExternalSourceRow>[])
              .where((r) =>
                  confirmed[t.externalTransactionPk]?.externalSourceRowPk != r.externalSourceRowPk &&
                  !(held[t.externalTransactionPk]?.contains(r) ?? false))
              .toList();
          List<ExternalSourceRow>? gone = lost[t.externalTransactionPk] ?? held[t.externalTransactionPk];
          bool deleted = deletedAt.containsKey(t.externalTransactionPk);
          if (current.isEmpty && gone == null) continue;
          List<MergeRow> rowsOf(List<ExternalSourceRow> rows) => [
            for (ExternalSourceRow r in rows) mergeRowOf(r, kinds[r.externalSourceFk] ?? source.kind),
          ];
          List<MergeRow> valueRows = rowsOf(current.isEmpty ? gone! : current);
          MergeCandidate candidate = MergeCandidate(
            pk: t.externalTransactionPk,
            values: _sourceValues(valueRows, context, said[t.externalTransactionPk]),
            edits: _editsOf(said[t.externalTransactionPk]),
            rows: rowsOf([...current, ...?gone]),
            gone: rowsOf(gone ?? const []),
            sourcePks: current.map((r) => r.externalSourceFk).toSet(),
            mergeLocked: t.mergeLocked && !open(t.externalTransactionPk),
            deleted: deleted,
            firstSeen: firstSeenOf(t.dateCreated, valueRows),
            typedAt: typedAtOf(valueRows),
          );
          // A deleted one competes with the others, so that a new row rather goes to one that the user kept.
          (current.isEmpty && !deleted ? preferred : candidates).add(candidate);
        }
        List<MergeAssignment> assignments = _renamed(
          assignBatch(newRows, candidates, context, preferred: preferred),
          confirmed,
          candidates,
          context,
        );
        for (MergeAssignment a in assignments) {
          // A new row of the scan takes the place of the one that the app no longer lists.
          if (confirmed[a.externalTransactionPk] case ExternalSourceRow old) {
            await dao.deleteRow(old.externalSourceRowPk);
            replaced++;
          }
          for (ExternalSourceRow old in held[a.externalTransactionPk] ?? const []) {
            await dao.deleteRow(old.externalSourceRowPk);
            replaced++;
          }
          if (a.isNew) {
            founded++;
          } else {
            touched.add(a.externalTransactionPk);
          }
        }
        await db.batch((batch) {
          batch.insertAll(db.externalTransactions, [
            for (MergeAssignment a in assignments)
              if (a.isNew)
                _transactionCompanion(
                  a.externalTransactionPk,
                  account.externalAccountPk,
                  mergeValues([a.row], names: context.names, decimals: decimals),
                  dateCreated: a.row.firstSeen,
                  now: now,
                ),
          ]);
          for (MergeAssignment a in assignments) {
            batch.update(
              db.externalSourceRows,
              ExternalSourceRowsCompanion(externalTransactionFk: Value(a.externalTransactionPk)),
              where: (r) => r.externalSourceRowPk.equals(a.row.pk),
            );
          }
        });
      }

      await _recomputeAll(touched, account.externalAccountPk, context, kinds);
      await dao.deleteEmptyTransactions(lost.keys);
      await consolidateAccount(account.externalAccountPk, context: context, kinds: kinds);

      return ExternalImportResult(
        importPk: importPk,
        inserted: plan.inserts.length,
        updated: changedUpdates.length,
        deleted: deletes.length + replaced,
        newTransactions: founded,
        refs: refs,
      );
    });
  }

  // Returns when the user deleted each of the deleted transactions of an account.
  Future<Map<String, DateTime>> _deletionTimes(String accountPk) async => {
        for (ExternalMatchDecision d in await dao.deletionsOf(accountPk).get())
          d.externalTransactionFk: deletedAtOf(d)!,
      };

  // Whether a bank fetch that starts on `periodStart` should have listed a booked row that it left out. The bank then
  // lists the payment under another reference, or no longer.
  bool _isMissing(ExternalSourceRow row, ExternalSource source, DateTime? periodStart) =>
      source.kind == ExternalSourceKind.psd2 &&
      periodStart != null &&
      dayGap(periodStart, row.eventDate) >= 0 &&
      dayGap(periodStart, row.bookingDate ?? row.eventDate) >= 0;

  // Returns those of a scan's `rows` that sit in a transaction which a statement or a booked row of the bank
  // connection confirms, by transaction.
  Future<Map<String, ExternalSourceRow>> _confirmedByBank(
    List<ExternalSourceRow> rows,
    Map<String, ExternalSourceKind> kinds,
  ) async {
    Map<String, ExternalSourceRow> out = {};
    for (ExternalSourceRow row in rows) {
      String? pk = row.externalTransactionFk;
      if (pk == null) continue;
      bool confirms(ExternalSourceRow r) =>
          r.status == ExternalRowStatus.booked && kinds[r.externalSourceFk] != null && isBankKind(kinds[r.externalSourceFk]!);
      if ((await _rowsOf(pk)).any(confirms)) out[pk] = row;
    }
    return out;
  }

  // Gives a new row of a scan the place of a confirmed one that the app no longer lists, when the app only
  // shows another name for it: it is the one new row of that day and amount, and no other payment of the bank's
  // own books can be it. The other assignments stay.
  List<MergeAssignment> _renamed(
    List<MergeAssignment> assignments,
    Map<String, ExternalSourceRow> confirmed,
    List<MergeCandidate> candidates,
    MergeContext context,
  ) {
    if (confirmed.isEmpty) return assignments;
    Set<String> taken = {for (MergeAssignment a in assignments) if (!a.isNew) a.externalTransactionPk};
    bool same(DateTime day, double? amount, MergeRow row) =>
        amount != null &&
        row.amount != null &&
        dayGap(day, row.eventDate) == 0 &&
        (amount - row.amount!).abs() <= context.halfMinor;
    return [
      for (MergeAssignment a in assignments)
        () {
          if (!a.isNew || a.row.status == ExternalRowStatus.voided) return a;
          List<String> places = [
            for (MapEntry<String, ExternalSourceRow> e in confirmed.entries)
              if (!taken.contains(e.key) && same(e.value.eventDate, e.value.amount, a.row)) e.key,
          ];
          bool rival = assignments.any((o) => o != a && o.isNew && same(a.row.eventDate, a.row.amount, o.row)) ||
              candidates.any((c) =>
                  !confirmed.containsKey(c.pk) &&
                  !taken.contains(c.pk) &&
                  c.values.hasBank &&
                  !c.values.hasScan &&
                  same(c.values.eventDate, c.values.amount, a.row));
          return places.length == 1 && !rival ? MergeAssignment(a.row, places.single, isNew: false) : a;
        }(),
    ];
  }

  // Returns what `apply` would do to the account's external transactions. It applies the import and takes it
  // back, so the answer is what the import does, and nothing is written. `linkedAfter` runs before that and
  // returns the keys of the transactions that have a Cashcaval entry then.
  Future<ImportEffect> tryOut(ExternalImportRequest request, {Future<Set<String>> Function()? linkedAfter}) async {
    late ImportEffect effect;
    Future<Map<String, ExternalTransaction>> transactions() async => {
          for (ExternalTransaction t in await (db.select(db.externalTransactions)
                ..where((t) => t.externalAccountFk.equals(request.accountPk)))
              .get())
            t.externalTransactionPk: t,
        };
    Future<List<ExternalSourceRow>> sourceRows() => (db.select(db.externalSourceRows)
          ..where((r) => r.externalAccountFk.equals(request.accountPk)))
        .get();
    try {
      await db.transaction(() async {
        Map<String, ExternalTransaction> before = await transactions();
        Map<String, String?> transactionBefore = {
          for (ExternalSourceRow r in await sourceRows()) r.externalSourceRowPk: r.externalTransactionFk,
        };
        List<String> refs = (await apply(request)).refs;
        Set<String> linked = await linkedAfter?.call() ?? const {};
        Map<String, ExternalTransaction> after = await transactions();
        List<ExternalSourceRow> rowsAfter = await sourceRows();

        Map<String, String?> byRef = {
          for (ExternalSourceRow r in rowsAfter)
            if (r.externalSourceFk == request.sourcePk) r.sourceRef: r.externalTransactionFk,
        };
        ImportedTransaction existing(ExternalTransaction old, ExternalTransaction now) => ImportedTransaction(
            change: _looksSame(old, now) ? ImportChange.matched : ImportChange.changed, before: old, after: now);
        // The transactions whose rows went to another one, by the one that has them now. They live on in it,
        // so they are not gone, and it is not new.
        Map<String?, String> joined = {
          for (ExternalSourceRow r in rowsAfter)
            if (transactionBefore[r.externalSourceRowPk] case String old when old != r.externalTransactionFk)
              r.externalTransactionFk: old,
        };
        Set<String> seen = {};
        List<ImportedTransaction> rows = [];
        for (var (int i, String ref) in refs.indexed) {
          if (request.choices.leftOut.contains(i)) {
            rows.add(const ImportedTransaction(change: ImportChange.matched, leftOut: true));
            continue;
          }
          ExternalTransaction? now = after[byRef[ref]];
          ExternalTransaction? old =
              before[now?.externalTransactionPk] ?? before[joined[now?.externalTransactionPk]];
          if (now != null) seen.add(now.externalTransactionPk);
          rows.add(old == null
              ? ImportedTransaction(
                  change: ImportChange.added, after: now, inCashcaval: linked.contains(now?.externalTransactionPk))
              : existing(old, now!));
        }
        Set<String> living = {
          for (ExternalSourceRow r in rowsAfter) ?transactionBefore[r.externalSourceRowPk],
        };
        List<ImportedTransaction> others = [
          for (MapEntry<String, ExternalTransaction> e in before.entries)
            if (after[e.key] case ExternalTransaction now)
              if (!seen.contains(e.key)) existing(e.value, now) else ...[]
            else if (!living.contains(e.key))
              ImportedTransaction(change: ImportChange.deleted, before: e.value),
        ];
        effect = ImportEffect(
          rows: rows,
          others: others.where((t) => t.change != ImportChange.matched).toList()
            ..sort((a, b) => b.before!.eventDate.compareTo(a.before!.eventDate)),
          listed: {
            for (ExternalSourceRow r in rowsAfter)
              if (seen.contains(r.externalTransactionFk)) ?transactionBefore[r.externalSourceRowPk],
          },
        );
        throw const _RolledBack();
      });
    } on _RolledBack {
      // The transaction took everything back, as it should.
    }
    return effect;
  }

  // Inserts a transaction that the user typed (EA-52) as an external transaction of its own. Returns its
  // key.
  Future<String> insertTyped(String accountPk, ParsedRow row, {DateTime? now}) {
    return db.transaction(() async {
      now ??= DateTime.now();
      ExternalAccount account = (await dao.getAccount(accountPk))!;
      ExternalSource source = await dao.manualSource(accountPk);
      MergeContext context = await contextFor(account);
      String rowPk = uuid.v4();
      await db.into(db.externalSourceRows).insert(
            _companionOf(_typed(row, context), "m:" + uuid.v4(), source, account).copyWith(
              externalSourceRowPk: Value(rowPk),
              firstSeen: Value(now!),
              dateTimeModified: Value(now),
            ),
          );
      MergeRow stored = mergeRowOf((await _row(rowPk))!, source.kind);
      String pk = foundedTransactionKey(stored);
      await db.into(db.externalTransactions).insert(_transactionCompanion(
            pk,
            accountPk,
            mergeValues([stored], names: context.names, decimals: context.decimals),
            dateCreated: now!,
            now: now,
          ));
      await (db.update(db.externalSourceRows)..where((r) => r.externalSourceRowPk.equals(rowPk)))
          .write(ExternalSourceRowsCompanion(externalTransactionFk: Value(pk)));
      return pk;
    });
  }

  // Changes a transaction that the user typed. It then joins what the account's sources reported since,
  // when the new values fit. Returns whether something changed.
  Future<bool> updateTyped(String rowPk, ParsedRow row) {
    return db.transaction(() async {
      ExternalSourceRow? stored = await _row(rowPk);
      if (stored?.externalTransactionFk == null) return false;
      ExternalAccount account = (await dao.getAccount(stored!.externalAccountFk))!;
      ExternalSource source = (await dao.getSource(stored.externalSourceFk))!;
      MergeContext context = await contextFor(account);
      ExternalSourceRowsCompanion next =
          _companionOf(_typed(row, context), stored.sourceRef, source, account);
      if (_sameValues(stored, next)) return false;
      await (db.update(db.externalSourceRows)..where((r) => r.externalSourceRowPk.equals(rowPk)))
          .write(next.copyWith(dateTimeModified: Value(DateTime.now())));
      await recompute(stored.externalTransactionFk!, context);
      await consolidateAccount(account.externalAccountPk, context: context);
      return true;
    });
  }

  Future<ExternalSourceRow?> _row(String rowPk) => (db.select(db.externalSourceRows)
        ..where((r) => r.externalSourceRowPk.equals(rowPk)))
      .getSingleOrNull();

  // The user doesn't say whether the bank booked the payment, so the row is pending until another source
  // joins it.
  ParsedRow _typed(ParsedRow row, MergeContext context) => row
    ..status = ExternalRowStatus.pending
    ..amount = _round(row.amount!, context.decimals);

  // Removes one import (EA-41): deletes the rows it last wrote and the import, each with a delete
  // log. External transactions left without rows go with their matches and decisions; the others
  // are recomputed. Cashcaval transactions stay, and so do the rows of deleted transactions, so that the same file
  // doesn't bring them back. Returns how many rows went.
  Future<int> removeImport(String importPk) {
    return db.transaction(() async {
      ExternalImport? removed = await (db.select(db.externalImports)
            ..where((i) => i.externalImportPk.equals(importPk)))
          .getSingleOrNull();
      if (removed == null) return 0;
      Set<String> deleted = {...(await _deletionTimes(removed.externalAccountFk)).keys};
      await (db.update(db.externalSourceRows)
            ..where((r) => r.externalImportFk.equals(importPk) & r.externalTransactionFk.isIn(deleted)))
          .write(ExternalSourceRowsCompanion(
        externalImportFk: const Value(null),
        dateTimeModified: Value(DateTime.now()),
      ));
      List<ExternalSourceRow> rows = await (db.select(db.externalSourceRows)
            ..where((r) => r.externalImportFk.equals(importPk)))
          .get();
      Set<String> touched = rows.map((r) => r.externalTransactionFk).whereType<String>().toSet();
      for (ExternalSourceRow row in rows) {
        await db.createDeleteLog(DeleteLogType.ExternalSourceRow, row.externalSourceRowPk);
      }
      await (db.delete(db.externalSourceRows)..where((r) => r.externalImportFk.equals(importPk)))
          .go();
      await db.createDeleteLog(DeleteLogType.ExternalImport, importPk);
      await (db.delete(db.externalImports)..where((i) => i.externalImportPk.equals(importPk)))
          .go();
      Set<String> emptied = await dao.deleteEmptyTransactions(touched);
      // The days of a scan count as read only with the rows that it found there.
      ExternalSource? source = await dao.getSource(removed.externalSourceFk);
      if (source != null && dao.configOf(source).containsKey(scannedDaysKey)) {
        await dao.setSourceConfig(source.externalSourcePk, scannedDaysKey, null);
      }
      ExternalAccount? account = await dao.getAccount(removed.externalAccountFk);
      if (account != null) {
        MergeContext context = await contextFor(account);
        for (String pk in touched.difference(emptied)) {
          await recompute(pk, context);
        }
      }
      return rows.length;
    });
  }

  // Recomputes an external transaction's merged values from its rows, and writes them when one
  // changed. Returns whether it wrote.
  Future<bool> recompute(
    String externalTransactionPk,
    MergeContext context, {
    Map<String, ExternalSourceKind>? kinds,
  }) async {
    ExternalTransaction? stored = await dao.getTransaction(externalTransactionPk);
    if (stored == null) return false;
    kinds ??= await _sourceKinds(stored.externalAccountFk);
    List<MergeRow> rows = _mergeRows(await _rowsOf(externalTransactionPk), kinds);
    if (rows.isEmpty) return false;
    ExternalMatchDecision? said = await dao.decisionOf(externalTransactionPk);
    return _writeValues(stored, _sourceValues(rows, context, said).withEdits(_editsOf(said)));
  }

  // Recomputes several external transactions of one account, with one read and one write for all of them.
  Future<void> _recomputeAll(
    Set<String> externalTransactionPks,
    String accountPk,
    MergeContext context,
    Map<String, ExternalSourceKind> kinds,
  ) async {
    if (externalTransactionPks.isEmpty) return;
    Map<String, List<ExternalSourceRow>> rowsByTx = await _rowsByTransaction(accountPk);
    Map<String, ExternalMatchDecision> said = await _saidByUser(accountPk);
    Map<String, ExternalTransactionsCompanion> changes = {};
    for (ExternalTransaction stored in await (db.select(db.externalTransactions)
          ..where((t) => t.externalAccountFk.equals(accountPk)))
        .get()) {
      String pk = stored.externalTransactionPk;
      if (!externalTransactionPks.contains(pk)) continue;
      List<MergeRow> rows = _mergeRows(rowsByTx[pk] ?? const [], kinds);
      if (rows.isEmpty) continue;
      MergedValues values = _sourceValues(rows, context, said[pk]).withEdits(_editsOf(said[pk]));
      ExternalTransactionsCompanion? change = _changeOf(stored, values);
      if (change != null) changes[pk] = change;
    }
    await db.batch((batch) => changes.forEach((pk, change) =>
        batch.update(db.externalTransactions, change, where: (t) => t.externalTransactionPk.equals(pk))));
  }

  // The merge rows of stored source rows. A row whose source this device doesn't hold yet is left
  // out.
  List<MergeRow> _mergeRows(
    List<ExternalSourceRow> rows,
    Map<String, ExternalSourceKind> kinds,
  ) => [
    for (ExternalSourceRow r in rows)
      if (kinds[r.externalSourceFk] != null) mergeRowOf(r, kinds[r.externalSourceFk]!),
  ];

  // Writes `values` to a stored external transaction when one of them changed. Returns whether it
  // wrote.
  Future<bool> _writeValues(ExternalTransaction stored, MergedValues values) async {
    ExternalTransactionsCompanion? change = _changeOf(stored, values);
    if (change == null) return false;
    await (db.update(db.externalTransactions)
          ..where((t) => t.externalTransactionPk.equals(stored.externalTransactionPk)))
        .write(change);
    return true;
  }

  // Returns what to write to a stored external transaction to give it `values`, or null when it has them.
  ExternalTransactionsCompanion? _changeOf(ExternalTransaction stored, MergedValues values) {
    ExternalTransactionsCompanion next = _transactionCompanion(
      stored.externalTransactionPk,
      stored.externalAccountFk,
      values,
      dateCreated: stored.dateCreated,
      now: stored.dateTimeModified,
      mergeLocked: stored.mergeLocked,
    );
    return _sameTransaction(stored, next)
        ? null
        : next.copyWith(dateTimeModified: Value(_newerThan(stored.dateTimeModified)));
  }

  // Merges two external transactions of one account that aren't the same to the automatic merge: the rows of
  // `absorbedPk` move to `survivorPk`. The survivor keeps its decision, or takes the other's when it has none. It
  // is open to the automatic merge, so that what another source reports about the payment joins it. Returns whether
  // it merged.
  Future<bool> mergeByHand(String survivorPk, String absorbedPk) {
    return db.transaction(() async {
      ExternalTransaction? survivor = await dao.getTransaction(survivorPk);
      ExternalTransaction? absorbed = await dao.getTransaction(absorbedPk);
      if (survivor == null ||
          absorbed == null ||
          survivorPk == absorbedPk ||
          survivor.externalAccountFk != absorbed.externalAccountFk) {
        return false;
      }
      DateTime now = DateTime.now();
      await (db.update(db.externalSourceRows)
            ..where((r) => r.externalTransactionFk.equals(absorbedPk)))
          .write(ExternalSourceRowsCompanion(
        externalTransactionFk: Value(survivorPk),
        dateTimeModified: Value(now),
      ));
      await _moveDecision(absorbedPk, survivorPk);
      await (db.update(db.externalTransactions)
            ..where((t) => t.externalTransactionPk.equals(survivorPk)))
          .write(ExternalTransactionsCompanion(
        mergeLocked: const Value(false),
        dateTimeModified: Value(now),
      ));
      await dao.deleteEmptyTransactions([absorbedPk]);
      ExternalAccount account = (await dao.getAccount(survivor.externalAccountFk))!;
      await recompute(survivorPk, await contextFor(account));
      return true;
    });
  }

  // Moves some rows of an external transaction into a new one by hand ("Split sources", EA-23 and
  // EA-27), for rows that were merged by mistake. Both are locked, so that no import merges them again. The new
  // one's key is that of `splitTransactionKey`, or a new one when that is taken. A title or a note that the
  // user picked from the moved rows doesn't stay behind. Neither do an amount and a day that the user edited, when the
  // rows that are left have a source that is taken at its word. Returns the new key, or null when the rows are none or
  // all of them.
  Future<String?> splitByHand(String externalTransactionPk, Set<String> rowPks) {
    return db.transaction(() async {
      ExternalTransaction? stored = await dao.getTransaction(externalTransactionPk);
      if (stored == null) return null;
      List<ExternalSourceRow> rows = await _rowsOf(externalTransactionPk);
      List<ExternalSourceRow> moving =
          rows.where((r) => rowPks.contains(r.externalSourceRowPk)).toList()
            ..sort((a, b) => a.firstSeen.compareTo(b.firstSeen));
      if (moving.isEmpty || moving.length == rows.length) return null;
      Map<String, ExternalSourceKind> kinds = await _sourceKinds(stored.externalAccountFk);
      List<MergeRow> merged = _mergeRows(moving, kinds);
      if (merged.isEmpty) return null;
      String newPk = splitTransactionKey(externalTransactionPk, moving.first.externalSourceRowPk);
      if (await dao.getTransaction(newPk) != null) newPk = splitTransactionKey(externalTransactionPk, uuid.v4());
      ExternalAccount account = (await dao.getAccount(stored.externalAccountFk))!;
      MergeContext context = await contextFor(account);
      DateTime now = DateTime.now();
      await db.into(db.externalTransactions).insert(_transactionCompanion(
            newPk,
            stored.externalAccountFk,
            mergeValues(merged, names: context.names, decimals: context.decimals),
            dateCreated: moving.first.firstSeen,
            now: now,
            mergeLocked: true,
          ));
      await (db.update(db.externalSourceRows)
            ..where((r) => r.externalSourceRowPk.isIn(moving.map((r) => r.externalSourceRowPk))))
          .write(ExternalSourceRowsCompanion(
        externalTransactionFk: Value(newPk),
        dateTimeModified: Value(now),
      ));
      await (db.update(db.externalTransactions)
            ..where((t) => t.externalTransactionPk.equals(externalTransactionPk)))
          .write(ExternalTransactionsCompanion(
        mergeLocked: const Value(true),
        dateTimeModified: Value(now),
      ));
      await _dropMovedTexts(externalTransactionPk, moving);
      await _moveEditedFigures(externalTransactionPk, newPk);
      await recompute(externalTransactionPk, context, kinds: kinds);
      await recompute(newPk, context, kinds: kinds);
      return newPk;
    });
  }

  // Moves the amounts and the day that the user edited to the external transaction `to`, which was split off `from`,
  // when the sources left in `from` are taken at their word. They were about a row that is now in `to`.
  Future<void> _moveEditedFigures(String from, String to) async {
    ExternalMatchDecision? decision = await dao.decisionOf(from);
    EditedValues edits = _editsOf(decision);
    if (!edits.hasFigures) return;
    Map<String, ExternalSourceKind> kinds = await _sourceKinds(decision!.externalAccountFk);
    Future<bool> trusted(String pk) async =>
        (await _rowsOf(pk)).any((r) => kinds[r.externalSourceFk] != null && isTrustedKind(kinds[r.externalSourceFk]!));
    if (!await trusted(from) || await trusted(to)) return;
    DateTime now = _newerThan(decision.dateTimeModified);
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(decision.copyWith(
          rejectedEntryRefs: Value(withEditedValues(
              decision.rejectedEntryRefs, EditedValues(name: edits.name, note: edits.note))),
          dateTimeModified: Value(now),
        ));
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(ExternalMatchDecisionsCompanion.insert(
          externalTransactionFk: to,
          externalAccountFk: decision.externalAccountFk,
          kind: ExternalDecisionKind.rejected,
          pairedExternalFk: const Value(noCounterpart),
          rejectedEntryRefs: Value(withEditedValues(
              const [],
              EditedValues(
                amount: edits.amount,
                originalAmount: edits.originalAmount,
                date: edits.date,
                timeKnown: edits.timeKnown,
              ))),
          dateTimeModified: Value(now),
        ));
  }

  // Drops the texts that the user picked for an external transaction when they went away with the `moved` rows.
  Future<void> _dropMovedTexts(String externalTransactionPk, List<ExternalSourceRow> moved) async {
    ExternalMatchDecision? decision = await dao.decisionOf(externalTransactionPk);
    PickedTexts picked = pickedTextsOf(decision);
    if (picked.isEmpty) return;
    List<ExternalSourceRow> left = await _rowsOf(externalTransactionPk);
    String? staying(String? text, String? Function(ExternalSourceRow row) of) =>
        text == null || (moved.any((r) => of(r) == text) && !left.any((r) => of(r) == text)) ? null : text;
    PickedTexts kept = PickedTexts(
      counterparty: staying(picked.counterparty, (r) => r.counterparty),
      note: staying(picked.note, (r) => r.note),
    );
    if (kept.counterparty == picked.counterparty && kept.note == picked.note) return;
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(decision!.copyWith(
          rejectedEntryRefs: Value(withPickedTexts(decision.rejectedEntryRefs, kept)),
          dateTimeModified: Value(_newerThan(decision.dateTimeModified)),
        ));
  }

  StoredSourceRow _storedRow(ExternalSourceRow s, ListingImport? listedBy) => StoredSourceRow(
        pk: s.externalSourceRowPk,
        sourceRef: s.sourceRef,
        postingDate: s.bookingDate ?? s.eventDate,
        amount: s.amount,
        eventDate: s.eventDate,
        pending: s.status == ExternalRowStatus.pending,
        parserVersion: s.parserVersion,
        listedBy: listedBy,
      );

  // Gives the rows of a statement that continues another one their references (`separatedStatementRefs`), when a device
  // stored them without knowing the other one. Returns the rows of the account.
  Future<List<ExternalSourceRow>> _separateStatements(String accountPk) async {
    Future<List<ExternalSourceRow>> read() =>
        (db.select(db.externalSourceRows)..where((r) => r.externalAccountFk.equals(accountPk))).get();
    List<ExternalSourceRow> all = await read();
    ExternalAccount? account = await dao.getAccount(accountPk);
    if (account == null) return all;
    bool changed = false;
    for (ExternalSource source in await dao.getSources(accountPk)) {
      if (source.kind != ExternalSourceKind.statement) continue;
      Map<String, ListingImport> imports = await _importsOf(source.externalSourcePk);
      if (imports.length < 2) continue;
      Map<String, String> refs = separatedStatementRefs([
        for (ExternalSourceRow r in all)
          if (r.externalSourceFk == source.externalSourcePk) _storedRow(r, imports[r.externalImportFk]),
      ], decimals: await decimalsOf(account));
      for (ExternalSourceRow r in all) {
        if (refs[r.externalSourceRowPk] case String ref) {
          changed = true;
          await (db.update(db.externalSourceRows)
                ..where((x) => x.externalSourceRowPk.equals(r.externalSourceRowPk)))
              .write(ExternalSourceRowsCompanion(
            sourceRef: Value(ref),
            dateTimeModified: Value(_newerThan(r.dateTimeModified)),
          ));
        }
      }
    }
    return changed ? read() : all;
  }

  // Keeps one row per source and reference (§7.9.6). Two devices that import the same file before they
  // sync store each of its rows twice, and an import updates only one of the two. The one seen first
  // stays, then the one with the smaller key. An external transaction that loses its last row goes, and
  // its decision moves to the kept row's when that has none. Returns how many rows went.
  Future<int> _dropRepeatedRows(String accountPk) async {
    Map<(String, String), List<ExternalSourceRow>> byReference = {};
    for (ExternalSourceRow r in await _separateStatements(accountPk)) {
      byReference.putIfAbsent((r.externalSourceFk, r.sourceRef), () => []).add(r);
    }
    int dropped = 0;
    for (List<ExternalSourceRow> rows in byReference.values) {
      if (rows.length < 2) continue;
      rows.sort((a, b) {
        int bySeen = a.firstSeen.compareTo(b.firstSeen);
        return bySeen != 0 ? bySeen : a.externalSourceRowPk.compareTo(b.externalSourceRowPk);
      });
      String? kept = rows.first.externalTransactionFk;
      for (ExternalSourceRow row in rows.skip(1)) {
        await dao.deleteRow(row.externalSourceRowPk);
        dropped++;
        String? emptied = row.externalTransactionFk;
        if (emptied == null || emptied == kept) continue;
        bool left = (await _rowsOf(emptied)).isNotEmpty;
        // The kept row is the same payment, so a deletion counts for it too.
        if (left && !isDeletedExternal(await dao.decisionOf(emptied))) continue;
        if (kept != null) await _moveDecision(emptied, kept);
        if (left) continue;
        await dao.deleteEmptyTransactions([emptied]);
      }
    }
    return dropped;
  }

  // Gives `to` the decision of `from`, unless it has one that says as much. A link wins over a payment that was
  // ignored or whose suggestions were turned down, so no link of the user's gets lost. A deletion wins over everything
  // but a link that the user made later. A payment and the
  // refund that cancels it out are linked too, and the other half then names `to`. The texts that the user picked
  // for `from` move in any case, unless `to` has some, and so does each edit that `to` has none of.
  Future<void> _moveDecision(String from, String to) async {
    bool links(ExternalMatchDecision d) =>
        d.kind == ExternalDecisionKind.confirmed ||
        d.kind == ExternalDecisionKind.created ||
        namesCounterpart(d);
    ExternalMatchDecision? moving = await dao.decisionOf(from);
    ExternalMatchDecision? kept = await dao.decisionOf(to);
    if (moving == null) return;
    PickedTexts own = pickedTextsOf(kept);
    PickedTexts picked = own.isEmpty ? pickedTextsOf(moving) : own;
    EditedValues edits = _editsOf(kept).orElse(_editsOf(moving));
    Value<List<String>?> said(ExternalMatchDecision d) => picked.isEmpty && edits.isEmpty
        ? Value(d.rejectedEntryRefs)
        : Value(withEditedValues(withPickedTexts(d.rejectedEntryRefs, picked), edits));
    bool stays(ExternalMatchDecision kept) {
      DateTime? keptAt = deletedAtOf(kept);
      DateTime? movingAt = deletedAtOf(moving);
      if (keptAt == null && movingAt == null) return links(kept) || !links(moving);
      if (keptAt != null && movingAt != null) return true;
      ExternalMatchDecision other = keptAt == null ? kept : moving;
      bool linkedLater = links(other) && (other.dateTimeModified?.isAfter(keptAt ?? movingAt!) ?? false);
      return (keptAt != null) != linkedLater;
    }

    if (kept != null && stays(kept)) {
      bool nothingNew = (!own.isEmpty || picked.isEmpty) && edits == _editsOf(kept);
      if (nothingNew) return;
      await db.into(db.externalMatchDecisions).insertOnConflictUpdate(kept.copyWith(
          rejectedEntryRefs: said(kept), dateTimeModified: Value(_newerThan(kept.dateTimeModified))));
      return;
    }
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(
          moving.copyWith(
              externalTransactionFk: to,
              rejectedEntryRefs: said(moving),
              dateTimeModified: Value(_newerThan(kept?.dateTimeModified))),
        );
    if (!namesCounterpart(moving)) return;
    ExternalMatchDecision? other = await dao.decisionOf(moving.pairedExternalFk!);
    if (other?.pairedExternalFk != from) return;
    await db.into(db.externalMatchDecisions).insertOnConflictUpdate(
          other!.copyWith(
              pairedExternalFk: Value(to),
              dateTimeModified: Value(_newerThan(other.dateTimeModified))),
        );
  }

  // Returns the link of each external transaction of an account that has one.
  Future<Map<String, EffectiveLink>> _linksOf(String accountPk) async {
    Map<String, ExternalMatchDecision> decisions = {
      for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
            ..where((d) => d.externalAccountFk.equals(accountPk)))
          .get())
        d.externalTransactionFk: d,
    };
    Map<String, ExternalMatch> matches = {
      for (ExternalMatch m in await (db.select(db.externalMatches)
            ..where((m) => m.externalAccountFk.equals(accountPk)))
          .get())
        m.externalTransactionFk: m,
    };
    return {
      for (String pk in {...decisions.keys, ...matches.keys})
        if (effectiveLink(decisions[pk], matches[pk], (_) => true) case var link?) pk: link,
    };
  }

  // Gives rows whose external transaction is gone one of their own. This happens when a device imports a row into an
  // external transaction that another one merges or deletes before the two sync. The keys follow from the rows, so
  // every device founds the same ones.
  Future<void> _foundForStrays(
    List<ExternalSourceRow> rows,
    Set<String> known,
    MergeContext context,
    Map<String, ExternalSourceKind> kinds,
  ) async {
    for (ExternalSourceRow row in rows) {
      MergeRow stray = mergeRowOf(row, kinds[row.externalSourceFk]!);
      String pk = foundedTransactionKey(stray);
      // The one that the row founded once can live on with rows of other sources.
      if (known.contains(pk)) pk += "-stray";
      await db.into(db.externalTransactions).insertOnConflictUpdate(_transactionCompanion(
            pk,
            row.externalAccountFk,
            mergeValues([stray], names: context.names, decimals: context.decimals),
            dateCreated: row.firstSeen,
            now: DateTime.now(),
          ));
      await (db.update(db.externalSourceRows)
            ..where((r) => r.externalSourceRowPk.equals(row.externalSourceRowPk)))
          .write(ExternalSourceRowsCompanion(
        externalTransactionFk: Value(pk),
        dateTimeModified: Value(_newerThan(row.dateTimeModified)),
      ));
    }
  }

  // Consolidates an account (§7.2.3): drops rows that are stored twice, gives rows whose external transaction is gone
  // a new one, deletes external transactions without rows, then merges the pairs that describe one purchase, repeating
  // until none is left. A decision moves only when the survivor has none. With `refreshValues`, it then rewrites the
  // merged values that differ from the rows, as after a sync. Returns how many external transactions it wrote or
  // deleted.
  Future<int> consolidateAccount(
    String accountPk, {
    MergeContext? context,
    Map<String, ExternalSourceKind>? kinds,
    bool refreshValues = false,
  }) async {
    ExternalAccount? account = await dao.getAccount(accountPk);
    if (account == null) return 0;
    context ??= await contextFor(account);
    kinds ??= await _sourceKinds(accountPk);
    int writes = await _dropRepeatedRows(accountPk);
    for (int round = 0; round < 10; round++) {
      List<ExternalTransaction> all = await (db.select(db.externalTransactions)
            ..where((t) => t.externalAccountFk.equals(accountPk)))
          .get();
      Map<String, List<ExternalSourceRow>> rowsByTx = {};
      for (ExternalSourceRow r in await (db.select(db.externalSourceRows)
            ..where((r) => r.externalAccountFk.equals(accountPk)))
          .get()) {
        if (r.externalTransactionFk == null) continue;
        rowsByTx.putIfAbsent(r.externalTransactionFk!, () => []).add(r);
      }
      Set<String> known = {for (ExternalTransaction t in all) t.externalTransactionPk};
      List<ExternalSourceRow> stray = [
        for (MapEntry<String, List<ExternalSourceRow>> e in rowsByTx.entries)
          if (!known.contains(e.key))
            for (ExternalSourceRow r in e.value)
              if (kinds[r.externalSourceFk] != null) r,
      ];
      if (stray.isNotEmpty) {
        await _foundForStrays(stray, known, context, kinds);
        writes += stray.length;
        continue;
      }
      writes += (await dao.deleteEmptyTransactions([
        for (ExternalTransaction t in all)
          if (rowsByTx[t.externalTransactionPk] == null) t.externalTransactionPk,
      ]))
          .length;
      Map<String, EffectiveLink> links = await _linksOf(accountPk);
      Map<String, ExternalMatchDecision> said = await _saidByUser(accountPk);
      Map<String, DateTime> deletedAt = await _deletionTimes(accountPk);
      List<(ExternalTransaction, ConsolidationEntry)> entries = [];
      for (ExternalTransaction t in all) {
        List<MergeRow> rows = _mergeRows(rowsByTx[t.externalTransactionPk] ?? [], kinds);
        if (rows.isEmpty) continue;
        entries.add((
          t,
          ConsolidationEntry(
            pk: t.externalTransactionPk,
            rows: rows,
            values: _sourceValues(rows, context, said[t.externalTransactionPk]),
            edits: _editsOf(said[t.externalTransactionPk]),
            mergeLocked: t.mergeLocked,
            dateCreated: t.dateCreated,
            linkedTo: links[t.externalTransactionPk]?.key,
            linkedByUser: (links[t.externalTransactionPk]?.origin ?? LinkOrigin.automatic) != LinkOrigin.automatic,
            deletedAt: deletedAt[t.externalTransactionPk],
          ),
        ));
      }
      List<ConsolidationMerge> merges =
          findConsolidations([for (var e in entries) e.$2], context);
      if (merges.isEmpty) {
        if (refreshValues) {
          for ((ExternalTransaction, ConsolidationEntry) e in entries) {
            if (await _writeValues(e.$1, e.$2.shown)) writes++;
          }
        }
        break;
      }
      for (ConsolidationMerge m in merges) {
        for (ExternalSourceRow row in await _rowsOf(m.absorbed)) {
          await (db.update(db.externalSourceRows)
                ..where((r) => r.externalSourceRowPk.equals(row.externalSourceRowPk)))
              .write(ExternalSourceRowsCompanion(
            externalTransactionFk: Value(m.survivor),
            dateTimeModified: Value(_newerThan(row.dateTimeModified)),
          ));
        }
        await _moveDecision(m.absorbed, m.survivor);
        await dao.deleteEmptyTransactions([m.absorbed]);
        await recompute(m.survivor, context, kinds: kinds);
        writes += 2;
      }
    }
    return writes;
  }

  DateTime? _earliest(List<ParsedRow> rows) =>
      rows.isEmpty ? null : rows.map((r) => r.eventDate).reduce((a, b) => a.isBefore(b) ? a : b);

  DateTime? _latest(List<ParsedRow> rows) =>
      rows.isEmpty ? null : rows.map((r) => r.eventDate).reduce((a, b) => a.isAfter(b) ? a : b);

  // The stored form of a parsed row, without its key, import and external transaction.
  ExternalSourceRowsCompanion _companionOf(
    ParsedRow row,
    String sourceRef,
    ExternalSource source,
    ExternalAccount account,
  ) =>
      ExternalSourceRowsCompanion.insert(
        externalSourceFk: source.externalSourcePk,
        externalAccountFk: account.externalAccountPk,
        sourceRef: sourceRef,
        status: row.status,
        eventDate: row.eventDate,
        eventTimeKnown: Value(row.eventTimeKnown),
        eventDateFromBooking: Value(row.eventDateFromBooking),
        bookingDate: Value(row.bookingDate),
        amount: Value(row.amount),
        originalAmount: Value(row.originalAmount),
        originalCurrency: Value(row.originalCurrency?.toLowerCase()),
        exchangeRate: Value(row.exchangeRate),
        counterparty: Value(_limit(row.counterparty, NAME_LIMIT)),
        merchantKey: Value(_limit(merchantKeyOf(row.counterparty), NAME_LIMIT)),
        note: Value(_limit(row.note, NOTE_LIMIT)),
        mcc: Value(row.mcc),
        balanceAfter: Value(row.balanceAfter),
        kindHint: Value(row.kindHint),
        groupRef: Value(row.groupRef),
        rawPayload: Value(row.raw == null ? null : jsonEncode(row.raw)),
        parserVersion: Value(row.parserVersion),
      );

  String? _limit(String? text, int limit) =>
      text == null || text.length <= limit ? text : text.substring(0, limit);

  // Whether a stored row already holds the values of an incoming one.
  bool _sameValues(ExternalSourceRow s, ExternalSourceRowsCompanion n) =>
      s.status == n.status.value &&
      s.eventDate == n.eventDate.value &&
      s.eventTimeKnown == n.eventTimeKnown.value &&
      s.eventDateFromBooking == n.eventDateFromBooking.value &&
      s.bookingDate == n.bookingDate.value &&
      s.amount == n.amount.value &&
      s.originalAmount == n.originalAmount.value &&
      s.originalCurrency == n.originalCurrency.value &&
      s.exchangeRate == n.exchangeRate.value &&
      s.counterparty == n.counterparty.value &&
      s.merchantKey == n.merchantKey.value &&
      s.note == n.note.value &&
      s.mcc == n.mcc.value &&
      s.balanceAfter == n.balanceAfter.value &&
      s.kindHint == n.kindHint.value &&
      s.groupRef == n.groupRef.value &&
      s.rawPayload == n.rawPayload.value &&
      s.parserVersion == n.parserVersion.value;

  ExternalTransactionsCompanion _transactionCompanion(
    String pk,
    String accountPk,
    MergedValues v, {
    required DateTime dateCreated,
    DateTime? now,
    bool mergeLocked = false,
  }) =>
      ExternalTransactionsCompanion.insert(
        externalTransactionPk: pk,
        externalAccountFk: accountPk,
        status: v.status,
        eventDate: v.eventDate,
        eventTimeKnown: Value(v.eventTimeKnown),
        bookingDate: Value(v.bookingDate),
        amount: Value(v.amount),
        originalAmount: Value(v.originalAmount),
        originalCurrency: Value(v.originalCurrency),
        counterparty: Value(v.counterparty),
        merchantKey: Value(v.merchantKey),
        displayName: Value(_limit(v.displayName, NAME_LIMIT)),
        renameRuleFk: Value(v.renameRuleFk),
        note: Value(v.note),
        mcc: Value(v.mcc),
        sourceKinds: v.sourceKinds,
        primaryRowFk: v.primaryRowFk,
        sourcesDisagree: Value(v.sourcesDisagree),
        mergeLocked: Value(mergeLocked),
        dateCreated: dateCreated,
        dateTimeModified: Value(now),
      );

  bool _sameTransaction(ExternalTransaction s, ExternalTransactionsCompanion n) =>
      s.status == n.status.value &&
      s.eventDate == n.eventDate.value &&
      s.eventTimeKnown == n.eventTimeKnown.value &&
      s.bookingDate == n.bookingDate.value &&
      s.amount == n.amount.value &&
      s.originalAmount == n.originalAmount.value &&
      s.originalCurrency == n.originalCurrency.value &&
      s.counterparty == n.counterparty.value &&
      s.merchantKey == n.merchantKey.value &&
      s.displayName == n.displayName.value &&
      s.renameRuleFk == n.renameRuleFk.value &&
      s.note == n.note.value &&
      s.mcc == n.mcc.value &&
      s.sourceKinds == n.sourceKinds.value &&
      s.primaryRowFk == n.primaryRowFk.value &&
      s.sourcesDisagree == n.sourcesDisagree.value;
}

// Consolidates every external account, rewrites merged values that differ from their rows, and runs
// the matching engine. Runs after a sync (§6.5), so that rows another device imported join the
// external transactions this device holds. Returns whether it wrote anything. An account that fails doesn't keep the
// others from being repaired: the first error comes out at the end.
Future<bool> repairExternalAccounts(FinanceDatabase db) async {
  bool wrote = false;
  FirstError failed = FirstError();
  ExternalImporter importer = ExternalImporter(db);
  for (ExternalAccount account in await db.externalAccountsDao.getAccounts()) {
    await failed.guard("the repair of an external account", () async {
      int writes = await db.transaction(
        () => importer.consolidateAccount(account.externalAccountPk, refreshValues: true),
      );
      wrote = wrote || writes > 0;
    });
  }
  // Rows and decisions from other devices change the candidates, so the engine runs after them.
  await failed.guard("the matching", () async => wrote = await runMatchingForAll(db) || wrote);
  failed.rethrowIt();
  return wrote;
}
