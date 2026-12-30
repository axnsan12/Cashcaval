import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, entryRefOf;
import 'package:budget/struct/external/decisions.dart' show linkChosen;
import 'package:budget/struct/external/links.dart' show isPendingEntry;
import 'package:flutter/foundation.dart' show immutable;

// The bank transactions that the user chose for a transaction that isn't saved yet (EA-30). They all belong to one
// external account. The save of the transaction links them.
@immutable
class BankChoice {
  const BankChoice({required this.account, required this.linkedTo, required this.rows, this.statementExtension});

  final ExternalAccount account;
  final List<ExternalTransaction> rows;
  // What each of them was linked to when the user chose it, by its key. The save takes it from there.
  final Map<String, CashcavalEntryRef?> linkedTo;
  final String? statementExtension;

  // Whether the choice still belongs to a transaction that was saved in another account since.
  bool fits(Transaction saved) => account.walletFk == saved.walletFk;
}

// Links what the user chose to the transaction that was just saved, in the same database transaction. A transaction that
// still waits to be paid is left to `settleBankChoice` (widgets/bankChoice.dart), which pays it. Returns the keys that it linked.
Future<List<String>> linkBankChoice(FinanceDatabase db, BankChoice choice, Transaction saved) async =>
    !choice.fits(saved) || isPendingEntry(saved)
        ? const []
        : linkChosen(db, choice.linkedTo, entryRefOf(saved));
