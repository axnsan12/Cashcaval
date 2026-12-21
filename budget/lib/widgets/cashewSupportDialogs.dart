import 'package:budget/functions.dart';
import 'package:budget/struct/cashewSupport.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Returns Cashew's store page for the platform, by default the one the app runs on: the App Store on
// iOS, Google Play everywhere else.
String cashewStoreUrl([PlatformOS? platform]) =>
    (platform ?? getPlatform(ignoreEmulation: true)) == PlatformOS.isIOS
        ? cashewAppStoreUrl
        : cashewPlayStoreUrl;

// Shows the dialog that asks to support Cashew. Get Cashew opens Cashew's store page through
// openLink, I Already Support Cashew records it and thanks the user, and Not Now closes the dialog.
// The dialog never limits the app.
Future<void> openCashewSupportPopup(
  BuildContext context, {
  Future<bool> Function(String url) openLink = openUrl,
}) async {
  await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.volunteer_activism_outlined
        : Icons.volunteer_activism_rounded,
    title: "cashew-support-title".tr(),
    description: "cashew-support-description".tr(),
    onCancelLabel: "not-now".tr(),
    onCancel: () => popRoute(context),
    onSubmitLabel: "get-cashew".tr(),
    onSubmit: () {
      popRoute(context);
      openLink(cashewStoreUrl());
    },
    onExtraLabel2: "already-support-cashew".tr(),
    onExtra2: () async {
      popRoute(context);
      await updateSettings(cashewSupporterSetting, true,
          updateGlobalState: false);
      if (context.mounted) await openCashewThanksPopup(context);
    },
  );
}

// Shows the dialog that thanks the user for supporting Cashew's developer, and records that it showed,
// so no Cashew dialog shows again.
Future<void> openCashewThanksPopup(BuildContext context) async {
  await updateSettings(cashewThanksShownSetting, true,
      updateGlobalState: false);
  if (!context.mounted) return;
  await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.favorite_outline_rounded
        : Icons.favorite_rounded,
    title: "cashew-thanks-title".tr(),
    description: "cashew-thanks-description".tr(),
    onSubmitLabel: "ok".tr(),
    onSubmit: () => popRoute(context),
  );
}

// Shows the Cashew dialog that cashewSupportPromptAt picks for this startup, if any, and returns
// whether one showed. Records when the support dialog showed on this device.
bool openCashewSupportPromptCheck(BuildContext context, {DateTime? now}) {
  DateTime time = now ?? DateTime.now();
  switch (cashewSupportPromptAt(appStateSettings, time)) {
    case CashewSupportPrompt.none:
      return false;
    case CashewSupportPrompt.thanks:
      openCashewThanksPopup(context);
      return true;
    case CashewSupportPrompt.support:
      updateSettings(cashewSupportLastShownSetting, time.toString(),
          updateGlobalState: false);
      openCashewSupportPopup(context);
      return true;
  }
}
