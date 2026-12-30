import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/aiSettingsPage.dart';
import 'package:budget/pages/categoryRequestsPage.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/categoryRequestLimits.dart';
import 'package:budget/struct/ai/categoryRequestStore.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categorySuggestion.dart';
import 'package:budget/widgets/openPopup.dart' show RoutesToPopAfterDelete;
import 'package:budget/widgets/selectCategory.dart';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/category_answers.dart';
import 'helpers/category_picker.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/review_harness.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;
import 'helpers/widget_harness.dart';

// Category suggestions on the screen (docs/features/ai-categories.md): the add page's steps and its form, the grid, the
// consent, and the list of sent requests. Data is invented, and a fake client stands in for Gemini.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  late CategoryAnswers gemini;
  setUp(() => gemini = CategoryAnswers());

  // Opens the database of the fixture with a category "Car" that has the subcategory "Service".
  Future<MatchingFixture> open(WidgetTester tester, {bool on = true, int more = 0}) async {
    MatchingFixture f = await openReviewFixture(tester);
    await dbWork(tester, () async {
      await f.db.into(f.db.categories).insert(CategoriesCompanion.insert(
          categoryPk: const Value("car"), name: "Car", order: 5, colour: const Value("0xff92681f")));
      await f.db.into(f.db.categories).insert(CategoriesCompanion.insert(
          categoryPk: const Value("service"),
          name: "Service",
          order: 0,
          mainCategoryPk: const Value("car"),
          iconName: const Value("gears.png")));
      for (int i = 0; i < more; i++) {
        await f.db.into(f.db.categories).insert(
            CategoriesCompanion.insert(categoryPk: Value("more$i"), name: "More $i", order: 6 + i));
      }
      await gemini.install(on: on);
    });
    gemini.answers["New tyres"] = ("Car › Service", 0.93);
    return f;
  }

  Future<void> openForm(WidgetTester tester, {double textScale = 1, double height = 1600}) => pumpAndPush(
        tester,
        AddTransactionPage(
          routesToPopAfterDelete: RoutesToPopAfterDelete.None,
          startInitialAddTransactionSequence: false,
        ),
        textScale: textScale,
        size: Size(360, height),
      );

  Finder titleField() => find.descendant(of: find.byType(TitleInput), matching: find.byType(TextField));

  // Types a title into the form and leaves the field.
  Future<void> typeTitle(WidgetTester tester, String title) async {
    await tester.enterText(titleField(), title);
    await settleLong(tester, rounds: 4);
    FocusManager.instance.primaryFocus?.unfocus();
    await settleLong(tester);
  }

  Future<List<Transaction>> transactions(WidgetTester tester, MatchingFixture f) =>
      dbWork(tester, () => f.db.select(f.db.transactions).get());

  for (double scale in [1.0, 1.5]) {
    testWidgets('the form takes a sure suggestion, and nothing below it moves, at text scale $scale', (tester) async {
      await tester.runAsync(loadAppFonts);
      await open(tester);
      gemini.hold = Completer();
      await openForm(tester, textScale: scale);
      await typeTitle(tester, "New tyres");
      expect(gemini.asked, hasLength(1));
      expect(find.byType(SuggestedHeaderIcon), findsNothing);
      double before = tester.getTopLeft(titleField()).dy;

      gemini.hold!.complete();
      await settleLong(tester);
      expect(find.byType(SuggestedHeaderIcon), findsOneWidget);
      expect(find.text("Car › Service"), findsOneWidget);
      expect(find.text("Enter Amount"), findsOneWidget);
      expect(tester.getTopLeft(titleField()).dy, before);
      expect(find.byType(SelectSubcategoryChips), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('saving takes the suggestion, and the same title is known afterwards', (tester) async {
    MatchingFixture f = await open(tester);
    await pumpAndPush(
      tester,
      AddTransactionPage(
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        startInitialAddTransactionSequence: false,
        selectedAmount: -640,
      ),
      size: const Size(360, 1600),
    );
    await typeTitle(tester, "New tyres");
    expect(gemini.questions.single, contains('"New tyres" of about 600 RON'));
    await tapKey(tester, "save-transaction");
    Transaction saved = (await transactions(tester, f)).single;
    expect((saved.categoryFk, saved.subCategoryFk, saved.income), ("car", "service", false));
    SentCategoryRequest sent = (await dbWork(tester, categoryRequestStore.all)).single;
    expect(sent.titles.single.saved, isNull);

    await openForm(tester);
    await typeTitle(tester, "new  Tyres".replaceAll("  ", " "));
    expect(find.text("Car › Service"), findsOneWidget);
    expect(find.byType(SuggestedHeaderIcon), findsNothing, reason: "the user's own choice needs no ring");
    expect(gemini.asked, hasLength(1));
  });

  testWidgets('a tap at the moment when the suggestion arrives saves nothing', (tester) async {
    MatchingFixture f = await open(tester);
    gemini.hold = Completer();
    await pumpAndPush(
      tester,
      AddTransactionPage(
        routesToPopAfterDelete: RoutesToPopAfterDelete.None,
        startInitialAddTransactionSequence: false,
        selectedAmount: -640,
      ),
      size: const Size(360, 1600),
    );
    await typeTitle(tester, "New tyres");
    Offset button = tester.getCenter(find.text("Select Category"));
    Finder save = find.byKey(const ValueKey("save-transaction"));
    expect(save, findsNothing);
    gemini.hold!.complete();
    while (save.evaluate().isEmpty) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(tester.getRect(save).contains(button), isTrue, reason: "both buttons stand in the same place");
    await tester.tapAt(button);
    await settleLong(tester);
    expect(await transactions(tester, f), isEmpty);
    expect(find.byType(SuggestedHeaderIcon), findsOneWidget);

    await tapKey(tester, "save-transaction");
    expect((await transactions(tester, f)).single.categoryFk, "car");
  });

  testWidgets('another title drops the suggestion, and a picked category stays', (tester) async {
    MatchingFixture f = await open(tester);
    gemini.answers["Sushi"] = ("Food", 0.9);
    await openForm(tester);
    await typeTitle(tester, "New tyres");
    expect(find.byType(SuggestedHeaderIcon), findsOneWidget);
    await tester.enterText(titleField(), "Sushi");
    await settleLong(tester, rounds: 4);
    expect(find.byType(SuggestedHeaderIcon), findsNothing);
    expect(find.text("Select Category"), findsOneWidget);
    FocusManager.instance.primaryFocus?.unfocus();
    await settleLong(tester);
    expect(tester.widget<SuggestedHeaderIcon>(find.byType(SuggestedHeaderIcon)).suggestion.option.name, "Food");

    // The user knows better.
    await tester.tap(find.byType(SuggestedHeaderIcon));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("category-suggestion")), findsOneWidget);
    await tester.tap(categoryInPicker("transport"));
    await settleLong(tester);
    expect(find.byType(SuggestedHeaderIcon), findsNothing);
    expect(find.text("Transport"), findsOneWidget);
    await typeTitle(tester, "New tyres");
    expect(find.text("Transport"), findsOneWidget);
    expect(gemini.asked, hasLength(2), reason: "with a picked category there is nothing to ask");
    expect(await transactions(tester, f), isEmpty);
  });

  testWidgets('an answer that is not sure stays out of the header, and is offered in the grid', (tester) async {
    await open(tester);
    gemini.answers["New tyres"] = ("Car › Service", 0.55);
    await openForm(tester);
    await typeTitle(tester, "New tyres");
    expect(find.byType(SuggestedHeaderIcon), findsNothing);
    await tester.tap(find.text("Select Category"));
    await settleLong(tester);
    await tester.tap(find.byKey(const ValueKey("category-suggestion")));
    await settleLong(tester);
    expect(find.byType(SelectCategory), findsNothing);
    expect(find.byType(SelectSubcategoryChips), findsOneWidget, reason: "the row of subcategories follows a pick");
    expect(find.byType(SuggestedHeaderIcon), findsNothing);
    expect(gemini.asked, hasLength(1));
  });

  testWidgets('an answer that comes while the grid is open goes to the grid, and to the header when it closes',
      (tester) async {
    await open(tester);
    gemini.hold = Completer();
    await openForm(tester);
    await tester.enterText(titleField(), "New tyres");
    await settleLong(tester, rounds: 4);
    await tester.tap(find.text("Select Category"));
    await settleLong(tester);
    expect(find.byKey(const ValueKey("category-suggestion-waiting")), findsOneWidget);
    gemini.hold!.complete();
    await settleLong(tester);
    expect(find.byKey(const ValueKey("category-suggestion")), findsOneWidget);
    expect(find.byType(SuggestedHeaderIcon), findsNothing);
    Navigator.of(tester.element(find.byType(SelectCategory))).pop();
    await settleLong(tester);
    expect(find.byType(SuggestedHeaderIcon), findsOneWidget);
  });

  // At 1.3, the names of the other categories are already higher than their cells.
  for (double scale in [1.0, 1.2]) {
    testWidgets('nothing in the grid moves when the suggestion arrives or stays away, at text scale $scale',
        (tester) async {
      await tester.runAsync(loadAppFonts);
      // With the four categories of the fixture and three more, the "+" fills the second row.
      await open(tester, more: 2);
      gemini.hold = Completer();
      await openForm(tester, textScale: scale, height: 760);
      await tester.enterText(titleField(), "New tyres");
      await settleLong(tester, rounds: 4);
      await tester.tap(find.text("Select Category"));
      await settleLong(tester);
      Rect place = tester.getRect(find.byKey(const ValueKey("category-suggestion-waiting")));
      Offset food = tester.getTopLeft(categoryInPicker("food"));
      Rect plus = tester.getRect(find.descendant(of: find.byType(SelectCategory), matching: find.byIcon(Icons.add_rounded)));
      expect(plus.top, greaterThan(place.bottom), reason: "the + moves to a row of its own");
      expect(plus.bottom, lessThanOrEqualTo(760));

      gemini.hold!.complete();
      await settleLong(tester);
      expect(tester.getTopLeft(categoryInPicker("food")), food);
      Rect tile = tester.getRect(find.byKey(const ValueKey("category-suggestion")));
      expect(tile.left, greaterThanOrEqualTo(0));
      expect(tile.right, lessThanOrEqualTo(360));
      Finder nameOf(String line) =>
          find.descendant(of: find.byKey(const ValueKey("category-suggestion")), matching: find.text(line));
      expect(tester.getRect(nameOf("Car ›")).top, greaterThanOrEqualTo(place.bottom));
      expect(tester.getRect(nameOf("Service")).bottom, lessThanOrEqualTo(760));
      Rect plusAfter =
          tester.getRect(find.descendant(of: find.byType(SelectCategory), matching: find.byIcon(Icons.add_rounded)));
      expect(plusAfter, plus);
      expect(tester.takeException(), isNull);
    });
  }

  for (double scale in [1.0, 1.5]) {
    testWidgets('the name of a suggestion in the last row stays on the sheet, at text scale $scale', (tester) async {
      await tester.runAsync(loadAppFonts);
      await open(tester);
      await openForm(tester, textScale: scale, height: 760);
      await typeTitle(tester, "New tyres");
      await tester.tap(find.byType(SuggestedHeaderIcon));
      await settleLong(tester);
      Finder tile = find.byKey(const ValueKey("category-suggestion"));
      Rect name = tester.getRect(find.descendant(of: tile, matching: find.text("Service")));
      expect(name.bottom, lessThanOrEqualTo(760));
      expect(name.width, greaterThan(20));
      // At this size, the names of the other categories are higher than their cells.
      tester.takeException();
    });
  }

  testWidgets('without a suggestion, the + goes back and the categories stay', (tester) async {
    await open(tester, more: 2);
    gemini.answers.clear();
    gemini.hold = Completer();
    await openForm(tester, height: 760);
    await tester.enterText(titleField(), "New tyres");
    await settleLong(tester, rounds: 4);
    await tester.tap(find.text("Select Category"));
    await settleLong(tester);
    Rect place = tester.getRect(find.byKey(const ValueKey("category-suggestion-waiting")));
    Offset food = tester.getTopLeft(categoryInPicker("food"));
    gemini.hold!.complete();
    await settleLong(tester);
    expect(find.byKey(const ValueKey("category-suggestion-waiting")), findsNothing);
    expect(tester.getTopLeft(categoryInPicker("food")), food);
    Rect plus = tester.getRect(find.descendant(of: find.byType(SelectCategory), matching: find.byIcon(Icons.add_rounded)));
    expect(place.contains(plus.center), isTrue);
  });

  testWidgets('a list of income categories has no suggestion of an expense', (tester) async {
    await open(tester);
    await pumpAndPush(
      tester,
      AddTransactionPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      size: const Size(360, 1600),
    );
    await tester.enterText(find.byType(TextField).last, "New tyres");
    await settleLong(tester, rounds: 4);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settleLong(tester);
    expect(gemini.asked, isEmpty, reason: "the amount comes first, and helps");
    await tester.tap(find.text("6").last);
    await tester.tap(find.text("4").last);
    await tester.tap(find.text("0").last);
    await settleLong(tester, rounds: 2);
    await tester.tap(find.text("Select Category").last);
    await settleLong(tester);
    expect(gemini.questions.single, contains('"New tyres" of about 600 RON'));
    expect(find.byKey(const ValueKey("category-suggestion")), findsOneWidget);
    await tester.tap(find.text("Income").last);
    await settleLong(tester);
    expect(find.byKey(const ValueKey("category-suggestion")), findsNothing);
    await tester.tap(find.text("Expense").last);
    await settleLong(tester);
    expect(find.byKey(const ValueKey("category-suggestion")), findsOneWidget);
  });

  testWidgets('a grid that is longer than the screen opens at its end', (tester) async {
    await tester.runAsync(loadAppFonts);
    await open(tester, more: 36);
    await openForm(tester, height: 760);
    await typeTitle(tester, "New tyres");
    await tester.tap(find.byType(SuggestedHeaderIcon));
    await settleLong(tester);
    Rect tile = tester.getRect(find.byKey(const ValueKey("category-suggestion")));
    expect(tile.top, greaterThan(0));
    expect(tile.bottom, lessThanOrEqualTo(760));
  });

  testWidgets('an amount asks again while the header is empty', (tester) async {
    await open(tester);
    gemini.answers["New tyres"] = ("Car", 0.5);
    await openForm(tester);
    await typeTitle(tester, "New tyres");
    expect(find.byType(SuggestedHeaderIcon), findsNothing);
    gemini.answers["New tyres"] = ("Car › Service", 0.75);
    await tester.tap(find.byKey(const ValueKey("transaction-amount")));
    await settleLong(tester);
    await tester.tap(find.text("6").last);
    await tester.tap(find.text("0").last);
    await settleLong(tester, rounds: 2);
    expect(gemini.asked, hasLength(1), reason: "nothing goes out while the user types the amount");
    await tester.tap(find.text("Set Amount").last);
    await settleLong(tester);
    expect(gemini.questions.last, contains("of about 60 RON"));
    expect(tester.widget<SuggestedHeaderIcon>(find.byType(SuggestedHeaderIcon)).suggestion.option.name, "Car › Service");
  });

  testWidgets('saving after the last step is off by default, and the form opens', (tester) async {
    MatchingFixture f = await open(tester, on: false);
    await pumpAndPush(
      tester,
      AddTransactionPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      size: const Size(360, 1600),
    );
    await tester.enterText(find.byType(TextField).last, "Lunch");
    await settleLong(tester, rounds: 4);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settleLong(tester);
    await tester.tap(categoryInPicker("food"));
    await settleLong(tester);
    await tester.tap(find.text("5").last);
    await settleLong(tester, rounds: 2);
    await tester.tap(find.text("Done").last);
    await settleLong(tester);
    expect(await transactions(tester, f), isEmpty);
    expect(find.byKey(const ValueKey("save-transaction")), findsOneWidget);
  });

  testWidgets('closing the title step leaves the form with a suggestion', (tester) async {
    await open(tester);
    await pumpAndPush(
      tester,
      AddTransactionPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None),
      size: const Size(360, 1600),
    );
    await tester.enterText(find.byType(TextField).last, "New tyres");
    await settleLong(tester, rounds: 4);
    Navigator.of(tester.element(find.byType(SelectTitle))).pop();
    await settleLong(tester);
    expect(find.byType(SuggestedHeaderIcon), findsOneWidget);
  });

  testWidgets('the steps stop at the form when the category is only suggested', (tester) async {
    MatchingFixture f = await open(tester);
    appStateSettings[promptCategory] = false;
    appStateSettings["addTransactionAfterPrompts"] = true;
    await pumpAndPush(
      tester,
      AddTransactionPage(routesToPopAfterDelete: RoutesToPopAfterDelete.None, selectedAmount: -640),
      size: const Size(360, 1600),
    );
    await tester.enterText(find.byType(TextField).last, "New tyres");
    await settleLong(tester, rounds: 4);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settleLong(tester);
    // The amount step comes next, with the amount in it.
    await tester.tap(find.text("Add Transaction").last);
    await settleLong(tester);
    expect(await transactions(tester, f), isEmpty);
    expect(find.byType(SuggestedHeaderIcon), findsOneWidget);
    expect(find.byType(AddTransactionPage), findsOneWidget);
  });

  testWidgets('with less motion, the ring stands still', (tester) async {
    await pumpAndPush(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: const Center(child: SuggestionRing(borderRadius: 10, child: SizedBox(width: 50, height: 50))),
        ),
      ),
    );
    expect(tester.hasRunningAnimations, isFalse);
  });

  group('the settings', () {
    for (double scale in [1.0, 1.5]) {
      testWidgets('the switch asks for consent, and says what is sent, at text scale $scale', (tester) async {
        await tester.runAsync(loadAppFonts);
        await open(tester, on: false);
        await setAiFeature(AiFeature.categorySuggestions, false);
        await pumpAndPush(tester, const AiSettingsPage(), textScale: scale, size: const Size(360, 2600));
        expect(categorySuggestionsAllowed, isFalse);
        await tapKey(tester, "ai-feature-categorySuggestions");
        expect(find.textContaining("without asking each time"), findsOneWidget);
        expect(find.textContaining("Google may use what you send"), findsOneWidget);
        expect(find.byKey(const ValueKey("category-consent-steps")), findsOneWidget);
        await tapKey(tester, "category-consent-later");
        expect(categorySuggestionsAllowed, isFalse);
        expect(enabledPrompts(appStateSettings), defaultEnabledPrompts);

        await tapKey(tester, "ai-feature-categorySuggestions");
        await tapKey(tester, "category-consent-agree");
        expect(categorySuggestionsAllowed, isTrue);
        expect(find.byKey(const ValueKey("ai-consent-gemini-categorySuggestion")), findsOneWidget);
        expect(gemini.asked, isEmpty);
        expect(enabledPrompts(appStateSettings), amountFirstPrompts);

        // Withdrawing the consent turns the switch off.
        await tester.tap(find.descendant(
            of: find.byKey(const ValueKey("ai-consent-gemini-categorySuggestion")), matching: find.text("Withdraw")));
        await settleLong(tester);
        expect(categorySuggestionsAllowed, isFalse);
        expect(isAiFeatureOn(AiFeature.categorySuggestions), isFalse);
        expect(enabledPrompts(appStateSettings), defaultEnabledPrompts);
        expect(tester.takeException(), isNull);
      });
    }

    for (double scale in [1.0, 1.5]) {
      testWidgets('a pause says until when and why, and ends with Resume, at text scale $scale', (tester) async {
        await tester.runAsync(loadAppFonts);
        await open(tester);
        DateTime now = DateTime.now();
        categoryRequestLimits = CategoryRequestLimits(now: () => now);
        await categoryRequestLimits.failed(
            defaultDecisionModel, const AiException(AiErrorKind.unavailable, statusCode: 503));
        await pumpAndPush(tester, const AiSettingsPage(), textScale: scale, size: const Size(360, 2600));
        Finder card = find.byKey(const ValueKey("category-pause"));
        expect(card, findsOneWidget);
        expect(find.textContaining("Paused until "), findsOneWidget);
        expect(find.text("Gemini is busy or down."), findsOneWidget);
        expect(tester.getRect(card).right, lessThanOrEqualTo(360));
        expect(tester.takeException(), isNull);
        expect(categoryRequestLimits.mayAsk(defaultDecisionModel), isFalse, reason: "opening the page ends no pause");

        await tester.tap(find.text("Resume"));
        await settleLong(tester);
        expect(card, findsNothing);
        expect(categoryRequestLimits.mayAsk(defaultDecisionModel), isTrue);
      });
    }

    testWidgets('the card goes when the pause is over', (tester) async {
      await open(tester);
      DateTime now = DateTime.now();
      categoryRequestLimits = CategoryRequestLimits(now: () => now);
      await categoryRequestLimits.failed(defaultDecisionModel, const AiException(AiErrorKind.unavailable));
      await pumpAndPush(tester, const AiSettingsPage(), size: const Size(360, 2600));
      Finder card = find.byKey(const ValueKey("category-pause"));
      expect(card, findsOneWidget);
      now = now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(minutes: 3));
      await settleLong(tester);
      expect(card, findsNothing);
    });

    testWidgets('the pause for a refused key has no end', (tester) async {
      await open(tester);
      await categoryRequestLimits.failed(defaultDecisionModel, const AiException(AiErrorKind.keyRejected));
      await pumpAndPush(tester, const AiSettingsPage(), size: const Size(360, 2600));
      expect(find.text("Paused"), findsOneWidget);
      expect(find.text("Gemini refused your key."), findsOneWidget);
    });

    testWidgets('the example shows a whole request and sends nothing', (tester) async {
      MatchingFixture f = await open(tester, on: false);
      await dbWork(tester, () => f.cashcaval("a", "Corner Shop", -23, daysAgo(2)));
      await pumpAndPush(tester, const AiSettingsPage(), size: const Size(360, 2600));
      await tapKey(tester, "ai-feature-categorySuggestions");
      await tapKey(tester, "category-consent-example");
      expect(find.byType(PromptPreviewPage), findsOneWidget);
      expect(find.textContaining('"Corner Shop" of about 20 RON'), findsOneWidget);
      expect(find.textContaining("Car › Service"), findsOneWidget);
      expect(gemini.asked, isEmpty);
    });
  });

  for (double scale in [1.0, 1.5]) {
    testWidgets('the list of sent requests shows the answers and what the user picked, at text scale $scale',
        (tester) async {
      await tester.runAsync(loadAppFonts);
      await open(tester);
      await dbWork(tester, () async {
        SentCategoryRequest a = await categoryRequestStore.add(categoryRequestAbout("Trail shoes"), ["Trail shoes"]);
        a.titles.single
          ..answered = true
          ..category = (pk: "food", name: "Food")
          ..certainty = 0.54
          ..saved = "Transport";
        SentCategoryRequest b = await categoryRequestStore.add(categoryRequestAbout("Transfer 73918"), ["Transfer 73918"]);
        b.titles.single.answered = true;
        await categoryRequestStore.add(categoryRequestAbout("Phone case"), ["Phone case"]);
      });
      await pumpAndPush(tester, const CategoryRequestsPage(), textScale: scale, size: const Size(360, 900));
      expect(find.text("Trail shoes"), findsOneWidget);
      expect(find.text("54%"), findsOneWidget);
      expect(find.text("You picked Transport"), findsOneWidget);
      expect(find.text("No suggestion"), findsOneWidget);
      expect(find.text("No answer"), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text("Trail shoes"));
      await settleLong(tester);
      expect(find.byType(PromptPreviewPage), findsOneWidget);
      expect(find.textContaining('Which category does "Trail shoes" belong to?'), findsOneWidget);
      Navigator.of(tester.element(find.byType(PromptPreviewPage))).pop();
      await settleLong(tester);
      await dbWork(tester, categoryRequestStore.clear);
      await settleLong(tester);
      expect(find.text("No requests in the last 30 days"), findsOneWidget);
    });
  }

  test('a purpose of its own asks for consent', () {
    expect(aiPurposeName(AiPurpose.categorySuggestion), isNotEmpty);
  });
}
