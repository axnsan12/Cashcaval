import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show debugPlatform, PlatformOS;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/exportExternalTools.dart';
import 'package:budget/widgets/exportToCashew.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_user_folders.dart';
import 'helpers/app_harness.dart';
import 'helpers/external_pages_harness.dart' show openTestDatabase, testAllWallets;
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The sheets that ask where a file goes, and what happens when that folder can't be written.

final Finder field = find.byKey(const ValueKey("folder-field"));
final Finder reset = find.byKey(const ValueKey("folder-field-reset"));
final Finder saveButton = find.byKey(const ValueKey("save-sheet-button"));

Finder inField(String text) => find.descendant(of: field, matching: find.text(text));
Finder inSnackbar(String text) => find.descendant(of: find.byType(GlobalSnackbar), matching: find.textContaining(text));

void main() {
  late FakeUserFolders folders;
  late BuildContext page;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings();
    userFolders = folders = FakeUserFolders();
    // The sheets ask on Android only.
    debugPlatform = PlatformOS.isAndroid;
  });
  tearDown(() {
    userFolders = const PlatformUserFolders();
    debugPlatform = null;
  });

  Future<void> pumpPage(WidgetTester tester, {double textScale = 1, double height = 780}) async {
    tester.view.physicalSize = Size(360, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpApp(
      tester,
      Scaffold(
        body: Provider<AllWallets>.value(
          value: testAllWallets,
          child: Builder(builder: (context) {
            page = context;
            return const SizedBox.expand();
          }),
        ),
      ),
      textScale: textScale,
    );
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  // Opens the sheet of a file, which saves "one" as the app does.
  Future<void> openSheet(WidgetTester tester) async {
    openSaveSheet(
      page,
      title: "Export Data File",
      subtitle: "cashcaval-1.sql",
      saveLabel: "Export",
      onSave: (folder) => saveFile(
        boxContext: page,
        dataStore: null,
        dataString: "one",
        fileName: "cashcaval-1.sql",
        successMessage: "File Saved",
        errorMessage: "Error Saving",
        folder: folder,
      ),
    );
    await settle(tester);
  }

  testWidgets('an export takes one more tap for a user who wants Downloads', (tester) async {
    await pumpPage(tester);
    await openSheet(tester);
    expect(inField("Save To"), findsOneWidget);
    expect(inField("Downloads"), findsOneWidget);
    expect(reset, findsNothing);
    await tap(tester, saveButton);
    expect(folders.asked, 0);
    expect(utf8.decode(folders.files["Downloads/cashcaval-1.sql"]!), "one");
    expect(inSnackbar("Downloads/cashcaval-1.sql"), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('the file goes to the folder that the user picks', (tester) async {
    await pumpPage(tester);
    await openSheet(tester);
    folders.picks.add(FakeUserFolders.folder("Documents/Bank"));
    await tap(tester, field);
    expect(inField("Documents/Bank"), findsOneWidget);
    await tap(tester, saveButton);
    expect(folders.files.keys, ["Documents/Bank/cashcaval-1.sql"]);
    expect(inSnackbar("Documents/Bank/cashcaval-1.sql"), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('a picked folder can be swapped for Downloads again, and the next export starts with Downloads',
      (tester) async {
    await pumpPage(tester);
    await openSheet(tester);
    folders.picks.addAll([FakeUserFolders.folder("Documents"), FakeUserFolders.folder("Backups")]);
    await tap(tester, field);
    await tap(tester, reset);
    expect(inField("Downloads"), findsOneWidget);
    expect(reset, findsNothing);
    await tap(tester, field);
    expect(inField("Backups"), findsOneWidget);
    // Closing the picker changes nothing.
    await tap(tester, field);
    expect(inField("Backups"), findsOneWidget);
    await tap(tester, saveButton);
    expect(folders.files.keys, ["Backups/cashcaval-1.sql"]);
    await dismissSnackbars(tester);
    await openSheet(tester);
    expect(inField("Downloads"), findsOneWidget);
  });

  testWidgets('closing the sheet saves nothing', (tester) async {
    await pumpPage(tester);
    await openSheet(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(field, findsNothing);
    expect(folders.files, isEmpty);
    expect(folders.asked, 0);
  });

  testWidgets('a folder that takes no files is refused when it is picked', (tester) async {
    await pumpPage(tester);
    await openSheet(tester);
    folders
      ..picks.add(FakeUserFolders.folder("Shared"))
      ..refused.add("Shared");
    await tap(tester, field);
    expect(inSnackbar("Files can't be saved in Shared"), findsOneWidget);
    expect(inField("Downloads"), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('when the file cannot be written, the app says so and asks for another folder', (tester) async {
    await pumpPage(tester);
    await openSheet(tester);
    folders
      ..broken.add("Card")
      ..picks.add(FakeUserFolders.folder("Card"));
    await tap(tester, field);
    await tap(tester, saveButton);
    expect(find.text("Error Saving"), findsOneWidget);
    expect(find.text("Files can't be saved in Card"), findsOneWidget);
    expect(folders.files, isEmpty);
    folders.picks.add(FakeUserFolders.folder("Documents"));
    await tap(tester, find.text("Choose Folder"));
    expect(folders.files.keys, ["Documents/cashcaval-1.sql"]);
    expect(inSnackbar("Documents/cashcaval-1.sql"), findsOneWidget);
    await dismissSnackbars(tester);
  });

  testWidgets('a file that no folder took is reported', (tester) async {
    await pumpPage(tester);
    await openSheet(tester);
    folders.broken.add("Downloads");
    await tap(tester, saveButton);
    await tap(tester, find.text("Cancel"));
    expect(inSnackbar("No folder selected"), findsOneWidget);
    expect(folders.files, isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('without a Downloads folder, the sheet promises none and the user picks one', (tester) async {
    folders.hasDownloads = false;
    await pumpPage(tester);
    await openSheet(tester);
    expect(inField("Downloads"), findsNothing);
    expect(inField("Choose Folder"), findsOneWidget);
    folders.picks.add(FakeUserFolders.folder("Documents"));
    await tap(tester, saveButton);
    expect(folders.files.keys, ["Documents/cashcaval-1.sql"]);
    await dismissSnackbars(tester);

    // The picked folder has no way back to Downloads.
    await openSheet(tester);
    folders.picks.add(FakeUserFolders.folder("Documents"));
    await tap(tester, field);
    expect(inField("Documents"), findsOneWidget);
    expect(reset, findsNothing);
  });

  testWidgets('where files go to no folder, the sheet has no field', (tester) async {
    await pumpPage(tester);
    UserFolder? saved = UserFolder.downloads;
    openSaveSheet(page, title: "Export Data File", saveLabel: "Export", onSave: (folder) async => saved = folder);
    await settle(tester);
    expect(field, findsNothing);
    await tap(tester, saveButton);
    expect(saved, isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (double textScale in [1.0, 1.3]) {
    testWidgets('the sheet of a data file fits at text scale $textScale', (tester) async {
      await pumpPage(tester, textScale: textScale);
      await openSheet(tester);
      folders.picks.add(FakeUserFolders.folder("Documents"));
      double height = tester.getSize(field).height;
      await tap(tester, field);
      expect(tester.getSize(field).height, height);
      folders.picks.add(FakeUserFolders.folder("Documents/Household/Bank statements and exports"));
      await tap(tester, field);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(saveButton).bottom, lessThanOrEqualTo(780));
      expect(tester.getRect(field).bottom, lessThanOrEqualTo(tester.getRect(saveButton).top));
      Rect row = tester.getRect(field);
      Rect name = tester.getRect(inField("Documents/Household/Bank statements and exports"));
      expect(name.right, lessThanOrEqualTo(tester.getRect(reset).left));
      expect(row.contains(name.topLeft) && row.contains(name.bottomRight), isTrue);
    });

    testWidgets('Export to Cashew keeps the folder and the button in sight at text scale $textScale', (tester) async {
      await pumpPage(tester, textScale: textScale, height: 640);
      exportToCashew(boxContext: page);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.textContaining("Cashew's format leaves out or simplifies:"), findsOneWidget);
      for (Finder finder in [field, saveButton]) {
        expect(tester.getRect(finder).bottom, lessThanOrEqualTo(640));
        expect(finder.hitTestable(), findsOneWidget);
      }
      expect(inField("Downloads"), findsOneWidget);
    });

    testWidgets('Export CSV has the folder above its buttons at text scale $textScale', (tester) async {
      await openTestDatabase(tester);
      await pumpPage(tester, textScale: textScale);
      List<UserFolder?> saved = [];
      Navigator.of(page).push(MaterialPageRoute(
        builder: (_) => Provider<AllWallets>.value(
          value: testAllWallets,
          child: Scaffold(
            body: SingleChildScrollView(
              child: PopupFramework(
                title: "Export CSV File",
                hasPadding: false,
                child: ExportCSVPopup(
                  boxContext: page,
                  exportCSV: ({required boxContext, required dateTimeRange, required selectedWalletPks, required folder}) =>
                      saved.add(folder),
                ),
              ),
            ),
          ),
        ),
      ));
      await settle(tester);
      expect(tester.takeException(), isNull);
      Rect button = tester.getRect(find.text("All Time"));
      expect(tester.getRect(field).bottom, lessThan(button.top));
      expect(tester.getRect(field).left, 18);
      expect(tester.getRect(field).right, 360 - 18);
      folders.picks.add(FakeUserFolders.folder("Documents"));
      await tap(tester, field);
      await tap(tester, find.text("All Time"));
      expect(saved.single?.name, "Documents");
    });

    testWidgets('Export Data for External Tools has the folder above its button at text scale $textScale',
        (tester) async {
      await pumpPage(tester, textScale: textScale, height: 1400);
      List<UserFolder?> saved = [];
      Navigator.of(page).push(MaterialPageRoute(
        builder: (_) => Scaffold(
          body: SingleChildScrollView(
            child: ExportExternalToolsSheet(
              data: const ExternalToolsData(accounts: [ExternalToolsAccount(name: "Card")]),
              onExport: (_, __, folder) async {
                saved.add(folder);
                return true;
              },
            ),
          ),
        ),
      ));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(field).bottom, lessThanOrEqualTo(tester.getRect(find.byType(Button)).top));
      await tap(tester, find.text("Account Names"));
      folders.picks.add(FakeUserFolders.folder("Documents"));
      await tap(tester, field);
      await tap(tester, find.byType(Button));
      expect(saved.single?.name, "Documents");
    });
  }
}
