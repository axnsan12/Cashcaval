import 'dart:convert';

import 'package:budget/pages/editTagsPage.dart';
import 'package:budget/pages/homePage/homePageLabelsFromNotesCard.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/tidyLabels.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/external_pages_harness.dart';
import 'helpers/widget_harness.dart';

// The card on Home that says what the reading of the old notes did (TP-42). Data is invented.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await loadAppFonts();
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    await global.sharedPreferences.clear();
  });

  final Finder card = find.byKey(const ValueKey("labels-from-notes-card"));

  Future<void> store(TidyResult result) =>
      global.sharedPreferences.setString(labelsFromNotesResultKey, jsonEncode(result.toJson()));

  Future<void> pump(WidgetTester tester, {double textScale = 1}) => pumpExternalApp(
        tester,
        const Scaffold(body: SingleChildScrollView(child: HomePageLabelsFromNotesCard())),
        textScale: textScale,
      );

  for (double scale in [1.0, 1.5]) {
    testWidgets('it counts what happened, and OK takes it away for good (scale $scale)', (tester) async {
      phoneScreen(tester, width: 360);
      await openTestDatabase(tester);
      await store(TidyResult()
        ..tagsCreated = 14
        ..peopleCreated = 6
        ..transactionsTagged = 231
        ..renamed = 3);
      await pump(tester, textScale: scale);
      expect(card, findsOneWidget);
      for ((String, String) line in [
        ("Tags created", "14"),
        ("People created", "6"),
        ("Transactions tagged", "231"),
        ("Names changed", "3"),
      ]) {
        Rect label = tester.getRect(find.text(line.$1));
        Rect number = tester.getRect(find.text(line.$2));
        expect(label.right, lessThan(number.left));
        expect(number.right, lessThanOrEqualTo(360 - 13 - 16));
      }
      // A line without a number is left out.
      expect(find.text("Duplicates merged"), findsNothing);
      expect(find.text("Tags removed, note full"), findsNothing);
      await tester.tap(find.text("Tags"));
      await settle(tester);
      expect(find.byType(EditTagsPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      await tester.tap(find.text("OK"));
      await settle(tester);
      expect(card, findsNothing);
      await tester.pumpWidget(Container());
      await pump(tester);
      expect(card, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('it stays away when nothing happened, and until the reading is finished', (tester) async {
    phoneScreen(tester);
    await openTestDatabase(tester);
    await pump(tester);
    expect(card, findsNothing);
    await tester.pumpWidget(Container());
    await store(TidyResult());
    await pump(tester);
    expect(card, findsNothing);
    await tester.pumpWidget(Container());
    await store(TidyResult()..merged = 2);
    await global.sharedPreferences.setBool(labelsFromNotesPendingKey, true);
    await pump(tester);
    expect(card, findsNothing);
    await tester.pumpWidget(Container());
    await global.sharedPreferences.remove(labelsFromNotesPendingKey);
    await pump(tester);
    expect(find.text("Duplicates merged"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
