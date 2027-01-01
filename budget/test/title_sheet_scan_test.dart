import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show PlatformOS, debugPlatform, pushRoute;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_secret_store.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/file_storage.dart';
import 'helpers/settle_io.dart' show appears, settleIo;
import 'helpers/widget_harness.dart';

// Scan Receipt on the sheet "Enter Title", which "+" opens (docs/features/transaction-editor.md §4). Data is invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final Finder sheet = find.byType(SelectTitle);
  final Finder scan = find.byKey(const ValueKey("title-sheet-scan-receipt"));
  final Finder calendar = find.byKey(const ValueKey("title-sheet-date"));
  final Finder fileSource = find.byKey(const ValueKey("receipt-source-file"));

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card", "receiptScanAttachPhoto": false});
    secretStore = MemorySecretStore()..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    keptReceiptPhotos = null;
    await connectTestFiles();
    receiptFilesPicker = (_) async => [
          PickedReceiptFile(
              name: "receipt.pdf", bytes: Uint8List.fromList(utf8.encode("%PDF-1.7 invented receipt")))
        ];
    Map<String, Object?> answer = {
      "is_receipt": true,
      "merchant": "Supermarket",
      "date": "2026-03-03",
      "time": "18:12",
      "currency": "RON",
      "total": 14.90,
      "lines": [
        {
          "text": "CHEESE 250G",
          "kind": "item",
          "quantity": null,
          "unit": null,
          "unit_price": null,
          "amount": 14.90,
          "category": "c1",
          "confidence": "high",
        }
      ],
    };
    geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async => http.Response(
            jsonEncode({
              "candidates": [
                {
                  "content": {
                    "parts": [
                      {"text": jsonEncode(answer)}
                    ]
                  },
                  "finishReason": "STOP",
                }
              ]
            }),
            200)));
  });

  AddTransactionPage newPage({
    DateTime? date,
    bool? income,
    TransactionSpecialType? type,
    List<SharedFile> files = const [],
    StartWithItems? start,
  }) =>
      AddTransactionPage(
        selectedDate: date,
        selectedIncome: income,
        selectedType: type,
        sharedFiles: files,
        startWithItems: start,
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
      );

  Future<void> open(WidgetTester tester, AddTransactionPage page) async {
    phoneScreen(tester, width: 360, height: 1600);
    await openTestDatabase(tester);
    await pumpAndOpen(tester, (context) => pushRoute(context, page));
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> type(WidgetTester tester, String title) async {
    await tester.enterText(find.descendant(of: sheet, matching: find.byType(EditableText)).first, title);
    await settle(tester);
  }

  // Goes from the sheet of sources through the review, and takes its items.
  Future<void> finishScan(WidgetTester tester) async {
    await tap(tester, fileSource);
    await tap(tester, find.text("Agree and Send"));
    expect(find.text("Review Receipt"), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey("receipt-use-items")));
  }

  String titleOnPage(WidgetTester tester) =>
      tester.widget<TitleInput>(find.byType(TitleInput)).titleInputController!.text;
  DateTime dayOnPage(WidgetTester tester) =>
      DateUtils.dateOnly(tester.widget<DateButton>(find.byType(DateButton).last).initialSelectedDate);

  testWidgets('scans on the page, and the typed title stays', (tester) async {
    await open(tester, newPage());
    expect(find.byTooltip("Scan Receipt"), findsWidgets);
    expect(tester.getRect(scan).right, lessThanOrEqualTo(tester.getRect(calendar).left));
    expect(tester.getCenter(scan).dy, tester.getCenter(calendar).dy);
    await type(tester, "Groceries for Mira");
    await tap(tester, scan);
    expect(sheet, findsNothing);
    expect(fileSource, findsOneWidget);
    await finishScan(tester);
    TransactionItemsBox box = tester.widget(find.byType(TransactionItemsBox));
    expect([for (var item in box.items.draft.items) (item.name, item.amount)], [("CHEESE 250G", -14.90)]);
    expect(titleOnPage(tester), "Groceries for Mira");
    // The user picked no day, so the page takes the one of the receipt.
    expect(dayOnPage(tester), DateTime(2026, 3, 3));
  });

  testWidgets('a day that was picked on the sheet stays, and an empty title takes the shop', (tester) async {
    await open(tester, newPage());
    await tap(tester, calendar);
    await tap(tester, find.text("Next"));
    await tap(tester, find.text("Set"));
    expect(calendar, findsNothing);
    DateTime picked = dayOnPage(tester);
    await tap(tester, scan);
    await finishScan(tester);
    expect(dayOnPage(tester), picked);
    expect(picked, isNot(DateTime(2026, 3, 3)));
    expect(titleOnPage(tester), "Supermarket");
  });

  testWidgets('stopping the scan leaves the page with what was entered, and no further step', (tester) async {
    await open(tester, newPage());
    await type(tester, "Groceries for Mira");
    await tap(tester, scan);
    Navigator.of(tester.element(fileSource)).pop();
    await settle(tester);
    expect(sheet, findsNothing);
    expect(fileSource, findsNothing);
    expect(titleOnPage(tester), "Groceries for Mira");
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(ModalRoute.of(tester.element(find.byType(AddTransactionPage)))!.isCurrent, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('a tap right after typing leaves the next sheet alone', (tester) async {
    await open(tester, newPage());
    await type(tester, "Groceries");
    await tester.enterText(find.descendant(of: sheet, matching: find.byType(EditableText)).first, "G");
    await tester.pump();
    await tester.tap(scan);
    await settle(tester, rounds: 12);
    expect(tester.takeException(), isNull);
    expect(sheet, findsNothing);
    expect(tester.getRect(fileSource).bottom, lessThanOrEqualTo(1600));
    expect(titleOnPage(tester), "G");
  });

  testWidgets('works after another step, and ends the steps', (tester) async {
    appStateSettings["addTransactionOrder"] = [
      promptDate,
      promptTitle,
      ...defaultAddTransactionOrder.where((key) => key != promptDate && key != promptTitle),
    ];
    appStateSettings[promptDate] = true;
    await open(tester, newPage());
    await tap(tester, find.text("Set Title"));
    await tap(tester, scan);
    await finishScan(tester);
    expect(dayOnPage(tester), DateUtils.dateOnly(DateTime.now()));
    expect(ModalRoute.of(tester.element(find.byType(AddTransactionPage)))!.isCurrent, isTrue);
  });

  testWidgets('stays without the calendar', (tester) async {
    appStateSettings["askForDateTimeWithTitle"] = false;
    await open(tester, newPage());
    expect(calendar, findsNothing);
    expect(scan, findsOneWidget);
  });

  testWidgets('stays with a day that the page opened with, for an income', (tester) async {
    await open(tester, newPage(date: DateTime(2026, 5, 4), income: true));
    expect(calendar, findsNothing);
    await tap(tester, scan);
    expect(fileSource, findsOneWidget);
  });

  testWidgets('is not there for a type that has no items', (tester) async {
    await open(tester, newPage(type: TransactionSpecialType.credit));
    expect(sheet, findsOneWidget);
    expect(scan, findsNothing);
    expect(calendar, findsOneWidget);
  });

  testWidgets('is gone once the user hides it', (tester) async {
    await tester.runAsync(() => setAiFeature(AiFeature.receiptScan, false));
    await open(tester, newPage());
    expect(sheet, findsOneWidget);
    expect(scan, findsNothing);
  });

  testWidgets('without a key, says what the scan needs', (tester) async {
    secretStore = MemorySecretStore();
    await tester.runAsync(loadLinkedAiProviders);
    await open(tester, newPage());
    await tap(tester, scan);
    expect(fileSource, findsNothing);
    expect(find.text("Open AI Settings"), findsOneWidget);
    await tap(tester, find.text("Don't show again"));
    expect(find.byKey(const ValueKey("add-page-scan-receipt")), findsNothing);
    expect(find.byType(AddTransactionPage), findsOneWidget);
  });

  group('with shared files', () {
    SharedFile photo(int i) =>
        SharedFile(name: "page-$i.png", bytes: img.encodePng(img.Image(width: 60, height: 80)));

    testWidgets('scans them', (tester) async {
      await open(tester, newPage(files: [photo(1), photo(2)]));
      await tester.tap(scan);
      await settleIo(tester, until: () async => keptReceiptPhotos != null);
      expect([for (PickedReceiptFile f in keptReceiptPhotos!.files) f.name], ["page-1.png", "page-2.png"]);
      expect(fileSource, findsNothing);
    });

    testWidgets('looks disabled for too many, and says why', (tester) async {
      await open(tester, newPage(files: [for (int i = 0; i < 4; i++) photo(i)]));
      expect(tester.widget<Opacity>(find.ancestor(of: scan, matching: find.byType(Opacity)).first).opacity,
          lessThan(1));
      await tester.tap(scan);
      await settleIo(tester, until: appears(find.text("Up to 3 photos")));
      expect(keptReceiptPhotos, isNull);
      await dismissSnackbars(tester);
    });
  });

  testWidgets('a page that opens with a scan has no sheet for the title', (tester) async {
    await open(tester, newPage(start: const StartWithItems(scan: true)));
    expect(sheet, findsNothing);
    expect(fileSource, findsOneWidget);
  });

  group('the line of the title', () {
    Future<void> openSheet(WidgetTester tester,
        {required String language, double textScale = 1, DateTime? date, bool withScan = true}) async {
      TextEditingController note = TextEditingController();
      addTearDown(note.dispose);
      await initializeDateFormatting(language);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => openBottomSheet(
                context,
                popupWithKeyboard: true,
                SelectTitle(
                  setSelectedTitle: (_) {},
                  setSelectedNote: (_) {},
                  setSelectedCategory: (_) {},
                  setSelectedSubCategory: (_) {},
                  setSelectedDateTime: (_) {},
                  selectedDate: date,
                  noteInputController: note,
                  setSelectedNoteController: (_, {bool setInput = true}) {},
                  next: () {},
                  onScanReceipt: withScan ? () {} : null,
                ),
              ),
              child: const Text("open"),
            ),
          ),
        ),
        textScale: textScale,
        locale: Locale(language),
      );
      await tap(tester, find.text("open"));
      expect(tester.takeException(), isNull);
    }

    // Returns the title, after checking that all of it shows.
    Rect wholeTitle(WidgetTester tester, String text) {
      Finder title = find.descendant(of: sheet, matching: find.text(text));
      RenderParagraph paragraph =
          tester.renderObject(find.descendant(of: title, matching: find.byType(RichText)).first);
      expect(paragraph.didExceedMaxLines, isFalse);
      return tester.getRect(title);
    }

    testWidgets('has only the calendar for the bill splitter, which scans nothing', (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      await openSheet(tester, language: "en", withScan: false);
      expect(scan, findsNothing);
      expect(calendar, findsOneWidget);
    });

    for (var (String language, String text) in [("en", "Enter Title"), ("ro", "Introduceți Titlul")]) {
      for (double textScale in [1.0, 1.5]) {
        testWidgets('has room for two buttons in $language, at text scale $textScale', (tester) async {
          phoneScreen(tester, width: 360, height: 800);
          await openSheet(tester, language: language, textScale: textScale);
          Rect title = wholeTitle(tester, text);
          expect(title.right, lessThanOrEqualTo(tester.getRect(scan).left));
          expect(tester.getRect(scan).right, lessThanOrEqualTo(tester.getRect(calendar).left));
          expect(tester.getRect(calendar).right, lessThanOrEqualTo(360));
          if (textScale == 1) expect(title.height, lessThan(50), reason: "one line");
          expect(title.bottom, lessThanOrEqualTo(tester.getRect(find.byType(EditableText).first).top));
        });
      }
    }

    testWidgets('keeps the button off the picked day on a wide screen, with the keyboard open', (tester) async {
      debugPlatform = PlatformOS.isAndroid;
      addTearDown(() => debugPlatform = null);
      phoneScreen(tester, width: 820, height: 384);
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      await openSheet(tester, language: "en", date: DateTime(2026, 5, 4));
      wholeTitle(tester, "Enter Title");
      expect(calendar, findsNothing);
      Rect button = tester.getRect(scan);
      expect(button.bottom, lessThanOrEqualTo(tester.getRect(find.byType(DateButton)).top));
      expect(button.right, lessThanOrEqualTo(tester.getRect(find.byTooltip("Close")).left));
      Rect field = tester.getRect(find.byType(EditableText).first);
      expect(field.bottom, lessThanOrEqualTo(184), reason: "above the keyboard");
      expect(field.top, greaterThanOrEqualTo(0));
    });
  });
}
