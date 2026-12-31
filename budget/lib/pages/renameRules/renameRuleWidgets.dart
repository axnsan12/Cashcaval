import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/renamePastTransactionsPage.dart';
import 'package:budget/pages/renameRules/renameRuleConflictPage.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/pages/renameRules/renameRuleTesterPage.dart';
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/recordedReads.dart' show ReadSession;
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/struct/titleSuggestions.dart' show TitleCategory, TitleSuggestionIndex;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:flutter/material.dart';

// Data, names, chips and shared pieces of the rule list (RR-01) and the rule editor (RR-05).

// The screens the list and the editor open for the tester (RR-06), conflicts (RR-07) and renaming
// past transactions (RR-12). Widget tests replace them to pick a choice.
class RenameRuleScreens {
  static Future<void> Function(
    BuildContext context, {
    required RenameRule rule,
    required RenameRuleData data,
  })
  tester = openRenameRuleTester;

  static Future<RenameConflictChoice?> Function(
    BuildContext context, {
    required RenameRuleConflict conflict,
    required RenameRuleData data,
    bool beforeSave,
  })
  conflict = openRenameRuleConflict;

  static Future<PastRename?> Function(
    BuildContext context, {
    required RenameRule rule,
    required RenameRuleData data,
    Future<bool> Function()? saveFirst,
  })
  pastTransactions = openRenamePastTransactions;

  // Puts back the app's own screens.
  static void reset() {
    tester = openRenameRuleTester;
    conflict = openRenameRuleConflict;
    pastTransactions = openRenamePastTransactions;
  }
}

// What the rule list and the editor show: the stored rules, the user's data to check them against,
// and the external accounts and categories by primary key.
class RenameRuleScreenData {
  RenameRuleScreenData({
    required this.rows,
    required this.data,
    required this.accountList,
    required this.accountNames,
    required this.categories,
    this.associatedTitles = const [],
    this.associatedCategories = const {},
  }) : accounts = {
         for (ExternalAccount a in accountList) a.externalAccountPk: a,
       };

  final Map<String, MerchantRenameRule> rows;
  final RenameRuleData data;
  final List<ExternalAccount> accountList;
  final Map<String, ExternalAccount> accounts;
  final Map<String, TransactionCategory> categories;
  // The associated titles of the add-transaction page, which the name field suggests too.
  final List<String> associatedTitles;
  // The category of each associated title, by title.
  final Map<String, TitleCategory> associatedCategories;

  // The names of the external accounts by primary key.
  final Map<String, String> accountNames;

  // Every conflict among the stored rules, computed on the first read.
  late final List<RenameRuleConflict> conflicts = data.allConflicts();

  // Builds the index of the names that a name field suggests, without those of the rule `exceptRulePk`.
  TitleSuggestionIndex nameSuggestions({String? exceptRulePk}) {
    List<RenameRule> rules = [
      for (RenameRule r in data.rules)
        if (r.pk != exceptRulePk) r,
    ];
    return TitleSuggestionIndex(
      ruleNames: [for (RenameRule r in rules) r.displayName],
      titles: [for (PastTitle t in data.titles) (t.title, t.date)],
      associatedTitles: associatedTitles,
      ruleCategories: {
        for (RenameRule r in rules)
          if (r.categoryFk != null) r.displayName: (main: r.categoryFk!, sub: r.subCategoryFk),
      },
      titleCategories: [
        for (PastTitle t in data.titles)
          if (t.categoryFk != null) (t.title, (main: t.categoryFk!, sub: t.subCategoryFk)),
      ],
      associatedCategories: associatedCategories,
    );
  }

  // Returns the first conflict the rule takes part in, or null.
  RenameRuleConflict? conflictOf(String rulePk) => conflicts
      .where((c) => c.winner.pk == rulePk || c.loser.pk == rulePk)
      .firstOrNull;
}

// Loads what the rule screens show, away from the UI thread because it reads every transaction.
Future<RenameRuleScreenData> loadRenameRuleScreenData(FinanceDatabase db) => runReads(db, _renameRuleScreenData);

Future<RenameRuleScreenData> _renameRuleScreenData(ReadSession session) async {
  FinanceDatabase db = session.db;
  RenameRuleData data = await readRenameRuleData(db);
  List<TransactionAssociatedTitle> associated = await db.getAllAssociatedTitles();
  RenameRuleScreenData screen = RenameRuleScreenData(
    rows: {
      for (MerchantRenameRule r in await db.externalAccountsDao.getRules())
        r.merchantRenameRulePk: r,
    },
    data: data,
    accountList: await db.externalAccountsDao.getAccounts(),
    accountNames: await db.externalAccountsDao.accountNames(),
    categories: {
      for (TransactionCategory c in await db.select(db.categories).get())
        c.categoryPk: c,
    },
    associatedTitles: [
      for (TransactionAssociatedTitle t in associated)
        if (!t.archived) t.title,
    ],
    associatedCategories: {
      for (TransactionAssociatedTitle t in associated)
        if (!t.archived) t.title: (main: t.categoryFk, sub: null),
    },
  );
  // Checks the rules against every title here, because the list reads the conflicts when it builds.
  screen.conflicts;
  return screen;
}

// Returns a category's name with its subcategory: "Transport › Taxi".
String? renameRuleCategoryName(
  RenameRule rule,
  Map<String, TransactionCategory> categories,
) => categoryPathName(rule.categoryFk, rule.subCategoryFk, categories);

String? categoryPathName(
  String? categoryPk,
  String? subCategoryPk,
  Map<String, TransactionCategory> categories,
) {
  TransactionCategory? category = categories[categoryPk];
  if (category == null) return null;
  TransactionCategory? sub = categories[subCategoryPk];
  return sub == null ? category.name : category.name + " › " + sub.name;
}

// Returns the style of a pattern or a merchant key in a list: monospace, at the list's size.
TextStyle renameMonospaceStyle(BuildContext context, {Color? color}) =>
    renamePatternStyle(color: color ?? getColor(context, "black"))
        .copyWith(fontSize: 14);

// A small chip under a rule: its account, category, origin, match count or a conflict. With
// `onTap`, the chip gets a larger tap area.
class RenameRuleChip extends StatelessWidget {
  const RenameRuleChip({
    required this.label,
    required this.color,
    this.onTap,
    super.key,
  });

  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Widget tag = TransactionTag(
      color: color,
      name: label,
      margin: EdgeInsetsDirectional.zero,
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 6,
        vertical: 2,
      ),
    );
    if (onTap == null) return tag;
    return Tappable(
      onTap: onTap,
      color: Colors.transparent,
      borderRadius: 8,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 6),
        child: tag,
      ),
    );
  }
}

Color renameChipGrey(BuildContext context) => getColor(context, "textLight");

Color renameChipCategory(TransactionCategory? category, BuildContext context) =>
    HexColor(
      category?.colour,
      defaultColor: Theme.of(context).colorScheme.primary,
    );

// A line of help, warning or error text under a field.
class RenameRuleNote extends StatelessWidget {
  const RenameRuleNote({required this.text, this.color, super.key});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 18, end: 18, top: 4),
      child: TextFont(
        text: text,
        fontSize: 13,
        maxLines: 8,
        textColor: color ?? getColor(context, "textLight"),
      ),
    );
  }
}

// A bold header in the primary colour, aligned with the rows of the rule list.
class RenameRuleSectionHeader extends StatelessWidget {
  const RenameRuleSectionHeader({required this.title, super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(
        start: 18,
        end: 18,
        top: 14,
        bottom: 4,
      ),
      child: TextFont(
        text: title,
        fontSize: 15,
        fontWeight: FontWeight.bold,
        maxLines: 3,
        textColor: Theme.of(context).colorScheme.primary,
      ),
    );
  }
}

IconData renameRuleIcon() => externalIcon(
  Icons.drive_file_rename_outline_outlined,
  Icons.drive_file_rename_outline_rounded,
);
