import 'dart:convert';
import 'dart:io';

import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/logging.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/accountAndBackup.dart' show saveCloudBackupToDevice;
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/importCSV.dart' show saveSampleCSV;
import 'package:budget/widgets/localBackupsSettings.dart';
import 'package:budget/widgets/openAttachment.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_user_folders.dart';
import 'helpers/app_harness.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// The files that a single tap saves: each one asks for its folder first. Data is invented.

final Finder field = find.byKey(const ValueKey("folder-field"));
final Finder saveButton = find.byKey(const ValueKey("save-sheet-button"));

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
  });
  tearDown(() => userFolders = const PlatformUserFolders());

  Future<void> pumpPage(WidgetTester tester, {double textScale = 1}) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpApp(
      tester,
      Scaffold(
        body: Builder(builder: (context) {
          page = context;
          return const SizedBox.expand();
        }),
      ),
      textScale: textScale,
    );
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  // Picks Documents in the open sheet, saves, and returns the name and the contents of the file.
  Future<MapEntry<String, List<int>>> saveToDocuments(WidgetTester tester) async {
    expect(find.text("Save File"), findsOneWidget);
    expect(find.descendant(of: field, matching: find.text("Downloads")), findsOneWidget);
    expect(tester.getRect(saveButton).bottom, lessThanOrEqualTo(780));
    expect(tester.takeException(), isNull);
    folders.picks.add(FakeUserFolders.folder("Documents"));
    await tap(tester, field);
    expect(folders.files, isEmpty);
    await tester.tap(saveButton);
    await settleIo(tester, until: () async => folders.files.isNotEmpty);
    expect(find.descendant(of: find.byType(GlobalSnackbar), matching: find.text(folders.files.keys.single)),
        findsOneWidget);
    await dismissSnackbars(tester);
    MapEntry<String, List<int>> file = folders.files.entries.single;
    expect(file.key, startsWith("Documents/"));
    return MapEntry(file.key.substring("Documents/".length), file.value);
  }

  group('a cloud backup', () {
    late int reads;
    late CloudBackup backup;

    setUp(() {
      reads = 0;
      backup = CloudBackup(
        name: "cashcaval-2026-12-30-Phone.sqlite",
        createdAt: DateTime(2026, 12, 30, 9, 5),
        size: 3,
        read: () async {
          reads++;
          return Uint8List.fromList([1, 2, 3]);
        },
        delete: () async {},
      );
    });

    testWidgets('is downloaded once the user has chosen where it goes', (tester) async {
      await pumpPage(tester, textScale: 1.3);
      saveCloudBackupToDevice(boxContext: page, backup: backup);
      await settle(tester);
      expect(reads, 0);
      MapEntry<String, List<int>> file = await saveToDocuments(tester);
      expect(file.key, "cashcaval-cashcaval-2026-12-30-Phone2026-12-30-09-05-00-000.sql");
      expect(file.value, [1, 2, 3]);
    });

    testWidgets('is not downloaded when the user closes the sheet', (tester) async {
      await pumpPage(tester);
      saveCloudBackupToDevice(boxContext: page, backup: backup);
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(field, findsNothing);
      expect(reads, 0);
      expect(folders.files, isEmpty);
    });
  });

  testWidgets('the saved logs', (tester) async {
    logService = LogService();
    addTearDown(() => logService = LogService());
    await pumpPage(tester);
    saveLogs(page);
    await settle(tester);
    MapEntry<String, List<int>> file = await saveToDocuments(tester);
    expect(file.key, matches(r"^cashcaval-logs-[\d-]+\.txt$"));
  });

  testWidgets('the template of a CSV import', (tester) async {
    await pumpPage(tester);
    saveSampleCSV(boxContext: page);
    await settle(tester);
    MapEntry<String, List<int>> file = await saveToDocuments(tester);
    expect(file.key, matches(r"^cashcaval-import-template\d+\.csv$"));
    List<String> lines = const LineSplitter().convert(utf8.decode(file.value));
    expect(lines, hasLength(3));
    expect(lines.first, "Date,Amount,Category,Title,Note,Account");
    expect(lines[1], endsWith(",-50,Groceries,Fruits and Vegetables,Paid with cash,"));
    expect(lines[2], endsWith(",250,Bills & Fees,Monthly Income,,"));
  });

  group('with files on the phone', () {
    const MethodChannel paths = MethodChannel("plugins.flutter.io/path_provider");
    late Directory phone;

    setUp(() {
      phone = Directory.systemTemp.createTempSync("cashcaval-save");
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, (_) async => phone.path);
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
      phone.deleteSync(recursive: true);
    });

    testWidgets('a backup kept on the device', (tester) async {
      String name = "cashcaval-recovery-v1018-2026-12-30T09-05-00.sqlite";
      File("${phone.path}/local_backups/$name")
        ..createSync(recursive: true)
        ..writeAsBytesSync([4, 5, 6]);
      await pumpPage(tester);
      openBottomSheet(page, const LocalBackupsPopup(), fullSnap: true);
      await settleIo(tester, until: appears(find.byTooltip("Export")));
      await tap(tester, find.byTooltip("Export"));
      MapEntry<String, List<int>> file = await saveToDocuments(tester);
      expect(file.key, name);
      expect(file.value, [4, 5, 6]);
      // The list of the backups is still open.
      expect(find.byTooltip("Export"), findsOneWidget);
    });

    testWidgets('an attachment that no app can open says so', (tester) async {
      TestDefaultBinaryMessenger messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(openFileChannel, (_) async => false);
      addTearDown(() => messenger.setMockMethodCallHandler(openFileChannel, null));
      await pumpPage(tester);
      await tester.runAsync(() async {
        openInOtherApp(page, Uint8List.fromList([7, 8]), const NamedFileName("warranty.xyz", "application/octet-stream"));
      });
      await settleIo(tester, until: appears(find.text("No app on this device can open this file.")));
      MapEntry<String, List<int>> file = await saveToDocuments(tester);
      expect(file.key, "warranty.xyz");
      expect(file.value, [7, 8]);
    });
  });

  testWidgets('where files go to no folder, the file is saved at once', (tester) async {
    await pumpPage(tester);
    int saved = 0;
    askToSaveFile(page, fileName: "export.csv", onSave: (folder) async {
      expect(folder, isNull);
      saved++;
    });
    await settle(tester);
    expect(saved, 1);
    expect(find.text("Save File"), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
