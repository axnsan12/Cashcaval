import 'dart:ui' as ui;

import 'package:budget/database/tables.dart';
import 'package:budget/pages/editWalletsPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/browsableChips.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/itemPickerSheet.dart';
import 'package:budget/widgets/radioItems.dart' show RadioMark;
import 'package:budget/widgets/selectCategory.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show ByteData;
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
    // The search starts over, in the field as well as in the list.
    expect(find.text("zebra"), findsNothing);
    expect(find.byKey(const ValueKey("picker-row-alpha")), findsOneWidget);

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
    testWidgets('the category strip has the box from 8 categories, in line with the chip rows ($count categories)',
        (tester) async {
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
      Rect boxRect = tester.getRect(find.descendant(of: box, matching: find.byType(Container)).first);
      Rect icon(String pk) => tester.getRect(find
          .descendant(
              of: find.byWidgetPredicate((w) => w is CategoryIcon && w.categoryPk == pk),
              matching: find.byType(Tappable))
          .first);
      // The chevron box of a chip row starts 23 from the edge.
      expect(boxRect.left, 23);
      expect(icon("food").left - boxRect.right, closeTo(icon("c0").left - icon("food").right, 0.1));
      await tester.tap(box);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("picker-row-Category 3")));
      await settle(tester);
      expect(chosen, ["c3"]);
      await tester.tap(find.byKey(const ValueKey("picker-done")));
      await settle(tester);
    });
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('the category strip shows what its sheet selected (text scale $scale)', (tester) async {
      phoneScreen(tester, width: 360, height: 900);
      FinanceDatabase db = await openTestDatabase(tester);
      await dbRun(tester, () async {
        for (int i = 0; i < 14; i++) {
          await db.into(db.categories).insert(CategoriesCompanion.insert(
              categoryPk: Value("c$i"), name: "Category $i", order: i + 1));
        }
      });
      await pumpExternalApp(
        tester,
        Scaffold(
          body: SelectCategory(
            horizontalList: true,
            addButton: false,
            showSelectedAllCategoriesIfNoneSelected: true,
            setSelectedCategories: (List<String>? pks) {},
          ),
        ),
        textScale: scale,
      );
      // The icon of the strip with its margin of 8.
      Finder icon(String pk) => find
          .byWidgetPredicate((w) => w is CategoryIcon && w.categoryPk == pk && w.size == 42)
          .hitTestable();
      double boxEnd =
          tester.getRect(find.descendant(of: box, matching: find.byType(Container)).first).right;
      Finder all = find.text("All").hitTestable();
      double allLeft = tester.getRect(all).left;

      // Toggles the categories in the sheet and closes it.
      Future<void> toggle(List<int> categories) async {
        await tester.tap(box);
        await settle(tester);
        for (int i in categories) {
          Finder row = find.byKey(ValueKey("picker-row-Category $i"));
          await tester.scrollUntilVisible(
            row,
            100,
            scrollable: find.descendant(
                of: find.byKey(const ValueKey("picker-list")), matching: find.byType(Scrollable)),
          );
          await settle(tester);
          await tester.tap(row);
          await settle(tester);
        }
        await tester.tap(find.byKey(const ValueKey("picker-done")));
        await settle(tester);
      }

      await toggle([8, 10]);
      // The picture is as far from the box as two pictures are from each other.
      expect(tester.getRect(icon("c8")).left - boxEnd, closeTo(8, 0.5));
      // The last one stops at the end of the strip.
      await toggle([8, 10, 13]);
      expect(tester.getRect(icon("c13")).right, closeTo(360 - 20, 0.5));
      // "All" is selected when no category is.
      await toggle([13]);
      expect(tester.getRect(all).left, allLeft);
      expect(tester.takeException(), isNull);
    });
  }

  // Returns the top and bottom of what is drawn in `area`, in logical pixels, on a white background.
  Future<(double, double)> inkOf(WidgetTester tester, GlobalKey boundary, Rect area) async {
    const double ratio = 4;
    late ByteData pixels;
    late int width;
    await tester.runAsync(() async {
      ui.Image image = await (boundary.currentContext!.findRenderObject() as RenderRepaintBoundary)
          .toImage(pixelRatio: ratio);
      width = image.width;
      pixels = (await image.toByteData())!;
      image.dispose();
    });
    int first = -1, last = -1;
    for (int y = (area.top * ratio).floor(); y < (area.bottom * ratio).ceil(); y++) {
      for (int x = (area.left * ratio).floor(); x < (area.right * ratio).ceil(); x++) {
        if (pixels.getUint8((y * width + x) * 4 + 1) > 128) continue;
        if (first < 0) first = y;
        last = y;
        break;
      }
    }
    return (first / ratio, (last + 1) / ratio);
  }

  for (String font in ["Avenir", "Mulish"]) {
    for (double scale in [1.0, 1.3]) {
      for (bool multi in [false, true]) {
        testWidgets(
            'marks are level with the names, which share a baseline with the end text '
            '($font, text scale $scale, ${multi ? "checkboxes" : "radio buttons"})', (tester) async {
          await tester.runAsync(loadAppFonts);
          await loadTestSettings({"selectedWalletPk": "card", "font": font, "increaseTextContrast": true});
          phoneScreen(tester, width: 360, height: 800);
          GlobalKey boundary = GlobalKey();
          await pumpExternalApp(
            tester,
            Scaffold(
              body: RepaintBoundary(
                key: boundary,
                child: ColoredBox(
                  color: Colors.white,
                  child: ItemPickerSheet<String>(
                    embedded: true,
                    config: () => ItemPickerConfig<String>(
                      title: "Things",
                      // Capitals and digits, so that what is drawn is as tall as a capital.
                      items: const ["HEH", "EHE"],
                      multiSelect: multi,
                      getLabel: (item) => item,
                      getEndInfo: (item) => "10 EH",
                      getMarkColor: (item) => Colors.black,
                      getSelected: (item) => false,
                      onSelect: (item) {},
                    ),
                  ),
                ),
              ),
            ),
            textScale: scale,
          );
          Finder inRow(Finder what) =>
              find.descendant(of: find.byKey(const ValueKey("picker-row-EHE")), matching: what);
          var name = await inkOf(tester, boundary, tester.getRect(inRow(find.text("EHE"))));
          var end = await inkOf(tester, boundary, tester.getRect(inRow(find.text("10 EH"))));
          Rect mark = tester.getRect(inRow(multi ? find.byType(Icon) : find.byType(RadioMark)));
          expect(mark.center.dy, closeTo((name.$1 + name.$2) / 2, 0.4));
          expect(end.$2, closeTo(name.$2, 0.4));
        });
      }
    }
  }

  for (bool multi in [false, true]) {
    testWidgets(
        '${multi ? "checkboxes" : "radio buttons"} start where the count and the archived heading do',
        (tester) async {
      await tester.runAsync(loadAppFonts);
      phoneScreen(tester, width: 360, height: 800);
      await pumpExternalApp(
        tester,
        Scaffold(
          body: ItemPickerSheet<String>(
            embedded: true,
            config: () => ItemPickerConfig<String>(
              title: "Things",
              items: const ["a", "b", "old"],
              multiSelect: multi,
              getLabel: (item) => item,
              getSelected: (item) => false,
              isArchived: (item) => item == "old",
              onSelect: (item) {},
              onCreate: multi ? (text) async {} : null,
              createLabel: (text) => "Create " + text,
            ),
          ),
        ),
      );
      Finder row = find.byKey(const ValueKey("picker-row-a"));
      Rect mark = tester
          .getRect(find.descendant(of: row, matching: multi ? find.byType(Icon) : find.byType(RadioMark)));
      // The drawing of the checkbox icon starts an eighth of its width into the icon, and is as wide as
      // a radio button.
      double left = mark.left + (multi ? mark.width / 8 : 0);
      expect(left, 12);
      expect(multi ? mark.width * 3 / 4 : mark.width, 18);
      expect(tester.getRect(row).height, 48);
      expect(tester.getRect(find.text("3")).left, closeTo(left, 0.1));
      expect(tester.getRect(find.text("Archived (1)")).left, closeTo(left, 0.1));
      double label = tester.getRect(find.descendant(of: row, matching: find.text("a"))).left;
      expect(label, closeTo(42, 0.1));
      if (!multi) return;
      await tester.enterText(find.byKey(const ValueKey("picker-search")), "new");
      await settle(tester);
      expect(tester.getRect(find.text("Create new")).left, closeTo(label, 0.1));
    });
  }

  for (TextDirection direction in TextDirection.values) {
    // A right-to-left row doesn't scroll to its selected chip.
    for (int selected in direction == TextDirection.ltr ? [0, 5] : [0]) {
      testWidgets(
          'the first chip in view is as far from the box as the chips are from each other '
          '(${direction.name}, chip $selected selected)', (tester) async {
        phoneScreen(tester, width: 360);
        await pumpExternalApp(
          tester,
          Scaffold(
            body: Directionality(
              textDirection: direction,
              child: BrowsableChips<int>(
                title: "Things",
                items: [for (int i = 0; i < 12; i++) i],
                allowMultipleSelected: false,
                getLabel: (item) => "Thing $item",
                getSelected: (item) => item == selected,
                onSelected: (item) {},
              ),
            ),
          ),
        );
        // The row scrolls to the selected chip.
        await tester.pump(const Duration(seconds: 2));
        Rect chip(int i) => tester.getRect(find.widgetWithText(ChoiceChip, "Thing $i").hitTestable());
        Rect boxRect =
            tester.getRect(find.descendant(of: box, matching: find.byType(Container)).first);
        double gap(Rect from, Rect to) =>
            direction == TextDirection.ltr ? to.left - from.right : from.left - to.right;
        expect(gap(chip(selected), chip(selected + 1)), closeTo(10, 0.1));
        expect(gap(boxRect, chip(selected)), closeTo(10, 0.5));
      });
    }
  }

  // After the sheet closes, the row shows what is selected, beside the box.
  for (double scale in [1.0, 1.5]) {
    group('a row whose sheet closes (text scale $scale)', () {
      Finder chip(int i) => find.widgetWithText(ChoiceChip, "Thing $i").hitTestable();
      Rect chipRect(WidgetTester tester, int i) => tester.getRect(chip(i));
      double boxEnd(WidgetTester tester) => tester
          .getRect(find.descendant(of: box, matching: find.byType(Container)).first)
          .right;
      void expectBesideBox(WidgetTester tester, int i) {
        expect(chipRect(tester, i).left - boxEnd(tester), closeTo(10, 0.5));
        expect(chipRect(tester, i).right, lessThan(360));
      }

      Future<void> openRow(WidgetTester tester, {bool multi = false}) async {
        phoneScreen(tester, width: 360, height: 900);
        await pumpExternalApp(
          tester,
          _Row(items: [for (int i = 0; i < 16; i++) "Thing $i"], multi: multi),
          textScale: scale,
        );
        expect(chip(0), findsOneWidget);
        expect(chip(9), findsNothing);
      }

      Future<void> tapRow(WidgetTester tester, int i) async {
        Finder row = find.byKey(ValueKey("picker-row-Thing $i"));
        await tester.scrollUntilVisible(
          row,
          i == 0 ? -100 : 100,
          scrollable: find.descendant(
              of: find.byKey(const ValueKey("picker-list")), matching: find.byType(Scrollable)),
        );
        await settle(tester);
        await tester.tap(row);
        await settle(tester);
      }

      testWidgets('shows the pick beside the box, wherever the row was', (tester) async {
        await openRow(tester);
        for (int i in [9, 2, 3, 0, 9, 7]) {
          // Leaves the row somewhere else, as a user who looks for the item does.
          if (i == 7) {
            await tester.drag(find.byType(SelectChips<String>), const Offset(-150, 0));
            await settle(tester);
          }
          await tester.tap(box);
          await settle(tester);
          await tapRow(tester, i);
          expect(find.text("selected: Thing $i"), findsOneWidget);
          expectBesideBox(tester, i);
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('shows a pick at the end of the row, and leaves no gap after it', (tester) async {
        await openRow(tester);
        await tester.tap(box);
        await settle(tester);
        await tapRow(tester, 15);
        expect(chipRect(tester, 15).left, greaterThan(boxEnd(tester)));
        // The row ends 18 dp from the edge of the screen, after the margin of the last chip.
        expect(chipRect(tester, 15).right, closeTo(360 - 18 - 5, 0.5));
      });

      testWidgets('stays in place at a tap on a chip', (tester) async {
        await openRow(tester);
        Rect before = chipRect(tester, 1);
        await tester.tap(chip(1));
        await tester.pump(const Duration(seconds: 1));
        await settle(tester);
        expect(find.text("selected: Thing 1"), findsOneWidget);
        expect(chipRect(tester, 1), before);
      });

      testWidgets('with several selected, stays at each tick and then shows the first one',
          (tester) async {
        await openRow(tester, multi: true);
        // The other chip with this label is the hidden one that sizes the row.
        Finder firstChip = find.widgetWithText(ChoiceChip, "Thing 0").last;
        Rect first = tester.getRect(firstChip);
        await tester.tap(box);
        await settle(tester);
        for (int i in [12, 8]) {
          await tapRow(tester, i);
          expect(tester.getRect(firstChip), first);
        }
        await tester.tap(find.byKey(const ValueKey("picker-done")));
        await settle(tester);
        expect(find.text("selected: Thing 12,Thing 8"), findsOneWidget);
        expectBesideBox(tester, 8);

        // With nothing selected, the row has no chip to show and stays.
        Rect last = chipRect(tester, 8);
        await tester.tap(box);
        await settle(tester);
        for (int i in [12, 8]) {
          await tapRow(tester, i);
        }
        await tester.tap(find.byKey(const ValueKey("picker-done")));
        await settle(tester);
        expect(find.text("selected: "), findsOneWidget);
        expect(chipRect(tester, 8).left, last.left);
      });
    });
  }

  group('a sheet taller than its space', () {
    Finder list = find.byKey(const ValueKey("picker-list"));
    Finder row(String label) => find.byKey(ValueKey("picker-row-" + label));

    Future<void> settleSheet(WidgetTester tester) async {
      await settle(tester);
      await settle(tester);
    }

    // Opens 40 things, `count` of them selected from "Thing 10" on, and scrolls the sheet by `scroll`.
    Future<Set<String>> openScrolled(
      WidgetTester tester, {
      required int count,
      required double keyboard,
      required double scroll,
    }) async {
      phoneScreen(tester, width: 360, height: 800);
      Set<String> selected = {for (int i = 0; i < count; i++) "Thing ${10 + i}"};
      await pumpAndOpen(
        tester,
        (context) => openItemPickerSheet<String>(
          context,
          () => ItemPickerConfig<String>(
            title: "Things",
            items: [for (int i = 0; i < 40; i++) "Thing $i"],
            getLabel: (item) => item,
            getSelected: selected.contains,
            onSelect: (item) =>
                selected.contains(item) ? selected.remove(item) : selected.add(item),
            onClear: selected.clear,
          ),
        ),
      );
      if (keyboard > 0) {
        await tester.tap(find.byKey(const ValueKey("picker-search")));
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      }
      await settleSheet(tester);
      double before = tester.getRect(list).top;
      // The drags start above the list, which scrolls on its own. The first one opens the sheet fully.
      for (int i = 0; i < 6 && before - tester.getRect(list).top < scroll; i++) {
        await tester.dragFrom(Offset(5, tester.getRect(list).top - 12), Offset(0, -scroll));
        await settleSheet(tester);
      }
      expect(before - tester.getRect(list).top, greaterThan(scroll * 0.6));
      return selected;
    }

    for (final (int count, double keyboard) in [(24, 0.0), (6, 300.0)]) {
      testWidgets('stays where it is scrolled at a tick ($count selected, keyboard $keyboard)',
          (tester) async {
        Set<String> selected =
            await openScrolled(tester, count: count, keyboard: keyboard, scroll: 150);
        // A tick can add a line of chips above the list, or take one away.
        double line = tester.getSize(find.byType(InputChip).first).height + 4;
        double before = tester.getRect(row("Thing 3")).top;
        for (int ticks = 1; ticks <= 2; ticks++) {
          await tester.tap(row("Thing 3"));
          await settleSheet(tester);
          expect(selected, hasLength(ticks == 1 ? count + 1 : count));
          expect(tester.getRect(row("Thing 3")).top, closeTo(before, line + 1));
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('fits its content again after Clear', (tester) async {
      Set<String> selected = await openScrolled(tester, count: 24, keyboard: 0, scroll: 60);
      await tester.tap(find.byKey(const ValueKey("picker-clear")));
      await settleSheet(tester);
      expect(selected, isEmpty);
      // The whole sheet shows, and ends at the bottom of the screen.
      expect(find.text("Things").hitTestable(), findsOneWidget);
      expect(tester.getRect(list).bottom, inInclusiveRange(800 - 40, 800));
      expect(tester.takeException(), isNull);
    });
  });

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
