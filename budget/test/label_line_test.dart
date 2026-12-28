import 'dart:math' as math;

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/transactionEntry/chipLine.dart';
import 'package:budget/widgets/transactionEntry/compositeRows.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/transactionEntry/transferPairHeader.dart';
import 'package:budget/widgets/transactionsListLayoutSheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

const String longAccount = "Northbank Everyday Current Account";
const String longName = "A label with a name much longer than any row of a phone";

Tag tag(String name) => Tag(
      tagPk: name,
      name: name,
      dateCreated: DateTime(2026),
      order: 0,
      archived: false,
    );

Person person(String name) => Person(
      personPk: name,
      name: name,
      dateCreated: DateTime(2026),
      order: 0,
      archived: false,
    );

// The labels of each test transaction, by its key.
final Map<String, List<Tag>> tags = {
  "labelled": [tag("trip"), tag("gift")],
  "pair": [tag("trip")],
  "many": [for (String c in "stuvwx".split("")) tag(c)],
  "long": [tag(longName), tag("work"), tag("gift")],
};
final Map<String, List<Person>> people = {
  "labelled": [person("Ana")],
  "pair": [person("Ana")],
  "many": [person("y"), person("z")],
  "long": [person("Ana")],
};

final TransactionWallet everyday = TransactionWallet(
  walletPk: "long",
  name: longAccount,
  dateCreated: DateTime(2026),
  order: 2,
  currency: "ron",
  decimals: 2,
  archived: false,
);
final AllWallets wallets = AllWallets(
  list: [...testWallets, everyday],
  indexedByPk: {...testAllWallets.indexedByPk, "long": everyday},
);

TransactionCategory category(String name, {String? parent}) => TransactionCategory(
      categoryPk: name,
      name: name,
      dateCreated: DateTime(2026),
      order: 0,
      income: false,
      archived: false,
      mainCategoryPk: parent,
    );
final TransactionCategory food = category("Food");
final TransactionCategory takeaway = category("Restaurants and Takeaway", parent: "Food");

Transaction transaction(String pk,
        {String wallet = "card", String? subCategory, double amount = -5}) =>
    Transaction(
      transactionPk: pk,
      name: "Row $pk",
      amount: amount,
      note: "",
      categoryFk: "Food",
      subCategoryFk: subCategory,
      walletFk: wallet,
      dateCreated: DateTime(2026, 3, 4, 9),
      income: false,
      paid: true,
      skipPaid: false,
    );

Widget entry(
  String pk, {
  String wallet = "card",
  bool withSubCategory = false,
  double amount = -5,
}) =>
    TransactionEntry(
      key: ValueKey(pk),
      openPage: Container(),
      transaction: transaction(pk,
          wallet: wallet,
          subCategory: withSubCategory ? takeaway.categoryPk : null,
          amount: amount),
      category: food,
      subCategory: withSubCategory ? takeaway : null,
    );

// A receipt item with the labels of `pk`. Its key is "item <pk>".
Widget item(String pk, {String mainCategory = "Food"}) => CompositeItemRow(
      key: ValueKey("item $pk"),
      item: transaction(pk),
      category: food,
      mainCategoryPk: mainCategory,
      lastItem: false,
    );

Finder inRow(String pk, Finder finder) =>
    find.descendant(of: find.byKey(ValueKey(pk)), matching: finder);

// The rectangle of a row's chip.
Rect chipRect(WidgetTester tester, String pk, String text) => tester.getRect(find
    .ancestor(of: inRow(pk, find.text(text)), matching: find.byType(TransactionTag))
    .first);

double rowHeight(WidgetTester tester, String pk) => tester.getSize(find.byKey(ValueKey(pk))).height;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadAppFonts();
  });

  setUp(() {
    globalSelectedID.value = {};
    globalExpandedTransactionID.value = {};
  });

  // Shows `rows` on a 360 dp wide screen in a list layout.
  Future<void> pumpRows(
    WidgetTester tester,
    int layout,
    double textScale,
    List<Widget> rows, {
    Map<String, dynamic> settings = const {},
  }) async {
    phoneScreen(tester, width: 360);
    await openTestDatabase(tester);
    await loadTestSettings({
      "transactionEntryLayoutType": layout,
      "showAccountLabelTagInTransactionEntry": true,
      "selectedWalletPk": "card",
      ...settings,
    });
    await pumpExternalApp(
      tester,
      MultiProvider(
        providers: [
          Provider<AllWallets>.value(value: wallets),
          Provider<AllTags>.value(
            value: AllTags(list: tags.values.expand((t) => t).toList(), byTransactionPk: tags),
          ),
          Provider<AllPeople>.value(
            value:
                AllPeople(list: people.values.expand((p) => p).toList(), byTransactionPk: people),
          ),
        ],
        child: Scaffold(body: SingleChildScrollView(child: Column(children: rows))),
      ),
      textScale: textScale,
    );
  }

  for (double scale in [1.0, 1.3]) {
    group('at text scale $scale', () {
      for (int layout in [0, 1]) {
        testWidgets('layout $layout shows no tags and no people', (tester) async {
          await pumpRows(tester, layout, scale, [
            entry("labelled"),
            entry("plain"),
            item("many", mainCategory: "Home"),
          ]);
          expect(find.byType(LabelChip), findsNothing);
          expect(inRow("labelled", find.text("Card")), findsOneWidget);
          expect(inRow("item many", find.text("Food")), findsOneWidget);
          // The labels leave no gap behind.
          expect(rowHeight(tester, "labelled"), rowHeight(tester, "plain"));
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets('layout 2 shows the tags, then the people, on a second line', (tester) async {
        await pumpRows(tester, 2, scale, [entry("labelled")]);
        Rect account = chipRect(tester, "labelled", "Card");
        List<Rect> labels = [
          for (String text in ["#trip", "#gift", "@Ana"]) chipRect(tester, "labelled", text)
        ];
        expect(labels.first.top, closeTo(account.bottom + chipLineGap, 0.1));
        expect(labels.first.left, account.left);
        for (int i = 1; i < labels.length; i++) {
          expect(labels[i].top, labels.first.top);
          expect(labels[i].left, closeTo(labels[i - 1].right, 0.1));
        }
        expect(inRow("labelled", find.textContaining("+")), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('a row without labels is as tall in layout 2 as in layout 0', (tester) async {
        await pumpRows(tester, 0, scale, [entry("plain"), item("plain")]);
        double height = rowHeight(tester, "plain");
        double itemHeight = rowHeight(tester, "item plain");
        await pumpRows(tester, 2, scale, [entry("plain"), item("plain")]);
        expect(rowHeight(tester, "plain"), height);
        expect(rowHeight(tester, "item plain"), itemHeight);
      });

      testWidgets('labels alone take the first line', (tester) async {
        await pumpRows(tester, 2, scale, [entry("labelled"), entry("plain")]);
        double oneLine = rowHeight(tester, "plain");
        double twoLines = rowHeight(tester, "labelled");
        await pumpRows(tester, 2, scale, [entry("labelled")],
            settings: {"showAccountLabelTagInTransactionEntry": false});
        expect(inRow("labelled", find.text("Card")), findsNothing);
        expect(rowHeight(tester, "labelled"), math.min(oneLine, twoLines));
      });

      testWidgets('the line shows four labels and counts the others', (tester) async {
        await pumpRows(tester, 2, scale, [entry("many"), item("many", mainCategory: "Home")]);
        for (String row in ["many", "item many"]) {
          // Six tags and two people. Larger text may leave room for three beside the counter.
          int shown = tester.widgetList(inRow(row, find.byType(LabelChip))).length;
          expect(shown, scale == 1 ? maxChipsPerLine : inInclusiveRange(3, maxChipsPerLine));
          for (String text in [...["#s", "#t", "#u", "#v"].take(shown), "+${8 - shown}"]) {
            expect(inRow(row, find.text(text)), findsOneWidget, reason: "$text in $row");
          }
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('long names shrink or are counted, and nothing overflows', (tester) async {
        for (int layout in [0, 1, 2]) {
          await pumpRows(tester, layout, scale, [
            entry("long", wallet: "long", withSubCategory: true),
            entry("many", withSubCategory: true, amount: -1234567.89),
            item("long", mainCategory: "Home"),
          ]);
          expect(tester.takeException(), isNull, reason: "layout $layout");
          for (Element line in find.byType(ChipLine).evaluate()) {
            Rect bounds = tester.getRect(find.byWidget(line.widget));
            for (Element chip in find
                .descendant(of: find.byWidget(line.widget), matching: find.byType(TransactionTag))
                .evaluate()) {
              Rect rect = tester.getRect(find.byWidget(chip.widget));
              expect(rect.right, lessThanOrEqualTo(bounds.right + 0.1), reason: "layout $layout");
            }
          }
        }
        for (String row in ["long", "item long"]) {
          expect(inRow(row, find.text("+3")), findsOneWidget);
        }
      });

      testWidgets('account, subcategory and labels fit whatever room the amount leaves',
          (tester) async {
        for (int layout in [0, 2]) {
          await pumpRows(tester, layout, scale, [
            for (double width = 200; width >= 10; width -= 5)
              SizedBox(
                width: width,
                child: TransactionEntryTag(
                  transaction: transaction("labelled", subCategory: takeaway.categoryPk),
                  subCategory: takeaway,
                ),
              ),
          ]);
          expect(tester.takeException(), isNull, reason: "layout $layout");
        }
      });

      testWidgets('the leg of a transfer shows its labels under its account', (tester) async {
        await pumpRows(tester, 2, scale, [
          TransactionEntry(
            key: const ValueKey("labelled"),
            openPage: Container(),
            transaction: transaction("labelled"),
            category: food,
            transferLegRow: true,
          ),
          TransactionEntry(
            key: const ValueKey("plain"),
            openPage: Container(),
            transaction: transaction("plain"),
            category: food,
            transferLegRow: true,
          ),
        ]);
        expect(chipRect(tester, "labelled", "#trip").top,
            greaterThan(chipRect(tester, "labelled", "Card").bottom));
        expect(rowHeight(tester, "plain"), greaterThanOrEqualTo(transferLegContentHeight));
        expect(tester.takeException(), isNull);
      });

      testWidgets('receipt items show their labels on a second line in layout 2', (tester) async {
        await pumpRows(tester, 2, scale, [
          item("labelled", mainCategory: "Home"),
          item("pair", mainCategory: "Home"),
          item("long"),
        ]);
        expect(chipRect(tester, "item labelled", "#trip").top,
            closeTo(chipRect(tester, "item labelled", "Food").bottom + chipLineGap, 0.1));
        expect(chipRect(tester, "item pair", "@Ana").left,
            closeTo(chipRect(tester, "item pair", "#trip").right, 0.1));
        // An item without other chips shows its labels in the line that stays empty otherwise.
        expect(inRow("item long", find.byType(ChipLine)), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('layout 2 leaves out the people when Show people is off', (tester) async {
    await pumpRows(tester, 2, 1, [entry("labelled"), item("many")],
        settings: {"transactionEntryShowPeople": false});
    expect(inRow("labelled", find.text("#trip")), findsOneWidget);
    expect(find.byType(UserPersonChip), findsNothing);
  });

  group('the List Layout sheet', () {
    Finder card(int layout) => find.byWidgetPredicate(
        (widget) => widget is TransactionEntry && widget.layoutTypeOverride == layout);

    for (double scale in [1.0, 1.3]) {
      testWidgets('previews each layout at text scale $scale', (tester) async {
        // The rows of the database have no labels, so the preview brings its own.
        await pumpRows(tester, 0, scale, [const TransactionsListLayoutSheet()]);
        for (int layout in [0, 1]) {
          expect(find.descendant(of: card(layout), matching: find.byType(LabelChip)), findsNothing);
        }
        // The tag Home has an icon in place of its #. Larger text may leave the last labels to the counter.
        List<String> labels = ["Home", if (scale == 1) ...["#Gift", "@Ana"]];
        for (String text in labels) {
          expect(find.descendant(of: card(2), matching: find.text(text)), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Tag Icons and Subcategory Icon change the previews', (tester) async {
      await pumpRows(tester, 0, 1, [const TransactionsListLayoutSheet()]);
      Finder inCard(int layout, Finder finder) => find.descendant(of: card(layout), matching: finder);
      // The icon in the circle of the row, which is the first one.
      TransactionCategory? shownIn(int layout) =>
          tester.widget<CategoryIcon>(inCard(layout, find.byType(CategoryIcon)).first).category;
      Future<void> toggle(String title) async {
        await tester.ensureVisible(find.text(title));
        await settle(tester);
        await tester.tap(find.text(title));
        await settle(tester);
      }

      expect(inCard(2, find.text("Home")), findsOneWidget);
      await toggle("Tag Icons");
      expect(inCard(2, find.text("Home")), findsNothing);
      expect(inCard(2, find.text("#Home")), findsOneWidget);

      for (int layout in [0, 1, 2]) {
        expect(shownIn(layout)?.name, isNot("Snacks"), reason: "layout $layout");
        expect(inCard(layout, find.text("Snacks")), findsOneWidget, reason: "layout $layout");
      }
      await toggle("Subcategory Icon");
      for (int layout in [0, 1, 2]) {
        expect(shownIn(layout)?.name, "Snacks", reason: "layout $layout");
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('the third card selects layout 2, which offers Show people', (tester) async {
      await pumpRows(tester, 0, 1, [const TransactionsListLayoutSheet()]);
      double switchHeight() => tester
          .getSize(find
              .ancestor(of: find.text("Show people"), matching: find.byType(SizeTransition))
              .first)
          .height;
      expect(find.text("Show people"), findsNothing);
      expect(find.text("Tag Icons"), findsOneWidget);

      await tester.tap(card(2), warnIfMissed: false);
      await settle(tester);
      expect(appStateSettings["transactionEntryLayoutType"], 2);
      expect(switchHeight(), greaterThan(40));

      await tester.tap(card(1), warnIfMissed: false);
      await settle(tester);
      expect(appStateSettings["transactionEntryLayoutType"], 1);
      expect(switchHeight(), 0);
    });
  });
}
