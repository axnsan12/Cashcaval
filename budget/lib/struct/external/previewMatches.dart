import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/linkState.dart';
import 'package:budget/struct/external/links.dart' show EffectiveLink;
import 'package:budget/struct/external/matchRunner.dart';
import 'package:budget/struct/external/matching.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/parsedRow.dart';
import 'package:budget/struct/external/reconcile.dart' show loadBalanceCheck;
import 'package:budget/struct/merchantNames.dart' show fallbackMerchantName;

// What a statement's rows would match before the import (EA-08): rows Cashcaval already has, new rows,
// and rows to check, plus the payments other sources saw near the period's end that the statement
// doesn't list and that wait for the next one (EA-42). Nothing is written.

enum PreviewMatchState { inCashcaval, newRow, check }

class StatementPreviewMatches {
  const StatementPreviewMatches({
    required this.states,
    required this.awaiting,
    required this.postingDelay,
  });
  // One state per previewed row, in order.
  final List<PreviewMatchState> states;
  // External transactions that the statement doesn't list and that may still post after its end.
  final List<ExternalTransaction> awaiting;
  final int postingDelay;

  int count(PreviewMatchState state) => states.where((s) => s == state).length;
  double get awaitingTotal => awaiting.fold(0.0, (sum, x) => sum + (x.amount ?? 0));
  DateTime? get awaitingFrom => awaiting.isEmpty
      ? null
      : awaiting.map((x) => x.eventDate).reduce((a, b) => a.isBefore(b) ? a : b);
  DateTime? get awaitingTo => awaiting.isEmpty
      ? null
      : awaiting.map((x) => x.eventDate).reduce((a, b) => a.isAfter(b) ? a : b);
}

// Returns the preview's match states for `rows` of a statement that ends on `periodEnd`. A row is in
// Cashcaval when it would join an external transaction that is already linked, or when the engine would
// link it automatically; a row the engine would only suggest is to check; anything else is new.
Future<StatementPreviewMatches> previewMatches(
  FinanceDatabase db,
  ExternalAccount account,
  List<ParsedRow> rows,
  DateTime periodEnd,
) async {
  AccountLinkState state = await loadLinkState(db, account);
  TransactionWallet? wallet = await db.getWalletInstanceOrNull(account.walletFk);
  int decimals = wallet?.decimals ?? 2;
  double unit = 0.5 / pow(10, decimals);
  int delay = state.postingDelay;

  // Rows that join an external transaction of another source: same amount, and the booking may
  // lag the payment by up to the posting delay.
  List<ExternalTransaction> open = [
    for (ExternalTransaction x in state.transactions.values)
      if (x.status != ExternalRowStatus.voided && !confirmedByCompleteSource(x)) x,
  ]..sort((a, b) => a.eventDate.compareTo(b.eventDate));
  Set<String> joined = {};
  List<PreviewMatchState?> states = List.filled(rows.length, null);
  for (int i = 0; i < rows.length; i++) {
    ParsedRow row = rows[i];
    if (row.amount == null) continue;
    for (ExternalTransaction x in open) {
      if (joined.contains(x.externalTransactionPk) || x.amount == null) continue;
      int gap = dayGap(x.eventDate, row.eventDate);
      if ((x.amount! - row.amount!).abs() >= unit || gap < -1 || gap > delay) continue;
      joined.add(x.externalTransactionPk);
      if (state.links.containsKey(x.externalTransactionPk)) states[i] = PreviewMatchState.inCashcaval;
      break;
    }
  }

  // The engine's view of the rest, against the wallet's unlinked entries.
  MatchInput? base = await loadMatchInput(
    db,
    account.externalAccountPk,
    balances: await loadBalanceCheck(db, account, linkState: state),
  );
  if (base != null) {
    List<MatchExternal> externals = [
      for (int i = 0; i < rows.length; i++)
        if (states[i] == null && rows[i].amount != null)
          MatchExternal(
            pk: "row-$i",
            eventDate: rows[i].eventDate,
            timeKnown: rows[i].eventTimeKnown,
            amount: rows[i].amount,
            bookingDate: rows[i].bookingDate,
            displayName: rows[i].counterparty == null ? null : fallbackMerchantName(rows[i].counterparty!),
            counterparty: rows[i].counterparty,
            note: rows[i].note,
            kindHint: rows[i].kindHint,
            groupRef: rows[i].groupRef,
          ),
    ];
    Set<String> linkedHere = {for (EffectiveLink l in state.links.values) l.key};
    Map<String, MatchOutcome> outcomes = runMatching(MatchInput(
      account: base.account,
      externals: externals,
      entries: [for (MatchEntry e in base.entries) if (!linkedHere.contains(e.key)) e],
      otherEntries: base.otherEntries,
      dues: base.dues,
    ));
    for (MatchExternal x in externals) {
      int i = int.parse(x.pk.substring(4));
      ExternalMatchKind kind = outcomes[x.pk]?.kind ?? ExternalMatchKind.none;
      states[i] = switch (kind) {
        ExternalMatchKind.autoLinked => PreviewMatchState.inCashcaval,
        ExternalMatchKind.none => PreviewMatchState.newRow,
        _ => PreviewMatchState.check,
      };
    }
  }

  // Payments near the end that the statement doesn't list wait for the next one.
  DateTime end = DateTime(periodEnd.year, periodEnd.month, periodEnd.day);
  List<ExternalTransaction> awaiting = [
    for (ExternalTransaction x in open)
      if (!joined.contains(x.externalTransactionPk) &&
          dayGap(x.eventDate, end) >= 0 &&
          dayGap(end, x.eventDate.add(Duration(days: delay))) > 0)
        x,
  ];
  return StatementPreviewMatches(
    states: [for (PreviewMatchState? s in states) s ?? PreviewMatchState.newRow],
    awaiting: awaiting,
    postingDelay: delay,
  );
}
