import 'package:budget/pages/addTransactionPage.dart' show MainAndSubcategory;
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categorySuggester.dart';

// Asks for the category of `ask` while `pick` shows the category grid, which gets the suggester. Notes what the user
// picked instead of the suggestion, for the list of sent requests.
Future<MainAndSubcategory> pickWithSuggestion(
  CategoryAsk ask,
  Future<MainAndSubcategory> Function(CategorySuggester suggester) pick,
) async {
  CategorySuggester suggester = CategorySuggester()..ask(ask);
  try {
    return await pickFrom(suggester, pick);
  } finally {
    suggester.dispose();
  }
}

// As pickWithSuggestion, with a suggester that asked already.
Future<MainAndSubcategory> pickFrom(
  CategorySuggester suggester,
  Future<MainAndSubcategory> Function(CategorySuggester suggester) pick,
) async {
  MainAndSubcategory picked = await pick(suggester);
  if (picked.main != null) {
    await noteSavedCategory(suggester.suggestion, main: picked.main!, sub: picked.sub);
  }
  return picked;
}
