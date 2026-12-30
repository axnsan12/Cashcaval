import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show ResolvedEntry;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/bankChoice.dart';
import 'package:budget/struct/external/links.dart' show isPendingEntry;
import 'package:budget/struct/external/statementFiles.dart' show lastStatementExtension;
import 'package:budget/widgets/bankChoice.dart';
import 'package:budget/widgets/bankRowPicker.dart';
import 'package:budget/widgets/externalTransactionChip.dart';
import 'package:budget/widgets/linkedEdits/pageLinks.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:flutter/material.dart';

// The bank transactions of a transaction that the add and edit page hasn't saved yet (EA-30). The page keeps what the
// user chooses, and links it with its save. A saved transaction has its own box, which links at once
// (ExternalTransactionChip).
mixin PageBankLinks<T extends StatefulWidget> on State<T>, PageItems<T>, PageLinks<T> {
  // By external account. The choice for the account that the page shows counts, and the user can go back to the others.
  final Map<String, BankChoice> _choices = {};
  // The choice that the last save linked, with the keys that it linked.
  (BankChoice, List<String>)? _linked;

  // The key of the account that the page has now.
  String get pageWalletPk;
  // Fills the fields that are still empty from the bank transactions that the user chose. A field that has the value of an
  // earlier choice counts as empty, and without any bank transaction it is empty again.
  Future<void> fillFromBank(List<ExternalTransaction> rows);

  bool get hasBankChoice => _choices.isNotEmpty;

  @override
  BankChoice? get bankChoice => _choices.values.where((c) => c.account.walletFk == pageWalletPk).firstOrNull;

  void takeBankChoice(BankChoice? choice) {
    if (choice != null) _choices[choice.account.externalAccountPk] = choice;
  }

  // The transaction as the page has it now, as the picker compares it with the bank transactions.
  ResolvedEntry entryAsEdited({String? categoryName}) {
    Transaction t = editedMain.whole;
    return ResolvedEntry(
      date: t.dateCreated,
      walletPk: t.walletFk,
      total: t.amount,
      name: t.name,
      categoryName: categoryName ?? "",
      income: t.income,
      originalAmount: t.originalAmount,
      originalCurrency: t.originalCurrency,
    );
  }

  // The box of a transaction that isn't saved yet. Without a choice, it is empty and stands under More Options, because
  // most new transactions aren't at the bank yet.
  Widget unsavedBankBox({required bool inMoreOptions, String? categoryName}) => UnsavedBankChip(
        key: ValueKey("unsaved-bank-box-$inMoreOptions"),
        walletPk: pageWalletPk,
        choice: bankChoice,
        inMoreOptions: inMoreOptions,
        marksPaid: isPendingEntry(createTransaction()),
        onChoose: (account) => _choose(account, categoryName),
      );

  Future<void> _choose(ExternalAccount account, String? categoryName) async {
    Transaction t = editedMain.whole;
    PickedBankRows? chosen = await chooseBankRows(
      context,
      null,
      account,
      entryAsEdited(categoryName: categoryName),
      due: isPendingEntry(t) ? t : null,
      picked: {for (ExternalTransaction x in bankChoice?.rows ?? const []) x.externalTransactionPk},
    );
    if (chosen == null) return;
    List<BankRowChoice> rows = [
      for (BankRowChoice c in chosen.choices)
        if (chosen.picked.contains(c.pk)) c,
    ];
    String? statementExtension = await lastStatementExtension(database, account.externalAccountPk);
    if (!mounted) return;
    setState(() {
      if (rows.isEmpty) {
        _choices.remove(account.externalAccountPk);
      } else {
        _choices[account.externalAccountPk] = BankChoice(
          account: account,
          rows: [for (BankRowChoice c in rows) c.row.x],
          linkedTo: {for (BankRowChoice c in rows) c.pk: c.row.link?.ref},
          statementExtension: statementExtension,
        );
      }
    });
    await fillFromBank([for (BankRowChoice c in rows) c.row.x]);
  }

  // Links the choice in the database transaction that saved the transaction as `saved`.
  Future<void> linkBankRows(Transaction saved) async {
    BankChoice? choice = bankChoice;
    _linked = choice == null ? null : (choice, await linkBankChoice(database, choice, saved));
  }

  // Runs after the save.
  Future<void> afterBankRowsLinked(Transaction saved) async {
    if (_linked case (BankChoice choice, List<String> linked)) await settleBankChoice(choice, saved, linked);
  }
}
