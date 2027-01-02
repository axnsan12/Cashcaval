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

/// The changes of one Cashcaval release, shown as a section of the changelog.
class CashcavalRelease {
  const CashcavalRelease(this.version, this.changes);
  final String version;
  final List<CashcavalChange> changes;
}

/// The changes that are on their way to the next release. A pull request adds its card at the
/// end. The commit that bumps the version moves the cards to a new [CashcavalRelease] and
/// leaves this list empty, as `[]` on one line: the Deploy site workflow checks for that line.
const List<CashcavalChange> nextVersionChanges = [];

/// The releases after [cashewComparisonVersion] that have cards, newest first.
const List<CashcavalRelease> cashcavalReleases = [
  CashcavalRelease("7.6.3", [
    CashcavalChange(
      "changelog-deleted-stay-deleted",
      "changelog-deleted-stay-deleted-description",
      Icons.delete_rounded,
    ),
    CashcavalChange(
      "changelog-refund-by-amount",
      "changelog-refund-by-amount-description",
      Icons.undo_rounded,
    ),
    CashcavalChange(
      "changelog-rate-difference",
      "changelog-rate-difference-description",
      Icons.percent_rounded,
    ),
    CashcavalChange(
      "changelog-day-rate-follows",
      "changelog-day-rate-follows-description",
      Icons.update_rounded,
    ),
    CashcavalChange(
      "changelog-statement-original",
      "changelog-statement-original-description",
      Icons.currency_exchange_rounded,
    ),
    CashcavalChange(
      "changelog-awaiting-as-linked",
      "changelog-awaiting-as-linked-description",
      Icons.schedule_rounded,
    ),
    CashcavalChange(
      "changelog-reminder-lists",
      "changelog-reminder-lists-description",
      Icons.unfold_less_rounded,
    ),
    CashcavalChange(
      "changelog-scan-on-title-sheet",
      "changelog-scan-on-title-sheet-description",
      Icons.document_scanner_rounded,
    ),
    CashcavalChange(
      "changelog-history-periods",
      "changelog-history-periods-description",
      Icons.date_range_rounded,
    ),
    CashcavalChange(
      "changelog-future-collapsed",
      "changelog-future-collapsed-description",
      Icons.event_rounded,
    ),
    CashcavalChange(
      "changelog-account-transactions",
      "changelog-account-transactions-description",
      Icons.receipt_long_rounded,
    ),
    CashcavalChange(
      "changelog-fast-scroll",
      "changelog-fast-scroll-description",
      Icons.unfold_more_rounded,
    ),
    CashcavalChange(
      "changelog-search-all",
      "changelog-search-all-description",
      Icons.manage_search_rounded,
    ),
  ]),
  CashcavalRelease("7.6.2", [
    CashcavalChange(
      "changelog-same-receipt-names",
      "changelog-same-receipt-names-description",
      Icons.drive_file_rename_outline_rounded,
    ),
    CashcavalChange(
      "changelog-shadow-account-names",
      "changelog-shadow-account-names-description",
      Icons.badge_rounded,
    ),
    CashcavalChange(
      "changelog-transfer-bank-links",
      "changelog-transfer-bank-links-description",
      Icons.link_rounded,
    ),
    CashcavalChange(
      "changelog-matching-days",
      "changelog-matching-days-description",
      Icons.flag_rounded,
    ),
    CashcavalChange(
      "changelog-notification-original",
      "changelog-notification-original-description",
      Icons.currency_exchange_rounded,
    ),
    CashcavalChange(
      "changelog-notification-balance",
      "changelog-notification-balance-description",
      Icons.notifications_active_rounded,
    ),
  ]),
  CashcavalRelease("7.6.1", [
    CashcavalChange(
      "changelog-group-bank-amount",
      "changelog-group-bank-amount-description",
      Icons.functions_rounded,
    ),
  ]),
  CashcavalRelease("7.6.0", [
    CashcavalChange(
      "changelog-export-folder",
      "changelog-export-folder-description",
      Icons.drive_folder_upload_rounded,
    ),
    CashcavalChange(
      "changelog-ai-errors",
      "changelog-ai-errors-description",
      Icons.error_rounded,
    ),
    CashcavalChange(
      "changelog-slate-links",
      "changelog-slate-links-description",
      Icons.link_rounded,
    ),
    CashcavalChange(
      "changelog-net-match",
      "changelog-net-match-description",
      Icons.link_rounded,
    ),
    CashcavalChange(
      "changelog-shadow-accounts-order",
      "changelog-shadow-accounts-order-description",
      Icons.low_priority_rounded,
    ),
    CashcavalChange(
      "changelog-review-queue-home",
      "changelog-review-queue-home-description",
      Icons.fact_check_rounded,
    ),
    CashcavalChange(
      "changelog-balance-form",
      "changelog-balance-form-description",
      Icons.edit_note_rounded,
    ),
    CashcavalChange(
      "changelog-balance-by-cashcaval",
      "changelog-balance-by-cashcaval-description",
      Icons.balance_rounded,
    ),
    CashcavalChange(
      "changelog-account-by-hand",
      "changelog-account-by-hand-description",
      Icons.wallet_rounded,
    ),
    CashcavalChange(
      "changelog-balance-checks",
      "changelog-balance-checks-description",
      Icons.schedule_rounded,
    ),
    CashcavalChange(
      "changelog-late-payments",
      "changelog-late-payments-description",
      Icons.hourglass_top_rounded,
    ),
    CashcavalChange(
      "changelog-several-accounts",
      "changelog-several-accounts-description",
      Icons.account_balance_wallet_rounded,
    ),
    CashcavalChange(
      "changelog-transfer-other-account",
      "changelog-transfer-other-account-description",
      Icons.swap_horiz_rounded,
    ),
    CashcavalChange(
      "changelog-not-itemized",
      "changelog-not-itemized-description",
      Icons.receipt_long_rounded,
    ),
  ]),
  CashcavalRelease("7.5.0", [
    CashcavalChange(
      "changelog-sync-every-change",
      "changelog-sync-every-change-description",
      Icons.sync_rounded,
    ),
    CashcavalChange(
      "changelog-ai-unfinished",
      "changelog-ai-unfinished-description",
      Icons.sms_failed_rounded,
    ),
    CashcavalChange(
      "changelog-receipt-check",
      "changelog-receipt-check-description",
      Icons.fact_check_rounded,
    ),
    CashcavalChange(
      "changelog-receipt-shops",
      "changelog-receipt-shops-description",
      Icons.storefront_rounded,
    ),
    CashcavalChange(
      "changelog-receipt-existing",
      "changelog-receipt-existing-description",
      Icons.playlist_add_rounded,
    ),
    CashcavalChange(
      "changelog-send-receipt",
      "changelog-send-receipt-description",
      Icons.bug_report_rounded,
    ),
    CashcavalChange(
      "changelog-plain-diagnostics",
      "changelog-plain-diagnostics-description",
      Icons.folder_zip_rounded,
    ),
    CashcavalChange(
      "changelog-item-rules",
      "changelog-item-rules-description",
      Icons.drive_file_rename_outline_rounded,
    ),
    CashcavalChange(
      "changelog-edit-data",
      "changelog-edit-data-description",
      Icons.edit_note_rounded,
    ),
    CashcavalChange(
      "changelog-fee-refund-types",
      "changelog-fee-refund-types-description",
      Icons.percent_rounded,
    ),
    CashcavalChange(
      "changelog-bank-before-save",
      "changelog-bank-before-save-description",
      Icons.link_rounded,
    ),
    CashcavalChange(
      "changelog-item-amounts",
      "changelog-item-amounts-description",
      Icons.calculate_rounded,
    ),
    CashcavalChange(
      "changelog-notification-templates",
      "changelog-notification-templates-description",
      Icons.notifications_active_rounded,
    ),
    CashcavalChange(
      "changelog-search-more",
      "changelog-search-more-description",
      Icons.manage_search_rounded,
    ),
    CashcavalChange(
      "changelog-feedback-by-email",
      "changelog-feedback-by-email-description",
      Icons.rate_review_rounded,
    ),
    CashcavalChange(
      "changelog-ai-decision-pick",
      "changelog-ai-decision-pick-description",
      Icons.rule_rounded,
    ),
  ]),
  CashcavalRelease("7.4.0", [
    CashcavalChange(
      "changelog-scan-progress",
      "changelog-scan-progress-description",
      Icons.data_usage_rounded,
    ),
    CashcavalChange(
      "changelog-merge-external",
      "changelog-merge-external-description",
      Icons.merge_rounded,
    ),
    CashcavalChange(
      "changelog-link-matches",
      "changelog-link-matches-description",
      Icons.add_link_rounded,
    ),
    CashcavalChange(
      "changelog-ai-suggestions-go-to",
      "changelog-ai-suggestions-go-to-description",
      Icons.manage_search_rounded,
    ),
    CashcavalChange(
      "changelog-slate-corrections",
      "changelog-slate-corrections-description",
      Icons.balance_rounded,
    ),
    CashcavalChange(
      "changelog-ai-template-recorded",
      "changelog-ai-template-recorded-description",
      Icons.auto_awesome_rounded,
    ),
    CashcavalChange(
      "changelog-edit-external",
      "changelog-edit-external-description",
      Icons.edit_rounded,
    ),
    CashcavalChange(
      "changelog-private-mode",
      "changelog-private-mode-description",
      Icons.visibility_off_rounded,
    ),
    CashcavalChange(
      "changelog-category-suggestions",
      "changelog-category-suggestions-description",
      Icons.auto_awesome_rounded,
    ),
    CashcavalChange(
      "changelog-labels-in-notes",
      "changelog-labels-in-notes-description",
      Icons.label_rounded,
    ),
    CashcavalChange(
      "changelog-bulk-labels",
      "changelog-bulk-labels-description",
      Icons.checklist_rounded,
    ),
    CashcavalChange(
      "changelog-first-sync",
      "changelog-first-sync-description",
      Icons.cloud_sync_rounded,
    ),
    CashcavalChange(
      "changelog-linked-editing",
      "changelog-linked-editing-description",
      Icons.add_card_rounded,
    ),
    CashcavalChange(
      "changelog-shadow-accounts",
      "changelog-shadow-accounts-description",
      Icons.copy_all_rounded,
    ),
  ]),
  CashcavalRelease("7.3.0", [
    CashcavalChange(
      "changelog-ai-features",
      "changelog-ai-features-description",
      Icons.toggle_on_rounded,
    ),
    CashcavalChange(
      "changelog-ai-reconcile-rows",
      "changelog-ai-reconcile-rows-description",
      Icons.troubleshoot_rounded,
    ),
    CashcavalChange(
      "changelog-import-choices",
      "changelog-import-choices-description",
      Icons.checklist_rounded,
    ),
    CashcavalChange(
      "changelog-gemini-busy",
      "changelog-gemini-busy-description",
      Icons.update_rounded,
    ),
    CashcavalChange(
      "changelog-openrouter",
      "changelog-openrouter-description",
      Icons.hub_rounded,
    ),
    CashcavalChange(
      "changelog-share-target",
      "changelog-share-target-description",
      Icons.share_rounded,
    ),
    CashcavalChange(
      "changelog-budget-history",
      "changelog-budget-history-description",
      Icons.history_rounded,
    ),
    CashcavalChange(
      "changelog-currency-label",
      "changelog-currency-label-description",
      Icons.local_atm_rounded,
    ),
    CashcavalChange(
      "changelog-device-sync",
      "changelog-device-sync-description",
      Icons.devices_rounded,
    ),
    CashcavalChange(
      "changelog-cancelled-pairs",
      "changelog-cancelled-pairs-description",
      Icons.swap_vert_rounded,
    ),
    CashcavalChange(
      "changelog-payment-currency",
      "changelog-payment-currency-description",
      Icons.currency_exchange_rounded,
    ),
    CashcavalChange(
      "changelog-repeating-receipts",
      "changelog-repeating-receipts-description",
      Icons.event_repeat_rounded,
    ),
    CashcavalChange(
      "changelog-fees",
      "changelog-fees-description",
      Icons.payments_rounded,
    ),
    CashcavalChange(
      "changelog-repeating-transfers",
      "changelog-repeating-transfers-description",
      Icons.schedule_send_rounded,
    ),
    CashcavalChange(
      "changelog-links-follow",
      "changelog-links-follow-description",
      Icons.link_rounded,
    ),
    CashcavalChange(
      "changelog-webdav",
      "changelog-webdav-description",
      Icons.dns_rounded,
    ),
    CashcavalChange(
      "changelog-files",
      "changelog-files-description",
      Icons.cloud_upload_rounded,
    ),
    CashcavalChange(
      "changelog-background-sync",
      "changelog-background-sync-description",
      Icons.cloud_sync_rounded,
    ),
    CashcavalChange(
      "changelog-account-currency",
      "changelog-account-currency-description",
      Icons.account_balance_wallet_rounded,
    ),
    CashcavalChange(
      "changelog-link-pickers",
      "changelog-link-pickers-description",
      Icons.manage_search_rounded,
    ),
    CashcavalChange(
      "changelog-rename-suggestions",
      "changelog-rename-suggestions-description",
      Icons.storefront_rounded,
    ),
    CashcavalChange(
      "changelog-slate-balance",
      "changelog-slate-balance-description",
      Icons.flag_rounded,
    ),
    CashcavalChange(
      "changelog-external-filters",
      "changelog-external-filters-description",
      Icons.filter_list_rounded,
    ),
    CashcavalChange(
      "changelog-bank-row-filter",
      "changelog-bank-row-filter-description",
      Icons.link_off_rounded,
    ),
    CashcavalChange(
      "changelog-linked-accounts",
      "changelog-linked-accounts-description",
      Icons.link_rounded,
    ),
    CashcavalChange(
      "changelog-items-on-page",
      "changelog-items-on-page-description",
      Icons.call_split_rounded,
    ),
    CashcavalChange(
      "changelog-send-notifications",
      "changelog-send-notifications-description",
      Icons.lock_outline_rounded,
    ),
    CashcavalChange(
      "changelog-ai-template-editor",
      "changelog-ai-template-editor-description",
      Icons.edit_note_rounded,
    ),
    CashcavalChange(
      "changelog-scan-automatic-fields",
      "changelog-scan-automatic-fields-description",
      Icons.document_scanner_rounded,
    ),
    CashcavalChange(
      "changelog-date-languages",
      "changelog-date-languages-description",
      Icons.translate_rounded,
    ),
  ]),
  CashcavalRelease("7.2.0", [
    CashcavalChange(
      "changelog-unusual-dates",
      "changelog-unusual-dates-description",
      Icons.calendar_month_rounded,
    ),
    CashcavalChange(
      "changelog-receipt-upload",
      "changelog-receipt-upload-description",
      Icons.cloud_upload_rounded,
    ),
    CashcavalChange(
      "changelog-repeat-until-goal",
      "changelog-repeat-until-goal-description",
      Icons.event_available_rounded,
    ),
    CashcavalChange(
      "changelog-guide-pictures",
      "changelog-guide-pictures-description",
      Icons.ads_click_rounded,
    ),
    CashcavalChange(
      "changelog-account-picker",
      "changelog-account-picker-description",
      Icons.account_balance_wallet_rounded,
    ),
    CashcavalChange(
      "changelog-new-labels",
      "changelog-new-labels-description",
      Icons.new_label_rounded,
    ),
    CashcavalChange(
      "changelog-scan-attachment",
      "changelog-scan-attachment-description",
      Icons.document_scanner_rounded,
    ),
    CashcavalChange(
      "changelog-label-line",
      "changelog-label-line-description",
      Icons.label_rounded,
    ),
    CashcavalChange(
      "changelog-home-external",
      "changelog-home-external-description",
      Icons.account_balance_rounded,
    ),
    CashcavalChange(
      "changelog-gemini-hide",
      "changelog-gemini-hide-description",
      Icons.visibility_off_rounded,
    ),
    CashcavalChange(
      "changelog-gemini-decisions",
      "changelog-gemini-decisions-description",
      Icons.rule_rounded,
    ),
    CashcavalChange(
      "changelog-date-order",
      "changelog-date-order-description",
      Icons.event_note_rounded,
    ),
    CashcavalChange(
      "changelog-receipt-screenshots",
      "changelog-receipt-screenshots-description",
      Icons.screenshot_rounded,
    ),
    CashcavalChange(
      "changelog-balance-lines",
      "changelog-balance-lines-description",
      Icons.playlist_add_check_rounded,
    ),
    CashcavalChange(
      "changelog-balance-card",
      "changelog-balance-card-description",
      Icons.balance_rounded,
    ),
    CashcavalChange(
      "changelog-external-delete",
      "changelog-external-delete-description",
      Icons.delete_sweep_rounded,
    ),
    CashcavalChange(
      "changelog-external-insert",
      "changelog-external-insert-description",
      Icons.playlist_add_rounded,
    ),
    CashcavalChange(
      "changelog-clean-slate",
      "changelog-clean-slate-description",
      Icons.flag_rounded,
    ),
    CashcavalChange(
      "changelog-rename-words",
      "changelog-rename-words-description",
      Icons.drive_file_rename_outline_rounded,
    ),
    CashcavalChange(
      "changelog-scan-screens",
      "changelog-scan-screens-description",
      Icons.account_tree_rounded,
    ),
    CashcavalChange(
      "changelog-scan-preview",
      "changelog-scan-preview-description",
      Icons.fact_check_rounded,
    ),
    CashcavalChange(
      "changelog-link-pending",
      "changelog-link-pending-description",
      Icons.credit_score_rounded,
    ),
    CashcavalChange(
      "changelog-link-icon",
      "changelog-link-icon-description",
      Icons.link_rounded,
    ),
    CashcavalChange(
      "changelog-search",
      "changelog-search-description",
      Icons.search_rounded,
    ),
    CashcavalChange(
      "changelog-settings-search",
      "changelog-settings-search-description",
      Icons.manage_search_rounded,
    ),
  ]),
  CashcavalRelease("7.1.1", [
    CashcavalChange(
      "changelog-scan-retry",
      "changelog-scan-retry-description",
      Icons.replay_rounded,
    ),
    CashcavalChange(
      "changelog-gemini-models",
      "changelog-gemini-models-description",
      Icons.auto_awesome_rounded,
    ),
    CashcavalChange(
      "changelog-auto-rates",
      "changelog-auto-rates-description",
      Icons.published_with_changes_rounded,
    ),
    CashcavalChange(
      "changelog-auto-restart",
      "changelog-auto-restart-description",
      Icons.restart_alt_rounded,
    ),
    CashcavalChange(
      "changelog-notification-payments",
      "changelog-notification-payments-description",
      Icons.notifications_active_rounded,
    ),
    CashcavalChange(
      "changelog-review-go-to",
      "changelog-review-go-to-description",
      Icons.fact_check_rounded,
    ),
    CashcavalChange(
      "changelog-repeat-day",
      "changelog-repeat-day-description",
      Icons.event_repeat_rounded,
    ),
    CashcavalChange(
      "changelog-item-categories",
      "changelog-item-categories-description",
      Icons.category_rounded,
    ),
    CashcavalChange(
      "changelog-kept-totals",
      "changelog-kept-totals-description",
      Icons.receipt_long_rounded,
    ),
  ]),
];

/// The release that [cashcavalChanges] goes up to.
const String cashewComparisonVersion = "7.1.0";

/// Cashcaval up to [cashewComparisonVersion] compared with Cashew 6.8.4: what it adds and
/// changes, then what Cashcaval leaves out.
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

/// The changelog sheet: Cashcaval's version line, then one section per version, newest first.
/// The changes of the next version come first, when there are any. The last section compares
/// Cashcaval up to [cashewComparisonVersion] with Cashew 6.8.4.
class CashcavalChangelogSheet extends StatelessWidget {
  const CashcavalChangelogSheet({
    this.nextChanges = nextVersionChanges,
    this.releases = cashcavalReleases,
    this.changes = cashcavalChanges,
    super.key,
  });
  final List<CashcavalChange> nextChanges;
  final List<CashcavalRelease> releases;
  final List<CashcavalChange> changes;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "changelog".tr(),
      subtitle: getVersionString(),
      showCloseButton: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (nextChanges.isNotEmpty)
            _ChangelogSection(
              title: "changelog-next-version".tr(),
              changes: nextChanges,
            ),
          for (CashcavalRelease release in releases)
            _ChangelogSection(title: release.version, changes: release.changes),
          _ChangelogSection(
            title: "changelog-version-and-earlier".tr(
              namedArgs: {"version": cashewComparisonVersion},
            ),
            subtitle: "changelog-compared-with-cashew".tr(),
            changes: changes,
          ),
        ],
      ),
    );
  }
}

/// One version of the changelog: its title, an optional line under it, then one card per
/// entry in [changes].
class _ChangelogSection extends StatelessWidget {
  const _ChangelogSection({
    required this.title,
    required this.changes,
    this.subtitle,
  });
  final String title;
  final String? subtitle;
  final List<CashcavalChange> changes;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 10, bottom: 5),
          child: TextFont(
            text: title,
            fontSize: 25,
            maxLines: 3,
            fontWeight: FontWeight.bold,
          ),
        ),
        if (subtitle != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 5),
            child: TextFont(
              text: subtitle!,
              fontSize: 16,
              maxLines: 3,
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
    );
  }
}
