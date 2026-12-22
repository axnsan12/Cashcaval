import 'package:budget/database/tables.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/itemPickerSheet.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The chevron box and the searchable sheet of TP4 (TP-32 … TP-37). Data is invented.

// A row of chips that keeps its selection the way a page does.
class _Row extends StatefulWidget {
  const _Row({required this.items, this.multi = true, this.always = false});
  final List<String> items;
  final bool multi;
  final bool always;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  Set<String> selected = {};

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(
          children: [
            BrowsableChips<String>(
              title: "Things",
              items: widget.items,
              alwaysBrowse: widget.always,
              allowMultipleSelected: widget.multi,
              getLabel: (item) => item,
              getSelected: (item) => selected.contains(item),
              onSelected: (item) => setState(() {
                if (widget.multi) {
                  selected.contains(item) ? selected.remove(item) : selected.add(item);
                } else {
                  selected = {item};
                }
              }),
            ),
            Text("selected: ${(selected.toList()..sort()).join(",")}"),
          ],
        ),
      );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
  });

  setUp(() => loadTestSettings({"selectedWalletPk": "card"}));

  Finder box = find.byKey(const ValueKey("browse-box"));

  for (final (String name, List<String> items, bool always, bool shown) in [
    ('shows from 4 items', ["a", "b", "c", "d"], false, true),
    ('does not show below 4 items', ["a", "b", "c"], false, false),
    ('shows always when asked', ["a"], true, true),
  ]) {
    testWidgets('the box $name', (tester) async {
      phoneScreen(tester, width: 360);
      await pumpExternalApp(tester, _Row(items: items, always: always));
      expect(box, shown ? findsOneWidget : findsNothing);
    });
  }

  test('the thresholds', () {
    expect(showsBrowseBox(3), isFalse);
    expect(showsBrowseBox(4), isTrue);
    expect(showsBrowseBox(7, from: browseCategoriesFrom), isFalse);
    expect(showsBrowseBox(8, from: browseCategoriesFrom), isTrue);
  });

  testWidgets('a multi-select sheet searches, ticks at once, keeps the row in step and closes with Done',
      (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await pumpExternalApp(
      tester,
      const _Row(items: ["Bank card", "Bank cash", "Cash", "Savings", "Travel"]),
    );
    await tester.tap(box);
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-search")), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey("picker-search")), "bank");
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-row-Bank card")), findsOneWidget);
    expect(find.byKey(const ValueKey("picker-row-Savings")), findsNothing);
    expect(find.text("2 of 5"), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey("picker-row-Bank card")));
    await settle(tester);
    // The sheet stays open and the row behind it already shows the tap.
    expect(find.byKey(const ValueKey("picker-search")), findsOneWidget);
    expect(find.text("selected: Bank card"), findsOneWidget);

    // "Select all shown" ticks only the matches.
    await tester.tap(find.byKey(const ValueKey("picker-select-shown")));
    await settle(tester);
    expect(find.text("selected: Bank card,Bank cash"), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey("picker-done")));
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-search")), findsNothing);
    expect(find.text("selected: Bank card,Bank cash"), findsOneWidget);
  });

  testWidgets('a single-select tap selects and closes the sheet', (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    await pumpExternalApp(
      tester,
      const _Row(items: ["a", "b", "c", "d", "e"], multi: false),
    );
    await tester.tap(box);
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-done")), findsNothing);
    await tester.tap(find.byKey(const ValueKey("picker-row-c")));
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-row-c")), findsNothing);
    expect(find.text("selected: c"), findsOneWidget);
  });

  testWidgets('the sheet keeps archived items in a section and offers to create from the search text',
      (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    List<String> items = ["alpha", "beta", "gamma", "old"];
    Set<String> selected = {};
    List<String> created = [];
    await pumpExternalApp(
      tester,
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => openItemPickerSheet<String>(
              context,
              () => ItemPickerConfig<String>(
                title: "Things",
                items: items,
                getLabel: (item) => item,
                getSelected: selected.contains,
                onSelect: (item) => selected.add(item),
                isArchived: (item) => item == "old",
                onCreate: (text) async => created.add(text),
                createLabel: (text) => "Create " + text,
                getCreateProblem: (text) => text.startsWith("#") ? "Bad name" : null,
              ),
            ),
            child: const Text("open"),
          ),
        ),
      ),
    );
    await tester.tap(find.text("open"));
    await settle(tester);
    expect(find.text("Archived (1)"), findsOneWidget);
    expect(find.byKey(const ValueKey("picker-row-old")), findsNothing);
    await tester.tap(find.byKey(const ValueKey("picker-archived")));
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-row-old")), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey("picker-search")), "zebra");
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-create")), findsOneWidget);
    expect(find.text("Create zebra"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("picker-create")));
    await settle(tester);
    expect(created, ["zebra"]);

    await tester.enterText(find.byKey(const ValueKey("picker-search")), "#x");
    await settle(tester);
    expect(find.byKey(const ValueKey("picker-create")), findsNothing);
    expect(find.text("Bad name"), findsOneWidget);
  });

  Future<FinanceDatabase> accounts(WidgetTester tester, int count) async {
    FinanceDatabase db = await openTestDatabase(tester);
    await dbRun(tester, () async {
      for (int i = 2; i < count; i++) {
        await db.into(db.wallets).insert(WalletsCompanion.insert(
            walletPk: Value("w$i"), name: "Account $i", order: i, currency: Value("ron")));
      }
    });
    return db;
  }

  for (int count in [5, 6]) {
    testWidgets('Select account has its search field from 6 accounts ($count accounts)', (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      await accounts(tester, count);
      TransactionWallet? picked;
      await pumpAndOpen(
        tester,
        (context) async => picked = await selectWalletPopup(context, allowEditWallet: false),
      );
      expect(find.byKey(const ValueKey("picker-search")),
          count >= accountSearchFrom ? findsOneWidget : findsNothing);
      expect(find.byKey(const ValueKey("picker-row-Card")), findsOneWidget);
      if (count >= accountSearchFrom) {
        await tester.enterText(find.byKey(const ValueKey("picker-search")), "account 5");
        await settle(tester);
        expect(find.byKey(const ValueKey("picker-row-Card")), findsNothing);
        await tester.tap(find.byKey(const ValueKey("picker-row-Account 5")));
      } else {
        await tester.tap(find.byKey(const ValueKey("picker-row-Cash")));
      }
      await settle(tester);
      expect(picked?.name, count >= accountSearchFrom ? "Account 5" : "Cash");
    });
  }

  for (int count in [7, 8]) {
    testWidgets('the category strip has the box from 8 categories ($count categories)', (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () async {
        for (int i = 0; i < count - 1; i++) {
          await db.into(db.categories).insert(CategoriesCompanion.insert(
              categoryPk: Value("c$i"), name: "Category $i", order: i + 1));
        }
      });
      List<String>? chosen;
      await pumpExternalApp(
        tester,
        Scaffold(
          body: SelectCategory(
            horizontalList: true,
            addButton: false,
            setSelectedCategories: (List<String>? pks) => chosen = pks == null ? null : List.of(pks),
          ),
        ),
      );
      expect(box, count >= browseCategoriesFrom ? findsOneWidget : findsNothing);
      if (count < browseCategoriesFrom) return;
      await tester.tap(box);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("picker-row-Category 3")));
      await settle(tester);
      expect(chosen, ["c3"]);
      await tester.tap(find.byKey(const ValueKey("picker-done")));
      await settle(tester);
    });
  }

  testWidgets('the row and the sheet fit 360 dp at text scale 1.3 and 1.5', (tester) async {
    phoneScreen(tester, width: 360, height: 900);
    for (double scale in [1.3, 1.5]) {
      await pumpExternalApp(
        tester,
        const _Row(items: [
          "A fairly long account name", "Another long name here", "Cash", "Savings", "Travel fund",
        ]),
        textScale: scale,
      );
      expect(tester.takeException(), isNull, reason: "row at $scale");
      expect(box, findsOneWidget);
      await tester.tap(box);
      await settle(tester);
      expect(tester.takeException(), isNull, reason: "sheet at $scale");
      expect(find.byKey(const ValueKey("picker-done")), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("picker-done")));
      await settle(tester);
    }
  });
}
