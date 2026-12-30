import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiErrorLog.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categoryRequestLimits.dart';
import 'package:budget/struct/ai/categoryRequestStore.dart';
import 'package:budget/struct/ai/categorySuggester.dart';
import 'package:budget/struct/ai/geminiClient.dart';
import 'package:budget/struct/ai/openRouterClient.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/aiSuggestionStore.dart' show MemorySuggestionStorage;
import 'package:budget/struct/settings.dart' show appStateSettings;
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/category_answers.dart';
import 'helpers/matching_fixture.dart';
import 'helpers/settle_io.dart';
import 'helpers/statement_harness.dart' show setUpStatementTests;

// When Cashcaval asks for a category by itself, what it sends and what it does with the answer
// (docs/features/ai-categories.md §5). Data is invented, and a fake client stands in for Gemini.

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(setUpStatementTests);

  late MatchingFixture f;
  late CategoryAnswers gemini;

  Future<void> category(String pk, String name, {String? main, bool archived = false, bool income = false}) =>
      f.db.into(f.db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(pk),
          name: name,
          order: 5,
          mainCategoryPk: Value(main),
          archived: Value(archived),
          income: Value(income)));

  setUp(() async {
    await global.sharedPreferences.clear();
    f = MatchingFixture();
    await f.setUp();
    await category("car", "Car");
    await category("service", "Service", main: "car");
    gemini = CategoryAnswers();
    await gemini.install();
    gemini.answers["New tyres"] = ("Car › Service", 0.93);
  });

  tearDown(() => f.tearDown());

  // Asks about a title and returns the suggester once it has its answer.
  Future<CategorySuggester> suggested(CategoryAsk ask) async {
    CategorySuggester suggester = CategorySuggester()..ask(ask);
    addTearDown(suggester.dispose);
    await waitUntil(() => !suggester.waiting);
    return suggester;
  }

  int day = 0;
  Future<void> spent(String title, String category, {double amount = -20, int times = 1, String wallet = "card"}) async {
    for (int i = 0; i < times; i++) {
      await f.cashcaval("t${day++}", title, amount, DateTime(2026, 1, 1).add(Duration(days: day)),
          category: category, wallet: wallet);
    }
  }

  group('what is sent', () {
    test('every category that is not archived, and never Balance Correction', () async {
      await category("old", "Old", archived: true);
      await category("oldSub", "Old part", main: "car", archived: true);
      await suggested(const CategoryAsk(title: "New tyres"));
      expect(gemini.lastOptions.values.toList()..removeLast(),
          unorderedEquals(["Food", "Fees", "Transport", "Car", "Car › Service"]));
      expect(gemini.questions.single, startsWith('Which category does this person put the transaction "New tyres" in?'));
    });

    test('only the categories of a direction that is known', () async {
      await category("pay", "Salary", income: true);
      await suggested(const CategoryAsk(title: "New tyres", income: true));
      expect(gemini.lastOptions.values.toList()..removeLast(), ["Salary"]);
    });

    test('the amount with one digit', () {
      expect([640.0, 0.37, 95.0, 1.0, 1499.0, 38.2].map(roundToOneDigit), [600, 0.4, 100, 1, 1000, 40]);
      expect(const CategoryAsk(title: "a", amount: -640).roundedAmount, 600);
      expect(const CategoryAsk(title: "a", amount: 0).roundedAmount, isNull);
    });

    test('long numbers are replaced, and the list shows the title as it was sent', () async {
      await suggested(const CategoryAsk(title: "Transfer 48210077", amount: -38, currency: "ron"));
      expect(gemini.questions.single, isNot(contains("48210077")));
      expect(gemini.questions.single, contains(RegExp(r'"Transfer \d{8}" of about 40 RON')));
      SentCategoryRequest sent = (await categoryRequestStore.all()).single;
      expect(gemini.questions.single, contains(sent.titles.single.title));
    });

    test('similar titles, the nearest amounts and the last transactions, each with its category', () async {
      await spent("Tyre Shop", "service", amount: -900);
      await spent("Harbor Tyres", "service", amount: -150, times: 2);
      await spent("Rent", "fees", amount: -650);
      await spent("Bakery", "food", amount: -9);
      await spent("Hostel", "transport", amount: -640, wallet: "euro");
      for (String title in ["One", "Two", "Three", "Four", "Five"]) {
        await spent(title, "food", amount: -5);
      }
      await suggested(const CategoryAsk(title: "New tyres", amount: -640, currency: "ron"));
      String question = gemini.questions.single;
      List<String> parts = question.split(". ");
      expect(parts.first + ".",
          'Which category does this person put the transaction "New tyres" of about 600 RON in? '
          'Past transactions with the nearest amounts: "Rent" of about 700 RON in Fees; '
          '"Tyre Shop" of about 900 RON in Car › Service; "Harbor Tyres" of about 200 RON in Car › Service.');
      expect(question, contains('Past transactions with similar words: "Harbor Tyres" in Car › Service'));
      expect(
          question,
          endsWith('The last transactions before it: "Five" in Food; "Four" in Food; "Three" in Food; '
              '"Two" in Food; "One" in Food.'));
      expect(question, isNot(contains("640")), reason: "exact amounts stay here, and other currencies don't count");
    });

    test('nothing about the past for a first transaction, and no amounts without one', () async {
      await suggested(const CategoryAsk(title: "New tyres"));
      expect(gemini.questions.single, endsWith("in?"));
      await spent("Bakery", "food", amount: -9);
      await suggested(const CategoryAsk(title: "New tyres"));
      expect(gemini.questions.last,
          endsWith('in? The last transactions before it: "Bakery" in Food.'));
    });

    test('no title with the name of somebody, no archived category and nothing planned', () async {
      await f.db.into(f.db.people).insert(PeopleCompanion.insert(name: "Ioana Marin", order: 0));
      await category("old", "Old", archived: true);
      await spent("Tyres for Ioana", "car", amount: -640);
      await spent("Old tyres", "old", amount: -640);
      await f.cashcaval("later", "Tyres next year", -640, DateTime.now().add(const Duration(days: 40)));
      await suggested(const CategoryAsk(title: "New tyres"));
      expect(gemini.questions.single, isNot(contains("Ioana")));
      expect(gemini.questions.single, isNot(contains("Old tyres")));
      expect(gemini.questions.single, isNot(contains("The last transactions")));
    });

    test('models that take only yes/no questions get one for each category', () async {
      CategoryKnowledge known = await CategoryPast(f.db).about(const CategoryAsk(title: "New tyres"));
      CategoryQuestions questions = CategoryQuestions([(const CategoryAsk(title: "New tyres"), known)],
          model: "openrouter:respan/span-01-lite:free", choices: false);
      expect(questions.request.questions, hasLength(5));
      expect(questions.request.questions!.every((q) => q.options == null), isTrue);
      String service = questions.request.questions!.singleWhere((q) => q.text.contains("Car › Service")).id;
      LikelyCategory? likely = questions.read(AiDecisions(text: "", yes: {service: 0.8})).single;
      expect((likely!.option.name, likely.certainty), ("Car › Service", 0.8));
    });
  });

  group('when nothing is sent', () {
    test('without the switch or the consent, and for another provider', () async {
      await setCategorySuggestions(false);
      CategorySuggester suggester = CategorySuggester()..ask(const CategoryAsk(title: "New tyres"));
      expect(suggester.hasPlace, isFalse);
      // The switch alone is not enough.
      await setAiFeature(AiFeature.categorySuggestions, true);
      suggester.ask(const CategoryAsk(title: "New tyres"));
      expect(suggester.hasPlace, isFalse);
      await setCategorySuggestions(true, provider: AiProvider.openRouter);
      suggester.ask(const CategoryAsk(title: "New tyres"));
      expect(suggester.hasPlace, isFalse);
      suggester.dispose();
      expect(gemini.asked, isEmpty);
    });

    test('for a title that says nothing', () async {
      for (String title in ["", "  ", "ab", "12345", "7-11"]) {
        expect((await suggested(CategoryAsk(title: title))).suggestion, isNull);
      }
      expect(gemini.asked, isEmpty);
    });

    test('for a title that is known, which gives its usual category', () async {
      await f.db.into(f.db.transactions).insert(TransactionsCompanion.insert(
          name: "Cafenea Lină", amount: -12, note: "", categoryFk: "car", subCategoryFk: const Value("service")));
      await spent("Cafenea Lină", "fees");
      await f.db.into(f.db.transactions).insert(TransactionsCompanion.insert(
          name: "cafenea lina", amount: -12, note: "", categoryFk: "car", subCategoryFk: const Value("service")));
      CategorySuggestion found = (await suggested(const CategoryAsk(title: " Cafenea lină"))).suggestion!;
      expect((found.option.name, found.known, found.sure), ("Car › Service", true, true));
      expect(gemini.asked, isEmpty);
    });

    test('for a title with an associated category', () async {
      await f.db.into(f.db.associatedTitles).insert(AssociatedTitlesCompanion.insert(
          title: "Harbor Tyres", categoryFk: "transport", order: 0));
      CategorySuggestion found = (await suggested(const CategoryAsk(title: "harbor tyres"))).suggestion!;
      expect((found.option.name, found.known), ("Transport", true));
      expect(gemini.asked, isEmpty);
    });

    test('for a name from People, and for a deposit', () async {
      await f.db.into(f.db.people).insert(PeopleCompanion.insert(name: "Ioana Marin", order: 0));
      expect((await suggested(const CategoryAsk(title: "Ioana"))).suggestion, isNull);
      expect((await suggested(const CategoryAsk(title: "SGR"))).suggestion, isNull);
      expect(gemini.asked, isEmpty);
      await suggested(const CategoryAsk(title: "Lunch with Ioana"));
      expect(gemini.asked, hasLength(1));
    });
  });

  group('the answer', () {
    test('counts by its certainty', () async {
      gemini.answers.addAll({
        "Winter tyres": ("Car › Service", 0.55),
        "Something": ("Car › Service", 0.2),
      });
      CategorySuggestion sure = (await suggested(const CategoryAsk(title: "New tyres"))).suggestion!;
      expect((sure.option.name, sure.sure, sure.known), ("Car › Service", true, false));
      CategorySuggestion unsure = (await suggested(const CategoryAsk(title: "Winter tyres"))).suggestion!;
      expect(unsure.sure, isFalse);
      expect((await suggested(const CategoryAsk(title: "Something"))).suggestion, isNull);
      expect((await suggested(const CategoryAsk(title: "Unknown thing"))).suggestion, isNull);
      List<SentCategoryRequest> sent = await categoryRequestStore.all();
      expect([for (SentCategoryRequest r in sent) r.titles.single.category?.name],
          [null, "Car › Service", "Car › Service", "Car › Service"]);
    });

    test('is asked for once for a title, and kept for the next time', () async {
      CategorySuggester suggester = await suggested(const CategoryAsk(title: "New tyres"));
      suggester.ask(const CategoryAsk(title: "new tyres "));
      expect(suggester.suggestion, isNotNull);
      expect((await suggested(const CategoryAsk(title: "New tyres"))).suggestion, isNotNull);
      expect(gemini.asked, hasLength(1));
      expect(await categoryRequestStore.all(), hasLength(1));
    });

    test('is dropped when it comes for an earlier title', () async {
      gemini.hold = Completer();
      gemini.answers["Sushi"] = ("Food", 0.9);
      CategorySuggester suggester = CategorySuggester()..ask(const CategoryAsk(title: "New tyres"));
      addTearDown(suggester.dispose);
      await waitUntil(() => gemini.asked.length == 1);
      suggester.ask(const CategoryAsk(title: "Sushi"));
      expect(suggester.waiting, isTrue);
      gemini.hold!.complete();
      gemini.hold = null;
      await waitUntil(() => !suggester.waiting);
      expect(suggester.suggestion!.option.name, "Food");
      expect((await categoryRequestStore.all()).last.titles.single.answered, isFalse);
    });

    test('of several rows comes from one request, and one that is closed leaves the others', () async {
      await spent("FreshMart", "food");
      gemini.answers["Sushi"] = ("Food", 0.9);
      gemini.hold = Completer();
      List<CategorySuggester> rows = CategorySuggester.together(const [
        CategoryAsk(title: "New tyres"),
        CategoryAsk(title: "FreshMart"),
        CategoryAsk(title: "Sushi"),
      ]);
      await waitUntil(() => gemini.asked.isNotEmpty);
      rows[0].stop();
      gemini.hold!.complete();
      await waitUntil(() => rows.every((row) => !row.waiting));
      expect(rows[0].suggestion, isNull);
      expect(rows[1].suggestion!.known, isTrue);
      expect(rows[2].suggestion!.option.name, "Food");
      expect(gemini.asked, hasLength(1));
      expect(gemini.questions, hasLength(2));
      for (CategorySuggester row in rows) {
        row.dispose();
      }
    });

    test('is asked for again when the amount is known and it was not sure', () async {
      gemini.answers["New tyres"] = ("Car", 0.5);
      CategorySuggester suggester = await suggested(const CategoryAsk(title: "New tyres"));
      expect(suggester.suggestion!.sure, isFalse);
      gemini.answers["New tyres"] = ("Car › Service", 0.9);
      suggester.ask(const CategoryAsk(title: "New tyres", amount: -640, currency: "ron"));
      await waitUntil(() => !suggester.waiting);
      expect(suggester.suggestion!.option.name, "Car › Service");
      expect(gemini.asked, hasLength(2));
      // A sure answer stays, and so does one that knew the amount.
      suggester.ask(const CategoryAsk(title: "New tyres", amount: -20, currency: "ron"));
      expect(suggester.waiting, isFalse);
      expect(gemini.asked, hasLength(2));
    });

    test('of many lines comes from several requests, and one that was asked before is reused', () async {
      for (int i = 0; i < 23; i++) {
        gemini.answers["Item number $i"] = ("Food", 0.9);
      }
      List<CategorySuggester> lines = CategorySuggester.together([
        for (int i = 0; i < 23; i++) CategoryAsk(title: "Item number $i", amount: -5, currency: "ron", income: false),
      ]);
      await waitUntil(() => lines.every((line) => !line.waiting));
      expect(lines.every((line) => line.suggestion!.option.name == "Food"), isTrue);
      expect([for (Map<String, dynamic> body in gemini.asked) (body["questions"] as Map).length], [10, 10, 3]);
      CategorySuggester one =
          await suggested(const CategoryAsk(title: "Item number 14", amount: -5, currency: "ron", income: false));
      expect(one.suggestion!.option.name, "Food");
      expect(gemini.asked, hasLength(3));
      for (CategorySuggester line in lines) {
        line.dispose();
      }
    });

    test('that the user corrects is noted', () async {
      CategorySuggestion found = (await suggested(const CategoryAsk(title: "New tyres"))).suggestion!;
      TransactionCategory food = (await f.db.getCategoryInstanceOrNull("food"))!;
      await noteSavedCategory(found, main: found.option.main, sub: found.option.sub);
      expect((await categoryRequestStore.all()).single.titles.single.saved, isNull);
      await noteSavedCategory(found, main: food);
      expect((await categoryRequestStore.all()).single.titles.single.saved, "Food");
    });
  });

  group('when something goes wrong', () {
    test('there is no suggestion, no other try and no exception', () async {
      DateTime now = DateTime.utc(2026, 12, 29, 12);
      categoryRequestLimits = CategoryRequestLimits(now: () => now);
      gemini
        ..failsWith = 503
        ..failure = "overloaded";
      expect((await suggested(const CategoryAsk(title: "New tyres"))).suggestion, isNull);
      expect(gemini.asked, hasLength(1));
      expect((await categoryRequestStore.all()).single.titles.single.answered, isFalse);
      gemini.failsWith = null;
      expect((await suggested(const CategoryAsk(title: "Winter tyres"))).suggestion, isNull);
      expect(gemini.asked, hasLength(1), reason: "a busy model gets no title for two minutes");
      now = now.add(const Duration(minutes: 2));
      expect((await suggested(const CategoryAsk(title: "New tyres"))).suggestion, isNotNull);
    });

    test('the list of errors in the AI settings has it', () async {
      aiErrorLog = AiErrorLog(storage: MemorySuggestionStorage());
      gemini
        ..failsWith = 503
        ..failure = "overloaded";
      await suggested(const CategoryAsk(title: "New tyres"));
      LoggedAiError logged = (await aiErrorLog.all()).single;
      expect((logged.purpose, logged.kind, logged.statusCode, logged.tries),
          (AiPurpose.categorySuggestion, AiErrorKind.unavailable, 503, 1));
      expect(logged.detail, "overloaded");
    });

    test('a refused key pauses until the user ends the pause', () async {
      gemini
        ..failsWith = 403
        ..failure = "no";
      await suggested(const CategoryAsk(title: "New tyres"));
      await suggested(const CategoryAsk(title: "Winter tyres"));
      expect(gemini.asked, hasLength(1));
      expect(categoryRequestLimits.pauseOf(defaultDecisionModel), (reason: CategoryPause.key, until: null));
      await categoryRequestLimits.resume(defaultDecisionModel);
      gemini.failsWith = null;
      expect((await suggested(const CategoryAsk(title: "New tyres"))).suggestion, isNotNull);
    });
  });

  group('the steps of the add page', () {
    test('ask for the amount first while the switch is on, for a user who has the steps of the app', () async {
      expect(enabledPrompts(appStateSettings), amountFirstPrompts, reason: "the tests turn the switch on");
      await setCategorySuggestions(true);
      await setCategorySuggestions(false);
      expect(enabledPrompts(appStateSettings), defaultEnabledPrompts);
    });

    test('stay as the user chose them', () async {
      await setCategorySuggestions(false);
      List<String> own = [promptAmount, promptTitle, promptCategory];
      appStateSettings["addTransactionOrder"] = [...own, ...defaultAddTransactionOrder.where((k) => !own.contains(k))];
      expect(categorySuggestionsMoveSteps, isFalse);
      await setCategorySuggestions(true);
      expect(enabledPrompts(appStateSettings), own);
      await setCategorySuggestions(false);
      expect(enabledPrompts(appStateSettings), own);

      // A user who has the amount first anyway keeps it.
      appStateSettings["addTransactionOrder"] = [
        ...amountFirstPrompts,
        ...defaultAddTransactionOrder.where((k) => !amountFirstPrompts.contains(k)),
      ];
      await setCategorySuggestions(true);
      await setCategorySuggestions(false);
      expect(enabledPrompts(appStateSettings), amountFirstPrompts);
    });

    test('wait with the request for an amount that is still to come', () {
      expect(amountComesNext([promptTitle, promptAmount, promptCategory], 0), isTrue);
      expect(amountComesNext([promptTitle, promptAmount, promptCategory], 1), isFalse);
      expect(amountComesNext([promptTitle, promptCategory, promptAmount], 0), isFalse);
      expect(amountComesNext([promptTitle, promptNote, promptAmount], 0), isTrue);
      expect(amountComesNext([promptTitle], 0), isFalse);
    });
  });

  group('the limits', () {
    late DateTime now;
    late CategoryRequestLimits limits;
    setUp(() {
      now = DateTime.utc(2026, 12, 29, 12);
      limits = CategoryRequestLimits(now: () => now);
    });

    test('10 requests in a minute, 300 in a day', () async {
      for (int i = 0; i < categoryRequestsPerMinute; i++) {
        expect(limits.mayAsk(defaultDecisionModel), isTrue);
        await limits.asked(defaultDecisionModel);
      }
      expect(limits.mayAsk(defaultDecisionModel), isFalse);
      now = now.add(const Duration(minutes: 1));
      expect(limits.mayAsk(defaultDecisionModel), isTrue);
      for (int i = 10; i < categoryRequestsPerDay; i++) {
        await limits.asked(defaultDecisionModel);
      }
      now = now.add(const Duration(minutes: 2));
      expect(limits.mayAsk(defaultDecisionModel), isFalse);
      expect(limits.pauseOf(defaultDecisionModel)?.reason, CategoryPause.day);
      // California's midnight is 8 hours after the one of UTC.
      now = DateTime.utc(2026, 12, 30, 7, 59);
      expect(limits.mayAsk(defaultDecisionModel), isFalse);
      now = DateTime.utc(2026, 12, 30, 8);
      expect(limits.mayAsk(defaultDecisionModel), isTrue);
    });

    test('20 in a day for a free model of OpenRouter, whose day starts at midnight in UTC', () async {
      const String span = "openrouter:respan/span-01-lite:free";
      expect(CategoryRequestLimits.perDay(span), 20);
      expect(CategoryRequestLimits.perDay("openrouter:google/gemini-decision-2"), 300);
      for (int i = 0; i < 20; i++) {
        await limits.asked(span);
      }
      now = now.add(const Duration(minutes: 5));
      expect(limits.mayAsk(span), isFalse);
      expect(limits.mayAsk(defaultDecisionModel), isTrue, reason: "each provider counts on its own");
      now = DateTime.utc(2026, 12, 30);
      expect(limits.mayAsk(span), isTrue);
    });

    test('the limits of the provider, and three errors in a row', () async {
      await limits.failed(defaultDecisionModel, const AiException(AiErrorKind.minuteLimit));
      expect(limits.mayAsk(defaultDecisionModel), isFalse);
      expect(limits.pauseOf(defaultDecisionModel)?.reason, CategoryPause.minute);
      now = now.add(const Duration(minutes: 1));
      expect(limits.mayAsk(defaultDecisionModel), isTrue);

      const AiException slow = AiException(AiErrorKind.tooSlow);
      await limits.failed(defaultDecisionModel, slow);
      await limits.failed(defaultDecisionModel, slow);
      await limits.answered(defaultDecisionModel);
      await limits.failed(defaultDecisionModel, slow);
      await limits.failed(defaultDecisionModel, slow);
      expect(limits.mayAsk(defaultDecisionModel), isTrue);
      await limits.failed(defaultDecisionModel, slow);
      expect(limits.mayAsk(defaultDecisionModel), isFalse);
      expect(limits.pauseOf(defaultDecisionModel)?.reason, CategoryPause.errors);
      now = now.add(const Duration(minutes: 10));
      expect(limits.mayAsk(defaultDecisionModel), isTrue);

      await limits.failed(defaultDecisionModel, const AiException(AiErrorKind.quota));
      ActiveCategoryPause? pause = limits.pauseOf(defaultDecisionModel);
      expect((pause?.reason, pause?.until?.toUtc()), (CategoryPause.day, DateTime.utc(2026, 12, 30, 8)));
      now = DateTime.utc(2026, 12, 30, 8);
      expect(limits.pauseOf(defaultDecisionModel), isNull);
    });

    test('the user can end every pause', () async {
      for (AiErrorKind kind in [
        AiErrorKind.quota,
        AiErrorKind.keyRejected,
        AiErrorKind.billing,
        AiErrorKind.modelNotFound,
        AiErrorKind.trainingNotAllowed,
        AiErrorKind.minuteLimit,
        AiErrorKind.unavailable,
      ]) {
        await limits.failed(defaultDecisionModel, AiException(kind));
        expect(limits.mayAsk(defaultDecisionModel), isFalse, reason: kind.name);
        await limits.resume(defaultDecisionModel);
        expect(limits.mayAsk(defaultDecisionModel), isTrue, reason: kind.name);
      }
      // The app's own limit per day counts from zero again.
      for (int i = 0; i < categoryRequestsPerDay; i++) {
        await limits.asked(defaultDecisionModel);
      }
      now = now.add(const Duration(minutes: 1));
      expect(limits.pauseOf(defaultDecisionModel)?.reason, CategoryPause.day);
      await limits.resume(defaultDecisionModel);
      expect(limits.mayAsk(defaultDecisionModel), isTrue);
    });

    test('another key, another model and allowed training end the pause that waited for them', () async {
      categoryRequestLimits = limits;
      await limits.failed(defaultDecisionModel, const AiException(AiErrorKind.keyRejected));
      await saveAiKey(AiProvider.gemini, "fake-key");
      expect(limits.mayAsk(defaultDecisionModel), isFalse, reason: "it is the same key");
      await saveAiKey(AiProvider.gemini, "another-key");
      expect(limits.mayAsk(defaultDecisionModel), isTrue);

      await limits.failed(defaultDecisionModel, const AiException(AiErrorKind.modelNotFound));
      await setModelOf(AiModelKind.decision, defaultDecisionModel);
      expect(limits.mayAsk(defaultDecisionModel), isFalse);
      await setModelOf(AiModelKind.decision, "gemini-decision-1");
      expect(limits.mayAsk("gemini-decision-1"), isTrue);

      await limits.failed("gemini-decision-1", const AiException(AiErrorKind.trainingNotAllowed));
      await setOpenRouterTrainingAllowed(true);
      expect(limits.mayAsk("gemini-decision-1"), isTrue);
      await setOpenRouterTrainingAllowed(false);
    });

    group('a busy model', () {
      const AiException overloaded = AiException(AiErrorKind.unavailable, statusCode: 503);

      // Refuses a request and returns after how many minutes the next one may go out.
      Future<int> refused([AiException error = overloaded, String model = defaultDecisionModel]) async {
        await limits.failed(model, error);
        for (int minutes = 0; minutes < 120; minutes++) {
          if (limits.mayAsk(model)) return minutes;
          now = now.add(const Duration(minutes: 1));
        }
        return -1;
      }

      test('pauses at the first refusal, and longer after each one', () async {
        expect([for (int i = 0; i < 5; i++) await refused()], [2, 10, 30, 30, 30]);
        await limits.failed(defaultDecisionModel, overloaded);
        expect(limits.pauseOf(defaultDecisionModel)?.reason, CategoryPause.busy);
        await limits.answered(defaultDecisionModel);
        expect(limits.pauseOf(defaultDecisionModel), isNull);
        expect(await refused(), 2, reason: "an answer ends the spell");
      });

      test('starts over an hour after the last pause', () async {
        expect([await refused(), await refused()], [2, 10]);
        now = now.add(const Duration(minutes: 59));
        expect(await refused(), 30);
        now = now.add(const Duration(hours: 1));
        expect(await refused(), 2);
      });

      test('stays paused for as long as the provider asks, and after a restart of the app', () async {
        expect(await refused(const AiException(AiErrorKind.unavailable, retryAfter: Duration(minutes: 7))), 7);
        await limits.failed(defaultDecisionModel, overloaded);
        limits = CategoryRequestLimits(now: () => now);
        now = now.add(const Duration(minutes: 9));
        expect(limits.mayAsk(defaultDecisionModel), isFalse);
        now = now.add(const Duration(minutes: 1));
        expect(limits.mayAsk(defaultDecisionModel), isTrue);
      });

      test('of one provider leaves the other alone', () async {
        await limits.failed("openrouter:google/gemini-decision-2",
            const AiException(AiErrorKind.busy, provider: AiProvider.openRouter, statusCode: 429));
        expect(limits.mayAsk("openrouter:google/gemini-decision-2"), isFalse);
        expect(limits.mayAsk(defaultDecisionModel), isTrue);
      });

      test('that refuses two requests at once counts once', () async {
        await limits.failed(defaultDecisionModel, overloaded);
        expect([await refused(), await refused()], [2, 10]);
      });

      test('starts over with the shortest pause once the user ended one', () async {
        expect([await refused(), await refused()], [2, 10]);
        await limits.failed(defaultDecisionModel, overloaded);
        await limits.resume(defaultDecisionModel);
        expect(limits.mayAsk(defaultDecisionModel), isTrue);
        expect(await refused(), 2);
      });
    });

    test('nothing pauses without a connection, which costs no request', () async {
      for (int i = 0; i < 9; i++) await limits.failed(defaultDecisionModel, const AiException(AiErrorKind.network));
      expect(limits.mayAsk(defaultDecisionModel), isTrue);
    });
  });

  group('the list of sent requests', () {
    test('survives a restart, and keeps 200 of the last 30 days', () async {
      DateTime now = DateTime(2026, 12, 1);
      MemorySuggestionStorage storage = MemorySuggestionStorage();
      CategoryRequestStore store = CategoryRequestStore(storage: storage, now: () => now);
      SentCategoryRequest first = await store.add(categoryRequestAbout("First"), ["First"]);
      first.titles.single
        ..answered = true
        ..category = (pk: "food", name: "Food")
        ..certainty = 0.8;
      await store.update();
      SentCategoryRequest read = (await CategoryRequestStore(storage: storage, now: () => now).all()).single;
      expect(GeminiClient.encodeBody(read.request), GeminiClient.encodeBody(first.request));
      expect((read.titles.single.category!.name, read.titles.single.certainty), ("Food", 0.8));

      now = now.add(const Duration(days: 20));
      for (int i = 0; i < 205; i++) {
        await store.add(categoryRequestAbout("Title $i"), ["Title $i"]);
      }
      expect(await store.all(), hasLength(200));
      expect((await store.all()).first.titles.single.title, "Title 204");
      now = now.add(const Duration(days: 31));
      expect(await store.all(), isEmpty);
    });

    test('a damaged file is an empty list', () async {
      MemorySuggestionStorage storage = MemorySuggestionStorage()..json = '{"texts": [], "requests": [{"at": 1}]}';
      expect(await CategoryRequestStore(storage: storage).all(), isEmpty);
      storage.json = "nothing";
      expect(await CategoryRequestStore(storage: storage).all(), isEmpty);
    });
  });

  group('the clients', () {
    AiRequest request = categoryRequestAbout("New tyres");
    Map<String, Object?> question = {
      "type": "choice",
      "instructions": 'Which category does "New tyres" belong to?',
      "criteria": {"c000": "Food", "other": "None"},
    };

    test('send a choice, and read how likely each answer is', () {
      expect(GeminiClient.encodeBody(request)["questions"], {"t00": question});
      expect(OpenRouterClient().encodeBody(request)["questions"], {"t00": question});
      const String body =
          '{"answers":{"t00":{"type":"choice","choice":"c000","confidence":0.7,"probabilities":{"c000":0.7,"other":0.3}}}}';
      for (AiDecisions read in [
        GeminiClient.parseDecisions(body, request.questions!),
        OpenRouterClient.parseDecisions(body, request.questions!),
      ]) {
        expect(read.picks, {"t00": {"c000": 0.7, "other": 0.3}});
      }
    });

    test('refuse an answer that names no option', () {
      for (String answer in ['{}', '{"choice":"c999","confidence":1}', '{"choice":"c000"}']) {
        String body = '{"answers":{"t00":$answer}}';
        expect(() => GeminiClient.parseDecisions(body, request.questions!), throwsA(isA<AiException>()));
        expect(() => OpenRouterClient.parseDecisions(body, request.questions!), throwsA(isA<AiException>()));
      }
    });
  });
}
