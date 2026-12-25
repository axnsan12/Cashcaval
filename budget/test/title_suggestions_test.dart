import 'package:budget/database/searchFunctions.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the title sheet shows one suggestion unless set to up to three', () {
    expect(titleSuggestionLimit({}), 1);
    expect(titleSuggestionLimit({"initialPromptRecommendedTitles": 0}), 1);
    expect(titleSuggestionLimit({"initialPromptRecommendedTitles": 1}), 3);
  });

  test('similar titles come back up to the suggestion limit', () async {
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory(setup: registerSearchFunctions));
    global.database = db;
    await db.into(db.categories).insert(CategoriesCompanion.insert(
        categoryPk: Value("1"), name: "Transport", order: 0));
    for (String title in ["Bus ticket", "Bus pass", "Bus card", "Bus tour"]) {
      await db.into(db.associatedTitles).insert(AssociatedTitlesCompanion.insert(
          categoryFk: "1", title: title, order: 0));
    }
    List<TransactionAssociatedTitleWithCategory> three =
        await db.getSimilarAssociatedTitles(
            title: "bus",
            limit: titleSuggestionLimit({"initialPromptRecommendedTitles": 1}));
    expect(three.length, 3);
    List<TransactionAssociatedTitleWithCategory> one =
        await db.getSimilarAssociatedTitles(
            title: "bus", limit: titleSuggestionLimit({}));
    expect(one.length, 1);
    await db.close();
  });
}
