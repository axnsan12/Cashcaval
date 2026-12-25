import 'package:budget/struct/textSearch.dart';
import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart';

// The SQL functions that searches use, so that a search in the database matches the way one in memory does
// (`struct/textSearch.dart`). SQLite's own LIKE, NOCASE and lower() know only the letters A to Z.
//
// Every connection that runs a search needs them: `platform/native.dart` and `platform/web.dart` register
// them, and a test passes `registerSearchFunctions` as the `setup` of its NativeDatabase.
const String _matchesFunction = 'search_matches';
const String _foldFunction = 'search_fold';

void registerSearchFunctions(CommonDatabase database) {
  // One search calls the function for every row with the same text.
  String typed = '';
  SearchQuery query = SearchQuery(typed);
  database.createFunction(
    functionName: _matchesFunction,
    argumentCount: const AllowedArgumentCount(2),
    deterministic: true,
    function: (arguments) {
      Object? text = arguments[0];
      if (text is! String) return null;
      String wanted = arguments[1] as String;
      if (wanted != typed) {
        typed = wanted;
        query = SearchQuery(wanted);
      }
      return query.matches(text) ? 1 : 0;
    },
  );
  database.createFunction(
    functionName: _foldFunction,
    argumentCount: const AllowedArgumentCount(1),
    deterministic: true,
    function: (arguments) => switch (arguments[0]) {
      String text => foldForSearch(text),
      _ => null,
    },
  );
}

extension TextSearch on Expression<String> {
  // Whether the text holds what the user typed into a search field, ignoring case and diacritics.
  Expression<bool> matchesSearch(String typed) =>
      FunctionCallExpression<bool>(_matchesFunction, [this, Variable<String>(typed)]);

  // The text without diacritics and in lower case, as `foldForSearch` gives it.
  Expression<String> get foldedForSearch =>
      FunctionCallExpression<String>(_foldFunction, [this]);
}
