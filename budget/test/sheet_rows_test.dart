import 'dart:async';

import 'package:budget/pages/editHomePage.dart';
import 'package:budget/pages/homePage/homePageHeatmap.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/localBackupsSettings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/periodHistoryCard.dart';
import 'package:budget/widgets/syncSheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/sheet_rows.dart';
import 'helpers/statement_harness.dart';
import 'helpers/widget_harness.dart' show loadAppFonts;

// The rows of a sheet line up with its title.
void main() {
  setUpAll(() async {
    await setUpStatementTests();
    await loadAppFonts();
  });

  Future<void> sheet(BuildContext context, Widget child) => openBottomSheet(context, child);

  Map<String, Future<void> Function(BuildContext context)> sheets = {
    "the menu of a rename rule": (context) => sheet(
          context,
          RenameRuleActionsSheet(
            rule: RenameRule(
              pk: "r",
              pattern: "MARKET EXPRESS",
              displayName: "Market",
              dateCreated: DateTime(2026),
            ),
          ),
        ),
    "Homepage Banner": (context) async => openHomePageBannerSettings(context),
    "Transaction List of Home": (context) =>
        sheet(context, const TransactionsListHomePageBottomSheetSettings()),
    "Edit Heatmap": (context) => sheet(context, const HomePageHeatMapSettings()),
    "Number Format": (context) => sheet(context, const SetNumberFormatPopup()),
    "Number Pad Format": (context) => sheet(context, const NumberPadFormatSettingPopup()),
    "Data Recovery": (context) => sheet(context, const LocalBackupsPopup()),
    "Sync": (context) => sheet(context, const SyncSheet()),
    "History Settings": (context) => sheet(
          context,
          PopupFramework(
            title: "history-settings",
            hasPadding: false,
            child: PeriodHistorySettings(
              cumulative: false,
              onCumulativeChanged: (_) {},
              showStats: true,
              onShowStatsChanged: (_) {},
              periodsLoaded: 5,
              onPeriodsLoadedChanged: (_) {},
            ),
          ),
        ),
  };

  for (var MapEntry(key: name, value: open) in sheets.entries) {
    for (double scale in [1.0, 1.5]) {
      testWidgets("$name, at text scale $scale", (tester) async {
        phoneScreen(tester, width: 360, height: 2400);
        await openStatementDatabase(tester);
        // Never answers, so Data Recovery stays without its list of backup files.
        const MethodChannel folders = MethodChannel("plugins.flutter.io/path_provider");
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(folders, (_) => Completer<Object?>().future);
        addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(folders, null));
        await pumpAndOpen(tester, open, textScale: scale);
        expectRowsLineUpWithTitle(tester);
      });
    }
  }
}
