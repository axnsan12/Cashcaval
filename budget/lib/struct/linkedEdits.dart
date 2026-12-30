import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/external/bankChoice.dart' show BankChoice;
import 'package:budget/struct/labelNotes.dart' show LabelNames, storedLabel;
import 'package:budget/struct/labels.dart' show Label;
import 'package:budget/struct/linkedFollow.dart' show MainChange;
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/widgets.dart' show BuildContext, immutable;

// The new fees and the new money that came back which the page of a main transaction holds until that is saved
// (docs/features/repeating-receipts-and-fees.md §4.10). They are saved and discarded with it.

// A new linked transaction as its own page left it.
@immutable
class LinkedEdit {
  const LinkedEdit({
    required this.row,
    required this.main,
    this.items,
    this.labels,
    this.titleCategory,
    this.attach,
    this.bankChoice,
    this.removed = false,
  });

  // The transaction as its page would save it. An itemized one is the whole. It has a key that no stored row has.
  final Transaction row;
  // What it is linked to, as that was when the edit was made: the main transaction as a whole, or one of its items.
  final Transaction main;
  // The items of an itemized one. Nothing changes them here, so whoever edits or saves them takes a copy.
  final CompositeDraft? items;
  // The tags and people as its page had them last. They tell what happened to the ones that its notes name since then.
  final NoteLabels? labels;
  // The category that the user chose for its title, which the save teaches the title.
  final TransactionCategory? titleCategory;
  // Attaches the photos of a receipt scan to the saved transaction.
  final Future<bool> Function(BuildContext context, CashcavalEntryRef saved)? attach;
  // The bank transactions that the save links to it.
  final BankChoice? bankChoice;
  // Whether the user took it out again.
  final bool removed;

  String get key => row.transactionPk;

  LinkedEdit _copyWith({Transaction? row, Transaction? main, CompositeDraft? items}) => LinkedEdit(
        row: row ?? this.row,
        main: main ?? this.main,
        items: items ?? this.items,
        labels: labels,
        titleCategory: titleCategory,
        attach: attach,
        bankChoice: bankChoice,
        removed: removed,
      );

  // Returns the edit after its main transaction changed on the page, which now has `now`. It goes along when it is on the
  // main transaction's day, as a stored one does after a save (MainChange). Money that came back also takes a new title
  // and category of its purchase, while it still has the old ones.
  LinkedEdit following(Transaction now, Map<String, TransactionWallet> accounts) {
    MainChange change = MainChange.between(main, now);
    Transaction moved = row;
    CompositeDraft? draft = items;
    if (!change.isEmpty && _sameDay(row.dateCreated, main.dateCreated) && change.concerns(row)) {
      moved = change.rowAfter(row, accounts);
      if (draft != null) change.changeDraft(draft = draft.copy(), accounts);
    }
    if (main.transactionPk == now.transactionPk &&
        isLinked(row) &&
        !isFee(row) &&
        !isTransferSide(main) &&
        !isTransferSide(now)) {
      if (row.name == main.name) {
        moved = moved.copyWith(name: now.name);
        if (draft != null) draft = draft.copy()..name = now.name;
      }
      if (draft == null && row.categoryFk == main.categoryFk && row.subCategoryFk == main.subCategoryFk) {
        moved = moved.copyWith(categoryFk: now.categoryFk, subCategoryFk: Value(now.subCategoryFk));
      }
    }
    return _copyWith(row: moved, main: now, items: draft);
  }

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
}

// Says that the save of a main transaction failed because of `edit`.
class LinkedEditError implements Exception {
  const LinkedEditError(this.edit, this.cause);
  final LinkedEdit edit;
  final Object cause;

  @override
  String toString() => cause.toString();
}

// A saved edit, with the transaction that it wrote.
typedef SavedLinkedEdit = ({LinkedEdit edit, Transaction saved});

// The key of a linked transaction as one: its own, or that of the itemized transaction it is an item of.
String linkedKeyOf(Transaction t) => t.compositeFk == null ? t.transactionPk : wholeCompositeKey(t.compositeFk!);

// The main transaction as its page has it now: the whole, and the items that others can be linked to.
class EditedMain {
  EditedMain(this.whole, {this.items = const [], this.linked = const []});
  final Transaction whole;
  final List<Transaction> items;
  // What is linked to it and its items as the page shows it.
  final List<Transaction> linked;

  EditedMain withLinked(List<Transaction> linked) => EditedMain(whole, items: items, linked: linked);

  // What is linked to the whole and its items, or to one item.
  Iterable<Transaction> linkedTo(Transaction t) => t.transactionPk == whole.transactionPk
      ? linked
      : linked.where((row) => row.linkedTransactionFk == t.transactionPk);

  late final Map<String, Transaction> _byKey = {
    for (Transaction t in [...items, whole]) t.transactionPk: t,
  };

  // The whole or the item with this key. Null for the key of anything else.
  Transaction? at(String? key) => _byKey[key];

  // What something linked to `key` belongs to. An item that is gone leaves it to the whole.
  Transaction mainOf(String? key) => _byKey[key] ?? whole;

  // Reads the main transaction that `t` is, or is an item of, as it is stored. Null when it is gone.
  static Future<EditedMain?> stored(FinanceDatabase db, Transaction t) async {
    String key = linkedKeyOf(t);
    Transaction? whole = await mainTransaction(db, key);
    if (whole == null) return null;
    return EditedMain(whole,
        items: isWholeComposite(whole) ? await itemsOf(db, whole.compositeFk!) : const [],
        linked: await linkedRowsOf(db, key));
  }
}

// All edits that a page holds. The page shows them with the stored linked transactions (`applyTo`).
class LinkedEdits {
  LinkedEdits();

  // The same edits, which can change on their own, such as while the sheet of an item is open.
  LinkedEdits.from(LinkedEdits other) : _edits = {...other._edits};

  // By key, in the order in which they were made.
  Map<String, LinkedEdit> _edits = {};

  bool get isEmpty => _edits.isEmpty;
  bool get isNotEmpty => _edits.isNotEmpty;
  Iterable<LinkedEdit> get all => _edits.values;

  // The edit of the linked transaction that the row belongs to, or null when that is stored.
  LinkedEdit? of(Transaction t) =>
      _edits[t.transactionPk] ??
      all
          .where((edit) => edit.items?.items.any((item) => item.key == t.transactionPk) ?? false)
          .firstOrNull;

  // Takes over what the page of a linked transaction returned.
  void put(LinkedEdit edit) {
    if (edit.removed) {
      _edits.remove(edit.key);
    } else {
      _edits[edit.key] = edit;
    }
  }

  void takeOver(LinkedEdits other) => _edits = {...other._edits};

  // Whether both hold the same edits, such as after one was added and taken out again.
  bool sameAs(LinkedEdits other) => mapEquals(_edits, other._edits);

  // The kinds of what is linked to the main transaction, of the stored rows and of the edits.
  List<TransactionLinkType> kinds(List<Transaction> stored) => [
        for (Transaction t in stored) ?t.linkType,
        for (LinkedEdit edit in all)
          if (edit.items == null) ...[
            if (isLinked(edit.row)) ?edit.row.linkType
          ] else ...[
            for (CompositeItemDraft item in edit.items!.items)
              if (item.isLinked) ?item.linkType,
            if (edit.items!.openAmountIsLinked) ?edit.items!.restLinkType,
          ],
      ];

  // Returns the edits as they are after the changes of the main transaction so far.
  List<LinkedEdit> following(EditedMain main, Map<String, TransactionWallet> accounts) => [
        for (LinkedEdit edit in _edits.values)
          edit.following(main.mainOf(edit.main.transactionPk), accounts),
      ];

  // Returns the rows linked to the main transaction as the page shows them, oldest first: the stored ones and the edits.
  List<Transaction> applyTo(
    List<Transaction> stored,
    EditedMain main,
    Map<String, TransactionWallet> accounts,
  ) {
    if (_edits.isEmpty) return stored;
    List<Transaction> rows = [
      ...stored,
      for (LinkedEdit edit in following(main, accounts))
        for (Transaction t in edit.items == null
            ? [edit.row]
            : rowsOfDraft(
                // What isn't itemized has the key of the edit.
                edit.items!.copy()..items = [...edit.items!.items, ?notItemizedItemOf(edit.items!, key: edit.key)],
                accounts[edit.items!.walletPk]))
          if (mainKeyOf(t) case String key) withLink(t, main.mainOf(key), t.linkType),
    ];
    return rows
      ..sort((a, b) {
        int byDate = a.dateCreated.compareTo(b.dateCreated);
        return byDate != 0 ? byDate : a.transactionPk.compareTo(b.transactionPk);
      });
  }

  // Writes the edits after the main transaction was saved as `saved`, in the same database transaction. `page` is the
  // main transaction as the page had it, and `savedKeys` holds the keys of the rows that its new items got. Returns what
  // it wrote. Throws when the rules don't allow a link any more, such as money back for what is now an income, because a
  // fee or refund without its link would be a transaction that the user never asked for.
  Future<List<SavedLinkedEdit>> save(
    FinanceDatabase db,
    Transaction saved, {
    required EditedMain page,
    required Map<String, TransactionWallet> accounts,
    Map<String, String> savedKeys = const {},
  }) async {
    List<SavedLinkedEdit> written = [];
    // The rows of the items that the main transaction has now.
    Map<String, Transaction> items = {
      if (isWholeComposite(saved))
        for (Transaction t in await itemsOf(db, saved.compositeFk!)) t.transactionPk: t,
    };
    // A link to the whole stays one to the whole, also when the save split or merged it.
    Transaction mainOf(String? key) =>
        key == page.whole.transactionPk ? saved : items[savedKeys[key] ?? key] ?? saved;
    Transaction fittingMainOf(String? key, {required bool income, required TransactionLinkType? type}) {
      Transaction main = mainOf(key);
      if (type == null || !linkFits(main, income: income, type: type)) throw CompositeError("cannot-be-linked");
      return main;
    }
    // Returns null when the amount can't be saved.
    Future<Transaction?> write(LinkedEdit edit) async {
      if (edit.items != null) {
        CompositeDraft draft = edit.items!.copy();
        if (edit.labels != null) {
          LabelNames names = await LabelNames.load(db);
          for (Label label in edit.labels!.storedLabels) {
            replaceLabel(draft, label, storedLabel(names, label));
          }
        }
        for (CompositeItemDraft item in draft.items) {
          if (!item.isLinked) continue;
          item.linkTo(fittingMainOf(item.mainKey, income: item.income, type: item.linkType), item.linkType);
        }
        bool openAmountIsLinked = draft.openAmountIsLinked;
        if (!openAmountIsLinked && !draft.items.any((item) => item.isLinked)) throw CompositeError("cannot-be-linked");
        if (draft.restLinkType != null) {
          String? key = mainKeyOf(edit.row);
          Transaction rest = openAmountIsLinked
              ? fittingMainOf(key, income: draft.notItemized > 0, type: draft.restLinkType)
              : mainOf(key);
          bool whole = isWholeComposite(rest);
          draft
            ..restLinkedTransactionFk = whole ? null : rest.transactionPk
            ..restLinkedCompositeFk = whole ? rest.compositeFk : null;
        }
        return TransactionItems(draft).save(db);
      }
      TransactionLinkType? type = edit.row.linkType;
      Transaction main = fittingMainOf(mainKeyOf(edit.row), income: edit.row.income, type: type);
      int? rowId = await db.createOrUpdateTransaction(withLink(edit.row, main, type), insert: true);
      if (rowId == null) return null;
      Transaction row = await db.getTransactionFromRowId(rowId);
      await edit.labels?.save(row.transactionPk);
      return row;
    }

    for (LinkedEdit edit in following(page, accounts)) {
      try {
        if (await write(edit) case Transaction row) written.add((edit: edit, saved: row));
      } catch (e, stackTrace) {
        Error.throwWithStackTrace(LinkedEditError(edit, e), stackTrace);
      }
    }
    return written;
  }
}
