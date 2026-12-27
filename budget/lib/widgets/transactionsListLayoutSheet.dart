import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/transactionsListPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/defaultPreferences.dart' show labelLineLayoutType;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Opens the list layout sheet as a settings row.
class TransactionsListLayoutSetting extends StatelessWidget {
  const TransactionsListLayoutSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "list-layout".tr(),
      description: "list-layout-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.view_agenda_outlined
          : Icons.view_agenda_rounded,
      onTap: () => openTransactionsListLayoutSheet(context),
    );
  }
}

Future<void> openTransactionsListLayoutSheet(BuildContext context) async {
  await openBottomSheet(
    context,
    PopupFramework(
      title: "list-layout".tr(),
      hasPadding: false,
      child: TransactionsListLayoutSheet(),
    ),
  );
}

/// Chooses how transaction rows look: the layout, with a preview of each, and
/// what a row shows.
class TransactionsListLayoutSheet extends StatefulWidget {
  const TransactionsListLayoutSheet({super.key});

  @override
  State<TransactionsListLayoutSheet> createState() =>
      _TransactionsListLayoutSheetState();
}

class _TransactionsListLayoutSheetState
    extends State<TransactionsListLayoutSheet> {
  TransactionCategory? previewCategory;

  @override
  void initState() {
    super.initState();
    Future.delayed(Duration.zero, () async {
      // Leaves out the category of transfers, which is among the first ones when it has any.
      TransactionCategory? category = (await database.getAllCategories(limit: 2))
          .where((c) => c.categoryPk != "0")
          .firstOrNull;
      if (mounted && category != null)
        setState(() {
          previewCategory = category;
        });
    });
  }

  // The layout with a label line shows a note as an icon only. Its preview leaves the note out, so the
  // example labels fit a narrow screen.
  Transaction previewTransaction(int layoutType) {
    return Transaction(
      transactionPk: "-1",
      name: "example-transaction".tr(),
      amount: -12,
      note: layoutType == labelLineLayoutType ? "" : "example-note".tr(),
      categoryFk: previewCategory?.categoryPk ?? "-1",
      subCategoryFk: exampleSubCategory.categoryPk,
      walletFk: appStateSettings["selectedWalletPk"] ?? "0",
      dateCreated: DateTime.now(),
      income: false,
      paid: true,
      skipPaid: false,
    );
  }

  // Has an icon of its own, so the previews show what Subcategory Icon changes.
  TransactionCategory get exampleSubCategory => TransactionCategory(
        categoryPk: "-2",
        name: "example-subcategory".tr(),
        colour: "0xFFFFA726",
        iconName: "cookies.png",
        dateCreated: DateTime(2000),
        order: 0,
        income: false,
        archived: false,
        mainCategoryPk: previewCategory?.categoryPk ?? "-1",
      );

  int get selectedLayoutType =>
      appStateSettings["transactionEntryLayoutType"] ?? 0;

  // Gives the previews two tags and a person of their own, without the database. The first tag has an icon, so the
  // preview shows what Tag Icons changes.
  Widget withExampleLabels(Widget child) {
    Tag exampleTag(String nameKey, String colour, {String? iconName}) => Tag(
          tagPk: nameKey,
          name: nameKey.tr(),
          colour: colour,
          iconName: iconName,
          dateCreated: DateTime(2000),
          order: 0,
          archived: false,
        );
    List<Tag> tags = [
      exampleTag("example-tag-home", "0xFF42A5F5", iconName: "house.png"),
      exampleTag("example-tag-gift", "0xFFEC407A"),
    ];
    Person person = Person(
      personPk: "-1",
      name: "Ana",
      colour: "0xFF66BB6A",
      dateCreated: DateTime(2000),
      order: 0,
      archived: false,
    );
    return MultiProvider(
      providers: [
        Provider<AllTags>.value(
            value: AllTags(list: tags, byTransactionPk: {"-1": tags})),
        Provider<AllPeople>.value(
            value: AllPeople(list: [person], byTransactionPk: {
          "-1": [person]
        })),
      ],
      child: child,
    );
  }

  Widget layoutCard(int layoutType) {
    bool selected = selectedLayoutType == layoutType;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      child: Tappable(
        color: Colors.transparent,
        borderRadius: 15,
        onTap: () async {
          await updateSettings("transactionEntryLayoutType", layoutType,
              updateGlobalState: true);
          setState(() {});
        },
        child: AnimatedContainer(
          duration: Duration(milliseconds: 250),
          padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(15),
            color: selected
                ? Theme.of(context).colorScheme.secondaryContainer
                : Colors.transparent,
            border: Border.all(
              width: 2,
              color: selected
                  ? Theme.of(context).colorScheme.primary.withOpacity(0.6)
                  : getColor(context, "lightDarkAccentHeavy"),
            ),
          ),
          child: IgnorePointer(
            child: TransactionEntry(
              key: ValueKey(layoutType.toString() +
                  (previewCategory?.categoryPk ?? "")),
              useHorizontalPaddingConstrained: false,
              customPadding: EdgeInsetsDirectional.symmetric(horizontal: 6),
              containerColor: Colors.transparent,
              openPage: Container(),
              category: previewCategory ?? previewPlaceholderCategory(),
              subCategory: exampleSubCategory,
              transaction: previewTransaction(layoutType),
              layoutTypeOverride: layoutType,
            ),
          ),
        ),
      ),
    );
  }

  Widget settingSwitch(
      String key, String title, String description, IconData icon,
      {bool defaultValue = true, VoidCallback? onChanged}) {
    return SettingsContainerSwitch(
      title: title.tr(),
      description: description.tr(),
      initialValue: (appStateSettings[key] ?? defaultValue) == true,
      onSwitched: (value) async {
        onChanged?.call();
        await updateSettings(key, value, updateGlobalState: true);
        setState(() {});
      },
      icon: icon,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        withExampleLabels(
          Column(
            children: [
              layoutCard(0),
              layoutCard(1),
              layoutCard(labelLineLayoutType),
            ],
          ),
        ),
        SizedBox(height: 8),
        SettingsContainer(
          title: "transaction-actions".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.touch_app_outlined
              : Icons.touch_app_rounded,
          afterWidget: IgnorePointer(
            child: Tappable(
              color: Theme.of(context).colorScheme.secondaryContainer,
              borderRadius: 10,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 16, vertical: 10),
                child: TextFont(
                  text: transactionActionTypeLabel(
                      appStateSettings["transactionActionType"]),
                  fontSize: 14,
                ),
              ),
            ),
          ),
          onTap: () async {
            await openTransactionActionsSheet(context);
            if (mounted) setState(() {});
          },
        ),
        NetSpendingDayTotalSetting(),
        ShowAccountLabelSettingToggle(),
        settingSwitch(
          "transactionEntryShowTagIcon",
          "tag-icons",
          "tag-icons-description",
          appStateSettings["outlinedIcons"]
              ? Icons.image_outlined
              : Icons.image_rounded,
        ),
        AnimatedExpanded(
          expand: selectedLayoutType == labelLineLayoutType,
          child: settingSwitch(
            "transactionEntryShowPeople",
            "show-people",
            "show-people-description",
            appStateSettings["outlinedIcons"]
                ? Icons.people_outlined
                : Icons.people_rounded,
          ),
        ),
        settingSwitch(
          "transactionEntryShowObjectivePercentage",
          "goal-progress",
          "goal-progress-description",
          appStateSettings["outlinedIcons"]
              ? Icons.battery_5_bar_outlined
              : Icons.battery_5_bar_rounded,
        ),
        settingSwitch(
          "useSubcategoryIcon",
          "subcategory-icon",
          "subcategory-icon-description",
          appStateSettings["outlinedIcons"]
              ? Icons.pie_chart_outline_outlined
              : Icons.pie_chart_rounded,
          defaultValue: false,
        ),
        settingSwitch(
          "transactionEntryShowTime",
          "transaction-time",
          "transaction-time-description",
          appStateSettings["outlinedIcons"]
              ? Icons.schedule_outlined
              : Icons.schedule_rounded,
        ),
        // The setting becomes every composite's state, so it drops the ones toggled by hand.
        settingSwitch(
          "compositeItemsExpanded",
          "expand-receipt-items",
          "expand-receipt-items-description",
          appStateSettings["outlinedIcons"]
              ? Icons.receipt_long_outlined
              : Icons.receipt_long_rounded,
          defaultValue: false,
          onChanged: () => globalExpandedComposites.value = {},
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 10, bottom: 4),
          child: Center(
            child: TextFont(
              text: "related-settings".tr(),
              fontSize: 13,
              textColor: getColor(context, "textLight"),
            ),
          ),
        ),
        SettingsContainer(
          title: "balance-correction-transactions".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.swap_horiz_outlined
              : Icons.swap_horiz_rounded,
          onTap: () {
            popRoute(context);
            openBalanceCorrectionCategory(context);
          },
        ),
        NumberFormattingSetting(),
        SizedBox(height: 10),
      ],
    );
  }
}

/// Returns a category for previews: a plain circle without an icon. A preview
/// that draws it needs no database lookup.
TransactionCategory previewPlaceholderCategory() {
  return TransactionCategory(
    categoryPk: "-1",
    name: "",
    dateCreated: DateTime(2000),
    order: 0,
    income: false,
    archived: false,
  );
}

/// Returns the name of a transactionActionType value.
String transactionActionTypeLabel(dynamic actionType) {
  return actionType == 1 ? "expand-on-tap".tr() : "action-button".tr();
}

Future<void> openTransactionActionsSheet(BuildContext context) async {
  await openBottomSheet(
    context,
    PopupFramework(
      title: "transaction-actions".tr(),
      child: TransactionActionsSheet(),
    ),
  );
}

/// Chooses how rows offer their actions, with a preview card for each choice:
/// the action button beside the category icon, or rows that expand on tap. A
/// tap on a card writes transactionActionType and closes the sheet.
class TransactionActionsSheet extends StatefulWidget {
  const TransactionActionsSheet({super.key});

  @override
  State<TransactionActionsSheet> createState() =>
      _TransactionActionsSheetState();
}

class _TransactionActionsSheetState extends State<TransactionActionsSheet> {
  // Builds an unpaid repeating transaction, so both previews show its action.
  Transaction previewTransaction() {
    return Transaction(
      transactionPk: "-1",
      name: "example-transaction".tr(),
      amount: -12,
      note: "",
      categoryFk: "-1",
      walletFk: appStateSettings["selectedWalletPk"] ?? "0",
      dateCreated: DateTime.now(),
      income: false,
      paid: false,
      skipPaid: false,
      type: TransactionSpecialType.repetitive,
    );
  }

  // Shows the action button of each transaction type, so the first preview
  // names what the button marks.
  Widget typeIcons() {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 10),
      child: IgnorePointer(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (TransactionSpecialType type in TransactionSpecialType.values)
              TransactionEntryActionButton(
                padding: EdgeInsetsDirectional.symmetric(horizontal: 6),
                allowOpenIntoObjectiveLoanPage: false,
                transaction: previewTransaction().copyWith(
                  type: Value(type),
                  // Lent and borrowed transactions offer their action while
                  // paid.
                  paid: type == TransactionSpecialType.credit ||
                      type == TransactionSpecialType.debt,
                ),
                iconColor: Theme.of(context).colorScheme.secondary,
              ),
          ],
        ),
      ),
    );
  }

  Widget actionTypeCard(int actionType, String description,
      {Widget? aboveRow}) {
    bool selected =
        (appStateSettings["transactionActionType"] ?? 0) == actionType;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 5),
      child: Tappable(
        color: Colors.transparent,
        borderRadius: 15,
        onTap: () async {
          collapseAllExpandedTransactions();
          await updateSettings("transactionActionType", actionType,
              updateGlobalState: true);
          if (mounted) popRoute(context);
        },
        child: AnimatedContainer(
          duration: Duration(milliseconds: 250),
          padding: const EdgeInsetsDirectional.only(top: 12, bottom: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(15),
            color: selected
                ? Theme.of(context).colorScheme.secondaryContainer
                : Colors.transparent,
            border: Border.all(
              width: 2,
              color: selected
                  ? Theme.of(context)
                      .colorScheme
                      .primary
                      .withValues(alpha: 0.6)
                  : getColor(context, "lightDarkAccentHeavy"),
            ),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 16),
                child: TextFont(
                  text: description,
                  fontSize: 15,
                  maxLines: 4,
                  textAlign: TextAlign.center,
                ),
              ),
              if (aboveRow != null) aboveRow,
              SizedBox(height: 8),
              IgnorePointer(
                child: TransactionEntry(
                  key: ValueKey(actionType),
                  useHorizontalPaddingConstrained: false,
                  customPadding: EdgeInsetsDirectional.symmetric(horizontal: 6),
                  containerColor: Colors.transparent,
                  openPage: Container(),
                  category: previewPlaceholderCategory(),
                  transaction: previewTransaction(),
                  allowSelect: false,
                  actionTypeOverride: actionType,
                  expandedOverride: true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        actionTypeCard(
          0,
          "transaction-actions-button-description".tr(),
          aboveRow: typeIcons(),
        ),
        actionTypeCard(1, "transaction-actions-expand-description".tr()),
        SizedBox(height: 5),
      ],
    );
  }
}
