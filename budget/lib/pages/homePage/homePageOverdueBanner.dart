import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Text of the overdue banner for a number of overdue scheduled transactions.
String overdueBannerText(int count) => count == 1
    ? "overdue-banner-one".tr()
    : "overdue-banner-many".tr(args: [count.toString()]);

// A bar at the top of Home with a message and a chevron. The first bar adds the status bar's height
// above its text.
class HomePageBannerBar extends StatelessWidget {
  const HomePageBannerBar({
    super.key,
    required this.text,
    required this.onTap,
    this.includeTopInset = true,
    this.line = false,
  });

  final String text;
  final VoidCallback onTap;
  final bool includeTopInset;
  // Draws a thin line above the bar, for one that stands right under another.
  final bool line;

  @override
  Widget build(BuildContext context) {
    Color textColor = Theme.of(context).colorScheme.onSecondaryContainer;
    return Tappable(
      borderRadius: 0,
      color: Theme.of(context).colorScheme.secondaryContainer,
      onTap: onTap,
      child: Container(
        decoration: !line
            ? null
            : BoxDecoration(
                border: Border(top: BorderSide(color: textColor.withValues(alpha: 0.2))),
              ),
        padding: EdgeInsetsDirectional.only(
          start: 18,
          end: 14,
          top: (includeTopInset ? MediaQuery.paddingOf(context).top : 0) + 12,
          bottom: 12,
        ),
        child: Row(
          children: [
            Expanded(
              child: TextFont(
                text: text,
                fontSize: 15,
                maxLines: 3,
                textColor: textColor,
              ),
            ),
            Icon(
              appStateSettings["outlinedIcons"]
                  ? Icons.chevron_right_outlined
                  : Icons.chevron_right_rounded,
              color: textColor,
            ),
          ],
        ),
      ),
    );
  }
}
