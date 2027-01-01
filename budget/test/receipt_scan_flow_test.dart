import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/colors.dart';
import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/pages/receiptReviewPage.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/itemRenameRules.dart';
import 'package:budget/struct/logging.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/struct/receiptScan.dart';
import 'package:budget/struct/receiptScanRecord.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/receiptScanFlow.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart' show TransactionTag;
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:budget/widgets/transactionItems/pageItems.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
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
import 'helpers/day_text.dart';
import 'helpers/file_storage.dart';
import 'helpers/itemized_page.dart';
import 'helpers/settle_io.dart';
import 'helpers/text_baseline.dart';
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

  late TestFiles files;

  setUp(() async {
    keptReceiptPhotos = null;
    store = FakeSecretStore()..values[geminiApiKeySecret] = "fake-gemini-key-1234";
    secretStore = store;
    files = await connectTestFiles();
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
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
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

    // The page opens with the source sheet over it, and without the box.
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(find.byType(TransactionItemsBox), findsNothing);
    await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
    await settle(tester);

    // The Ask AI sheet lists the file, the date and the category names; nothing has gone out yet.
    expect(find.text("Ask AI"), findsOneWidget);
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

    await tester.tap(find.byKey(const ValueKey("save-transaction")));
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsNothing);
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

  // Scans the invented receipt into a new transaction, up to the review. `answers` come one after another.
  Future<void> scanWith(WidgetTester tester, List<Object> answers) async {
    geminiClient = GeminiClient(
        httpClient: () => MockClient((request) async {
              sent.add(request);
              return http.Response(geminiBody(answers[sent.length - 1]), 200);
            }));
    await pumpAndOpen(tester, (context) => openReceiptScanEditor(),
        settings: {"receiptScanAttachPhoto": false});
    await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
    await settle(tester);
    await tester.tap(find.text("Agree and Send"));
    await settle(tester);
    expect(find.text("Review Receipt"), findsOneWidget);
  }

  testWidgets('a scan that misses a line looks at the receipt again, and the review shows the corrected lines',
      (tester) async {
    await seed(tester);
    Map<String, Object?> short = receiptAnswer();
    (short["lines"] as List).removeLast();
    await scanWith(tester, [short, receiptAnswer()]);
    expect(sent, hasLength(2));
    List turns = jsonDecode(sent.last.body)["contents"];
    expect(turns.map((turn) => turn["role"]), ["user", "model", "user"]);
    expect(turns.last["parts"].single["text"], contains("add up to 37.60, but the total is 84.20"));
    expect(find.text("BREAD AND BUTTER"), findsOneWidget);
    expect(find.byKey(const ValueKey("receipt-mismatch")), findsNothing);
  });

  testWidgets('a receipt that still does not add up shows the first answer with its gap', (tester) async {
    await seed(tester);
    Map<String, Object?> short = receiptAnswer();
    (short["lines"] as List).removeLast();
    Map<String, Object?> worse = receiptAnswer();
    (worse["lines"] as List).removeRange(1, 6);
    await scanWith(tester, [short, worse]);
    expect(sent, hasLength(2));
    expect(find.text("DISH SOAP LEMON"), findsOneWidget);
    expect(find.byKey(const ValueKey("receipt-mismatch")), findsOneWidget);
  });

  testWidgets("a shop takes the spelling of a title that the user has",
      (tester) async {
    await seed(tester);
    await scanWith(tester, [
      {...receiptAnswer(), "merchant": "SUPERMARKET"}
    ]);
    // The header has it, and so does the card with the stored purchase.
    expect(find.text("Supermarket"), findsNWidgets(2));
    expect(find.text("SUPERMARKET"), findsNothing);
  });

  testWidgets('a rename rule names the shop of a receipt', (tester) async {
    await seed(tester);
    await tester.runAsync(() => db.externalAccountsDao.saveRule(MerchantRenameRulesCompanion.insert(
        pattern: "SUPERMARKET*", displayName: "FreshMart", origin: RenameRuleOrigin.manual)));
    await scanWith(tester, [receiptAnswer()]);
    expect(find.text("FreshMart"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
    await settle(tester);
    expect(find.text("FreshMart"), findsWidgets);
  });

  group('a line that the user renames', () {
    // Changes the name and the category in the sheet of a line, which `row` opens.
    Future<void> editLine(WidgetTester tester, Finder row, {String? name, String? category}) async {
      await tester.tap(row);
      await settle(tester);
      Finder sheet = find.byType(CompositeItemSheet);
      if (category != null) {
        await tester.tap(find.byKey(const ValueKey("category-heading")));
        await settle(tester);
        await tester.tap(categoryInPicker(category));
        await settle(tester);
      }
      if (name != null) {
        await tester.enterText(find.descendant(of: sheet, matching: find.byType(TextField)).first, name);
        await settle(tester);
      }
      await tester.tap(find.descendant(of: sheet, matching: find.text("Done")));
      await settle(tester);
    }

    Future<void> rename(WidgetTester tester, String shown, String name, {String? category}) =>
        editLine(tester, find.text(shown), name: name, category: category);

    Finder receiptLine(int index) => find.byKey(ValueKey("receipt-line-$index"));

    Future<void> renameLine(WidgetTester tester, int index, String name) =>
        editLine(tester, receiptLine(index), name: name);

    Future<void> useItems(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
      await settle(tester);
    }

    Future<Map<String, (String, String?)>> stored(WidgetTester tester) async => {
          for (MerchantRenameRule rule in (await tester.runAsync(() => db.externalAccountsDao.getItemRules()))!)
            rule.pattern: (rule.displayName, rule.categoryFk),
        };

    Future<List<String>> titles(WidgetTester tester) async =>
        [for (var t in (await tester.runAsync(() => db.getAllAssociatedTitles()))!) t.title];

    testWidgets('has its printed name under the own one, and only Use Items remembers it', (tester) async {
      await seed(tester);
      await scanWith(tester, [receiptAnswer()]);
      await rename(tester, "MILK 1.5% 1L", "Milk");
      await rename(tester, "DISH SOAP LEMON", "Dish soap", category: "food");
      expect(tester.getTopLeft(find.text("Milk")).dy, lessThan(tester.getTopLeft(find.text("MILK 1.5% 1L")).dy));
      expect(await stored(tester), isEmpty);

      await useItems(tester);
      // The category that the user picked goes with the name, and into an associated title of that name.
      expect(await stored(tester), {"MILK 1.5% 1L": ("Milk", null), "DISH SOAP LEMON": ("Dish soap", "food")});
      expect(await titles(tester), ["Dish soap"]);
    });

    testWidgets('has its name in the next scan, can take another one, and forgets it with the printed one',
        (tester) async {
      await seed(tester);
      await tester.runAsync(() async {
        for ((String, String) rule in [
          ("MILK 1.5% 1L", "Milk"),
          ("CHEESE 250G", "Cheese"),
          ("DISH SOAP LEMON", "Dish soap"),
        ]) {
          await saveItemRenameRule(
              db, ItemRenameRule(printed: rule.$1, name: rule.$2, categoryPk: "food"));
        }
      });
      await scanWith(tester, [receiptAnswer()]);
      for (String text in ["Milk", "MILK 1.5% 1L", "Cheese", "CHEESE 250G", "Dish soap", "DISH SOAP LEMON"]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      await rename(tester, "Milk", "Low-fat milk");
      await rename(tester, "Cheese", "CHEESE 250G", category: "home");
      expect(find.text("CHEESE 250G"), findsOneWidget);

      await useItems(tester);
      expect(await stored(tester), {"MILK 1.5% 1L": ("Low-fat milk", "food"), "DISH SOAP LEMON": ("Dish soap", "food")});
      // With the printed name again, the picked category is learned as for any other line.
      expect(await titles(tester), ["CHEESE 250G"]);
    });

    testWidgets('keeps its rule untouched when a receipt prints exactly the own name', (tester) async {
      await seed(tester);
      await tester.runAsync(() => saveItemRenameRule(
          db, const ItemRenameRule(printed: "PAPER TWL 2R", name: "Paper twl 2R", categoryPk: "home")));
      Map<String, Object?> receipt = receiptAnswer();
      ((receipt["lines"] as List)[4] as Map)["text"] = "Paper twl 2R";
      await scanWith(tester, [receipt]);
      expect(find.text("Paper twl 2R"), findsOneWidget);
      await useItems(tester);
      expect(await stored(tester), {"PAPER TWL 2R": ("Paper twl 2R", "home")});
    });

    testWidgets('and that is printed twice keeps the category that one of the two got', (tester) async {
      await seed(tester);
      Map<String, Object?> receipt = receiptAnswer(total: 91.10);
      (receipt["lines"] as List).insert(4, line("DISH SOAP LEMON", 6.90, category: "c2"));
      await scanWith(tester, [receipt]);
      await editLine(tester, receiptLine(3), name: "Dish soap", category: "food");
      expect(find.text("Dish soap"), findsNWidgets(2));
      await useItems(tester);
      expect(await stored(tester), {"DISH SOAP LEMON": ("Dish soap", "food")});
    });

    // The invented receipt with the milk on three lines. The second one is printed with other capitals and spaces, and
    // the third one comes last.
    Map<String, Object?> threeMilks({DateTime? date}) {
      Map<String, Object?> receipt = receiptAnswer(total: 97, date: date);
      (receipt["lines"] as List)
        ..insert(1, line("Milk  1.5% 1L", 6.40, category: "c1", confidence: "low"))
        ..add(line("MILK 1.5% 1L", 6.40, category: "c1"));
      return receipt;
    }

    // The rows of the three lines above, in the order of the receipt.
    const List<int> milkLines = [0, 1, 7];
    Finder inLine(int index, Finder matching) =>
        find.descendant(of: receiptLine(index), matching: matching);

    // Checks the names that the three lines show, each over its printed name unless it has that one.
    void expectMilks(List<String> names) {
      for (int i = 0; i < 3; i++) {
        String printed = i == 1 ? "Milk  1.5% 1L" : "MILK 1.5% 1L";
        expect(inLine(milkLines[i], find.text(names[i])), findsOneWidget, reason: "line ${i + 1}: ${names[i]}");
        expect(inLine(milkLines[i], find.text(printed)), findsOneWidget, reason: "line ${i + 1}");
      }
    }

    testWidgets('gives its name to the lines with the same printed name, and only the name', (tester) async {
      await seed(tester);
      await scanWith(tester, [threeMilks()]);
      await renameLine(tester, 0, "Milk");
      expectMilks(["Milk", "Milk", "Milk"]);
      expect(find.text("CHEESE 250G"), findsOneWidget);
      // The second line was hard to read, and the user hasn't checked it.
      expect(inLine(1, find.byKey(const ValueKey("receipt-line-dot"))), findsOneWidget);
      expect(sent, hasLength(1));

      // Another category stays on its line, and that line still follows the next name.
      await editLine(tester, receiptLine(1), category: "home");
      expectMilks(["Milk", "Milk", "Milk"]);
      expect(inLine(1, find.textContaining("Household")), findsOneWidget);
      expect(inLine(7, find.textContaining("Groceries")), findsOneWidget);
      await renameLine(tester, 0, "Low-fat milk");
      expectMilks(["Low-fat milk", "Low-fat milk", "Low-fat milk"]);
      expect(inLine(1, find.textContaining("Household")), findsOneWidget);

      await useItems(tester);
      expect(find.text("Low-fat milk"), findsNWidgets(3));
      expect(await stored(tester), {"MILK 1.5% 1L": ("Low-fat milk", "home")});
    });

    testWidgets('takes the lines back to the printed name with it', (tester) async {
      await seed(tester);
      await scanWith(tester, [threeMilks()]);
      await renameLine(tester, 7, "Milk");
      // The second line keeps an edit from the time when it had the other name.
      await editLine(tester, receiptLine(1), category: "home");
      await renameLine(tester, 7, "MILK 1.5% 1L");
      expectMilks(["MILK 1.5% 1L", "Milk  1.5% 1L", "MILK 1.5% 1L"]);
      // None of them counts as renamed anymore.
      await renameLine(tester, 0, "Oat milk");
      expectMilks(["Oat milk", "Oat milk", "Oat milk"]);
      await renameLine(tester, 0, "MILK 1.5% 1L");
      await useItems(tester);
      expect(await stored(tester), isEmpty);
    });

    testWidgets('leaves a line alone that the user named otherwise', (tester) async {
      await seed(tester);
      await scanWith(tester, [threeMilks()]);
      await renameLine(tester, 0, "Milk");
      await renameLine(tester, 1, "Milk for Mira");
      expectMilks(["Milk", "Milk for Mira", "Milk for Mira"]);
      await renameLine(tester, 0, "Oat milk");
      expectMilks(["Oat milk", "Milk for Mira", "Oat milk"]);
      // The printed name is the user's choice too, for a line that had another one from the first line.
      await renameLine(tester, 7, "MILK 1.5% 1L");
      await renameLine(tester, 0, "Soy milk");
      expectMilks(["Soy milk", "Milk for Mira", "MILK 1.5% 1L"]);
      await useItems(tester);
      expect((await stored(tester)).values, [("Milk for Mira", null)]);
    });

    testWidgets('leaves the lines alone that have their name from a rule', (tester) async {
      await seed(tester);
      await tester.runAsync(
          () => saveItemRenameRule(db, const ItemRenameRule(printed: "MILK 1.5% 1L", name: "Milk")));
      await scanWith(tester, [threeMilks()]);
      expectMilks(["Milk", "Milk", "Milk"]);
      await renameLine(tester, 1, "Oat milk");
      expectMilks(["Milk", "Oat milk", "Milk"]);
      await useItems(tester);
      expect(await stored(tester), {"MILK 1.5% 1L": ("Oat milk", null)});
    });

    testWidgets('leaves its name to the others when it is deleted, also by category', (tester) async {
      await seed(tester);
      await scanWith(tester, [threeMilks(date: DateTime.now())]);
      await renameLine(tester, 0, "Milk");
      await tester.tap(receiptLine(0));
      await settle(tester);
      await tester.tap(find.text("Delete Item"));
      await settle(tester);
      expect(receiptLine(0), findsNothing);
      expect(inLine(1, find.text("Milk")), findsOneWidget);
      expect(inLine(7, find.text("Milk")), findsOneWidget);

      await tester.tap(find.text("By Category"));
      await settle(tester);
      await useItems(tester);
      expect((await stored(tester)).values, [("Milk", null)]);
      await tester.tap(find.byKey(const ValueKey("save-transaction")));
      await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
      List<Transaction> saved = (await tester.runAsync(() => db.select(db.transactions).get()))!;
      String note = saved.singleWhere((t) => t.note.contains("CHEESE 250G")).note;
      expect("Milk".allMatches(note), hasLength(2));
      expect(note, isNot(contains("1.5%")));
      await dismissSnackbars(tester);
    });

    testWidgets('gives up its name with the others when the discounts are read again', (tester) async {
      await seed(tester);
      await scanWith(tester, [threeMilks()]);
      await renameLine(tester, 0, "Milk");
      await tester.tap(find.byIcon(Icons.more_vert_rounded).last);
      await settle(tester);
      await tester.tap(find.text("Separate Discounts"));
      await settle(tester);
      expectMilks(["MILK 1.5% 1L", "Milk  1.5% 1L", "MILK 1.5% 1L"]);
    });

    testWidgets('keeps its rule when it is deleted from the receipt', (tester) async {
      await seed(tester);
      await tester.runAsync(
          () => saveItemRenameRule(db, const ItemRenameRule(printed: "CHEESE 250G", name: "Cheese")));
      await scanWith(tester, [receiptAnswer()]);
      await rename(tester, "Cheese", "CHEESE 250G");
      await tester.tap(find.text("CHEESE 250G"));
      await settle(tester);
      await tester.tap(find.text("Delete Item"));
      await settle(tester);
      await useItems(tester);
      expect(await stored(tester), {"CHEESE 250G": ("Cheese", null)});
    });
  });

  group('a receipt whose transaction exists', () {
    // The stored purchase has the receipt's shop and amount, a day after the receipt's.
    Finder box() => find.byKey(const ValueKey("receipt-existing"));
    Future<List<Transaction>> all(WidgetTester tester) async =>
        (await tester.runAsync(() => db.select(db.transactions).get()))!;
    Future<void> press(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await settle(tester);
    }

    testWidgets('is offered for it, and saving gives the transaction its items', (tester) async {
      await seed(tester);
      await scanWith(tester, [receiptAnswer()]);
      expect(find.descendant(of: box(), matching: find.text("Add to Existing Transaction?")), findsOneWidget);
      expect(find.descendant(of: box(), matching: find.text("${dayText(DateTime(2026, 3, 4))} · Card")), findsOneWidget);
      await press(tester, "receipt-existing-take");
      expect(find.text("Adding to Existing"), findsOneWidget);
      await press(tester, "receipt-use-items");
      expect(find.text("5 items · 2 categories"), findsOneWidget);
      await press(tester, "save-transaction");
      // Both pages are closed, and there is no second purchase.
      expect(find.byType(AddTransactionPage), findsNothing);
      Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
      expect(shop.compositeFk, isNotNull);
      List<Transaction> rows = await all(tester);
      expect(rows.where((t) => t.compositeFk != shop.compositeFk), isEmpty);
      expect(rows.every((t) => t.dateCreated == when), isTrue);
    });

    testWidgets('takes the category that was picked before the scan, and a new transaction follows its lines',
        (tester) async {
      await seed(tester);
      geminiClient = GeminiClient(
          httpClient: () => MockClient((request) async => http.Response(geminiBody(receiptAnswer()), 200)));
      TransactionCategory home = (await tester.runAsync(() => db.getCategoryInstance("home")))!;
      await pumpAndOpen(
          tester,
          (context) => pushRoute(
              context,
              AddTransactionPage(
                selectedCategory: home,
                startInitialAddTransactionSequence: false,
                routesToPopAfterDelete: RoutesToPopAfterDelete.None,
              )),
          settings: {"receiptScanAttachPhoto": false});
      await tester.tap(find.byIcon(Icons.document_scanner_rounded).first);
      await settle(tester);
      await press(tester, "receipt-source-file");
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);
      Finder header(String name) =>
          find.descendant(of: find.byKey(const ValueKey("receipt-category-name")), matching: find.text(name));
      expect(header("Groceries"), findsOneWidget);
      await press(tester, "receipt-existing-take");
      expect(header("Household"), findsOneWidget);
      await press(tester, "receipt-existing-leave");
      expect(header("Groceries"), findsOneWidget);
      await press(tester, "receipt-existing-take");
      await press(tester, "receipt-use-items");
      await press(tester, "save-transaction");
      CompositeTransaction saved =
          (await tester.runAsync(() => db.select(db.compositeTransactions).getSingle()))!;
      expect(saved.categoryFk, "home");
    });

    testWidgets('can become a new transaction again, on the day of the receipt', (tester) async {
      await seed(tester);
      await scanWith(tester, [receiptAnswer()]);
      await press(tester, "receipt-existing-take");
      expect(find.textContaining("Mar 3"), findsNothing);
      await press(tester, "receipt-existing-leave");
      expect(find.textContaining("Mar 3"), findsOneWidget);
      await press(tester, "receipt-use-items");
      expect(find.byType(AddTransactionPage), findsOneWidget);
      expect((await tester.runAsync<Transaction?>(() => row("shop")))!.compositeFk, isNull);
    });

    testWidgets('going back from its page keeps the page of the new transaction and offers the photo again',
        (tester) async {
      await seed(tester);
      await scanWith(tester, [receiptAnswer()]);
      await press(tester, "receipt-existing-take");
      await press(tester, "receipt-use-items");
      expect(find.text("5 items · 2 categories"), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tester.tap(find.text("Discard"));
      await settle(tester);
      expect(find.byType(AddTransactionPage), findsOneWidget);
      expect(find.text("5 items · 2 categories"), findsNothing);
      expect(keptReceiptPhotos, isNotNull);
      expect((await tester.runAsync<Transaction?>(() => row("shop")))!.compositeFk, isNull);
    });

    testWidgets('takes over the title and the note that were typed before the scan', (tester) async {
      await seed(tester);
      await tester.runAsync(() => (db.update(db.transactions)..where((t) => t.transactionPk.equals("shop")))
          .write(const TransactionsCompanion(note: Value("paid by phone"))));
      geminiClient = GeminiClient(
          httpClient: () => MockClient((request) async => http.Response(geminiBody(receiptAnswer()), 200)));
      await pumpAndOpen(
          tester,
          (context) => pushRoute(
              context,
              AddTransactionPage(
                startInitialAddTransactionSequence: false,
                routesToPopAfterDelete: RoutesToPopAfterDelete.None,
              )),
          settings: {"receiptScanAttachPhoto": false});
      await tester.enterText(find.widgetWithText(TextField, "Title"), "Party food");
      await tester.enterText(find.widgetWithText(TextField, "Notes"), "for Saturday");
      await settle(tester);
      await tester.tap(find.byIcon(Icons.document_scanner_rounded).first);
      await settle(tester);
      await press(tester, "receipt-source-file");
      await tester.tap(find.text("Agree and Send"));
      await settle(tester);
      await press(tester, "receipt-existing-take");
      await press(tester, "receipt-use-items");
      await press(tester, "save-transaction");
      Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
      CompositeTransaction saved =
          (await tester.runAsync(() => db.select(db.compositeTransactions).getSingle()))!;
      expect(shop.compositeFk, saved.compositePk);
      expect(saved.name, "Party food");
      expect(saved.note, "paid by phone\nfor Saturday");
    });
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
    await tester.tap(find.byKey(const ValueKey("save-transaction")));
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

  // Opens the add page with a scan, and picks the file on the source sheet.
  Future<void> openScan(WidgetTester tester,
      {Map<String, dynamic> settings = const {}, void Function()? beforePicking}) async {
    await pumpAndOpen(
      tester,
      (context) => pushRoute(
        context,
        AddTransactionPage(
          selectedDate: when,
          startWithItems: const StartWithItems(scan: true),
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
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
    expect(find.text("Ask AI"), findsOneWidget);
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
    // The add page is as it was, without the box.
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(find.byType(TransactionItemsBox), findsNothing);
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
    expect(find.text("Gemini · gemini-flash-lite-latest"), findsOneWidget);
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
    expect(find.text("Gemini · gemini-flash-latest"), findsOneWidget);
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
    expect(find.text("Ask AI"), findsNothing);
    expect(sent, isEmpty);

    await tester.tap(find.byKey(const ValueKey("add-page-scan-receipt")));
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
    // The lines come to 84.20, so the other two totals make the scan ask twice.
    answerWith([receipt(84.20), for (double total in [90, 95]) ...[receipt(total), receipt(total)]]);
    await openScan(tester, settings: {"receiptScanAttachPhoto": false});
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
    CompositeDraft draft =
        tester.widget<TransactionItemsBox>(find.byType(TransactionItemsBox)).items.draft;
    expect(draft.total, -84.20);
    await scanAgain();
    expect(draft.total, -90);

    await tester.tap(find.byKey(const ValueKey("transaction-amount")));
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
    await tester.tap(find.byKey(const ValueKey("scan-receipt")));
    await settle(tester);
    await tester.tap(find.text("Replace"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("receipt-source-file")));
    await settle(tester);
    await tester.tap(find.text("Cancel").last);
    await settle(tester);
    expect(keptReceiptPhotos, isNotNull);

    await tester.tap(find.byKey(const ValueKey("save-transaction")));
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsNothing);
    expect(keptReceiptPhotos, isNull);
    await dismissSnackbars(tester);
  });

  testWidgets('a transaction saved without a scan leaves the kept photo', (tester) async {
    await seed(tester);
    ReceiptPhotoSet kept = const ReceiptPhotoSet(files: [], photos: []);
    keptReceiptPhotos = kept;
    await pumpAndOpen(
      tester,
      (context) => openDraft(
        context,
        CompositeDraft(walletPk: "card", date: when, items: [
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
    );
    await tester.tap(find.byKey(const ValueKey("save-transaction")));
    await settle(tester);
    expect(find.byType(AddTransactionPage), findsNothing);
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
    expect(find.byType(AddTransactionPage), findsOneWidget);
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
        AiAttachment(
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
        AiAttachment(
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
    final String link = fileLinkOf(fileKeyOf(pdf));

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
      await tester.tap(find.byKey(const ValueKey("save-transaction")));
      await settle(tester);
    }

    Future<List<CompositeTransaction>> composites(WidgetTester tester) async =>
        (await tester.runAsync(() => db.select(db.compositeTransactions).get()))!;

    testWidgets('it gets the link of its photo at once, and the photo uploads', (tester) async {
      await seed(tester);
      await scanDated(tester, DateTime.now());
      await tapSave(tester);
      await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
      CompositeTransaction saved = (await composites(tester)).single;
      expect(saved.note, link);
      expect((await tester.runAsync(() => itemsOf(db, saved.compositePk)))!, hasLength(5));
      expect(find.text("Added"), findsOneWidget);
      expect(find.text("The receipt photo wasn't attached"), findsNothing);
      await tester.runAsync(() => fileUploads.run());
      expect(files.storage.files.values, [pdf]);
      expect(files.storage.files.keys.single, endsWith("receipt-1.pdf"));
      await dismissSnackbars(tester);
    });

    testWidgets('without a connection, it is saved with the link and the photo waits', (tester) async {
      files.storage.failure = const StorageException(StorageProblem.unreachable);
      await seed(tester);
      await scanDated(tester, DateTime.now());
      await tapSave(tester);
      await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
      expect((await composites(tester)).single.note, link);
      expect(files.local.waitingFiles.values, [pdf]);
      expect(find.text("The receipt photo wasn't attached"), findsNothing);
      await dismissSnackbars(tester);
    });

    testWidgets('a user without a storage who connects none keeps the transaction', (tester) async {
      await tester.runAsync(() => connectTestFiles(connected: false));
      await seed(tester);
      await scanDated(tester, DateTime.now());
      await tapSave(tester);
      expect(find.text("For attachments, sync and backups"), findsOneWidget);
      await tester.tapAt(const Offset(180, 10));
      await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
      expect((await composites(tester)).single.note, "");
      expect(find.text("Added"), findsOneWidget);
      expect(find.text("The receipt photo wasn't attached"), findsOneWidget);
      await dismissSnackbars(tester);
    });

    for (bool attach in [true, false]) {
      testWidgets('a deposit voucher comes off the saved total ${attach ? "with" : "without"} a photo',
          (tester) async {
        await seed(tester);
        await scanAnswer(tester, voucherAnswer(date: DateTime.now()), attach: attach);
        expect(find.byKey(const ValueKey("not-itemized")), findsNothing);
        await tapSave(tester);
        await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
        CompositeTransaction saved = (await composites(tester)).single;
        expect(saved.note, attach ? link : "");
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
      expect(find.text("Cannot Create Transaction"), findsOneWidget);
      expect(find.textContaining("invented failure"), findsOneWidget);
      expect(logService.getLogs().first, contains("invented failure"));
      expect(await composites(tester), isEmpty);
      await dismissSnackbars(tester);
      expect(find.byType(AddTransactionPage), findsOneWidget);
      expect(find.text("MILK 1.5% 1L"), findsOneWidget);

      await tester.runAsync(
          () => db.customStatement("DROP TRIGGER invented_failure"));
      await tapSave(tester);
      expect(find.byType(AddTransactionPage), findsNothing);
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
      expect(find.byType(AddTransactionPage), findsNothing);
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
      expect(find.byType(AddTransactionPage), findsOneWidget);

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
              record: ReceiptScanRecord(),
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

          // The name of a line starts where the coloured part of the chip below it does.
          Finder line = find.byKey(const ValueKey("receipt-line-0"));
          Finder part(Type type) => find.descendant(of: line, matching: find.byType(type)).first;
          double chip = tester.getRect(part(TransactionTag)).left + 3;
          expect(tester.getRect(part(TextFont)).left, closeTo(chip, 0.01));
          // The dot of a line to check starts there too, close to the chip after it.
          Rect dot = tester.getRect(find.byKey(const ValueKey("receipt-line-dot")));
          expect(dot.left, closeTo(chip, 0.01));
          Finder checked = find.ancestor(
              of: find.text("Groceries?"), matching: find.byType(TransactionTag));
          expect(tester.getRect(checked).left + 3 - dot.right, closeTo(4, 0.01));

          await tester.tap(find.text("By Category"));
          await settle(tester);
          expect(appStateSettings["receiptScanDetail"], "categories");
          // The count of a folded row without an amber dot starts at the name too.
          double left(String text) => tester.getRect(find.text(text)).left;
          expect(left("1 line"), closeTo(left("Household"), 0.01));
          // The folded item, and the receipt's own category in the header card.
          expect(find.text("Groceries"), findsNWidgets(2));
          expect(find.text("4 lines"), findsOneWidget);
          expect(find.text("Household"), findsOneWidget);

          // The switch changes this scan only; AI settings hold the default.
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

    for (double scale in [1.0, 1.5]) {
      testWidgets('a line that is a transfer shows its account and no category, at text scale $scale', (tester) async {
        await seed(tester);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await review(
          tester,
          CompositeDraft(walletPk: "card", date: when),
          receiptAnswer(),
          settings: {"receiptScanDetail": "lines", "cachedCurrencyExchange": {"usd": 1, "eur": 0.9}},
          act: () async {
            tester.view.physicalSize = const Size(360, 2400);
            await settle(tester);
            Finder row = find.byKey(const ValueKey("receipt-line-5"));
            Finder inRow(String text) => find.descendant(of: row, matching: find.text(text));
            Finder inSheet(Finder finder) => find.descendant(of: find.byType(CompositeItemSheet), matching: finder);
            void expectTransferIcon() => expect(
                tester.widget<CategoryIcon>(find.descendant(of: row, matching: find.byType(CategoryIcon))).category?.name,
                "Balance Correction");

            await tester.tap(row);
            await settle(tester);
            await tester.tap(inSheet(find.text("Transfer")).last);
            await settle(tester);
            await tester.tap(inSheet(find.text("Euro card")).first);
            await settle(tester);
            await tester.tap(inSheet(find.text("Done")));
            await settle(tester);
            expect(inRow("BREAD AND BUTTER"), findsOneWidget);
            expect(inRow("→ Euro card"), findsOneWidget);
            expect(inRow("Select Category"), findsNothing);
            expectTransferIcon();

            // Without a name, the account is the title, over the printed name.
            await tester.tap(row);
            await settle(tester);
            await tester.enterText(inSheet(find.byType(TextField)).first, "");
            await settle(tester);
            await tester.tap(inSheet(find.text("Done")));
            await settle(tester);
            expect(inRow("To Euro card"), findsOneWidget);
            expect(inRow("BREAD AND BUTTER"), findsOneWidget);
            expect(inRow("→ Euro card"), findsNothing);

            await tester.tap(find.text("By Category"));
            await settle(tester);
            expect(inRow("To Euro card"), findsOneWidget);
            expect(inRow("1 line"), findsOneWidget);
            expectTransferIcon();
            expect(find.text("Select Category"), findsNothing);
            expect(tester.takeException(), isNull);
          },
        );
      });
    }

    testWidgets('a receipt in euros on a dollar charge stays in euros beside the charge',
        (tester) async {
      await seed(tester, charge: -96.00);
      Transaction shop = (await tester.runAsync<Transaction?>(() => row("shop")))!;
      CompositeDraft draft = draftFromTransaction(shop);
      Map<String, Object?> answer = receiptAnswer(currency: "EUR", total: 84.20);
      ReceiptReviewResult? result = await review(
        tester,
        draft,
        answer,
        act: () async {
          expect(find.text("Charge −96 USD (kept)"), findsOneWidget);
          expect(checkLine(tester), "Items 84.20 EUR = total 84.20 EUR ✓");
          expect(find.byKey(const ValueKey("receipt-mismatch")), findsNothing);
          await tester.tap(find.byKey(const ValueKey("receipt-use-items")));
          await settle(tester);
        },
      );
      expect(result!.items!.first.unitPrice, 3.20);
      expect(result.date, when, reason: "the charge's own date stays");
      applyReceiptToDraft(draft, result.items!,
          result: parseReceipt(answer), paid: result.paid, account: wallets.indexedByPk["card"]);
      expect(draft.total, -84.20);
      expect(draft.payment!.accountAmount, -96);
      expect(draft.payment!.originalCurrency, "eur");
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
            // With room beside the name, the date stands on its baseline.
            tester.view.physicalSize = const Size(700, 2400);
            await settle(tester);
            expect(tester.getTopLeft(date).dx,
                greaterThan(tester.getTopRight(find.text("Supermarket").first).dx));
            expectSameBaseline(tester, find.text("Supermarket").first, date);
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

    testWidgets('a receipt in euros keeps an amount typed in dollars as the one charged', (tester) async {
      await seed(tester);
      CompositeDraft draft = typedDraft(-96);
      Map<String, Object?> answer = voucherAnswer(currency: "EUR");
      ReceiptReviewResult? result = await review(
        tester,
        draft,
        answer,
        settings: {"receiptScanDetail": "lines"},
        act: () async {
          expect(find.text("Expected 96 USD"), findsOneWidget);
          expect(checkLine(tester), "Items 81.70 EUR = total 81.70 EUR ✓");
          expect(mismatch(), findsNothing);
          await useItems(tester);
        },
      );
      applyReceiptToDraft(draft, result!.items!,
          result: parseReceipt(answer), paid: result.paid, account: wallets.indexedByPk["card"]);
      expect(draft.total, -81.70);
      expect(draft.notItemized, 0);
      expect(draft.payment!.accountAmount, -96);
      expect(draft.payment!.source, AccountAmountSource.userAmount);
      expect(draft.items.first.amount, -6.40);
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
