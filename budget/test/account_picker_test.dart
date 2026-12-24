import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addBudgetPage.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/addWalletPage.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/accountFilterChips.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/compositeItemSheet.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/radioItems.dart' show RadioMark;
import 'package:budget/widgets/selectAmount.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart' show TextFont;
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The account picker and the account chips that open it: every place lists accounts in their colours and with
// their balances, and keeps its own rules about which accounts it offers. Data is invented.

TransactionWallet _account(
  String pk,
  String name,
  int order, {
  String currency = "ron",
  String colour = "#1e88e5",
  bool archived = false,
}) =>
    TransactionWallet(
      walletPk: pk,
      name: name,
      colour: colour,
      dateCreated: DateTime(2026),
      order: order,
      currency: currency,
      decimals: 2,
      archived: archived,
    );

final List<TransactionWallet> _accounts = [
  _account("card", "Card", 0),
  _account("cash", "Cash", 1),
  _account("bank-a", "Bank A", 2),
  _account("bank-b", "Bank B", 3, currency: "eur", colour: "#e53935"),
  _account("bank-c", "Bank C", 4),
  _account("old", "Old card", 5, archived: true),
];

AllWallets _all(List<TransactionWallet> accounts) => AllWallets(
      list: accounts,
      indexedByPk: {for (TransactionWallet w in accounts) w.walletPk: w},
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  Finder box = find.byKey(const ValueKey("browse-box"));
  Finder row(String label) => find.byKey(ValueKey("picker-row-" + label));
  Finder inRow(String label, Finder what) =>
      find.descendant(of: row(label), matching: what);
  bool ticked(WidgetTester tester, String label) =>
      tester.any(inRow(label, find.byIcon(Icons.check_box_rounded)));
  RadioMark radio(WidgetTester tester, String label) =>
      tester.widget(inRow(label, find.byType(RadioMark)));
  // The checkbox is the first icon of a multi-select row.
  Icon checkbox(WidgetTester tester, String label) =>
      tester.widget(inRow(label, find.byType(Icon)).first);

  // Opens the database with `accounts`, and one transaction of 1,250.50 on "Bank B".
  Future<FinanceDatabase> seed(
    WidgetTester tester, [
    List<TransactionWallet>? accounts,
  ]) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (TransactionWallet w in accounts ?? _accounts) {
        await db.into(db.wallets).insertOnConflictUpdate(w);
      }
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            name: "Salary",
            amount: 1250.5,
            note: "",
            categoryFk: "food",
            walletFk: const Value("bank-b"),
            paid: const Value(true),
          ));
    });
    return db;
  }

  // Checks that the open sheet is the account picker: its title, and on each row a radio button or a
  // checkbox in the account's colour, and a balance.
  void expectPicker(WidgetTester tester, {bool multi = false}) {
    expect(find.text(multi ? "Select Accounts" : "Select Account"), findsOneWidget);
    for (String name in ["Card", "Bank B"]) {
      TransactionWallet account = _accounts.firstWhere((w) => w.name == name);
      Color color = accountMarkColor(tester.element(row(name)), account);
      expect(multi ? checkbox(tester, name).color : radio(tester, name).color, color, reason: name);
      expect(inRow(name, find.byType(RadioMark)), multi ? findsNothing : findsOneWidget);
      // The radio button is the only mark of the selection.
      expect(inRow(name, find.byIcon(Icons.check_rounded)), findsNothing);
    }
    expect(accountMarkColor(tester.element(row("Card")), _accounts[0]),
        isNot(accountMarkColor(tester.element(row("Card")), _accounts[3])));
    expect(inRow("Bank B", find.textContaining("1,250.50")), findsOneWidget);
    expect(inRow("Bank B", find.textContaining("EUR")), findsOneWidget);
    expect(inRow("Card", find.textContaining("RON")), findsOneWidget);
    // The balances are readable: 70 % of the text color.
    expect(tester.widget<TextFont>(inRow("Bank B", find.byType(TextFont)).last).textColor,
        getColor(tester.element(row("Bank B")), "black").withValues(alpha: 0.7));
    expect(find.byKey(const ValueKey("picker-done")), multi ? findsOneWidget : findsNothing);
  }

  group('the amount sheet', () {
    late String walletPk;
    late String typed;

    Future<void> openAmount(WidgetTester tester, {double textScale = 1}) async {
      phoneScreen(tester, width: 360, height: 800);
      walletPk = "card";
      typed = "";
      await pumpAndOpen(
        tester,
        (context) => openBottomSheet(
          context,
          fullSnap: true,
          PopupFramework(
            title: "Enter Amount",
            hasPadding: false,
            underTitleSpace: false,
            child: SelectAmount(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              enableWalletPicker: true,
              selectedWalletPk: walletPk,
              walletPkForCurrency: walletPk,
              setSelectedWalletPk: (pk) => walletPk = pk,
              setSelectedAmount: (_, text) => typed = text,
              nextLabel: "Set",
            ),
          ),
        ),
        textScale: textScale,
        allWallets: _all(_accounts),
      );
    }

    // Taps a key of the number pad.
    Future<void> press(WidgetTester tester, String key) async {
      await tester.tap(find.widgetWithText(CalculatorButton, key));
      await tester.pump();
    }

    testWidgets('its chevron opens the account picker over it, and the pick changes the account',
        (tester) async {
      await seed(tester);
      await openAmount(tester);
      await press(tester, "1");
      await press(tester, "2");
      expect(typed, "12");
      Object sheet = bottomSheetControllerGlobal;

      await tester.tap(box);
      await settle(tester);
      expectPicker(tester);
      expect([radio(tester, "Card").selected, radio(tester, "Bank B").selected], [true, false]);
      // The selected row is filled with a tint of the account's colour.
      expect(tester.widget<Tappable>(row("Card")).color,
          radio(tester, "Card").color!.withValues(alpha: 0.25));
      expect(tester.widget<Tappable>(row("Bank B")).color, Colors.transparent);
      // The row leaves out archived accounts, and so does its picker.
      expect(row("Old card"), findsNothing);
      expect(find.byKey(const ValueKey("picker-archived")), findsNothing);

      await tester.tap(row("Bank B"));
      await settle(tester);
      expect(find.text("Select Account"), findsNothing);
      expect(find.text("Enter Amount"), findsOneWidget);
      expect(walletPk, "bank-b");
      expect(typed, "12");
      // The amount now shows in the picked account's currency.
      expect(find.text("12 EUR"), findsOneWidget);

      // The amount sheet is the current sheet again, so typing goes on as before.
      expect(identical(bottomSheetControllerGlobal, sheet), isTrue);
      await press(tester, "7");
      await settle(tester);
      expect(typed, "127");
      expect(tester.takeException(), isNull);
    });

    testWidgets('a physical keyboard goes on typing after the picker closes', (tester) async {
      await seed(tester);
      await openAmount(tester);
      for (bool pick in [true, false]) {
        await tester.tap(box);
        await settle(tester);
        if (pick) {
          await tester.tap(row("Cash"));
        } else {
          await tester.tapAt(const Offset(180, 20));
        }
        await settle(tester);
        expect(find.text("Select Account"), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
        await tester.pump();
        expect(typed, pick ? "5" : "55");
      }
    });

    testWidgets('the picker fits the sheet with the keyboard up, and the amount sheet returns to its place',
        (tester) async {
      List<TransactionWallet> many = [
        ..._accounts,
        for (int i = 0; i < 8; i++) _account("more-$i", "Savings $i", 10 + i),
      ];
      await seed(tester, many);
      phoneScreen(tester, width: 360, height: 800);
      await pumpAndOpen(
        tester,
        (context) => openBottomSheet(
          context,
          fullSnap: true,
          PopupFramework(
            title: "Enter Amount",
            hasPadding: false,
            child: SelectAmount(
              enableWalletPicker: true,
              selectedWalletPk: "card",
              walletPkForCurrency: "card",
              setSelectedAmount: (_, __) {},
              nextLabel: "Set",
            ),
          ),
        ),
        allWallets: _all(many),
      );
      Finder button = find.text("Set");
      double before = tester.getRect(button).top;

      await tester.tap(box);
      await settle(tester);
      Finder search = find.byKey(const ValueKey("picker-search"));
      expect(search, findsOneWidget);
      await tester.tap(search);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await settle(tester);
      await tester.enterText(search, "eur");
      await settle(tester);
      // A currency finds its accounts. Their row stays above the keyboard.
      expect(row("Card"), findsNothing);
      expect(tester.getRect(search).top, greaterThanOrEqualTo(0));
      expect(tester.getRect(row("Bank B")).bottom, lessThanOrEqualTo(500));

      await tester.tap(row("Bank B"));
      tester.view.resetViewInsets();
      await settle(tester);
      await settle(tester);
      expect(search, findsNothing);
      expect(tester.getRect(button).top, closeTo(before, 1));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('the sheet grows with its content, so the last account stays on the screen',
      (tester) async {
    await seed(tester);
    phoneScreen(tester, width: 360, height: 800);
    Set<String?> selected = {};
    await pumpAndOpen(
      tester,
      (context) => openAccountPicker(
        context,
        () => AccountPicker(
          multiSelect: true,
          getSelected: (w) => selected.contains(w?.walletPk),
          onSelect: (w) => selected.contains(w?.walletPk)
              ? selected.remove(w?.walletPk)
              : selected.add(w?.walletPk),
        ),
      ),
      allWallets: _all(_accounts),
    );
    Finder list = find.byKey(const ValueKey("picker-list"));
    double height = tester.getRect(list).height;
    for (String name in ["Card", "Cash", "Bank A"]) {
      await tester.tap(row(name));
      await settle(tester);
      await settle(tester);
      expect(tester.getRect(list).height, closeTo(height, 0.01));
      expect(tester.getRect(list).bottom, lessThanOrEqualTo(800), reason: name);
    }
    await tester.tap(find.byKey(const ValueKey("picker-archived")));
    await settle(tester);
    await settle(tester);
    expect(tester.getRect(list).bottom, lessThanOrEqualTo(800));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a search that shortens the list keeps the title below the status bar', (tester) async {
    List<TransactionWallet> many = [
      ..._accounts,
      for (int i = 0; i < 12; i++) _account("more-$i", "Savings $i", 10 + i),
    ];
    await seed(tester, many);
    phoneScreen(tester, width: 411, height: 923);
    tester.view.viewPadding = const FakeViewPadding(top: 50, bottom: 48);
    tester.view.padding = const FakeViewPadding(top: 50, bottom: 48);
    Set<String?> selected = {"card", "cash"};
    await pumpAndOpen(
      tester,
      (context) => openAccountPicker(
        context,
        () => AccountPicker(
          multiSelect: true,
          noAccountLabel: "All",
          getSelected: (w) => selected.contains(w?.walletPk),
          onSelect: (w) => selected.contains(w?.walletPk)
              ? selected.remove(w?.walletPk)
              : selected.add(w?.walletPk),
        ),
      ),
      allWallets: _all(many),
    );
    Finder search = find.byKey(const ValueKey("picker-search"));
    double top(Finder finder) => tester.getRect(finder).top;
    Future<void> settleSheet() async {
      await settle(tester);
      await settle(tester);
    }

    await tester.tap(search);
    tester.view.viewInsets = const FakeViewPadding(bottom: 335);
    tester.view.padding = const FakeViewPadding(top: 50);
    await settleSheet();
    // A tick makes the sheet take up its full height.
    await tester.tap(row("Bank A"));
    await settleSheet();
    double before = top(search);
    expect(top(find.text("Select Accounts")), greaterThanOrEqualTo(50));

    for (String query in ["bank", "bank b", "nothing like it"]) {
      await tester.enterText(search, query);
      await settleSheet();
      expect(top(find.text("Select Accounts")), greaterThanOrEqualTo(50), reason: query);
      expect(top(search), closeTo(before, 1), reason: query);
    }

    // Without the keyboard, the sheet fits the results.
    await tester.enterText(search, "bank b");
    tester.view.resetViewInsets();
    tester.view.padding = const FakeViewPadding(top: 50, bottom: 48);
    await settleSheet();
    expect(tester.getRect(row("Bank B")).bottom, inInclusiveRange(923 - 48 - 60, 923 - 48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the transaction page picks from the same list, with its archived accounts in a section',
      (tester) async {
    await seed(tester);
    phoneScreen(tester, height: 2600);
    await pumpExternalApp(
      tester,
      AddTransactionPage(
        startInitialAddTransactionSequence: false,
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
      ),
      allWallets: _all(_accounts),
    );
    Finder chips = find.byType(AccountChips);
    expect(find.descendant(of: chips, matching: find.text("Old card")), findsNothing);
    await tester.tap(find.descendant(of: chips, matching: box));
    await settle(tester);
    expectPicker(tester);
    expect(row("Old card"), findsNothing);
    await tester.tap(find.byKey(const ValueKey("picker-archived")));
    await settle(tester);
    await tester.tap(row("Old card"));
    await settle(tester);
    // The row now offers the archived account, because the transaction is on it.
    AccountChips updated = tester.widget(chips);
    expect(updated.accounts.map((w) => w.name), contains("Old card"));
    expect(updated.getSelected(_accounts.last), isTrue);

    // The picker lists the selected account among the others, with its mark.
    await tester.tap(find.descendant(of: chips, matching: box));
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-archived")), findsNothing);
    expect(radio(tester, "Old card").selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the account row of the transaction page shows the picked account, text scale $scale',
        (tester) async {
      List<TransactionWallet> many = [
        ..._accounts,
        for (int i = 0; i < 10; i++) _account("more-$i", "Savings $i", 10 + i),
      ];
      await seed(tester, many);
      phoneScreen(tester, width: 360, height: 2600);
      await pumpExternalApp(
        tester,
        AddTransactionPage(
          startInitialAddTransactionSequence: false,
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        ),
        allWallets: _all(many),
        textScale: scale,
      );
      Finder chips = find.byType(AccountChips);
      Finder boxOfRow = find.descendant(of: chips, matching: box);
      Finder chip(String name) => find
          .descendant(of: chips, matching: find.widgetWithText(ChoiceChip, name))
          .hitTestable();
      // "Old card" gets its chip with the pick, so the chips after it move.
      for (String name in ["Savings 4", "Cash", "Old card", "Savings 7"]) {
        await tester.tap(boxOfRow);
        await settle(tester);
        if (name == "Old card") {
          await tester.tap(find.byKey(const ValueKey("picker-archived")));
          await settle(tester);
        }
        await tester.ensureVisible(row(name));
        await settle(tester);
        await tester.tap(row(name));
        await settle(tester);
        Rect picked = tester.getRect(chip(name));
        expect(tester.widget<ChoiceChip>(chip(name)).selected, isTrue, reason: name);
        expect(picked.left - tester.getRect(boxOfRow).right, closeTo(10, 0.5), reason: name);
        expect(picked.right, lessThan(360), reason: name);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the filter sheet ticks several accounts, archived ones too', (tester) async {
    await seed(tester);
    phoneScreen(tester, width: 360, height: 2600);
    SearchFilters filters = SearchFilters();
    await pumpExternalApp(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          child: TransactionFiltersSelection(
            searchFilters: filters,
            setSearchFilters: (f) => filters = f,
            clearSearchFilters: () {},
          ),
        ),
      ),
      allWallets: _all(_accounts),
    );
    await tester.tap(find.descendant(of: find.byType(AccountChips), matching: box));
    await settle(tester);
    expectPicker(tester, multi: true);
    expect(row("All"), findsNothing);
    await tester.tap(row("Bank B"));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("picker-archived")));
    await settle(tester);
    await tester.tap(row("Old card"));
    await settle(tester);
    expect(find.text("Selected (2)"), findsOneWidget);
    expect(filters.walletPks, ["bank-b", "old"]);
    await tester.tap(row("Bank B"));
    await settle(tester);
    expect([ticked(tester, "Bank B"), ticked(tester, "Old card")], [false, true]);
    await tester.tap(find.byKey(const ValueKey("picker-done")));
    await settle(tester);
    expect(filters.walletPks, ["old"]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a budget counts all accounts or the ticked ones', (tester) async {
    await seed(tester);
    phoneScreen(tester, width: 360, height: 900);
    List<String>? chosen = ["unset"];
    await pumpExternalApp(
      tester,
      Scaffold(
        body: WalletChipSelector(
          expand: true,
          initiallySelectedWalletFks: null,
          onSelected: (pks) => chosen = pks,
        ),
      ),
      allWallets: _all(_accounts),
    );
    await tester.tap(box);
    await settle(tester);
    expectPicker(tester, multi: true);
    expect(ticked(tester, "All Accounts"), isTrue);
    // "All Accounts" is an empty selection, so nothing is listed as selected.
    expect(find.byKey(const ValueKey("picker-selected")), findsNothing);
    await tester.tap(row("Cash"));
    await tester.pump();
    await tester.tap(row("Bank A"));
    await settle(tester);
    expect(chosen, ["cash", "bank-a"]);
    expect(ticked(tester, "All Accounts"), isFalse);
    expect(find.text("Selected (2)"), findsOneWidget);
    await tester.tap(row("All Accounts"));
    await settle(tester);
    expect(chosen, isNull);
    expect(ticked(tester, "All Accounts"), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Transactions list ticks accounts, and Select all shown takes every match',
      (tester) async {
    List<TransactionWallet> accounts = [..._accounts, _account("trip", "Trip", 6)];
    await seed(tester, accounts);
    phoneScreen(tester, width: 360, height: 900);
    List<String> selected = ["cash"];
    await pumpExternalApp(
      tester,
      Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => AccountFilterChips(
            selectedWalletPks: selected,
            onChanged: (pks) => setState(() => selected = pks),
          ),
        ),
      ),
      allWallets: _all(accounts),
    );
    await tester.tap(box);
    await settle(tester);
    expectPicker(tester, multi: true);
    // "All" has no account's colour.
    expect(checkbox(tester, "All").color, isNot(checkbox(tester, "Card").color));
    expect(row("Old card"), findsNothing);
    // "a" also matches "All", which would clear the selection.
    Finder search = find.byKey(const ValueKey("picker-search"));
    await tester.enterText(search, "a");
    await settle(tester);
    expect(row("All"), findsOneWidget);
    expect(row("Trip"), findsNothing);
    // The match in a name is bold.
    InlineSpan name = tester
        .widgetList<RichText>(inRow("Bank A", find.byType(RichText)))
        .firstWhere((t) => t.text.toPlainText() == "Bank A")
        .text;
    List<String> bold = [];
    name.visitChildren((span) {
      if (span is TextSpan && span.style?.fontWeight == FontWeight.bold) bold.add(span.text ?? "");
      return true;
    });
    expect(bold, ["A"]);
    await tester.tap(find.byKey(const ValueKey("picker-select-shown")));
    await settle(tester);
    expect(selected, unorderedEquals(["cash", "card", "bank-a", "bank-b", "bank-c"]));
    await tester.tap(row("All"));
    await settle(tester);
    expect(selected, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the search field stays when a tap takes the list below its limit', (tester) async {
    // Five active accounts, and an archived one that is listed only while it is selected.
    await seed(tester);
    phoneScreen(tester, width: 360, height: 900);
    List<String> selected = ["old"];
    await pumpExternalApp(
      tester,
      Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => AccountFilterChips(
            selectedWalletPks: selected,
            onChanged: (pks) => setState(() => selected = pks),
          ),
        ),
      ),
      allWallets: _all(_accounts),
    );
    await tester.tap(box);
    await settle(tester);
    Finder search = find.byKey(const ValueKey("picker-search"));
    await tester.enterText(search, "old");
    await settle(tester);
    await tester.tap(row("Old card"));
    await settle(tester);
    expect(selected, isEmpty);
    expect(row("Old card"), findsNothing);
    // The text that filters the list can still be read and changed.
    expect(find.descendant(of: search, matching: find.text("old")), findsOneWidget);
    await tester.enterText(search, "");
    await settle(tester);
    expect(row("Card"), findsOneWidget);
    expect(search, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a transfer item offers the accounts other than the composite\'s own', (tester) async {
    await seed(tester);
    phoneScreen(tester, width: 400, height: 1800);
    CompositeItemDraft item = CompositeItemDraft(
        name: "Savings", amount: -5, kind: CompositeItemKind.transfer);
    await pumpAndOpen(
      tester,
      (context) => openCompositeItemSheet(
        context,
        item: item,
        draft: CompositeDraft(
            name: "Shop", walletPk: "cash", date: DateTime(2026, 12), items: []),
        isNew: false,
      ),
      allWallets: _all(_accounts),
    );
    await tester.tap(find.descendant(of: find.byType(AccountChips), matching: box));
    await settle(tester);
    expectPicker(tester);
    expect(row("Cash"), findsNothing);
    expect(row("Old card"), findsNothing);
    await tester.tap(row("Bank B"));
    await settle(tester);
    expect(find.textContaining("Bank B receives", findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Select Account returns the pick, and null when the user closes it', (tester) async {
    await seed(tester);
    phoneScreen(tester, width: 360, height: 900);
    List<TransactionWallet?> results = [];
    await pumpAndOpen(
      tester,
      (context) async => results.add(await selectWalletPopup(
        context,
        removeWalletPks: ["cash"],
        selectedWallet: _accounts.first,
        allowEditWallet: false,
      )),
      allWallets: _all(_accounts),
    );
    expectPicker(tester);
    expect(row("Cash"), findsNothing);
    await tester.tap(row("Bank A"));
    await settle(tester);
    await tester.tap(find.text("open"));
    await settle(tester);
    await tester.tapAt(const Offset(180, 20));
    await settle(tester);
    expect(find.text("Select Account"), findsNothing);
    expect(results.map((w) => w?.name), ["Bank A", null]);
  });

  for (bool canEdit in [true, false]) {
    testWidgets('a long press in the picker ${canEdit ? "edits the account" : "picks it like a tap where accounts can't be edited"}',
        (tester) async {
      await seed(tester);
      phoneScreen(tester, width: 400, height: 1800);
      String? selected = "card";
      await pumpExternalApp(
        tester,
        Scaffold(
          body: AccountChips(
            accounts: _accounts.sublist(0, 5),
            canEdit: canEdit,
            getSelected: (w) => w?.walletPk == selected,
            onSelected: (w) => selected = w?.walletPk,
          ),
        ),
        allWallets: _all(_accounts),
      );
      await tester.tap(box);
      await settle(tester);
      await tester.longPress(row("Bank A"));
      await settle(tester);
      Finder page = find.byType(AddWalletPage);
      expect(page, canEdit ? findsOneWidget : findsNothing);
      if (canEdit) {
        expect(tester.widget<AddWalletPage>(page).wallet?.walletPk, "bank-a");
        expect(tester.widget<AddWalletPage>(page).routesToPopAfterDelete,
            RoutesToPopAfterDelete.PreventDelete);
      }
      expect(selected, canEdit ? "card" : "bank-a");
    });
  }

  for (double scale in [1.0, 1.3]) {
    testWidgets('long names keep the mark and the balance in view at 360 dp, text scale $scale',
        (tester) async {
      const String long = "Joint household savings account for the summer holidays";
      List<TransactionWallet> accounts = [
        ..._accounts.where((w) => w.walletPk != "bank-b"),
        _account("bank-b", long, 3, currency: "eur"),
      ];
      await seed(tester, accounts);
      phoneScreen(tester, width: 360, height: 800);
      for (bool multi in [false, true]) {
        await pumpAndOpen(
          tester,
          (context) => openAccountPicker(
            context,
            () => AccountPicker(
              multiSelect: multi,
              noAccountLabel: multi ? "All Accounts" : null,
              getSelected: (w) => w?.walletPk == "bank-b",
              onSelect: (_) {},
              getDescription: (w) => w.walletPk == "bank-b" ? "In EUR" : null,
            ),
          ),
          textScale: scale,
          allWallets: _all(accounts),
        );
        expect(tester.takeException(), isNull);
        Rect name = tester.getRect(inRow(long, find.text(long, findRichText: true)).first);
        Rect balance = tester.getRect(inRow(long, find.textContaining("1,250.50")));
        Rect mark = tester.getRect(multi
            ? inRow(long, find.byIcon(Icons.check_box_rounded))
            : inRow(long, find.byType(RadioMark)));
        expect(mark.left, greaterThanOrEqualTo(0));
        expect(name.left, greaterThan(mark.right));
        expect(balance.left, greaterThanOrEqualTo(name.right));
        expect(balance.right, lessThanOrEqualTo(360));
        // The names of all rows start on one line.
        expect(tester.getRect(inRow("Card", find.text("Card", findRichText: true)).first).left,
            closeTo(name.left, 0.5));
        await tester.pumpWidget(Container());
        await settle(tester);
      }
    });
  }
}
