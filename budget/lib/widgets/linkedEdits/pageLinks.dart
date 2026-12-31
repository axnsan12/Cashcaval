import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show addAssociatedTitles;
import 'package:budget/pages/openTransaction.dart' show openStoredTransaction;
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/bankChoice.dart';
import 'package:budget/struct/linkedEdits.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/bankChoice.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/linkedEdits/itemLinks.dart';
import 'package:budget/widgets/linkedEdits/linkedPage.dart';
import 'package:budget/widgets/linkPickerSheet.dart' show linkTypeName, openRefundItemsSheet;
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

typedef _Attach = Future<bool> Function(BuildContext context, CashcavalEntryRef saved);

// Attaches the photos of a scan from an earlier time that a page was open, and the ones of this time.
_Attach? attachBoth(_Attach? before, _Attach? now) => before == null || now == null
    ? before ?? now
    : (context, saved) async {
        bool attached = await before(context, saved);
        return context.mounted && await now(context, saved) && attached;
      };

// What is linked to the transaction that the add and edit page edits: its fees and the money that came back
// (docs/features/repeating-receipts-and-fees.md §4.10).
//
// `linkedRows` are the stored ones, which a stream keeps up to date. Their own pages save them. What the user adds from
// here is in `linkedEdits` until this page saves. The page shows both together.
mixin PageLinks<T extends StatefulWidget> on State<T>, PageItems<T> {
  List<Transaction> linkedRows = [];
  StreamSubscription<List<Transaction>>? _linkedRowsSubscription;
  final LinkedEdits linkedEdits = LinkedEdits();
  List<SavedLinkedEdit> _written = [];
  // The bank transactions that the last save linked to each of them, by the key of the edit.
  Map<String, List<String>> _bankLinks = {};

  // The transaction that the page opened with, or null for a new one.
  Transaction? get openedTransaction;
  // How the page works for a linked transaction that was opened from its main one.
  LinkedPage? get linkedPage;
  // The key of the transaction whose page is under this one and opened it.
  String? get openedFrom;
  Future<void> leave([Object? result]);
  // The kind of the link that the page has, or had last.
  TransactionLinkType get linkType;
  // Links the transaction of the page to `main`.
  void linkTo(Transaction main);
  // The bank transactions that the user chose for the transaction, while it isn't saved yet.
  BankChoice? get bankChoice;

  // The main transaction that led back to this page, which had opened it with Linked To.
  EditedMain? _cameBackFrom;

  // On the page of a linked transaction that was reached from its main one: that main one. The page can link to it and
  // its items alone.
  EditedMain? get reachedFrom => linkedPage?.main ?? _cameBackFrom;

  // Opens the main transaction. When the user comes back through its card, this page was reached from it.
  Future<void> openMain(Transaction main) async {
    Transaction? opened = openedTransaction;
    Object? result = await openStoredTransaction(context, main,
        openedFrom: opened == null ? null : linkedKeyOf(opened));
    if (result != true) return;
    EditedMain? stored = await EditedMain.stored(database, main);
    if (mounted) setState(() => _cameBackFrom = stored);
  }

  // Lets the page link to any transaction again, once its link is gone.
  void forgetMain() => _cameBackFrom = null;

  // Whether the page of the main transaction holds this one until its own save.
  bool get isHeld => linkedPage?.held == true;

  // Whether this is a new fee or new money that comes back. It is one only with its link, so nothing takes that off.
  bool get mustStayLinked => linkedPage != null && (isHeld || openedTransaction == null);

  Map<String, TransactionWallet> get _accounts => Provider.of<AllWallets>(context, listen: false).indexedByPk;

  void watchLinked(String transactionPk) =>
      _linkedRowsSubscription = watchLinkedRowsOf(database, transactionPk).listen((rows) {
        if (mounted) setState(() => linkedRows = rows);
      });

  // The transaction as the page has it now, with its items. `edited` is an item as its sheet has it, new or not.
  EditedMain get editedMain => _mainWith(null);

  // The transaction as the page has it now, with what its own account pays. The bank has that and not the price, when
  // several accounts pay a purchase.
  Transaction get editedInAccount {
    CategoryChoice? category = hasItems ? items!.draft.rootCategory : null;
    Transaction entered = createTransaction();
    // A purchase that several accounts paid is stored with what its own account paid.
    if (hasItems && items!.payments.isNotEmpty) {
      TransactionCurrency? paid = items!.draft.payment;
      entered = paid == null
          ? entered.copyWith(amount: items!.paidByMain)
          : withTransactionCurrency(entered, paid);
    }
    return entered.copyWith(
      compositeFk: Value(openedTransaction?.compositeFk),
      categoryFk: category?.categoryPk,
      subCategoryFk: category == null ? const Value.absent() : Value(category.subCategoryPk),
    );
  }

  EditedMain _mainWith(CompositeItemDraft? edited) {
    Transaction whole = editedInAccount;
    if (!hasItems && edited == null) return EditedMain(whole);
    CompositeDraft draft = items!.draft;
    if (edited != null) {
      int index = draft.items.indexWhere((item) => item.key == edited.key);
      draft = draft.copy()..items = [...draft.items];
      if (index < 0) {
        draft.items.add(edited);
      } else {
        draft.items[index] = edited;
      }
    }
    TransactionWallet? account = _accounts[draft.walletPk];
    List<Transaction> rows = [
      ...rowsOfDraft(draft, account),
      // What isn't itemized has a row once it is saved.
      if (draft.openItem?.$1 case CompositeItemDraft open when draft.notItemized != 0)
        ...rowsOfDraft(draft.copy()..items = [open.copy()..amount = draft.notItemized], account),
    ];
    return EditedMain(atPrice(whole, rows), items: rows);
  }

  @override
  ItemLinks? get itemLinks => ItemLinks(
        edits: LinkedEdits.from(linkedEdits),
        stored: linkedRows,
        loadStored: () async => openedTransaction == null
            ? const []
            : await linkedRowsOf(database, openedTransaction!.transactionPk),
        accounts: _accounts,
        mainWith: _mainWith,
        canAdd: !isHeld,
        linkedTo: reachedFrom,
      );

  @override
  void takeItemLinks(LinkedEdits edits) => setState(() => linkedEdits.takeOver(edits));

  @override
  Map<String, MoneyBack>? get backByItem {
    if (linkedEdits.isEmpty) return null;
    EditedMain main = _mainWithLinked;
    return {
      for (Transaction item in main.items)
        item.transactionPk: ?moneyBackOf(item, main.linkedTo(item), currencies: _currencies),
    };
  }

  // Whether anything is linked, and whether money came back. These don't need the transaction as the page has it, which
  // asks for them itself.
  bool get hasLinked => linkedEdits.kinds(linkedRows).isNotEmpty;
  bool get hasMoneyBack => linkedEdits.kinds(linkedRows).any((type) => type != TransactionLinkType.fee);

  // The transaction as the page has it now, with what is linked to it.
  EditedMain get _mainWithLinked {
    EditedMain main = editedMain;
    return main.withLinked(linkedEdits.applyTo(linkedRows, main, _accounts));
  }

  // Whether others can be linked to the transaction as edited. A linked transaction that another page holds has none, and
  // neither has an itemized one whose items are all fees or refunds.
  bool get canAddLinked =>
      !isHeld && canHaveLinked(editedMain.whole) && !(hasItems && items!.allLinked);

  Future<void> addLinked(TransactionLinkType type) async {
    EditedMain main = _mainWithLinked;
    _hold(await openNewLinked(context, main, main.whole, type, payer: _payerInPlace));
  }

  // The account that paid most of the purchase while the account of the page pays nothing of it.
  PayerInPlace? get _payerInPlace {
    if (!hasItems || items!.payments.isEmpty || items!.paidByMain != 0) return null;
    CompositeItemDraft most = items!.payments.reduce((a, b) => b.amount > a.amount ? b : a);
    TransactionWallet? main = _accounts[items!.draft.walletPk], other = _accounts[most.transferWalletPk];
    if (main == null || other == null || most.amount == 0) return null;
    double worth = most.accountAmountIn(items!.draft.currency) ?? most.amount * (items!.draft.currency?.rate ?? 1);
    double? paid = legAmountOf(most, items!.draft, main, other)?.abs();
    return paid == null || worth == 0 ? null : (walletPk: other.walletPk, rate: paid / worth);
  }

  // Opens the page of a linked transaction. When it opened this page, that is the way back to it.
  Future<void> openLinked(Transaction row) async {
    if (linkedKeyOf(row) == openedFrom) return leave(true);
    EditedMain main = _mainWithLinked;
    LinkedEdit? edit = linkedEdits.following(main, _accounts).where((e) => e.key == linkedEdits.of(row)?.key).firstOrNull;
    if (edit == null) return openSavedLinked(context, row);
    _hold(await openHeldLinked(context, main, edit));
  }

  // Asks which items came back and opens the refund for them: a transaction for one item, and one with a linked item
  // each for more.
  Future<void> refundItems() async {
    EditedMain main = _mainWithLinked;
    List<Transaction>? chosen =
        await openRefundItemsSheet(context, refundableItems(main.items, main.linked, currencies: _currencies));
    if (chosen == null || chosen.isEmpty || !mounted) return;
    _hold(chosen.length == 1
        ? await openNewLinked(context, main, chosen.single, TransactionLinkType.refund)
        : await openNewItemizedRefund(context, main, chosen));
  }

  Map<String, String?> get _currencies => _accounts.map((pk, account) => MapEntry(pk, account.currency));

  void _hold(LinkedEdit? edit) {
    if (edit == null || !mounted) return;
    setState(() => linkedEdits.put(edit));
  }

  // The card of what is linked, or null without anything.
  Widget? linkedCard() {
    if (!hasLinked) return null;
    EditedMain main = _mainWithLinked;
    return LinkedCard(
      target: main.whole,
      linked: main.linked,
      edits: linkedEdits,
      itemNames: {for (Transaction t in main.items) t.transactionPk: t.name},
      onOpen: openLinked,
      onAdd: canAddLinked ? addLinked : null,
    );
  }

  // Writes what the page holds, in the database transaction that saved the main one as `saved`.
  Future<void> saveLinked(Transaction saved, EditedMain page) async {
    _written = [];
    if (linkedEdits.isEmpty) return;
    for (LinkedEdit edit in linkedEdits.all) {
      if (edit.titleCategory != null) await addAssociatedTitles(edit.row.name, edit.titleCategory!);
    }
    _written = await linkedEdits.save(database, saved,
        page: page, accounts: _accounts, savedKeys: hasItems ? items!.savedKeys : const {});
    _bankLinks = {
      for (SavedLinkedEdit written in _written)
        if (written.edit.bankChoice case BankChoice choice)
          written.edit.key: await linkBankChoice(database, choice, written.saved),
    };
  }

  // Runs after the save: finishes the links to bank transactions, and attaches the photos of receipts, as the pages of the
  // linked transactions would. Returns whether every photo is attached.
  Future<bool> afterLinkedSaved() async {
    bool attached = true;
    for (SavedLinkedEdit written in _written) {
      if (!mounted) break;
      if (written.edit.attach case _Attach attach) {
        if (!await attach(context, entryRefOf(written.saved))) attached = false;
      }
      if (written.edit.bankChoice case BankChoice choice) {
        await settleBankChoice(choice, written.saved, _bankLinks[written.edit.key] ?? const []);
      }
    }
    return attached;
  }

  // The keys of the linked transactions that the last save added (linkedKeyOf).
  Set<String> get newLinkedKeys => {for (SavedLinkedEdit written in _written) written.saved.transactionPk};

  // Says which linked transaction keeps the main one from being saved, and opens it with a tap.
  void showLinkedError(LinkedEditError error) {
    Object cause = error.cause;
    Transaction row = error.edit.row;
    openSnackbar(SnackbarMessage(
      title: "cannot-create-transaction".tr(),
      description: [
        linkTypeName(row.linkType ?? TransactionLinkType.refund),
        if (row.name.trim() != "") row.name.trim(),
        cause is CompositeError
            ? cause.reason.tr()
            : cause == "category-no-longer-exists"
                ? "category-no-longer-exists".tr()
                : cause.toString(),
      ].join(" · "),
      icon: appStateSettings["outlinedIcons"] == true ? Icons.warning_amber_outlined : Icons.warning_amber_rounded,
      onTap: () {
        if (mounted) openLinked(row);
      },
    ));
  }

  // Closes the page of a linked transaction and hands it to the page of its main one, which holds it until its save.
  void hold({required Transaction main, required TransactionCategory? titleCategory}) {
    LinkedPage page = linkedPage!;
    _keepLinked(page.main.whole);
    pageToItems();
    Transaction row = createTransaction();
    popPage(
      context,
      LinkedEdit(
        row: row.copyWith(
          transactionPk: page.edit?.key ?? uuid.v4(),
          compositeFk: const Value(null),
        ),
        main: main,
        items: hasItems ? items!.draft.copy() : null,
        labels: noteLabels..stopWatching(),
        titleCategory: titleCategory,
        attach: attachBoth(page.edit?.attach, takeReceipt()),
        bankChoice: bankChoice,
      ),
    );
  }

  // Links what the page has to `main` when no part of it is linked any more, such as after the items of a refund that each
  // had a link were deleted.
  void _keepLinked(Transaction main) {
    if (!hasItems) {
      if (!isLinked(createTransaction())) linkTo(main);
    } else if (!items!.hasLinks) {
      items!.linkOrdinary(main, linkType);
    }
  }

  // Closes the page of a linked transaction that isn't saved yet and takes it out of the card.
  void holdRemoved() =>
      popPage(context, LinkedEdit(row: openedTransaction!, main: linkedPage!.main.whole, removed: true));

  @override
  void dispose() {
    _linkedRowsSubscription?.cancel();
    super.dispose();
  }
}
