import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/activityPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/openTransaction.dart';
import 'package:budget/pages/external/addFromExternal.dart' show openSettledRow;
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/depositsCategory.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/struct/external/decisions.dart' show SettledRow;
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/functions.dart' show pushRoute;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show openCashcavalEntry;
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/incomeExpenseTabSelector.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/linkPickerSheet.dart';
import 'package:budget/widgets/transactionPicker.dart' show PickerFoldCheck, PickerSectionTitle, PickerSort, PickerSortField;
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart'
    show navigatorKey, snackbarKey;
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/transactionEntries.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart' show TransactionEntry;
import 'package:budget/widgets/transactionLinksSection.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/day_text.dart';
import 'helpers/file_storage.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

TransactionWallet wallet(String pk, String name) => TransactionWallet(
      walletPk: pk,
      name: name,
      colour: "#ff0000",
      dateCreated: DateTime(2026),
      order: 0,
      currency: "usd",
      decimals: 2,
      archived: false,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;
  late String mallPk;
  final DateTime today = DateTime.now();
  DateTime daysAgo(int days) => DateTime(today.year, today.month, today.day, 12)
      .subtract(Duration(days: days));
  final AllWallets wallets = AllWallets(
    list: [wallet("card", "Card"), wallet("savings", "Savings")],
    indexedByPk: {
      "card": wallet("card", "Card"),
      "savings": wallet("savings", "Savings"),
    },
  );

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  Future<void> insert(String pk, String name, double amount, DateTime date,
      {String category = "clothing",
      String wallet = "card",
      String? linkedTo,
      TransactionLinkType? type}) async {
    await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value(pk),
          name: name,
          amount: amount,
          note: "",
          categoryFk: category,
          walletFk: Value(wallet),
          dateCreated: Value(date),
          income: Value(amount > 0),
          paid: Value(true),
          linkedTransactionFk: Value(linkedTo),
          linkType: Value(type),
        ));
  }

  // Shoes and socks in Clothing, a market run of the same amount as the shoes in Food, a mall
  // receipt with a jacket and a snack, and an old coat.
  Future<void> seed(WidgetTester tester) async {
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await tester.runAsync(() async {
      for ((String, String) w in [("card", "Card"), ("savings", "Savings")]) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value(w.$1), name: w.$2, order: 0, currency: Value("usd")));
      }
      int order = 0;
      for ((String, String) c in [
        ("0", "Balance Correction"),
        ("clothing", "Clothing"),
        ("food", "Food"),
      ]) {
        await db.into(db.categories).insert(CategoriesCompanion.insert(
            categoryPk: Value(c.$1), name: c.$2, order: order++));
      }
      await insert("shoes", "Running shoes", -40, daysAgo(6));
      await insert("socks", "Socks", -60, daysAgo(3));
      await insert("market", "Market", -40, daysAgo(20), category: "food");
      await insert("coat", "Coat", -90, daysAgo(200));
      CompositeDraft draft = CompositeDraft(
        name: "Mall",
        walletPk: "card",
        date: daysAgo(8),
        items: [
          CompositeItemDraft(
              name: "Jacket",
              amount: -80,
              kind: CompositeItemKind.expense,
              categoryPk: "clothing"),
          CompositeItemDraft(
              name: "Snack", amount: -5, kind: CompositeItemKind.expense, categoryPk: "food"),
        ],
      );
      await saveComposite(db, draft);
      mallPk = draft.compositePk!;
    });
  }

  Widget app(Widget home, {AllComposites? composites, AllLinks? links}) =>
      EasyLocalization(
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
              if (composites != null) Provider<AllComposites>.value(value: composites),
              if (links != null) Provider<AllLinks>.value(value: links),
            ],
            child: MaterialApp(
              navigatorKey: navigatorKey,
              localizationsDelegates: context.localizationDelegates,
              supportedLocales: context.supportedLocales,
              locale: context.locale,
              builder: (context, child) =>
                  Stack(children: [child!, GlobalSnackbar(key: snackbarKey)]),
              home: home,
            ),
          ),
        ),
      );

  void closeOnTearDown(WidgetTester tester) => addTearDown(() async {
        await tester.pumpWidget(Container());
        await tester.pump(const Duration(seconds: 1));
        await db.close();
        await tester.pump(const Duration(seconds: 1));
      });

  // Pumps a page with a button that runs `open`, and taps it.
  Future<void> pumpAndOpen(
      WidgetTester tester, Future<void> Function(BuildContext context) open) async {
    await loadTestSettings({"selectedWalletPk": "card"});
    AllComposites composites = (await tester.runAsync(() => loadAllComposites(db)))!;
    tester.view.physicalSize = const Size(500, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => open(context),
            child: const Text("open"),
          ),
        ),
      ),
      composites: composites,
    ));
    await settle(tester);
    await tester.tap(find.text("open"));
    await settle(tester);
    closeOnTearDown(tester);
  }

  Transaction refund({double amount = 40, String category = "clothing"}) => Transaction(
        transactionPk: "new",
        name: "",
        amount: amount,
        note: "",
        categoryFk: category,
        walletFk: "card",
        dateCreated: today,
        income: true,
        paid: true,
        skipPaid: false,
      );

  group('link picker', () {
    testWidgets('best matches come first, the same amount at the top, amounts in one column',
        (tester) async {
      await seed(tester);
      await pumpAndOpen(tester, (context) => openLinkPicker(context, row: refund()));
      expect(find.text("Refund For…"), findsOneWidget);
      expect(find.widgetWithText(PickerSectionTitle, "Best match"), findsOneWidget);
      expect(find.text("Earlier"), findsOneWidget);
      double top(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
      // Shoes have the same amount; socks are newer than the mall's jacket.
      expect(top("link-candidate-shoes"), lessThan(top("link-candidate-socks")));
      expect(top("link-candidate-socks"),
          lessThan(top("link-composite-$mallPk")));
      expect(top("link-composite-$mallPk"), lessThan(top("link-candidate-market")));
      expect(tester.getTopLeft(find.text("Earlier")).dy,
          lessThan(top("link-candidate-market")));
      // The market run has the same amount too, in another category.
      expect(find.text("same amount"), findsNWidgets(2));
      // The coat is older than the window until Show Older.
      expect(find.byKey(const ValueKey("link-candidate-coat")), findsNothing);
      // The amounts end at one edge, also beside the button of a receipt.
      double amountEnd(String key) => tester
          .getTopRight(find.descendant(
              of: find.byKey(ValueKey(key)), matching: find.byWidgetPredicate(
                  (w) => w is TextFont && w.fontSize == 15 && w.fontWeight == FontWeight.bold)))
          .dx;
      expect(amountEnd("link-candidate-shoes"), closeTo(amountEnd("link-candidate-market"), 0.5));
      expect(amountEnd("link-candidate-shoes"), closeTo(amountEnd("link-composite-$mallPk"), 0.5));
      // A receipt's icon is as wide as a category's, so the names start at one edge.
      double nameStart(String key) => tester
          .getTopLeft(find.descendant(
              of: find.byKey(ValueKey(key)), matching: find.byType(TextFont)).first)
          .dx;
      expect(nameStart("link-composite-$mallPk"),
          closeTo(nameStart("link-candidate-shoes"), 0.01));
      // Each row ends with its radio button, and the amount stands in the middle of the row's height. Link stays off
      // until one is chosen.
      Finder shoes = find.byKey(const ValueKey("link-candidate-shoes"));
      Finder radio = find.descendant(of: shoes, matching: find.byIcon(Icons.radio_button_off_rounded));
      expect(tester.getTopLeft(radio).dx, greaterThan(amountEnd("link-candidate-shoes")));
      Finder button = find.byKey(ValueKey("link-expand-$mallPk"));
      expect(tester.getCenter(button).dx, closeTo(tester.getCenter(radio).dx, 0.5));
      Finder amount = find.descendant(
          of: shoes,
          matching: find.byWidgetPredicate(
              (w) => w is TextFont && w.fontSize == 15 && w.fontWeight == FontWeight.bold));
      expect(tester.getCenter(amount).dy, closeTo(tester.getCenter(shoes).dy, 0.5));
      expect(tester.getCenter(radio).dy, closeTo(tester.getCenter(shoes).dy, 0.5));
      // The icon is as far from the edge of the tint as in a list of transactions.
      Finder icon = find.descendant(of: shoes, matching: find.byType(CategoryIcon));
      expect(tester.getTopLeft(icon).dx - tester.getTopLeft(shoes).dx, 10);
      expect(find.byIcon(Icons.radio_button_checked_rounded), findsNothing);
      expect(tester.widget<Button>(find.byKey(const ValueKey("link-confirm"))).disabled, true);
      await tester.tap(shoes);
      await settle(tester);
      expect(find.byIcon(Icons.radio_button_checked_rounded), findsOneWidget);
      expect(tester.widget<Button>(find.byKey(const ValueKey("link-confirm"))).disabled, false);
      // Show Older is the last thing in the list.
      Finder older = find.byKey(const ValueKey("link-show-older"));
      expect(tester.getTopLeft(older).dy, greaterThan(top("link-candidate-market")));
      await tester.ensureVisible(older);
      await settle(tester);
      await tester.tap(older);
      await settle(tester);
      expect(find.byKey(const ValueKey("link-candidate-coat")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the list goes by date or amount too, and keeps the order for the next time', (tester) async {
      await seed(tester);
      Future<void> open() => pumpAndOpen(tester, (context) => openLinkPicker(context, row: refund()));
      List<String> rows() {
        Map<String, double> tops = {
          for (String key in ["link-candidate-shoes", "link-candidate-socks", "link-candidate-market",
              "link-composite-$mallPk"])
            key.split("-").sublist(2).join("-"): tester.getTopLeft(find.byKey(ValueKey(key))).dy,
        };
        return tops.keys.toList()..sort((a, b) => tops[a]!.compareTo(tops[b]!));
      }

      Future<void> tap(String chip) async {
        await tester.tap(find.text(chip));
        await settle(tester);
      }

      await open();
      expect(rows(), ["shoes", "socks", mallPk, "market"]);
      await tap("Date");
      expect(rows(), ["socks", "shoes", mallPk, "market"]);
      // One order, so nothing stands apart.
      expect(find.text("Earlier"), findsNothing);
      await tap("Date ↓");
      expect(rows(), ["market", mallPk, "shoes", "socks"]);
      // A receipt counts with its total. Equal amounts keep the better match first.
      await tap("Amount");
      expect(rows(), [mallPk, "socks", "shoes", "market"]);
      expect(appStateSettings[PickerSort.linksKey], "amount:desc");
      expect(PickerSort.of(PickerSort.entriesKey).field, PickerSortField.bestMatch);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a receipt expands to its items, and one item is linked with the chosen kind',
        (tester) async {
      await seed(tester);
      LinkPick? pick;
      await pumpAndOpen(tester, (context) async {
        pick = await openLinkPicker(context, row: refund());
      });
      Transaction jacket = (await tester.runAsync(() async =>
          (await (db.select(db.transactions)..where((t) => t.name.equals("Jacket")))
              .getSingle())))!;
      Finder jacketRow = find.byKey(ValueKey("link-candidate-${jacket.transactionPk}"));
      expect(jacketRow, findsNothing);
      // The receipt stands once, in the place of its best item.
      expect(find.text("Mall"), findsOneWidget);
      await tester.ensureVisible(find.byKey(ValueKey("link-expand-$mallPk")));
      await settle(tester);
      await tester.tap(find.byKey(ValueKey("link-expand-$mallPk")));
      await settle(tester);
      expect(jacketRow, findsOneWidget);
      await tester.ensureVisible(jacketRow);
      await settle(tester);
      // All of its items show, also the snack, which is no best match.
      expect(find.text("Snack"), findsOneWidget);
      await tester.tap(jacketRow);
      await settle(tester);
      await tester.ensureVisible(find.text("Cashback"));
      await settle(tester);
      await tester.tap(find.text("Cashback"));
      await settle(tester);
      expect(find.byIcon(Icons.check_box_rounded), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("link-confirm")));
      await settle(tester);
      expect(find.byType(LinkPickerSheet), findsNothing);
      expect(pick?.target?.transactionPk, jacket.transactionPk);
      expect(pick?.type, TransactionLinkType.cashback);
      expect(tester.takeException(), isNull);
    });

    testWidgets('search narrows the list, and what is chosen stays in it', (tester) async {
      await seed(tester);
      Transaction shoes = (await tester.runAsync<Transaction?>(() => db.tryGetTransactionFromPk("shoes")))!;
      await pumpAndOpen(
          tester,
          (context) => openLinkPicker(context,
              row: refund(), current: shoes, currentType: TransactionLinkType.refund));
      expect(find.byIcon(Icons.radio_button_checked_rounded), findsOneWidget);
      Finder search = find.descendant(
          of: find.byKey(const ValueKey("link-search")), matching: find.byType(TextField));
      // The coat is older than the days that the list covers.
      await tester.enterText(search, "coat");
      await settle(tester);
      expect(find.byKey(const ValueKey("link-candidate-coat")), findsOneWidget);
      await tester.enterText(search, "sock");
      await settle(tester);
      expect(find.byKey(const ValueKey("link-candidate-socks")), findsOneWidget);
      expect(find.byKey(const ValueKey("link-candidate-market")), findsNothing);
      // The search covers every day, and what is chosen stays in sight.
      expect(find.byKey(const ValueKey("link-show-older")), findsNothing);
      expect(find.byKey(const ValueKey("link-candidate-shoes")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Choose waits for a change of a link that is there, and another kind is one', (tester) async {
    await seed(tester);
    LinkPick? pick;
    Transaction shoes = (await tester.runAsync<Transaction?>(() => db.tryGetTransactionFromPk("shoes")))!;
    await pumpAndOpen(tester, (context) async {
      pick = await openLinkPicker(context,
          row: refund(), current: shoes, currentType: TransactionLinkType.refund);
    });
    expect(tester.widget<Button>(find.byKey(const ValueKey("link-confirm"))).disabled, true);
    await tester.tap(find.text("Cashback"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("link-confirm")));
    await settle(tester);
    expect([pick?.target?.transactionPk, pick?.type], ["shoes", TransactionLinkType.cashback]);
    expect(tester.takeException(), isNull);
  });

  group('refunds card', () {
    Future<void> pumpCard(WidgetTester tester, List<(String, double, String)> back) async {
      await loadTestSettings({"selectedWalletPk": "card"});
      Transaction target = (await tester.runAsync<Transaction?>(() async {
        await db.delete(db.transactions).go();
        await insert("shoes", "Running shoes", -120, DateTime(2026, 3, 28));
        int n = 0;
        for ((String, double, String) b in back) {
          await insert("back-${n++}", "", b.$2, DateTime(2026, 4, 3 + n),
              wallet: b.$3,
              linkedTo: "shoes",
              type: TransactionLinkType.values.byName(b.$1));
        }
        return db.tryGetTransactionFromPk("shoes");
      }))!;
      List<Transaction> linked =
          (await tester.runAsync(() => linkedRowsOf(db, "shoes")))!;
      tester.view.physicalSize = const Size(500, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(Scaffold(
        body: SingleChildScrollView(
            child: LinkedCard(target: target, linked: linked, onOpen: (_) {}, onAdd: (_) {})),
      )));
      await settle(tester);
    }

    testWidgets('lists each linked row and sums what was paid, what came back and the net',
        (tester) async {
      await seed(tester);
      closeOnTearDown(tester);
      await pumpCard(tester, [("refund", 40, "card"), ("cashback", 5, "savings")]);
      expect(find.text("Fees and Refunds"), findsOneWidget);
      expect(find.text("Refund · ${dayText(DateTime(2026, 4, 4))}"), findsOneWidget);
      // A row in another account names it.
      expect(find.text("Cashback · ${dayText(DateTime(2026, 4, 5))} · Savings"), findsOneWidget);
      expect(find.textContaining("Paid 120"), findsOneWidget);
      expect(find.textContaining("back 45"), findsOneWidget);
      expect(find.textContaining("net 75"), findsOneWidget);
      expect(find.text("More came back than was paid"), findsNothing);
      expect(find.byKey(const ValueKey("linked-add-fee")), findsOneWidget);
      expect(find.byKey(const ValueKey("linked-add-refund")), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('turns amber when more came back than was paid', (tester) async {
      await seed(tester);
      closeOnTearDown(tester);
      await pumpCard(tester, [("refund", 120, "card"), ("cashback", 10, "card")]);
      expect(find.text("More came back than was paid"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('list chips', () {
    Future<void> pumpList(WidgetTester tester,
        {bool countWithPurchase = true,
        bool sameDay = false}) async {
      await loadTestSettings({
        "selectedWalletPk": "card",
        "linkedCountWithOriginal": countWithPurchase,
      });
      await tester.runAsync(() async {
        await db.delete(db.transactions).go();
        await insert("shoes", "Running shoes", -120, DateTime(2026, 3, 28, 10));
        await insert("back", "Return", 40,
            sameDay ? DateTime(2026, 3, 28, 18) : DateTime(2026, 4, 3),
            linkedTo: "shoes", type: TransactionLinkType.refund);
        await insert("socks", "Socks", -10, DateTime(2026, 3, 28, 12));
      });
      AllLinks links = (await tester.runAsync(() => loadAllLinks(db)))!;
      AllComposites composites = (await tester.runAsync(() => loadAllComposites(db)))!;
      tester.view.physicalSize = const Size(500, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(
        Scaffold(
          body: SingleChildScrollView(
            child: TransactionEntries(
              null,
              null,
              renderType: TransactionEntriesRenderType.nonSlivers,
              listID: "links",
            ),
          ),
        ),
        composites: composites,
        links: links,
      ));
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('a refund has the day of its purchase; the purchase what came back', (tester) async {
      await seed(tester);
      closeOnTearDown(tester);
      await pumpList(tester);
      expect(find.text("↩ ${dayText(DateTime(2026, 3, 28))}"), findsOneWidget);
      expect(find.textContaining("counts in"), findsNothing);
      expect(find.text("↩ 40 USD back"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a same-day refund hangs under its purchase, without the purchase chip',
        (tester) async {
      await seed(tester);
      closeOnTearDown(tester);
      await pumpList(tester, sameDay: true);
      Finder child = find.byKey(const ValueKey("linked-child-back"));
      expect(child, findsOneWidget);
      expect(find.text("↩ ${dayText(DateTime(2026, 3, 28))}"), findsNothing);
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      // Newest first would put the refund and the socks above the shoes; the refund follows them.
      expect(top("Socks"), lessThan(top("Running shoes")));
      expect(top("Running shoes"), lessThan(top("Return")));
      // The refund's row starts further in, and its amount stays in the column of the others.
      expect(tester.getTopLeft(find.text("Return")).dx,
          greaterThan(tester.getTopLeft(find.text("Running shoes")).dx));
      expect(tester.getTopRight(find.text("40 USD")).dx,
          closeTo(tester.getTopRight(find.text("10 USD")).dx, 0.5));
      expect(tester.takeException(), isNull);
    });

    for (bool on in [true, false]) {
      testWidgets('the row of the purchase names the month a refund counts in, setting ${on ? "on" : "off"}',
          (tester) async {
        await seed(tester);
        closeOnTearDown(tester);
        await loadTestSettings({"selectedWalletPk": "card", "linkedCountWithOriginal": on});
        Transaction shoes = (await tester.runAsync<Transaction?>(() async {
          await insert("march", "Running shoes", -120, DateTime(2026, 3, 28));
          return db.tryGetTransactionFromPk("march");
        }))!;
        await tester.pumpWidget(app(Scaffold(
          body: MainTransactionRow(
            target: shoes,
            type: TransactionLinkType.refund,
            rowDate: DateTime(2026, 4, 3),
            onChoose: () {},
          ),
        )));
        await tester.pump();
        for (String text in ["Running shoes", dayText(DateTime(2026, 3, 28)), on ? "Refund for · counts in March" : "Refund for"]) {
          expect(find.text(text), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets('Add Refund opens the add page with the open amount, the category and the link',
      (tester) async {
    await seed(tester);
    Transaction shoes = (await tester.runAsync<Transaction?>(() async {
      await insert("back", "", 15, daysAgo(2), linkedTo: "shoes", type: TransactionLinkType.refund);
      await (db.update(db.transactions)..where((t) => t.transactionPk.equals("shoes")))
          .write(const TransactionsCompanion(amount: Value(-120)));
      return db.tryGetTransactionFromPk("shoes");
    }))!;
    await pumpAndOpen(tester, (context) => openAddRefund(context, shoes));
    expect(find.byType(AddTransactionPage), findsOneWidget);
    expect(find.textContaining("105"), findsWidgets);
    expect(find.text("Clothing"), findsWidgets);
    Finder main = find.byKey(const ValueKey("main-transaction"));
    expect(find.descendant(of: main, matching: find.text("Running shoes")), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a deposit word in the title puts a new transaction in Deposits', (tester) async {
    await seed(tester);
    await pumpAndOpen(
        tester,
        (context) => pushRoute(
            context,
            AddTransactionPage(
              routesToPopAfterDelete: RoutesToPopAfterDelete.None,
              startInitialAddTransactionSequence: false,
            )));
    await tester.runAsync(() => createDepositsCategory(db));
    expect(find.text("Deposits"), findsNothing);
    await tester.enterText(
        find.descendant(of: find.byType(TitleInput), matching: find.byType(TextField)).first,
        "Pfand");
    await settle(tester);
    expect(find.text("Deposits"), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  group('an item opens in its receipt', () {
    Future<Transaction> itemNamed(WidgetTester tester, String name) async =>
        (await tester.runAsync(() => (db.select(db.transactions)
              ..where((t) => t.name.equals(name) & t.compositeFk.isNotNull()))
            .getSingle()))!;

    void expectReceipt(String item) {
      expect(find.byType(TransactionItemsBox), findsOneWidget);
      expect(
          find.descendant(of: find.byType(CompositeItemSheet), matching: find.widgetWithText(TextField, item)),
          findsOneWidget);
    }

    testWidgets('from the chip of its refund', (tester) async {
      await seed(tester);
      closeOnTearDown(tester);
      await loadTestSettings({"selectedWalletPk": "card"});
      Transaction jacket = await itemNamed(tester, "Jacket");
      await tester.runAsync(() => insert("back", "Return", 80, daysAgo(1),
          linkedTo: jacket.transactionPk, type: TransactionLinkType.refund));
      Transaction back =
          (await tester.runAsync<Transaction?>(() => db.tryGetTransactionFromPk("back")))!;
      AllLinks links = (await tester.runAsync(() => loadAllLinks(db)))!;
      tester.view.physicalSize = const Size(500, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app(
        Scaffold(
          body: TransactionEntry(
            transaction: back,
            openPage: const SizedBox(),
            listID: "links",
          ),
        ),
        links: links,
      ));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("link-chip")));
      await settle(tester);
      expectReceipt("Jacket");
      expect(tester.takeException(), isNull);
    });

    testWidgets('from the refunds of its purchase', (tester) async {
      await seed(tester);
      Transaction shoes =
          (await tester.runAsync<Transaction?>(() => db.tryGetTransactionFromPk("shoes")))!;
      await tester.runAsync(() async {
        CompositeDraft draft = await refundItemsDraft(
            db, [shoes, (await db.tryGetTransactionFromPk("socks"))!], name: "Return");
        await saveComposite(db, draft);
      });
      List<Transaction> linked = (await tester.runAsync(() => linkedRowsOf(db, "shoes")))!;
      await pumpAndOpen(
          tester,
          (context) => pushRoute(
              context,
              Scaffold(
                  body: LinkedCard(
                      target: shoes,
                      linked: linked,
                      onOpen: (row) => openStoredTransaction(context, row)))));
      await tester.tap(find.byKey(ValueKey("refund-row-${linked.single.transactionPk}")));
      await settle(tester);
      expectReceipt("Running shoes");
      expect(tester.takeException(), isNull);
    });

    testWidgets('from the activity log', (tester) async {
      await seed(tester);
      await pumpAndOpen(tester, (context) => pushRoute(context, const ActivityPage()));
      await tester.tap(find.text("Jacket"));
      await settle(tester);
      expectReceipt("Jacket");
      expect(tester.takeException(), isNull);
    });

    // A bank row can name a transaction that has become an item since.
    for ((String, Future<void> Function(BuildContext, String)) open in [
      (
        "a bank row that needs no answer",
        (context, pk) => openSettledRow(
            context, "e1", SettledRow(CashcavalEntryRef(transactionPk: pk)))
      ),
      ("the balance card", (context, pk) => openCashcavalEntry(context, "t:$pk")),
    ]) {
      testWidgets('from ${open.$1}', (tester) async {
        await seed(tester);
        Transaction jacket = await itemNamed(tester, "Jacket");
        await pumpAndOpen(tester, (context) => open.$2(context, jacket.transactionPk));
        expectReceipt("Jacket");
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('from the other side of a transfer item, and a plain row on its own page',
        (tester) async {
      await seed(tester);
      late Transaction leg, plain;
      await tester.runAsync(() async {
        CompositeDraft draft = CompositeDraft(
          name: "Bistro",
          walletPk: "card",
          date: daysAgo(2),
          items: [
            CompositeItemDraft(
                name: "My share",
                amount: -45,
                kind: CompositeItemKind.expense,
                categoryPk: "food"),
            CompositeItemDraft(
                name: "Friends",
                amount: -135,
                kind: CompositeItemKind.transfer,
                transferWalletPk: "savings"),
          ],
        );
        await saveComposite(db, draft);
        leg = (await db.tryGetTransactionFromPk(draft.items.last.legPk!))!;
        plain = (await db.tryGetTransactionFromPk("shoes"))!;
      });
      await pumpAndOpen(tester, (context) => openStoredTransaction(context, leg));
      expectReceipt("Friends");
      await tester.pumpWidget(Container());
      await pumpAndOpen(tester, (context) => openStoredTransaction(context, plain));
      expect(find.byType(AddTransactionPage), findsOneWidget);
      expect(find.byType(TransactionItemsBox), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('refund several items', () {
    Future<Transaction?> load(WidgetTester tester, String pk) =>
        tester.runAsync<Transaction?>(() => db.tryGetTransactionFromPk(pk));

    Future<Transaction> itemNamed(WidgetTester tester, String name) async =>
        (await tester.runAsync(() =>
            (db.select(db.transactions)..where((t) => t.name.equals(name))).getSingle()))!;

    // Unfolds the Mall receipt in the picker and checks its jacket and snack.
    Future<void> chooseBoth(WidgetTester tester, Transaction jacket, Transaction snack) async {
      Finder arrow = find.byKey(ValueKey("link-expand-$mallPk"));
      await tester.ensureVisible(arrow);
      await settle(tester);
      await tester.tap(arrow);
      await settle(tester);
      for (Transaction t in [jacket, snack]) {
        Finder row = find.byKey(ValueKey("link-candidate-${t.transactionPk}"));
        await tester.ensureVisible(row);
        await settle(tester);
        await tester.tap(row);
        await settle(tester);
      }
      expect(find.byIcon(Icons.check_box_rounded), findsNWidgets(2));
      expect(find.text("Refund 2 Items"), findsOneWidget);
    }

    testWidgets('a check mark stays among the items of one receipt, and a fee takes one item',
        (tester) async {
      await seed(tester);
      await tester.runAsync(() => saveComposite(
            db,
            CompositeDraft(name: "Outlet", walletPk: "card", date: daysAgo(12), items: [
              CompositeItemDraft(name: "Hat", amount: -45, kind: CompositeItemKind.expense, categoryPk: "clothing"),
              CompositeItemDraft(name: "Belt", amount: -50, kind: CompositeItemKind.expense, categoryPk: "clothing"),
            ]),
          ));
      LinkPick? pick;
      await pumpAndOpen(tester, (context) async {
        pick = await openLinkPicker(context, row: refund());
      });
      Transaction hat = await itemNamed(tester, "Hat");
      Future<void> tap(String key) async {
        await tester.ensureVisible(find.byKey(ValueKey(key)));
        await settle(tester);
        await tester.tap(find.byKey(ValueKey(key)));
        await settle(tester);
      }

      Finder checks = find.byIcon(Icons.check_box_rounded), radios = find.byIcon(Icons.radio_button_checked_rounded);
      Transaction jacket = await itemNamed(tester, "Jacket");
      await chooseBoth(tester, jacket, await itemNamed(tester, "Snack"));
      // The button of their receipt folds them and leaves them chosen.
      PickerFoldCheck fold(String compositePk) =>
          tester.widget<PickerFoldCheck>(find.byKey(ValueKey("link-expand-" + compositePk)));
      Finder jacketRow = find.byKey(ValueKey("link-candidate-${jacket.transactionPk}"));
      await tap("link-expand-$mallPk");
      expect(jacketRow, findsNothing);
      expect([fold(mallPk).partly, fold(mallPk).checked], [true, false]);
      expect(find.text("Refund 2 Items"), findsOneWidget);
      await tap("link-expand-$mallPk");
      expect(checks, findsNWidgets(2));
      // A tap on the receipt itself chooses all of it in their place, where that is possible.
      if (fold(mallPk).choosable) {
        await tap("link-composite-$mallPk");
        expect([fold(mallPk).partly, fold(mallPk).checked], [false, true]);
        expect(checks, findsNothing);
        expect(jacketRow, findsOneWidget);
      }
      // An item of another receipt takes the place of what was chosen.
      await tap("link-expand-${hat.compositeFk}");
      await tap("link-candidate-${hat.transactionPk}");
      expect([checks, find.text("Choose")], everyElement(findsOneWidget));
      // So does another transaction, and the other way round.
      await tap("link-candidate-shoes");
      expect([checks.evaluate().length, radios.evaluate().length], [0, 1]);
      await tap("link-candidate-${hat.transactionPk}");
      expect([checks.evaluate().length, radios.evaluate().length], [1, 0]);
      // A second tap takes the check mark off, and nothing is left to link.
      await tap("link-candidate-${hat.transactionPk}");
      expect(tester.widget<Button>(find.byKey(const ValueKey("link-confirm"))).disabled, true);
      await tap("link-candidate-${hat.transactionPk}");
      await tap("link-confirm");
      expect([pick?.target?.transactionPk, pick?.items], [hat.transactionPk, isEmpty]);
      expect(tester.takeException(), isNull);

      // A fee is for one of them, so the items have radio buttons.
      await tester.pumpWidget(Container());
      await pumpAndOpen(
          tester, (context) => openLinkPicker(context, row: refund().copyWith(income: false, amount: -1)));
      await tap("link-expand-${hat.compositeFk}");
      expect(find.byIcon(Icons.check_box_outline_blank_rounded), findsNothing);
      await tap("link-candidate-${hat.transactionPk}");
      expect(radios, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the picker chooses several items of one receipt',
        (tester) async {
      await seed(tester);
      LinkPick? pick;
      await pumpAndOpen(tester, (context) async {
        pick = await openLinkPicker(context, row: refund());
      });
      Transaction jacket = await itemNamed(tester, "Jacket");
      Transaction snack = await itemNamed(tester, "Snack");
      await chooseBoth(tester, jacket, snack);
      await tester.tap(find.byKey(const ValueKey("link-confirm")));
      await settle(tester);
      expect(pick?.target, isNull);
      expect(pick?.items.map((t) => t.transactionPk), [jacket.transactionPk, snack.transactionPk]);
      expect(pick?.type, TransactionLinkType.refund);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a refund that names several items opens as a receipt with a linked item each',
        (tester) async {
      await seed(tester);
      await tester.runAsync(() => insert("back", "Mall return", 85, daysAgo(1),
          linkedTo: "shoes", type: TransactionLinkType.refund));
      Transaction back = (await load(tester, "back"))!;
      await pumpAndOpen(
          tester,
          (context) => pushRoute(
              context,
              AddTransactionPage(
                transaction: back,
                routesToPopAfterDelete: RoutesToPopAfterDelete.One,
              )));
      await tester.tap(find.byKey(const ValueKey("main-transaction")));
      await settle(tester);
      Transaction jacket = await itemNamed(tester, "Jacket");
      Transaction snack = await itemNamed(tester, "Snack");
      await chooseBoth(tester, jacket, snack);
      await tester.tap(find.byKey(const ValueKey("link-confirm")));
      await settle(tester);
      expect(find.byType(TransactionItemsBox), findsOneWidget);
      expect(find.byKey(const ValueKey("item-link-chip")), findsNWidgets(2));
      await tester.ensureVisible(find.byKey(const ValueKey("save-transaction")));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("save-transaction")));
      await settle(tester);
      String receiptPk = (await load(tester, "back"))!.compositeFk!;
      List<Transaction> items = (await tester.runAsync(() => itemsOf(db, receiptPk)))!;
      expect(items.map((t) => [t.transactionPk, t.amount, t.linkedTransactionFk]), [
        ["back", 80, jacket.transactionPk],
        [items[1].transactionPk, 5, snack.transactionPk],
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a new refund of several items takes its shared files along, and attaches them on save',
        (tester) async {
      await seed(tester);
      TestFiles files = (await tester.runAsync(() => connectTestFiles()))!;
      SharedFile file(String name) =>
          SharedFile(name: name, bytes: Uint8List.fromList("%PDF-1.4 $name".codeUnits));
      Transaction shoes = (await load(tester, "shoes"))!;
      await pumpAndOpen(
          tester,
          (context) => pushRoute(
              context,
              AddTransactionPage(
                selectedAmount: 85,
                selectedIncome: true,
                selectedTitle: "Mall return",
                linkTarget: shoes,
                startInitialAddTransactionSequence: false,
                sharedFiles: [file("return.pdf"), file("other.pdf")],
                routesToPopAfterDelete: RoutesToPopAfterDelete.None,
              )));
      await tester.ensureVisible(find.byKey(const ValueKey("main-transaction")));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("main-transaction")));
      await settle(tester);
      await chooseBoth(
          tester, await itemNamed(tester, "Jacket"), await itemNamed(tester, "Snack"));
      await tester.tap(find.byKey(const ValueKey("link-confirm")));
      await settleIo(tester, until: appears(find.byType(AddTransactionPage)));
      expect(find.text("Uploads on save"), findsNWidgets(2));
      Finder remove = find.byKey(const ValueKey("shared-file-remove-other.pdf"));
      await tester.ensureVisible(remove);
      await settle(tester);
      await tester.tap(remove);
      await settle(tester);
      expect(find.text("Uploads on save"), findsOneWidget);
      expect(files.local.waitingFiles, isEmpty);

      await tester.ensureVisible(find.byKey(const ValueKey("save-transaction")));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("save-transaction")));
      await settleIo(tester, until: disappears(find.byType(AddTransactionPage)));
      NamedFile attached = (await tester.runAsync(() => db.select(db.namedFiles).getSingle()))!;
      expect(pickedNameOf(attached.path), "return.pdf");
      List<CompositeTransaction> saved =
          (await tester.runAsync(() => db.select(db.compositeTransactions).get()))!;
      expect([for (CompositeTransaction c in saved) c.note],
          contains(fileLinkOf(attached.filePk)));
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });

    testWidgets('Refund Items on a receipt opens a new receipt for the chosen items',
        (tester) async {
      await seed(tester);
      await pumpAndOpen(tester, (context) => openCompositeEditor(context, mallPk));
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await settle(tester);
      await tester.tap(find.text("Refund Items"));
      await settle(tester);
      expect(find.text("Choose the items that came back. Each gets a refund of its own."),
          findsOneWidget);
      Transaction jacket = await itemNamed(tester, "Jacket");
      Transaction snack = await itemNamed(tester, "Snack");
      for (Transaction t in [jacket, snack]) {
        await tester.tap(find.byKey(ValueKey("link-candidate-${t.transactionPk}")));
        await settle(tester);
      }
      await tester.tap(find.byKey(const ValueKey("refund-items-confirm")));
      await settle(tester);
      await settle(tester);
      expect(find.byKey(const ValueKey("refund-items-confirm")), findsNothing);
      expect(find.byType(AddTransactionPage, skipOffstage: false), findsNWidgets(2));
      expect(find.byKey(const ValueKey("item-link-chip")), findsNWidgets(2));
      await tester.tap(find.descendant(
          of: find.byKey(const ValueKey("save-transaction")).last, matching: find.text("Done")));
      await settle(tester);
      expect(await tester.runAsync(() => linkedRowsOf(db, wholeCompositeKey(mallPk))), isEmpty,
          reason: "the refund waits for the receipt's save");
      expect(find.textContaining("Refund · Jacket, Snack · "), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("save-transaction")));
      await settle(tester);
      List<Transaction> refunds = (await tester.runAsync(() =>
          (db.select(db.transactions)..where((t) => t.linkedTransactionFk.isNotNull())).get()))!;
      expect(refunds.map((t) => [t.amount, t.linkedTransactionFk]).toSet(), {
        [80, jacket.transactionPk],
        [5, snack.transactionPk],
      });
      expect(refunds.first.compositeFk, isNotNull);
      expect(refunds.first.compositeFk, refunds.last.compositeFk);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });
  });

  group('changes to linked purchases', () {
    // Adds a refund of 15 to the shoes and returns the shoes.
    Future<Transaction> refunded(WidgetTester tester) async {
      await seed(tester);
      return (await tester.runAsync<Transaction?>(() async {
        await insert("back", "Return", 15, daysAgo(2),
            linkedTo: "shoes", type: TransactionLinkType.refund);
        return db.tryGetTransactionFromPk("shoes");
      }))!;
    }

    Future<Transaction?> load(WidgetTester tester, String pk) =>
        tester.runAsync<Transaction?>(() => db.tryGetTransactionFromPk(pk));

    testWidgets('deleting a purchase with Delete Only This keeps the refund as plain income',
        (tester) async {
      Transaction shoes = await refunded(tester);
      await pumpAndOpen(
          tester,
          (context) async => deleteTransactionPopup(context,
              transaction: shoes,
              category: null,
              routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      expect(find.text("1 fee or refund (+15 USD)"), findsOneWidget);
      // Both answers delete the purchase, so they have one colour, and Cancel has another.
      Color? colorOf(String label) =>
          tester.widget<Button>(find.widgetWithText(Button, label)).color;
      expect(colorOf("Delete Only This"), colorOf("Delete All"));
      expect(colorOf("Delete Only This"), isNot(colorOf("Cancel")));
      await tester.tap(find.text("Delete Only This"));
      await settle(tester);
      expect(await load(tester, "shoes"), isNull);
      Transaction back = (await load(tester, "back"))!;
      expect([back.linkedTransactionFk, back.linkType, back.amount], [null, null, 15]);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });

    testWidgets('deleting a purchase with Delete All deletes the refund too', (tester) async {
      Transaction shoes = await refunded(tester);
      await pumpAndOpen(
          tester,
          (context) async => deleteTransactionPopup(context,
              transaction: shoes,
              category: null,
              routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      await tester.tap(find.text("Delete All"));
      await settle(tester);
      expect(await load(tester, "shoes"), isNull);
      expect(await load(tester, "back"), isNull);
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });

    testWidgets('a selection asks only about refunds it leaves out', (tester) async {
      await refunded(tester);
      await pumpAndOpen(
          tester,
          (context) => deleteTransactionsPopup(context,
              transactionPks: ["shoes", "socks"],
              routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      expect(find.text("1 fee or refund (+15 USD)"),
          findsOneWidget);
      expect(find.text("Delete Only These"), findsOneWidget);
      await tester.tap(find.text("Delete All"));
      await settle(tester);
      for (String pk in ["shoes", "socks", "back"]) {
        expect(await load(tester, pk), isNull);
      }
      expect(tester.takeException(), isNull);
      await dismissSnackbars(tester);
    });

    testWidgets('a selection with the refund in it deletes without the question',
        (tester) async {
      await refunded(tester);
      await pumpAndOpen(
          tester,
          (context) => deleteTransactionsPopup(context,
              transactionPks: ["shoes", "back"],
              routesToPopAfterDelete: RoutesToPopAfterDelete.None));
      expect(find.textContaining("fee or refund ("), findsNothing);
      expect(find.text("Delete"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('after a category change, Yes moves the refund along', (tester) async {
      await refunded(tester);
      await tester.runAsync(() async {
        await (db.update(db.transactions)..where((t) => t.transactionPk.equals("shoes")))
            .write(const TransactionsCompanion(categoryFk: Value("food")));
      });
      TransactionCategory food =
          (await tester.runAsync(() => db.getCategoryInstance("food")))!;
      await pumpAndOpen(
          tester,
          (context) =>
              offerToMoveLinkedRows(context, targetPks: ["shoes"], category: food));
      expect(find.text("Also move 1 refund to Food?"), findsOneWidget);
      await tester.tap(find.text("Yes"));
      await settle(tester);
      expect((await load(tester, "back"))!.categoryFk, "food");
      expect(tester.takeException(), isNull);
    });

    for ((String, String, bool) c in [
      ("a purchase with refunds", "Income", false),
      ("a refund", "Expense", true),
    ]) {
      testWidgets('the add page keeps the sign of ${c.$1}', (tester) async {
        Transaction shoes = await refunded(tester);
        Transaction edited = c.$3 ? (await load(tester, "back"))! : shoes;
        await pumpAndOpen(
            tester,
            (context) => pushRoute(
                context,
                AddTransactionPage(
                  transaction: edited,
                  routesToPopAfterDelete: RoutesToPopAfterDelete.One,
                )));
        Finder tabs = find.byType(IncomeExpenseTabSelector);
        expect(tester.widget<IncomeExpenseTabSelector>(tabs).initialTabIsIncome, c.$3);
        await tester.tap(find.descendant(of: tabs, matching: find.text(c.$2)));
        await settle(tester);
        expect(tester.widget<IncomeExpenseTabSelector>(tabs).initialTabIsIncome, c.$3);
        expect(find.text(c.$3 ? "Choose Default first" : "Remove the refunds first"),
            findsOneWidget);
        expect(tester.takeException(), isNull);
        await dismissSnackbars(tester);
      });
    }
  });

  test('Cashcaval CSV rows bring their links back under the new keys', () async {
    db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await loadTestSettings({"selectedWalletPk": "card"});
    await db.into(db.wallets).insert(WalletsCompanion.insert(
        walletPk: Value("card"), name: "Card", order: 0, currency: Value("usd")));
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(categoryPk: Value("clothing"), name: "Clothing", order: 0));
    await insert("shoes", "Running shoes", -120, DateTime(2026, 3, 28));
    await insert("back", "Return", 40, DateTime(2026, 4, 3),
        linkedTo: "shoes", type: TransactionLinkType.reimbursement);
    await insert("lone", "Lone", 5, DateTime(2026, 4, 4),
        linkedTo: "shoes", type: TransactionLinkType.cashback);
    List<Transaction> all = await db.select(db.transactions).get();
    List<String> headers = ["date", "amount", ...linkCsvValues(all.first).keys];
    // The lone row names an id that is not in the file.
    List<List<String>> rows = [
      for (Transaction t in all)
        [
          "2026-04-03",
          t.amount.toString(),
          ...linkCsvValues(t)
              .map((k, v) => MapEntry(k, t.transactionPk == "lone" && k == csvLinkedToId ? "elsewhere" : v))
              .values,
        ],
    ];
    expect(headers.sublist(2), ["id", "linked to id", "link type"]);
    await db.delete(db.transactions).go();

    // Imports the rows with new keys, as the CSV import does.
    List<(String, LinkCsvCells)> cells = [];
    int n = 0;
    for ((Transaction, List<String>) r in [
      for (int i = 0; i < all.length; i++) (all[i], rows[i])
    ]) {
      String pk = "imported-${n++}";
      await db.into(db.transactions).insert(r.$1
          .copyWith(
            transactionPk: pk,
            linkedTransactionFk: const Value(null),
            linkType: const Value(null),
          )
          .toCompanion(true));
      cells.add((pk, linkFromCsv(headers, r.$2)!));
    }
    await restoreLinksFromCsv(db, cells);
    Map<String, Transaction> byName = {
      for (Transaction t in await db.select(db.transactions).get()) t.name: t
    };
    expect(byName["Return"]!.linkedTransactionFk, byName["Running shoes"]!.transactionPk);
    expect(byName["Return"]!.linkType, TransactionLinkType.reimbursement);
    expect(byName["Lone"]!.linkedTransactionFk, isNull);
    expect(byName["Lone"]!.linkType, isNull);
    expect(linkFromCsv(["date", "amount", "title"], ["2026-04-03", "40", "Return"]), isNull);
    await db.close();
  });
}
