import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/widgets/accountAndBackup.dart' show googleConnectionCheck;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/struct/attachedReceipts.dart';
import 'package:budget/struct/compositeTransactions.dart' show GoalAndBudgets, goalAndBudgetsOfNewItem;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/file_storage.dart';
import 'helpers/settle_io.dart' show appears, disappears, settleIo;
import 'helpers/widget_harness.dart';

// A new transaction with shared files (SH-05 of docs/features/share-target.md): they are attached on the save,
// and their links go in the note. Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  // Speckled, so its JPEG is smaller than the PNG. Compression keeps a file that it can't make smaller.
  final img.Image speckled = img.Image(width: 120, height: 160);
  for (img.Pixel pixel in speckled) {
    int value = (pixel.x * 73 + pixel.y * 151 + pixel.x * pixel.y * 31) % 256;
    pixel.setRgb(value, (value * 7) % 256, (value * 13) % 256);
  }
  final SharedFile photo = SharedFile(name: "boiler.png", bytes: img.encodePng(speckled));
  final SharedFile invoice = SharedFile(
    name: "invoice.pdf",
    bytes: Uint8List.fromList(utf8.encode("%PDF-1.4 invented")),
  );
  late TestFiles files;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "attachmentCompressFormat": "jpeg",
      "showTransactionsBalanceTransferTab": true,
    });
    secretStore = MemorySecretStore();
    keptReceiptPhotos = null;
    files = await connectTestFiles();
  });

  // The names of the attached files, without the time in front, in the order in which they were added.
  Future<List<String>> attached(WidgetTester tester, FinanceDatabase db) => dbRun(tester, () async => [
        for (NamedFile file in await db.select(db.namedFiles).get()) pickedNameOf(file.path),
      ]);

  // Opens the add page of a new transaction with an amount and a category, so it can be saved.
  Future<FinanceDatabase> openPage(
    WidgetTester tester,
    List<SharedFile> files, {
    double width = 400,
    double textScale = 1,
    String? note,
    bool withGoalAndBudget = false,
  }) async {
    phoneScreen(tester, width: width, height: 2400);
    FinanceDatabase db = await openTestDatabase(tester);
    TransactionCategory food = await dbRun(tester, () => db.getCategoryInstance("food"));
    Objective? goal;
    Budget? budget;
    if (withGoalAndBudget) {
      await dbRun(tester, () async {
        goal = await db.into(db.objectives).insertReturning(ObjectivesCompanion.insert(
            objectivePk: const Value("repairs"), name: "Repairs", amount: 500, order: 0));
        budget = await db.into(db.budgets).insertReturning(BudgetsCompanion.insert(
            budgetPk: const Value("house"),
            name: "House",
            amount: 500,
            startDate: DateTime(2026),
            endDate: DateTime(2027),
            periodLength: 1,
            order: 0,
            addedTransactionsOnly: const Value(true)));
      });
    }
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          selectedAmount: -180,
          selectedCategory: food,
          selectedTitle: "Boiler service",
          selectedNotes: note,
          selectedObjective: goal,
          selectedBudget: budget,
          startInitialAddTransactionSequence: false,
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          sharedFiles: files,
        ),
      ),
      textScale: textScale,
    );
    await settle(tester);
    return db;
  }

  Finder saveButton() => find.text("Add Transaction").last;

  Future<List<Transaction>> transactions(WidgetTester tester, FinanceDatabase db) =>
      dbRun(tester, () => db.select(db.transactions).get());

  testWidgets('shared files upload after the save, and their links go in the note', (tester) async {
    FinanceDatabase db = await openPage(tester, [photo, invoice]);
    expect(find.text("boiler.png"), findsOneWidget);
    expect(find.text("invoice.pdf"), findsOneWidget);
    expect(find.text("Uploads on save"), findsNWidgets(2));
    // A transfer has no place for the files.
    expect(find.text("Transfer"), findsNothing);
    expect(files.local.waitingFiles, isEmpty);

    await tester.tap(saveButton());
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
    // Compression turns the photo into a JPEG.
    expect(await attached(tester, db), unorderedEquals(["boiler.jpg", "invoice.pdf"]));
    Transaction saved = (await transactions(tester, db)).single;
    expect(saved.name, "Boiler service");
    List<String> keys = [for (String link in saved.note.split("\n")) fileKeyOfLink(link)!];
    expect(keys, hasLength(2));
    expect(keys.last, fileKeyOf(invoice.bytes));
    await dbRun(tester, () => fileUploads.run());
    expect(files.storage.files.keys.map(pickedNameOf), unorderedEquals(["boiler.jpg", "invoice.pdf"]));
    await dismissSnackbars(tester);
  });

  testWidgets('a file that is taken out stays out, and Compress applies to this save', (tester) async {
    FinanceDatabase db = await openPage(tester, [photo, invoice]);
    await tester.tap(find.byKey(const ValueKey("shared-file-remove-invoice.pdf")));
    await tester.tap(find.byKey(const ValueKey("compress-photos")));
    await settle(tester);
    expect(find.text("invoice.pdf"), findsNothing);
    await tester.tap(saveButton());
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
    expect(await attached(tester, db), ["boiler.png"]);
    expect((await transactions(tester, db)).single.note, fileLinkOf(fileKeyOf(photo.bytes)));
    await dismissSnackbars(tester);
  });

  testWidgets('without a connection, the transaction is saved with the link and the file waits', (tester) async {
    files.storage.failure = const StorageException(StorageProblem.unreachable);
    FinanceDatabase db = await openPage(tester, [invoice]);
    expect(find.byKey(const ValueKey("compress-photos")), findsNothing);
    await tester.tap(saveButton());
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
    expect((await transactions(tester, db)).single.note, fileLinkOf(fileKeyOf(invoice.bytes)));
    expect(files.local.waitingFiles, hasLength(1));
    expect(fileUploads.waiting, hasLength(1));
    await dismissSnackbars(tester);
  });

  testWidgets('without a storage, the save asks for one', (tester) async {
    await tester.runAsync(() => connectTestFiles(connected: false));
    FinanceDatabase db = await openPage(tester, [invoice]);
    await tester.tap(saveButton());
    await settleIo(tester, until: appears(find.text("For attachments, sync and backups")));
    expect(find.text("WebDAV"), findsOneWidget);
    await tester.tapAt(const Offset(200, 10));
    await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
    expect((await transactions(tester, db)).single.note, "");
    expect(await attached(tester, db), isEmpty);
    await dismissSnackbars(tester);
  });

  testWidgets('a page that is left without saving uploads nothing', (tester) async {
    FinanceDatabase db = await openPage(tester, [invoice]);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(files.local.waitingFiles, isEmpty);
    expect(await transactions(tester, db), isEmpty);
  });

  testWidgets('a scan from the page reads the shared files', (tester) async {
    await openPage(tester, [photo, invoice]);
    await tester.tap(find.byKey(const ValueKey("add-page-scan-receipt")));
    await settleIo(tester, until: appears(find.byType(CompositeTransactionPage)));
    CompositeTransactionPage editor = tester.widget(find.byType(CompositeTransactionPage));
    expect([for (PickedReceiptFile f in editor.scanPhotos!.files) f.name],
        ["boiler.png", "invoice.pdf"]);
    // They wait until a review has read them.
    expect([for (SharedFile f in editor.filesToAttach!.files) f.name], ["boiler.png", "invoice.pdf"]);
  });

  testWidgets('the items of a scan of the shared files take the goal and the budget', (tester) async {
    await openPage(tester, [invoice], withGoalAndBudget: true);
    await tester.tap(find.byKey(const ValueKey("add-page-scan-receipt")));
    await settleIo(tester, until: appears(find.byType(CompositeTransactionPage)));
    CompositeTransactionPage editor = tester.widget(find.byType(CompositeTransactionPage));
    GoalAndBudgets entered = goalAndBudgetsOfNewItem(editor.draft);
    expect((entered.objectiveFk, entered.manualBudgetFk), ("repairs", "house"));
  });

  testWidgets('more files than a receipt can have are not scanned, until some are taken out', (tester) async {
    SharedFile page(int i) => SharedFile(name: "page-$i.png", bytes: photo.bytes);
    await openPage(tester, [for (int i = 1; i <= 4; i++) page(i)]);
    Finder scan = find.byKey(const ValueKey("add-page-scan-receipt"));
    double opacity() => tester
        .widget<Opacity>(find.ancestor(of: scan, matching: find.byType(Opacity)).first)
        .opacity;
    expect(opacity(), lessThan(1));
    await tester.tap(scan);
    await settleIo(tester, until: appears(find.text("Up to 3 photos")));
    expect(find.byType(CompositeTransactionPage), findsNothing);
    expect(find.text("Uploads on save"), findsNWidgets(4));
    await dismissSnackbars(tester);

    await tester.tap(find.byKey(const ValueKey("shared-file-remove-page-2.png")));
    await settle(tester);
    expect(opacity(), 1);
    await tester.tap(scan);
    await settleIo(tester, until: appears(find.byType(CompositeTransactionPage)));
    CompositeTransactionPage editor = tester.widget(find.byType(CompositeTransactionPage));
    expect([for (PickedReceiptFile f in editor.scanPhotos!.files) f.name],
        ["page-1.png", "page-3.png", "page-4.png"]);
  });

  testWidgets('a scan of an attached receipt leaves the shared files to attach', (tester) async {
    FakeDriveFiles drive = FakeDriveFiles();
    attachmentDriveFiles = signedInAttachmentDriveFiles = () async => drive;
    googleConnectionCheck = () async => true;
    String id = drive.addContent("receipt.png", photo.bytes, mimeType: "image/png");
    String link = "https://drive.google.com/file/d/$id/view";
    await openPage(tester, [invoice], note: "$link ");
    await tester.tap(find.byKey(ValueKey("scan-attachment-" + link)));
    await settleIo(tester, until: appears(find.byType(CompositeTransactionPage)));
    CompositeTransactionPage editor = tester.widget(find.byType(CompositeTransactionPage));
    expect([for (PickedReceiptFile f in editor.scanPhotos!.files) f.name], ["receipt.png"]);
    expect([for (SharedFile f in editor.filesToAttach!.files) f.name], ["invoice.pdf"]);
    expect(find.text("invoice.pdf"), findsOneWidget);
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets('long names fit a narrow screen at text scale $textScale', (tester) async {
      SharedFile long = SharedFile(name: "${"boiler-service-" * 7}.pdf", bytes: invoice.bytes);
      await openPage(tester, [long, photo], width: 360, textScale: textScale);
      expect(tester.takeException(), isNull);
      Finder remove = find.byKey(ValueKey("shared-file-remove-" + long.name));
      expect(tester.getRect(remove).right, lessThanOrEqualTo(360));
      expect(tester.getRect(find.text(long.name)).right,
          lessThanOrEqualTo(tester.getRect(remove).left));
    });
  }
}
