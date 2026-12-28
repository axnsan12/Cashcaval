import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart' show ExternalAmountRow, externalIcon;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart' show LowKeyButton;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the sheets that pick a transaction share, so that they look and work alike: "Link To" on a transaction
// (linkPickerSheet.dart), "Link to Existing" on a bank row (reviewActions.dart) and "Link Bank Rows"
// (bankRowPicker.dart). A search field stands on top. A tap on a row checks it, with a radio button or a check box at
// its end, and the button that is pinned below the list stores the choice.

class PickerSearchField extends StatelessWidget {
  const PickerSearchField({required this.label, required this.onChanged, super.key});
  final String label;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => TextInput(
        labelText: label,
        icon: externalIcon(Icons.search_outlined, Icons.search_rounded),
        padding: EdgeInsetsDirectional.zero,
        onChanged: onChanged,
      );
}

// Chips under the search field that start at its edge.
class PickerChips<T> extends StatelessWidget {
  const PickerChips({
    required this.items,
    required this.selected,
    required this.getLabel,
    required this.onSelected,
    super.key,
  });
  final List<T> items;
  final T selected;
  final String Function(T item) getLabel;
  final void Function(T item) onSelected;

  @override
  Widget build(BuildContext context) => Transform.translate(
        offset: const Offset(-selectChipMargin, 0).withDirectionality(context),
        child: SelectChips<T>(
          items: items,
          allowMultipleSelected: false,
          wrapped: true,
          padding: EdgeInsetsDirectional.zero,
          getLabel: getLabel,
          getSelected: (item) => item == selected,
          onSelected: onSelected,
        ),
      );
}

enum PickerSortField { bestMatch, date, amount }

// The order of a picker's list: a field, and a direction for the fields that have one.
class PickerSort {
  const PickerSort(this.field, {this.descending = true});
  final PickerSortField field;
  final bool descending;

  // The settings that keep the order of "Link Bank Rows", "Link to Existing" and "Link To".
  static const String bankRowsKey = "bankRowPickerSort";
  static const String entriesKey = "entryPickerSort";
  static const String linksKey = "linkPickerSort";
  static const PickerSort defaultSort = PickerSort(PickerSortField.bestMatch);

  // Reads the stored order, for example "amount:asc". Returns the default for anything else.
  static PickerSort decode(Object? value) {
    List<String> parts = value is String ? value.split(":") : const [];
    for (PickerSortField field in PickerSortField.values) {
      if (parts.length == 2 && field.name == parts[0]) return PickerSort(field, descending: parts[1] != "asc");
    }
    return defaultSort;
  }

  static PickerSort of(String settingsKey) => decode(appStateSettings[settingsKey]);

  String encode() => field.name + ":" + (descending ? "desc" : "asc");

  // A tap on the field in use turns the order around.
  PickerSort afterTap(PickerSortField tapped) =>
      PickerSort(tapped, descending: tapped != field || field == PickerSortField.bestMatch || !descending);

  String labelOf(PickerSortField chip) => switch (chip) {
        PickerSortField.bestMatch => "best-match".tr(),
        PickerSortField.date => "date".tr(),
        PickerSortField.amount => "sort-amount".tr(),
      } +
      (chip != field || chip == PickerSortField.bestMatch ? "" : descending ? " ↓" : " ↑");

  // Compares two rows. `byMatch` puts the better match first, and decides between rows that are equal otherwise.
  int compare<T>(
    T a,
    T b, {
    required DateTime Function(T row) date,
    required double Function(T row) amount,
    required int Function(T a, T b) byMatch,
  }) {
    int order = switch (field) {
      PickerSortField.bestMatch => 0,
      PickerSortField.date => date(a).compareTo(date(b)),
      PickerSortField.amount => amount(a).abs().compareTo(amount(b).abs()),
    };
    if (order == 0) return byMatch(a, b);
    return descending ? -order : order;
  }

  // Returns rows that come with the best matches first in this order. Equal ones keep their places.
  List<T> sorted<T>(
    List<T> rows, {
    required DateTime Function(T row) date,
    required double Function(T row) amount,
  }) =>
      [
        for ((int, T) row in rows.indexed.toList()
          ..sort((a, b) => compare(a, b,
              date: (r) => date(r.$2),
              amount: (r) => amount(r.$2),
              byMatch: (a, b) => a.$1.compareTo(b.$1))))
          row.$2,
      ];
}

// The chips that set the order of a list, a little below the search field. The order stays for the next time.
class PickerSortChips extends StatelessWidget {
  const PickerSortChips({required this.sort, required this.settingsKey, required this.onChanged, super.key});
  final PickerSort sort;
  final String settingsKey;
  final ValueChanged<PickerSort> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(top: 12),
        child: PickerChips<PickerSortField>(
          items: PickerSortField.values,
          selected: sort.field,
          getLabel: sort.labelOf,
          onSelected: (field) {
            PickerSort next = sort.afterTap(field);
            updateSettings(settingsKey, next.encode(), updateGlobalState: false);
            onChanged(next);
          },
        ),
      );
}

class PickerSectionTitle extends StatelessWidget {
  const PickerSectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(top: 6, bottom: 4, start: PickerRow.startPadding),
        child: TextFont(
          text: text,
          fontSize: 13,
          fontWeight: FontWeight.bold,
          textColor: getColor(context, "textLight"),
        ),
      );
}

// What a list without a transaction says.
class PickerEmpty extends StatelessWidget {
  const PickerEmpty(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 16),
        child: TextFont(
          text: text,
          fontSize: 14,
          maxLines: 4,
          textAlign: TextAlign.center,
          textColor: getColor(context, "textLight"),
        ),
      );
}

// A transaction or a receipt in a list to pick from: its category icon, or a receipt's, the name, a line with its day
// and account, and the amount.
class PickerRow extends StatelessWidget {
  // The size of the icon and of the room around it, the same for a category and a receipt.
  static const double iconSize = 22;
  static const double iconPadding = 14;
  // The room before the icon, like that of a selected row in a list of transactions (TransactionEntry). The control
  // leaves about as much at the end.
  static const double startPadding = 10;
  // The room for `control`.
  static const double controlWidth = 36;

  const PickerRow({
    required this.title,
    required this.meta,
    required this.amount,
    required this.amountColor,
    required this.onTap,
    this.categoryPk,
    this.category,
    this.highlight = "",
    this.amountNote,
    this.control,
    this.keepControlRoom = false,
    super.key,
  });

  final String title;
  final String meta;
  final String amount;
  final Color amountColor;
  final VoidCallback? onTap;
  // The category of a transaction. Null for a receipt.
  final String? categoryPk;
  final TransactionCategory? category;
  // A line that speaks for the row, such as "same amount".
  final String highlight;
  // A smaller line below the amount.
  final String? amountNote;
  // Whether the row is chosen. Without one, the row can't be chosen by itself.
  final PickerControl? control;
  // Leaves the room of `control` free when there is none, so that the amounts of a picker line up. A row outside a
  // picker reaches the edges.
  final bool keepControlRoom;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    // A tint shows the one row that is chosen. Check boxes say it by themselves.
    bool selected = control != null && control!.checked && !control!.several;
    bool inPicker = control != null || keepControlRoom;
    Color faint = selected
        ? colors.onSecondaryContainer.withValues(alpha: 0.7)
        : getColor(context, "textLight");
    return Tappable(
      color: selected ? colors.secondaryContainer : Colors.transparent,
      borderRadius: 12,
      onTap: onTap,
      child: Padding(
        padding: EdgeInsetsDirectional.only(start: inPicker ? startPadding : 4, end: 4, top: 6, bottom: 6),
        child: Row(
          children: [
            categoryPk != null
                ? CategoryIcon(
                    categoryPk: categoryPk!,
                    category: category,
                    size: iconSize,
                    sizePadding: iconPadding,
                    margin: EdgeInsetsDirectional.zero,
                    borderRadius: 100,
                    canEditByLongPress: false,
                    onTap: onTap,
                  )
                : Container(
                    width: iconSize + iconPadding,
                    height: iconSize + iconPadding,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: colors.secondaryContainer),
                    child: Icon(
                      externalIcon(Icons.receipt_long_outlined, Icons.receipt_long_rounded),
                      size: iconSize,
                      color: colors.onSecondaryContainer,
                    ),
                  ),
            SizedBox(width: 10),
            Expanded(
              child: ExternalAmountRow(
                trailingShare: 0.6,
                crossAxisAlignment: CrossAxisAlignment.center,
                leading: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: title, fontSize: 15, maxLines: 2),
                    TextFont(text: meta, fontSize: 12, maxLines: 2, textColor: faint),
                    if (highlight.isNotEmpty)
                      TextFont(
                        text: highlight,
                        fontSize: 12,
                        maxLines: 2,
                        textColor: getColor(context, "incomeAmount"),
                      ),
                  ],
                ),
                trailing: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // A long amount at a large text size shrinks instead of breaking off within the number.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerEnd,
                      child: TextFont(
                        text: amount,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        maxLines: 1,
                        textColor: amountColor,
                      ),
                    ),
                    if (amountNote != null)
                      TextFont(
                        text: amountNote!,
                        fontSize: 12,
                        textAlign: TextAlign.end,
                        maxLines: 2,
                        textColor: faint,
                      ),
                  ],
                ),
              ),
            ),
            if (inPicker) SizedBox(width: controlWidth, child: Center(child: control)),
          ],
        ),
      ),
    );
  }
}

// The rows of a picker, built as they come near the screen. A sheet scrolls one column, and without this it would build
// every row when it opens, and paint every row again on each frame that scrolls. The first ones fill the screen, and the
// others follow a few in each frame, so that no frame builds many.
class PickerRows extends StatefulWidget {
  const PickerRows({required this.children, this.end, super.key});
  final List<Widget> children;
  // Stands below the last row.
  final Widget? end;

  @override
  State<PickerRows> createState() => _PickerRowsState();
}

class _PickerRowsState extends State<PickerRows> {
  static const double _lowestRow = 48;
  static const int _step = 4;

  int first = 0;
  int built = 0;
  // The average height of the rows after the last frame.
  double rowHeight = 0;
  // Whether the end of the frame asks for more rows already.
  bool asked = false;
  ScrollPosition? position;

  bool get complete => built >= widget.children.length;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    first = (MediaQuery.sizeOf(context).height / _lowestRow).ceil();
    built = max(built, first);
    // The sheet's own scroll view is the outermost one. openBottomSheet puts another one into it, which is as high as
    // its content and never scrolls.
    ScrollPosition? around;
    for (ScrollableState? view = Scrollable.maybeOf(context, axis: Axis.vertical);
        view != null;
        view = Scrollable.maybeOf(view.context, axis: Axis.vertical)) {
      around = view.position;
    }
    if (around != position) {
      position?.removeListener(onScroll);
      position = around?..addListener(onScroll);
    }
    extendAfterFrame();
  }

  @override
  void didUpdateWidget(PickerRows oldWidget) {
    super.didUpdateWidget(oldWidget);
    dropFarRows();
    extendAfterFrame();
  }

  @override
  void dispose() {
    position?.removeListener(onScroll);
    super.dispose();
  }

  // Drops the rows far below the screen when the list changes, such as with another order, so that they aren't built
  // again. They come back when the list scrolls to them.
  void dropFarRows() {
    ScrollPosition? around = position;
    if (around == null || !around.hasContentDimensions || rowHeight <= 0) return;
    int count = min(built, widget.children.length);
    int far = ((around.extentAfter - around.viewportDimension) / rowHeight).floor();
    if (far > 0) built = max(first, count - far);
  }

  void onScroll() {
    if (!asked) extend();
  }

  // Asks again once the new rows have a place, until they reach far enough.
  void extendAfterFrame() {
    if (asked) return;
    asked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      asked = false;
      if (!mounted || widget.children.isEmpty) return;
      rowHeight = (context.size?.height ?? 0) / min(built, widget.children.length);
      extend();
    });
  }

  void extend() {
    ScrollPosition? around = position;
    if (!mounted || complete || around == null || !around.hasContentDimensions || !around.hasViewportDimension) return;
    if (around.extentAfter > around.viewportDimension) return;
    setState(() => built += _step);
    extendAfterFrame();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (Widget row in widget.children.take(built))
            // A key of its own, which follows that of the row.
            RepaintBoundary(key: row.key == null ? null : ValueKey((row.key,)), child: row),
          if (complete && widget.end != null) widget.end!,
        ],
      );
}

// A part of a picker's list that is built again only when its own `value` changes. A choice then builds the rows that it
// touches and not the whole list.
class PickerPart<T> extends StatefulWidget {
  const PickerPart({required this.listenable, required this.value, required this.builder, super.key});
  final Listenable listenable;
  final T Function() value;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<PickerPart<T>> createState() => _PickerPartState<T>();
}

class _PickerPartState<T> extends State<PickerPart<T>> {
  late T value = widget.value();

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(onChanged);
  }

  @override
  void didUpdateWidget(PickerPart<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(onChanged);
      widget.listenable.addListener(onChanged);
    }
    value = widget.value();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(onChanged);
    super.dispose();
  }

  void onChanged() {
    T now = widget.value();
    if (now != value) setState(() => value = now);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, value);
}

// The composites of a list whose items show, by key.
class PickerExpanded extends ChangeNotifier {
  final Set<String> _keys = {};

  bool contains(String key) => _keys.contains(key);

  void toggle(String key) {
    if (!_keys.remove(key)) _keys.add(key);
    notifyListeners();
  }

  void open(String key) {
    if (_keys.add(key)) notifyListeners();
  }
}

// Stands at the end of a row and shows whether it is chosen.
abstract class PickerControl extends StatelessWidget {
  const PickerControl({required this.checked, this.several = false, super.key});
  final bool checked;
  // Whether other rows can be chosen together with this one.
  final bool several;
}

// The radio button of a row, or the check box of one of `several`.
class PickerCheck extends PickerControl {
  const PickerCheck(bool checked, {super.several, super.key}) : super(checked: checked);

  @override
  Widget build(BuildContext context) => Icon(
        several
            ? (checked ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded)
            : checked
            ? Icons.radio_button_checked_rounded
            : Icons.radio_button_off_rounded,
        size: 24,
        color: checked ? Theme.of(context).colorScheme.primary : getColor(context, "textLight"),
      );
}

// The radio button of a receipt, with an arrow in it that points up while its items show. It is filled while the
// receipt is chosen. A receipt that can't be chosen as a whole has the arrow alone.
class PickerFoldCheck extends PickerControl {
  const PickerFoldCheck({
    required super.checked,
    required this.expanded,
    this.partly = false,
    this.choosable = true,
    this.onTap,
    super.key,
  });
  final bool expanded;
  // Whether items of the receipt are chosen.
  final bool partly;
  final bool choosable;
  // Takes a tap on the button. Without it, the row does.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    Color line = checked || partly ? colors.primary : getColor(context, "textLight");
    Widget button = SizedBox(
      width: 36,
      height: 36,
      child: Center(
        child: Container(
          // The size and the line of the radio buttons in the other rows.
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: checked ? colors.primary : null,
            border: choosable ? Border.all(color: line, width: 2) : null,
          ),
          child: OverflowBox(
            maxWidth: 24,
            maxHeight: 24,
            child: AnimatedRotation(
              turns: expanded ? 0.5 : 0,
              duration: const Duration(milliseconds: 200),
              child: Icon(
                Icons.expand_more_rounded,
                size: choosable ? 17 : 24,
                color: checked ? colors.onPrimary : line,
              ),
            ),
          ),
        ),
      ),
    );
    if (onTap == null) return button;
    return Tappable(color: Colors.transparent, borderRadius: 100, onTap: onTap, child: button);
  }
}

// An item under the receipt that it belongs to.
class PickerItem extends StatelessWidget {
  const PickerItem({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsetsDirectional.only(start: 20), child: child);
}

// The pinned end of a picker, clear of the system's navigation bar.
class PickerFooter extends StatelessWidget {
  const PickerFooter({required this.listenable, required this.builder, super.key});
  final Listenable listenable;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) => Column(
        // The column keeps the buttons at their own height; the sheet gives its footer the full height.
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(18, 10, 18, 10 + MediaQuery.paddingOf(context).bottom),
            child: ListenableBuilder(listenable: listenable, builder: (context, _) => builder(context)),
          ),
        ],
      );
}

// The end of a list, like View All Transactions under the ones of the app. Widens the days that the list covers.
class PickerShowOlder extends StatelessWidget {
  const PickerShowOlder({required this.onTap, super.key});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(top: 7),
        child: Center(
          child: LowKeyButton(
            key: const ValueKey("link-show-older"),
            text: "show-older".tr(),
            // Without Material You, the usual colour of the button is the one of a sheet.
            color: appStateSettings["materialYou"] == true ? null : getColor(context, "lightDarkAccentHeavy"),
            onTap: onTap,
          ),
        ),
      );
}
