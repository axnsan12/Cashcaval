import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceChecksPage.dart';
import 'package:budget/pages/external/externalWidgets.dart' show externalCount;
import 'package:budget/pages/homePage/homePageOverdueBanner.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/scheduledEntries.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/balanceDueMark.dart';
import 'package:budget/widgets/util/onAppResume.dart';
import 'package:budget/widgets/util/rememberedSpace.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:budget/widgets/watchAllWallets.dart' show allCompositesOf;
import 'package:flutter/material.dart';

// The bars at the top of Home that count what is due. Each one shows while its setting is on and there is something to
// count:
// - "showOverdueTransactionsWarning": the scheduled transactions that are past due. It opens the Scheduled page on its
//   Overdue tab.
// - "showBalanceChecksBanner": the balances of shadow accounts that are due to be checked (docs/features/
//   balance-checks.md, BC-09). It opens the Balance Checks page.
// They come together, once both counts are known. Until then their space is kept, so nothing below moves.
class HomePageBanners extends StatefulWidget {
  const HomePageBanners({super.key, this.includeTopInset = true});

  // Whether the first bar stands at the top of the screen.
  final bool includeTopInset;

  @override
  State<HomePageBanners> createState() => _HomePageBannersState();
}

class _HomePageBannersState extends State<HomePageBanners> {
  // Builds with the count of overdue transactions, 0 without the banner, and null until it is known.
  Widget _overdue(Widget Function(BuildContext context, int? count) builder) =>
      appStateSettings["showOverdueTransactionsWarning"] != true
          ? builder(context, 0)
          : TabStreamBuilder<List<Transaction>>(
              stream: database.watchAllOverdueUpcomingTransactions(true),
              builder: (context, snapshot) => builder(
                context,
                snapshot.hasData ? scheduledEntries(snapshot.data!, allCompositesOf(context)).length : null,
              ),
            );

  // The same for the balances to check.
  Widget _checks(Widget Function(BuildContext context, int? count) builder) =>
      appStateSettings["showBalanceChecksBanner"] != true
          ? builder(context, 0)
          : BalanceDuesWatch(
              builder: (context, dues) {
                DateTime now = DateTime.now();
                return builder(context, dues?.values.where((BalanceDue due) => due.isDue(now)).length);
              },
            );

  Widget _switcher(Widget? bar) => AnimatedSizeSwitcher(
        child: bar ?? SizedBox.shrink(key: const ValueKey(0)),
      );

  @override
  Widget build(BuildContext context) {
    return OnAppResume(
      // A check can have become due since.
      onAppResume: () => setState(() {}),
      child: _overdue(
        (context, overdue) => _checks(
          (context, checks) => RememberedSpace(
            id: "home-overdue-banner",
            margin: null,
            child: overdue == null || checks == null
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _switcher(overdue == 0
                          ? null
                          : HomePageBannerBar(
                              key: const ValueKey("home-overdue-banner"),
                              text: overdueBannerText(overdue),
                              includeTopInset: widget.includeTopInset,
                              onTap: () => pushRoute(
                                  context, UpcomingOverdueTransactions(overdueTransactions: true)),
                            )),
                      _switcher(checks == 0
                          ? null
                          : HomePageBannerBar(
                              key: const ValueKey("home-balance-checks-banner"),
                              text: externalCount("balance-checks-reminder", checks),
                              includeTopInset: widget.includeTopInset && overdue == 0,
                              line: overdue > 0,
                              onTap: () => pushRoute(context, const BalanceChecksPage()),
                            )),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
