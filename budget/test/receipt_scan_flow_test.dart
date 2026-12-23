import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/compositeTransactionPage.dart';
import 'package:budget/pages/receiptReviewPage.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/gemini/geminiClient.dart';
import 'package:budget/struct/gemini/geminiRequest.dart';
import 'package:budget/struct/gemini/geminiSettings.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/category_picker.dart';
import 'helpers/widget_harness.dart';

class FakeSecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

TransactionWallet wallet(String pk, String name, String currency) =>
    TransactionWallet(
      walletPk: pk,
      name: name,
      colour: "#ff0000",
      dateCreated: DateTime(2026),
      order: 0,
      currency: currency,
      decimals: 2,
      archived: false,
    );

Map<String, Object?> line(String text, double amount,
        {String kind = "item",
        double? quantity,
        double? unitPrice,
        String? category,
        String confidence = "high"}) =>
    {
      "text": text,
      "kind": kind,
      "quantity": quantity,
      "unit": null,
      "unit_price": unitPrice,
      "amount": amount,
      "category": category,
      "confidence": confidence,
    };

// An invented receipt. Its lines add up to the total.
Map<String, Object?> receiptAnswer({String currency = "USD", double total = 84.20}) => {
      "is_receipt": true,
      "merchant": "Supermarket",
      "date": "2026-03-03",
      "time": "18:12",
      "currency": currency,
      "total": total,
      "lines": [
        line("MILK 1.5% 1L", 6.40, quantity: 2, unitPrice: 3.20, category: "c1"),
        line("CHEESE 250G", 14.90, category: "c1"),
        line("DISCOUNT CHEESE", -2.00, kind: "discount"),
        line("DISH SOAP LEMON", 6.90, category: "c2"),
        line("PAPER TWL 2R", 11.40, category: "c1", confidence: "low"),
        line("BREAD AND BUTTER", 46.60, category: "c1"),
      ],
    };

String geminiBody(Object answer) => jsonEncode({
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
    });

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late FakeSecretStore store;
  late List<http.Request> sent;
  final DateTime when = DateTime(2026, 3, 4, 9, 30);
  final AllWallets wallets = AllWallets(
    list: [wallet("card", "Card", "usd"), wallet("euro", "Euro card", "eur")],
    indexedByPk: {
      "card": wallet("card", "Card", "usd"),
      "euro": wallet("euro", "Euro card", "eur"),
    },
  );
  final Uint8List pdf = Uint8List.fromList("%PDF-1.7 invented receipt".codeUnits);

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() {
    keptReceiptPhotos = null;
    store = FakeSecretStore()..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    secretStore = store;
    sent = [];
    geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
              sent.add(request);
              return http.Response(geminiBody(receiptAnswer()), 200);
            }));
    receiptFilesPicker =
        (_) async => [PickedReceiptFile(name: "e-receipt.pdf", bytes: pdf)];
  });

  Future<void> seed(WidgetTester tester, {double charge = -84.20}) async {
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    await tester.runAsync(() async {
      for ((String, String, String) w in [
        ("card", "Card", "usd"),
        ("euro", "Euro card", "eur"),
      ]) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(w.$1), name: w.$2, order: 0, currency: Value(w.$3)));
      }
      int order = 0;
      for ((String, String) c in [
        ("0", "Balance Correction"),
        ("food", "Groceries"),
        ("home", "Household"),
      ]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c.$1), name: c.$2, order: order++));
      }
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value("shop"),
            name: "Supermarket",
            amount: charge,
            note: "",
            categoryFk: "food",
            walletFk: Value("card"),
            paid: Value(true),
            dateCreated: Value(when),
          ));
    });
  }

  // Pumps a page with a button that runs `open`, and taps it.
  Future<void> pumpAndOpen(WidgetTester tester,
      Future<void> Function(BuildContext context) open,
      {Map<String, dynamic> settings = const {}}) async {
    await loadTestSettings({"selectedWalletPk": "card", ...settings});
    tester.view.physicalSize = const Size(500, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(EasyLocalization(
      supportedLocales: const [Locale("en")],
      path: "unused",
      assetLoader: const EnglishTranslations(),
      fallbackLocale: const Locale("en"),
      child: Builder(
        builder: (context) => MultiProvider(
          providers: [
            Provider<AllWallets>.value(value: wallets),
            Provider<AllTags>.value(value: AllTags(list: [], byTransactionPk: {})),
            Provider<AllPeople>.value(
              value: AllPeople(list: [], byTransactionPk: {}),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navigatorKey,
            theme: getLightTheme(),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => Stack(
                children: [child!, GlobalSnackbar(key: snackbarKey)]),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => open(context),
                  child: const Text("open"),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await settle(tester);
    await tester.tap(find.text("open"));
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(Container());
      await tester.pump(const Duration(seconds: 1));
      await db.close();
      await tester.pump(const Duration(seconds: 1));
    });
  }

  Future<Transaction?> row(String pk) async =>
      (await db.select(db.transactions)..where((t) => t.transactionPk.equals(pk)))
          .getSingleOrNull();

  testWidgets('a scan sends nothing before Send, then fills the split from the review',
      (tester) async {
    await seed(tester);
    Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
    await pumpAndOpen(
        tester, (context) => openSplitEditor(context, shop, scan: true),
        settings: {"receiptScanAttachPhoto": false});

    // The editor opens with the source sheet over it.
    expect(find.text("Split into Items"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
    await settle(tester);

    // The Ask Gemini sheet lists the file and the category names; nothing has gone out yet.
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.text("Share Category Names"), findsOneWidget);
    expect(find.text("Category names"), findsOneWidget);
    expect(sent, isEmpty);
    await tester.tap(find.text("Agree and Send"));
    await settle(tester);

    expect(sent, hasLength(1));
    Map body = jsonDecode(sent.single.body);
    List parts = body["contents"][0]["parts"];
    expect(parts.first["text"], contains("c1: Groceries"));
    expect(parts.first["text"], contains("c2: Household"));
    expect(parts.last["inlineData"]["mimeType"], "application/pdf");
    expect(base64Decode(parts.last["inlineData"]["data"]), pdf);
    expect(sent.single.headers["x-goog-api-key"], "fake-gemini-key-1234");
    expect(appStateSettings["receiptScanShareCategories"], isTrue);

    // The review: the charge is kept, the lines add up to it, the discount merged into the cheese.
    expect(find.text("Review Receipt"), findsOneWidget);
    expect(find.text("Supermarket"), findsWidgets);
    expect(find.byKey(const ValueKey("receipt-mismatch")), findsNothing);
    expect(find.textContaining("✓"), findsOneWidget);
    expect(find.text("CHEESE 250G"), findsOneWidget);
    expect(find.text("DISCOUNT CHEESE"), findsNothing);
    await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
    await settle(tester);

    // Back in the editor, nothing is saved yet.
    expect(find.text("Review Receipt"), findsNothing);
    expect(find.text("MILK 1.5% 1L"), findsOneWidget);
    expect(find.text("5 items · 2 categories"), findsOneWidget);
    expect(find.byKey(const ValueKey("not-itemized")), findsNothing);
    expect((await tester.runAsync<Transaction?>(() => row("shop")))!.compositeFk,
        isNull);

    await tester.tap(find.byKey(const ValueKey("composite-save")));
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsNothing);
    Transaction adopted = (await tester.runAsync<Transaction?>(() => row("shop")))!;
    expect(adopted.compositeFk, isNotNull);
    List<Transaction> items =
        (await tester.runAsync(() => itemsOf(db, adopted.compositeFk!)))!;
    expect(items.map((t) => t.name), [
      "MILK 1.5% 1L",
      "CHEESE 250G",
      "DISH SOAP LEMON",
      "PAPER TWL 2R",
      "BREAD AND BUTTER",
    ]);
    expect(items.map((t) => t.amount), [-6.40, -12.90, -6.90, -11.40, -46.60]);
    expect(items.first.quantity, 2);
    expect(items.first.unitPrice, closeTo(3.20, 1e-9));
    expect(items[2].categoryFk, "home");
    expect(items.every((t) => t.dateCreated == when), isTrue,
        reason: "a split keeps the charge's date");
  });

  // Opens a new composite that starts with a scan, and picks the file on the source sheet.
  Future<void> openScan(WidgetTester tester,
      {Map<String, dynamic> settings = const {}}) async {
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        CompositeTransactionPage(
          draft: CompositeDraft(walletPk: "card", date: when),
          startWithScan: true,
        ),
      ),
      settings: {
        "geminiConsent": {"receipt": "2026-01-01T00:00:00.000"},
        ...settings,
      },
    );
    await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
    await settle(tester);
  }

  // Answers each request with the next of `responses`.
  void answerWith(List<http.Response> responses) {
    geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
              sent.add(request);
              return responses.removeAt(0);
            }));
  }

  http.Response noReceipt() => http.Response(
      geminiBody({"is_receipt": false, "lines": []}), 200);

  testWidgets('a photo without a receipt stays on the sheet and offers another photo',
      (tester) async {
    await seed(tester);
    answerWith([noReceipt()]);
    await openScan(tester);
    await tester.tap(find.text("Send"));
    await settle(tester);
    expect(find.text("Couldn't read a receipt in this photo"), findsOneWidget);
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.text("Send"), findsOneWidget);

    await tester.tap(find.text("Pick Another Photo"));
    await settle(tester);
    expect(find.byKey(const ValueKey("receipt-source-file")), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
    await settle(tester);
    expect(find.byKey(const ValueKey("gemini-error")), findsNothing);
    await tester.tap(find.text("Cancel").last);
    await settle(tester);
    expect(sent, hasLength(1), reason: "Cancel on the sheet sends nothing");
    expect(find.text("Add Transaction"), findsOneWidget);
    expect(find.text("0 items"), findsOneWidget);
  });

  testWidgets('a failed scan keeps the photo and the choices, and Send tries again',
      (tester) async {
    await seed(tester);
    int picked = 0;
    receiptFilesPicker = (_) async {
      picked++;
      return [PickedReceiptFile(name: "e-receipt.pdf", bytes: pdf)];
    };
    answerWith([
      http.Response("{}", 500),
      http.Response("<html>", 200),
      http.Response(geminiBody(receiptAnswer()), 200),
    ]);
    await openScan(tester);
    await tester.tap(find.text("Share Category Names"));
    await settle(tester);

    for (String message in [
      "Gemini didn't answer. Try again later.",
      "Gemini's answer couldn't be read, so Cashcaval didn't use it.",
    ]) {
      await tester.tap(find.text("Send"));
      await settle(tester);
      expect(find.text("Couldn't scan the receipt"), findsOneWidget);
      expect(find.text(message), findsOneWidget);
      expect(find.text("Category names"), findsNothing);
      expect(appStateSettings["receiptScanShareCategories"], isTrue,
          reason: "the switch is remembered once a scan succeeds");
    }

    await tester.tap(find.text("Send"));
    await settle(tester);
    expect(find.text("Review Receipt"), findsOneWidget);
    expect(sent, hasLength(3));
    expect(sent.map((request) => request.body).toSet(), hasLength(1));
    expect(picked, 1);
    expect(appStateSettings["receiptScanShareCategories"], isFalse);
  });

  testWidgets('the review waits until a page that opened over the scan is closed', (tester) async {
    await seed(tester);
    Completer<http.Response> late = Completer();
    geminiClient =
        GeminiClient(httpClient: () => MockClient((request) => late.future));
    await openScan(tester);
    await tester.tap(find.text("Send"));
    await settle(tester);
    navigatorKey.currentState!.push(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text("On top"))));
    await settle(tester);

    late.complete(http.Response(geminiBody(receiptAnswer()), 200));
    await settle(tester);
    expect(find.text("On top"), findsOneWidget);
    expect(find.text("Review Receipt"), findsNothing);

    navigatorKey.currentState!.pop();
    await settle(tester);
    expect(find.text("On top"), findsNothing);
    expect(find.text("Review Receipt"), findsOneWidget);
    expect(find.text("CHEESE 250G"), findsOneWidget);
  });

  testWidgets('a model picked on the sheet reads the receipt, and a rescan starts from it',
      (tester) async {
    await seed(tester);
    await openScan(tester);
    expect(find.text("gemini-flash-lite-latest"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("gemini-send-model")));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("gemini-model-gemini-flash-latest")));
    await settle(tester);
    await tester.tap(find.text("Send"));
    await settle(tester);
    expect(sent.single.url.path, endsWith("gemini-flash-latest:generateContent"));

    await tester.tap(find.text("Rescan"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("receipt-source-kept")));
    await settle(tester);
    expect(find.text("gemini-flash-latest"), findsOneWidget);
    expect(currentGeminiModel(), "gemini-flash-lite-latest");
    await tester.tap(find.text("Cancel").last);
    await settle(tester);
  });

  testWidgets('a scan that was closed offers its photo again, until a receipt uses it',
      (tester) async {
    await seed(tester);
    int picked = 0;
    receiptFilesPicker = (_) async {
      picked++;
      return [PickedReceiptFile(name: "e-receipt.pdf", bytes: pdf)];
    };
    await openScan(tester);
    // A tap outside closes the sheet that waits for Send.
    await tester.tapAt(const Offset(250, 20));
    await settle(tester);
    expect(find.text("Ask Gemini"), findsNothing);
    expect(sent, isEmpty);

    await tester.tap(find.text("Scan Receipt"));
    await settle(tester);
    expect(find.text("Use the Last Photo"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("receipt-source-kept")));
    await settle(tester);
    expect(picked, 1);
    await tester.tap(find.text("Send"));
    await settle(tester);
    expect(base64Decode(jsonDecode(sent.single.body)["contents"][0]["parts"].last
        ["inlineData"]["data"]), pdf);

    // Going back from the review still leaves the photo for another try.
    expect(keptReceiptPhotos, isNotNull);
    await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
    await settle(tester);
    expect(keptReceiptPhotos, isNull);
  });

  testWidgets('saving the transaction that a scan was started in drops its photo',
      (tester) async {
    await seed(tester);
    await openScan(tester, settings: {"receiptScanAttachPhoto": false});
    await tester.tap(find.text("Send"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
    await settle(tester);

    // A second scan replaces the items' photo and is closed before Send.
    await tester.tap(find.text("Scan Receipt"));
    await settle(tester);
    await tester.tap(find.text("Replace"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
    await settle(tester);
    await tester.tap(find.text("Cancel").last);
    await settle(tester);
    expect(keptReceiptPhotos, isNotNull);

    await tester.tap(find.byKey(const ValueKey("composite-save")));
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsNothing);
    expect(keptReceiptPhotos, isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a transaction saved without a scan leaves the kept photo', (tester) async {
    await seed(tester);
    ReceiptPhotoSet kept = const ReceiptPhotoSet(files: [], photos: []);
    keptReceiptPhotos = kept;
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        CompositeTransactionPage(
          draft: CompositeDraft(walletPk: "card", date: when, items: [
            CompositeItemDraft(
                name: "Bread",
                amount: -9.50,
                kind: CompositeItemKind.expense,
                categoryPk: "food"),
            CompositeItemDraft(
                name: "Milk",
                amount: -6.40,
                kind: CompositeItemKind.expense,
                categoryPk: "food"),
          ]),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey("composite-save")));
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsNothing);
    expect(keptReceiptPhotos, same(kept));
    await dismissSnackbars(tester);
  });

  testWidgets('a photo that came in after a restart is offered in a message and in the next scan',
      (tester) async {
    await seed(tester);
    lostReceiptFilesReader =
        () async => [PickedReceiptFile(name: "camera.pdf", bytes: pdf)];
    addTearDown(() => lostReceiptFilesReader = readLostReceiptFiles);
    await pumpAndOpen(tester, (_) => offerLostReceiptPhotos());
    expect(find.text("Your receipt photo is still here"), findsOneWidget);
    await tester.tap(find.text("Your receipt photo is still here"));
    await settle(tester);
    expect(find.byType(CompositeTransactionPage), findsOneWidget);
    expect(find.text("Use the Last Photo"), findsOneWidget);
    await tester.tapAt(const Offset(250, 20));
    await settle(tester);
    await dismissSnackbars(tester);
  });

  testWidgets('the source sheet with kept photos fits 360 dp at text scale 1.5',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await seed(tester);
    Uint8List photo = img.encodeJpg(img.Image(width: 30, height: 60));
    keptReceiptPhotos = ReceiptPhotoSet(files: const [], photos: [
      for (int i = 1; i <= 3; i++)
        GeminiAttachment(
            name: "receipt-$i.jpg", mimeType: "image/jpeg", bytes: photo),
    ]);
    await pumpAndOpen(tester, (context) async {
      tester.view.physicalSize = const Size(360, 1400);
      await pickReceiptPhotos(context);
    });
    expect(tester.takeException(), isNull);
    expect(find.text("Use the Last Photos"), findsOneWidget);
    expect(find.byType(Image), findsNWidgets(3));
    Rect button = tester.getRect(find.byKey(const ValueKey("receipt-source-kept")));
    for (int i = 0; i < 3; i++) {
      Rect picture = tester.getRect(find.byType(Image).at(i));
      expect(button.contains(picture.topLeft), isTrue);
      expect(button.contains(picture.bottomRight), isTrue);
    }
    await tester.tapAt(const Offset(180, 10));
    await settle(tester);
  });

  group('review page', () {
    // Opens the review for `answer` on `draft` and returns what it popped.
    Future<ReceiptReviewResult?> review(
      WidgetTester tester,
      CompositeDraft draft,
      Map<String, Object?> answer, {
      required Future<void> Function() act,
      Map<String, dynamic> settings = const {},
    }) async {
      ReceiptReviewResult? popped;
      List<TransactionCategory> categories =
          (await tester.runAsync(() => db.getAllCategories(includeSubCategories: true)))!;
      ReceiptCategoryKeys keys = ReceiptCategoryKeys.of(categories);
      await pumpAndOpen(
        tester,
        (context) async {
          dynamic result = await pushRoute(
            context,
            ReceiptReviewPage(
              result: parseReceipt(answer),
              request: buildReceiptRequest([], categories: keys, model: "m"),
              draft: draft,
              keys: keys,
              fallback: const ReceiptCategoryChoice("food"),
            ),
          );
          popped = result is ReceiptReviewResult ? result : null;
        },
        settings: settings,
      );
      await act();
      return popped;
    }

    testWidgets('shows a gap as Not itemized, folds by category and remembers the choices',
        (tester) async {
      await seed(tester);
      Map<String, Object?> answer = receiptAnswer(total: 84.70);
      ReceiptReviewResult? result = await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        answer,
        act: () async {
          expect(find.byKey(const ValueKey("receipt-mismatch")), findsOneWidget);
          expect(find.text("0.50 USD not itemized"), findsOneWidget);
          expect(find.textContaining("The difference goes to the rest item."),
              findsOneWidget);

          await tester.tap(find.text("By Category"));
          await settle(tester);
          expect(appStateSettings["receiptScanDetail"], "categories");
          // The folded item, and the receipt's own category in the header card.
          expect(find.text("Groceries"), findsNWidgets(2));
          expect(find.text("4 lines"), findsOneWidget);
          expect(find.text("Household"), findsOneWidget);

          // The switch changes this scan only; Gemini settings hold the default.
          await tester.tap(find.byKey(const ValueKey("receipt-attach-photo")));
          await settle(tester);
          expect(appStateSettings["receiptScanAttachPhoto"], isTrue);

          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(result!.rescan, isFalse);
      expect(result.attachPhotos, isFalse);
      expect(result.date, DateTime(2026, 3, 3, 18, 12));
      expect(result.items!.map((i) => i.name), ["Groceries", "Household"]);
      expect(result.items!.map((i) => i.amount), [-77.30, -6.90]);
      expect(result.items!.first.note,
          "MILK 1.5% 1L\nCHEESE 250G (14.90 USD, discount −2.00 USD)\nPAPER TWL 2R\nBREAD AND BUTTER");
      expect(result.category, isNull, reason: "the user picked none for the receipt");
    });

    testWidgets('a corrected category is learned and survives keeping discounts apart',
        (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        receiptAnswer(),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          await tester.tap(find.text("PAPER TWL 2R"));
          await settle(tester);
          await tester.tap(find.byKey(const ValueKey("category-heading")));
          await settle(tester);
          await tester.tap(categoryInPicker("home"));
          await settle(tester);
          await tester.tap(find.descendant(
              of: find.byType(CompositeItemSheet), matching: find.text("Done")));
          await settle(tester);

          await tester.tap(find.byIcon(Icons.more_vert_rounded));
          await settle(tester);
          await tester.tap(find.text("Separate Discounts"));
          await settle(tester);
          expect(appStateSettings["receiptScanMergeDiscounts"], isFalse);
          expect(find.text("DISCOUNT CHEESE"), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(result!.learned, {"PAPER TWL 2R": const ReceiptCategoryChoice("home")});
      List<CompositeItemDraft> items = result.items!;
      expect(items, hasLength(6));
      expect(items.firstWhere((i) => i.name == "PAPER TWL 2R").categoryPk, "home");
      CompositeItemDraft discount = items.firstWhere((i) => i.name == "DISCOUNT CHEESE");
      expect(discount.kind, CompositeItemKind.income);
      expect(discount.categoryPk, "food");
    });

    testWidgets('the header card shows the category that holds the most and can change it',
        (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        receiptAnswer(),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          TransactionCategory? shown() => tester
              .widget<CategoryIcon>(find.byKey(const ValueKey("receipt-category")))
              .category;
          expect(shown()?.categoryPk, "food");
          // The name beside the icon opens the picker too.
          await tester.tap(find.byKey(const ValueKey("receipt-category-name")));
          await settle(tester);
          await tester.tap(categoryInPicker("home"));
          await settle(tester);
          expect(shown()?.categoryPk, "home");
          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(result!.category, (categoryPk: "home", subCategoryPk: null));
      // The lines keep their categories, and none is learned from the receipt's own.
      expect(result.items!.where((i) => i.categoryPk == "food"), isNotEmpty);
      expect(result.learned, isEmpty);
    });

    testWidgets('a line that was a transfer for a moment gets the category picked for the receipt',
        (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        receiptAnswer(),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          await tester.tap(find.byKey(const ValueKey("receipt-category-name")));
          await settle(tester);
          await tester.tap(categoryInPicker("home"));
          await settle(tester);

          await tester.tap(find.text("BREAD AND BUTTER"));
          await settle(tester);
          Finder inSheet(String text) => find.descendant(
              of: find.byType(CompositeItemSheet), matching: find.text(text));
          await tester.tap(inSheet("Transfer").last);
          await settle(tester);
          await tester.tap(inSheet("Expense"));
          await settle(tester);
          await tester.tap(inSheet("Done"));
          await settle(tester);
          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(result!.items!.firstWhere((i) => i.name == "BREAD AND BUTTER").categoryPk, "home");
      expect(result.items!.firstWhere((i) => i.name == "MILK 1.5% 1L").categoryPk, "food");
    });

    testWidgets('a receipt in euros on a dollar charge can scale to the charge',
        (tester) async {
      await seed(tester, charge: -96.00);
      Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
      ReceiptReviewResult? result = await review(
        tester,
        draftFromTransaction(shop),
        receiptAnswer(currency: "EUR", total: 84.20),
        act: () async {
          expect(find.byKey(const ValueKey("receipt-currency")), findsOneWidget);
          expect(find.text("Receipt in EUR, account in USD"), findsOneWidget);
          expect(find.byKey(const ValueKey("receipt-mismatch")), findsNothing);
          await tester.tap(find.byKey(const ValueKey("receipt-scale")));
          await settle(tester);
          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      List<CompositeItemDraft> items = result!.items!;
      expect(sumOf(items.map((i) => i.amount)), closeTo(-96.00, 0.03));
      expect(items.first.unitPrice, isNull);
      expect(items.first.note, "2 × 3.20 EUR");
      expect(result.date, when, reason: "the charge's own date stays");
    });

    Finder compressBox() => find.descendant(
        of: find.byKey(const ValueKey("receipt-compress-photo")),
        matching: find.byType(Checkbox));

    testWidgets('the Compress box starts from the setting and goes in the result',
        (tester) async {
      avifEncodingAvailable = () async => true;
      addTearDown(() => avifEncodingAvailable = deviceEncodesAvif);
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        receiptAnswer(),
        settings: {attachmentCompressSetting: false},
        act: () async {
          expect(tester.widget<Checkbox>(compressBox()).value, isFalse);
          expect(
              find.text("Shorter side up to 1080 px, AVIF, without location data"),
              findsOneWidget);
          await tester.tap(find.text("Compress photos"));
          await settle(tester);
          expect(tester.widget<Checkbox>(compressBox()).value, isTrue);
          // The box changes this scan only.
          expect(appStateSettings[attachmentCompressSetting], isFalse);
          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(result!.attachPhotos, isTrue);
      expect(result.compressPhotos, isTrue);
    });

    testWidgets('turning Attach the Photo off hides the Compress box', (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        receiptAnswer(),
        act: () async {
          expect(tester.widget<Checkbox>(compressBox()).value, isTrue);
          await tester.tap(find.byKey(const ValueKey("receipt-attach-photo")));
          await settle(tester);
          expect(compressBox(), findsNothing);
          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(result!.attachPhotos, isFalse);
      expect(result.compressPhotos, isFalse);
    });

    for (double scale in [1.0, 1.3]) {
      testWidgets('the Compress box fits a 360 dp screen at text scale $scale',
          (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await seed(tester);
        await review(
          tester,
          CompositeDraft(walletPk: "card", date: when),
          receiptAnswer(),
          act: () async {
            tester.view.physicalSize = const Size(360, 2400);
            await settle(tester);
            expect(tester.takeException(), isNull);
            Rect attach =
                tester.getRect(find.byKey(const ValueKey("receipt-attach-photo")));
            Rect row =
                tester.getRect(find.byKey(const ValueKey("receipt-compress-photo")));
            Rect box = tester.getRect(compressBox());
            Rect summary = tester
                .getRect(find.byKey(const ValueKey("compress-photos-summary")));
            // The box hangs under the switch row, inside the screen.
            expect(row.top, greaterThanOrEqualTo(attach.bottom));
            expect(box.left, greaterThan(attach.left));
            expect(summary.right, lessThanOrEqualTo(360));
            expect(row.right, lessThanOrEqualTo(360));
          },
        );
      });
    }
  });
}

// Pumps frames until the page settles, also letting database work finish.
Future<void> settle(WidgetTester tester) async {
  for (int i = 0; i < 6; i++) {
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 200));
  }
}
