import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/currencyFunctions.dart' show amountRatioToPrimaryCurrencyGivenPk;
import 'package:budget/struct/databaseGlobal.dart';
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
Future<LinkPick?> openLinkPicker(
  BuildContext context, {
  required Transaction row,
  Transaction? current,
  TransactionLinkType? currentType,
  bool severalItems = true,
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
    LinkPickerSheet(row: row, current: current, controller: controller),
    fullSnap: true,
    footer: (context) => PickerFooter(
      listenable: controller,
      builder: (context) => _LinkPickerButtons(
        controller: controller,
        current: current,
        currentType: currentType,
      ),
    ),
  );
  return result is LinkPick ? result : null;
}

// Opens "Refund Items" for the receipt `compositePk`: its items that can get a refund, to choose
// from. Returns the chosen items, or null when the sheet closes.
Future<List<Transaction>?> openRefundItemsSheet(
  BuildContext context,
  String compositePk,
) async {
  List<LinkCandidate> items = await refundableItemsOf(database, compositePk);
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
    super.key,
  });
  final Transaction row;
  final Transaction? current;
  final LinkPickerController controller;

  @override
  State<LinkPickerSheet> createState() => _LinkPickerSheetState();
}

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

  Future<List<LinkCandidate>> load() async {
    TransactionLinkType type = widget.controller.type;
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
              if (snapshot.hasData && list.isEmpty)
                PickerEmpty(search.trim().isEmpty
                    ? "no-link-candidates".tr(args: [days.toString()])
                    : "external-transactions-no-match".tr()),
              LongColumn(
                children: _sections(context, list),
                end: !snapshot.hasData || search.trim().isNotEmpty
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
          name: composites.byPk[pk]?.name ?? "",
          date: items.first.transaction.dateCreated,
          walletPk: items.first.transaction.walletFk,
          total: composites.totalOf(pk),
          expanded: open,
          amountBack: whole?.amountBack ?? 0,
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
    Widget rowOf(LinkCandidate c) => switch (c.transaction.compositeFk) {
          String pk => receipt(pk),
          null => candidate(c),
        };
    Set<String> shown = {};
    // Each transaction and, by its best item, each receipt.
    List<LinkCandidate> rows = [
      for (bool best in [true, false])
        for (LinkCandidate c in list)
          if (c.bestMatch == best && (c.transaction.compositeFk == null || shown.add(c.transaction.compositeFk!))) c,
    ];
    if (sort.field != PickerSortField.bestMatch) {
      AllWallets wallets = Provider.of<AllWallets>(context);
      List<LinkCandidate> sorted = sort.sorted(
        rows,
        date: (c) => c.transaction.dateCreated,
        // The candidates can be in accounts of different currencies.
        amount: (c) =>
            switch (c.transaction.compositeFk) {
              String pk => composites.totalOf(pk),
              null => c.transaction.amount,
            } *
            amountRatioToPrimaryCurrencyGivenPk(wallets, c.transaction.walletFk),
      );
      return [...out, for (LinkCandidate c in sorted) rowOf(c)];
    }
    bool anyBest = list.any((c) => c.bestMatch);
    for (bool best in [true, false]) {
      List<Widget> group = [
        for (LinkCandidate c in rows)
          if (c.bestMatch == best) rowOf(c),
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
      highlight: [
        if (candidate.sameAmount) "same-amount".tr(),
        if (candidate.amountBack > 0)
          "amount-back".tr(args: [
            convertToMoney(
              wallets,
              candidate.amountBack,
              currencyKey: candidate.back?.currency ?? account?.currency,
              decimals: candidate.back?.currency == null ? account?.decimals : 2,
            ),
          ]),
      ].join(" · "),
      amount: _signedText(wallets, t.amount, account),
      amountColor: getColor(context, t.income ? "incomeAmount" : "expenseAmount"),
      control: check,
      onTap: onTap,
    );
  }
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
    this.amountBack = 0,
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
  final double amountBack;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[walletPk];
    return PickerRow(
      title: name,
      meta: _dayText(date),
      highlight: amountBack <= 0
          ? ""
          : "amount-back".tr(args: [
              convertToMoney(wallets, amountBack,
                  currencyKey: account?.currency, decimals: account?.decimals),
            ]),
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
  const _LinkPickerButtons({required this.controller, required this.current, required this.currentType});
  final LinkPickerController controller;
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
        if (current != null) ...[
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
