import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/decisions.dart' show markedVoid;
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateKeys.dart';
import 'package:drift/drift.dart';
import 'package:easy_localization/easy_localization.dart';

// Clean slates (docs/features/external-accounts.md §5.11 and §7.9.5): the balance that the checks and the
// review of an external account start from. The rules are in balanceLines.dart and reconcile.dart. Here are
// the balance corrections that they write into the Cashcaval account, and what setting or deleting one
// would do.

// Returns the clean slate that applies to an account, as the checks see it, without loading the checks.
Future<BalanceRowInput?> slateOf(FinanceDatabase db, String accountPk) async {
  BalanceRowInput? newest;
  for (ExternalBalance b in await (db.select(db.externalBalances)
        ..where((b) => b.externalAccountFk.equals(accountPk) & b.cleanSlate.equals(true)))
      .get()) {
    BalanceRowInput row = balanceRowOf(b);
    if (newest == null || compareSlates(newest, row) < 0) newest = row;
  }
  return newest;
}

// Returns the day that an app scan has to scroll back to, so that nothing is missing since the clean slate:
// the last day that the clean slate holds as a whole. A scan reads its oldest day only in part, so it has to
// show that day too. Null when a statement, a bank connection or an earlier scan reaches back that far
// already, and without a clean slate that has a balance to check.
Future<DateTime?> dayToScanBackTo(FinanceDatabase db, String accountPk) async {
  BalanceRowInput? slate = await slateOf(db, accountPk);
  if (slate == null || slate.startOnly) return null;
  DateTime day = slate.wholeDay || slate.endOfItsDay
      ? dayOfTime(slate.time)
      : addDays(dayOfTime(slate.time), -1);
  Map<String, ExternalSourceKind> kinds = {
    for (ExternalSource s in await db.externalAccountsDao.getSources(accountPk))
      s.externalSourcePk: s.kind,
  };
  for (ExternalImport i in await (db.select(db.externalImports)
        ..where((i) =>
            i.externalAccountFk.equals(accountPk) &
            i.status.equalsValue(ExternalImportStatus.applied)))
      .get()) {
    // Notifications say nothing about the days before them.
    if (kinds[i.externalSourceFk] == ExternalSourceKind.notification) continue;
    if (!dayOfTime(i.periodStart).isAfter(day)) return null;
  }
  return day;
}

// The external transactions of an account that its clean slate holds. The review, the questions about new
// rows and the matching leave them out.
Future<Set<String>> rowsBeforeSlate(
  FinanceDatabase db,
  ExternalAccount account, {
  AccountLinkState? linkState,
}) async =>
    (await loadBalanceCheck(db, account, linkState: linkState)).reconciler.lines.beforeSlate;

// Brings the balance corrections of an account's clean slates up to date (§7.9.5). The stored ones follow what changes
// before their clean slate, and go when nothing is left to correct. A new one comes only for the clean slates that `data`
// is correcting the account to, because an edit never makes one. Writes only what changes, so a second run finds nothing
// to do. Without `data`, for an account that has no clean slate with a balance, it only deletes
// the corrections whose clean slate is gone. Returns how many corrections it wrote or deleted.
Future<int> writeSlateCorrections(FinanceDatabase db, BalanceCheckData? data) async {
  Map<String, Transaction> stored = {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.transactionPk.like(correctionPrefix + "%")))
        .get())
      t.transactionPk: t,
  };
  Map<String, double> wanted = data?.reconciler.slateCorrections() ?? const {};
  int writes = 0;
  for (MapEntry<String, double> c in wanted.entries) {
    String pk = correctionKey(c.key);
    Transaction? current = stored[pk];
    if (c.value == 0) {
      if (current == null) continue;
      await db.deleteTransaction(pk);
      writes++;
      continue;
    }
    DateTime date = data!.input.balances.firstWhere((b) => b.key == c.key).time;
    // The database keeps whole seconds.
    date = DateTime(date.year, date.month, date.day, date.hour, date.minute, date.second);
    if (current != null &&
        data.reconciler.minorOf(current.amount) == data.reconciler.minorOf(c.value) &&
        current.dateCreated == date &&
        current.walletFk == data.account.walletFk &&
        current.categoryFk == "0" &&
        current.paid) {
      continue;
    }
    await ensureCorrectionCategory(db);
    TransactionsCompanion row = TransactionsCompanion(
      transactionPk: Value(pk),
      amount: Value(c.value),
      income: Value(c.value > 0),
      dateCreated: Value(date),
      walletFk: Value(data.account.walletFk),
      categoryFk: const Value("0"),
      paid: const Value(true),
      dateTimeModified: Value(DateTime.now()),
    );
    if (current != null) {
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals(pk))).write(row);
    } else {
      await db.into(db.transactions).insert(row.copyWith(
            name: Value("clean-slate".tr()),
            note: const Value(""),
            skipPaid: const Value(false),
          ));
    }
    writes++;
  }
  return writes + await _dropOrphans(db, stored.keys.where((pk) => !wanted.containsKey(slateOfCorrection(pk))));
}

// Deletes the corrections whose clean slate was deleted. One without a clean slate and without a delete log
// belongs to an account that was unlinked, and stays as an ordinary balance correction.
Future<int> _dropOrphans(FinanceDatabase db, Iterable<String> corrections) async {
  Map<String, String> bySlate = {for (String pk in corrections) slateOfCorrection(pk): pk};
  if (bySlate.isEmpty) return 0;
  // Whether each clean slate that is still there has a balance to correct to.
  Map<String, bool> slates = {
    for (ExternalBalance b in await (db.select(db.externalBalances)
          ..where((b) => b.externalBalancePk.isIn(bySlate.keys)))
        .get())
      b.externalBalancePk: b.cleanSlate && b.type != ExternalBalanceType.other,
  };
  Set<String> deleted = {
    for (DeleteLog l in await (db.select(db.deleteLogs)
          ..where((l) =>
              l.type.equalsValue(DeleteLogType.ExternalBalance) & l.entryPk.isIn(bySlate.keys)))
        .get())
      l.entryPk,
  };
  int dropped = 0;
  for (MapEntry<String, String> c in bySlate.entries) {
    if (slates[c.key] ?? !deleted.contains(c.key)) continue;
    await db.deleteTransaction(c.value);
    dropped++;
  }
  return dropped;
}

// What a change of the clean slates takes out of the checks and the review, or brings back.
class SlateWork {
  const SlateWork({required this.toReview, required this.differing});

  // How many external transactions to review.
  final int toReview;
  // How many balances that don't match.
  final int differing;

  bool get isEmpty => toReview == 0 && differing == 0;
}

// What an account looks like with another set of clean slates.
class SlateOutcome {
  const SlateOutcome({
    required this.slate,
    required this.correction,
    required this.accountBefore,
    required this.accountAfter,
    required this.leftAlone,
    required this.back,
    required this.checkedRows,
    required this.checkedBalances,
    required this.checkedDiffering,
  });

  // The clean slate that applies then. Null when none is left.
  final BalanceLine? slate;
  // The balance correction of the clean slate that was set, or that goes.
  final double correction;
  // What the Cashcaval account holds now, and then.
  final double accountBefore;
  final double accountAfter;
  // What is checked or waits for a review now, and is left alone then.
  final SlateWork leftAlone;
  // What is left alone now, and is checked or waits for a review again then.
  final SlateWork back;
  // How many external transactions and balances are checked from it on, and how many of these balances don't
  // match.
  final int checkedRows;
  final int checkedBalances;
  final int checkedDiffering;

  // Whether the Cashcaval account changes with it.
  bool changesAccount(BalanceCheckData data) => data.reconciler.minorOf(accountAfter - accountBefore) != 0;
}

// Returns the clean slate that takes over the balance `line`. It is a balance of the user's. Where that is the balance
// itself, the bank's own amount is converted.
BalanceRowInput slateFrom(ShownBalance shown, BalanceRowInput line) => BalanceRowInput(
      key: "new-slate",
      type: line.type,
      amount: shown.isShownType(line.type) ? line.amount : shown.balanceOf(line),
      referenceDate: line.wholeDay ? slateEndOf(line.referenceDate) : line.referenceDate,
      enteredByUser: true,
      cleanSlate: true,
    );

// Works out what saving `slate` would do. `editing` is the key of the clean slate that it replaces.
SlateOutcome previewSlate(BalanceCheckData data, BalanceRowInput slate, {String? editing}) => _outcome(
      data,
      data.input.copyWith(
        balances: [
          for (BalanceRowInput b in data.input.balances)
            if (b.key != editing && b.key != slate.key && !(replacedBy(b, slate))) b,
          slate,
        ],
        // One that takes Cashcaval's balance again has nothing to correct.
        cashcaval: slate.ofCashcaval && editing != null
            ? [
                for (CashcavalRowInput k in data.input.cashcaval)
                  if (k.key != correctionKey(editing)) k,
              ]
            : null,
        correcting: {if (hasBankBalance(slate)) slate.key, ...agreeingSlates(data).difference({editing})},
      ),
      slate.key,
    );

// What the clean slate `key` does as it is stored.
SlateOutcome storedSlate(BalanceCheckData data, String key) => _outcome(data, data.input, key);

// The clean slates with a balance of the bank's that Cashcaval's account agrees with. When the user sets or removes
// another one, these are corrected with it, so that the account still agrees.
Set<String> agreeingSlates(BalanceCheckData data) {
  Map<String, double> differences = data.reconciler.slateDifferences();
  return {
    for (BalanceRowInput b in data.input.balances)
      if (b.cleanSlate && hasBankBalance(b) && (differences[b.key] ?? 0) == 0) b.key,
  };
}

// Whether setting `slate` removes the start `b`: one without a balance never stands in the way of a clean
// slate with a balance that is dated before it.
bool replacedBy(BalanceRowInput b, BalanceRowInput slate) =>
    b.startOnly && !slate.startOnly && b.time.isAfter(slate.time);

// Works out what deleting the clean slate `key` would do.
SlateOutcome previewSlateDelete(BalanceCheckData data, String key) => _outcome(
      data,
      data.input.copyWith(
        balances: [
          for (BalanceRowInput b in data.input.balances)
            if (b.key != key) b,
        ],
        correcting: agreeingSlates(data).difference({key}),
      ),
      key,
    );

// What a clean slate leaves behind when the user removes it and its balance stays: null when the balance that it
// was made from is still there and shows again, and otherwise the same balance without the clean slate. It keeps
// its type, which tells what it holds, so the other lines stay as they are.
BalanceRowInput? _balanceLeft(BalanceCheckData data, BalanceRowInput slate) {
  ShownBalance shown = data.input.shown;
  // The database keeps whole seconds.
  int moment(BalanceRowInput b) => b.time.millisecondsSinceEpoch ~/ 1000;
  // A clean slate from Cashcaval 7.4.0 holds an expected or a booked balance as the bank reported it.
  bool same(BalanceRowInput b) =>
      !b.cleanSlate &&
      moment(b) == moment(slate) &&
      (data.reconciler.agrees(shown.balanceOf(b), shown.balanceOf(slate)) ||
          (b.type == slate.type && data.reconciler.agrees(b.amount, slate.amount)));
  if (data.input.balances.any(same)) return null;
  return BalanceRowInput(
    key: slate.key,
    type: slate.type,
    amount: slate.amount,
    referenceDate: slate.referenceDate,
    enteredByUser: true,
  );
}

// Whether a clean slate has a balance of the bank's, which can stay without it.
bool hasBankBalance(BalanceRowInput slate) => !slate.startOnly && !slate.ofCashcaval;

// Works out what removing the clean slate `key` would do when its balance stays.
SlateOutcome previewSlateRemoval(BalanceCheckData data, String key) {
  BalanceRowInput slate = data.input.balances.firstWhere((b) => b.key == key);
  if (!hasBankBalance(slate)) return previewSlateDelete(data, key);
  return _outcome(
    data,
    data.input.copyWith(
      balances: [
        for (BalanceRowInput b in data.input.balances)
          if (b.key != key) b,
        ?_balanceLeft(data, slate),
      ],
      correcting: agreeingSlates(data).difference({key}),
    ),
    key,
  );
}

// Removes a clean slate with its balance correction. Its balance stays (§7.9.5): as the one that it was made
// from, with the source that reported it, or else as one of the user's.
Future<void> removeSlate(FinanceDatabase db, BalanceCheckData data, String key) async {
  ExternalBalance? stored = await db.externalAccountsDao.getBalance(key);
  if (stored == null || !stored.cleanSlate) return;
  BalanceRowInput slate = balanceRowOf(stored);
  if (hasBankBalance(slate) && _balanceLeft(data, slate) != null) {
    await db.externalAccountsDao.slateToBalance(key);
  } else {
    await db.externalAccountsDao.deleteSlate(key);
  }
}

// Works out what the account looks like with `input`, once the match run has written the corrections for it.
SlateOutcome _outcome(BalanceCheckData data, BalanceCheckInput input, String key) {
  Map<String, double> before = data.reconciler.slateCorrections();
  Map<String, double> after = BalanceReconciler(input, now: data.now).slateCorrections();
  Set<String> slates = {for (BalanceRowInput b in data.input.balances) if (b.cleanSlate) b.key};
  BalanceReconciler then = BalanceReconciler(
    input.copyWith(cashcaval: [
      for (CashcavalRowInput k in input.cashcaval)
        if (!k.correction || !slates.contains(slateOfCorrection(k.key))) k,
      for (BalanceRowInput b in input.balances)
        if (after[b.key] case double amount when amount != 0) correctionRow(b, amount),
    ]),
    now: data.now,
  );
  BalanceLines now = data.reconciler.lines;
  // What only `after` leaves alone.
  SlateWork onlyLeftBy(BalanceLines after, {required BalanceLines before}) {
    Set<String> checked = {
      for (BalanceLine line in after.lines)
        if (line.status != BalanceLineStatus.start && line.status != BalanceLineStatus.before) line.row.key,
    };
    return SlateWork(
      toReview: after.beforeSlate
          .difference(before.beforeSlate)
          .where((pk) => _waits(data.linkState, pk))
          .length,
      differing: before.differing.where((line) => !checked.contains(line.row.key)).length,
    );
  }

  int rows(BalanceLines lines) => data.input.externals
      .where((x) => !x.voided && !lines.beforeSlate.contains(x.key))
      .length;
  return SlateOutcome(
    slate: then.lines.slate,
    correction: (input.balances.any((b) => b.key == key && b.cleanSlate) ? after[key] : before[key]) ?? 0,
    accountBefore: data.reconciler.cashcavalAt(data.now),
    accountAfter: then.cashcavalAt(data.now),
    leftAlone: onlyLeftBy(then.lines, before: now),
    back: onlyLeftBy(now, before: then.lines),
    checkedRows: rows(then.lines),
    checkedBalances: then.lines.lines
        .where((line) =>
            line.status == BalanceLineStatus.matches || line.status == BalanceLineStatus.differs)
        .length,
    checkedDiffering: then.lines.allDiffering.length,
  );
}

// Whether an external transaction waits in the review queue once no clean slate holds it: nothing links it
// and the user didn't ignore it.
bool _waits(AccountLinkState state, String pk) {
  ExternalMatchDecision? decision = state.decisions[pk];
  return state.transactions[pk]?.status != ExternalRowStatus.voided &&
      !state.links.containsKey(pk) &&
      !markedVoid(decision) &&
      decision?.kind != ExternalDecisionKind.ignored;
}

// Adds the category of balance corrections when the database has none.
Future<void> ensureCorrectionCategory(FinanceDatabase db) async {
  if (await (db.select(db.categories)..where((c) => c.categoryPk.equals("0"))).getSingleOrNull() != null) {
    return;
  }
  int order = (await db.getTotalCountOfCategories())[0] ?? 0;
  await db.into(db.categories).insert(CategoriesCompanion.insert(
        categoryPk: const Value("0"),
        name: "default-category-account-amount-balancing".tr(),
        colour: const Value("0xFF607D8B"),
        iconName: const Value("charts.png"),
        dateTimeModified: Value(DateTime.now()),
        order: order,
        income: const Value(false),
      ));
}
