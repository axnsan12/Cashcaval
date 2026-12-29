import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/pages/subscriptionsPage.dart';
import 'package:budget/pages/transactionsListPage.dart' show AddingTransactionsSettings;
import 'package:budget/pages/transactionsSearchPage.dart';
import 'package:budget/pages/transferBalancePage.dart';
import 'package:budget/pages/upcomingOverdueTransactionsPage.dart';
import 'package:budget/pages/walletDetailsPage.dart';
import 'package:budget/struct/currencyFunctions.dart' show loadCurrencyJSON;
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/bottomNavBar.dart';
import 'package:budget/widgets/budgetContainer.dart' show BudgetLinkedBackLine;
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/homeScreenWidgetSettings.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionsAmountBox.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// Rows and sheets whose parts have to line up, fit or be readable, one group for each. Data is invented.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
    await loadCurrencyJSON();
    await loadAppFonts();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  double left(WidgetTester tester, Finder finder) =>
      tester.getTopLeft(finder).dx;

  group("the rows of a settings sheet start at its margin", () {
    Map<String, (Future<void> Function(BuildContext), IconData)> sheets = {
      "Navigation Bar": (
        openNavigationBarSettings,
        Icons.call_to_action_rounded,
      ),
      "Widget Theme": (openWidgetThemeSettings, Icons.contrast_rounded),
    };
    for (MapEntry<String, (Future<void> Function(BuildContext), IconData)> sheet
        in sheets.entries) {
      testWidgets(sheet.key, (tester) async {
        phoneScreen(tester, width: 360, height: 800);
        await openTestDatabase(tester);
        await pumpAndOpen(tester, sheet.value.$1);
        double title = left(tester, find.text(sheet.key));
        expect(left(tester, find.byIcon(sheet.value.$2)), title);
        Finder preview = find.byKey(const ValueKey("navigation-bar-preview"));
        if (preview.evaluate().isNotEmpty) {
          expect(left(tester, find.descendant(of: preview, matching: find.byType(Row)).first), title);
        }
      });
    }
  });

  testWidgets("a row that opens a page has the colour of the sheet it is on",
      (tester) async {
    phoneScreen(tester, width: 360, height: 1200);
    await openTestDatabase(tester);
    await pumpAndOpen(
      tester,
      (context) => openBottomSheet(
        context,
        PopupFramework(
          title: "Adding Transactions",
          hasPadding: false,
          child: AddingTransactionsSettings(),
        ),
      ),
    );
    BuildContext row =
        tester.element(find.byType(SettingsContainerOpenPage).first);
    List<Material> materials = tester
        .widgetList<Material>(find.descendant(
            of: find.byType(SettingsContainerOpenPage).first,
            matching: find.byType(Material)))
        .toList();
    expect(materials.first.color, getPopupBackgroundColor(row));
    expect(materials.first.color,
        isNot(Theme.of(row).colorScheme.background));
  });

  group("the days of a scheduled entry", () {
    Transaction due(int daysAgo) => Transaction(
          transactionPk: "due",
          name: "Kestrel Cable",
          amount: -12345.67,
          note: "",
          categoryFk: "food",
          walletFk: "card",
          dateCreated: DateTime.now().subtract(Duration(days: daysAgo)),
          income: false,
          paid: false,
          skipPaid: false,
          type: TransactionSpecialType.subscription,
          periodLength: 1,
          reoccurrence: BudgetReoccurence.monthly,
        );

    Future<void> pump(WidgetTester tester, {required double width}) async {
      phoneScreen(tester, width: width, height: 800);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: UpcomingTransactionDateHeader(
            transaction: due(11),
            selectedType: SelectedSubscriptionsType.monthly,
          ),
        ),
      );
    }

    testWidgets("stand beside the date, behind a dot", (tester) async {
      await pump(tester, width: 600);
      expect(find.text(" • 11 days overdue"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets("have no dot on a line of their own", (tester) async {
      await pump(tester, width: 330);
      expect(find.text("11 days overdue"), findsOneWidget);
      expect(find.textContaining("•"), findsNothing);
      String date = getWordedDateShortMore(due(11).dateCreated);
      expect(left(tester, find.text("11 days overdue")),
          left(tester, find.text(date)));
      expect(tester.takeException(), isNull);
    });
  });

  for (double textScale in [1, 1.3]) {
    testWidgets(
        "the menu of Check Amount When Paying leaves its title a line at text size $textScale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      await pumpExternalApp(
        tester,
        const Scaffold(body: ConfirmPaidAmountSetting()),
        textScale: textScale,
      );
      Rect title = tester.getRect(find.text("Check Amount When Paying"));
      Rect description =
          tester.getRect(find.text("When you pay a scheduled transaction"));
      Rect menu = tester.getRect(find.byType(DropdownSelect));
      // One line, or two with large text. Beside the menu it takes three.
      expect(title.height, lessThan(16 * textScale * (textScale == 1 ? 2 : 3)));
      expect(description.top, greaterThan(title.top));
      expect(menu.top, greaterThanOrEqualTo(description.bottom));
      expect(menu.left, closeTo(title.left, 0.5));
      expect(menu.right, lessThanOrEqualTo(360));
    });

    testWidgets("Edit Accounts shows a long name whole at text size $textScale",
        (tester) async {
      phoneScreen(tester, width: 360, height: 800);
      FinanceDatabase db = await openTestDatabase(tester);
      const String name = "Bank E Multi-Currency RON";
      await dbRun(
          tester,
          () => (db.update(db.wallets)..where((w) => w.walletPk.equals("cash")))
              .write(const WalletsCompanion(name: Value(name))));
      await pumpAndOpen(
        tester,
        (context) async => pushRoute(
          context,
          ChangeNotifierProvider<SelectedWalletPk>.value(
            value: SelectedWalletPk(selectedWalletPk: "card"),
            child: EditWalletsPage(),
          ),
        ),
        textScale: textScale,
      );
      Finder text = find.descendant(
          of: find.text(name), matching: find.byType(RichText));
      expect(tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
          isFalse);
      // The four actions are still there, below the name and with room to tap.
      for (IconData icon in [
        Icons.star_outline,
        Icons.archive_rounded,
        Icons.delete_rounded,
        Icons.drag_handle_rounded,
      ]) {
        Rect action = tester.getRect(find.byIcon(icon).last);
        expect(action.top, greaterThan(tester.getRect(text).bottom - 1),
            reason: "$icon");
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets("only an account's page shows the symbol and the code of its total",
      (tester) async {
    phoneScreen(tester, width: 360, height: 1200);
    await openTestDatabase(tester);
    Future<void> open(TransactionWallet? wallet) async {
      await pumpAndOpen(
          tester,
          (context) async =>
              pushRoute(context, WalletDetailsPage(wallet: wallet)));
      await settle(tester);
    }

    Finder total(String text) => find.descendant(
        of: find.byType(TransactionsAmountBox), matching: find.text(text));
    await open(null);
    expect(total("lei0"), findsOneWidget);
    expect(total("lei0 RON"), findsNothing);
    await tester.pumpWidget(Container());
    await open(testWallets.first);
    expect(total("lei0 RON"), findsOneWidget);
  });

  for (double textScale in [1, 1.5]) {
    testWidgets(
        "the info button of Summary's total is in the corner of its box at text size $textScale",
        (tester) async {
      await loadTestSettings({
        "selectedWalletPk": "card",
        "cachedCurrencyExchange": {"eur": 0.9, "ron": 4.5},
      });
      phoneScreen(tester, width: 360, height: 1200);
      FinanceDatabase db = await openTestDatabase(tester);
      TransactionWallet euros = testWallet("cash", "Cash", 1).copyWith(currency: const Value("eur"));
      AllWallets wallets = AllWallets(
        list: [testWallets.first, euros],
        indexedByPk: {"card": testWallets.first, "cash": euros},
      );
      Future<void> addPayment(String wallet, double amount) => db.into(db.transactions).insert(
            TransactionsCompanion.insert(
              name: "Dinner",
              amount: amount,
              note: "",
              categoryFk: "food",
              walletFk: Value(wallet),
              dateCreated: Value(DateTime.now()),
              paid: const Value(true),
            ),
          );
      await dbRun(tester, () async {
        await db.update(db.wallets).replace(euros);
        await db.update(db.categories).write(const CategoriesCompanion(iconName: Value("cutlery.png")));
        await addPayment("card", -1234567.89);
      });
      Future<void> open() async {
        await pumpAndOpen(
          tester,
          (context) async => pushRoute(context, WalletDetailsPage(wallet: null)),
          textScale: textScale,
          allWallets: wallets,
        );
        await settle(tester);
      }

      Finder box = find.byType(TransactionsAmountBox);
      Finder button = find.descendant(of: box, matching: find.byIcon(Icons.info_outline_rounded));
      // Every amount is in the currency of the total.
      await open();
      expect(button, findsNothing);
      Rect alone = tester.getRect(box);
      await tester.pumpWidget(Container());

      await dbRun(tester, () => addPayment("cash", -20));
      await open();
      expect(tester.takeException(), isNull);
      Rect icon = tester.getRect(button);
      // The box keeps its place in the middle of the screen, and its size.
      expect(tester.getRect(box), alone);
      expect(alone.left, closeTo(360 - alone.right, 0.01));
      expect(alone.right - icon.right, inInclusiveRange(8, 24));
      expect(icon.top - alone.top, inInclusiveRange(8, 24));
      // Neither text of the box touches it.
      for (Element element in find.descendant(of: box, matching: find.byType(RichText)).evaluate()) {
        RenderParagraph text = element.renderObject! as RenderParagraph;
        if (text.text.toPlainText() == String.fromCharCode(Icons.info_outline_rounded.codePoint)) continue;
        for (TextBox line in text.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: text.text.toPlainText().length))) {
          Rect painted = MatrixUtils.transformRect(text.getTransformTo(null), line.toRect());
          expect(painted.overlaps(icon), isFalse, reason: text.text.toPlainText());
        }
      }
      // A tap on it opens its sheet, not the list of the box.
      await tester.tap(button);
      await settle(tester);
      expect(find.text("How This Total Is Converted"), findsOneWidget);
      expect(find.byType(TransactionsSearchPage), findsNothing);
    });
  }

  testWidgets("what came back in a budget stands in the middle of its page",
      (tester) async {
    phoneScreen(tester, width: 360, height: 800);
    FinanceDatabase db = await openTestDatabase(tester);
    DateTime day = DateTime(2026, 3, 5, 12);
    await dbRun(tester, () async {
      for ((String, double, String?) row in [
        ("shoes", -100, null),
        ("refund", 40, "shoes"),
      ]) {
        await db.into(db.transactions).insert(TransactionsCompanion.insert(
              transactionPk: Value(row.$1),
              name: row.$1,
              amount: row.$2,
              note: "",
              categoryFk: "food",
              walletFk: const Value("card"),
              dateCreated: Value(day),
              income: Value(row.$2 > 0),
              paid: const Value(true),
              linkedTransactionFk: Value(row.$3),
              linkType:
                  Value(row.$3 == null ? null : TransactionLinkType.refund),
            ));
      }
    });
    Budget budget = Budget(
      budgetPk: "monthly",
      name: "Monthly",
      amount: 500,
      startDate: DateTime(2026, 3),
      endDate: DateTime(2026, 3, 31),
      income: false,
      archived: false,
      addedTransactionsOnly: false,
      periodLength: 1,
      reoccurrence: BudgetReoccurence.monthly,
      dateCreated: DateTime(2026, 3),
      pinned: true,
      order: 0,
      walletFk: "card",
      budgetTransactionFilters: const [
        BudgetTransactionFilters.defaultBudgetTransactionFilters
      ],
      isAbsoluteSpendingLimit: false,
    );
    await pumpExternalApp(
      tester,
      Scaffold(
        body: Column(
          children: [
            for (bool centered in [true, false])
              BudgetLinkedBackLine(
                budget: budget,
                budgetRange: DateTimeRange(
                    start: DateTime(2026, 3), end: DateTime(2026, 3, 31)),
                totalSpent: 60,
                centered: centered,
              ),
          ],
        ),
      ),
    );
    await settle(tester);
    Finder line = find.text("lei100 spent − lei40 back");
    expect(line, findsNWidgets(2));
    expect(tester.getCenter(line.first).dx, closeTo(180, 1));
    expect(left(tester, line.last), 0);
  });

  testWidgets("the calculation and Add Fee of a transfer are readable in the dark theme",
      (tester) async {
    // Returns the contrast of `color` on `background`.
    double contrast(Color color, Color background) {
      double a = Color.alphaBlend(color, background).computeLuminance() + 0.05;
      double b = background.computeLuminance() + 0.05;
      return a > b ? a / b : b / a;
    }

    phoneScreen(tester, width: 360, height: 1400);
    await openTestDatabase(tester);
    await pumpExternalApp(
      tester,
      Theme(
        data: getDarkTheme(),
        child: Scaffold(
          body: TransferAccountCard(
            wallet: testWallets.first,
            signedAmount: -100,
            onTap: () {},
            onAmountTap: () {},
            onAdd: (_) {},
          ),
        ),
      ),
    );
    await settle(tester);
    BuildContext card = tester.element(find.byType(TransferAccountCard));
    Color background = getColor(card, "lightDarkAccentHeavyLight");
    for (String text in ["lei0 − lei100", "= -lei100", "Add Fee", "Add Refund"]) {
      TextFont font = tester.widget(
          find.byWidgetPredicate((w) => w is TextFont && w.text == text));
      expect(contrast(font.textColor!, background), greaterThan(4.5),
          reason: text);
    }
  });

  test("a rate in the list of currencies has six digits at most", () async {
    await loadTestSettings();
    expect(formatRateDigits(3.93914348313732), "3.93914");
    expect(formatRateDigits(440.77165180365017), "440.772");
    expect(formatRateDigits(0.00214810108274), "0.0021481");
    expect(formatRateDigits(0.0000012345678), "0.00000123457");
    expect(formatRateDigits(19712.34567), "19712.3");
    expect(formatRateDigits(1234567.8), "1234568");
    expect(formatRateDigits(0.5), "0.5");
    expect(formatRateDigits(100), "100");
    expect(formatRateDigits(1), "1");
    appStateSettings["customNumberFormat"] = true;
    appStateSettings["numberFormatDecimal"] = ",";
    expect(formatRateDigits(4.97), "4,97");
  });
}
