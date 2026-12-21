import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/csvRenameRules.dart';
import 'package:budget/struct/external/externalImporter.dart' show renameRuleOf;
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/settingsContainers.dart' show PlatformSwitch;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The rename rules of a CSV import of Cashcaval transactions (docs/features/merchant-rename-rules.md
// §4.7, RR-10): the switch on the column screen, its preview, and the rule's category at import.

// Loads the rules a CSV import can apply: active, global, and set to apply to CSV imports.
Future<List<RenameRule>> loadCsvRenameRules(FinanceDatabase db) async => [
  for (MerchantRenameRule row in await db.externalAccountsDao.getRules())
    if (_appliesToCsv(renameRuleOf(row))) renameRuleOf(row),
];

bool _appliesToCsv(RenameRule rule) =>
    rule.isActive &&
    rule.externalAccountFk == null &&
    rule.appliesToTarget(renameRuleAppliesToCsvImport);

// Holds the rules and the title column of a CSV import, and whether the user wants the rules
// applied. The column screen's card listens to it; the import reads rulesForImport.
class CsvRenameRulesController extends ChangeNotifier {
  CsvRenameRulesController({
    List<RenameRule> rules = const [],
    required List<String> titles,
  }) : _rules = rules.where(_appliesToCsv).toList(),
       _titles = titles {
    _plan = planCsvRenames(_titles, _rules);
  }

  List<RenameRule> _rules;
  List<String> _titles;
  late CsvRenamePlan _plan;
  bool _on = true;

  CsvRenamePlan get plan => _plan;

  // Whether the switch shows: a rule renames at least one title.
  bool get visible => !_plan.isEmpty;

  // Whether the switch is on. It starts on.
  bool get on => _on;

  // The rules the import applies, or null when it applies none.
  List<RenameRule>? get rulesForImport => visible && _on ? _rules : null;

  // Loads the user's rules from the database.
  Future<void> load(FinanceDatabase db) async {
    _rules = await loadCsvRenameRules(db);
    _plan = planCsvRenames(_titles, _rules);
    notifyListeners();
  }

  void setOn(bool value) {
    if (value == _on) return;
    _on = value;
    notifyListeners();
  }

  // Replaces the titles, after the Title column is assigned to another header.
  void setTitles(List<String> titles) {
    _titles = titles;
    _plan = planCsvRenames(_titles, _rules);
    notifyListeners();
  }
}

// Returns the category a renamed row takes from its rule: the rule's subcategory when it has one,
// else its category. Null when the rule sets none for the row, or the category is gone.
Future<TransactionCategory?> csvRuleCategory(
  FinanceDatabase db,
  CsvRowRename? rename,
) async {
  if (rename?.categoryFk == null) return null;
  if (rename!.subCategoryFk != null) {
    TransactionCategory? sub = await db.getCategoryInstanceOrNull(
      rename.subCategoryFk!,
    );
    if (sub != null) return sub;
  }
  return db.getCategoryInstanceOrNull(rename.categoryFk!);
}

// The switch "Apply rename rules to titles" of the column screen, with "N rules match M rows", a
// before-and-after preview of up to three titles, and a note that the file's categories win. It
// shows only when a rule renames a title of the file.
class CsvRenameRulesCard extends StatelessWidget {
  const CsvRenameRulesCard({
    required this.controller,
    required this.color,
    super.key,
  });

  final CsvRenameRulesController controller;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.visible) return SizedBox.shrink();
        CsvRenamePlan plan = controller.plan;
        Color faint = getColor(context, "textLight");
        return Padding(
          padding: const EdgeInsetsDirectional.only(bottom: 5),
          child: Container(
            key: ValueKey("csv-rename-rules"),
            padding: const EdgeInsetsDirectional.symmetric(
              vertical: 10,
              horizontal: 15,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadiusDirectional.circular(10),
              color: color,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Tappable(
                  color: Colors.transparent,
                  borderRadius: 8,
                  onTap: () => controller.setOn(!controller.on),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextFont(
                              text: "rename-csv-apply".tr(),
                              fontSize: 15,
                              maxLines: 3,
                            ),
                            TextFont(
                              key: ValueKey("csv-rename-rules-count"),
                              text: csvRenameCountText(plan),
                              fontSize: 13,
                              maxLines: 3,
                              textColor: faint,
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: 8),
                      PlatformSwitch(
                        value: controller.on,
                        onTap: () => controller.setOn(!controller.on),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 6),
                for (CsvRowRename row in plan.preview())
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 4),
                    child: CsvRenamePreviewRow(row: row, faded: !controller.on),
                  ),
                if (plan.anyCategory)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 6),
                    child: TextFont(
                      text: "rename-csv-category-wins".tr(),
                      fontSize: 12,
                      maxLines: 4,
                      textColor: faint,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// Returns "3 rules match 41 rows", "1 rule matches 5 rows" or "1 rule matches 1 row".
String csvRenameCountText(CsvRenamePlan plan) {
  if (plan.ruleCount == 1) {
    return plan.rowCount == 1
        ? "rename-csv-matches-one".tr()
        : "rename-csv-matches-one-rule".tr(
            namedArgs: {"rows": plan.rowCount.toString()},
          );
  }
  return "rename-csv-matches".tr(
    namedArgs: {
      "rules": plan.ruleCount.toString(),
      "rows": plan.rowCount.toString(),
    },
  );
}

// One title of the file and the name it takes: "ZIPRIDE *TRIP → ZipRide".
class CsvRenamePreviewRow extends StatelessWidget {
  const CsvRenamePreviewRow({required this.row, this.faded = false, super.key});

  final CsvRowRename row;
  // Whether the switch is off, so the row stays as it is.
  final bool faded;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    return Opacity(
      opacity: faded ? 0.5 : 1,
      child: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TextFont(
            text: row.title,
            fontSize: 14,
            maxLines: 2,
            textColor: faint,
          ),
          TextFont(
            text: "→ " + row.name,
            fontSize: 14,
            fontWeight: FontWeight.bold,
            maxLines: 2,
          ),
        ],
      ),
    );
  }
}
