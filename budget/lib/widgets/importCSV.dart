import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/database/transferLinks.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/hashtags.dart' show findNoteWords;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/struct/csvDateFormat.dart';
import 'package:budget/struct/csvParsing.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/dateFormats.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/importCSVDateFormat.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/tableEntry.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/progressBar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:drift/drift.dart' hide Column, Table;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:csv/csv.dart';
import 'package:flutter_charset_detector/flutter_charset_detector.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:provider/provider.dart';
import 'package:http/http.dart' as http;
import 'package:budget/struct/compositeExport.dart';
// Cashcaval: the rename rules of a CSV import (RR-10).
import 'package:budget/struct/csvRenameRules.dart';
import 'package:budget/struct/renameRules.dart' show RenameRule;
import 'package:budget/widgets/importCSVRenameRules.dart';
import 'package:budget/widgets/importCSVNoteLabels.dart';
import 'package:budget/struct/storage/errorForLog.dart';

/// The answers of the popup shown before a CSV import.
enum CsvImportBackupChoice { cancel, proceed, backUpFirst }

/// Asks the user to back up before a CSV import, which cannot easily be
/// undone. With [offerBackUp], a third button makes a Data Recovery backup
/// first. Dismissing the popup counts as Cancel.
Future<CsvImportBackupChoice> askBackupBeforeCsvImport(
  BuildContext context, {
  bool offerBackUp = !kIsWeb,
}) async {
  dynamic result = await openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.warning_amber_outlined
        : Icons.warning_amber_rounded,
    title: "backup-before-import".tr(),
    description: "backup-before-import-description".tr(),
    onCancelLabel: "cancel".tr(),
    onCancel: () => popRoute(context, CsvImportBackupChoice.cancel),
    onSubmitLabel: "continue".tr(),
    onSubmit: () => popRoute(context, CsvImportBackupChoice.proceed),
    onExtraLabel2: offerBackUp ? "back-up-and-continue".tr() : null,
    onExtra2: () => popRoute(context, CsvImportBackupChoice.backUpFirst),
  );
  if (result is CsvImportBackupChoice) return result;
  return CsvImportBackupChoice.cancel;
}

/// Shows [askBackupBeforeCsvImport] and makes the Data Recovery backup when
/// the user asks for it. Returns whether the import goes ahead.
Future<bool> confirmBackupBeforeCsvImport(BuildContext context) async {
  CsvImportBackupChoice choice = await askBackupBeforeCsvImport(context);
  if (choice == CsvImportBackupChoice.cancel) return false;
  if (choice == CsvImportBackupChoice.backUpFirst) {
    dynamic backup = await openLoadingPopupTryCatch(
      () => createLocalBackup(),
      context: context,
    );
    if (backup == null) return false;
    openSnackbar(
      SnackbarMessage(
        title: "backup-created".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.check_circle_outline_outlined
            : Icons.check_circle_outline_rounded,
      ),
    );
  }
  return true;
}

class ImportCSV extends StatefulWidget {
  const ImportCSV({Key? key}) : super(key: key);

  @override
  State<ImportCSV> createState() => _ImportCSVState();
}

class _ImportCSVState extends State<ImportCSV> {
  _getHeaderIndex(List<String> headers, String header) {
    int index = 0;
    for (String headerEntry in headers) {
      if (header == headerEntry) {
        return index;
      }
      index++;
    }
    return -1;
  }

  Future<String?> _getCSVStringFromBackupFile() async {
    dynamic csvStringOut = await openLoadingPopupTryCatch(() async {
      PlatformFile? pickedFile = await FilePicker.pickFile(
        allowedExtensions: ['csv'],
        type: FileType.custom,
      );

      if (pickedFile != null) {
        String csvString;
        Uint8List fileBytes = await pickedFile.readAsBytes();
        if (kIsWeb) {
          csvString = utf8.decode(fileBytes);
        } else {
          DecodingResult decoded = await CharsetDetector.autoDecode(fileBytes);
          csvString = decoded.string;
        }
        // print(csvString);
        return csvString;
      } else {
        throw "no-file-selected".tr();
      }
    }, onError: (e) {
      print("Error opening CSV: " + errorForLog(e));
      openPopup(
        context,
        title: "csv-error".tr(),
        description: "consider-csv-template".tr() + "\n" + e.toString(),
        onCancelWithBoxContext: (BuildContext boxContext) async {
          await saveSampleCSV(boxContext: boxContext);
          popRoute(context);
        },
        onCancelLabel: "get-template".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.error_outlined
            : Icons.error_rounded,
        onSubmitLabel: "ok".tr(),
        onSubmit: () {
          popRoute(context);
        },
        barrierDismissible: false,
      );
    });
    if (csvStringOut is String) {
      return csvStringOut;
    }
    return null;
  }

  Future<void> _assignColumns(String csvString,
      {bool importFromSheets = false}) async {
    try {
      List<List<String>> fileContents = readCsvRows(csvString);
      int headersIndex = csvHeaderRowIndex(fileContents);
      List<String> headers = fileContents[headersIndex];
      int firstEntryIndex = csvFirstEntryRowIndex(fileContents, headersIndex);
      List<String> firstEntry = fileContents[firstEntryIndex];
      // Returns the values of column [index] in every row being imported.
      List<String> dateColumn(int index) => [
            if (index >= 0)
              for (List<String> row in fileContents.skip(firstEntryIndex))
                index < row.length ? row[index] : "",
          ];
      Map<String, Map<String, dynamic>> assignedColumns = {
        "date": {
          "displayName": "date",
          "headerValues": [
            "FormattedDate", //For the Google Sheet template
            "date",
            "date created",
            "dateCreated"
          ],
          "required": true,
          "setHeaderValue": "",
          "setHeaderIndex": -1,
        },
        "amount": {
          "displayName": "amount",
          "headerValues": ["amount"],
          "required": true,
          "setHeaderValue": "",
          "setHeaderIndex": -1,
        },
        "category": {
          "displayName": "category",
          "headerValues": ["category", "category name", "categoryName"],
          // "extraOptions": ["Use Smart Categories"],
          //This will be implemented later... in the future
          //Use title to determine category. If smart category entry not found, ask user to select which category when importing. Save these selections to that category.
          "required": true,
          "setHeaderValue": "",
          "setHeaderIndex": -1,
        },
        "name": {
          "displayName": "title",
          "headerValues": ["title", "name"],
          "required": false,
          "setHeaderValue": "",
          "setHeaderIndex": -1,
        },
        "note": {
          "displayName": "note",
          "headerValues": ["note"],
          "required": false,
          "setHeaderValue": "",
          "setHeaderIndex": -1,
        },
        "wallet": {
          "displayName": "account",
          "headerValues": ["wallet", "account", "accountName", "account name"],
          "required": true,
          "setHeaderValue": "",
          "setHeaderIndex": -1,
          "canSelectCurrentWallet": true,
        },
      };
      for (dynamic key in assignedColumns.keys) {
        String setHeaderValue = determineInitialValue(
            assignedColumns[key]!["headerValues"],
            headers,
            assignedColumns[key]!["required"],
            assignedColumns[key]!["canSelectCurrentWallet"]);
        assignedColumns[key]!["setHeaderValue"] = setHeaderValue;
        assignedColumns[key]!["setHeaderIndex"] =
            _getHeaderIndex(headers, setHeaderValue);
      }

      String locale = context.locale.toString();
      CsvDateFormatController dateFormatController = CsvDateFormatController(
        values: dateColumn(assignedColumns["date"]!["setHeaderIndex"]),
        preferDayFirst: prefersDayFirst(appStateSettings, locale),
        locale: locale,
      );
      // Cashcaval: the rename rules switch reads the Title column (RR-10).
      CsvRenameRulesController renameRules = CsvRenameRulesController(
          titles: dateColumn(assignedColumns["name"]!["setHeaderIndex"]))
        ..load(database);
      // Cashcaval: the notes switch reads the Notes column (TP-31).
      CsvNoteLabelsController noteLabels = CsvNoteLabelsController(
          notes: dateColumn(assignedColumns["note"]!["setHeaderIndex"]))
        ..load();

      // Skip assigning columns, if they used the template this will succeed
      if (importFromSheets) {
        try {
          await _importEntries(assignedColumns, "", fileContents,
              dateGuess: dateFormatController.guess, noPop: true);
          return;
        } catch (e) {
          openPopup(
            context,
            icon: appStateSettings["outlinedIcons"]
                ? Icons.warning_outlined
                : Icons.warning_rounded,
            title: "csv-error".tr(),
            description: "consider-csv-template".tr() + "\n" + e.toString(),
            onCancelWithBoxContext: (BuildContext boxContext) async {
              await importFromSheets
                  ? getGoogleSheetTemplate(context)
                  : saveSampleCSV(boxContext: boxContext);
              popRoute(context);
            },
            onCancelLabel: "get-template".tr(),
            onSubmit: () {
              popRoute(context);
            },
            onSubmitLabel: "ok".tr(),
          );
        }
      }

      Color containerColor = appStateSettings["materialYou"]
          ? dynamicPastel(
              context,
              Theme.of(context).colorScheme.secondaryContainer,
              amountDark: 0.2,
              amountLight: 0.35,
            )
          : getColor(context, "lightDarkAccentHeavyLight").withOpacity(0.6);
      openBottomSheet(
        context,
        fullSnap: true,
        PopupFramework(
          hasPadding: false,
          outsideExtraWidget: appStateSettings["showFAQAndHelpLink"] == true
              ? OutsideExtraWidgetIconButton(
                  iconData: appStateSettings["outlinedIcons"]
                      ? Icons.live_help_outlined
                      : Icons.live_help_rounded,
                  onPressed: () => openUrl(
                      "https://cashcaval.cvjd.me/faq.html#import-csv-data"),
                )
              : null,
          title: "assign-columns".tr(),
          subtitle: (fileContents.length - 1).toString() +
              " " +
              "transactions-in-the-csv".tr(),
          child: Column(
            children: [
              TableEntry(
                firstEntry: firstEntry,
                headers: headers,
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 18, vertical: 15),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.only(bottom: 5),
                      child: CsvDateFormatCard(
                        controller: dateFormatController,
                        color: containerColor,
                      ),
                    ),
                    for (dynamic key in assignedColumns.keys)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(bottom: 5),
                        child: Container(
                          padding: EdgeInsetsDirectional.symmetric(
                              vertical: 10, horizontal: 15),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadiusDirectional.circular(10),
                            color: containerColor,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  runAlignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    TextFont(
                                      text: assignedColumns[key]!["displayName"]
                                          .toString()
                                          .tr()
                                          .toString()
                                          .capitalizeFirst,
                                      fontSize: 15,
                                    ),
                                    SizedBox(width: 10),
                                    DropdownSelect(
                                      compact: true,
                                      initial: assignedColumns[key]![
                                          "setHeaderValue"],
                                      items: assignedColumns[key]![
                                                  "canSelectCurrentWallet"] ==
                                              true
                                          ? ["~Current Wallet~", ...headers]
                                          : assignedColumns[key]!["required"]
                                              ? [
                                                  ...(assignedColumns[key]?[
                                                              "setHeaderValue"] ==
                                                          ""
                                                      ? [""]
                                                      : []),
                                                  ...headers
                                                ]
                                              : ["~None~", ...headers],
                                      boldedValues: [
                                        "~Current Wallet~",
                                        "~None~"
                                      ],
                                      getLabel: (label) {
                                        if (label == "~Current Wallet~") {
                                          return "~" +
                                              "current-account".tr() +
                                              "~";
                                        } else if (label == "~None~") {
                                          return "~" + "none".tr() + "~";
                                        }
                                        return label;
                                      },
                                      onChanged: (String setHeaderValue) {
                                        assignedColumns[key]![
                                            "setHeaderValue"] = setHeaderValue;
                                        assignedColumns[key]![
                                                "setHeaderIndex"] =
                                            _getHeaderIndex(
                                                headers, setHeaderValue);
                                        if (key == "date") {
                                          dateFormatController.setValues(
                                              dateColumn(assignedColumns[
                                                      "date"]![
                                                  "setHeaderIndex"]));
                                        }
                                        // Cashcaval: the rename rules follow the Title column.
                                        if (key == "name") {
                                          renameRules.setTitles(dateColumn(
                                              assignedColumns["name"]![
                                                  "setHeaderIndex"]));
                                        }
                                        // Cashcaval: the notes switch follows the Notes column.
                                        if (key == "note") {
                                          noteLabels.setNotes(dateColumn(
                                              assignedColumns["note"]![
                                                  "setHeaderIndex"]));
                                        }
                                      },
                                      backgroundColor: Theme.of(context)
                                          .colorScheme
                                          .secondaryContainer,
                                      checkInitialValue: true,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    // Cashcaval: the rename rules switch of RR-10.
                    CsvRenameRulesCard(
                      controller: renameRules,
                      color: containerColor,
                    ),
                    // Cashcaval: the notes switch of TP-31.
                    CsvNoteLabelsCard(
                      controller: noteLabels,
                      color: containerColor,
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
                child: Row(
                  children: [
                    Button(
                      label: "cancel".tr(),
                      onTap: () => popRoute(context),
                      color: Theme.of(context).colorScheme.tertiaryContainer,
                      textColor:
                          Theme.of(context).colorScheme.onTertiaryContainer,
                    ),
                    SizedBox(width: 13),
                    Expanded(
                      child: Button(
                        label: "import".tr(),
                        onTap: () async {
                          try {
                            await _importEntries(assignedColumns,
                                dateFormatController.userPattern, fileContents,
                                dateGuess: dateFormatController.guess,
                                // Cashcaval: the rules the switch applies.
                                renameRules: renameRules.rulesForImport,
                                readsNotes: noteLabels.on);
                          } catch (e) {
                            openPopup(
                              context,
                              icon: appStateSettings["outlinedIcons"]
                                  ? Icons.warning_outlined
                                  : Icons.warning_rounded,
                              title: "csv-error".tr(),
                              description: "consider-csv-template".tr() +
                                  "\n" +
                                  e.toString(),
                              onSubmit: () {
                                popRoute(context);
                              },
                              onSubmitLabel: "ok".tr(),
                              onCancelWithBoxContext:
                                  (BuildContext boxContext) async {
                                await importFromSheets
                                    ? getGoogleSheetTemplate(context)
                                    : saveSampleCSV(boxContext: boxContext);
                                popRoute(context);
                              },
                              onCancelLabel: "get-template".tr(),
                            );
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    } catch (e) {
      openPopup(
        context,
        title: "csv-error".tr(),
        description: "consider-csv-template".tr() + "\n" + e.toString(),
        onCancelWithBoxContext: (BuildContext boxContext) async {
          await saveSampleCSV(boxContext: boxContext);
          popRoute(context);
        },
        onCancelLabel: "get-template".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.error_outlined
            : Icons.error_rounded,
        onSubmitLabel: "ok".tr(),
        onSubmit: () {
          popRoute(context);
        },
        barrierDismissible: false,
      );
    }
  }

  Future<void> _importEntries(Map<String, Map<String, dynamic>> assignedColumns,
      String dateFormat, List<List<String>> fileContents,
      {CsvDateFormatGuess? dateGuess,
      bool noPop = false,
      // Cashcaval: the rename rules that name the rows (RR-10).
      List<RenameRule>? renameRules,
      // Cashcaval: whether the words of the notes make tags and people (TP-31).
      bool readsNotes = true}) async {
    try {
      //Check to see if all the required parameters have been set
      for (dynamic key in assignedColumns.keys) {
        if (assignedColumns[key]!["setHeaderValue"] == "") {
          throw "Please make sure you select a parameter for each required field.";
        }
        // print(assignedColumns[key]!["setHeaderIndex"]);
      }
    } catch (e) {
      throw (e.toString());
    }
    if (noPop == false) popRoute(context);
    // Open the progress bar
    // This Widget opened will actually do the importing

    int headersIndex = csvHeaderRowIndex(fileContents);
    int firstEntryIndex = csvFirstEntryRowIndex(fileContents, headersIndex);

    openPopupCustom(
      context,
      title: "importing-loading".tr(),
      child: ImportingEntriesPopup(
        dateFormat: dateFormat,
        dateGuess: dateGuess,
        dateLocale: context.locale.toString(),
        assignedColumns: assignedColumns,
        fileContents: fileContents,
        renameRules: renameRules,
        readsNotes: readsNotes,
        next: (numberOfErrors) {
          popRoute(context);
          openPopup(
            context,
            icon: appStateSettings["outlinedIcons"]
                ? Icons.check_circle_outline_outlined
                : Icons.check_circle_outline_rounded,
            title: "done".tr() + "!",
            description: "successfully-imported".tr().capitalizeFirst +
                " " +
                // Subtract one, since we don't count the header of the CSV as an entry
                (fileContents.length - firstEntryIndex - numberOfErrors)
                    .toString() +
                " " +
                "transactions".tr().toLowerCase() +
                "." +
                (numberOfErrors > 0
                    ? (" " +
                        "errors".tr().capitalizeFirst +
                        ": " +
                        numberOfErrors.toString() +
                        ".")
                    : ""),
            onSubmitLabel: "ok".tr(),
            onSubmit: () {
              popRoute(context);
            },
            barrierDismissible: false,
          );
        },
      ),
      barrierDismissible: false,
    );
    return;
  }

  String determineInitialValue(List<String> headerValues, List<String> headers,
      bool required, bool? canSelectCurrentWallet) {
    for (String header in headers) {
      if (headerValues.contains(header.toLowerCase()) ||
          headerValues.contains(header) ||
          headerValues.contains(header.toLowerCase().trim())) {
        return header;
      }
    }
    if (canSelectCurrentWallet == true) {
      return "~Current Wallet~";
    }
    if (!required) {
      return "~None~";
    }
    return "";
  }

  _enterGoogleSheetURL() {
    // print(DateTime.now().toString());
    openBottomSheet(
      context,
      popupWithKeyboard: true,
      PopupFramework(
        title: "enter-google-sheet-url".tr(),
        subtitle: "enter-google-sheet-url-description".tr(),
        child: SelectText(
          buttonLabel: "import".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.link_outlined
              : Icons.link_rounded,
          setSelectedText: (_) {},
          nextWithInput: (url) async {
            String? csvString;
            await openLoadingPopupTryCatch(() async {
              String? csvURL = convertGoogleSheetsUrlToCsvUrl(url);
              csvString = await fetchDataFromCsvUrl(csvURL);
            }, onError: (e) {
              openPopup(
                context,
                title: "csv-error".tr(),
                description: "consider-csv-template".tr() + "\n" + e.toString(),
                onCancelWithBoxContext: (BuildContext boxContext) async {
                  await saveSampleCSV(boxContext: boxContext);
                  popRoute(context);
                },
                onCancelLabel: "get-template".tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.error_outlined
                    : Icons.error_rounded,
                onSubmitLabel: "ok".tr(),
                onSubmit: () {
                  popRoute(context);
                },
                barrierDismissible: false,
              );
            });
            if (csvString != null) {
              _assignColumns(csvString!, importFromSheets: true);
            }
          },
          placeholder:
              "https://docs.google.com/spreadsheets/d/1Eiib2fiaC8SNdau8T8TBQql-wyWXVYOLJY-7Ycuky4I/edit?usp=sharing",
          autoFocus: true,
        ),
      ),
    );
  }

  String? convertGoogleSheetsUrlToCsvUrl(String googleSheetsUrl) {
    List<String> parts = googleSheetsUrl.split("/");
    int index = parts.indexOf("d");
    if (index != -1 && index + 1 < parts.length) {
      String spreadsheetId = parts[index + 1];
      String csvUrl =
          "https://docs.google.com/spreadsheets/d/$spreadsheetId/gviz/tq?tqx=out:csv";
      return csvUrl;
    }
    throw ("Error parsing URL");
  }

  Future<String?> fetchDataFromCsvUrl(String? csvUrl) async {
    if (csvUrl == null) throw ("URL Parsing error.");
    final response = await http.get(Uri.parse(csvUrl));
    if (response.statusCode == 200) {
      String data = response.body;
      return data;
    } else {
      throw ("HTTP Request failed with status code: ${response.statusCode}");
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SettingsContainer(
          onTap: () async {
            if (await confirmBackupBeforeCsvImport(context) == false) return;
            String? csvString = await _getCSVStringFromBackupFile();
            if (csvString != null) {
              _assignColumns(csvString);
            }
          },
          title: "import-csv".tr(),
          // description: "import-csv-description".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.file_open_outlined
              : Icons.file_open_rounded,
          afterWidget: Builder(builder: (boxContext) {
            return LowKeyButton(
              onTap: () async {
                saveSampleCSV(boxContext: boxContext);
              },
              extraWidget: Padding(
                padding: const EdgeInsetsDirectional.only(start: 4),
                child: Icon(
                  appStateSettings["outlinedIcons"]
                      ? Icons.download_outlined
                      : Icons.download_rounded,
                  size: 18,
                  color: getColor(context, "textLight"),
                ),
              ),
              text: "template".tr(),
            );
          }),
        ),
        SettingsContainer(
          onTap: () async {
            if (await confirmBackupBeforeCsvImport(context) == false) return;
            await _enterGoogleSheetURL();
          },
          title: "import-google-sheet".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.table_chart_outlined
              : Icons.table_chart_rounded,
          afterWidget: LowKeyButton(
            onTap: () async {
              getGoogleSheetTemplate(context);
            },
            extraWidget: Padding(
              padding: const EdgeInsetsDirectional.only(start: 4),
              child: Icon(
                appStateSettings["outlinedIcons"]
                    ? Icons.open_in_new_outlined
                    : Icons.open_in_new_rounded,
                size: 18,
                color: getColor(context, "textLight"),
              ),
            ),
            text: "template".tr(),
          ),
        ),
      ],
    );
  }
}

getGoogleSheetTemplate(BuildContext context) {
  openUrl(
      "https://docs.google.com/spreadsheets/d/1Eiib2fiaC8SNdau8T8TBQql-wyWXVYOLJY-7Ycuky4I/edit?usp=sharing");
  openPopup(
    context,
    icon: appStateSettings["outlinedIcons"]
        ? Icons.table_chart_outlined
        : Icons.table_chart_rounded,
    title: "create-template-copy".tr(),
    description: "create-template-copy-description".tr(),
    onSubmit: () {
      popRoute(context);
    },
    onSubmitLabel: "ok".tr(),
    onCancel: () {
      openUrl(
          "https://support.google.com/docs/answer/49114?hl=en&co=GENIE.Platform%3DDesktop#zippy=%2Cmake-a-copy-of-a-file#:~:text=Make%20a%20copy%20of%20a%20file");
    },
    onCancelLabel: "help".tr(),
  );
}

Future saveSampleCSV({required BuildContext boxContext}) async {
  await openLoadingPopupTryCatch(() async {
    List<List<dynamic>> csvData = [];
    csvData.add([
      "Date",
      "Amount",
      "Category",
      "Title",
      "Note",
      "Account",
    ]); // Add first row headers
    csvData.add([
      DateTime.now(),
      "-50",
      "Groceries",
      "Fruits and Vegetables",
      "Paid with cash",
      "",
    ]);
    csvData.add([
      DateTime.now(),
      "250",
      "Bills & Fees",
      "Monthly Income",
      "",
      "",
    ]);
    String csv = Csv().encode(csvData);
    String fileName = "cashcaval-import-template" +
        DateTime.now().millisecondsSinceEpoch.toString() +
        ".csv";
    return saveCSV(boxContext: boxContext, csv: csv, fileName: fileName);
  });
  return;
}

class ImportingEntriesPopup extends StatefulWidget {
  const ImportingEntriesPopup({
    required this.assignedColumns,
    required this.dateFormat,
    required this.fileContents,
    required this.next,
    this.dateGuess,
    this.dateLocale,
    this.renameRules,
    this.readsNotes = true,
    Key? key,
  }) : super(key: key);

  final Map<String, Map<String, dynamic>> assignedColumns;
  // The user's date pattern; empty when none was entered.
  final String dateFormat;
  // The date pattern worked out from the file.
  final CsvDateFormatGuess? dateGuess;
  // The app's locale, for month names in the user's pattern.
  final String? dateLocale;
  final List<List<String>> fileContents;
  final Function(int numberOfErrors) next;
  // Cashcaval: the rename rules that name each row, or null to keep the titles (RR-10).
  final List<RenameRule>? renameRules;
  // Cashcaval: whether the words of the notes make tags and people. Otherwise they are turned off.
  final bool readsNotes;

  @override
  State<ImportingEntriesPopup> createState() => _ImportingEntriesPopupState();
}

class ImportingTransactionAndTitle {
  ImportingTransactionAndTitle(this.transaction, this.title);

  Transaction transaction;
  TransactionAssociatedTitle? title;
}

class _ImportingEntriesPopupState extends State<ImportingEntriesPopup> {
  double currentPercent = 0;
  int currentFileLength = 0;
  int currentEntryIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _importEntries(
        widget.assignedColumns, widget.dateFormat, widget.fileContents));
  }

  Future<ImportingTransactionAndTitle> _importEntry(
      Map<String, Map<String, dynamic>> assignedColumns,
      String dateFormat,
      List<String> row,
      int i,
      {int? transactionTypeIndex, List<String> headers = const []}) async {
    String name = "";
    if (assignedColumns["name"]!["setHeaderIndex"] != -1) {
      name = row[assignedColumns["name"]!["setHeaderIndex"]].toString().trim();
    }
    // Cashcaval: a rename rule names the row (RR-10). Its category applies only to a row without a
    // category of its own.
    int categoryIndex = assignedColumns["category"]!["setHeaderIndex"];
    CsvRowRename? rename = widget.renameRules == null
        ? null
        : csvRowRename(name, widget.renameRules!,
            fileCategory: categoryIndex >= 0 && categoryIndex < row.length
                ? row[categoryIndex]
                : null);
    if (rename != null) name = rename.name;
    TransactionCategory? ruleCategory =
        await csvRuleCategory(database, rename);

    double? amount;
    amount = getAmountFromString(
        (row[assignedColumns["amount"]!["setHeaderIndex"]]).toString().trim());
    if (amount == null) throw ("Unable to parse amount");

    // Handle Mint transaction types
    if (transactionTypeIndex != null) {
      if (row[transactionTypeIndex].toString().trim().toLowerCase() ==
          "credit") {
        amount = amount.abs();
      } else if (row[transactionTypeIndex].toString().trim().toLowerCase() ==
          "debit") {
        amount = amount.abs() * -1;
      }
    }

    String note = "";
    if (assignedColumns["note"]!["setHeaderIndex"] != -1) {
      note = row[assignedColumns["note"]!["setHeaderIndex"]].toString().trim();
    }

    String categoryFk = "0";
    TransactionCategory selectedCategory;
    try {
      // Cashcaval: ruleCategory is the rule's category for a row without one.
      selectedCategory = ruleCategory ??
          await database.getCategoryInstanceGivenName(
              row[assignedColumns["category"]!["setHeaderIndex"]]
                  .toString()
                  .trim());
    } catch (e) {
      try {
        selectedCategory = await database.getCategoryInstanceGivenNameTrim(
            row[assignedColumns["category"]!["setHeaderIndex"]]
                .toString()
                .trim());
      } catch (e) {
        // just make a new category, no point in checking associated titles - doesn't make much sense!

        // category not found, check titles
        // try {
        //   if (name != "") {
        //     List result = await getRelatingAssociatedTitle(name);
        //     TransactionAssociatedTitle? associatedTitle = result[0];
        //     if (associatedTitle == null) {
        //       throw ("Can't find a category that matched this title: " + name);
        //     }
        //     selectedCategory =
        //         await database.getCategoryInstance(associatedTitle.categoryFk);
        //   } else {
        //     throw ("error, just make a new category");
        //   }
        // } catch (e) {
        // print(e.toString());
        // just create a category
        int numberOfCategories =
            (await database.getTotalCountOfCategories())[0] ?? 0;
        await database.createOrUpdateCategory(
          insert: true,
          TransactionCategory(
            archived: false,
            categoryPk: "-1",
            name: row[assignedColumns["category"]!["setHeaderIndex"]]
                .toString()
                .trim(),
            dateCreated: DateTime.now(),
            dateTimeModified: DateTime.now(),
            order: numberOfCategories,
            income: amount > 0,
            iconName: "image.png",
            methodAdded: MethodAdded.csv,
          ),
        );
        selectedCategory = await database.getCategoryInstanceGivenName(
            row[assignedColumns["category"]!["setHeaderIndex"]]
                .toString()
                .trim());
      }

      // }
    }
    categoryFk = selectedCategory.categoryPk;

    // This will cause the app to crash if importing too many, so we now use batching
    // if (name != "") {
    //   // print("attempting to add " + name);
    //   await addAssociatedTitles(name, selectedCategory);
    // }

    String walletFk = "0";
    if (assignedColumns["wallet"]!["setHeaderIndex"] == -1 ||
        row[assignedColumns["wallet"]!["setHeaderIndex"]].toString().trim() ==
            "") {
      walletFk = appStateSettings["selectedWalletPk"];
    } else {
      try {
        walletFk = (await database.getWalletInstanceGivenName(
                row[assignedColumns["wallet"]!["setHeaderIndex"]]
                    .toString()
                    .trim()))
            .walletPk;
      } catch (e) {
        try {
          walletFk = (await database.getWalletInstanceGivenNameTrim(
                  row[assignedColumns["wallet"]!["setHeaderIndex"]]
                      .toString()
                      .trim()))
              .walletPk;
        } catch (e) {
          try {
            int numberOfWallets =
                (await database.getTotalCountOfWallets())[0] ?? 0;
            await database.createOrUpdateWallet(
              insert: true,
              Provider.of<AllWallets>(context, listen: false)
                  .indexedByPk[appStateSettings["selectedWalletPk"]]!
                  .copyWith(
                    walletPk: "-1",
                    name: row[assignedColumns["wallet"]!["setHeaderIndex"]]
                        .toString()
                        .trim(),
                    dateCreated: DateTime.now(),
                    dateTimeModified: Value(DateTime.now()),
                    order: numberOfWallets,
                  ),
            );
            walletFk = (await database.getWalletInstanceGivenName(
                    row[assignedColumns["wallet"]!["setHeaderIndex"]]
                        .toString()
                        .trim()))
                .walletPk;
          } catch (e) {
            throw "Wallet not found! If you want to import to the current wallet, please select '~Current Wallet~'. Details: " +
                e.toString();
          }
        }
      }
    }

    String dateValue =
        row[assignedColumns["date"]!["setHeaderIndex"]].toString();
    DateTime? dateCreated = parseCsvDate(
      dateValue,
      userPattern: dateFormat,
      guess: widget.dateGuess,
      locale: widget.dateLocale,
    );
    if (dateCreated == null) {
      throw "Failed to parse date and time! Please use the custom 'Date Format' that matches your data. \n\n  Details: " +
          dateValue;
    }

    bool income = amount > 0;

    // if mainCategoryPk == null -> subcategory
    String mainCategoryFk =
        selectedCategory.mainCategoryPk ?? selectedCategory.categoryPk;
    String? subCategoryFk = selectedCategory.mainCategoryPk == null
        ? null
        : selectedCategory.categoryPk;

    ({double? amount, String? currency, AccountAmountSource? source}) original =
        transactionCurrencyFromCsv(headers, row);
    TransactionWallet? account =
        original.amount == null ? null : await database.getWalletInstanceOrNull(walletFk);

    return ImportingTransactionAndTitle(
      // The file may have been edited, so its amounts and its rate may no longer agree.
      repairedTransactionCurrency(
        accountCurrency: account?.currency,
        decimals: account?.decimals ?? 2,
        Transaction(
        transactionPk: "-1",
        name: name,
        amount: amount,
        note: note,
        categoryFk: mainCategoryFk,
        subCategoryFk: subCategoryFk,
        walletFk: walletFk,
        dateCreated: dateCreated,
        dateTimeModified: DateTime.now(),
        income: income,
        paid: true,
        skipPaid: false,
        methodAdded: MethodAdded.csv,
        exchangeRate: fixedRateFromCsv(headers, row).rate,
        exchangeRateCurrency: fixedRateFromCsv(headers, row).currency,
        exchangeRateOrigin: fixedRateFromCsv(headers, row).origin,
        originalAmount: original.amount,
        originalCurrency: original.currency,
        amountSource: original.source,
        ),
      ),
      name == ""
          ? null
          : TransactionAssociatedTitle(
            archived: false,
              associatedTitlePk: "-1",
              categoryFk: mainCategoryFk,
              isExactMatch: false,
              title: name.trim(),
              dateCreated: dateCreated,
              dateTimeModified: DateTime.now(),
              order: 0,
            ),
    );
  }

  Future<void> _importEntries(Map<String, Map<String, dynamic>> assignedColumns,
      String dateFormat, List<List<String>> fileContents) async {
    List<String> skippedError = [];
    try {
      List<TransactionsCompanion> transactionsInserting = [];
      List<AssociatedTitlesCompanion> titlesInserting = [];
      // Rows of Cashcaval composites keep a key of their own, so the composites can be rebuilt after
      // the insert.
      List<(String, CompositeCsvCells)> compositeRows = [];
      List<(String, LinkCsvCells)> linkRows = [];
      // Cashcaval: the keys of the rows whose notes, or the notes of their composites, can name a tag or a person
      // (TP-31).
      List<String> noteRows = [];
      // Cashcaval: the keys of the balance corrections. The file holds no link between the two sides of a
      // transfer, so their times pair them after the insert.
      Set<String> correctionRows = {};

      int headersIndex = csvHeaderRowIndex(fileContents);
      int firstEntryIndex = csvFirstEntryRowIndex(fileContents, headersIndex);

      for (int i = firstEntryIndex; i < fileContents.length; i++) {
        setState(() {
          currentPercent = i / fileContents.length * 100;
          currentEntryIndex = i;
          currentFileLength = fileContents.length;
        });
        List<String> row = fileContents[i];
        List<String>? header = fileContents.firstOrNull;
        // Importing a CSV from Mint uses a column name of "Transaction Type" to determine the polarity of the transaction amount
        // If this is the case, we will use this to determine the polarity of the amount (+/-)
        int? transactionTypeIndex;
        if (header != null) {
          String searchTerm = "Transaction Type";
          for (int i = 0; i < header.length; i++) {
            if (header[i].toString().trim() == searchTerm.trim()) {
              transactionTypeIndex = i;
              break;
            }
          }
        }
        ImportingTransactionAndTitle? transactionAndTitle;
        try {
          transactionAndTitle = await _importEntry(
            assignedColumns,
            dateFormat,
            row,
            i,
            transactionTypeIndex: transactionTypeIndex,
            headers: fileContents[headersIndex],
          );
        } catch (e) {
          transactionAndTitle = null;
          skippedError
              .add("Skipping row #" + i.toString() + "\n" + e.toString());
        }
        if (transactionAndTitle == null) continue;

        // Use auto generated ID when inserting
        TransactionsCompanion companionTransactionToInsert =
            transactionAndTitle.transaction.toCompanion(true);
        CompositeCsvCells? compositeCells =
            compositeFromCsv(fileContents[headersIndex], row);
        LinkCsvCells? linkCells = linkFromCsv(fileContents[headersIndex], row);
        String importedNote = transactionAndTitle.transaction.note;
        bool hasWords = compositeCells != null || findNoteWords(importedNote).isNotEmpty;
        bool isCorrection = transactionAndTitle.transaction.categoryFk == "0";
        if (compositeCells != null ||
            linkCells != null ||
            hasWords ||
            isCorrection) {
          String pk = uuid.v4();
          if (isCorrection) correctionRows.add(pk);
          if (hasWords) noteRows.add(pk);
          if (compositeCells != null) compositeRows.add((pk, compositeCells));
          if (linkCells != null) linkRows.add((pk, linkCells));
          companionTransactionToInsert =
              companionTransactionToInsert.copyWith(transactionPk: Value(pk));
        } else {
          companionTransactionToInsert = companionTransactionToInsert.copyWith(
              transactionPk: Value.absent());
        }
        transactionsInserting.add(companionTransactionToInsert);
        // Use auto generated ID when inserting
        if (transactionAndTitle.title != null) {
          AssociatedTitlesCompanion companionTitleToInsert =
              transactionAndTitle.title!.toCompanion(true);
          companionTitleToInsert = companionTitleToInsert.copyWith(
              associatedTitlePk: Value.absent());
          titlesInserting.add(companionTitleToInsert);
        }
      }

      // Sort and remove duplicate titles
      titlesInserting
          .sort((a, b) => b.dateCreated.value.compareTo(a.dateCreated.value));
      Map<String, AssociatedTitlesCompanion> titlesMap = {};
      for (AssociatedTitlesCompanion item in titlesInserting) {
        titlesMap[item.title.value] = item;
      }
      List<AssociatedTitlesCompanion> filteredList = titlesMap.values.toList();

      await database.createBatchTransactionsOnly(transactionsInserting);
      if (compositeRows.isNotEmpty) {
        await rebuildCompositesFromCsv(database, compositeRows);
      }
      if (correctionRows.isNotEmpty) {
        await linkTransfersByTime(database, among: correctionRows);
      }
      if (linkRows.any((row) => row.$2.linkedToId != null)) {
        await restoreLinksFromCsv(database, linkRows,
            composites: await importedComposites(database, compositeRows));
      }
      if (noteRows.isNotEmpty) {
        await database.transaction(() => widget.readsNotes
            ? linkNotes(database, noteRows)
            : turnOffNotes(database, noteRows));
      }
      await database.createBatchAssociatedTitlesOnly(filteredList);
      await database.fixOrderAssociatedTitles();

      if (skippedError.length > 0) {
        await openPopup(
          context,
          title: "csv-error".tr(),
          description: "consider-csv-template".tr() +
              "\n" +
              "Skipped importing " +
              skippedError.length.toString() +
              " entries: " +
              "\n\n" +
              skippedError.take(10).join("\n\n"),
          onCancelWithBoxContext: (BuildContext boxContext) async {
            await saveSampleCSV(boxContext: boxContext);
            popRoute(context);
          },
          onCancelLabel: "get-template".tr(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.error_outlined
              : Icons.error_rounded,
          onSubmitLabel: "ok".tr(),
          onSubmit: () {
            popRoute(context);
          },
          barrierDismissible: false,
        );
      }

      widget.next(skippedError.length);
    } catch (e) {
      openPopup(
        context,
        title: "csv-error".tr(),
        description: "consider-csv-template".tr() + "\n" + e.toString(),
        onCancelWithBoxContext: (BuildContext boxContext) async {
          await saveSampleCSV(boxContext: boxContext);
          popRoute(context);
        },
        onCancelLabel: "get-template".tr(),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.error_outlined
            : Icons.error_rounded,
        onSubmitLabel: "ok".tr(),
        onSubmit: () {
          popRoute(context);
          popRoute(context);
        },
        barrierDismissible: false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ProgressBar(
          currentPercent: currentPercent,
          color: Theme.of(context).colorScheme.primary,
        ),
        SizedBox(height: 10),
        TextFont(
          fontSize: 15,
          text: currentEntryIndex.toString() +
              " / " +
              currentFileLength.toString(),
        )
      ],
    );
  }
}
