import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalLinkIcon;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/widgets/countNumber.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/navigationSidebar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The bar that slides over the top of the review queue while unmatched rows are selected (EA-25). It
// has the layout of SelectedTransactionsAppBar, the bar over a list of transactions: an arrow that
// clears the selection, the count, the total, the first action as an icon, and the others under ⋮.
class ReviewSelectionBar extends StatelessWidget {
  const ReviewSelectionBar({
    required this.count,
    required this.total,
    required this.formatTotal,
    required this.busy,
    required this.onClear,
    required this.onAdd,
    required this.onLink,
    required this.onIgnore,
    super.key,
  });

  final int count;
  final double total;
  final String Function(double total) formatTotal;
  // Whether an action on the selection is running, which holds back the others.
  final bool busy;
  final VoidCallback onClear;
  final VoidCallback onAdd;
  final VoidCallback onLink;
  final VoidCallback onIgnore;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    double paddingTop = MediaQuery.paddingOf(context).top;
    bool visible = count > 0;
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
                    Flexible(child: _text(count.toString() + " " + "selected".tr())),
                    SizedBox(width: 10),
                    Flexible(
                      child: CountNumber(
                        count: total,
                        duration: const Duration(milliseconds: 250),
                        textBuilder: (number) => _text(formatTotal(number)),
                      ),
                    ),
                  ],
                ),
              ),
              CustomPopupMenuButton(
                showButtons: enableDoubleColumn(context),
                keepOutFirst: true,
                forceKeepOutFirst: true,
                items: [
                  DropdownItemMenu(
                    id: "add",
                    label: "review-action-add".tr(),
                    icon: externalIcon(Icons.add_outlined, Icons.add_rounded),
                    action: onAdd,
                  ),
                  DropdownItemMenu(
                    id: "link",
                    label: "review-link-to-existing".tr(),
                    icon: externalLinkIcon(),
                    action: onLink,
                  ),
                  DropdownItemMenu(
                    id: "ignore",
                    label: "review-ignore".tr(),
                    icon: externalIcon(
                      Icons.visibility_off_outlined,
                      Icons.visibility_off_rounded,
                    ),
                    action: onIgnore,
                  ),
                ],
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
