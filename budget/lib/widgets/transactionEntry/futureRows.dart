import 'package:budget/functions.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:flutter/material.dart';

/// How a list starts with the rows after today, which stand under the header "Future Transactions" at its top.
enum FutureRowsStart {
  /// As the user left the list, also after a restart. The header comes with three future rows.
  asLeft,

  /// Collapsed each time the page opens, when the list has rows up to today too. The header then comes with the first
  /// future row. A list with future rows only starts open.
  collapsed,

  /// Open, because the user looks for a row by its title. The header comes as with [collapsed].
  open;

  /// Whether a list with this many rows after today and up to today has the header.
  bool showsHeader({required int future, required int past}) =>
      future >= 3 || (this != asLeft && future > 0 && past > 0);
}

/// Holds whether the future rows of the list [child] are collapsed, for the header and the rows in it.
///
/// A choice of the user holds while the page is open, for the list [storageKey] of the page. With
/// [FutureRowsStart.asLeft] it belongs to [listID] and is stored in the preferences.
class FutureRows extends StatefulWidget {
  const FutureRows({
    required this.start,
    required this.listID,
    required this.storageKey,
    required this.futurePks,
    required this.hasPastRows,
    required this.child,
    super.key,
  });

  final FutureRowsStart start;
  final String? listID;
  final Object storageKey;
  final Set<String> futurePks;
  final bool hasPastRows;
  final Widget child;

  /// Lets the list [storageKey] of this page start anew.
  static void forget(BuildContext context, Object storageKey) =>
      PageStorage.maybeOf(context)?.writeState(context, null, identifier: storageKey);

  /// Whether the future rows around [context] are collapsed. Rebuilds [context] when that changes.
  static bool collapsedOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_FutureRowsScope>()?.collapsed ?? false;

  /// Opens the future rows around [context], or collapses them.
  static void toggle(BuildContext context) =>
      context.findAncestorStateOfType<_FutureRowsState>()?._toggle();

  @override
  State<FutureRows> createState() => _FutureRowsState();
}

class _FutureRowsState extends State<FutureRows> {
  // What the user chose, or null while the list is as it started.
  bool? _choice;

  bool get _asLeft => widget.start == FutureRowsStart.asLeft;

  bool get _collapsed => _asLeft
      ? globalCollapsedFutureID.value[widget.listID ?? "0"] ?? false
      : _choice ?? (widget.start == FutureRowsStart.collapsed && widget.hasPastRows);

  @override
  void initState() {
    super.initState();
    Object? kept = PageStorage.maybeOf(context)?.readState(context, identifier: widget.storageKey);
    if (kept is bool) _choice = kept;
    _openForFlash();
    globalCollapsedFutureID.addListener(_onStoredChoice);
    recentlyAddedTransactionInfo.addListener(_onFlash);
  }

  @override
  void didUpdateWidget(FutureRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.start != widget.start) _choice = null;
    // A new row may come after its flash was asked for.
    if (!oldWidget.futurePks.contains(recentlyAddedTransactionInfo.value.transactionPk)) _openForFlash();
  }

  @override
  void dispose() {
    globalCollapsedFutureID.removeListener(_onStoredChoice);
    recentlyAddedTransactionInfo.removeListener(_onFlash);
    super.dispose();
  }

  void _onStoredChoice() {
    if (_asLeft) setState(() {});
  }

  void _onFlash() {
    if (_openForFlash()) setState(() {});
  }

  // Opens the rows for one of them that waits to flash. Returns whether they were collapsed.
  bool _openForFlash() {
    RecentlyAddedTransactionInfo flash = recentlyAddedTransactionInfo.value;
    if (_asLeft || !flash.shouldAnimate || !widget.futurePks.contains(flash.transactionPk) || !_collapsed) {
      return false;
    }
    _choose(false);
    return true;
  }

  void _choose(bool collapsed) {
    _choice = collapsed;
    PageStorage.maybeOf(context)?.writeState(context, collapsed, identifier: widget.storageKey);
  }

  void _toggle() {
    if (_asLeft) {
      toggleFutureTransactionsSection(widget.listID);
    } else {
      setState(() => _choose(!_collapsed));
    }
  }

  @override
  Widget build(BuildContext context) => _FutureRowsScope(collapsed: _collapsed, child: widget.child);
}

class _FutureRowsScope extends InheritedWidget {
  const _FutureRowsScope({required this.collapsed, required super.child});

  final bool collapsed;

  @override
  bool updateShouldNotify(_FutureRowsScope oldWidget) => collapsed != oldWidget.collapsed;
}

/// Hides [child], a row or a heading of the day [dateToCompare], while the future rows of its list are collapsed.
class CollapseFutureTransactions extends StatelessWidget {
  const CollapseFutureTransactions({
    super.key,
    required this.dateToCompare,
    required this.child,
    required this.alwaysExpanded,
  });
  final Widget child;
  final DateTime dateToCompare;
  final bool alwaysExpanded;

  @override
  Widget build(BuildContext context) => AnimatedExpanded(
        duration: const Duration(milliseconds: 425),
        sizeCurve: Curves.fastOutSlowIn,
        axis: Axis.vertical,
        expand: alwaysExpanded ||
            !FutureRows.collapsedOf(context) ||
            !dateToCompare.justDay().isAfter(DateTime.now().justDay()),
        child: child,
      );
}
