import 'package:budget/database/tables.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk) => TransactionWallet(
  walletPk: pk,
  name: "Account " + pk,
  dateCreated: DateTime(2026),
  order: 0,
  currency: "usd",
  decimals: 2,
  archived: false,
);

AllWallets allWalletsOf(List<TransactionWallet> wallets) => AllWallets(
  list: wallets,
  indexedByPk: {for (TransactionWallet w in wallets) w.walletPk: w},
);

Future<void> pumpSettings(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(420, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<AllWallets>.value(
          value: allWalletsOf([wallet("0"), wallet("1")]),
        ),
        Provider<AllTags>.value(
          value: AllTags(list: [], byTransactionPk: {}),
        ),
        Provider<AllPeople>.value(
          value: AllPeople(list: [], byTransactionPk: {}),
        ),
      ],
      child: cashcavalTestApp(child),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

void expectTexts(List<String> texts) {
  for (String text in texts) {
    expect(find.text(text), findsWidgets, reason: text);
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    // requireAuth shows the lock row on a machine without biometrics.
    await loadTestSettings({"requireAuth": true});
  });

  testWidgets('the root lists the sections, then the tools', (tester) async {
    await pumpSettings(tester, SettingsPageContent());
    expectTexts([
      "general",
      "theme-and-style",
      "transactions",
      "language-and-formats",
      "notifications",
      "import-and-export",
      "gemini",
      "about-app",
      "Tools-and-extras",
      "bill-splitter",
      "transaction-activity-log",
      "external-accounts",
      "rename-rules-title",
      "item-rename-rules-title",
    ]);
    expect(find.text("more-options"), findsNothing);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top("general") < top("theme-and-style"), isTrue);
    expect(top("import-and-export") < top("gemini"), isTrue);
    expect(top("gemini") < top("about-app"), isTrue);
    expect(top("about-app") < top("Tools-and-extras"), isTrue);
    expect(top("external-accounts") < top("rename-rules-title"), isTrue);
  });

  testWidgets('General holds the lock, home page, tabs and data editors', (
    tester,
  ) async {
    await pumpSettings(tester, GeneralSettings());
    expectTexts([
      "biometric-lock",
      "haptic-feedback",
      "edit-home-page",
      "navigation-bar",
      "Edit-data",
      "long-term-loans",
    ]);
  });

  testWidgets('Theme & Style holds the theme, style, motion and text rows', (
    tester,
  ) async {
    await pumpSettings(tester, ThemeSettings());
    expectTexts([
      "accent-color",
      "theme-mode",
      "icon-style",
      "list-layout",
      "app-animations",
      "number-animation",
      "Font",
      "increase-text-contrast",
      "net-total-style",
      "progress-bar-style",
      "animated-budget-background",
      "scroll-behavior",
      "left-handed-access",
      "font-scale",
    ]);
  });

  testWidgets('Transactions holds the groups and the total types', (
    tester,
  ) async {
    await pumpSettings(tester, TransactionsSectionSettings());
    expectTexts([
      "Adding-transactions",
      "Scheduled",
      "Pinned-transactions",
      "Budgets-and-goals",
      "budget-total-type",
      "goal-total-type",
    ]);
  });

  testWidgets('Language & Formats holds currency, date and number rows', (
    tester,
  ) async {
    await pumpSettings(tester, LocalizationSettings());
    expectTexts([
      "language",
      "recognized-languages",
      "exchange-rates",
      "Primary-currency",
      "date-time-picker-style",
      "clock-format",
      "date-format",
      "first-weekday",
      "number-pad-format",
      "number-format",
      "account-decimal-precision",
      "percentage-precision",
    ]);
  });

  testWidgets('Import & Export groups spreadsheets, backups and integrations', (
    tester,
  ) async {
    await pumpSettings(tester, ImportExportSettings());
    expectTexts([
      "Spreadsheets",
      "export-csv",
      "import-csv",
      "import-google-sheet",
      "Backups",
      "data-recovery",
      "sync-and-backup",
      "External-integrations",
      "export-for-external-tools",
    ]);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top("sync-and-backup") < top("External-integrations"), isTrue);
    expect(
      top("External-integrations") < top("export-for-external-tools"),
      isTrue,
    );
  });
}
