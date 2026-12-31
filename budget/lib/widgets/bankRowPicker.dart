import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalSearchMatches;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewActions.dart' show reviewLinkRows, runReviewAction;
import 'package:budget/pages/external/reviewQueuePage.dart' show ExternalMatchState, ReviewUnmatchedRow;
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef, ResolvedEntry, resolveEntries;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/duePayments.dart';
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/external/entryNet.dart';
import 'package:budget/struct/external/openAmount.dart';
import 'package:budget/struct/external/reviewQueue.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionPicker.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';

// "Link Bank Transactions" (EA-30): picks the bank transactions of a Cashcaval entry, the other way round from the review
// queue. It opens with a tap on the bank box of a transaction. The linked ones are checked already. For an entry that
// isn't saved yet, the page keeps what the user picks until its save (PageBankLinks).

// The days around an entry whose bank rows the picker offers. A pending entry can have rows further away
// (listedBankRows). A search finds rows of any day.
const int pickBankRowDays = 31;

// A bank row that the picker offers.
class BankRowChoice {
  const BankRowChoice(this.row, {this.linkedHere = false, this.inConflict = false, this.linkedTo});
  final ReviewRow row;
  // Whether the entry has it already, or the user picked it for an entry that isn't saved yet.
  final bool linkedHere;
  final bool inConflict;
  // The other entry that a row in conflict is linked to. Picking the row takes it from there.
  final ResolvedEntry? linkedTo;

  String get pk => row.pk;
}

// Returns the bank rows of the account that can be linked to `entry`: its own ones, those that no entry has, and
// those in conflict, whatever they are linked to. An entry that isn't saved yet has no `ref`, and its own ones are those
// that the user picked for it before. With `income`, only the rows that go that way.
Future<List<BankRowChoice>> bankRowChoices(
  FinanceDatabase db,
  ExternalAccount account,
  CashcavalEntryRef? ref,
  ResolvedEntry entry, {
  Set<String> picked = const {},
  bool? income,
}) async {
  ReviewQueue? queue = (await ReviewStore.of(db).load(accountPk: account.externalAccountPk))
      .queues
      .firstOrNull
      ?.queue;
  if (queue == null) return const [];
  String? key = ref == null ? null : entryKey(ref);
  Map<String, ReviewRow> conflicts = {
    for (ConflictCard card in queue.conflicts)
      for (ReviewRow r in [card.row, ...card.groupRows]) r.pk: r,
  };
  Map<String, ReviewRow> open = {
    for (SuggestionCard card in queue.suggested)
      for (ReviewRow r in card.rows) r.pk: r,
    for (ReviewRow r in queue.unmatched) r.pk: r,
  };
  Map<CashcavalEntryRef, ResolvedEntry> others = await resolveEntries(db, {
    for (ReviewRow r in conflicts.values)
      if (r.link != null) r.link!.ref,
  });
  bool fits(ReviewRow r) =>
      (r.x.amount != null || _inCurrencyOf(entry, r)) &&
      (income == null || (r.x.amount ?? r.x.originalAmount ?? 0) > 0 == income);
  return [
    for (String pk in queue.state.externalsByEntry[key] ?? const <String>[])
      BankRowChoice(
        ReviewRow(x: queue.state.transactions[pk]!, link: queue.state.links[pk]),
        linkedHere: true,
        inConflict: conflicts.containsKey(pk),
      ),
    for (ReviewRow r in {...open, ...conflicts}.values)
      if ((key == null || r.link?.key != key) && fits(r))
        BankRowChoice(
          r,
          linkedHere: picked.contains(r.pk),
          inConflict: conflicts.containsKey(r.pk),
          linkedTo: others[r.link?.ref],
        ),
  ];
}

bool _inCurrencyOf(ResolvedEntry entry, ReviewRow r) =>
    entry.originalCurrency != null && r.x.originalCurrency?.toLowerCase() == entry.originalCurrency;

// Returns what the picker lists, in order: the entry's own rows first, then the others by `sort`. Without a search,
// those are the rows near the entry's date and the ones that are `picked`. For an entry that is still `due`, those are the
// rows from shortly before its due date on, however late, and the recent ones that can pay it before (canPayOn). A search
// finds rows of any day. `net` is what the entry comes to with its fees and what came back (entryNet.dart), which a row
// can match too.
List<BankRowChoice> listedBankRows(
  List<BankRowChoice> choices,
  ResolvedEntry entry, {
  String search = "",
  PickerSort sort = PickerSort.defaultSort,
  Set<String> picked = const {},
  Transaction? due,
  double? net,
}) {
  DateTime day = entry.date.justDay();
  int gap(BankRowChoice c) => c.row.x.eventDate.justDay().difference(day).inDays.abs();
  // What the entry's own rows leave open fits as well as its total, which fits a row that takes their place.
  double? open = openAmountOf(entry, [for (BankRowChoice c in choices) if (c.linkedHere) c.row.x]);
  bool sameAmount(BankRowChoice c) => _inCurrencyOf(entry, c.row)
      ? ((c.row.x.originalAmount ?? 0) - entry.originalAmount!).abs() < 0.005
      : c.row.x.amount != null &&
          [entry.total, ?open, ?net].any((amount) => (c.row.amount - amount).abs() < 0.005);
  int byMatch(BankRowChoice a, BankRowChoice b) {
    int bySame = (sameAmount(a) ? 0 : 1).compareTo(sameAmount(b) ? 0 : 1);
    if (bySame != 0) return bySame;
    // A row that no entry has fits better than one that is taken from another.
    int byFree = (a.linkedTo == null ? 0 : 1).compareTo(b.linkedTo == null ? 0 : 1);
    if (byFree != 0) return byFree;
    int byGap = gap(a).compareTo(gap(b));
    return byGap != 0 ? byGap : a.pk.compareTo(b.pk);
  }

  int bySort(BankRowChoice a, BankRowChoice b) => sort.compare(
        a,
        b,
        date: (c) => c.row.x.eventDate,
        amount: (c) => c.row.amount,
        byMatch: byMatch,
      );

  DateTime today = DateTime.now();
  bool near(BankRowChoice c) {
    if (due == null) return gap(c) <= pickBankRowDays;
    DateTime paid = c.row.x.eventDate;
    return dayGap(paid, due.dateCreated) <= pickBankRowDays ||
        dayGap(paid, today) <= pickBankRowDays && canPayOn(due, paid, days: pickBankRowDays);
  }

  bool searching = search.trim().isNotEmpty;
  return [
    for (BankRowChoice c in choices)
      if (searching
          ? externalSearchMatches(c.row.x, search)
          : c.linkedHere || picked.contains(c.pk) || near(c))
        c,
  ]..sort((a, b) {
      int byOwn = (a.linkedHere ? 0 : 1).compareTo(b.linkedHere ? 0 : 1);
      return byOwn != 0 ? byOwn : bySort(a, b);
    });
}

// What the user picked in the sheet, out of the choices that it showed.
typedef PickedBankRows = ({Set<String> picked, List<BankRowChoice> choices});

// Opens the picker for an entry and returns what the user picked, or null when they closed it. `ref` is null for an
// entry that isn't saved yet, and `picked` then holds what the user picked for it before. An entry that is still `due` is
// paid with the rows.
Future<PickedBankRows?> chooseBankRows(
  BuildContext context,
  CashcavalEntryRef? ref,
  ExternalAccount account,
  ResolvedEntry entry, {
  Transaction? due,
  Set<String> picked = const {},
}) async {
  // Money that goes the other way can't pay the entry.
  List<BankRowChoice> choices = await bankRowChoices(database, account, ref, entry, picked: picked, income: due?.income);
  if (!context.mounted) return null;
  // The choices come from this result.
  ReviewAccountQueue? queue = ReviewStore.of(database)
      .last(accountPk: account.externalAccountPk)
      ?.queues
      .firstOrNull;
  double? sum = due != null || ref == null
      ? null
      : (await linkedSums(database, account.walletFk,
          linked: {...?queue?.queue.state.externalsByEntry.keys}))[entryKey(ref)];
  double? net = sum == null ? null : entry.total + sum;
  if (!context.mounted) return null;
  // Never disposed, because the sheet still builds rows with it while it slides out.
  _BankRowPick pick = _BankRowPick(choices);
  dynamic saved = await openBottomSheet(
    context,
    _PickBankRowsSheet(
      account: account,
      entry: entry,
      pick: pick,
      due: due,
      net: net,
      statementExtension: queue?.statementExtension,
    ),
    fullSnap: true,
    footer: (context) =>
        _PickBankRowsFooter(account: account, entry: entry, net: net, pick: pick, pending: due != null && ref != null),
  );
  return saved == true ? (picked: {...pick.picked}, choices: choices) : null;
}

// Opens the picker for a saved entry and stores what the user picks: one row as a link, several as a group. Rows that the
// user unchecks are unlinked. Rows for an entry that is still `due` mark it paid, after `beforePaying`, which saves the
// page of the entry and returns the entry as it is saved, or null to stop. They fit the stored entry, so an entry that
// `beforePaying` moved to another account or turned around isn't paid.
Future<void> pickBankRowsFor(
  BuildContext context,
  CashcavalEntryRef ref,
  ExternalAccount account,
  ResolvedEntry entry, {
  Transaction? due,
  Future<CashcavalEntryRef?> Function()? beforePaying,
}) async {
  PickedBankRows? chosen = await chooseBankRows(context, ref, account, entry, due: due);
  if (chosen == null) return;
  CashcavalEntryRef? stored = due != null && beforePaying != null ? await beforePaying() : ref;
  if (stored == null) return;
  Set<String> linked = {
    for (BankRowChoice c in chosen.choices)
      if (c.linkedHere) c.pk,
  };
  await runReviewAction(() => reviewLinkRows(
        [...chosen.picked.difference(linked)],
        stored,
        name: entry.name,
        asPayment: due != null,
        unlink: [...linked.difference(chosen.picked)],
      ));
}

// What the picker's list and its pinned button share.
class _BankRowPick extends ChangeNotifier {
  _BankRowPick(this.choices);
  final List<BankRowChoice> choices;
  // The rows that the entry has already.
  late final Set<String> linked = {
    for (BankRowChoice c in choices)
      if (c.linkedHere) c.pk,
  };
  // In the order the user picked them.
  late final Set<String> picked = {...linked};

  bool get changed => !setEquals(picked, linked);

  double get sum => choices.fold(0, (sum, c) => picked.contains(c.pk) ? sum + c.row.amount : sum);

  void toggle(String pk) {
    if (!picked.remove(pk)) picked.add(pk);
    notifyListeners();
  }
}

class _PickBankRowsSheet extends StatefulWidget {
  const _PickBankRowsSheet({
    required this.account,
    required this.entry,
    required this.pick,
    required this.due,
    required this.net,
    required this.statementExtension,
  });

  final ExternalAccount account;
  final ResolvedEntry entry;
  final _BankRowPick pick;
  // The entry's transaction while it waits to be paid.
  final Transaction? due;
  // What the entry comes to with its fees and what came back, or null without any.
  final double? net;
  final String? statementExtension;

  @override
  State<_PickBankRowsSheet> createState() => _PickBankRowsSheetState();
}

class _PickBankRowsSheetState extends State<_PickBankRowsSheet> {
  String search = "";
  PickerSort sort = PickerSort.of(PickerSort.bankRowsKey);

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = widget.account;
    ResolvedEntry entry = widget.entry;
    String day = externalDateText(entry.date);
    // An entry that isn't saved yet can lack a title and an amount.
    bool noAmount = entry.total == 0;
    List<BankRowChoice> rows = listedBankRows(
      widget.pick.choices,
      entry,
      search: search,
      sort: sort,
      picked: widget.pick.picked,
      due: widget.due,
      net: widget.net,
    );
    return PopupFramework(
      title: "external-pick-title".tr(),
      subtitle: [
        [
          if (entry.title != "") entry.title,
          widget.due != null ? "review-due".tr(args: [day]) : day,
          if (!noAmount) externalAmountText(context, entry.total, account: account),
          if (widget.net != null)
            "links-net".tr(args: [externalAmountText(context, widget.net!, account: account)]),
        ].join(" · "),
        if (widget.due != null) "external-pick-marks-paid".tr(),
      ].join("\n"),
      hasPadding: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.pick.choices.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PickerSearchField(
                    key: const ValueKey("external-pick-search"),
                    label: "external-transactions-search".tr(),
                    onChanged: (value) => setState(() => search = value),
                  ),
                  PickerSortChips(
                    key: const ValueKey("external-pick-sort"),
                    sort: sort,
                    settingsKey: PickerSort.bankRowsKey,
                    onChanged: (value) => setState(() => sort = value),
                  ),
                ],
              ),
            ),
          ],
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
              child: AccountText(
                key: const ValueKey("external-pick-none"),
                text: search.trim().isNotEmpty
                    ? "external-transactions-no-match".tr()
                    : "external-pick-none".tr(args: [shadowAccountText(context, account)]),
                fontSize: 15,
                maxLines: 4,
                textColor: externalSecondaryText(context),
              ),
            ),
          LongColumn(
            children: [
              for (BankRowChoice c in rows)
                PickerPart<bool>(
                  key: ValueKey("external-pick-part-" + c.pk),
                  listenable: widget.pick,
                  value: () => widget.pick.picked.contains(c.pk),
                  builder: (context, picked) => ReviewUnmatchedRow(
                    key: ValueKey("external-pick-row-" + c.pk),
                    row: c.row,
                    account: account,
                    state: c.inConflict ? ExternalMatchState.conflict : null,
                    linkedTo: c.linkedTo?.title,
                    statementExtension: widget.statementExtension,
                    selected: picked,
                    checkbox: true,
                    onToggle: () => widget.pick.toggle(c.pk),
                    onTap: () => widget.pick.toggle(c.pk),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// The pinned end of the picker: the total of the picked rows against the entry's, and the button that stores them.
class _PickBankRowsFooter extends StatelessWidget {
  const _PickBankRowsFooter({
    required this.account,
    required this.entry,
    required this.net,
    required this.pick,
    required this.pending,
  });

  final ExternalAccount account;
  final ResolvedEntry entry;
  final double? net;
  final _BankRowPick pick;
  final bool pending;

  // What the picked rows are compared with: the entry, or what it comes to when that is closer.
  double get compared => net != null && (pick.sum - net!).abs() < (pick.sum - entry.total).abs() ? net! : entry.total;

  String get label {
    if (pending) return "external-pick-mark-paid".tr();
    if (pick.linked.isNotEmpty) return (pick.picked.isEmpty ? "review-unlink" : "save-changes").tr();
    return pick.picked.length < 2
        ? "external-pick-link-one".tr()
        : "external-pick-link-many".tr(args: [pick.picked.length.toString()]);
  }

  @override
  Widget build(BuildContext context) => PickerFooter(
        listenable: pick,
        builder: (context) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (pick.picked.isNotEmpty && entry.total != 0)
              Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 8),
                child: TextFont(
                  key: const ValueKey("external-pick-sum"),
                  text: "external-pick-sum".tr(args: [
                    externalAmountText(context, pick.sum, account: account),
                    externalAmountText(context, compared, account: account),
                  ]),
                  fontSize: 14,
                  maxLines: 3,
                  textColor: (pick.sum - compared).abs() < 0.005
                      ? getColor(context, "incomeAmount")
                      : getColor(context, "warningOrange"),
                ),
              ),
            Button(
              key: const ValueKey("external-pick-link"),
              label: label,
              expandedLayout: true,
              disabled: !pick.changed,
              onTap: () => popRoute(context, true),
            ),
          ],
        ),
      );
}
