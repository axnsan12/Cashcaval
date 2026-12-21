import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/listItem.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/showChangelog.dart';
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

/// Cashcaval's recent features, newest first.
const List<CashcavalChange> cashcavalChanges = [
  CashcavalChange(
    "stacked-bar-graph",
    "changelog-stacked-bar-description",
    Icons.stacked_bar_chart_rounded,
  ),
  CashcavalChange(
    "changelog-settings",
    "changelog-settings-description",
    Icons.settings_rounded,
  ),
  CashcavalChange(
    "changelog-theme-style",
    "changelog-theme-style-description",
    Icons.palette_rounded,
  ),
  CashcavalChange(
    "changelog-dates-numbers",
    "changelog-dates-numbers-description",
    Icons.event_note_rounded,
  ),
  CashcavalChange(
    "changelog-lock-haptics",
    "changelog-lock-haptics-description",
    Icons.fingerprint_rounded,
  ),
  CashcavalChange(
    "calendar",
    "changelog-calendar-description",
    Icons.calendar_month_rounded,
  ),
  CashcavalChange(
    "changelog-summary",
    "changelog-summary-description",
    Icons.insights_rounded,
  ),
  CashcavalChange(
    "changelog-budget-types",
    "changelog-budget-types-description",
    Icons.donut_small_rounded,
  ),
  CashcavalChange(
    "changelog-loans",
    "changelog-loans-description",
    Icons.av_timer_rounded,
  ),
  CashcavalChange(
    "add-transaction-steps",
    "changelog-add-steps-description",
    Icons.format_list_numbered_rounded,
  ),
  CashcavalChange(
    "pinned-transactions",
    "changelog-pinned-description",
    Icons.push_pin_rounded,
  ),
  CashcavalChange(
    "edit-transactions",
    "changelog-bulk-edit-description",
    Icons.edit_note_rounded,
  ),
  CashcavalChange(
    "data-recovery",
    "changelog-data-recovery-description",
    Icons.restore_page_rounded,
  ),
];

/// Opens the changelog sheet from the About page.
Future openCashcavalChangelog(BuildContext context) {
  return openBottomSheet(context, CashcavalChangelogSheet(), showScrollbar: true);
}

/// The changelog sheet: Cashcaval's version line, then one card per feature in
/// [changes].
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
