import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CompositeItemDraft;
import 'package:budget/struct/linkedEdits.dart';

// What the sheet of an item reads and changes of the page's fees and refunds (docs/features/repeating-receipts-and-fees.md
// §4.10). The sheet changes `edits`, a copy, which the page takes over with Done.
class ItemLinks {
  ItemLinks({
    required this.edits,
    required this.stored,
    required this.loadStored,
    required this.accounts,
    required this.mainWith,
    required this.canAdd,
    this.linkedTo,
  });

  final LinkedEdits edits;
  // The stored rows that are linked to the transaction and its items.
  List<Transaction> stored;
  final Future<List<Transaction>> Function() loadStored;
  final Map<String, TransactionWallet> accounts;
  // Returns the transaction of the page with this item as the sheet has it now.
  final EditedMain Function(CompositeItemDraft item) mainWith;
  // Whether fees and refunds can be added to items of this page.
  final bool canAdd;
  // On the page of a linked transaction that was reached from its main one: that main one.
  final EditedMain? linkedTo;

  // Reads the stored rows again, after the user changed one of them on its page.
  Future<void> reread() async => stored = await loadStored();

  // Returns `main` with what is linked to it and its items.
  EditedMain withLinked(EditedMain main) => main.withLinked(edits.applyTo(stored, main, accounts));
}
