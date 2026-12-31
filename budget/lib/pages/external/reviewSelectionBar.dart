import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalLinkIcon;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/mergeExternalsSheet.dart' show mergeIcon;
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The bar that slides over the top of a page while bank rows are selected: unmatched rows of the review
// queue (EA-25), or rows of an account's list (EA-53). It has the layout of SelectedTransactionsAppBar,
// the bar over a list of transactions: an arrow that clears the selection, the count, the total, the
// first action as an icon, and the others under ⋮.
class ReviewSelectionBar extends StatelessWidget {
  const ReviewSelectionBar({
    required this.rows,
    required this.busy,
    required this.onClear,
    required this.actions,
    super.key,
  });

  // The selected bank rows.
  final List<(ExternalTransaction, ExternalAccount)> rows;
  // Whether an action on the selection is running, which holds back the others.
  final bool busy;
  final VoidCallback onClear;
  final List<DropdownItemMenu> actions;

  static DropdownItemMenu deleteAction(VoidCallback onDelete) => DropdownItemMenu(
        id: "delete",
        label: "delete".tr(),
        icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
        action: onDelete,
      );

  // Stands in for the other actions while deleted rows are selected.
  static DropdownItemMenu restoreAction(VoidCallback onRestore) => DropdownItemMenu(
        id: "restore",
        label: "restore".tr(),
        icon: externalIcon(Icons.restore_page_outlined, Icons.restore_page_rounded),
        action: onRestore,
      );

  static DropdownItemMenu linkAction(VoidCallback onLink) => DropdownItemMenu(
        id: "link",
        label: "review-link-to-existing".tr(),
        icon: externalLinkIcon(),
        action: onLink,
      );

  static DropdownItemMenu mergeAction(VoidCallback onMerge) => DropdownItemMenu(
        id: "merge",
        label: "external-merge".tr(),
        icon: mergeIcon(),
        action: onMerge,
      );

  static DropdownItemMenu ignoreAction(VoidCallback onIgnore) => DropdownItemMenu(
        id: "ignore",
        label: "review-ignore".tr(),
        icon: externalIcon(Icons.visibility_off_outlined, Icons.visibility_off_rounded),
        action: onIgnore,
      );

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    double paddingTop = MediaQuery.paddingOf(context).top;
    bool visible = rows.isNotEmpty;
    ExternalRowsTotal? total = externalRowsTotal(context, rows);
    return AnimatedPositionedDirectional(
      key: const ValueKey("review-selection-bar"),
      start: 0,
      end: 0,
      top: visible ? 0 : -(paddingTop + 100),
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeInOutCubic,
      child: IgnorePointer(
        ignoring: !visible || busy,
        child: Container(
          padding: EdgeInsetsDirectional.only(top: paddingTop + 2),
          decoration: BoxDecoration(
            boxShadow: boxShadowCheck(boxShadowSharp(context)),
            color: colors.secondaryContainer,
          ),
          child: Row(
            children: [
              IconButton(
                key: const ValueKey("review-selection-clear"),
                tooltip: "cancel".tr(),
                padding: const EdgeInsetsDirectional.all(15),
                onPressed: onClear,
                icon: Icon(
                  getPlatform() == PlatformOS.isIOS
                      ? externalIcon(Icons.chevron_left_outlined, Icons.chevron_left_rounded)
                      : externalIcon(Icons.arrow_back_outlined, Icons.arrow_back_rounded),
                  color: colors.secondary,
                ),
              ),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(child: _text(rows.length.toString() + " " + "selected".tr())),
                    if (total != null) ...[
                      SizedBox(width: 10),
                      Flexible(
                        child: CountNumber(
                          count: total.value,
                          duration: const Duration(milliseconds: 250),
                          decimals: total.decimals,
                          textBuilder: (number) => _text(total.format(number)),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              CustomPopupMenuButton(
                showButtons: enableDoubleColumn(context),
                keepOutFirst: true,
                forceKeepOutFirst: true,
                items: actions,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _text(String text) => TextFont(
    text: text,
    fontSize: 17.5,
    maxLines: 1,
    overflow: TextOverflow.fade,
    softWrap: false,
  );
}
