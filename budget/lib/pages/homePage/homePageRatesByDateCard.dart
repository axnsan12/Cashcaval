import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/exchangeRatesPage.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Watches whether any transaction in a currency other than the primary one is dated before today.
Stream<bool> watchHasPastForeignTransactions(String primary) => database
    .customSelect(
      "SELECT EXISTS (SELECT 1 FROM transactions t "
      "JOIN wallets w ON w.wallet_pk = t.wallet_fk "
      "WHERE w.currency != ? AND t.date_created < ?) AS found",
      variables: [
        Variable.withString(primary),
        Variable.withDateTime(DateTime.now().justDay()),
      ],
      readsFrom: {database.transactions, database.wallets},
    )
    .watchSingle()
    .map((row) => row.read<bool>("found"));

// A card shown once on Home that explains rates by date, the first time the data holds transactions
// in another currency from before today. OK dismisses it for good.
class HomePageRatesByDateCard extends StatelessWidget {
  const HomePageRatesByDateCard({super.key});

  @override
  Widget build(BuildContext context) {
    if (!exchangeRatesByDateOn() ||
        appStateSettings["exchangeRatesByDateExplained"] == true) {
      return SizedBox.shrink();
    }
    String? primary = primaryCurrency(Provider.of<AllWallets>(context));
    if (primary == null) return SizedBox.shrink();
    return TabStreamBuilder<bool>(
      stream: watchHasPastForeignTransactions(primary),
      builder: (context, snapshot) {
        if (snapshot.data != true) return SizedBox.shrink();
        return Padding(
          padding: const EdgeInsetsDirectional.only(
              start: 13, end: 13, bottom: 13),
          child: Container(
            padding: const EdgeInsetsDirectional.all(16),
            decoration: BoxDecoration(
              color: getColor(context, "lightDarkAccentHeavyLight"),
              borderRadius: BorderRadius.circular(15),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(
                  text: "rates-by-date".tr(),
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
                SizedBox(height: 6),
                TextFont(
                  text: "",
                  maxLines: 8,
                  fontSize: 14,
                  richTextSpan: [
                    TextSpan(
                      text: "rates-by-date-explained".tr() + " ",
                      style: TextStyle(
                        color: getColor(context, "black"),
                        fontFamily: textFontFamily(),
                        fontFamilyFallback: ['Inter'],
                      ),
                    ),
                    TextSpan(
                      text: "exchange-rates".tr(),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.bold,
                        fontFamily: textFontFamily(),
                        fontFamilyFallback: ['Inter'],
                      ),
                      recognizer: TapGestureRecognizer()
                        ..onTap = () => pushRoute(context, ExchangeRatesPage()),
                    ),
                  ],
                ),
                SizedBox(height: 12),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Button(
                    flexibleLayout: true,
                    label: "ok".tr(),
                    onTap: () => updateSettings(
                      "exchangeRatesByDateExplained",
                      true,
                      updateGlobalState: false,
                      pagesNeedingRefresh: [0],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
