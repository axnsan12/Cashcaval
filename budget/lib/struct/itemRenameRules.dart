import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:drift/drift.dart' show Value;

// Item rename rules (docs/features/merchant-rename-rules.md §6.9): the user's own names for the lines of scanned
// receipts. The review of a scan makes one when the user renames a line, and the next scan names that line by it. The
// rules share the table of the merchant rename rules, but no pattern: a rule applies to one printed name as a whole.

// Returns the printed name of a line as item rules compare it: in capitals, with single spaces.
String itemRuleKey(String printed) => _oneSpaced(printed).toUpperCase();

String _oneSpaced(String text) => text.trim().replaceAll(RegExp(r'\s+'), ' ');

final RegExp _letter = RegExp(r'\p{L}', unicode: true);

// Returns whether a printed text can have a rule. One without two letters, such as "1" or "A", stands for anything, and
// a part of one that is too long for the table could match another line.
bool canNameItem(String printed) =>
    _oneSpaced(printed).length <= NAME_LIMIT && _letter.allMatches(printed).length >= 2;

class ItemRenameRule {
  const ItemRenameRule({
    required this.printed,
    required this.name,
    this.categoryPk,
    this.subCategoryPk,
  });

  // The name as a receipt printed it, and the user's own.
  final String printed;
  final String name;
  // The category that the user picked for the line. Null when nothing was picked.
  final String? categoryPk;
  final String? subCategoryPk;
}

// The item rules of one moment, by printed name.
class ItemRenameRules {
  const ItemRenameRules.none() : _byKey = const {};

  // Two devices can each make a rule for the same printed name, and the newest one counts. With `categories`, a rule
  // whose category is archived or gone comes without it.
  ItemRenameRules(Iterable<MerchantRenameRule> rows, {Iterable<TransactionCategory>? categories})
      : _byKey = {
          for (MerchantRenameRule row in rows.toList()..sort(_oldestFirst))
            itemRuleKey(row.pattern): _ruleOf(row, categories),
        };

  final Map<String, ItemRenameRule> _byKey;

  ItemRenameRule? of(String printed) => _byKey[itemRuleKey(printed)];

  // The rules by the user's names, then by the printed ones.
  List<ItemRenameRule> sorted() => _byKey.values.toList()
    ..sort((a, b) {
      int byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return byName != 0 ? byName : a.printed.compareTo(b.printed);
    });
}

int _oldestFirst(MerchantRenameRule a, MerchantRenameRule b) {
  int byTime = (a.dateTimeModified ?? a.dateCreated).compareTo(b.dateTimeModified ?? b.dateCreated);
  return byTime != 0 ? byTime : a.merchantRenameRulePk.compareTo(b.merchantRenameRulePk);
}

ItemRenameRule _ruleOf(MerchantRenameRule row, Iterable<TransactionCategory>? categories) {
  bool usable(String? pk) =>
      pk != null && (categories == null || categories.any((c) => c.categoryPk == pk && !c.archived));
  bool main = usable(row.categoryFk);
  return ItemRenameRule(
    printed: row.pattern,
    name: row.displayName,
    categoryPk: main ? row.categoryFk : null,
    subCategoryPk: main && usable(row.subCategoryFk) ? row.subCategoryFk : null,
  );
}

Future<ItemRenameRules> loadItemRenameRules(
  FinanceDatabase db, {
  Iterable<TransactionCategory>? categories,
}) async =>
    ItemRenameRules(await db.externalAccountsDao.getItemRules(), categories: categories);

// Returns the rows for one printed name, the one that counts last.
Future<List<MerchantRenameRule>> _rowsOf(FinanceDatabase db, String printed) async => [
      for (MerchantRenameRule row in await db.externalAccountsDao.getItemRules())
        if (itemRuleKey(row.pattern) == itemRuleKey(printed)) row,
    ]..sort(_oldestFirst);

// Stores a rule in place of the ones that its printed name has. Stores none without a name, or for a printed text that
// can't have one (`canNameItem`).
Future<void> saveItemRenameRule(FinanceDatabase db, ItemRenameRule rule) => db.transaction(() async {
      String printed = _oneSpaced(rule.printed);
      String name = rule.name.trim();
      if (name.isEmpty || !canNameItem(printed)) return;
      name = name.substring(0, min(name.length, NAME_LIMIT));
      List<MerchantRenameRule> rows = await _rowsOf(db, printed);
      MerchantRenameRule? stored = rows.lastOrNull;
      // A row of another device goes, or a later change to it, such as a merge of categories, would make it count.
      for (MerchantRenameRule row in rows) {
        if (row != stored) await db.externalAccountsDao.deleteRule(row.merchantRenameRulePk);
      }
      await db.externalAccountsDao.saveRule(
        (stored?.toCompanion(false) ??
                MerchantRenameRulesCompanion.insert(
                  pattern: printed,
                  displayName: name,
                  origin: RenameRuleOrigin.learned,
                ))
            .copyWith(
          displayName: Value(name),
          categoryFk: Value(rule.categoryPk),
          subCategoryFk: Value(rule.categoryPk == null ? null : rule.subCategoryPk),
          appliesTo: const Value(itemRenameRuleBits),
          enabled: const Value(false),
        ),
      );
    });

// Deletes the rule of a printed name, also when two devices made one each.
Future<void> deleteItemRenameRule(FinanceDatabase db, String printed) => db.transaction(() async {
      for (MerchantRenameRule row in await _rowsOf(db, printed)) {
        await db.externalAccountsDao.deleteRule(row.merchantRenameRulePk);
      }
    });
