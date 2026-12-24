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
import 'package:budget/struct/logging.dart';
import 'package:budget/struct/receiptPhotoUpload.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/uploadAttachment.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:budget/widgets/receiptUploadPopup.dart';
import 'package:budget/widgets/textWidgets.dart';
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
import 'helpers/settle_io.dart';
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
Map<String, Object?> receiptAnswer(
        {String currency = "USD", double total = 84.20, DateTime? date}) =>
    {
      "is_receipt": true,
      "merchant": "Supermarket",
      "date": DateFormat("yyyy-MM-dd").format(date ?? DateTime(2026, 3, 3)),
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

// The invented receipt, with a deposit voucher that paid 2.50 of its total.
Map<String, Object?> voucherAnswer({String currency = "USD", DateTime? date}) {
  Map<String, Object?> answer = receiptAnswer(currency: currency, date: date);
  (answer["lines"] as List)
      .add(line("DEPOSIT VOUCHER", -2.50, kind: "deposit_refund"));
  return answer;
}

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
    receiptPhotoUploader = (photo,
            {required mayAskForAccess, required cancellation, required onSent}) =>
        fail("a photo was uploaded");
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

    // The Ask Gemini sheet lists the file, the date and the category names; nothing has gone out yet.
    expect(find.text("Ask Gemini"), findsOneWidget);
    expect(find.text("Share Category Names"), findsOneWidget);
    expect(find.text("Category names"), findsOneWidget);
    expect(find.text("Today's date"), findsOneWidget);
    // The row shows the first line of the data part.
    String today = receiptTodayDataPart(DateTime.now(), dayFirst: false);
    expect(find.text(today.split("\n").first), findsOneWidget);
    expect(sent, isEmpty);
    await tester.tap(find.text("Agree and Send"));
    await settle(tester);

    expect(sent, hasLength(1));
    Map body = jsonDecode(sent.single.body);
    List parts = body["contents"][0]["parts"];
    expect(parts.first["text"], today);
    expect(parts[1]["text"], contains("c1: Groceries"));
    expect(parts[1]["text"], contains("c2: Household"));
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

  testWidgets('the tags and people of a transaction stay on its items after a scan',
      (tester) async {
    await seed(tester);
    await tester.runAsync(() async {
      await db.into(db.tags).insert(
          TagsCompanion.insert(tagPk: Value("trip"), name: "trip", order: 0));
      await db.into(db.people).insert(
          PeopleCompanion.insert(personPk: Value("dan"), name: "dan", order: 0));
      await db.setTransactionTags("shop", ["trip"]);
      await db.setTransactionPeople("shop", ["dan"]);
    });
    Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
    await pumpAndOpen(
      tester,
      (context) => openSplitEditor(context, shop, scan: true),
      settings: {
        "receiptScanAttachPhoto": false,
        "geminiConsent": {"receipt": "2026-01-01T00:00:00.000"},
      },
    );
    await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
    await settle(tester);
    await tester.tap(find.text("Send"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("composite-save")));
    await settle(tester);

    (Set<String>, Map<String, List<String>>, Map<String, List<String>>) saved =
        (await tester.runAsync(() async {
      Transaction adopted = (await row("shop"))!;
      List<String> pks = [
        for (Transaction t in await itemsOf(db, adopted.compositeFk!)) t.transactionPk
      ];
      return (
        pks.toSet(),
        await db.getTagPksOfTransactions(pks),
        await db.getPersonPksOfTransactions(pks),
      );
    }))!;
    expect(saved.$1, hasLength(5));
    expect(saved.$2, {for (String pk in saved.$1) pk: ["trip"]});
    expect(saved.$3, {for (String pk in saved.$1) pk: ["dan"]});
    await dismissSnackbars(tester);
  });

  // Opens a new composite that starts with a scan, and picks the file on the source sheet.
  Future<void> openScan(WidgetTester tester,
      {Map<String, dynamic> settings = const {}, void Function()? beforePicking}) async {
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
    beforePicking?.call();
    await tester.pump();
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

  testWidgets("a screenshot of this phone goes out and is kept without the phone's bars",
      (tester) async {
    await seed(tester);
    // The test window is 500 x 2400.
    img.Image shot = img.Image(width: 500, height: 2400);
    img.fill(shot, color: img.ColorRgb8(255, 255, 255));
    // The clock and the battery, a line of the page below them, and one navigation button.
    for (var (int x, int y) in [(30, 40), (440, 40), (240, 300), (240, 2320)]) {
      img.fillRect(shot, x1: x, y1: y, x2: x + 20, y2: y + 30, color: img.ColorRgb8(0, 0, 0));
    }
    Uint8List png = img.encodePng(shot);
    receiptFilesPicker =
        (_) async => [PickedReceiptFile(name: "Screenshot.png", bytes: png)];
    await openScan(tester, beforePicking: () {
      tester.view.viewPadding = const FakeViewPadding(top: 100, bottom: 120);
    });
    await settleIo(tester,
        until: () async => find.text("Send").evaluate().isNotEmpty);
    await tester.tap(find.text("Send"));
    await settle(tester);

    img.Image bytesOf(Uint8List bytes) => img.decodeImage(bytes)!;
    List parts = jsonDecode(sent.single.body)["contents"][0]["parts"];
    img.Image out = bytesOf(base64Decode(parts.last["inlineData"]["data"]));
    expect(out.height, receiptPhotoMaxSide);
    expect(out.width / out.height, closeTo(500 / 2180, 0.002));
    // The kept file, which a compressed attachment starts from, has no bars either.
    img.Image kept = bytesOf(keptReceiptPhotos!.files.single.bytes);
    expect([kept.width, kept.height], [500, 2180]);
    expect(kept.getPixel(250, 215).luminanceNormalized, lessThan(0.2));
    await tester.pumpWidget(Container());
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

  testWidgets('an amount typed in the editor stays through a scan, a scanned total does not',
      (tester) async {
    await seed(tester);
    http.Response receipt(double total) =>
        http.Response(geminiBody(receiptAnswer(total: total)), 200);
    answerWith([receipt(84.20), receipt(90), receipt(95)]);
    await openScan(tester, settings: {"receiptScanAttachPhoto": false});
    CompositeDraft draft = tester
        .widget<CompositeTransactionPage>(find.byType(CompositeTransactionPage))
        .draft;
    Future<void> useScan() async {
      await tester.tap(find.text("Send"));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
      await settle(tester);
    }

    Future<void> scanAgain() async {
      await tester.tap(find.byKey(const ValueKey("scan-receipt")));
      await settle(tester);
      await tester.tap(find.text("Replace"));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
      await settle(tester);
      await useScan();
    }

    await useScan();
    expect(draft.total, -84.20);
    await scanAgain();
    expect(draft.total, -90);

    await tester.tap(find.byKey(const ValueKey("composite-total")));
    await settle(tester);
    // The keypad opens with the amount as it is.
    await tester.tap(find.text("9").last);
    await settle(tester);
    await tester.tap(find.text("Set Amount"));
    await settle(tester);
    double typed = draft.total!;
    expect(typed, isNot(-90));
    await scanAgain();
    expect(draft.total, typed);
  });

  testWidgets('saving the transaction that a scan was started in drops its photo',
      (tester) async {
    await seed(tester);
    answerWith([
      http.Response(geminiBody(receiptAnswer(date: DateTime.now())), 200),
    ]);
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

  for (double scale in [1.0, 1.3]) {
    testWidgets('the source sheet opens with every source on the screen at text scale $scale',
        (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await loadAppFonts();
      await seed(tester);
      keptReceiptPhotos = ReceiptPhotoSet(files: const [], photos: [
        GeminiAttachment(
          name: "receipt-1.jpg",
          mimeType: "image/jpeg",
          bytes: img.encodeJpg(img.Image(width: 30, height: 60)),
        ),
      ]);
      await pumpAndOpen(tester, (context) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
        await pickReceiptPhotos(context);
      });
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.text("Scan Receipt")).top, greaterThan(24));
      expect(
        tester.getRect(find.byKey(const ValueKey("receipt-source-file"))).bottom,
        lessThanOrEqualTo(800 - 48),
      );
      await tester.tapAt(const Offset(180, 10));
      await settle(tester);
    });
  }

  group('saving a scanned receipt', () {
    const String link = "https://drive.google.com/file/d/invented/view";

    // Scans `answer` and takes its items, which leaves the editor open before the save.
    Future<void> scanAnswer(WidgetTester tester, Map<String, Object?> answer,
        {bool attach = true}) async {
      answerWith([http.Response(geminiBody(answer), 200)]);
      await openScan(tester, settings: {"receiptScanAttachPhoto": attach});
      await tester.tap(find.text("Send"));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
      await settle(tester);
    }

    Future<void> scanDated(WidgetTester tester, DateTime date,
            {bool attach = true}) =>
        scanAnswer(tester, receiptAnswer(date: date), attach: attach);

    Future<void> tapSave(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey("composite-save")));
      await settle(tester);
    }

    Future<List<CompositeTransaction>> composites(WidgetTester tester) async =>
        (await tester.runAsync(() => db.select(db.compositeTransactions).get()))!;

    testWidgets('it is saved before its photo uploads, and gets the link after',
        (tester) async {
      await seed(tester);
      Completer<String> answer = Completer();
      late void Function(int bytes) sentBytes;
      receiptPhotoUploader = (photo,
          {required mayAskForAccess, required cancellation, required onSent}) {
        expect(photo.bytes, pdf);
        sentBytes = onSent;
        return answer.future;
      };
      await scanDated(tester, DateTime.now());
      await tapSave(tester);

      expect(find.text("Uploading Receipt Photo"), findsOneWidget);
      CompositeTransaction saved = (await composites(tester)).single;
      expect(saved.note, "");
      expect(
          (await tester.runAsync(() => itemsOf(db, saved.compositePk)))!,
          hasLength(5));
      sentBytes((pdf.length / 2).ceil());
      await tester.pump();
      expect(find.text("52%"), findsOneWidget);
      sentBytes(pdf.length);
      await tester.pump();
      expect(find.text("100%"), findsNothing,
          reason: "all is sent, and Drive hasn't answered yet");
      expect(
          tester
              .widget<LinearProgressIndicator>(
                  find.byKey(const ValueKey("receipt-upload-progress")))
              .value,
          isNull);

      answer.complete(link);
      await settle(tester);
      expect(find.text("Uploading Receipt Photo"), findsNothing);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      expect((await composites(tester)).single.note, link);
      expect(find.text("Added"), findsOneWidget);
      await dismissSnackbars(tester);
    });

    for (double scale in [1.0, 1.5]) {
      testWidgets('the upload popups fit a 360 dp screen at text scale $scale',
          (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await loadAppFonts();
        await seed(tester);
        Completer<String> answer = Completer();
        receiptPhotoUploader = (photo,
            {required mayAskForAccess, required cancellation, required onSent}) {
          onSent(5);
          return answer.future;
        };
        await pumpAndOpen(tester, (context) async {
          tester.view.physicalSize = const Size(360, 780);
          await uploadReceiptPhotosInPopup(
            context,
            ReceiptPhotoUpload(
              prepare: () async => [
                for (int i = 1; i <= 3; i++)
                  PreparedAttachment(name: "receipt-$i.jpg", bytes: Uint8List(10)),
              ],
              onUploaded: (_) async {},
            ),
          );
        });
        expect(tester.takeException(), isNull);
        Rect count = tester.getRect(find.text("Photo 1 of 3"));
        Rect percent = tester.getRect(find.text("16%"));
        Rect bar =
            tester.getRect(find.byKey(const ValueKey("receipt-upload-progress")));
        expect(count.overlaps(percent), isFalse);
        expect(count.top, greaterThanOrEqualTo(bar.bottom));
        expect(percent.right, lessThanOrEqualTo(bar.right + 0.01));

        answer.completeError("invented outage");
        await settle(tester);
        expect(tester.takeException(), isNull);
        for (String label in ["Try Again", "Skip"]) {
          Rect button = tester.getRect(find.text(label));
          expect(button.left, greaterThanOrEqualTo(20));
          expect(button.right, lessThanOrEqualTo(340));
        }
        await tester.tap(find.text("Skip"));
        await settle(tester);
      });
    }

    testWidgets('a failed upload says to add the photo again, and Try Again uploads it',
        (tester) async {
      await seed(tester);
      int tries = 0;
      receiptPhotoUploader = (photo,
          {required mayAskForAccess,
          required cancellation,
          required onSent}) async {
        if (++tries < 3) throw "invented outage $tries";
        return link;
      };
      await scanDated(tester, DateTime.now());
      await tapSave(tester);
      for (int i = 1; i <= 2; i++) {
        expect(find.text("Photo Upload Failed"), findsOneWidget);
        expect(find.textContaining("add the photo again"), findsOneWidget);
        expect(find.textContaining("invented outage $i"), findsOneWidget);
        expect((await composites(tester)).single.note, "");
        await tester.tap(find.text("Try Again"));
        await settle(tester);
      }
      expect(tries, 3);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      expect((await composites(tester)).single.note, link);
      expect(find.text("Added"), findsOneWidget);
      expect(find.text("The receipt photo wasn't attached"), findsNothing);
      await dismissSnackbars(tester);
    });

    testWidgets('skipping a failed upload keeps the transaction', (tester) async {
      await seed(tester);
      receiptPhotoUploader = (photo,
              {required mayAskForAccess,
              required cancellation,
              required onSent}) async =>
          throw http.ClientException(
              "invented outage", Uri.parse("https://example.com/upload?q=long"));
      await scanDated(tester, DateTime.now());
      await tapSave(tester);
      expect(find.textContaining("invented outage"), findsOneWidget);
      expect(find.textContaining("example.com"), findsNothing);
      await tester.tap(find.text("Skip"));
      await settle(tester);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      expect(await composites(tester), hasLength(1));
      expect(find.text("Added"), findsOneWidget);
      expect(find.text("The receipt photo wasn't attached"), findsOneWidget);
      await dismissSnackbars(tester);
    });

    testWidgets('Cancel ends an upload that never finishes, and the transaction stays',
        (tester) async {
      await seed(tester);
      late UploadCancellation running;
      receiptPhotoUploader = (photo,
          {required mayAskForAccess, required cancellation, required onSent}) {
        running = cancellation;
        return Completer<String>().future;
      };
      await scanDated(tester, DateTime.now());
      await tapSave(tester);
      expect(running.isCancelled, isFalse);
      await tester.tap(find.text("Cancel"));
      await settle(tester);
      expect(running.isCancelled, isTrue);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      CompositeTransaction saved = (await composites(tester)).single;
      expect(saved.note, "");
      expect(find.text("The receipt photo wasn't attached"), findsOneWidget);
      await dismissSnackbars(tester);
    });

    // How the upload of the photo ends, or null when no photo is attached.
    for (String? upload in [null, "succeeds", "is skipped", "is cancelled"]) {
      testWidgets(
          'a deposit voucher comes off the saved total when '
          '${upload == null ? "no photo is attached" : "the upload $upload"}',
          (tester) async {
        await seed(tester);
        if (upload != null) {
          receiptPhotoUploader = (photo,
                  {required mayAskForAccess,
                  required cancellation,
                  required onSent}) =>
              switch (upload) {
                "succeeds" => Future.value(link),
                "is skipped" => Future.error("invented outage"),
                _ => Completer<String>().future,
              };
        }
        await scanAnswer(tester, voucherAnswer(date: DateTime.now()),
            attach: upload != null);
        expect(find.byKey(const ValueKey("not-itemized")), findsNothing);
        await tapSave(tester);
        if (upload == "is skipped") await tester.tap(find.text("Skip"));
        if (upload == "is cancelled") await tester.tap(find.text("Cancel"));
        await settle(tester);

        expect(find.byType(CompositeTransactionPage), findsNothing);
        CompositeTransaction saved = (await composites(tester)).single;
        expect(saved.note, upload == "succeeds" ? link : "");
        List<Transaction> items =
            (await tester.runAsync(() => itemsOf(db, saved.compositePk)))!;
        expect(items, hasLength(6), reason: "five products and the voucher");
        expect(sumOf(items.map((t) => t.amount)), -81.70);
        await dismissSnackbars(tester);
      });
    }

    testWidgets('an error of the database is shown and logged, and a second save works',
        (tester) async {
      await seed(tester);
      await scanDated(tester, DateTime.now(), attach: false);
      await tester.runAsync(() => db.customStatement(
          "CREATE TRIGGER invented_failure BEFORE INSERT ON transactions "
          "BEGIN SELECT RAISE(ABORT, 'invented failure'); END"));
      await tapSave(tester);
      expect(find.text("Couldn't Save the Transaction"), findsOneWidget);
      expect(find.textContaining("invented failure"), findsOneWidget);
      expect(logService.getLogs().first, contains("invented failure"));
      expect(await composites(tester), isEmpty);
      await tester.tap(find.text("OK"));
      await settle(tester);
      expect(find.byType(CompositeTransactionPage), findsOneWidget);
      expect(find.text("MILK 1.5% 1L"), findsOneWidget);

      await tester.runAsync(
          () => db.customStatement("DROP TRIGGER invented_failure"));
      await tapSave(tester);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      CompositeTransaction saved = (await composites(tester)).single;
      expect(
          (await tester.runAsync(() => itemsOf(db, saved.compositePk)))!,
          hasLength(5));
      await dismissSnackbars(tester);
    });

    testWidgets('a receipt dated far in the past asks before the save',
        (tester) async {
      await seed(tester);
      await scanDated(tester, DateTime(2020, 12, 28), attach: false);
      await tapSave(tester);
      expect(find.text("Check the Date"), findsOneWidget);
      expect(find.textContaining("Dec 28, 2020 is far in the past"), findsOneWidget);
      expect(await composites(tester), isEmpty);

      // A tap outside goes back to the editor, and the next save asks again.
      await tester.tapAt(const Offset(5, 5));
      await settle(tester);
      expect(await composites(tester), isEmpty);
      await tapSave(tester);
      await tester.tap(find.text("Save"));
      await settle(tester);
      expect(find.byType(CompositeTransactionPage), findsNothing);
      expect((await composites(tester)).single.dateCreated,
          DateTime(2020, 12, 28, 18, 12));
      expect(find.text("Added on Dec 28, 2020"), findsOneWidget);
      await dismissSnackbars(tester);
    });

    testWidgets('Change Date sets another day, which the save takes without a question',
        (tester) async {
      await seed(tester);
      DateTime tomorrow = DateTime.now().add(const Duration(days: 1));
      await scanDated(tester, tomorrow, attach: false);
      await tapSave(tester);
      expect(find.textContaining("is in the future"), findsOneWidget);
      await tester.tap(find.text("Change Date"));
      await settle(tester);
      DatePickerDialog picker = tester.widget(find.byType(DatePickerDialog));
      expect(picker.initialDate, DateUtils.dateOnly(tomorrow));
      Navigator.of(tester.element(find.byType(DatePickerDialog)))
          .pop(DateTime(2020, 1, 2));
      await settle(tester);
      expect(await composites(tester), isEmpty);
      expect(find.byType(CompositeTransactionPage), findsOneWidget);

      await tapSave(tester);
      expect(find.text("Check the Date"), findsNothing);
      expect((await composites(tester)).single.dateCreated,
          DateTime(2020, 1, 2, 18, 12));
      await dismissSnackbars(tester);
    });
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
              request: buildReceiptRequest([],
                  categories: keys, model: "m", dayFirst: true),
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

    String checkLine(WidgetTester tester) => tester
        .widget<TextFont>(find.byKey(const ValueKey("receipt-check-line")))
        .text;

    Finder mismatch() => find.byKey(const ValueKey("receipt-mismatch"));

    Future<void> openRow(WidgetTester tester, String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await settle(tester);
    }

    Future<void> tapInSheet(WidgetTester tester, Finder finder) async {
      await tester.tap(find
          .descendant(of: find.byType(CompositeItemSheet), matching: finder)
          .last);
      await settle(tester);
    }

    Future<void> useItems(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
      await settle(tester);
    }

    testWidgets('a deposit voucher that paid part of the bill is not a mismatch',
        (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        voucherAnswer(),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          expect(mismatch(), findsNothing);
          expect(checkLine(tester), "Items 81.70 USD = total 81.70 USD ✓");
          // The voucher counts in Groceries here, so the fold hides its row.
          await tester.tap(find.text("By Category"));
          await settle(tester);
          expect(checkLine(tester), "Items 81.70 USD = total 81.70 USD ✓");
          await useItems(tester);
        },
      );
      expect(result!.paid, 81.70);
    });

    testWidgets('a deposit voucher that the user deletes leaves the printed total',
        (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        voucherAnswer(),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          await openRow(tester, "DEPOSIT VOUCHER");
          await tapInSheet(tester, find.text("Delete Item"));
          expect(find.text("DEPOSIT VOUCHER"), findsNothing);
          expect(mismatch(), findsNothing);
          expect(checkLine(tester), "Items 84.20 USD = total 84.20 USD ✓");
          await useItems(tester);
        },
      );
      expect(result!.paid, 84.20);
    });

    testWidgets('another line that the user deletes stays a gap beside a voucher',
        (tester) async {
      await seed(tester);
      await review(
        tester,
        CompositeDraft(walletPk: "card", date: when),
        voucherAnswer(),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          await openRow(tester, "BREAD AND BUTTER");
          await tapInSheet(tester, find.text("Delete Item"));
          expect(find.text("46.60 USD not itemized"), findsOneWidget);
          expect(checkLine(tester), "Items 35.10 USD of 81.70 USD");
        },
      );
    });

    testWidgets('scaling to the charge counts what was paid after the voucher',
        (tester) async {
      await seed(tester, charge: -163.40);
      Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
      ReceiptReviewResult? result = await review(
        tester,
        draftFromTransaction(shop),
        voucherAnswer(currency: "EUR"),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          await tester.tap(find.byKey(const ValueKey("receipt-scale")));
          await settle(tester);
          expect(mismatch(), findsNothing);
          await useItems(tester);
        },
      );
      // 163.40 was charged for the 81.70 paid by card.
      expect(result!.items!.first.amount, -12.80);
      expect(sumOf(result.items!.map((i) => i.amount)), -163.40);
    });

    testWidgets('a voucher on a charge that exists makes up the charge', (tester) async {
      await seed(tester, charge: -81.70);
      Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
      CompositeDraft draft = draftFromTransaction(shop);
      ReceiptReviewResult? result = await review(
        tester,
        draft,
        voucherAnswer(),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          expect(mismatch(), findsNothing);
          expect(checkLine(tester), "Items 81.70 USD = total 81.70 USD ✓");
          await useItems(tester);
        },
      );
      applyReceiptToDraft(draft, result!.items!,
          result: parseReceipt(voucherAnswer()), paid: result.paid);
      expect(draft.total, -81.70);
      expect(draft.notItemized, 0);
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

    testWidgets('a day the user picks no longer counts as read from the receipt',
        (tester) async {
      await seed(tester);
      for (bool pick in [false, true]) {
        ReceiptReviewResult? result = await review(
          tester,
          CompositeDraft(walletPk: "card", date: when),
          receiptAnswer(date: DateTime(2020, 12, 28)),
          act: () async {
            if (pick) {
              await tester.tap(find.byKey(const ValueKey("receipt-date")));
              await settle(tester);
              await tester.tap(find.text("OK"));
              await settle(tester);
            }
            await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
            await settle(tester);
          },
        );
        expect(result!.date, DateTime(2020, 12, 28, 18, 12));
        expect(result.dateFromReceipt, !pick);
      }
    });

    for (double scale in [1.0, 1.3, 1.5]) {
      testWidgets('a date of another year shows its year and fits 360 dp at scale $scale',
          (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await loadAppFonts();
        await seed(tester);
        await review(
          tester,
          CompositeDraft(walletPk: "card", date: when),
          receiptAnswer(date: DateTime(2020, 12, 28)),
          act: () async {
            tester.view.physicalSize = const Size(360, 2400);
            await settle(tester);
            expect(tester.takeException(), isNull);
            Finder date = find.text("Dec 28, 2020 · 18:12");
            expect(date, findsOneWidget);
            Rect dateBox = tester.getRect(date);
            Rect merchant = tester.getRect(find.text("Supermarket").first);
            expect(dateBox.right, lessThanOrEqualTo(360));
            expect(dateBox.overlaps(merchant), isFalse);
            // The merchant's name stays on whole lines, without breaking inside the word.
            expect(merchant.height, lessThan(18 * scale * 2));
          },
        );
      });
    }

    CompositeDraft typedDraft(double amount) => CompositeDraft(
        walletPk: "card", date: when, total: amount, ownTotal: amount);

    testWidgets('a typed amount is what the items are checked against', (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        typedDraft(-100),
        receiptAnswer(),
        act: () async {
          expect(find.text("Expected 100 USD"), findsOneWidget);
          expect(find.text("15.80 USD not itemized"), findsOneWidget);
          expect(
              find.textContaining("The lines add up to 84.20 USD; your amount is 100 USD."),
              findsOneWidget);
          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(result!.date, DateTime(2026, 3, 3, 18, 12),
          reason: "the receipt's date is taken, as without an amount");
    });

    testWidgets('a typed amount wins over what was paid after a deposit voucher',
        (tester) async {
      await seed(tester);
      for ((double, String) typed in [
        (-81.70, "Items 81.70 USD = total 81.70 USD ✓"),
        (-84.20, "Items 81.70 USD of 84.20 USD"),
        (-100, "Items 81.70 USD of 100 USD"),
      ]) {
        CompositeDraft draft = typedDraft(typed.$1);
        ReceiptReviewResult? result = await review(
          tester,
          draft,
          voucherAnswer(),
          settings: {"receiptScanDetail": "lines"},
          act: () async {
            expect(checkLine(tester), typed.$2);
            await useItems(tester);
          },
        );
        expect(result!.paid, 81.70);
        applyReceiptToDraft(draft, result.items!,
            result: parseReceipt(voucherAnswer()), paid: result.paid);
        expect(draft.total, typed.$1);
        expect(draft.notItemized, closeTo(typed.$1 + 81.70, 1e-9));
      }
    });

    testWidgets('scaling to a typed amount counts what was paid after the voucher',
        (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        typedDraft(-163.40),
        voucherAnswer(currency: "EUR"),
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          await tester.tap(find.byKey(const ValueKey("receipt-scale")));
          await settle(tester);
          expect(mismatch(), findsNothing);
          await useItems(tester);
        },
      );
      // 163.40 was typed for the 81.70 paid by card.
      expect(result!.items!.first.amount, -12.80);
      expect(sumOf(result.items!.map((i) => i.amount)), -163.40);
    });

    testWidgets('a receipt that comes to more than the typed amount says so', (tester) async {
      await seed(tester);
      await review(tester, typedDraft(-50), receiptAnswer(), act: () async {
        expect(find.text("Items are 34.20 USD more than the total"), findsOneWidget);
        expect(find.textContaining("The difference goes to the rest item."), findsNothing);
      });
    });

    testWidgets('an amount of zero is no typed amount', (tester) async {
      await seed(tester);
      await review(tester, typedDraft(0), receiptAnswer(), act: () async {
        expect(find.textContaining("Expected"), findsNothing);
        expect(find.byKey(const ValueKey("receipt-mismatch")), findsNothing);
        expect(find.textContaining("✓"), findsOneWidget);
      });
    });

    testWidgets('a receipt in euros can scale to an amount typed in dollars', (tester) async {
      await seed(tester);
      ReceiptReviewResult? result = await review(
        tester,
        typedDraft(-96),
        receiptAnswer(currency: "EUR", total: 84.20),
        act: () async {
          expect(find.text("Scale Items to Your Amount"), findsOneWidget);
          expect(find.byKey(const ValueKey("receipt-mismatch")), findsNothing);
          await tester.tap(find.byKey(const ValueKey("receipt-scale")));
          await settle(tester);
          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(sumOf(result!.items!.map((i) => i.amount)), closeTo(-96.00, 0.03));
    });

    // The receipt of returned goods: money that comes back.
    Map<String, Object?> returned() => {
          ...receiptAnswer(total: -30),
          "lines": [line("RETURNED CHEESE", -30, category: "c1")],
        };

    for (bool saved in [false, true]) {
      String whose = saved ? "saved" : "typed";
      testWidgets('a $whose income adds up with a receipt of returned goods', (tester) async {
        await seed(tester, charge: 30);
        Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
        await review(
          tester,
          saved ? draftFromTransaction(shop) : typedDraft(30),
          returned(),
          act: () async {
            expect(
                find.text(saved
                    ? "Charge +30 USD (kept)"
                    : "Expected 30 USD"),
                findsOneWidget);
            expect(find.text("Items 30 USD = total 30 USD ✓"), findsOneWidget);
            expect(find.byKey(const ValueKey("receipt-mismatch")), findsNothing);
          },
        );
      });
    }

    testWidgets('a typed income that is larger than the receipt shows what is missing',
        (tester) async {
      await seed(tester);
      await review(tester, typedDraft(50), returned(), act: () async {
        expect(find.text("20 USD not itemized"), findsOneWidget);
        expect(find.textContaining("The lines add up to 30 USD; your amount is 50 USD."),
            findsOneWidget);
      });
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
