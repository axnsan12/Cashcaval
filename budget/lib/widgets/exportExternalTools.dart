import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/navBarIconsData.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Exports the names of accounts, categories, budgets and loans as JSON, for
// automation apps and other tools that send transactions to Cashcaval. No
// transactions or amounts are exported.

/// Identifies the file; bump [externalToolsFormatVersion] when the shape
/// changes in a way readers must know about.
const String externalToolsFormat = "cashcaval-external-tools";
const int externalToolsFormatVersion = 1;

class ExternalToolsAccount {
  const ExternalToolsAccount({required this.name, this.currency});
  final String name;
  final String? currency;
}

class ExternalToolsCategory {
  const ExternalToolsCategory({
    required this.name,
    required this.income,
    this.subcategories = const [],
  });
  final String name;
  final bool income;
  final List<String> subcategories;
}

/// The names the export can include.
class ExternalToolsData {
  const ExternalToolsData({
    this.accounts = const [],
    this.categories = const [],
    this.budgets = const [],
    this.loans = const [],
  });
  final List<ExternalToolsAccount> accounts;
  final List<ExternalToolsCategory> categories;
  final List<String> budgets;
  final List<String> loans;
}

/// Which lists the export includes.
class ExternalToolsExportOptions {
  const ExternalToolsExportOptions({
    this.accounts = false,
    this.categories = false,
    this.budgets = false,
    this.loans = false,
  });
  final bool accounts;
  final bool categories;
  final bool budgets;
  final bool loans;

  bool get any => accounts || categories || budgets || loans;

  ExternalToolsExportOptions copyWith({
    bool? accounts,
    bool? categories,
    bool? budgets,
    bool? loans,
  }) {
    return ExternalToolsExportOptions(
      accounts: accounts ?? this.accounts,
      categories: categories ?? this.categories,
      budgets: budgets ?? this.budgets,
      loans: loans ?? this.loans,
    );
  }
}

/// Loads the names from [db]. Archived items are left out, and so are
/// budgets that transactions cannot be added to (automatic budgets).
Future<ExternalToolsData> loadExternalToolsData(FinanceDatabase db) async {
  List<TransactionWallet> wallets = await db.getAllWallets();
  List<TransactionCategory> categories = await db.getAllCategories(
    includeSubCategories: true,
  );
  List<Budget> budgets = await db.getAllBudgets();
  List<Objective> loans = await db.getAllObjectives(
    objectiveType: ObjectiveType.loan,
    isArchived: false,
  );
  List<TransactionCategory> active = categories
      .where((category) => category.archived == false)
      .toList();
  return ExternalToolsData(
    accounts: [
      for (TransactionWallet wallet in wallets)
        if (wallet.archived == false)
          ExternalToolsAccount(
            name: wallet.name,
            currency: wallet.currency?.toUpperCase(),
          ),
    ],
    categories: [
      for (TransactionCategory category in active)
        if (category.mainCategoryPk == null)
          ExternalToolsCategory(
            name: category.name,
            income: category.income,
            subcategories: [
              for (TransactionCategory sub in active)
                if (sub.mainCategoryPk == category.categoryPk) sub.name,
            ],
          ),
    ],
    budgets: [
      for (Budget budget in budgets)
        if (budget.archived == false &&
            (budget.addedTransactionsOnly || budget.sharedKey != null))
          budget.name,
    ],
    loans: [for (Objective loan in loans) loan.name],
  );
}

/// Builds the export document. Only the lists switched on in [options]
/// appear.
Map<String, dynamic> buildExternalToolsExport(
  ExternalToolsData data,
  ExternalToolsExportOptions options, {
  required String appVersion,
  required DateTime exportedAt,
}) {
  return {
    "format": externalToolsFormat,
    "formatVersion": externalToolsFormatVersion,
    "app": globalAppName,
    "appVersion": appVersion,
    "exportedAt": exportedAt.toUtc().toIso8601String(),
    if (options.accounts)
      "accounts": [
        for (ExternalToolsAccount account in data.accounts)
          {"name": account.name, "currency": account.currency},
      ],
    if (options.categories)
      "categories": [
        for (ExternalToolsCategory category in data.categories)
          {
            "name": category.name,
            "type": category.income ? "income" : "expense",
            "subcategories": category.subcategories,
          },
      ],
    if (options.budgets)
      "budgets": [
        for (String budget in data.budgets) {"name": budget},
      ],
    if (options.loans)
      "loans": [
        for (String loan in data.loans) {"name": loan},
      ],
  };
}

String encodeExternalToolsExport(Map<String, dynamic> document) =>
    JsonEncoder.withIndent("  ").convert(document);

String _namesPreview(List<String> names) =>
    names.isEmpty ? "none".tr() : names.join(", ");

/// Lists the category names, each followed by its subcategories in brackets.
String categoriesPreview(List<ExternalToolsCategory> categories) {
  return _namesPreview([
    for (ExternalToolsCategory category in categories)
      category.subcategories.isEmpty
          ? category.name
          : category.name + ": [" + category.subcategories.join(", ") + "]",
  ]);
}

/// The Import & Export row that opens [ExportExternalToolsSheet].
class ExportExternalToolsSetting extends StatelessWidget {
  const ExportExternalToolsSetting({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsContainer(
      title: "export-for-external-tools".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.integration_instructions_outlined
          : Icons.integration_instructions_rounded,
      onTap: () async {
        ExternalToolsData data = await loadExternalToolsData(database);
        await openBottomSheet(
          context,
          fullSnap: true,
          ExportExternalToolsSheet(
            data: data,
            onExport: (boxContext, options, folder) =>
                saveExternalToolsExport(boxContext, data, options, folder),
          ),
        );
      },
    );
  }
}

/// Writes the export through the same save path as Export CSV.
Future<bool> saveExternalToolsExport(
  BuildContext boxContext,
  ExternalToolsData data,
  ExternalToolsExportOptions options,
  UserFolder? folder,
) async {
  DateTime now = DateTime.now();
  String json = encodeExternalToolsExport(
    buildExternalToolsExport(
      data,
      options,
      appVersion: packageInfoGlobal == null
          ? ""
          : packageInfoGlobal!.version + "+" + packageInfoGlobal!.buildNumber,
      exportedAt: now,
    ),
  );
  return saveFile(
    boxContext: boxContext,
    dataStore: null,
    dataString: json,
    fileName: "cashcaval-names-" + cleanFileNameString(now.toString()) + ".json",
    successMessage: "file-saved-success".tr(),
    errorMessage: "error-exporting".tr(),
    folder: folder,
  );
}

/// Chooses which names to export, with a preview of each list, and exports
/// them through [onExport]. The sheet closes after a successful export.
class ExportExternalToolsSheet extends StatefulWidget {
  const ExportExternalToolsSheet({
    required this.data,
    required this.onExport,
    super.key,
  });
  final ExternalToolsData data;
  final Future<bool> Function(
    BuildContext boxContext,
    ExternalToolsExportOptions options,
    UserFolder? folder,
  )
  onExport;

  @override
  State<ExportExternalToolsSheet> createState() =>
      _ExportExternalToolsSheetState();
}

class _ExportExternalToolsSheetState extends State<ExportExternalToolsSheet> {
  ExternalToolsExportOptions options = ExternalToolsExportOptions();
  final FolderChoice folder = FolderChoice();

  @override
  void dispose() {
    folder.dispose();
    super.dispose();
  }

  Widget nameListRow({
    required String title,
    required String preview,
    required IconData icon,
    required bool value,
    required ValueChanged<bool> onChanged,
    VoidCallback? onInfo,
  }) {
    return SettingsContainer(
      key: ValueKey(title),
      title: title,
      icon: icon,
      onTap: () => onChanged(!value),
      descriptionWidget: Padding(
        padding: const EdgeInsetsDirectional.only(top: 3),
        child: TextFont(
          text: preview,
          fontSize: 14,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      afterWidget: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onInfo != null)
            IconButton(
              key: ValueKey(title + "-info"),
              onPressed: onInfo,
              icon: Icon(
                appStateSettings["outlinedIcons"]
                    ? Icons.info_outlined
                    : Icons.info_outline_rounded,
              ),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 5),
            child: PlatformSwitch(value: value, onTap: () => onChanged(!value)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ExternalToolsData data = widget.data;
    return PopupFramework(
      title: "export-configuration".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            margin: const EdgeInsetsDirectional.only(bottom: 10),
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 17,
              vertical: 13,
            ),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.secondaryContainer
                  .withValues(alpha: 0.5),
              borderRadius: BorderRadiusDirectional.circular(15),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      appStateSettings["outlinedIcons"]
                          ? Icons.info_outlined
                          : Icons.info_outline_rounded,
                    ),
                    SizedBox(width: 8),
                    TextFont(
                      text: "about".tr(),
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ],
                ),
                SizedBox(height: 5),
                TextFont(
                  text: "export-for-external-tools-about".tr(),
                  fontSize: 15,
                  maxLines: 10,
                ),
              ],
            ),
          ),
          nameListRow(
            title: "account-names".tr(),
            preview: _namesPreview([
              for (ExternalToolsAccount account in data.accounts) account.name,
            ]),
            icon: navBarIconsData["accountDetails"]!.iconData,
            value: options.accounts,
            onChanged: (value) =>
                setState(() => options = options.copyWith(accounts: value)),
          ),
          nameListRow(
            title: "category-names".tr(),
            preview: categoriesPreview(data.categories),
            icon: navBarIconsData["categoriesDetails"]!.iconData,
            value: options.categories,
            onChanged: (value) =>
                setState(() => options = options.copyWith(categories: value)),
          ),
          nameListRow(
            title: "budget-names".tr(),
            preview: _namesPreview(data.budgets),
            icon: navBarIconsData["budgetDetails"]!.iconData,
            value: options.budgets,
            onChanged: (value) =>
                setState(() => options = options.copyWith(budgets: value)),
            onInfo: () => openPopup(
              context,
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.info_outlined
                  : Icons.info_outline_rounded,
              title: "budget-names".tr(),
              description: "budget-names-info".tr(),
              onSubmitLabel: "ok".tr(),
              onSubmit: () => popRoute(context),
            ),
          ),
          nameListRow(
            title: "loan-names".tr(),
            preview: _namesPreview(data.loans),
            icon: navBarIconsData["loans"]!.iconData,
            value: options.loans,
            onChanged: (value) =>
                setState(() => options = options.copyWith(loans: value)),
          ),
          SizedBox(height: 10),
          FolderField(choice: folder),
          Builder(
            builder: (boxContext) => Opacity(
              opacity: options.any ? 1 : 0.5,
              child: Button(
                label: "export".tr(),
                expandedLayout: true,
                onTap: () async {
                  if (options.any == false) return;
                  bool saved = await widget.onExport(boxContext, options, folder.value);
                  if (saved && context.mounted) popRoute(context);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
