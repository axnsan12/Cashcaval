import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/receiptReviewPage.dart';
import 'package:budget/struct/attachedReceipts.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/file_storage.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

// Scanning a receipt that is attached to the transaction, from the add page and the composite editor. The
// receipts and the Drive files are invented.

String linkTo(String id) => "https://drive.google.com/file/d/$id/view?usp=drivesdk";

// The answer for a receipt of `day`.
Map<String, Object?> receiptAnswer(DateTime day) => {
  "is_receipt": true,
  "merchant": "Supermarket",
  "date": DateFormat("yyyy-MM-dd").format(day),
  "time": "18:12",
  "currency": "RON",
  "total": 21.30,
  "lines": [
    for ((String, double) line in [("MILK 1.5% 1L", 6.40), ("CHEESE 250G", 14.90)])
      {
        "text": line.$1,
        "kind": "item",
        "quantity": null,
        "unit": null,
        "unit_price": null,
        "amount": line.$2,
        "category": "c1",
        "confidence": "high",
      },
  ],
};

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final Uint8List pdf = Uint8List.fromList("%PDF-1.7 invented receipt".codeUnits);
  final Uint8List jpeg = img.encodeJpg(img.Image(width: 30, height: 60));
  late FakeDriveFiles files;
  late List<http.Request> sent;
  late List<http.Response> answers;
  late DateTime receiptDay;
  late TestFiles stored;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    await loadTestSettings({
      "selectedWalletPk": "card",
      "geminiConsent": {"receipt": "2026-01-01T00:00:00.000"},
    });
    keptReceiptPhotos = null;
    secretStore = MemorySecretStore()..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    files = FakeDriveFiles();
    attachmentDriveFiles = () async => files;
    signedInAttachmentDriveFiles = () async => files;
    googleConnectionCheck = () async => true;
    sent = [];
    answers = [];
    receiptDay = DateTime.now();
    stored = await connectTestFiles();
    geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
              sent.add(request);
              if (answers.isNotEmpty) return answers.removeAt(0);
              return http.Response(
                  jsonEncode({
                    "candidates": [
                      {
                        "content": {
                          "parts": [
                            {"text": jsonEncode(receiptAnswer(receiptDay))}
                          ]
                        },
                        "finishReason": "STOP",
                      }
                    ]
                  }),
                  200);
            }));
    receiptFilesPicker = (_) async => fail("The scan opened the picker");
  });

  String attachPdf([String name = "2026-03-04-093000bill.pdf"]) =>
      linkTo(files.addContent(name, pdf, mimeType: "application/pdf"));
  String attachPhoto([String name = "2026-03-04-093100receipt-1.jpg"]) =>
      linkTo(files.addContent(name, jpeg, mimeType: "image/jpeg"));

  // The files that a request sent, as their types and contents.
  List<(String, Uint8List)> filesOf(http.Request request) => [
        for (Map part in jsonDecode(request.body)["contents"][0]["parts"])
          if (part["inlineData"] != null)
            (
              part["inlineData"]["mimeType"] as String,
              base64Decode(part["inlineData"]["data"])
            ),
      ];

  Future<void> addShop(FinanceDatabase db, WidgetTester tester, String note,
          {TransactionSpecialType? type}) =>
      dbRun(
        tester,
        () => db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value("shop"),
              name: "Supermarket",
              amount: -21.30,
              note: note,
              categoryFk: "food",
              walletFk: Value("card"),
              dateCreated: Value(DateTime(2026, 3, 4, 9, 30)),
              paid: Value(true),
              type: Value(type),
            )),
      );

  Future<Transaction> shop(FinanceDatabase db, WidgetTester tester) =>
      dbRun(tester, () => db.getTransactionFromPk("shop"));

  // Opens the add page on the stored transaction.
  Future<void> openShop(WidgetTester tester, FinanceDatabase db,
      {double textScale = 1, double width = 400}) async {
    Transaction transaction = await shop(db, tester);
    phoneScreen(tester, width: width, height: 2400);
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          transaction: transaction,
          routesToPopAfterDelete: RoutesToPopAfterDelete.One,
        ),
      ),
      textScale: textScale,
    );
    await settle(tester);
  }

  // Opens the composite editor on a draft with one item.
  Future<void> openEditor(WidgetTester tester, String note,
      {double textScale = 1, double width = 400}) async {
    phoneScreen(tester, width: width, height: 2400);
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        CompositeTransactionPage(
          draft: CompositeDraft(
            walletPk: "card",
            date: DateTime(2026, 3, 4, 9, 30),
            note: note,
            items: [
              CompositeItemDraft(
                  name: "Bread",
                  amount: -9.50,
                  kind: CompositeItemKind.expense,
                  categoryPk: "food"),
            ],
          ),
        ),
      ),
      textScale: textScale,
    );
    await settle(tester);
  }

  Finder scanButton(String link) => find.byKey(ValueKey("scan-attachment-$link"));

  // Waits until the widget is there. Reading and decoding a photo runs outside the fake clock and takes
  // longer on a busy machine.
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    await settleIo(tester, until: () async {
      try {
        return finder.evaluate().isNotEmpty;
      } on StateError {
        // `last` of no widgets.
        return false;
      }
    });
    expect(finder, findsWidgets);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await waitFor(tester, finder);
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  // Saves the composite and waits until its page is closed.
  Future<void> save(WidgetTester tester) async {
    await tap(tester, find.byKey(const ValueKey("composite-save")));
    await settleIo(tester, until: disappears(find.byType(CompositeTransactionPage)));
    expect(find.byType(CompositeTransactionPage), findsNothing);
  }

  // Closes the pages without saving.
  Future<void> closeAll(WidgetTester tester) async {
    await dismissSnackbars(tester);
  }

  testWidgets('scans the attachment of a transaction, keeps edits and adds no second link',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    String link = attachPdf();
    await addShop(db, tester, "Weekly shopping\n$link ");
    await openShop(tester, db);
    await tester.enterText(
        find.descendant(
            of: find.byType(TransactionNotesTextInput),
            matching: find.byType(TextField)),
        "Weekly shopping, edited\n$link ");
    await settle(tester);

    await tap(tester, scanButton(link));
    await waitFor(tester, find.text("Ask AI"));
    // The Ask AI sheet lists the file; nothing went out yet.
    expect(find.text("Ask AI"), findsOneWidget);
    expect(find.textContaining("receipt-1.pdf"), findsWidgets);
    expect(sent, isEmpty);

    await tap(tester, find.text("Send"));
    await waitFor(tester, find.text("Review Receipt"));
    expect(filesOf(sent.single).single.$1, "application/pdf");
    expect(filesOf(sent.single).single.$2, pdf);
    expect(find.text("Review Receipt"), findsOneWidget);
    expect(find.byKey(const ValueKey("receipt-attach-photo")), findsNothing);
    expect(find.byKey(const ValueKey("receipt-compress-photo")), findsNothing);
    await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
    expect(find.text("MILK 1.5% 1L"), findsOneWidget);
    expect(find.byKey(const ValueKey("receipt-photos-pending")), findsNothing);
    expect(keptReceiptPhotos, isNull);

    await save(tester);
    Transaction adopted = await shop(db, tester);
    CompositeTransaction composite = await dbRun(
        tester,
        () => (db.select(db.compositeTransactions)
              ..where((t) => t.compositePk.equals(adopted.compositeFk!)))
            .getSingle());
    expect(composite.note, "Weekly shopping, edited\n$link");
    expect(stored.local.waitingFiles, isEmpty);
    expect(stored.storage.files, isEmpty);
    expect(files.creates, 0);
    expect(files.downloads, 1);
    await closeAll(tester);
  });

  testWidgets("an attached screenshot goes out without the phone's bars", (tester) async {
    // The test window is 400 x 2400.
    img.Image shot = img.Image(width: 400, height: 2400);
    img.fill(shot, color: img.ColorRgb8(255, 255, 255));
    // The clock and the battery, a line of the page below them, and one navigation button.
    for (var (int x, int y) in [(30, 40), (340, 40), (190, 300), (190, 2320)]) {
      img.fillRect(shot, x1: x, y1: y, x2: x + 20, y2: y + 30, color: img.ColorRgb8(0, 0, 0));
    }
    Uint8List png = img.encodePng(shot);
    FinanceDatabase db = await openTestDatabase(tester);
    String link = linkTo(files.addContent("Screenshot.png", png, mimeType: "image/png"));
    await addShop(db, tester, "$link ");
    await openShop(tester, db);
    tester.view.viewPadding = const FakeViewPadding(top: 100, bottom: 120);
    addTearDown(tester.view.resetViewPadding);
    await tap(tester, scanButton(link));
    await waitFor(tester, find.text("Ask AI"));
    await tap(tester, find.text("Send"));
    await waitFor(tester, find.text("Review Receipt"));

    img.Image out = img.decodeImage(filesOf(sent.single).single.$2)!;
    expect(out.width / out.height, closeTo(400 / 2180, 0.002));
    expect(keptReceiptPhotos!.files.single.bytes, png);
    await closeAll(tester);
  });

  testWidgets('cancelling half way keeps the edits and does not split', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    String link = attachPdf();
    await addShop(db, tester, "$link ");
    await openShop(tester, db);
    await tester.enterText(
        find.descendant(
            of: find.byType(TransactionNotesTextInput),
            matching: find.byType(TextField)),
        "Edited\n$link ");
    await settle(tester);
    await tap(tester, scanButton(link));
    await tap(tester, find.text("Cancel").last);
    expect(sent, isEmpty);
    expect(find.text("Split into Items"), findsOneWidget);
    // The editor has nothing to discard, so Back closes it at once.
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsNothing);
    Transaction after = await shop(db, tester);
    expect(after.compositeFk, isNull);
    expect(after.note, "Edited\n$link");
    expect(after.amount, -21.30);
    expect(keptReceiptPhotos, isNotNull);
    await closeAll(tester);
  });

  testWidgets('a receipt in the storage is scanned without Google, also after a start of the app', (tester) async {
    attachmentDriveFiles = () async => fail("Google was asked");
    FinanceDatabase db = await openTestDatabase(tester);
    String link = fileLinkOf(fileKeyOf(pdf));
    await dbRun(tester, () => db.into(db.namedFiles).insert(NamedFilesCompanion.insert(
          filePk: fileKeyOf(pdf),
          provider: testServerPlace,
          path: "2026-03-04-093000bill.pdf",
          mimeType: const Value("application/pdf"),
          size: pdf.length,
        )));
    stored.storage.files["2026-03-04-093000bill.pdf"] = pdf;
    await addShop(db, tester, "$link ");
    await openShop(tester, db);
    await tap(tester, scanButton(link));
    await waitFor(tester, find.text("Ask AI"));
    await tap(tester, find.text("Send"));
    await waitFor(tester, find.text("Review Receipt"));
    expect(filesOf(sent.single).single.$2, pdf);
    // The receipt is attached already, so the review doesn't offer to attach it.
    expect(find.byKey(const ValueKey("receipt-attach-photo")), findsNothing);
    await closeAll(tester);
  });

  testWidgets('a receipt that the storage lost names the storage', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    String link = fileLinkOf(fileKeyOf(pdf));
    await dbRun(tester, () => db.into(db.namedFiles).insert(NamedFilesCompanion.insert(
          filePk: fileKeyOf(pdf), provider: testServerPlace, path: "bill.pdf", size: pdf.length)));
    await addShop(db, tester, "$link ");
    await openShop(tester, db);
    await tap(tester, scanButton(link));
    await waitFor(tester, find.text("File Not Found"));
    expect(find.text("It was saved to $testServerPlace."), findsOneWidget);
    await tap(tester, find.text("OK"));
    expect(find.byType(AddTransactionPage), findsOneWidget);
  });

  group('files that another app shared for a new transaction', () {
    // Opens the add page with a photo and a PDF, and starts the scan that reads both.
    Future<FinanceDatabase> scanShared(WidgetTester tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      TransactionCategory food = await dbRun(tester, () => db.getCategoryInstance("food"));
      phoneScreen(tester, height: 2400);
      await pumpAndOpen(
        tester,
        (context) => pushRoute(
          context,
          AddTransactionPage(
            routesToPopAfterDelete: RoutesToPopAfterDelete.None,
            startInitialAddTransactionSequence: false,
            selectedCategory: food,
            selectedAmount: -21.30,
            sharedFiles: [
              SharedFile(name: "receipt.jpg", bytes: jpeg),
              SharedFile(name: "bill.pdf", bytes: pdf),
            ],
          ),
        ),
      );
      await tap(tester, find.byKey(const ValueKey("add-page-scan-receipt")));
      await waitFor(tester, find.text("Ask AI"));
      return db;
    }

    testWidgets('stay attached when the scan is cancelled', (tester) async {
      FinanceDatabase db = await scanShared(tester);
      await tap(tester, find.text("Cancel").last);
      expect(sent, isEmpty);
      expect(find.text("Uploads on save"), findsNWidgets(2));

      // The user enters the item by hand.
      tester
          .widget<CompositeTransactionPage>(find.byType(CompositeTransactionPage))
          .draft
          .items
          .add(CompositeItemDraft(
              name: "Bread", amount: -21.30, kind: CompositeItemKind.expense, categoryPk: "food"));
      await save(tester);
      expect(await dbRun(tester, () => db.select(db.namedFiles).get()), hasLength(2));
      List<Transaction> saved = await dbRun(tester, () => db.select(db.transactions).get());
      expect(saved, hasLength(1));
      await closeAll(tester);
    });

    for (bool attach in [true, false]) {
      testWidgets(
          'are ${attach ? "attached once" : "left out"} as the review says, with its switch ${attach ? "on" : "off"}',
          (tester) async {
        FinanceDatabase db = await scanShared(tester);
        await tap(tester, find.text("Send"));
        await waitFor(tester, find.text("Review Receipt"));
        expect(filesOf(sent.single), hasLength(2));
        if (!attach) await tap(tester, find.byKey(const ValueKey("receipt-attach-photo")));
        await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
        await waitFor(tester, find.text("MILK 1.5% 1L"));
        expect(find.text("Uploads on save"), findsNothing);
        expect(find.byKey(const ValueKey("receipt-photos-pending")),
            attach ? findsOneWidget : findsNothing);
        await save(tester);
        expect(await dbRun(tester, () => db.select(db.namedFiles).get()), hasLength(attach ? 2 : 0));
        await closeAll(tester);
      });
    }
  });

  testWidgets('a new transaction hands what was typed to the composite', (tester) async {
    await openTestDatabase(tester);
    String link = attachPdf();
    phoneScreen(tester, height: 2400);
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          startInitialAddTransactionSequence: false,
          selectedTitle: "Corner shop",
          selectedNotes: "",
        ),
      ),
    );
    await settle(tester);
    await tester.enterText(
        find.descendant(
            of: find.byType(TransactionNotesTextInput),
            matching: find.byType(TextField)),
        "Typed note\n$link ");
    await settle(tester);
    await tap(tester, scanButton(link));
    await tap(tester, find.text("Cancel").last);

    expect(find.byType(AddTransactionPage), findsNothing);
    await waitFor(tester, find.byType(CompositeTransactionPage));
    CompositeDraft draft =
        tester.widget<CompositeTransactionPage>(find.byType(CompositeTransactionPage)).draft;
    expect(draft.name, "Corner shop");
    expect(draft.note, "Typed note\n$link ");
    // Nothing is saved, so leaving asks before the typed text goes.
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Discard Changes?"), findsOneWidget);
    await closeAll(tester);
  });

  // Opens a new add page and types the note.
  Future<void> openNew(WidgetTester tester, String note) async {
    phoneScreen(tester, height: 2400);
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          startInitialAddTransactionSequence: false,
        ),
      ),
    );
    await settle(tester);
    await tester.enterText(
        find.descendant(
            of: find.byType(TransactionNotesTextInput),
            matching: find.byType(TextField)),
        note);
    await settle(tester);
  }

  for (bool saved in [true, false]) {
    testWidgets(
        'a new tag and a new person of a new transaction '
        '${saved ? "are created once and go on every item" : "are not created without a save"}',
        (tester) async {
      FinanceDatabase db = await openTestDatabase(tester);
      String link = attachPdf();
      await openNew(tester, "Snack #kfc @mara \n$link ");
      await tap(tester, find.text("+ #kfc"));
      await tap(tester, find.text("+ @mara"));
      await tap(tester, scanButton(link));
      await tap(tester, find.text("Send"));
      await waitFor(tester, find.text("Review Receipt"));
      await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
      // The items show the tag, which only the editor has so far.
      expect(
          find.descendant(
              of: find.byType(UserTagChip), matching: find.text("#kfc")),
          findsNWidgets(2));
      expect(await dbRun(tester, () => db.select(db.tags).get()), isEmpty);
      if (saved) {
        await tap(tester, find.byKey(const ValueKey("composite-save")));
      } else {
        await tester.binding.handlePopRoute();
        await settle(tester);
        await tap(tester, find.text("Discard"));
      }
      await settleIo(tester, until: disappears(find.byType(CompositeTransactionPage)));

      List<Tag> tags = await dbRun(tester, () => db.select(db.tags).get());
      List<Person> people = await dbRun(tester, () => db.select(db.people).get());
      List<Transaction> rows =
          await dbRun(tester, () => db.select(db.transactions).get());
      expect(tags.map((t) => t.name), saved ? ["kfc"] : isEmpty);
      expect(people.map((p) => p.name), saved ? ["mara"] : isEmpty);
      expect(rows, hasLength(saved ? 2 : 0));
      List<String> pks = [for (Transaction t in rows) t.transactionPk];
      expect(await dbRun(tester, () => db.getTagPksOfTransactions(pks)),
          {for (String pk in pks) pk: [tags.single.tagPk]});
      expect(await dbRun(tester, () => db.getPersonPksOfTransactions(pks)),
          {for (String pk in pks) pk: [people.single.personPk]});
      expect(tester.takeException(), isNull);
      await closeAll(tester);
    });
  }

  testWidgets('an unusual day of an attached receipt needs an answer before the save',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    receiptDay = DateTime(2020, 12, 28);
    String link = attachPhoto();
    await openNew(tester, "Old receipt\n$link ");
    await tap(tester, scanButton(link));
    await tap(tester, find.text("Send"));
    await waitFor(tester, find.text("Review Receipt"));
    await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
    await tap(tester, find.byKey(const ValueKey("composite-save")));
    expect(find.textContaining("Dec 28, 2020 is far in the past"), findsOneWidget);
    expect(await dbRun(tester, () => db.select(db.transactions).get()), isEmpty);

    await tap(tester, find.text("Save"));
    await settleIo(tester, until: disappears(find.byType(CompositeTransactionPage)));
    CompositeTransaction saved = await dbRun(
        tester, () => db.select(db.compositeTransactions).getSingle());
    expect(saved.dateCreated, DateTime(2020, 12, 28, 18, 12));
    expect(saved.note, "Old receipt\n$link");
    expect(stored.local.waitingFiles, isEmpty);
    expect(stored.storage.files, isEmpty);
    await closeAll(tester);
  });

  testWidgets('the labels, amount and category of a new transaction go to the composite',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    String link = attachPdf();
    await dbRun(tester, () async {
      await db.into(db.tags).insert(
          TagsCompanion.insert(tagPk: Value("trip"), name: "trip", order: 0));
      await db.into(db.people).insert(
          PeopleCompanion.insert(personPk: Value("dan"), name: "dan", order: 0));
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value("home"), name: "Home", order: 1));
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value("cleaning"),
          name: "Cleaning",
          order: 0,
          mainCategoryPk: Value("home")));
    });
    TransactionCategory home = await dbRun(tester, () => db.getCategoryInstance("home"));
    TransactionCategory cleaning =
        await dbRun(tester, () => db.getCategoryInstance("cleaning"));
    phoneScreen(tester, height: 2400);
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          startInitialAddTransactionSequence: false,
          selectedCategory: home,
          selectedSubCategory: cleaning,
          selectedAmount: -50,
        ),
      ),
    );
    await settle(tester);
    await tester.enterText(
        find.descendant(
            of: find.byType(TransactionNotesTextInput),
            matching: find.byType(TextField)),
        "Snack #trip @dan \n$link ");
    await settle(tester);
    await tap(tester, scanButton(link));

    await waitFor(tester, find.byType(CompositeTransactionPage));
    CompositeDraft draft =
        tester.widget<CompositeTransactionPage>(find.byType(CompositeTransactionPage)).draft;
    expect(draft.newItemTagPks, ["trip"]);
    expect(draft.newItemPersonPks, ["dan"]);
    expect(draft.total, -50);
    expect((draft.categoryPk, draft.subCategoryPk), ("home", "cleaning"));
    expect(draft.walletPk, "card");

    await tap(tester, find.text("Send"));
    await waitFor(tester, find.text("Review Receipt"));
    // The typed amount wins over the receipt's 21.30.
    expect(find.text("Expected 50 RON"), findsOneWidget);
    expect(find.textContaining("28.70 RON not itemized"), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
    expect(draft.total, -50);
    await save(tester);
    List<Transaction> rows =
        await dbRun(tester, () => db.select(db.transactions).get());
    expect(rows.map((t) => t.amount), unorderedEquals([-6.40, -14.90, -28.70]));
    List<String> pks = [for (Transaction t in rows) t.transactionPk];
    expect(await dbRun(tester, () => db.getTagPksOfTransactions(pks)),
        {for (String pk in pks) pk: ["trip"]});
    expect(await dbRun(tester, () => db.getPersonPksOfTransactions(pks)),
        {for (String pk in pks) pk: ["dan"]});
    await closeAll(tester);
  });

  testWidgets('the composite editor asks before it replaces items, then scans',
      (tester) async {
    await openTestDatabase(tester);
    String link = attachPhoto();
    await openEditor(tester, "$link ");
    await tap(tester, scanButton(link));
    expect(files.downloads, 0);
    await tap(tester, find.text("Replace"));
    await tap(tester, find.text("Send"));
    await waitFor(tester, find.text("Review Receipt"));
    expect(filesOf(sent.single).single.$1, "image/jpeg");
    await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
    expect(find.text("Bread"), findsNothing);
    expect(find.text("CHEESE 250G"), findsOneWidget);
    expect(find.byKey(const ValueKey("receipt-photos-pending")), findsNothing);
    await closeAll(tester);
  });

  testWidgets('only Drive files show the scan button, and only where a scan can start',
      (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    String link = attachPhoto();
    await addShop(db, tester,
        "$link https://example.com/menu https://docs.google.com/document/d/abcdefghij12/edit ");
    await openShop(tester, db);
    expect(find.byType(LinkInNotes), findsNWidgets(4), reason: "Add attachment and 3 links");
    expect(find.byTooltip("Scan as Receipt"), findsOneWidget);
    expect(scanButton(link), findsOneWidget);
    await closeAll(tester);
  });

  testWidgets('a repeating transaction shows no scan button', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await addShop(db, tester, "${attachPhoto()} ",
        type: TransactionSpecialType.repetitive);
    await openShop(tester, db);
    expect(find.byType(LinkInNotes), findsNWidgets(2));
    expect(find.byTooltip("Scan as Receipt"), findsNothing);
    await closeAll(tester);
  });

  // Opens the source sheet for a transaction with the note, and returns what the scan got from it.
  Future<ReceiptPhotoSet? Function()> openSheet(WidgetTester tester, String note,
      {double textScale = 1, double width = 400, double height = 1800}) async {
    ReceiptPhotoSet? picked;
    phoneScreen(tester, width: width, height: height);
    await pumpAndOpen(
      tester,
      (context) async => picked = await pickReceiptPhotos(context, note: note),
      textScale: textScale,
    );
    await settle(tester);
    return () => picked;
  }

  testWidgets('several attachments are ticked and read together', (tester) async {
    await openTestDatabase(tester);
    String first = attachPhoto("2026-03-04-093100top.jpg");
    String table = linkTo(files.addContent("2026-03-04-093200table.csv", pdf,
        mimeType: "text/csv"));
    String second = attachPhoto("2026-03-04-093300bottom.jpg");
    ReceiptPhotoSet? Function() picked =
        await openSheet(tester, "$first $table\n$second");
    expect(find.text("top.jpg"), findsOneWidget);
    expect(find.text("Mar 4, 2026"), findsNWidgets(2));
    expect(find.text("Not an Image or PDF"), findsOneWidget);
    Button use() => tester
        .widget<Button>(find.byKey(const ValueKey("receipt-use-attached")));
    expect(use().disabled, isTrue);

    // Ticked in the other order, they still go in the order of the note.
    await tap(tester, find.byKey(const ValueKey("receipt-attached-2")));
    await tap(tester, find.byKey(const ValueKey("receipt-attached-0")));
    await tap(tester, find.byKey(const ValueKey("receipt-attached-1")));
    expect(use().disabled, isFalse);
    await tap(tester, find.byKey(const ValueKey("receipt-use-attached")));
    await settleIo(tester, until: () async => picked() != null);
    expect(picked()!.links, [first, second]);
    expect(picked()!.files.map((file) => file.name), ["top.jpg", "bottom.jpg"]);
    expect(picked()!.photos.map((photo) => photo.name),
        ["receipt-1.jpg", "receipt-2.jpg"]);
    expect(keptReceiptPhotos, same(picked()));
  });

  testWidgets('no more than three attachments can be ticked', (tester) async {
    await openTestDatabase(tester);
    await openSheet(
        tester, [for (int i = 0; i < 4; i++) attachPhoto("part-$i.jpg")].join("\n"));
    for (int i = 0; i < 4; i++) {
      await tap(tester, find.byKey(ValueKey("receipt-attached-$i")));
    }
    expect(
        tester
            .widgetList<Checkbox>(find.byType(Checkbox))
            .map((checkbox) => checkbox.value),
        [true, true, true, false]);
  });

  testWidgets('a rescan starts from the attachment, without another download',
      (tester) async {
    await openTestDatabase(tester);
    String link = attachPhoto();
    await openEditor(tester, "$link ");
    await tap(tester, scanButton(link));
    await tap(tester, find.text("Replace"));
    answers.add(http.Response("{}", 500));
    await tap(tester, find.text("Send"));
    await waitFor(tester, find.text("Couldn't scan the receipt"));
    // A failed request keeps the file, and Send tries it again.
    expect(find.text("Couldn't scan the receipt"), findsOneWidget);
    await tap(tester, find.text("Send"));
    await tap(tester, find.text("Rescan"));

    await waitFor(tester, find.byKey(const ValueKey("receipt-source-attached")));
    expect(find.byKey(const ValueKey("receipt-source-attached")), findsOneWidget);
    expect(find.byKey(const ValueKey("receipt-source-kept")), findsNothing);
    expect(find.byType(Image), findsOneWidget, reason: "the picture of the photo");
    await tap(tester, find.byKey(const ValueKey("receipt-source-attached")));
    await tap(tester, find.text("Send"));
    await waitFor(tester, find.byType(ReceiptReviewPage));
    expect(find.byType(ReceiptReviewPage), findsOneWidget);
    expect(find.byKey(const ValueKey("receipt-attach-photo")), findsNothing);
    expect(sent, hasLength(3));
    expect(files.downloads, 1);
    await closeAll(tester);
  });

  testWidgets('a photo attached elsewhere can be attached to the transaction that uses it',
      (tester) async {
    await openTestDatabase(tester);
    String link = attachPhoto();
    keptReceiptPhotos = ReceiptPhotoSet(
      files: [PickedReceiptFile(name: "receipt-1.jpg", bytes: jpeg)],
      photos: await dbRun(
          tester,
          () => prepareReceiptFiles(
              [PickedReceiptFile(name: "receipt-1.jpg", bytes: jpeg)])),
      links: [link],
    );
    await openEditor(tester, "Another purchase");
    await tap(tester, find.byKey(const ValueKey("scan-receipt")));
    await tap(tester, find.text("Replace"));
    expect(find.byKey(const ValueKey("receipt-source-attached")), findsNothing);
    await tap(tester, find.byKey(const ValueKey("receipt-source-kept")));
    await tap(tester, find.text("Send"));
    await waitFor(tester, find.text("Review Receipt"));
    expect(find.byKey(const ValueKey("receipt-attach-photo")), findsOneWidget);
    await closeAll(tester);
  });

  for (double scale in [1.0, 1.3]) {
    testWidgets('the attachment row fits 360 dp at text scale $scale', (tester) async {
      await loadAppFonts();
      FinanceDatabase db = await openTestDatabase(tester);
      String link = attachPhoto();
      await addShop(db, tester, "$link ");
      await openShop(tester, db, textScale: scale, width: 360);
      expect(tester.takeException(), isNull);
      Finder row = find.ancestor(
          of: scanButton(link), matching: find.byType(LinkInNotes));
      Rect name = tester.getRect(
          find.descendant(of: row, matching: find.text("drive.google.com")));
      List<Rect> buttons = [
        for (IconData icon in [
          Icons.photo_rounded,
          Icons.document_scanner_rounded,
          Icons.remove_rounded,
        ])
          tester.getRect(find.descendant(of: row, matching: find.byIcon(icon))),
      ];
      expect(name.right, lessThanOrEqualTo(buttons.first.left));
      for (int i = 1; i < buttons.length; i++) {
        // The icons leave room for a finger between them.
        expect(buttons[i].center.dx - buttons[i - 1].center.dx,
            greaterThanOrEqualTo(36));
      }
      expect(buttons.last.right, lessThanOrEqualTo(tester.getRect(row).right));
      if (scale == 1.0) expect(name.width, greaterThan(110));
      await closeAll(tester);
    });

    testWidgets('the source sheet with attachments fits 360 dp at text scale $scale',
        (tester) async {
      await loadAppFonts();
      await openTestDatabase(tester);
      String first = attachPhoto("2026-03-04-093100a-photo-with-a-rather-long-name.jpg");
      keptReceiptPhotos = ReceiptPhotoSet(
        files: [PickedReceiptFile(name: "receipt-1.jpg", bytes: jpeg)],
        photos: await dbRun(
            tester,
            () => prepareReceiptFiles(
                [PickedReceiptFile(name: "receipt-1.jpg", bytes: jpeg)])),
        links: [first],
      );
      await openSheet(tester, "$first ${attachPdf()} ",
          textScale: scale, width: 360, height: 1100);
      expect(tester.takeException(), isNull);
      Rect sources =
          tester.getRect(find.byKey(const ValueKey("receipt-source-attached")));
      expect(sources.left, greaterThanOrEqualTo(0));
      expect(sources.right, lessThanOrEqualTo(360));
      Rect name =
          tester.getRect(find.text("a-photo-with-a-rather-long-name.jpg"));
      expect(name.right, lessThanOrEqualTo(tester.getRect(find.byType(Image)).left));
      // The photo of the last scan starts ticked, and every source is on screen.
      expect(tester.widget<Checkbox>(find.byType(Checkbox).first).value, isTrue);
      expect(
          tester.getRect(find.byKey(const ValueKey("receipt-source-file"))).bottom,
          lessThanOrEqualTo(1100));
      await closeAll(tester);
    });
  }

  group('a file that cannot be read leaves the page as it was:', () {
    Future<void> check(
      WidgetTester tester, {
      required String link,
      required String title,
      required String message,
      required String button,
    }) async {
      FinanceDatabase db = await openTestDatabase(tester);
      await addShop(db, tester, "$link ");
      await openShop(tester, db);
      await tap(tester, scanButton(link));
      await waitFor(tester, find.text(title));
      expect(find.text(title), findsOneWidget);
      expect(find.textContaining(message), findsOneWidget);
      expect(find.text(button), findsOneWidget);
      expect(find.byType(AddTransactionPage), findsOneWidget);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      expect(sent, isEmpty);
    }

    testWidgets('offline', (tester) async {
      googleConnectionCheck = () async => false;
      await check(tester,
          link: attachPhoto(),
          title: "You're Offline",
          message: "Connect to the internet",
          button: "OK");
      await tap(tester, find.text("OK"));
      expect(find.text("You're Offline"), findsNothing);
      expect(find.byType(AddTransactionPage), findsOneWidget);
    });

    testWidgets('signed out, and Sign In goes on with the scan', (tester) async {
      attachmentDriveFiles = () async => throw "Error signing in";
      await check(tester,
          link: attachPhoto(),
          title: "Sign In to Google",
          message: "Sign in to let Cashcaval read it.",
          button: "Sign In");
      attachmentDriveFiles = () async => files;
      await tap(tester, find.text("Sign In"));
      await waitFor(tester, find.text("Ask AI"));
      expect(find.text("Ask AI"), findsOneWidget);
      await closeAll(tester);
    });

    testWidgets('deleted, or attached by Cashew', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await check(tester,
            link: linkTo("cashew-file-1"),
            title: "Couldn't Open the Attachment",
            message: "in the Android app",
            button: "OK");
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('attached by Cashew, and Give Access goes on with the scan',
        (tester) async {
      const MethodChannel picker = MethodChannel("me.cvjd.cashcaval/drive_picker");
      List<Object?> asked = [];
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(picker, null));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(picker,
          (call) async {
        asked.add(call.arguments["fileIds"]);
        files.files["cashew-file-1"] =
            (drive.File()..id = "cashew-file-1"..name = "old.pdf", "drive", false);
        files.contents["cashew-file-1"] = pdf;
        return ["cashew-file-1"];
      });
      await check(tester,
          link: linkTo("cashew-file-1"),
          title: "Couldn't Open the Attachment",
          message: "give access in Google's file picker",
          button: "Give Access");
      await tap(tester, find.text("Give Access"));
      expect(asked, [
        ["cashew-file-1"]
      ]);
      await waitFor(tester, find.text("Ask AI"));
      expect(find.text("Ask AI"), findsOneWidget);
      await closeAll(tester);
    });

    testWidgets('neither an image nor a PDF', (tester) async {
      await check(tester,
          link: linkTo(files.addContent("2026-03-04-093000table.csv", pdf,
              mimeType: "text/csv")),
          title: "Not an Image or PDF",
          message: "table.csv is neither.",
          button: "OK");
    });

    testWidgets('damaged', (tester) async {
      await check(tester,
          link: linkTo(files.addContent(
              "2026-03-04-093000photo.jpg", Uint8List.fromList([1, 2, 3]),
              mimeType: "image/jpeg")),
          title: "Couldn't open this photo",
          message: "photo.jpg",
          button: "OK");
    });

    testWidgets('Drive fails', (tester) async {
      files.readFailure = drive.DetailedApiRequestError(500, "Backend error");
      await check(tester,
          link: attachPhoto(),
          title: "Couldn't Open the Attachment",
          message: "Google Drive didn't answer.",
          button: "OK");
    });
  });
}
