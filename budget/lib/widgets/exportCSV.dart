import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/statusBox.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:budget/widgets/util/showDatePicker.dart';
import 'package:drift/drift.dart' hide Column, Table;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:csv/csv.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:provider/provider.dart';
import 'package:budget/struct/compositeExport.dart';
import 'package:budget/struct/compositeTransactions.dart' show AllComposites, loadAllComposites;

Future saveCSV(
    {required BuildContext boxContext,
    required String csv,
    required String fileName,
    required UserFolder? folder}) async {
  return await saveFile(
    boxContext: boxContext,
    dataStore: null,
    dataString: csv,
    fileName: fileName,
    successMessage: "csv-saved-success".tr(),
    errorMessage: "error-exporting".tr(),
    folder: folder,
  );
}

// Returns the value of each column for a transaction.
Map<String, String> _csvRow(
  TransactionWithCategory row, {
  required AllComposites composites,
  required Map<String, String> categoryNames,
  required Map<String, String> driveFileIds,
}) =>
    {
      "account": row.wallet?.name ?? "",
      "amount": row.transaction.amount.toString(),
      "currency": (row.wallet?.currency ?? "").allCaps,
      "title": row.transaction.name,
      "note": withDriveLinks(row.transaction.note, driveFileIds),
      "date": row.transaction.dateCreated.toString(),
      "income": row.transaction.income.toString(),
      "type": row.transaction.type.toString(),
      "category name": row.category.name,
      "subcategory name": row.subCategory?.name ?? "",
      "color": row.category.colour ?? "",
      "icon": row.category.iconName ?? "",
      "emoji": row.category.emojiIconName ?? "",
      "budget": row.budget?.name ?? "",
      "objective": row.objective?.name ?? "",
      // Cashcaval's fixed rate, filled only where set.
      ...fixedRateCsvValues(row.transaction),
      // Cashcaval's original amount, filled for a transaction in another currency.
      ...transactionCurrencyCsvValues(row.transaction),
      // Cashcaval's composite columns, filled for items and legs.
      for (MapEntry<String, String> column in compositeCsvValues(
              row.transaction, composites,
              categoryNames: categoryNames)
          .entries)
        column.key: withDriveLinks(column.value, driveFileIds),
      // Cashcaval's link columns: the row's id, and the id of the row it gives money back for.
      ...linkCsvValues(row.transaction),
    };

// Returns the transactions as a CSV file, with the names of the columns in its first line. Each line is encoded on its
// own, so only the file itself grows with the number of transactions.
BytesBuilder transactionsCsv(
  List<TransactionWithCategory> transactions, {
  required AllComposites composites,
  required Map<String, String> categoryNames,
  required Map<String, String> driveFileIds,
}) {
  CsvEncoder encoder = Csv().encoder;
  BytesBuilder file = BytesBuilder();
  for (TransactionWithCategory transaction in transactions) {
    Map<String, String> row = _csvRow(
      transaction,
      composites: composites,
      categoryNames: categoryNames,
      driveFileIds: driveFileIds,
    );
    if (file.isEmpty) file.add(utf8.encode(encoder.convert([row.keys.toList()])));
    file.add(utf8.encode(encoder.lineDelimiter + encoder.convert([row.values.toList()])));
  }
  return file;
}

String cleanFileNameString(String inputString) {
  final invalidChars = [
    ' ',
    '\\',
    '/',
    '?',
    '%',
    '*',
    ':',
    '|',
    '"',
    '<',
    '>',
    '.'
  ];

  for (var char in invalidChars) {
    inputString = inputString.replaceAll(char, '-');
  }

  // Trim any leading or trailing hyphens
  inputString = inputString.trim().replaceAll(RegExp('^-+|-+\$'), '');

  return inputString;
}

class ExportCSV extends StatelessWidget {
  const ExportCSV({super.key});

  Future exportCSV({
    required BuildContext boxContext,
    required DateTimeRange? dateTimeRange,
    required List<String>? selectedWalletPks,
    required UserFolder? folder,
  }) async {
    await openLoadingPopupTryCatch(() async {
      List<TransactionWithCategory> transactions = await database
          .getAllTransactionsWithCategoryWalletBudgetObjectiveSubCategory(
        (tbl) =>
            database.onlyShowBasedOnWalletFks(tbl, selectedWalletPks) &
            tbl.paid.equals(true) &
            database.onlyShowBasedOnTimeRange(
              tbl,
              dateTimeRange?.start,
              dateTimeRange?.end,
              null,
            ),
      );
      if (transactions.length <= 0) {
        openSnackbar(SnackbarMessage(
          title: "no-transactions-within-time-range".tr().capitalizeFirstofEach,
          icon: appStateSettings["outlinedIcons"]
              ? Icons.warning_outlined
              : Icons.warning_rounded,
        ));
        return;
      }
      AllComposites composites = await loadAllComposites(database);
      // Cashcaval: other apps can open the files in Google Drive, and none that only Cashcaval's links name.
      Map<String, String> driveFileIds = {
        for (NamedFile file in await database.select(database.namedFiles).get())
          if (file.driveFileId != null) file.filePk: file.driveFileId!,
      };
      Map<String, String> categoryNames = {
        for (TransactionCategory category
            in await database.select(database.categories).get())
          category.categoryPk: category.name,
      };
      BytesBuilder csv = transactionsCsv(
        transactions,
        composites: composites,
        categoryNames: categoryNames,
        driveFileIds: driveFileIds,
      );

      String fileName;
      if (dateTimeRange != null) {
        fileName = "cashcaval-" +
            (DateTime.now().millisecondsSinceEpoch).toString() +
            "-" +
            dateTimeRange.start.year.toString() +
            "-" +
            dateTimeRange.start.month.toString() +
            "-" +
            dateTimeRange.start.day.toString() +
            "-to-" +
            dateTimeRange.end.year.toString() +
            "-" +
            dateTimeRange.end.month.toString() +
            "-" +
            dateTimeRange.end.day.toString() +
            ".csv";
      } else {
        fileName =
            "cashcaval-" + cleanFileNameString(DateTime.now().toString()) + ".csv";
      }

      await saveFile(
        boxContext: boxContext,
        dataStore: csv.takeBytes(),
        dataString: null,
        fileName: fileName,
        successMessage: "csv-saved-success".tr(),
        errorMessage: "error-exporting".tr(),
        folder: folder,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Builder(builder: (boxContext) {
      return SettingsContainer(
        onTap: () async {
          await openBottomSheet(
            context,
            fullSnap: true,
            PopupFramework(
              title: "export-csv".tr(),
              hasPadding: false,
              child: ExportCSVPopup(
                exportCSV: exportCSV,
                boxContext: boxContext,
              ),
            ),
          );
        },
        title: "export-csv".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.file_present_outlined
            : Icons.file_present_rounded,
      );
    });
  }
}

class ExportCSVPopup extends StatefulWidget {
  const ExportCSVPopup(
      {required this.exportCSV, required this.boxContext, super.key});
  final Function({
    required BuildContext boxContext,
    required DateTimeRange? dateTimeRange,
    required List<String>? selectedWalletPks,
    required UserFolder? folder,
  }) exportCSV;
  final BuildContext boxContext;

  @override
  State<ExportCSVPopup> createState() => _ExportCSVPopupState();
}

class _ExportCSVPopupState extends State<ExportCSVPopup> {
  List<String>? selectedWallets;
  final FolderChoice folder = FolderChoice();

  @override
  void dispose() {
    folder.dispose();
    super.dispose();
  }

  @override
  void initState() {
    selectedWallets = sharedPreferences.getStringList("exportCSVWalletList");
    if (selectedWallets?.isEmpty == true) selectedWallets = null;
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (appStateSettings["showExtraInfoText"] != false)
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 15),
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              child: StatusBox(
                title: "export-csv-warning".tr(),
                description: "export-csv-warning-description".tr(),
                color: Colors.orange,
                padding: EdgeInsetsDirectional.zero,
                smallIcon: appStateSettings["outlinedIcons"]
                    ? Icons.warning_outlined
                    : Icons.warning_rounded,
              ),
            ),
          ),
        WalletChipSelector(
          expand:
              Provider.of<AllWallets>(context, listen: false).list.length > 1,
          onSelected: (selected) {
            selectedWallets = selected;
            sharedPreferences.setStringList(
                "exportCSVWalletList", selected ?? []);
          },
          initiallySelectedWalletFks: selectedWallets,
        ),
        PopupPadding(child: FolderField(choice: folder)),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButtonStacked(
                  text: "all-time".tr().capitalizeFirstofEach,
                  iconData: appStateSettings["outlinedIcons"]
                      ? Icons.calendar_month_outlined
                      : Icons.calendar_month_rounded,
                  onTap: () async {
                    UserFolder? folder = this.folder.value;
                    popRoute(context);
                    await widget.exportCSV(
                      boxContext: widget.boxContext,
                      dateTimeRange: null,
                      selectedWalletPks: selectedWallets,
                      folder: folder,
                    );
                  },
                ),
              ),
              SizedBox(width: 15),
              Expanded(
                child: OutlinedButtonStacked(
                  text: "date-range".tr().capitalizeFirstofEach,
                  iconData: appStateSettings["outlinedIcons"]
                      ? Icons.date_range_outlined
                      : Icons.date_range_rounded,
                  onTap: () async {
                    UserFolder? folder = this.folder.value;
                    popRoute(context);
                    DateTimeRangeOrAllTime? dateRange =
                        await showCustomDateRangePicker(
                      context,
                      null,
                      initialEntryMode: DatePickerEntryMode.calendarOnly,
                      allTimeButton: false,
                    );
                    if (dateRange.dateTimeRange == null) {
                      openSnackbar(
                        SnackbarMessage(
                          icon: appStateSettings["outlinedIcons"]
                              ? Icons.event_busy_outlined
                              : Icons.event_busy_rounded,
                          title: "date-not-selected".tr(),
                        ),
                      );
                    } else {
                      await widget.exportCSV(
                        boxContext: widget.boxContext,
                        dateTimeRange: dateRange.dateTimeRange,
                        selectedWalletPks: selectedWallets,
                        folder: folder,
                      );
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
