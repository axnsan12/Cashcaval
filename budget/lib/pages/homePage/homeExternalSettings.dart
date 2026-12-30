import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/homePage/homePageReviewQueue.dart';
import 'package:budget/struct/external/accountOrder.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/radioItems.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The sheets that Edit Home opens for the two sections about shadow accounts (docs/features/balance-checks.md, BC-12 and
// BC-15).

// Asks for the order of the shadow accounts' cards. The pencil opens the page where the custom order is made.
Future<void> openShadowAccountsHomeSettings(BuildContext context) => openBottomSheet(
      context,
      PopupFramework(
        title: "external-accounts".tr(),
        child: RadioItems<ExternalAccountsOrder>(
          items: ExternalAccountsOrder.values,
          initial: externalAccountsOrder(),
          displayFilter: (item) => switch (item) {
            ExternalAccountsOrder.issues => "external-accounts-order-issues".tr(),
            ExternalAccountsOrder.accounts => "external-accounts-order-accounts".tr(),
            ExternalAccountsOrder.custom => "external-accounts-order-custom".tr(),
          },
          getDescription: (item) => item == ExternalAccountsOrder.issues
              ? "external-accounts-order-issues-description".tr()
              : "",
          getEndWidget: (item) => item != ExternalAccountsOrder.custom
              ? null
              : Builder(
                  builder: (context) => IconButton(
                    key: const ValueKey("external-accounts-order-edit"),
                    tooltip: "external-accounts".tr(),
                    onPressed: () => pushRoute(context, const ExternalAccountsPage()),
                    icon: Icon(
                      externalIcon(Icons.edit_outlined, Icons.edit_rounded),
                      size: 20,
                      color: getColor(context, "black").withValues(alpha: 0.7),
                    ),
                  ),
                ),
          onChanged: (item) {
            popRoute(context);
            updateSettings("externalAccountsOrder", item.name,
                updateGlobalState: false, pagesNeedingRefresh: [0]);
          },
        ),
      ),
    );

Future<void> openReviewQueueHomeSettings(BuildContext context) => openBottomSheet(
      context,
      PopupFramework(
        title: "review-queue".tr(),
        hasPadding: false,
        child: const ReviewQueueHomeSettings(),
      ),
    );

class ReviewQueueHomeSettings extends StatelessWidget {
  const ReviewQueueHomeSettings({super.key});

  @override
  Widget build(BuildContext context) => Column(
        children: [
          SettingsContainerDropdown(
            title: "home-review-queue-cards".tr(),
            icon: externalIcon(Icons.fact_check_outlined, Icons.fact_check_rounded),
            initial: homeReviewQueueCardCount().toString(),
            items: [for (int count in homeReviewQueueCardCounts) count.toString()],
            getLabel: (String count) => count == "0" ? "none".tr() : count,
            onChanged: (count) => updateSettings("homeReviewQueueCards", int.parse(count),
                updateGlobalState: false, pagesNeedingRefresh: [0]),
          ),
          SettingsContainerSwitch(
            title: "home-review-queue-hide-empty".tr(),
            icon: externalIcon(Icons.visibility_off_outlined, Icons.visibility_off_rounded),
            initialValue: appStateSettings["homeReviewQueueHideEmpty"] == true,
            onSwitched: (value) => updateSettings("homeReviewQueueHideEmpty", value,
                updateGlobalState: false, pagesNeedingRefresh: [0]),
          ),
          SettingsContainer(
            title: "home-review-queue-open".tr(),
            icon: externalIcon(Icons.list_alt_outlined, Icons.list_alt_rounded),
            afterWidget: MoreChevron(color: Theme.of(context).colorScheme.secondary),
            onTap: () => pushRoute(context, ReviewQueuePage()),
          ),
        ],
      );
}
