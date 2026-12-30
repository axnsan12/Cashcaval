import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show slateBlue;
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/external/slateHints.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show AccountColorDot;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/guidePictures/guidePictureParts.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// What a clean slate is for (docs/features/external-accounts.md §5.11, EA-62): a drawn list with one in it, and
// four points. It opens before the first clean slate is set, and from the info button of the form after that.

// Shows the introduction before the first clean slate. Returns whether to go on. With `overSheet`, it opens over a sheet
// that stays.
Future<bool> passSlateIntro(BuildContext context, ExternalAccount account, {bool overSheet = false}) async {
  if (appStateSettings[slateIntroSeenSetting] == true) return true;
  dynamic goOn = await openBottomSheet(
    context,
    fullSnap: true,
    reAssignBottomSheetControllerGlobal: !overSheet,
    SlateIntroSheet(account: account, first: true),
  );
  if (goOn != true) return false;
  await updateSettings(slateIntroSeenSetting, true, updateGlobalState: false);
  return true;
}

Future<void> openSlateIntro(BuildContext context, ExternalAccount account) => openBottomSheet(
      context,
      fullSnap: true,
      SlateIntroSheet(account: account),
    );

// Pops true to go on.
class SlateIntroSheet extends StatelessWidget {
  const SlateIntroSheet({required this.account, this.first = false, super.key});

  final ExternalAccount account;
  // Whether the form follows it.
  final bool first;

  @override
  Widget build(BuildContext context) {
    double iconSize = MediaQuery.textScalerOf(context).scale(20);
    Widget icon(IconData data, {Color? color}) =>
        Icon(data, size: iconSize, color: color ?? externalSecondaryText(context));
    return PopupFramework(
      title: "clean-slate".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: SlateIntroPicture(account: account)),
          SizedBox(height: 10),
          _point(
            context,
            icon(externalIcon(Icons.flag_outlined, Icons.flag_rounded), color: slateBlue(context)),
            "slate-intro-start",
          ),
          _point(
            context,
            AccountColorDot(
              wallet: Provider.of<AllWallets>(context).indexedByPk[account.walletFk],
            ),
            "slate-intro-account",
          ),
          _point(
            context,
            icon(externalIcon(Icons.list_outlined, Icons.list_rounded)),
            "slate-intro-review",
          ),
          _point(
            context,
            icon(externalIcon(Icons.undo_outlined, Icons.undo_rounded)),
            "slate-intro-undo",
          ),
          SizedBox(height: 14),
          if (first)
            ExternalButtonRow(
              children: [
                Button(
                  key: const ValueKey("slate-intro-later"),
                  label: "not-now".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                  onTap: () => popRoute(context),
                ),
                Button(
                  key: const ValueKey("slate-intro-continue"),
                  label: "continue".tr(),
                  expandedLayout: true,
                  onTap: () => popRoute(context, true),
                ),
              ],
            )
          else
            Button(
              key: const ValueKey("slate-intro-ok"),
              label: "ok".tr(),
              expandedLayout: true,
              onTap: () => popRoute(context),
            ),
        ],
      ),
    );
  }

  Widget _point(BuildContext context, Widget icon, String key) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 7),
        child: Row(
          children: [
            SizedBox(width: MediaQuery.textScalerOf(context).scale(24), child: Center(child: icon)),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: key.tr(), fontSize: 15.5, fontWeight: FontWeight.bold, maxLines: 3),
                  TextFont(
                    text: (key + "-description").tr(),
                    fontSize: 13.5,
                    maxLines: 4,
                    textColor: externalSecondaryText(context),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
}

// A list of external transactions with a clean slate in it: the older ones are faint, and the ones after it
// are checked.
class SlateIntroPicture extends StatelessWidget {
  const SlateIntroPicture({required this.account, super.key});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    Color blue = slateBlue(context);
    return GuidePicture(
      semanticLabel: "slate-intro-picture".tr(),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: externalSecondaryText(context).withValues(alpha: 0.3)),
        ),
        padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _row(
              context,
              Icons.shopping_cart_rounded,
              "FreshMart",
              -64,
              trailing: Icon(
                Icons.check_rounded,
                size: MediaQuery.textScalerOf(context).scale(16),
                color: getColor(context, "incomeAmount"),
              ),
            ),
            Container(
              decoration: BoxDecoration(
                color: blue.withValues(alpha: 0.13),
                border: BorderDirectional(start: BorderSide(color: blue, width: 4)),
              ),
              padding: const EdgeInsetsDirectional.only(start: 10, end: 14, top: 8, bottom: 8),
              child: _line(
                context,
                Icon(
                  externalIcon(Icons.flag_outlined, Icons.flag_rounded),
                  size: MediaQuery.textScalerOf(context).scale(18),
                  color: blue,
                ),
                "clean-slate".tr(),
                -1284.60,
                bold: true,
              ),
            ),
            Opacity(
              opacity: 0.45,
              child: Column(
                children: [
                  _row(context, Icons.local_taxi_rounded, "ZipRide", -23.40),
                  _row(context, Icons.local_gas_station_rounded, "Petro Plus", -210),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, IconData icon, String name, double amount, {Widget? trailing}) =>
      Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 7),
        child: _line(
          context,
          Icon(
            icon,
            size: MediaQuery.textScalerOf(context).scale(18),
            color: guideMutedColor(context),
          ),
          name,
          amount,
          trailing: trailing,
        ),
      );

  Widget _line(BuildContext context, Widget icon, String name, double amount,
      {bool bold = false, Widget? trailing}) {
    FontWeight weight = bold ? FontWeight.bold : FontWeight.normal;
    return Row(
      children: [
        icon,
        SizedBox(width: 10),
        Expanded(child: TextFont(text: name, fontSize: 14, fontWeight: weight, maxLines: 2)),
        SizedBox(width: 8),
        if (trailing != null) ...[trailing, SizedBox(width: 4)],
        TextFont(
          text: externalAmountText(context, amount, account: account, plus: false),
          fontSize: 14,
          fontWeight: weight,
          maxLines: 1,
        ),
      ],
    );
  }
}
