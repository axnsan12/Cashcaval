import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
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
// `severalItems` offers "Refund Several Items".
Future<LinkPick?> openLinkPicker(
  BuildContext context, {
  required Transaction row,
  Transaction? current,
  TransactionLinkType? currentType,
  bool severalItems = true,
}) async {
  LinkPickerController controller = LinkPickerController(
    selected: current,
    type: currentType ??
        (row.income ? TransactionLinkType.refund : TransactionLinkType.fee),
    canChooseSeveral: severalItems,
  );
  dynamic result = await openBottomSheet(
    context,
    LinkPickerSheet(row: row, current: current, controller: controller),
    fullSnap: true,
    footer: (context) =>
        _LinkPickerFooter(controller: controller, hasLink: current != null),
  );
  controller.dispose();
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
  LinkPickerController controller = LinkPickerController(
    type: TransactionLinkType.refund,
  )..severalCompositePk = compositePk;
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
                selected: controller.isChosen(c.transaction),
                several: true,
                onTap: () => controller.toggleItem(c.transaction),
              ),
            SizedBox(height: 80 + MediaQuery.paddingOf(context).bottom),
          ],
        ),
      ),
    ),
    fullSnap: true,
    footer: (context) => _RefundItemsFooter(controller: controller),
  );
  controller.dispose();
  return result is List<Transaction> ? result : null;
}

// The pinned button of "Refund Items": Add Refund for one item, Refund N Items for more.
class _RefundItemsFooter extends StatelessWidget {
  const _RefundItemsFooter({required this.controller});
  final LinkPickerController controller;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            18,
            10,
            18,
            10 + MediaQuery.paddingOf(context).bottom,
          ),
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              int count = controller.severalItems.length;
              return Button(
                key: const ValueKey("refund-items-confirm"),
                label: count < 2
                    ? "add-refund".tr()
                    : "refund-n-items".tr(args: [count.toString()]),
                expandedLayout: true,
                disabled: count == 0,
                onTap: () => popRoute(context, controller.severalItems),
              );
            },
          ),
        ),
      ],
    );
  }
}

// What the picker's list and its pinned buttons share: the chosen transaction and kind, and the
// list's Show Older.
class LinkPickerController extends ChangeNotifier {
  LinkPickerController({this.selected, required this.type, this.canChooseSeveral = true});
  final bool canChooseSeveral;
  Transaction? selected;
  TransactionLinkType type;
  VoidCallback? showOlder;
  // The receipt whose items "Refund Several Items" is choosing, and the items chosen so far.
  String? severalCompositePk;
  List<Transaction> severalItems = [];

  void select(Transaction transaction) {
    selected = transaction;
    severalCompositePk = null;
    severalItems = [];
    notifyListeners();
  }

  // Starts choosing several items of the receipt `compositePk`, or stops when it is chosen already.
  void toggleSeveral(String compositePk) {
    bool start = severalCompositePk != compositePk;
    severalCompositePk = start ? compositePk : null;
    severalItems = [];
    if (start) selected = null;
    notifyListeners();
  }

  void toggleItem(Transaction item) {
    if (severalItems.any((t) => t.transactionPk == item.transactionPk)) {
      severalItems = [
        for (Transaction t in severalItems)
          if (t.transactionPk != item.transactionPk) t,
      ];
    } else {
      severalItems = [...severalItems, item];
    }
    notifyListeners();
  }

  bool isChosen(Transaction item) => severalCompositePk == null
      ? selected?.transactionPk == item.transactionPk
      : severalItems.any((t) => t.transactionPk == item.transactionPk);

  // Changes the kind of link. Fees have other candidates than money that comes back, so the choice goes when it
  // changes between the two.
  void setType(TransactionLinkType value) {
    bool fee = TransactionLinkType.fee == type;
    if ((value == TransactionLinkType.fee) != fee) {
      selected = null;
      severalCompositePk = null;
      severalItems = [];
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
  int days = linkCandidateDays;
  Set<String> expanded = {};
  // The composites of the listed items that can be chosen as a whole, by key.
  Map<String, LinkCandidate> wholes = {};
  late bool listsFees = widget.controller.type == TransactionLinkType.fee;
  late Future<List<LinkCandidate>> candidates = load();
  Map<String, TransactionCategory> categories = {};

  String? get selectedPk => widget.controller.selected?.transactionPk;

  @override
  void initState() {
    super.initState();
    widget.controller.showOlder = () {
      days += 365;
      reload();
    };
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
    widget.controller.showOlder = null;
    super.dispose();
  }

  void onControllerChanged() {
    if (!mounted) return;
    bool fees = widget.controller.type == TransactionLinkType.fee;
    if (fees != listsFees) {
      listsFees = fees;
      reload();
    } else {
      setState(() {});
    }
  }

  void select(Transaction transaction) => widget.controller.select(transaction);

  Future<List<LinkCandidate>> load() async {
    TransactionLinkType type = widget.controller.type;
    List<LinkCandidate> found = await linkCandidates(database, widget.row,
        search: search, days: days, type: type);
    wholes = await wholeCandidates(database, widget.row, found, type);
    return found;
  }

  void reload() => setState(() {
    candidates = load();
  });

  @override
  Widget build(BuildContext context) {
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
              SelectChips<TransactionLinkType>(
                items: [
                  for (TransactionLinkType type in TransactionLinkType.values)
                    if (type != TransactionLinkType.fee || !widget.row.income) type,
                ],
                allowMultipleSelected: false,
                wrapped: true,
                getLabel: linkTypeName,
                getSelected: (t) => t == widget.controller.type,
                onSelected: widget.controller.setType,
              ),
              SizedBox(height: 8),
              TextInput(
                key: const ValueKey("link-search"),
                labelText: "link-search".tr(),
                icon: appStateSettings["outlinedIcons"] == true
                    ? Icons.search_outlined
                    : Icons.search_rounded,
                padding: EdgeInsetsDirectional.zero,
                onChanged: (value) {
                  search = value;
                  reload();
                },
              ),
              SizedBox(height: 10),
              if (snapshot.hasData && list.isEmpty)
                Padding(
                  padding: const EdgeInsetsDirectional.symmetric(vertical: 16),
                  child: TextFont(
                    text: "no-link-candidates".tr(args: [days.toString()]),
                    fontSize: 14,
                    maxLines: 4,
                    textAlign: TextAlign.center,
                    textColor: getColor(context, "textLight"),
                  ),
                ),
              ..._sections(context, list),
              // Room for the pinned buttons, which the sheet draws over the end of its content.
              SizedBox(height: 80 + MediaQuery.paddingOf(context).bottom),
            ],
          );
        },
      ),
    );
  }

  // The best matches, then the other candidates. In each, the items of a composite follow its header,
  // shown when the header is expanded.
  List<Widget> _sections(BuildContext context, List<LinkCandidate> list) {
    AllComposites composites = allCompositesOf(context);
    // How many items of each receipt the list holds, in either section. Money that comes back can
    // name several of them.
    Map<String, int> receiptItems = {};
    for (LinkCandidate c in list) {
      String? compositePk = c.transaction.compositeFk;
      if (compositePk != null) {
        receiptItems[compositePk] = (receiptItems[compositePk] ?? 0) + 1;
      }
    }
    bool canChooseSeveral =
        widget.row.income && !listsFees && widget.controller.canChooseSeveral;
    List<Widget> out = [];
    void section(String? title, Iterable<LinkCandidate> rows) {
      List<LinkCandidate> items = rows.toList();
      if (items.isEmpty) return;
      if (title != null) {
        out.add(
          Padding(
            padding: const EdgeInsetsDirectional.only(
              top: 6,
              bottom: 4,
              start: 4,
            ),
            child: TextFont(
              text: title,
              fontSize: 13,
              fontWeight: FontWeight.bold,
              textColor: getColor(context, "textLight"),
            ),
          ),
        );
      }
      Set<String> headersShown = {};
      Map<String, int> itemsLeft = {};
      for (LinkCandidate c in items) {
        String? compositePk = c.transaction.compositeFk;
        if (compositePk != null) {
          itemsLeft[compositePk] = (itemsLeft[compositePk] ?? 0) + 1;
        }
      }
      for (LinkCandidate c in items) {
        String? compositePk = c.transaction.compositeFk;
        if (compositePk == null) {
          out.add(
            _CandidateRow(
              candidate: c,
              category: categories[c.transaction.categoryFk],
              selected: c.transaction.transactionPk == selectedPk,
              onTap: () => select(c.transaction),
            ),
          );
          continue;
        }
        bool several = widget.controller.severalCompositePk == compositePk;
        String key = (title ?? "") + compositePk;
        if (headersShown.add(compositePk)) {
          out.add(
            _CompositeHeaderRow(
              key: ValueKey("link-composite-" + key),
              name: composites.byPk[compositePk]?.name ?? "",
              date: c.transaction.dateCreated,
              walletPk: c.transaction.walletFk,
              total: composites.totalOf(compositePk),
              expanded: expanded.contains(key),
              amountBack: wholes[compositePk]?.amountBack ?? 0,
              selected: wholes[compositePk] != null &&
                  selectedPk == wholes[compositePk]!.transaction.transactionPk,
              onSelect: wholes[compositePk] == null
                  ? null
                  : () => select(wholes[compositePk]!.transaction),
              onExpand: () => setState(() {
                if (!expanded.remove(key)) expanded.add(key);
              }),
              expandKey: ValueKey("link-expand-" + key),
            ),
          );
        }
        if (expanded.contains(key)) {
          out.add(
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 20),
              child: _CandidateRow(
                candidate: c,
                category: categories[c.transaction.categoryFk],
                selected: widget.controller.isChosen(c.transaction),
                several: several,
                onTap: () => several
                    ? widget.controller.toggleItem(c.transaction)
                    : select(c.transaction),
              ),
            ),
          );
        }
        // After a receipt's last item: the button that chooses several of them.
        int left = itemsLeft[compositePk] = itemsLeft[compositePk]! - 1;
        if (left == 0 &&
            expanded.contains(key) &&
            canChooseSeveral &&
            (receiptItems[compositePk]! > 1 || several)) {
          out.add(
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 20, bottom: 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: ValueKey("link-several-" + compositePk),
                  icon: Icon(
                    several ? Icons.close_rounded : Icons.checklist_rounded,
                    size: 18,
                  ),
                  label: TextFont(
                    text: several ? "cancel".tr() : "refund-several-items".tr(),
                    fontSize: 14,
                    textColor: Theme.of(context).colorScheme.primary,
                  ),
                  onPressed: () => widget.controller.toggleSeveral(compositePk),
                ),
              ),
            ),
          );
        }
      }
    }

    bool anyBest = list.any((c) => c.bestMatch);
    section(anyBest ? "best-match".tr() : null, list.where((c) => c.bestMatch));
    section(
      anyBest ? "earlier-transactions".tr() : null,
      list.where((c) => !c.bestMatch),
    );
    return out;
  }
}

// The size of a row's icon and of the room around it, the same for a transaction and a receipt.
const double _rowIconSize = 22;
const double _rowIconPadding = 14;

class _CandidateRow extends StatelessWidget {
  const _CandidateRow({
    required this.candidate,
    required this.category,
    required this.selected,
    required this.onTap,
    this.several = false,
  });
  final LinkCandidate candidate;
  final TransactionCategory? category;
  final bool selected;
  final VoidCallback onTap;
  // Whether the row is one of several to choose, with a check box in place of a radio button.
  final bool several;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    Transaction t = candidate.transaction;
    TransactionWallet? account = wallets.indexedByPk[t.walletFk];
    String title = t.name.trim() != "" ? t.name : category?.name ?? "";
    List<String> meta = [
      if (wallets.list.length > 1 && account != null) account.name,
      getWordedDateShort(
        t.dateCreated,
        includeYear: t.dateCreated.year != DateTime.now().year,
        showTodayTomorrow: false,
      ),
      if (category != null && t.name.trim() != "") category!.name,
    ];
    return Tappable(
      key: ValueKey("link-candidate-" + t.transactionPk),
      color: selected
          ? Theme.of(context).colorScheme.secondaryContainer
          : Colors.transparent,
      borderRadius: 12,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 8,
          vertical: 6,
        ),
        child: Row(
          children: [
            CategoryIcon(
              categoryPk: t.categoryFk,
              category: category,
              size: _rowIconSize,
              sizePadding: _rowIconPadding,
              margin: EdgeInsetsDirectional.zero,
              borderRadius: 100,
              canEditByLongPress: false,
              onTap: onTap,
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: title, fontSize: 15, maxLines: 2),
                  TextFont(
                    text: meta.join(" · "),
                    fontSize: 12,
                    maxLines: 2,
                    textColor: getColor(context, "textLight"),
                  ),
                  if (candidate.sameAmount || candidate.amountBack > 0)
                    TextFont(
                      text: [
                        if (candidate.sameAmount) "same-amount".tr(),
                        if (candidate.amountBack > 0)
                          "amount-back".tr(
                            args: [
                              convertToMoney(
                                wallets,
                                candidate.amountBack,
                                currencyKey: candidate.back?.currency ?? account?.currency,
                                decimals: candidate.back?.currency == null ? account?.decimals : 2,
                              ),
                            ],
                          ),
                      ].join(" · "),
                      fontSize: 12,
                      maxLines: 2,
                      textColor: getColor(context, "incomeAmount"),
                    ),
                ],
              ),
            ),
            SizedBox(width: 8),
            TextFont(
              text:
                  (t.amount < 0 ? "−" : "+") +
                  convertToMoney(
                    wallets,
                    t.amount.abs(),
                    currencyKey: account?.currency,
                    decimals: account?.decimals,
                  ),
              fontSize: 15,
              fontWeight: FontWeight.bold,
              textColor: t.amount < 0
                  ? getColor(context, "expenseAmount")
                  : getColor(context, "incomeAmount"),
            ),
            SizedBox(width: 8),
            Icon(
              several
                  ? (selected
                        ? Icons.check_box_rounded
                        : Icons.check_box_outline_blank_rounded)
                  : selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              size: 22,
              color: selected
                  ? Theme.of(context).colorScheme.primary
                  : getColor(context, "textLight"),
            ),
          ],
        ),
      ),
    );
  }
}

// A composite's header in the picker. A tap chooses the whole composite, and the arrow shows or hides its items. A
// tap does that too when the composite can't be chosen.
class _CompositeHeaderRow extends StatelessWidget {
  const _CompositeHeaderRow({
    required this.name,
    required this.date,
    required this.walletPk,
    required this.total,
    required this.expanded,
    required this.selected,
    required this.onSelect,
    required this.onExpand,
    required this.expandKey,
    this.amountBack = 0,
    super.key,
  });
  final String name;
  final DateTime date;
  final String walletPk;
  final double total;
  final bool expanded;
  final bool selected;
  final VoidCallback? onSelect;
  final VoidCallback onExpand;
  final Key expandKey;
  final double amountBack;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[walletPk];
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Tappable(
      color: selected
          ? Theme.of(context).colorScheme.secondaryContainer
          : Colors.transparent,
      borderRadius: 12,
      onTap: onSelect ?? onExpand,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 8,
          vertical: 6,
        ),
        child: Row(
          children: [
            Container(
              width: _rowIconSize + _rowIconPadding,
              height: _rowIconSize + _rowIconPadding,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Theme.of(context).colorScheme.secondaryContainer,
              ),
              child: Icon(
                outlined
                    ? Icons.receipt_long_outlined
                    : Icons.receipt_long_rounded,
                size: _rowIconSize,
                color: Theme.of(context).colorScheme.onSecondaryContainer,
              ),
            ),
            SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: name, fontSize: 15, maxLines: 2),
                  TextFont(
                    text: getWordedDateShort(
                      date,
                      includeYear: date.year != DateTime.now().year,
                      showTodayTomorrow: false,
                    ),
                    fontSize: 12,
                    textColor: getColor(context, "textLight"),
                  ),
                  if (amountBack > 0)
                    TextFont(
                      text: "amount-back".tr(args: [
                        convertToMoney(wallets, amountBack,
                            currencyKey: account?.currency,
                            decimals: account?.decimals),
                      ]),
                      fontSize: 12,
                      textColor: getColor(context, "incomeAmount"),
                    ),
                ],
              ),
            ),
            SizedBox(width: 8),
            TextFont(
              text:
                  (total < 0 ? "−" : "+") +
                  convertToMoney(
                    wallets,
                    total.abs(),
                    currencyKey: account?.currency,
                    decimals: account?.decimals,
                  ),
              fontSize: 15,
              fontWeight: FontWeight.bold,
              textColor: total < 0
                  ? getColor(context, "expenseAmount")
                  : getColor(context, "incomeAmount"),
            ),
            Tappable(
              key: expandKey,
              color: Colors.transparent,
              borderRadius: 100,
              onTap: onExpand,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(
                  expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  size: 22,
                  color: getColor(context, "textLight"),
                ),
              ),
            ),
            if (onSelect != null)
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 22,
                color: selected
                    ? Theme.of(context).colorScheme.primary
                    : getColor(context, "textLight"),
              ),
          ],
        ),
      ),
    );
  }
}

// The picker's buttons, pinned under its list: Show Older, or Remove Link for a transaction that has
// a link, and Link.
class _LinkPickerFooter extends StatelessWidget {
  const _LinkPickerFooter({required this.controller, required this.hasLink});
  final LinkPickerController controller;
  final bool hasLink;

  @override
  Widget build(BuildContext context) {
    // The column keeps the buttons at their own height; the sheet gives its footer the full height.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            18,
            10,
            18,
            10 + MediaQuery.paddingOf(context).bottom,
          ),
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => Row(
              children: [
                Expanded(
                  child: hasLink
                      ? Button(
                          key: const ValueKey("link-remove"),
                          label: "remove-link".tr(),
                          expandedLayout: true,
                          color: Theme.of(context)
                              .colorScheme
                              .tertiaryContainer,
                          textColor: Theme.of(context)
                              .colorScheme
                              .onTertiaryContainer,
                          onTap: () =>
                              popRoute(context, const LinkPick.remove()),
                        )
                      : Button(
                          key: const ValueKey("link-show-older"),
                          label: "show-older".tr(),
                          expandedLayout: true,
                          color: Theme.of(context)
                              .colorScheme
                              .secondaryContainer,
                          textColor: Theme.of(context)
                              .colorScheme
                              .onSecondaryContainer,
                          onTap: () => controller.showOlder?.call(),
                        ),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Button(
                    key: const ValueKey("link-confirm"),
                    label:
                        controller.severalCompositePk == null ||
                            controller.severalItems.length < 2
                        ? "link".tr()
                        : "refund-n-items".tr(
                            args: [controller.severalItems.length.toString()],
                          ),
                    expandedLayout: true,
                    disabled: controller.severalCompositePk == null
                        ? controller.selected == null
                        : controller.severalItems.isEmpty,
                    onTap: () {
                      List<Transaction> items = controller.severalItems;
                      Transaction? selected =
                          controller.severalCompositePk == null
                          ? controller.selected
                          : items.length == 1
                          ? items.first
                          : null;
                      if (selected != null) {
                        popRoute(
                          context,
                          LinkPick(target: selected, type: controller.type),
                        );
                      } else if (items.length > 1) {
                        popRoute(
                          context,
                          LinkPick.items(items, type: controller.type),
                        );
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
