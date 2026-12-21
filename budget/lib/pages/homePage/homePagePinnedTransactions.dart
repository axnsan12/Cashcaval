import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/pinnedTransactionsPage.dart';
import 'package:budget/struct/pinnedTransactions.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/pinnedTransactionsList.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// The home section with the pinned and frequent transactions, in the chosen
/// display type. Without any entry it offers to manage the pins.
class HomePagePinnedTransactions extends StatelessWidget {
  const HomePagePinnedTransactions({super.key});

  @override
  Widget build(BuildContext context) {
    const double borderRadius = 15;
    return KeepAliveClientMixin(
      child: PinnedAndFrequentBuilder(
        builder: (context, entries, categoriesIndexed, loaded) {
          if (loaded == false && entries.isEmpty) return SizedBox.shrink();
          PinnedTransactionsDisplay display = pinnedTransactionsDisplay();
          return Padding(
            padding: const EdgeInsetsDirectional.only(
                bottom: 13, start: 13, end: 13),
            child: Container(
              decoration: BoxDecoration(
                color: getColor(context, "lightDarkAccentHeavyLight"),
                boxShadow: boxShadowCheck(boxShadowGeneral(context)),
                borderRadius: BorderRadiusDirectional.circular(borderRadius),
              ),
              padding: EdgeInsetsDirectional.only(
                top: 12,
                bottom: entries.isEmpty ||
                        display == PinnedTransactionsDisplay.full
                    ? 12
                    : 4,
              ),
              child: entries.isEmpty
                  ? Column(
                      children: [
                        TextFont(
                          text: "no-pins".tr(),
                          fontSize: 15,
                          textAlign: TextAlign.center,
                          textColor: getColor(context, "textLight"),
                        ),
                        SizedBox(height: 10),
                        Button(
                          label: "manage-pins".tr(),
                          onTap: () async {
                            await pushRoute(context, PinnedTransactionsPage());
                            homePageStateKey.currentState?.refreshState();
                          },
                        ),
                      ],
                    )
                  : PinnedTransactionsList(
                      entries: entries,
                      categoriesIndexed: categoriesIndexed,
                      display: display,
                      horizontalPadding: 10,
                      onTap: (transaction) => addFromPin(
                        context,
                        transaction,
                        editFirst: appStateSettings[
                                "pinnedTransactionsEditBeforeAdding"] !=
                            false,
                      ),
                      onLongPress: (transaction) =>
                          addFromPin(context, transaction, editFirst: false),
                    ),
            ),
          );
        },
      ),
    );
  }
}
