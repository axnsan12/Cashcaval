import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/addTransactionPage.dart' show TransactionNotesTextInput;
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/editLabelsPage.dart' show EditLabelPopup;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/receiptPhotoUpload.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The tags of a receipt while its scan is under review: the review keeps edited lines of its own, over the
// editor that holds the shared tags (docs/features/tags-and-people.md §4.1). Data is invented.

// Dated today, because a day far in the past asks a question before the save.
final Map<String, Object?> _receipt = {
  "is_receipt": true,
  "merchant": "Harbor Grocer",
  "date": DateFormat("yyyy-MM-dd").format(DateTime.now()),
  "time": "18:12",
  "currency": "RON",
  "total": 21.30,
  "lines": [
    for ((String, double) line in [("MILK", 6.40), ("CHEESE", 14.90)])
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

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  Future<void> loadSettings({bool attachPhoto = false}) => loadTestSettings({
        "selectedWalletPk": "card",
        "receiptScanAttachPhoto": attachPhoto,
        "geminiConsent": {"receipt": "2026-01-01T00:00:00.000"},
      });

  setUp(() async {
    await loadSettings();
    keptReceiptPhotos = null;
    secretStore = MemorySecretStore()
      ..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    geminiClient = GeminiClient(
      httpClient: () => MockClient((request) async => http.Response(
            jsonEncode({
              "candidates": [
                {
                  "content": {
                    "parts": [
                      {"text": jsonEncode(_receipt)}
                    ]
                  },
                  "finishReason": "STOP",
                }
              ]
            }),
            200,
          )),
    );
    receiptFilesPicker = (_) async => [
          PickedReceiptFile(
            name: "receipt.pdf",
            bytes: Uint8List.fromList("%PDF-1.7 invented".codeUnits),
          ),
        ];
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await settle(tester);
    await tester.tap(finder);
    await settle(tester);
  }

  CompositeDraft shop() => CompositeDraft(
      walletPk: "card", date: DateTime(2026, 3, 4), name: "Shop");

  // Opens the editor on `draft` and scans the receipt into it, up to the review.
  Future<void> openReview(WidgetTester tester, CompositeDraft draft) async {
    phoneScreen(tester, height: 2600);
    await pumpAndOpen(
      tester,
      (context) =>
          pushRoute(context, CompositeTransactionPage(draft: draft)),
    );
    await settle(tester);
    await tap(tester, find.byKey(const ValueKey("scan-receipt")));
    await tap(tester, find.byKey(const ValueKey("receipt-source-file")));
    await tap(tester, find.text("Send"));
    expect(find.text("Review Receipt"), findsOneWidget);
  }

  Finder inSheet(Finder finder) =>
      find.descendant(of: find.byType(CompositeItemSheet), matching: finder);

  Future<void> openLine(WidgetTester tester, String name) =>
      tap(tester, find.text(name));

  Future<void> closeLine(WidgetTester tester) =>
      tap(tester, inSheet(find.text("Done")));

  // Makes the tag "kfc" from the note of the line whose sheet is open.
  Future<void> makeTag(WidgetTester tester) async {
    Finder note = inSheet(find.widgetWithText(TextField, "Notes"));
    await tester.ensureVisible(note);
    await tester.enterText(note, "Snack #kfc ");
    await settle(tester);
    await tap(tester, inSheet(find.text("+ #kfc")));
  }

  // Opens the editor of a tag from the open sheet and taps its delete button.
  Future<void> deleteTag(WidgetTester tester, String name) async {
    await tester.longPress(inSheet(find.text(name)).last);
    await settle(tester);
    expect(find.byType(EditLabelPopup), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey("label-delete")));
  }

  Future<void> useItemsAndSave(WidgetTester tester) async {
    await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
    await tap(tester, find.byKey(const ValueKey("composite-save")));
    expect(find.byType(CompositeTransactionPage), findsNothing);
    await dismissSnackbars(tester);
  }

  // The names of the tags in the database, and the keys of the tags that transactions link to.
  Future<List<List<String>>> stored(WidgetTester tester, FinanceDatabase db) =>
      dbRun(tester, () async => [
            [for (Tag tag in await db.select(db.tags).get()) tag.name],
            [
              for (TransactionToTagLink link
                  in await db.select(db.transactionToTagLinks).get())
                link.tagPk!
            ],
          ]);

  Future<void> addTag(WidgetTester tester, FinanceDatabase db) => dbRun(
        tester,
        () => db.into(db.tags).insert(
            TagsCompanion.insert(tagPk: Value("t-old"), name: "old", order: 0)),
      );

  testWidgets('a new shared tag stays on the receipt when one line takes it and drops it', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    Label kfc = tagStore.draft("kfc");
    CompositeDraft draft = shop()..newItemTagPks = [kfc.pk];
    draft.unsavedLabels.put(LabelKind.tag, kfc);
    await openReview(tester, draft);
    await openLine(tester, "MILK");
    await tap(tester, inSheet(find.text("#kfc")).last);
    await tap(tester, inSheet(find.text("#kfc")).last);
    await closeLine(tester);
    expect(draft.unsavedLabels.contains(kfc.pk), isTrue);
    await useItemsAndSave(tester);
    expect(await stored(tester, db), [
      ["kfc"],
      [kfc.pk, kfc.pk],
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new tag of one line stays there when another line takes it and drops it', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    CompositeDraft draft = shop();
    await openReview(tester, draft);
    await openLine(tester, "MILK");
    await makeTag(tester);
    await closeLine(tester);
    await openLine(tester, "CHEESE");
    await tap(tester, inSheet(find.text("#kfc")).last);
    await tap(tester, inSheet(find.text("#kfc")).last);
    await closeLine(tester);
    await useItemsAndSave(tester);
    var [List<String> names, List<String> links] = await stored(tester, db);
    expect(names, ["kfc"]);
    expect(links, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new tag deleted from the sheet of another line leaves every line', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    CompositeDraft draft = shop();
    await openReview(tester, draft);
    await openLine(tester, "MILK");
    await makeTag(tester);
    await closeLine(tester);
    await openLine(tester, "CHEESE");
    await deleteTag(tester, "#kfc");
    await closeLine(tester);
    await useItemsAndSave(tester);
    expect(await stored(tester, db), [isEmpty, isEmpty]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a stored tag deleted from the sheet of another line leaves every line', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await addTag(tester, db);
    await openReview(tester, shop());
    await openLine(tester, "MILK");
    await tap(tester, inSheet(find.text("#old")).last);
    await closeLine(tester);
    await openLine(tester, "CHEESE");
    await deleteTag(tester, "#old");
    await tap(tester, find.text("Delete").last);
    await closeLine(tester);
    await useItemsAndSave(tester);
    expect(await stored(tester, db), [isEmpty, isEmpty]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tag deleted elsewhere while the review is open leaves its lines', (tester) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await addTag(tester, db);
    await openReview(tester, shop());
    await openLine(tester, "MILK");
    await tap(tester, inSheet(find.text("#old")).last);
    await closeLine(tester);
    // Runs in the page's own zone, as a sync does.
    unawaited(tagStore.delete("t-old"));
    await settle(tester);
    await settle(tester);
    await useItemsAndSave(tester);
    expect(await stored(tester, db), [isEmpty, isEmpty]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new tag of a review that was closed is gone from the editor', (tester) async {
    await openTestDatabase(tester);
    CompositeDraft draft = shop();
    await openReview(tester, draft);
    await openLine(tester, "MILK");
    await makeTag(tester);
    await closeLine(tester);
    expect(draft.unsavedLabels.of(LabelKind.tag), hasLength(1));
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text("Review Receipt"), findsNothing);
    expect(draft.unsavedLabels.of(LabelKind.tag), isEmpty);
    expect(find.text("#kfc"), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('new tags and people are created once, and stay linked when the photo\'s link goes in the note',
      (tester) async {
    await loadSettings(attachPhoto: true);
    Completer<String> link = Completer();
    ReceiptPhotoUploader uploader = receiptPhotoUploader;
    addTearDown(() => receiptPhotoUploader = uploader);
    receiptPhotoUploader = (photo,
            {required mayAskForAccess, required cancellation, required onSent}) =>
        link.future;
    FinanceDatabase db = await openTestDatabase(tester);
    CompositeDraft draft = shop();
    await openReview(tester, draft);
    await openLine(tester, "MILK");
    await makeTag(tester);
    await closeLine(tester);
    await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
    Finder note = find.descendant(
      of: find.byType(TransactionNotesTextInput),
      matching: find.byType(TextField),
    );
    await tester.ensureVisible(note);
    await tester.enterText(note, "Groceries #weekly @ana ");
    await settle(tester);
    await tap(tester, find.text("+ #weekly"));
    await tap(tester, find.text("+ @ana"));
    await tap(tester, find.byKey(const ValueKey("composite-save")));

    // The labels of each item by name, and the names of all labels.
    Future<List<Object>> labels() => dbRun(tester, () async {
          Map<String, String> tags = {
            for (Tag tag in await db.select(db.tags).get()) tag.tagPk: tag.name
          };
          Map<String, String> people = {
            for (Person person in await db.select(db.people).get())
              person.personPk: person.name
          };
          return [
            tags.values.toSet().length == tags.length ? tags.values.toSet() : tags,
            people.values.toList(),
            {
              for (Transaction t in await db.select(db.transactions).get())
                t.name: {
                  for (String pk in await db.getTagPksOfTransaction(t.transactionPk)) tags[pk],
                  for (String pk in await db.getPersonPksOfTransaction(t.transactionPk)) people[pk],
                }
            },
          ];
        });
    Future<String> savedNote() async =>
        (await dbRun(tester, () => db.select(db.compositeTransactions).get())).single.note;
    List<Object> expected = [
      {"kfc", "weekly"},
      ["ana"],
      {
        "MILK": {"kfc", "weekly", "ana"},
        "CHEESE": {"weekly", "ana"},
      },
    ];

    expect(find.text("Uploading Receipt Photo"), findsOneWidget);
    expect(await labels(), expected);
    expect(await savedNote(), startsWith("Groceries #weekly @ana"));

    link.complete("https://drive.google.com/file/d/invented/view");
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsNothing);
    expect(await savedNote(), "Groceries #weekly @ana\nhttps://drive.google.com/file/d/invented/view");
    expect(await labels(), expected);
    expect(tester.takeException(), isNull);
    await dismissSnackbars(tester);
  });
}
