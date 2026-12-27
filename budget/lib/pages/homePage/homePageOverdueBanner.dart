import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/scheduledEntries.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:budget/widgets/watchAllWallets.dart' show allCompositesOf;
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
  });

  final String text;
  final VoidCallback onTap;
  final bool includeTopInset;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      borderRadius: 0,
      color: Theme.of(context).colorScheme.secondaryContainer,
      onTap: onTap,
      child: Padding(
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
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              ),
            ),
            Icon(
              appStateSettings["outlinedIcons"]
                  ? Icons.chevron_right_outlined
                  : Icons.chevron_right_rounded,
              color: Theme.of(context).colorScheme.onSecondaryContainer,
            ),
          ],
        ),
      ),
    );
  }
}

// A bar at the top of Home that says how many scheduled transactions are past due. It shows while
// the "showOverdueTransactionsWarning" setting is on and at least one transaction is overdue, and
// opens the Scheduled page on its Overdue tab.
class HomePageOverdueBanner extends StatelessWidget {
  const HomePageOverdueBanner({super.key, this.includeTopInset = true});

  final bool includeTopInset;

  @override
  Widget build(BuildContext context) {
    if (appStateSettings["showOverdueTransactionsWarning"] != true) {
      return SizedBox.shrink();
    }
    return TabStreamBuilder<List<Transaction>>(
      stream: database.watchAllOverdueUpcomingTransactions(true),
      builder: (context, snapshot) {
        int count =
            scheduledEntries(snapshot.data ?? [], allCompositesOf(context)).length;
        return AnimatedSizeSwitcher(
          child: count == 0
              ? SizedBox.shrink(key: ValueKey(0))
              : HomePageBannerBar(
                  key: ValueKey(1),
                  text: overdueBannerText(count),
                  includeTopInset: includeTopInset,
                  onTap: () => pushRoute(context,
                      UpcomingOverdueTransactions(overdueTransactions: true)),
                ),
        );
      },
    );
  }
}
