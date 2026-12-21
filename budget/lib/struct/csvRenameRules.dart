import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRules.dart';

// Rename rules on the titles of a CSV import of Cashcaval transactions
// (docs/features/merchant-rename-rules.md §4.7 and §6.7, RR-10). A CSV row has no external account,
// so only global rules that apply to CSV imports take part. Pure Dart.

// Returns whether a CSV title still looks like merchant text, the only kind of title a rule
// renames: it holds digits, '*' or a web address, or it is written in capitals, as bank exports
// are. A title the user wrote, such as "ZipRide to the airport", stays as it is.
bool csvTitleLooksRaw(String title) {
  String trimmed = title.trim();
  if (looksLikeMerchantText(trimmed)) return true;
  return trimmed != trimmed.toLowerCase() && trimmed == trimmed.toUpperCase();
}

// Returns the rule that renames a title, or null when none does: the title is empty or was written
// by the user, no rule matches its normalised form, or the title already holds the winning rule's
// name.
RenameRule? csvRenameRule(String title, Iterable<RenameRule> rules) {
  if (!csvTitleLooksRaw(title)) return null;
  String key = normalizeMerchant(title);
  if (key.isEmpty) return null;
  RenameRule? rule = winningRule(key, null, renameRuleAppliesToCsvImport, rules);
  if (rule == null || rule.displayName == title.trim()) return null;
  return rule;
}

// What a rule does to one row of a CSV file.
class CsvRowRename {
  const CsvRowRename({required this.title, required this.rule, required this.categoryApplies});

  // The row's title as the file holds it, trimmed.
  final String title;
  final RenameRule rule;
  // Whether the row takes the rule's category: the rule has one, and the row has no category of
  // its own. A category in the file wins.
  final bool categoryApplies;

  String get name => rule.displayName;
  String? get categoryFk => categoryApplies ? rule.categoryFk : null;
  String? get subCategoryFk => categoryApplies ? rule.subCategoryFk : null;
}

// Returns what the rules do to a row with this title, or null when no rule renames it.
// `fileCategory` is the row's cell of the category column, null when no column is mapped.
CsvRowRename? csvRowRename(String title, Iterable<RenameRule> rules, {String? fileCategory}) =>
    _rowRename(title, csvRenameRule(title, rules), fileCategory);

// What the rules do to the titles of a whole file: the counts and the preview of the column screen.
class CsvRenamePlan {
  const CsvRenamePlan(this.rows);

  // One entry per title of the file, null where no rule renames it.
  final List<CsvRowRename?> rows;

  Iterable<CsvRowRename> get renamed => rows.whereType<CsvRowRename>();

  // The rows whose titles a rule renames.
  int get rowCount => renamed.length;

  // The rules that rename at least one row.
  int get ruleCount => {for (CsvRowRename row in renamed) row.rule.pk}.length;

  bool get isEmpty => rowCount == 0;

  // Whether a rule that renames a row sets a category.
  bool get anyCategory => renamed.any((row) => row.rule.categoryFk != null);

  // Returns up to `count` renamed rows with different titles, in the file's order.
  List<CsvRowRename> preview([int count = 3]) {
    Set<String> titles = {};
    return renamed.where((row) => titles.add(row.title)).take(count).toList();
  }
}

// Works out what the rules do to each title of a file. `categories` are the rows' cells of the
// category column, in the same order; without them no row has a category of its own.
CsvRenamePlan planCsvRenames(
  List<String> titles,
  Iterable<RenameRule> rules, {
  List<String>? categories,
}) {
  List<RenameRule> candidates = rules.toList();
  Map<String, RenameRule?> ruleOfTitle = {};
  return CsvRenamePlan([
    for (int i = 0; i < titles.length; i++)
      _rowRename(
        titles[i],
        ruleOfTitle.putIfAbsent(titles[i].trim(), () => csvRenameRule(titles[i], candidates)),
        categories == null || i >= categories.length ? null : categories[i],
      ),
  ]);
}

// Returns what `rule` does to a row, or null without a rule.
CsvRowRename? _rowRename(String title, RenameRule? rule, String? fileCategory) => rule == null
    ? null
    : CsvRowRename(
        title: title.trim(),
        rule: rule,
        categoryApplies: rule.categoryFk != null && (fileCategory ?? "").trim().isEmpty,
      );
