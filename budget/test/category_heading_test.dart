import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/widgets/categoryHeading.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The coloured heading of a sheet with a category: the title at the start, the icon at the end.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  TransactionCategory category(String name) => TransactionCategory(
        categoryPk: "food",
        name: name,
        colour: "#ff66bb6a",
        iconName: "groceries.png",
        dateCreated: DateTime(2026),
        order: 0,
        income: false,
        archived: false,
      );

  Future<void> pumpHeading(WidgetTester tester, Widget heading, {double textScale = 1}) async {
    await loadTestSettings();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(cashcavalTestApp(Column(children: [heading, const Text("Name")])));
    await tester.pump(const Duration(milliseconds: 400));
  }

  for (double textScale in [1.0, 1.3, 1.5]) {
    for (String name in ["Food", "Groceries, drinks and everything for the kitchen"]) {
      testWidgets('fits a 360 dp screen at text scale $textScale with "$name"', (tester) async {
        await pumpHeading(
            tester, CategoryHeading(title: "edit item", category: category(name), onTap: () {}),
            textScale: textScale);
        expect(tester.takeException(), isNull);
        Rect title = tester.getRect(find.text("Edit Item"));
        Rect label = tester.getRect(find.text(name));
        Rect icon = tester.getRect(find.byType(CategoryIcon));
        Rect heading = tester.getRect(find.byType(CategoryHeading));
        expect(title.left, 18);
        expect(icon.right, 360 - 14);
        expect(label.top, greaterThanOrEqualTo(title.bottom));
        expect(label.right, lessThan(icon.left));
        // The icon is centred on the title and the name together.
        expect(icon.center.dy, closeTo((title.top + label.bottom) / 2, 2));
        expect(heading.width, 360);
        expect(tester.getRect(find.text("Name")).top, greaterThanOrEqualTo(heading.bottom));
      });
    }
  }

  testWidgets('a tap anywhere on it opens the picker, and nowhere without one', (tester) async {
    int taps = 0;
    await pumpHeading(tester,
        CategoryHeading(title: "edit item", category: category("Food"), onTap: () => taps++));
    await tester.tap(find.byType(CategoryIcon));
    await tester.tap(find.text("Food"));
    await tester.tap(find.text("Edit Item"));
    expect(taps, 3);
    expect(find.byIcon(Icons.expand_more_rounded), findsOneWidget);
    await pumpHeading(
        tester, CategoryHeading(title: "edit item", category: category("Food"), label: "Transfer"));
    expect(find.text("Transfer"), findsOneWidget);
    expect(find.byIcon(Icons.expand_more_rounded), findsNothing);
  });
}
