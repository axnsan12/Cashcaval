import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:budget/widgets/transactionsAmountBox.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:timer_builder/timer_builder.dart';

// Watches the total of the upcoming transactions inside the OverdueUpcoming period.
Stream<TotalWithCount?> watchHomeUpcomingTotal(AllWallets allWallets) {
  return database.watchTotalWithCountOfUpcomingOverdue(
    allWallets: allWallets,
    isOverdueTransactions: false,
    followCustomPeriodCycle: true,
    cycleSettingsExtension: "OverdueUpcoming",
  );
}

// Watches the total of every overdue transaction. The OverdueUpcoming period limits only the
// upcoming ones.
Stream<TotalWithCount?> watchHomeOverdueTotal(AllWallets allWallets) {
  return database.watchTotalWithCountOfUpcomingOverdue(
    allWallets: allWallets,
    isOverdueTransactions: true,
  );
}

class HomePageUpcomingTransactions extends StatelessWidget {
  const HomePageUpcomingTransactions({super.key});

  @override
  Widget build(BuildContext context) {
    return KeepAliveClientMixin(
      child: Padding(
        padding:
            const EdgeInsetsDirectional.only(bottom: 13, start: 13, end: 13),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Since the query uses DateTime.now()
            // We need to refresh every so often to get new data...
            // Is there a better way to do this? listen to database updates?
            TimerBuilder.periodic(Duration(seconds: 5), builder: (context) {
              return Expanded(
                child: TransactionsAmountBox(
                  openPage:
                      UpcomingOverdueTransactions(overdueTransactions: false),
                  label: "upcoming".tr(),
                  absolute: false,
                  totalWithCountStream: watchHomeUpcomingTotal(
                      Provider.of<AllWallets>(context)),
                  textColor: getColor(context, "unPaidUpcoming"),
                  onLongPress: () async {
                    await openOverdueUpcomingSettings(context);
                    homePageStateKey.currentState?.refreshState();
                  },
                ),
              );
            }),
            SizedBox(width: 13),
            TimerBuilder.periodic(Duration(seconds: 5), builder: (context) {
              return Expanded(
                child: TransactionsAmountBox(
                  openPage:
                      UpcomingOverdueTransactions(overdueTransactions: true),
                  label: "overdue".tr(),
                  absolute: false,
                  totalWithCountStream: watchHomeOverdueTotal(
                      Provider.of<AllWallets>(context)),
                  textColor: getColor(context, "unPaidOverdue"),
                  onLongPress: () async {
                    await openOverdueUpcomingSettings(context);
                    homePageStateKey.currentState?.refreshState();
                  },
                ),
              );
            }),
          ],
        ),
      ),
    );
  }
}

Future openOverdueUpcomingSettings(BuildContext context) {
  return openBottomSheet(
    context,
    PopupFramework(
      title: "overdue-and-upcoming".tr(),
      subtitle: "applies-to-homepage".tr(),
      child: Column(
        children: [
          PeriodCyclePicker(cycleSettingsExtension: "OverdueUpcoming"),
          Padding(
            padding: const EdgeInsetsDirectional.only(
                start: 5, end: 5, top: 8, bottom: 10),
            child: TextFont(
              text: "overdue-upcoming-period-note".tr(),
              fontSize: 14,
              maxLines: 5,
              textColor: getColor(context, "textLight"),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    ),
  );
}
