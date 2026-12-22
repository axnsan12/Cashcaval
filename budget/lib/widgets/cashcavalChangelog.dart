import 'package:budget/colors.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/listItem.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/showChangelog.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

/// One card of the About page's changelog: a Cashcaval feature with an icon, a
/// title and a one-line description, both translation keys.
class CashcavalChange {
  const CashcavalChange(this.titleKey, this.descriptionKey, this.icon);
  final String titleKey;
  final String descriptionKey;
  final IconData icon;
}

/// Cashcaval compared with Cashew 6.8.4: what it adds and changes, then what it leaves out.
const List<CashcavalChange> cashcavalChanges = [
  CashcavalChange(
    "changelog-receipts",
    "changelog-receipts-description",
    Icons.receipt_long_rounded,
  ),
  CashcavalChange(
    "changelog-links",
    "changelog-links-description",
    Icons.link_rounded,
  ),
  CashcavalChange(
    "changelog-rates",
    "changelog-rates-description",
    Icons.currency_exchange_rounded,
  ),
  CashcavalChange(
    "changelog-statements",
    "changelog-statements-description",
    Icons.request_page_rounded,
  ),
  CashcavalChange(
    "changelog-balances",
    "changelog-balances-description",
    Icons.balance_rounded,
  ),
  CashcavalChange(
    "changelog-bank",
    "changelog-bank-description",
    Icons.account_balance_rounded,
  ),
  CashcavalChange(
    "changelog-rename",
    "changelog-rename-description",
    Icons.drive_file_rename_outline_rounded,
  ),
  CashcavalChange(
    "changelog-backups",
    "changelog-backups-description",
    Icons.cloud_done_rounded,
  ),
  CashcavalChange(
    "changelog-web",
    "changelog-web-description",
    Icons.public_rounded,
  ),
  CashcavalChange(
    "changelog-cashew",
    "changelog-cashew-description",
    Icons.move_down_rounded,
  ),
  CashcavalChange(
    "changelog-free",
    "changelog-free-description",
    Icons.volunteer_activism_rounded,
  ),
  CashcavalChange(
    "changelog-fonts",
    "changelog-fonts-description",
    Icons.text_fields_rounded,
  ),
  CashcavalChange(
    "changelog-account-taps",
    "changelog-account-taps-description",
    Icons.touch_app_rounded,
  ),
  CashcavalChange(
    "changelog-photo-compression",
    "changelog-photo-compression-description",
    Icons.photo_size_select_large_rounded,
  ),
  CashcavalChange(
    "changelog-scrolling-screenshots",
    "changelog-scrolling-screenshots-description",
    Icons.screenshot_rounded,
  ),
  CashcavalChange(
    "changelog-gemini-prompts",
    "changelog-gemini-prompts-description",
    Icons.edit_note_rounded,
  ),
  CashcavalChange(
    "changelog-review-home",
    "changelog-review-home-description",
    Icons.fact_check_rounded,
  ),
  CashcavalChange(
    "changelog-gemini-statements",
    "changelog-gemini-statements-description",
    Icons.auto_awesome_rounded,
  ),
  CashcavalChange(
    "changelog-send-statement",
    "changelog-send-statement-description",
    Icons.forward_to_inbox_rounded,
  ),
  CashcavalChange(
    "changelog-app-scan",
    "changelog-app-scan-description",
    Icons.document_scanner_rounded,
  ),
  CashcavalChange(
    "changelog-gemini-reconcile",
    "changelog-gemini-reconcile-description",
    Icons.tips_and_updates_rounded,
  ),
  CashcavalChange(
    "changelog-people",
    "changelog-people-description",
    Icons.people_rounded,
  ),
  CashcavalChange(
    "changelog-browse-lists",
    "changelog-browse-lists-description",
    Icons.manage_search_rounded,
  ),
  CashcavalChange(
    "changelog-tags-from-notes",
    "changelog-tags-from-notes-description",
    Icons.label_rounded,
  ),
  CashcavalChange(
    "changelog-left-out",
    "changelog-left-out-description",
    Icons.remove_circle_outline_rounded,
  ),
];

/// Opens the changelog sheet from the About page.
Future openCashcavalChangelog(BuildContext context) {
  return openBottomSheet(context, CashcavalChangelogSheet(), showScrollbar: true);
}

/// The changelog sheet: Cashcaval's version line, a line that names Cashew 6.8.4 as the
/// comparison, then one card per entry in [changes].
class CashcavalChangelogSheet extends StatelessWidget {
  const CashcavalChangelogSheet({this.changes = cashcavalChanges, super.key});
  final List<CashcavalChange> changes;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "changelog".tr(),
      subtitle: getVersionString(),
      showCloseButton: true,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 10),
            child: TextFont(
              text: "changelog-compared-with-cashew".tr(),
              fontSize: 16,
              maxLines: 3,
              textAlign: TextAlign.center,
              textColor: getColor(context, "textLight"),
            ),
          ),
          for (CashcavalChange change in changes)
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(vertical: 5),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButtonStacked(
                      filled: false,
                      alignStart: true,
                      alignBeside: true,
                      padding: EdgeInsetsDirectional.symmetric(
                        horizontal: 20,
                        vertical: 20,
                      ),
                      text: change.titleKey.tr(),
                      iconData: change.icon,
                      onTap: null,
                      afterWidget: ListItem(change.descriptionKey.tr()),
                    ),
                  ),
                ],
              ),
            ),
          SizedBox(height: 10),
        ],
      ),
    );
  }
}
