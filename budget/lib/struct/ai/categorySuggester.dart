import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/ai/aiClient.dart';
import 'package:budget/struct/ai/aiErrorLog.dart';
import 'package:budget/struct/ai/aiProvider.dart';
import 'package:budget/struct/ai/aiProviders.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/ai/aiSettings.dart';
import 'package:budget/struct/ai/aiTestedModels.dart';
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categoryRequestLimits.dart';
import 'package:budget/struct/ai/categoryRequestStore.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/depositWords.dart' show mentionsDeposit;
import 'package:budget/struct/textSearch.dart';
import 'package:flutter/foundation.dart';

// Suggests categories for titles that Cashcaval doesn't know (docs/features/ai-categories.md). It never throws and never
// makes anybody wait: whatever goes wrong, there is just no suggestion.

// How sure the model must be (§6 has the measurements). A suggestion takes the place of a picked category only when it
// is sure, because the user may save without a second look. In the grid it is one more thing to tap, so there it may be
// a guess. Below `offered`, nothing is shown.
typedef CategoryCertainty = ({double sure, double offered});

const CategoryCertainty _choiceCertainty = (sure: 0.7, offered: 0.3);
// A model that answers yes/no questions is more often wrong when it isn't sure.
const CategoryCertainty _yesNoCertainty = (sure: 0.8, offered: 0.6);

// How long an answer may take. By then the user has picked a category.
const Duration categoryAnswerTimeout = Duration(seconds: 5);

class CategorySuggestion {
  const CategorySuggestion({required this.option, this.known = false, this.sure = true, this.sentTitle});

  final CategoryOption option;
  // Whether the user's own data gave it, so that no model was asked.
  final bool known;
  // Whether it is sure enough to stand where a picked category stands.
  final bool sure;
  // What the list of sent requests has about it.
  final SentTitle? sentTitle;
}

// Suggests the category of one title. The page or the sheet that shows the suggestion listens to it.
class CategorySuggester extends ChangeNotifier {
  // Whether the answer may still come, so that a place for it stays free.
  bool get waiting => _waiting;
  bool _waiting = false;

  CategorySuggestion? get suggestion => _suggestion;
  CategorySuggestion? _suggestion;

  // The title that was asked about, without diacritics and in lower case, or null.
  String? get askedTitle => _title;
  String? _title;
  // Whether the amount was known then.
  bool _withAmount = false;
  AiCancellation? _cancellation;
  bool _disposed = false;

  // Whether there is something to show, now or in a moment.
  bool get hasPlace => _waiting || _suggestion != null;

  // Asks for the category of a finished title. The same title is asked about once, and once more when its amount is
  // known by then and the first answer wasn't sure.
  void ask(CategoryAsk ask) {
    if (_startFor(ask)) _listenTo(_suggest([ask], _cancellation!).single);
  }

  // Asks about several bank rows or lines of a receipt together, and returns the suggester of each.
  static List<CategorySuggester> together(List<CategoryAsk> asks) {
    List<CategorySuggester> suggesters = [for (CategoryAsk _ in asks) CategorySuggester()];
    List<int> open = [
      for (int i = 0; i < asks.length; i++)
        if (suggesters[i]._startFor(asks[i])) i,
    ];
    if (open.isEmpty) return suggesters;
    // The request ends once no row needs its answer.
    AiCancellation cancellation = AiCancellation();
    Future.wait([for (int i in open) suggesters[i]._cancellation!.whenCancelled])
        .then((_) => cancellation.cancel());
    List<Future<CategorySuggestion?>> answers = _suggest([for (int i in open) asks[i]], cancellation);
    for (var (int k, int i) in open.indexed) {
      suggesters[i]._listenTo(answers[k]);
    }
    return suggesters;
  }

  // Returns whether `ask` needs an answer that isn't there yet. Drops what an earlier title got.
  bool _startFor(CategoryAsk ask) {
    String title = foldForSearch(ask.title).trim();
    bool withAmount = ask.roundedAmount != null;
    if (title == _title && (_withAmount || !withAmount || _suggestion?.sure == true)) return false;
    stop();
    if (!categorySuggestionsAllowed || !saysSomething(title)) return false;
    _title = title;
    _withAmount = withAmount;
    _cancellation = AiCancellation();
    _waiting = true;
    notifyListeners();
    return true;
  }

  Future<void> _listenTo(Future<CategorySuggestion?> answer) async {
    AiCancellation asked = _cancellation!;
    CategorySuggestion? found = await answer;
    // Another title was asked about in the meantime, or the user picked a category.
    if (_disposed || !identical(asked, _cancellation)) return;
    _waiting = false;
    _suggestion = found;
    notifyListeners();
  }

  // Ends the request and drops the suggestion: the title changed, or the user picked a category.
  void stop() {
    _title = null;
    _cancellation?.cancel();
    _cancellation = null;
    if (!hasPlace) return;
    _waiting = false;
    _suggestion = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}

// Notes that the user saved `category` for a title that got `suggestion`, when it is another one.
Future<void> noteSavedCategory(
  CategorySuggestion? suggestion, {
  required TransactionCategory main,
  TransactionCategory? sub,
}) async {
  SentTitle? sent = suggestion?.sentTitle;
  CategoryOption saved = CategoryOption(main, sub);
  if (sent == null || sent.category?.pk == saved.pk) return;
  sent.saved = saved.name;
  await categoryRequestStore.update();
}

// The most titles that one action asks about, such as the lines of a long receipt.
const int maxTitlesTogether = 50;

// Returns the suggestion for each of `asks`, as soon as it is there. A title that gets none completes with null.
List<Future<CategorySuggestion?>> _suggest(List<CategoryAsk> asks, AiCancellation cancellation) {
  List<Completer<CategorySuggestion?>> found = [for (CategoryAsk _ in asks) Completer()];
  _find(asks, found, cancellation).catchError((Object e) {
    // Nothing is shown here. The AI settings list the error and show a pause.
    if (e is! AiException && e is! AiCancelledException) debugPrint("No category suggestion: $e");
  }).whenComplete(() {
    for (Completer<CategorySuggestion?> open in found) {
      if (!open.isCompleted) open.complete(null);
    }
  });
  return [for (Completer<CategorySuggestion?> one in found) one.future];
}

Future<void> _find(
  List<CategoryAsk> asks,
  List<Completer<CategorySuggestion?>> found,
  AiCancellation cancellation,
) async {
  List<int> unknown = [];
  for (var (int i, CategoryAsk ask) in asks.indexed) {
    CategoryOption? known = await knownCategoryOf(database, ask.title);
    if (known != null) {
      found[i].complete(CategorySuggestion(option: known, known: true));
    } else if (!mentionsDeposit(ask.title)) {
      unknown.add(i);
    }
  }
  if (unknown.isEmpty || cancellation.isCancelled) return;
  await loadLinkedAiProviders();
  // Which provider answers depends on the keys, and the user agreed to one of them.
  if (linkedAiProviders.isEmpty || !categorySuggestionsAllowed) return;
  String model = currentModelOf(AiModelKind.decision);
  CategoryPast past = CategoryPast(database);
  List<(int, CategoryAsk, CategoryKnowledge)> open = [];
  for (int i in unknown.take(maxTitlesTogether)) {
    CategoryKnowledge known = await past.about(asks[i]);
    if (known.options.isEmpty || known.isOnlyAName(asks[i].title)) continue;
    SentTitle? before = await categoryRequestStore.answerTo(CategoryQuestions(
      [(asks[i], known)],
      model: model,
      choices: aiModelTakesChoices(model),
    ).request);
    if (before == null) {
      open.add((i, asks[i], known));
    } else {
      found[i].complete(_suggestionOf(before, known, model));
    }
  }
  while (open.isNotEmpty && !cancellation.isCancelled) {
    bool choices = aiModelTakesChoices(model);
    int together = CategoryQuestions.titlesTogether(open.first.$3.options.length, choices: choices);
    List<(int, CategoryAsk, CategoryKnowledge)> next = open.take(together).toList();
    SentCategoryRequest? sent = await _send(
      CategoryQuestions([for (var (_, CategoryAsk ask, CategoryKnowledge known) in next) (ask, known)],
          model: model, choices: choices),
      cancellation,
    );
    // The model refused the choice, so it gets yes/no questions from now on.
    if (sent == null && choices && !aiModelTakesChoices(model)) continue;
    // Whatever kept this request from an answer would keep the next ones too.
    if (sent == null) return;
    for (var (int k, (int i, _, CategoryKnowledge known)) in next.indexed) {
      found[i].complete(_suggestionOf(sent.titles[k], known, model));
    }
    open.removeRange(0, next.length);
  }
}

// Returns what an answer suggests, or null when it isn't sure enough to be offered.
CategorySuggestion? _suggestionOf(SentTitle title, CategoryKnowledge known, String model) {
  CategoryCertainty needed = aiModelTakesChoices(model) ? _choiceCertainty : _yesNoCertainty;
  double certainty = title.certainty ?? 0;
  CategoryOption? option = known.options.where((option) => option.pk == title.category?.pk).firstOrNull;
  if (option == null || certainty < needed.offered) return null;
  return CategorySuggestion(option: option, sure: certainty >= needed.sure, sentTitle: title);
}

// Sends one request, without another try. Returns it with its answers, or null when it wasn't sent or got none.
Future<SentCategoryRequest?> _send(CategoryQuestions questions, AiCancellation cancellation) async {
  AiRequest request = questions.request;
  if (cancellation.isCancelled || !categoryRequestLimits.mayAsk(request.model)) return null;
  await categoryRequestLimits.asked(request.model);
  SentCategoryRequest sent = await categoryRequestStore.add(request, questions.titles);
  AiCancellation ended = AiCancellation();
  cancellation.whenCancelled.then((_) => ended.cancel());
  bool late = false;
  Timer timer = Timer(categoryAnswerTimeout, () {
    late = true;
    ended.cancel();
  });
  try {
    AiDecisions answers = await aiClientFor(request.model).decide(request, cancellation: ended);
    for (var (int i, LikelyCategory? likely) in questions.read(answers).indexed) {
      sent.titles[i]
        ..answered = true
        ..category = likely == null ? null : (pk: likely.option.pk, name: likely.option.name)
        ..certainty = likely?.certainty;
    }
    await categoryRequestLimits.answered(request.model);
    await categoryRequestStore.update();
    return sent;
  } on AiCancelledException {
    if (late) {
      unawaited(aiErrorLog.addTooSlow(request));
      await categoryRequestLimits.failed(
          request.model, AiException(AiErrorKind.tooSlow, provider: aiProviderOf(request.model)));
    }
    return null;
  } on AiException catch (e) {
    if (e.kind == AiErrorKind.rejected && request.questions!.first.options != null && testedAiModel(request.model) == null) {
      await rememberNoChoices(request.model);
    } else {
      unawaited(aiErrorLog.add(request, e));
      await categoryRequestLimits.failed(request.model, e);
    }
    return null;
  } finally {
    timer.cancel();
  }
}

// SharedPreferences key of the models that refused a choice question.
const String _noChoicesPreference = "aiModelsWithoutChoices";

// Whether the decision model `model` picks one of several answers. One that isn't tested counts as able to, until its
// provider refuses such a question.
bool aiModelTakesChoices(String model) =>
    testedAiModel(model)?.takesChoices ??
    !(sharedPreferences.getStringList(_noChoicesPreference) ?? const []).contains(model);

Future<void> rememberNoChoices(String model) => sharedPreferences.setStringList(
    _noChoicesPreference, {...?sharedPreferences.getStringList(_noChoicesPreference), model}.toList());
