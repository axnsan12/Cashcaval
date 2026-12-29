import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/settingsSections.dart' show SettingsValueChip;
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/initializeBiometrics.dart';
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The eye on Home, the row in Settings and the sheet of private mode (docs/features/private-mode.md PM-1, PM-2).

IconData _eye({required bool hidden}) => appStateSettings["outlinedIcons"] == true
    ? (hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined)
    : (hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded);

/// Formats the limit of large amounts, which no mode hides.
String privateModeLimitText(AllWallets wallets) {
  var (double limit, String? currency) = privateModeLimit(wallets);
  return "private-mode-above".tr(args: [convertToMoney(wallets.unhidden, limit, currencyKey: currency)]);
}

/// Returns whether `next` can show an amount that `current` hides. Such a change needs the screen lock.
bool showsMoreAmounts(PrivateMode current, PrivateMode next, AllWallets wallets) {
  if (!current.isOn) return false;
  if (current.hides == HiddenAmounts.all) return next.hides != HiddenAmounts.all;
  if (next.hides != HiddenAmounts.large) return next.hides == HiddenAmounts.none;
  if (current.limit == next.limit && current.limitCurrency == next.limitCurrency) return false;
  if (next.limit == null || next.limitCurrency == null) return true;
  // The new limit shows more when the current one would hide it.
  AllWallets hiding = AllWallets(list: wallets.list, indexedByPk: wallets.indexedByPk);
  return hidesAmount(hiding, next.limit!, currency: next.limitCurrency);
}

/// Changes private mode, after the screen lock when the change shows more. Returns whether it changed.
Future<bool> changePrivateMode(PrivateMode next, AllWallets wallets) async {
  if (showsMoreAmounts(privateMode.value, next, wallets) && !await confirmScreenLock()) return false;
  await setPrivateMode(next);
  return true;
}

void openPrivateModeSheet(BuildContext context) =>
    openBottomSheet(context, fullSnap: true, const PrivateModeSheet());

class PrivateModeSheet extends StatelessWidget {
  const PrivateModeSheet({super.key});

  Future<void> _changeLimit(BuildContext context, AllWallets wallets) async {
    double? entered;
    await openBottomSheet(
      context,
      fullSnap: true,
      PopupFramework(
        title: "private-mode-limit".tr(),
        hasPadding: false,
        underTitleSpace: false,
        child: SelectAmount(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          // The limit is no amount to hide.
          canBeHidden: false,
          amountPassed: removeTrailingZeroes(_limitInPrimary(wallets).toString()),
          onlyShowCurrencyIcon: true,
          setSelectedAmount: (amount, _) => entered = amount.abs(),
          next: () => popRoute(context),
          nextLabel: "set-amount".tr(),
        ),
      ),
    );
    String? primary = primaryCurrency(wallets);
    if (entered == null || entered == 0 || primary == null) return;
    await changePrivateMode(privateMode.value.copyWith(limit: entered, limitCurrency: primary), wallets);
  }

  // The number pad works in the primary currency. A limit of another one is converted.
  double _limitInPrimary(AllWallets wallets) {
    var (double limit, String? currency) = privateModeLimit(wallets);
    String? primary = primaryCurrency(wallets);
    return currency == null || primary == null || currency == primary
        ? limit
        : roundToSimpleAmount(limit * todaysRatio(currency, primary));
  }

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    return ValueListenableBuilder<PrivateMode>(
      valueListenable: privateMode,
      builder: (context, mode, _) => PopupFramework(
        title: "private-mode".tr(),
        subtitle: "private-mode-description".tr(),
        child: RadioItems<HiddenAmounts>(
          key: ValueKey(mode),
          items: HiddenAmounts.values,
          initial: mode.hides,
          displayFilter: (item) => switch (item) {
            HiddenAmounts.none => "lock-off".tr(),
            HiddenAmounts.all => "private-mode-all".tr(),
            HiddenAmounts.large => "private-mode-large".tr(),
          },
          getDescription: (item) => item == HiddenAmounts.large ? privateModeLimitText(wallets) : "",
          getEndWidget: (item) => item != HiddenAmounts.large
              ? null
              : IconButton(
                  tooltip: "private-mode-limit".tr(),
                  onPressed: () => _changeLimit(context, wallets),
                  icon: Icon(
                    appStateSettings["outlinedIcons"] == true ? Icons.edit_outlined : Icons.edit_rounded,
                    size: 20,
                    color: getColor(context, "black").withValues(alpha: 0.7),
                  ),
                ),
          onChanged: (item) {
            popRoute(context);
            if (item != mode.hides) changePrivateMode(mode.copyWith(hides: item), wallets);
          },
        ),
      ),
    );
  }
}

/// The eye in the header of Home. It is crossed out while private mode is on.
class PrivateModeButton extends StatelessWidget {
  const PrivateModeButton({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<PrivateMode>(
        valueListenable: privateMode,
        builder: (context, mode, _) => IconButton(
          tooltip: "private-mode".tr(),
          padding: const EdgeInsetsDirectional.all(15),
          onPressed: () => openPrivateModeSheet(context),
          icon: Icon(
            _eye(hidden: mode.isOn),
            color: mode.isOn ? Theme.of(context).colorScheme.primary : null,
          ),
        ),
      );
}

/// The row of private mode in Settings.
class PrivateModeSetting extends StatelessWidget {
  const PrivateModeSetting({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<PrivateMode>(
        valueListenable: privateMode,
        builder: (context, mode, _) => SettingsContainer(
          title: "private-mode".tr(),
          icon: _eye(hidden: mode.isOn),
          afterWidget: SettingsValueChip(
            text: switch (mode.hides) {
              HiddenAmounts.none => "lock-off".tr(),
              HiddenAmounts.all => "private-mode-all-short".tr(),
              HiddenAmounts.large => privateModeLimitText(Provider.of<AllWallets>(context)),
            },
          ),
          onTap: () => openPrivateModeSheet(context),
        ),
      );
}
