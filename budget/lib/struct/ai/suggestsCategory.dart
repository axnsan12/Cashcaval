import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categorySuggester.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:flutter/widgets.dart';

// How long the bottom button takes no tap after a suggestion turned it from Select Category into the one that saves.
const Duration suggestedSaveDelay = Duration(milliseconds: 600);

// The category suggestions of the page that adds a transaction (docs/features/ai-categories.md §5.3): when it asks, and
// how a suggestion takes the place of a picked category in the header.
mixin SuggestsCategory<T extends StatefulWidget> on State<T> {
  final CategorySuggester categorySuggester = CategorySuggester();

  // The suggestion that stands in the header. The page's selected category is then the suggested one, so saving
  // accepts it.
  CategorySuggestion? shownSuggestion;
  // The suggestion for the title as it is, also after the user picked another category.
  CategorySuggestion? _lastSuggestion;
  // Whether the grid is open. A suggestion then goes to its place there.
  bool _picking = false;
  // Whether the page itself sets the category now, and not the user.
  bool _showing = false;
  // Runs for `suggestedSaveDelay` after a suggestion came into the header.
  Timer? _justSuggested;

  // Whether the page may ask at all.
  bool get canSuggestCategory;
  // The title as it is, with the amount when it is known.
  CategoryAsk get categoryAsk;
  TransactionCategory? get suggestedOver;
  void showSuggestedCategory(CategoryOption option);
  void clearSelectedCategory();

  @override
  void initState() {
    super.initState();
    categorySuggester.addListener(_suggestionChanged);
  }

  @override
  void dispose() {
    _justSuggested?.cancel();
    categorySuggester.dispose();
    super.dispose();
  }

  // Whether a tap on the button that saves may still be meant for the one that stood there before the suggestion.
  bool get isJustSuggested => _justSuggested?.isActive ?? false;

  bool get _hasPicked => suggestedOver != null && shownSuggestion == null;

  // Asks for the category of the title, which the user finished: they left it, or open the grid.
  void titleFinished() {
    if (!mounted || !canSuggestCategory || _hasPicked) return;
    categorySuggester.ask(categoryAsk);
  }

  // Drops the suggestion of an earlier title.
  void titleChanged() {
    if (categorySuggester.askedTitle == null ||
        categorySuggester.askedTitle == foldForSearch(categoryAsk.title).trim()) {
      return;
    }
    _lastSuggestion = null;
    categorySuggester.stop();
  }

  // Takes the category as the user's own. Every change of it by something else than a suggestion comes here.
  void categoryWasSet() {
    if (_showing) return;
    shownSuggestion = null;
    if (!_picking) categorySuggester.stop();
  }

  void _suggestionChanged() {
    if (!mounted) return;
    CategorySuggestion? found = categorySuggester.suggestion;
    if (found != null) _lastSuggestion = found;
    if (_picking) return;
    if (found == null) {
      if (shownSuggestion == null) return;
      shownSuggestion = null;
      clearSelectedCategory();
      return;
    }
    if (!found.sure || _hasPicked || !canSuggestCategory || identical(found, shownSuggestion)) return;
    _showing = true;
    shownSuggestion = found;
    showSuggestedCategory(found.option);
    _showing = false;
    _justSuggested?.cancel();
    _justSuggested = Timer(suggestedSaveDelay, () {});
  }

  // Runs `pick`, which opens the grid, with a place for the suggestion in it.
  Future<R> pickingCategory<R>(Future<R> Function() pick) async {
    titleFinished();
    _picking = true;
    try {
      return await pick();
    } finally {
      _picking = false;
      if (_hasPicked) {
        categorySuggester.stop();
      } else {
        // The grid closed without a pick, so the header takes the suggestion.
        _suggestionChanged();
      }
    }
  }

  // Notes the category that was saved, for the list of sent requests.
  Future<void> suggestedCategorySaved(TransactionCategory? main, TransactionCategory? sub) async {
    if (main != null) await noteSavedCategory(_lastSuggestion, main: main, sub: sub);
  }
}
