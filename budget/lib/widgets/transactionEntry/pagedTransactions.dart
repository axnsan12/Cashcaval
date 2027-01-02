import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/datedRates.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/transactionDays.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/futureRows.dart';
import 'package:budget/widgets/transactionEntry/passingRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionRows.dart';
import 'package:budget/widgets/util/scrollToRow.dart' show ListOpening, dayExtent;
import 'package:budget/widgets/util/skippingList.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:budget/widgets/watchAllWallets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:provider/provider.dart';
import 'package:sliver_tools/sliver_tools.dart';
import 'package:sticky_and_expandable_list/sticky_and_expandable_list.dart';

/// The list of a [TransactionEntries] without a limit: every day that passes its filters, newest first. Only the
/// transactions around the screen are in memory (transactionDays.dart).
class PagedTransactions extends StatefulWidget {
  const PagedTransactions({required this.list, required this.netBefore, super.key});

  final TransactionEntries list;

  /// The net total after the newest day, where the headings show the net total of each day.
  final double? netBefore;

  @override
  State<PagedTransactions> createState() => _PagedTransactionsState();
}

class _PagedTransactionsState extends State<PagedTransactions> with TransactionRows<PagedTransactions> {
  @override
  TransactionEntries get list => widget.list;

  // The data on the screen, and the data of changed filters until it has its first rows.
  _ListData? _shown;
  _ListData? _next;
  ValueListenable<bool>? _tabShown;

  // How the future rows of the data on the screen start. It follows the widget together with the data.
  late FutureRowsStart _futureRowsStart = list.futureRowsStart;
  Object get _futureRowsKey => ("futureRows", list.listID, list.startDay);

  @override
  void initState() {
    super.initState();
    _tabShown = context.getInheritedWidgetOfExactType<NavigationTab>()?.shown;
    _tabShown?.addListener(_followTab);
  }

  @override
  void didUpdateWidget(PagedTransactions oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A rebuild from above can come from a changed setting that the rows read by themselves.
    forgetRows();
  }

  @override
  void dispose() {
    _tabShown?.removeListener(_followTab);
    _shown?.dispose();
    _next?.dispose();
    super.dispose();
  }

  // A tab that isn't on the screen reads nothing.
  void _followTab() {
    bool shown = _tabShown?.value ?? true;
    _shown?.pause(!shown);
    _next?.pause(!shown);
  }

  // The day that the list starts at, by its place.
  int? _startDay;

  void _onData(_ListData data) {
    if (!mounted) return;
    if (identical(data, _next) && data.opening?.isOver == false) _openAt(data.opening!, data.days!);
    setState(() {
      if (!identical(data, _next)) return;
      _shown?.dispose();
      _shown = _next;
      _next = null;
      if (_futureRowsStart != list.futureRowsStart) {
        _futureRowsStart = list.futureRowsStart;
        FutureRows.forget(context, _futureRowsKey);
      }
    });
  }

  // Lets the list start at the day of [opening], at about its offset.
  void _openAt(ListOpening opening, TransactionDays days) {
    if (days.count == 0) return opening.end(hasDay: false);
    int start = _startDay = days.placeOf(opening.day);
    RenderObject? sliver = context.findRenderObject();
    double offset = sliver is RenderSliver ? sliver.constraints.precedingScrollExtent : 0;
    for (TransactionDay day in days.days.take(start)) offset += dayExtent(day.count);
    // The layout of this frame takes the offset together with the rows.
    context.findAncestorStateOfType<ScrollableState>()?.position.correctPixels(offset);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => opening.end(hasDay: days.days[start].date == opening.day),
    );
  }

  // Reads the data of the widget's filters, unless it is there or on its way.
  void _follow(_Amounts amounts) {
    List<Object?> key = [
      list.startDay,
      list.endDay,
      list.search,
      list.categoryFks?.join(","),
      list.categoryFksExclude?.join(","),
      list.walletFks.join(","),
      list.budgetTransactionFilters?.join(","),
      list.memberTransactionFilters?.join(","),
      list.member,
      list.onlyShowTransactionsBelongingToBudgetPk,
      list.searchFilters?.getFilterString(),
    ];
    _shown?.convert(amounts);
    _next?.convert(amounts);
    _ListData? current = _next ?? _shown;
    if (current != null && listEquals(current.key, key)) return;
    _next?.dispose();
    _next = null;
    // The filters went back to those of the data on the screen.
    if (_shown != null && listEquals(_shown!.key, key)) return;
    _next = _ListData(
      key: key,
      filter: TransactionListFilter(
        start: list.startDay,
        end: list.endDay,
        search: list.search,
        categoryFks: list.categoryFks,
        categoryFksExclude: list.categoryFksExclude,
        walletFks: list.walletFks,
        budgetTransactionFilters: list.budgetTransactionFilters,
        memberTransactionFilters: list.memberTransactionFilters,
        member: list.member,
        onlyShowTransactionsBelongingToBudgetPk: list.onlyShowTransactionsBelongingToBudgetPk,
        // The page changes its filters in place.
        searchFilters: list.searchFilters?.copy(),
      ),
      amounts: amounts,
      opening: list.opening?.isOver == false ? list.opening : null,
      onData: _onData,
    );
    if (_tabShown?.value == false) _next!.pause(true);
  }

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    String? currency = list.account?.currency;
    _follow(_Amounts(
      currency: currency ?? primaryCurrency(wallets),
      currencyByWallet: {for (TransactionWallet wallet in wallets.list) wallet.walletPk: wallet.currency},
      rates: watchDatedRatesOf(context),
      todaysRates: appStateSettings["cachedCurrencyExchange"],
    ));
    _ListData? data = _shown;
    TransactionDays? days = data?.days;
    if (data == null || days == null) return SliverToBoxAdapter(child: loadingRows());

    globalTransactionsListedOnPageID[list.listID ?? ""] =
        days.pks.take(maxSelectableTransactionsListedOnPage).toList();
    startRows(data.pages.entries);
    if (days.count == 0) {
      return SliverToBoxAdapter(
        child: list.showNoResults || list.noResultsExtraWidget != null ? noRows() : const SizedBox.shrink(),
      );
    }

    int futureDays = days.futureDays(DateTime.now().justDay());
    int futureRows = futureDays == 0 ? 0 : days.days[futureDays - 1].first + days.days[futureDays - 1].count;
    bool hasHeader = list.enableFutureTransactionsCollapse &&
        _futureRowsStart.showsHeader(future: futureRows, past: days.count - futureRows);
    Set<String> futurePks = days.pks.take(futureRows).toSet();
    // The divider between the future days and the others is a section of its own.
    int? divider = hasHeader && futureDays < days.days.length ? futureDays : null;
    List<_Section> sections = List.filled(days.days.length + (divider == null ? 0 : 1), _Section._only);
    int? dayOf(int section) => divider == null || section < divider
        ? section
        : section == divider
            ? null
            : section - 1;
    List<double>? net = appStateSettings["netSpendingDayTotal"] == true ? _netOf(days) : null;

    return FutureRows(
      start: _futureRowsStart,
      listID: list.listID,
      storageKey: _futureRowsKey,
      futurePks: futurePks,
      hasPastRows: days.count > futureRows,
      child: Builder(
        builder: (context) {
          bool collapsed = hasHeader && FutureRows.collapsedOf(context);
          return MultiSliver(
            children: [
              SliverToBoxAdapter(
                child: hasHeader
                    ? FutureTransactionsDivider(
                        listID: list.listID,
                        futureTransactionPks: futurePks,
                        useHorizontalPaddingConstrained: list.useHorizontalPaddingConstrained,
                      )
                    : const SizedBox.shrink(),
              ),
              SkippingExpandableList(
                extentOf: (section) {
                  int? day = dayOf(section);
                  if (day == null) return 40;
                  return collapsed && day < futureDays ? 0 : dayExtent(days.days[day].count);
                },
                startAt: _startDay == null || divider == null || _startDay! < divider ? _startDay : _startDay! + 1,
                isReady: (section) {
                  // The end of the list isn't known yet.
                  if (!days.isWhole && section == sections.length - 1) return false;
                  int? day = dayOf(section);
                  if (day == null || collapsed && day < futureDays) return true;
                  if (data.pages.rowsOf(days.days[day].date) != null) return true;
                  data.pages.prepare(day, around: false);
                  return false;
                },
                passing: ({required from, required to}) => PassingDays(
                  context,
                  days: days,
                  pages: data.pages,
                  composites: composites,
                  from: _dayBeside(from, divider),
                  to: _dayBeside(to, divider).clamp(0, days.days.length - 1),
                ),
                builder: SliverExpandableChildDelegate<Widget, _Section>(
                  sectionList: sections,
                  sticky: list.renderType == TransactionEntriesRenderType.slivers,
                  headerBuilder: (context, section, _) {
                    int? day = dayOf(section);
                    return day == null
                        ? const SizedBox.shrink()
                        : Transform.translate(
                            offset: const Offset(0, -1),
                            child: _heading(days.days[day], net?[day], currency, hasHeader),
                          );
                  },
                  itemBuilder: (context, section, _, __) {
                    int? day = dayOf(section);
                    if (day == null) {
                      return PastTransactionsDivider(
                        useHorizontalPaddingConstrained: list.useHorizontalPaddingConstrained,
                      );
                    }
                    // The day collapses as a whole, so that the rows of a collapsed one aren't built.
                    return CollapseFutureTransactions(
                      alwaysExpanded: !hasHeader,
                      dateToCompare: days.days[day].date,
                      child: _DayRows(
                        key: ValueKey(days.days[day].date),
                        day: days.days[day],
                        index: day,
                        data: data,
                        rows: (entries) {
                          forgetFarRows(data.pages.entries);
                          return [
                            for (TransactionWithCategory entry in groupDay(entries)) createTransactionEntry(entry, false),
                          ];
                        },
                      ),
                    );
                  },
                ),
              ),
              SliverToBoxAdapter(
                child: list.showTotalCashFlow && days.isWhole
                    ? totalCashFlow(days.total, days.count, currency)
                    : const SizedBox.shrink(),
              ),
            ],
          );
        },
      ),
    );
  }

  static int _dayBeside(int section, int? divider) => divider == null || section < divider ? section : section - 1;

  // The net total at the end of each day.
  List<double> _netOf(TransactionDays days) {
    double net = widget.netBefore ?? 0;
    return [
      for (TransactionDay day in days.days)
        () {
          double after = net;
          net -= day.change;
          return after;
        }(),
    ];
  }

  Widget _heading(TransactionDay day, double? net, String? currency, bool collapses) {
    if (list.includeDateDivider == false) return const SizedBox.shrink();
    int until = -calendarDayDifference(day.date, DateTime.now());
    String money(double amount) => convertToMoney(
          currencyKey: currency,
          decimals: list.account?.decimals,
          Provider.of<AllWallets>(context, listen: false),
          amount,
        );
    return CollapseFutureTransactions(
      alwaysExpanded: !collapses,
      dateToCompare: day.date,
      child: DateDivider(
        useHorizontalPaddingConstrained: list.useHorizontalPaddingConstrained,
        color: list.dateDividerColor,
        date: day.date,
        afterDate: until <= 0 || !list.showNumberOfDaysUntilForFutureDates
            ? ""
            : " • $until " + (until == 1 ? "day".tr() : "days".tr()),
        info: net != null
            ? money(net)
            : day.count > 1
                ? money(day.total)
                : "",
      ),
    );
  }
}

/// A section of the list. Its heading and rows come from its place, so that thousands of days cost nothing.
class _Section implements ExpandableListSection<Widget> {
  const _Section();
  static const _Section _only = _Section();

  @override
  List<Widget> getItems() => const [SizedBox.shrink()];
  @override
  bool isSectionExpanded() => true;
  @override
  void setSectionExpanded(bool expanded) {}
}

/// What the totals convert their amounts with.
class _Amounts {
  _Amounts({required this.currency, required this.currencyByWallet, required this.rates, required this.todaysRates});

  final String? currency;
  final Map<String, String?> currencyByWallet;
  final DatedRates rates;
  final Object? todaysRates;

  double of(TransactionInList entry) => amountOfEntry(entry, currencyByWallet, currency, rates);

  bool sameAs(_Amounts other) =>
      currency == other.currency &&
      mapEquals(currencyByWallet, other.currencyByWallet) &&
      identical(rates, other.rates) &&
      identical(todaysRates, other.todaysRates);
}

/// What one set of filters lists.
class _ListData {
  _ListData({
    required this.key,
    required this.filter,
    required _Amounts amounts,
    required this.opening,
    required this.onData,
  })  : _amounts = amounts,
        pages = TransactionPages((days) => database.watchTransactionList(filter, days: days)) {
    // The days of a long list take a moment, and its first rows don't wait for them. A list that opens at another day
    // needs them to find it.
    if (opening == null) _first = database.watchTransactionList(filter, limit: _firstRows).listen((entries) {
      pages.showFirst(entries);
      TransactionDays first = firstTransactionDays(entries, isWhole: entries.length < _firstRows, amountOf: _amounts.of);
      // Whether the future rows start collapsed, and how many there are, shows once a day up to today is there.
      if (!first.isWhole && first.futureDays(DateTime.now().justDay()) == first.days.length) return;
      days = first;
      onData(this);
    });
    _watchDays();
  }

  /// A few screens of rows.
  static const int _firstRows = 100;

  final List<Object?> key;
  final TransactionListFilter filter;

  /// Where the list opens, until it is there.
  final ListOpening? opening;
  Future<void>? _opening;
  final void Function(_ListData data) onData;
  final TransactionPages pages;
  TransactionDays? days;
  _Amounts _amounts;
  StreamSubscription<List<TransactionWithCategory>>? _first;
  late StreamSubscription<TransactionDays> _days;

  void _watchDays() {
    _days = watchTransactionDays(database, filter, _amounts.currencyByWallet, _amounts.currency, _amounts.rates).listen(
      (all) {
        _first?.cancel();
        _first = null;
        days = all;
        pages.follow(all);
        if (opening?.isOver == false) {
          _opening ??= pages.load(all.placeOf(opening!.day)).then((_) => onData(this));
        } else {
          onData(this);
        }
      },
      // watchReads has logged the error.
      onError: (_) {},
    );
  }

  /// Converts the totals once more when they use other rates or another currency.
  void convert(_Amounts amounts) {
    if (amounts.sameAs(_amounts)) return;
    _amounts = amounts;
    bool paused = _days.isPaused;
    _days.cancel();
    _watchDays();
    if (paused) _days.pause();
  }

  void pause(bool paused) {
    for (StreamSubscription<Object?>? reads in [_first, _days]) {
      if (reads == null || reads.isPaused == paused) continue;
      paused ? reads.pause() : reads.resume();
    }
    pages.pause(paused);
  }

  void dispose() {
    _first?.cancel();
    _days.cancel();
    pages.dispose();
  }
}

/// The rows of one day, or an empty space of about their height until they are read.
class _DayRows extends StatefulWidget {
  const _DayRows({required this.day, required this.index, required this.data, required this.rows, super.key});

  final TransactionDay day;
  final int index;
  final _ListData data;
  final List<Widget> Function(List<TransactionWithCategory> entries) rows;

  @override
  State<_DayRows> createState() => _DayRowsState();
}

class _DayRowsState extends State<_DayRows> {
  VoidCallback? _release;

  void _use() {
    _release?.call();
    _release = widget.data.pages.use(widget.day.date, () => setState(() {}));
    // The rows at the end of a fast scroll are there before anybody can go on from them, so the pages around them wait.
    widget.data.pages.prepare(widget.index, around: !ScrollSkips.flyingAround(context));
  }

  @override
  void initState() {
    super.initState();
    _use();
  }

  // The pages begin once all days are known.
  @override
  void didUpdateWidget(_DayRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    _use();
  }

  @override
  void dispose() {
    _release?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    List<TransactionWithCategory>? entries = widget.data.pages.rowsOf(widget.day.date);
    return entries == null
        ? SizedBox(height: dayExtent(widget.day.count) - dayExtent(0))
        : GradualRows(children: widget.rows(entries));
  }
}
