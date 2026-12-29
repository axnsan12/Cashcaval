import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart' show amountRatioToPrimaryCurrencyGivenPk;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/linkedEdits.dart' show EditedMain;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/transactionPicker.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:collection/collection.dart' show mergeSort;
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The name of a kind of link, as the picker and the lists show it.
String linkTypeName(TransactionLinkType type) => "link-${type.name}".tr();

IconData linkTypeIcon(TransactionLinkType type) {
  bool outlined = appStateSettings["outlinedIcons"] == true;
  switch (type) {
    case TransactionLinkType.refund:
      return outlined ? Icons.undo_outlined : Icons.undo_rounded;
    case TransactionLinkType.cashback:
      return outlined ? Icons.savings_outlined : Icons.savings_rounded;
    case TransactionLinkType.reimbursement:
      return outlined ? Icons.work_outline : Icons.work_rounded;
    case TransactionLinkType.fee:
      return outlined ? Icons.account_balance_outlined : Icons.account_balance_rounded;
  }
}

// What the link picker returns: the transaction to link to and the kind of link, several items of one
// receipt to give money back for, or a request to remove the link.
class LinkPick {
  const LinkPick({required this.target, required this.type})
    : items = const [],
      remove = false;
  const LinkPick.items(this.items, {required this.type})
    : target = null,
      remove = false;
  const LinkPick.remove()
    : target = null,
      type = null,
      items = const [],
      remove = true;
  final Transaction? target;
  final TransactionLinkType? type;
  // The items the row gives money back for, each through an item of its own; the row becomes a
  // receipt.
  final List<Transaction> items;
  final bool remove;
}

// Opens the link picker for `row`, the transaction being edited, unsaved. `current` is the
// transaction it is linked to now. An expense starts with the fees, and an income with refunds.
// With `severalItems`, money that comes back can be for several items of one receipt.
//
// With `within`, `row` was opened from the page of that main transaction, and the picker offers it and its items
// alone. `canRemove` says whether the link can be taken off.
Future<LinkPick?> openLinkPicker(
  BuildContext context, {
  required Transaction row,
  Transaction? current,
  TransactionLinkType? currentType,
  bool severalItems = true,
  EditedMain? within,
  bool canRemove = true,
}) async {
  // Never disposed, because the sheet still builds rows with it while it slides out.
  LinkPickerController controller = LinkPickerController(
    selected: current,
    type: currentType ??
        (row.income ? TransactionLinkType.refund : TransactionLinkType.fee),
    canChooseSeveral: severalItems && row.income,
  );
  dynamic result = await openBottomSheet(
    context,
    LinkPickerSheet(row: row, current: current, controller: controller, within: within),
    fullSnap: true,
    footer: (context) => PickerFooter(
      listenable: controller,
      builder: (context) => _LinkPickerButtons(
        controller: controller,
        current: current,
        currentType: currentType,
        canRemove: canRemove,
      ),
    ),
  );
  return result is LinkPick ? result : null;
}

// Opens "Refund Items" for the items of a receipt that can get a refund, to choose from. Returns the
// chosen items, or null when the sheet closes.
Future<List<Transaction>?> openRefundItemsSheet(
  BuildContext context,
  List<LinkCandidate> items,
) async {
  Map<String, TransactionCategory> categories = {
    for (TransactionCategory c
        in await database.getAllCategories(includeSubCategories: true))
      c.categoryPk: c,
  };
  if (!context.mounted) return null;
  if (items.isEmpty) {
    openSnackbar(SnackbarMessage(
      title: "nothing-to-refund".tr(),
      icon: appStateSettings["outlinedIcons"] == true
          ? Icons.undo_outlined
          : Icons.undo_rounded,
    ));
    return null;
  }
  LinkPickerController controller = LinkPickerController(type: TransactionLinkType.refund);
  dynamic result = await openBottomSheet(
    context,
    PopupFramework(
      title: "refund-items".tr(),
      subtitle: "refund-items-subtitle".tr(),
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (LinkCandidate c in items)
              _CandidateRow(
                candidate: c,
                category: categories[c.transaction.categoryFk],
                check: PickerCheck(controller.isChosen(c.transaction), several: true),
                onTap: () => controller.choose(c.transaction),
              ),
          ],
        ),
      ),
    ),
    fullSnap: true,
    // Add Refund for one item, Refund N Items for more.
    footer: (context) => PickerFooter(
      listenable: controller,
      builder: (context) {
        int count = controller.items.length;
        return Button(
          key: const ValueKey("refund-items-confirm"),
          label: count < 2
              ? "add-refund".tr()
              : "refund-n-items".tr(args: [count.toString()]),
          expandedLayout: true,
          disabled: count == 0,
          onTap: () => popRoute(context, controller.items),
        );
      },
    ),
  );
  controller.dispose();
  return result is List<Transaction> ? result : null;
}

// What the picker's list and its pinned buttons share: the kind, and what is chosen. That is one transaction, or items
// of one receipt.
class LinkPickerController extends ChangeNotifier {
  LinkPickerController({Transaction? selected, required this.type, this.canChooseSeveral = true}) {
    if (selected != null) choose(selected);
  }
  final bool canChooseSeveral;
  Transaction? selected;
  TransactionLinkType type;
  List<Transaction> items = [];

  // Whether the items of a receipt have check boxes. A fee belongs to one of them only.
  bool get severalItems => canChooseSeveral && type != TransactionLinkType.fee;

  // The transaction to link to, or null for none and for several items.
  Transaction? get target => selected ?? (items.length == 1 ? items.single : null);

  // Everything that is chosen.
  List<Transaction> get chosen => [?selected, ...items];

  bool isChosen(Transaction? t) => t != null && chosen.any((c) => c.transactionPk == t.transactionPk);

  // Chooses `t` in place of what was chosen. An item that has a check box can be joined by others of its receipt, and a
  // second tap takes it off.
  void choose(Transaction t) {
    if (severalItems && t.compositeFk != null && !isWholeComposite(t)) {
      List<Transaction> others = [
        for (Transaction i in items)
          if (i.compositeFk == t.compositeFk && i.transactionPk != t.transactionPk) i,
      ];
      items = isChosen(t) ? others : [...others, t];
      selected = null;
    } else {
      selected = t;
      items = [];
    }
    notifyListeners();
  }

  // Changes the kind of link. Fees have other candidates than money that comes back, so the choice goes when it
  // changes between the two.
  void setType(TransactionLinkType value) {
    if ((value == TransactionLinkType.fee) != (type == TransactionLinkType.fee)) {
      selected = null;
      items = [];
    }
    type = value;
    notifyListeners();
  }
}

class LinkPickerSheet extends StatefulWidget {
  const LinkPickerSheet({
    required this.row,
    required this.controller,
    this.current,
    this.within,
    super.key,
  });
  final Transaction row;
  final Transaction? current;
  final LinkPickerController controller;
  // The one main transaction that the sheet offers, with its items. Null offers any.
  final EditedMain? within;

  @override
  State<LinkPickerSheet> createState() => _LinkPickerSheetState();
}

// A row of the list: a transaction, or the receipt with a key and what fits best in it.
typedef _ListedCandidate = ({String? receiptPk, LinkCandidate candidate});

class _LinkPickerSheetState extends State<LinkPickerSheet> {
  String search = "";
  PickerSort sort = PickerSort.of(PickerSort.linksKey);
  int days = linkCandidateDays;
  final PickerExpanded expanded = PickerExpanded();
  late final Listenable changes = Listenable.merge([widget.controller, expanded]);
  // The composites of the listed items that can be chosen as a whole, by key.
  Map<String, LinkCandidate> wholes = {};
  late bool listsFees = widget.controller.type == TransactionLinkType.fee;
  // The kind in the chips, the transactions of the list, and the chosen ones that stand above it, as last built.
  late TransactionLinkType shownType = widget.controller.type;
  Set<String> listed = {};
  Set<String> shownApart = {};
  late Future<List<LinkCandidate>> candidates = load();
  Map<String, TransactionCategory> categories = {};

  @override
  void initState() {
    super.initState();
    if (widget.within != null) expanded.open(_withinPk);
    widget.controller.addListener(onControllerChanged);
    database.getAllCategories(includeSubCategories: true).then((list) {
      if (!mounted) return;
      setState(
        () =>
            categories = {for (TransactionCategory c in list) c.categoryPk: c},
      );
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(onControllerChanged);
    expanded.dispose();
    super.dispose();
  }

  // What is chosen stays in sight when the days or the search leave it out.
  List<Transaction> get apart => [
        for (Transaction t in widget.controller.chosen)
          if (!listed.contains(t.transactionPk)) t,
      ];

  void onControllerChanged() {
    if (!mounted) return;
    bool fees = widget.controller.type == TransactionLinkType.fee;
    if (fees != listsFees) {
      listsFees = fees;
      reload();
    } else if (widget.controller.type != shownType ||
        !setEquals({for (Transaction t in apart) t.transactionPk}, shownApart)) {
      // The rows of the list follow the choice by themselves.
      setState(() {});
    }
  }

  // Stands for the composite of `within`, which has no key before it is saved.
  String get _withinPk => widget.within!.whole.compositeFk ?? "unsaved";

  // The main transaction that the page was opened from: as a composite with its items, or alone.
  List<LinkCandidate> loadWithin(EditedMain main, TransactionLinkType type) {
    Map<String, String?> currencies = Provider.of<AllWallets>(context, listen: false)
        .indexedByPk
        .map((pk, account) => MapEntry(pk, account.currency));
    bool fits(Transaction t) => linkFits(t, income: widget.row.income, type: type);
    LinkCandidate candidate(Transaction t, {String? compositePk}) => LinkCandidate(
          transaction: compositePk == null ? t : t.copyWith(compositeFk: Value(compositePk)),
          back: moneyBackOf(
              t, main.linkedTo(t).where((row) => row.transactionPk != widget.row.transactionPk),
              currencies: currencies),
        );
    if (main.items.isEmpty) return [if (fits(main.whole)) candidate(main.whole)];
    wholes = {if (fits(main.whole)) _withinPk: candidate(main.whole)};
    return [
      for (Transaction t in main.items)
        if (fits(t)) candidate(t, compositePk: _withinPk),
    ];
  }

  Future<List<LinkCandidate>> load() async {
    TransactionLinkType type = widget.controller.type;
    if (widget.within != null) return loadWithin(widget.within!, type);
    // A search looks through all days.
    List<LinkCandidate> found = await linkCandidates(database, widget.row,
        search: search, days: search.trim().isEmpty ? days : null, type: type);
    wholes = await wholeCandidates(database, widget.row, found, type);
    return found;
  }

  void reload() => setState(() {
    candidates = load();
  });

  @override
  Widget build(BuildContext context) {
    shownType = widget.controller.type;
    return PopupFramework(
      title: "link-to".tr(),
      subtitle: (listsFees ? "link-to-subtitle-fee" : "link-to-subtitle").tr(),
      child: FutureBuilder<List<LinkCandidate>>(
        future: candidates,
        builder: (context, snapshot) {
          List<LinkCandidate> list = snapshot.data ?? [];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PickerChips<TransactionLinkType>(
                items: [
                  for (TransactionLinkType type in TransactionLinkType.values)
                    if (type != TransactionLinkType.fee || !widget.row.income) type,
                ],
                selected: widget.controller.type,
                getLabel: linkTypeName,
                onSelected: widget.controller.setType,
              ),
              SizedBox(height: 8),
              if (widget.within == null) ...[
              PickerSearchField(
                key: const ValueKey("link-search"),
                label: "link-search".tr(),
                onChanged: (value) {
                  search = value;
                  reload();
                },
              ),
              PickerSortChips(
                key: const ValueKey("link-sort"),
                sort: sort,
                settingsKey: PickerSort.linksKey,
                onChanged: (value) => setState(() => sort = value),
              ),
              ],
              if (snapshot.hasData && list.isEmpty && widget.within == null)
                PickerEmpty(search.trim().isEmpty
                    ? "no-link-candidates".tr(args: [days.toString()])
                    : "external-transactions-no-match".tr()),
              LongColumn(
                children: _sections(context, list),
                end: !snapshot.hasData || search.trim().isNotEmpty || widget.within != null
                    ? null
                    : PickerShowOlder(onTap: () {
                        days += 365;
                        reload();
                      }),
              ),
            ],
          );
        },
      ),
    );
  }

  // The best matches, then the other candidates, or all of them by date or amount. A receipt stands once, in the place
  // of its best item or in its own, and shows all of its items below it while it is expanded.
  List<Widget> _sections(BuildContext context, List<LinkCandidate> list) {
    AllComposites composites = allCompositesOf(context);
    LinkPickerController controller = widget.controller;
    Map<String, List<LinkCandidate>> receipts = {};
    for (LinkCandidate c in list) {
      if (c.transaction.compositeFk case String pk) receipts.putIfAbsent(pk, () => []).add(c);
    }
    for (List<LinkCandidate> items in receipts.values) {
      items.sort((a, b) => (a.transaction.compositeOrder ?? 0).compareTo(b.transaction.compositeOrder ?? 0));
    }
    Widget candidateRow(LinkCandidate c, {bool item = false}) => _CandidateRow(
          candidate: c,
          category: categories[c.transaction.categoryFk],
          check: PickerCheck(controller.isChosen(c.transaction), several: item && controller.severalItems),
          onTap: () => controller.choose(c.transaction),
        );
    Widget candidate(LinkCandidate c, {bool item = false}) => PickerPart<bool>(
          key: ValueKey("link-part-" + c.transaction.transactionPk),
          listenable: controller,
          value: () => controller.isChosen(c.transaction),
          builder: (context, _) => candidateRow(c, item: item),
        );
    List<Widget> receiptRows(String pk) {
      List<LinkCandidate> items = receipts[pk]!;
      LinkCandidate? whole = wholes[pk];
      bool chosen = controller.isChosen(whole?.transaction);
      bool open = expanded.contains(pk);
      return [
        _ReceiptRow(
          key: ValueKey("link-composite-" + pk),
          name: widget.within?.whole.name ?? composites.byPk[pk]?.name ?? "",
          date: items.first.transaction.dateCreated,
          walletPk: items.first.transaction.walletFk,
          total: widget.within?.whole.amount ?? composites.totalOf(pk),
          expanded: open,
          candidate: whole,
          checked: chosen,
          partly: items.any((c) => controller.isChosen(c.transaction)),
          onSelect: whole == null || chosen
              ? null
              : () {
                  expanded.open(pk);
                  controller.choose(whole.transaction);
                },
          choosable: whole != null,
          onFold: () => expanded.toggle(pk),
          foldKey: ValueKey("link-expand-" + pk),
        ),
        if (open)
          for (LinkCandidate c in items) PickerItem(child: candidateRow(c, item: true)),
      ];
    }

    Widget receipt(String pk) => PickerPart<(bool, String)>(
          key: ValueKey("link-part-" + pk),
          listenable: changes,
          value: () => (
            expanded.contains(pk),
            [
              for (Transaction t in controller.chosen)
                if (t.compositeFk == pk) t.transactionPk,
            ].join(" "),
          ),
          builder: (context, _) =>
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: receiptRows(pk)),
        );

    listed = {
      for (LinkCandidate c in [...list, ...wholes.values]) c.transaction.transactionPk,
    };
    shownApart = {for (Transaction t in apart) t.transactionPk};
    List<Widget> out = [
      for (Transaction t in apart)
        isWholeComposite(t)
            ? _ReceiptRow(
                key: const ValueKey("link-chosen"),
                name: composites.byPk[t.compositeFk]?.name ?? t.name,
                date: t.dateCreated,
                walletPk: t.walletFk,
                total: composites.totalOf(t.compositeFk!),
                checked: true,
              )
            : candidate(LinkCandidate(transaction: t), item: t.compositeFk != null),
    ];
    Widget rowOf(_ListedCandidate row) =>
        row.receiptPk == null ? candidate(row.candidate) : receipt(row.receiptPk!);
    // Each transaction, and each receipt in the place of what fits best in it: the whole or an item.
    List<_ListedCandidate> rows = [
      for (LinkCandidate c in list)
        if (c.transaction.compositeFk == null) (receiptPk: null, candidate: c),
      for (MapEntry<String, List<LinkCandidate>> receipt in receipts.entries)
        (
          receiptPk: receipt.key,
          candidate: [?wholes[receipt.key], ...receipt.value].reduce((a, b) => b.rank < a.rank ? b : a),
        ),
    ];
    mergeSort(rows, compare: (_ListedCandidate a, _ListedCandidate b) {
      int byRank = a.candidate.rank.compareTo(b.candidate.rank);
      return byRank != 0
          ? byRank
          : b.candidate.transaction.dateCreated.compareTo(a.candidate.transaction.dateCreated);
    });
    if (sort.field != PickerSortField.bestMatch || widget.within != null) {
      AllWallets wallets = Provider.of<AllWallets>(context);
      List<_ListedCandidate> sorted = widget.within != null
          ? rows
          : sort.sorted(
              rows,
              date: (row) => row.candidate.transaction.dateCreated,
              // The candidates can be in accounts of different currencies.
              amount: (row) =>
                  (row.receiptPk == null
                      ? row.candidate.transaction.amount
                      : composites.totalOf(row.receiptPk!)) *
                  amountRatioToPrimaryCurrencyGivenPk(wallets, row.candidate.transaction.walletFk),
            );
      return [...out, for (_ListedCandidate row in sorted) rowOf(row)];
    }
    bool anyBest = rows.any((row) => row.candidate.bestMatch);
    for (bool best in [true, false]) {
      List<Widget> group = [
        for (_ListedCandidate row in rows)
          if (row.candidate.bestMatch == best) rowOf(row),
      ];
      if (group.isEmpty) continue;
      if (anyBest) out.add(PickerSectionTitle((best ? "best-match" : "earlier-transactions").tr()));
      out.addAll(group);
    }
    return out;
  }
}

class _CandidateRow extends StatelessWidget {
  const _CandidateRow({
    required this.candidate,
    required this.category,
    required this.check,
    required this.onTap,
  });
  final LinkCandidate candidate;
  final TransactionCategory? category;
  final PickerCheck check;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    Transaction t = candidate.transaction;
    TransactionWallet? account = wallets.indexedByPk[t.walletFk];
    return PickerRow(
      key: ValueKey("link-candidate-" + t.transactionPk),
      categoryPk: t.categoryFk,
      category: category,
      title: t.name.trim() != "" ? t.name : category?.name ?? "",
      meta: [
        if (wallets.list.length > 1 && account != null) account.name,
        _dayText(t.dateCreated),
        if (category != null && t.name.trim() != "") category!.name,
      ].join(" · "),
      highlight: _highlightOf(wallets, candidate, account),
      net: _netText(context, wallets, candidate, account),
      amount: _signedText(wallets, t.amount, account),
      amountColor: getColor(context, t.income ? "incomeAmount" : "expenseAmount"),
      control: check,
      onTap: onTap,
    );
  }
}

String _sumText(AllWallets wallets, MoneyBack sum, TransactionWallet? account) => convertToMoney(
      wallets,
      sum.amount.abs(),
      currencyKey: sum.currency ?? account?.currency,
      decimals: sum.currency == null ? account?.decimals : 2,
    );

// What explains the place of a candidate: whether it comes to the amount of the row, and what came back for it.
String _highlightOf(AllWallets wallets, LinkCandidate candidate, TransactionWallet? account) => [
      if (candidate.sameAmount) "same-amount".tr(),
      if (candidate.amountBack > 0) "amount-back".tr(args: [_sumText(wallets, candidate.back!, account)]),
    ].join(" · ");

// What a candidate comes to with everything that is linked to it, with the sign and the colour of its amount. 0 has
// neither. Null when nothing is linked.
(String, Color)? _netText(
    BuildContext context, AllWallets wallets, LinkCandidate candidate, TransactionWallet? account) {
  MoneyBack? net = candidate.net;
  if (net == null) return null;
  bool zero = net.amount.abs() < 0.005;
  double amount = candidate.transaction.amount;
  return (
    "links-net".tr(args: [(zero ? "" : signOf(amount)) + _sumText(wallets, net, account)]),
    zero
        ? externalSecondaryText(context)
        : getColor(context, amount < 0 ? "expenseAmount" : "incomeAmount"),
  );
}

String _dayText(DateTime day) => getWordedDateShort(
      day,
      includeYear: day.year != DateTime.now().year,
      showTodayTomorrow: false,
    );

String _signedText(AllWallets wallets, double amount, TransactionWallet? account) =>
    signOf(amount) +
    convertToMoney(wallets, amount.abs(), currencyKey: account?.currency, decimals: account?.decimals);

// A receipt in the picker. A tap chooses the whole receipt and shows its items. The next taps hide them and show them
// again, as every tap does when the receipt can't be chosen. While items of it are chosen, a tap on the button leaves
// them chosen and only hides or shows them.
class _ReceiptRow extends StatelessWidget {
  const _ReceiptRow({
    required this.name,
    required this.date,
    required this.walletPk,
    required this.total,
    required this.checked,
    this.partly = false,
    this.choosable = true,
    this.onSelect,
    this.expanded = false,
    this.onFold,
    this.foldKey,
    this.candidate,
    super.key,
  });
  final String name;
  final DateTime date;
  final String walletPk;
  final double total;
  final bool checked;
  // Whether items of the receipt are chosen.
  final bool partly;
  final bool choosable;
  // Chooses the receipt and shows its items. Null while it is chosen, and when it can't be.
  final VoidCallback? onSelect;
  final bool expanded;
  // Shows or hides the items. Null for a receipt whose items the list doesn't hold.
  final VoidCallback? onFold;
  final Key? foldKey;
  // The receipt as a candidate, when it can be chosen.
  final LinkCandidate? candidate;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[walletPk];
    return PickerRow(
      title: name,
      meta: _dayText(date),
      highlight: candidate == null ? "" : _highlightOf(wallets, candidate!, account),
      net: candidate == null ? null : _netText(context, wallets, candidate!, account),
      amount: _signedText(wallets, total, account),
      amountColor: getColor(context, total < 0 ? "expenseAmount" : "incomeAmount"),
      control: onFold == null
          ? PickerCheck(checked)
          : PickerFoldCheck(
              key: foldKey,
              checked: checked,
              partly: partly,
              choosable: choosable,
              expanded: expanded,
              onTap: partly ? onFold : null,
            ),
      onTap: onSelect ?? onFold,
    );
  }
}

// The picker's pinned buttons: Remove Link for a transaction that has a link, and Link.
class _LinkPickerButtons extends StatelessWidget {
  const _LinkPickerButtons({
    required this.controller,
    required this.current,
    required this.currentType,
    required this.canRemove,
  });
  final LinkPickerController controller;
  final bool canRemove;
  final Transaction? current;
  final TransactionLinkType? currentType;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    List<Transaction> items = controller.items;
    Transaction? target = controller.target;
    bool unchanged = target?.transactionPk == current?.transactionPk && controller.type == currentType;
    return Row(
      children: [
        if (current != null && canRemove) ...[
          Expanded(
            child: Button(
              key: const ValueKey("link-remove"),
              label: "remove-link".tr(),
              expandedLayout: true,
              color: colors.tertiaryContainer,
              textColor: colors.onTertiaryContainer,
              onTap: () => popRoute(context, const LinkPick.remove()),
            ),
          ),
          SizedBox(width: 10),
        ],
        Expanded(
          child: Button(
            key: const ValueKey("link-confirm"),
            label: items.length < 2
                ? "link".tr()
                : "refund-n-items".tr(args: [items.length.toString()]),
            expandedLayout: true,
            disabled: items.length < 2 && (target == null || unchanged),
            onTap: () => popRoute(
              context,
              target == null
                  ? LinkPick.items(items, type: controller.type)
                  : LinkPick(target: target, type: controller.type),
            ),
          ),
        ),
      ],
    );
  }
}
