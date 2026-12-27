import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/homePage/homePageWalletSwitcher.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/util/keepAliveClientMixin.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/walletEntry.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:budget/pages/addButton.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';

// Groups the accounts by colour, in the order each colour first appears.
List<List<WalletWithDetails>> groupWalletsByColor(
    List<WalletWithDetails> wallets) {
  Map<String, List<WalletWithDetails>> groups = {};
  for (WalletWithDetails wallet in wallets) {
    groups
        .putIfAbsent((wallet.wallet.colour ?? "").toLowerCase(), () => [])
        .add(wallet);
  }
  return groups.values.toList();
}

// Returns the sum of the accounts' totals, each converted by its ratio to the primary currency.
double walletsTotalInPrimaryCurrency(List<WalletWithDetails> wallets,
    double Function(TransactionWallet wallet) ratioToPrimary) {
  return wallets.fold(
      0.0,
      (double total, WalletWithDetails wallet) =>
          total + (wallet.totalSpent ?? 0) * ratioToPrimary(wallet.wallet));
}

// Returns one row per account. With Group by Color on, the accounts that share a colour collapse
// into one row in that colour, labelled with their count and showing their total in the primary
// currency.
List<Widget> walletListRows(
    BuildContext context, List<WalletWithDetails> wallets) {
  String selectedWalletPk =
      Provider.of<SelectedWalletPk>(context).selectedWalletPk;
  if (appStateSettings["walletsListGroupByColor"] != true) {
    return [
      for (WalletWithDetails walletDetails in wallets)
        WalletEntryRow(
          selected: selectedWalletPk == walletDetails.wallet.walletPk,
          walletWithDetails: walletDetails,
        ),
    ];
  }
  AllWallets allWallets = Provider.of<AllWallets>(context);
  TransactionWallet? primaryWallet =
      allWallets.indexedByPk[appStateSettings["selectedWalletPk"]];
  return [
    for (List<WalletWithDetails> group in groupWalletsByColor(wallets))
      if (group.length == 1)
        WalletEntryRow(
          selected: selectedWalletPk == group.first.wallet.walletPk,
          walletWithDetails: group.first,
        )
      else
        WalletEntryRow(
          selected: group.any((walletDetails) =>
              walletDetails.wallet.walletPk == selectedWalletPk),
          colorGroupWalletPks: [
            for (WalletWithDetails walletDetails in group)
              walletDetails.wallet.walletPk
          ],
          walletWithDetails: WalletWithDetails(
            wallet: group.first.wallet.copyWith(
              name: "accounts-count".tr(args: [group.length.toString()]),
              currency: Value(primaryWallet?.currency),
              decimals: primaryWallet?.decimals,
            ),
            totalSpent: walletsTotalInPrimaryCurrency(
                group,
                (wallet) =>
                    amountRatioToPrimaryCurrency(allWallets, wallet.currency)),
          ),
        ),
  ];
}

class HomePageWalletList extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    const double borderRadius = 15;
    return KeepAliveClientMixin(
      child: Padding(
        padding:
            const EdgeInsetsDirectional.only(bottom: 13, start: 13, end: 13),
        child: Container(
          decoration: BoxDecoration(
            boxShadow: boxShadowCheck(boxShadowGeneral(context)),
            borderRadius: BorderRadiusDirectional.circular(borderRadius),
          ),
          child: ClipRRect(
            borderRadius: BorderRadiusDirectional.circular(borderRadius),
            child: Tappable(
              color: getColor(context, "lightDarkAccentHeavyLight"),
              borderRadius: borderRadius,
              onLongPress: () async {
                await openBottomSheet(
                  context,
                  EditHomePagePinnedWalletsPopup(
                    homePageWidgetDisplay: HomePageWidgetDisplay.WalletList,
                    showCyclePicker: true,
                  ),
                  useCustomController: true,
                );
                homePageStateKey.currentState?.refreshState();
              },
              child: Column(
                children: [
                  TabStreamBuilder<List<WalletWithDetails>>(
                    stream: database.watchAllWalletsWithDetails(
                        homePageWidgetDisplay: HomePageWidgetDisplay.WalletList,
                        hideArchived: true),
                    builder: (context, snapshot) {
                      if (snapshot.hasData) {
                        return Column(
                          mainAxisSize: MainAxisSize.max,
                          children: [
                            if (snapshot.hasData && snapshot.data!.length > 0)
                              SizedBox(height: 8),
                            ...walletListRows(context, snapshot.data!),
                            if (snapshot.hasData && snapshot.data!.length > 0)
                              SizedBox(height: 8),
                            if (snapshot.hasData && snapshot.data!.length <= 0)
                              Row(
                                mainAxisSize: MainAxisSize.max,
                                children: [
                                  Expanded(
                                    child: AddButton(
                                      onTap: () async {
                                        await openBottomSheet(
                                          context,
                                          EditHomePagePinnedWalletsPopup(
                                            homePageWidgetDisplay:
                                                HomePageWidgetDisplay
                                                    .WalletList,
                                          ),
                                          useCustomController: true,
                                        );
                                        homePageStateKey.currentState
                                            ?.refreshState();
                                      },
                                      height: null,
                                      labelUnder: "account".tr(),
                                      icon: Icons.format_list_bulleted_add,
                                      padding: EdgeInsetsDirectional.symmetric(
                                          vertical: 10),
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        );
                      }
                      return Container();
                    },
                  ),
                  if (appStateSettings["walletsListCurrencyBreakdown"] ==
                          true &&
                      Provider.of<AllWallets>(context)
                              .allContainSameCurrency() ==
                          false &&
                      Provider.of<AllWallets>(context)
                              .containsMultipleAccountsWithSameCurrency() ==
                          true)
                    HorizontalBreakAbove(
                      padding: EdgeInsetsDirectional.zero,
                      child: TabStreamBuilder<List<WalletWithDetails>>(
                        stream: database.watchAllWalletsWithDetails(
                            mergeLikeCurrencies: true),
                        builder: (context, snapshot) {
                          double totalAmountSpent = (snapshot.data ?? []).fold(
                              0.0, (double acc, WalletWithDetails wallet) {
                            return acc +
                                (wallet.totalSpent ?? 0.0) *
                                    amountRatioToPrimaryCurrency(
                                        Provider.of<AllWallets>(context),
                                        wallet.wallet.currency);
                          });

                          if (snapshot.hasData) {
                            return Column(
                              mainAxisSize: MainAxisSize.max,
                              children: [
                                if (snapshot.hasData &&
                                    snapshot.data!.length > 0)
                                  SizedBox(height: 8),
                                for (WalletWithDetails walletDetails
                                    in snapshot.data!)
                                  WalletEntryRow(
                                    selected: Provider.of<AllWallets>(context)
                                            .indexedByPk[appStateSettings[
                                                "selectedWalletPk"]]
                                            ?.currency ==
                                        walletDetails.wallet.currency,
                                    walletWithDetails: walletDetails,
                                    isCurrencyRow: true,
                                    percent: (totalAmountSpent == 0
                                                ? 0
                                                : ((walletDetails.totalSpent ??
                                                            0) *
                                                        amountRatioToPrimaryCurrency(
                                                            Provider.of<
                                                                    AllWallets>(
                                                                context),
                                                            walletDetails.wallet
                                                                .currency)) /
                                                    totalAmountSpent)
                                            .abs() *
                                        100
                                    // * ((walletDetails.totalSpent ?? 0) < 0
                                    //     ? -1
                                    //     : 1)
                                    ,
                                  ),
                                if (snapshot.hasData &&
                                    snapshot.data!.length > 0)
                                  SizedBox(height: 8),
                              ],
                            );
                          }
                          return Container();
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
