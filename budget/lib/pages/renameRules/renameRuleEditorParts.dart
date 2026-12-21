import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/addTransactionPage.dart'
    show SelectSubcategoryChips;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Pieces of the rule editor (RR-05): the pattern as it is typed, the guard messages of RR-11, the
// category field and the sheet of matched merchants.

// Returns typed text as a pattern (§6.2), keeping one trailing space so the next word can follow.
// normalizePattern gives the pattern that is saved.
String normalizePatternAsTyped(String text) {
  String pattern = normalizePattern(text);
  bool trailingSpace =
      pattern.isNotEmpty && foldMerchantText(text).endsWith(' ');
  return trailingSpace ? pattern + ' ' : pattern;
}

// Normalises the pattern field as the user types: upper case, no diacritics, and only the
// characters of a merchant key. The cursor stays after the text typed before it.
class RenamePatternFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    String text = normalizePatternAsTyped(newValue.text);
    if (text == newValue.text) return newValue;
    int end = newValue.selection.isValid
        ? min(newValue.selection.extentOffset, newValue.text.length)
        : newValue.text.length;
    int cursor = normalizePatternAsTyped(newValue.text.substring(0, end))
        .length;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: min(cursor, text.length)),
    );
  }
}

// The guard messages under the pattern (§4.8, RR-11). Too short shows once the user tried to save,
// too broad once a Save asked for the second tap, and declined merchants as soon as they match.
class RenamePatternGuards extends StatelessWidget {
  const RenamePatternGuards({
    required this.check,
    required this.showTooShort,
    required this.showTooBroad,
    super.key,
  });

  final PatternCheck check;
  final bool showTooShort;
  final bool showTooBroad;

  @override
  Widget build(BuildContext context) {
    int share = check.merchantKeyCount == 0
        ? 0
        : (check.matchedKeys.length * 100 / check.merchantKeyCount).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTooShort && check.tooShort)
          RenameRuleNote(
            key: const ValueKey("rename-rule-too-short"),
            text: "rename-rule-too-short".tr(),
            color: getColor(context, "expenseAmount"),
          ),
        if (showTooBroad && check.tooBroad)
          RenameRuleNote(
            key: const ValueKey("rename-rule-too-broad"),
            text: "rename-rule-too-broad".tr(
              args: [check.matchedKeys.length.toString(), share.toString()],
            ),
            color: getColor(context, "warningOrange"),
          ),
        if (check.declinedKeys.isNotEmpty)
          RenameRuleNote(
            key: const ValueKey("rename-rule-declined-keys"),
            text: "rename-rule-declined-keys".tr(
              args: [check.declinedKeys.join(", ")],
            ),
            color: getColor(context, "warningOrange"),
          ),
      ],
    );
  }
}

// The optional category and subcategory of a rule, with the note that it wins over associated
// titles. A tap picks the category with the app's category picker; the subcategory chips follow.
class RenameRuleCategoryField extends StatelessWidget {
  const RenameRuleCategoryField({
    required this.category,
    required this.subCategory,
    required this.onPick,
    required this.onClear,
    required this.onSubCategory,
    super.key,
  });

  final TransactionCategory? category;
  final TransactionCategory? subCategory;
  final VoidCallback onPick;
  final VoidCallback onClear;
  final ValueChanged<TransactionCategory> onSubCategory;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsContainer(
          key: const ValueKey("rename-rule-category"),
          title: "rename-rule-category".tr(),
          description: category?.name ?? "none".tr(),
          icon: externalIcon(Icons.category_outlined, Icons.category_rounded),
          afterWidget: category == null
              ? null
              : IconButton(
                  key: const ValueKey("rename-rule-remove-category"),
                  tooltip: "rename-rule-remove-category".tr(),
                  onPressed: onClear,
                  icon: Icon(
                    externalIcon(Icons.close_outlined, Icons.close_rounded),
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                ),
          onTap: onPick,
        ),
        if (category != null)
          SelectSubcategoryChips(
            selectedCategoryPk: category!.categoryPk,
            selectedSubCategoryPk: subCategory?.categoryPk,
            setSelectedSubCategory: onSubCategory,
            padding: const EdgeInsetsDirectional.only(bottom: 4),
          ),
        RenameRuleNote(text: "rename-rule-category-help".tr()),
      ],
    );
  }
}

// The merchants a rule matches (the "Matches N" button of RR-05): each key with what the rule does
// to it, "Now Zipride → will be ZipRide", or why it stays.
class RenameRuleMatchesSheet extends StatelessWidget {
  const RenameRuleMatchesSheet({
    required this.rule,
    required this.data,
    super.key,
  });

  final RenameRule rule;
  final RenameRuleData data;

  @override
  Widget build(BuildContext context) {
    List<RenameMerchantChange> changes = data.changes(rule);
    return PopupFramework(
      title: "rename-rule-matched-merchants".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (changes.isEmpty)
            TextFont(
              text: "rename-rule-matches-none".tr(),
              fontSize: 15,
              maxLines: 5,
              textColor: getColor(context, "textLight"),
            ),
          for (RenameMerchantChange change in changes)
            RenameMerchantChangeRow(change: change),
        ],
      ),
    );
  }
}

// Returns what a rule does to one merchant: "Now Zipride → will be ZipRide", "Stays FreshMart:
// FRESHMART* wins", or "Stays Zipride: this rule is off".
String renameChangeText(RenameMerchantChange change) {
  if (change.renamedByRule) {
    return "rename-rule-will-be".tr(args: [change.now, change.willBe]);
  }
  RenameRule? winner = change.winner;
  if (winner == null) {
    return change.rule.isActive
        ? "rename-rule-stays-plain".tr(args: [change.now])
        : "rename-rule-stays-off".tr(args: [change.now]);
  }
  return "rename-rule-stays".tr(args: [change.now, winner.pattern]);
}

class RenameMerchantChangeRow extends StatelessWidget {
  const RenameMerchantChangeRow({required this.change, super.key});

  final RenameMerchantChange change;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(change.merchant.key, style: renameMonospaceStyle(context)),
          SizedBox(height: 2),
          TextFont(
            text:
                renameChangeText(change) +
                " · " +
                externalCount(
                  "external-account-transaction-count",
                  change.merchant.rows,
                ),
            fontSize: 14,
            maxLines: 5,
            textColor: change.renamedByRule ? null : faint,
          ),
        ],
      ),
    );
  }
}
