import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart' show CapExtension;
import 'package:budget/pages/addTransactionPage.dart'
    show SelectSubcategoryChips;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/struct/ai/categorySuggester.dart' show CategorySuggestion;
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/categorySuggestion.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInputFormatter;

// Pieces of the rule editor (RR-05): the pattern as words or as text (RR-04), the guard messages of RR-11, the merchants
// that the pattern matches, and the category field.

// Returns typed text as the pattern field shows it: upper case, without diacritics. Every other character stays as it is
// typed, such as the ':' of a bank's text, which counts as a space on both sides. normalizePattern gives the pattern that
// is compared and saved.
String patternAsTyped(String text) => foldDiacritics(text).toUpperCase();

// Shows the pattern field with `patternAsTyped`. The cursor stays after the text typed before it.
class RenamePatternFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    String text = patternAsTyped(newValue.text);
    if (text == newValue.text) return newValue;
    int end = newValue.selection.isValid
        ? min(newValue.selection.extentOffset, newValue.text.length)
        : newValue.text.length;
    int cursor = patternAsTyped(newValue.text.substring(0, end)).length;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: min(cursor, text.length)),
    );
  }
}

// The guard messages under the pattern (§4.8, RR-11). They follow the pattern as it changes. Too short shows only when
// `showTooShort` allows it, because text is short while it is being typed. With `asksAgain`, too broad says that another
// tap on Save keeps the pattern.
class RenamePatternGuards extends StatelessWidget {
  const RenamePatternGuards({
    required this.check,
    required this.showTooShort,
    required this.asksAgain,
    super.key,
  });

  final PatternCheck check;
  final bool showTooShort;
  final bool asksAgain;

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
        if (check.tooBroad)
          RenameRuleNote(
            key: const ValueKey("rename-rule-too-broad"),
            text: (asksAgain ? "rename-rule-too-broad" : "rename-prompt-broad").tr(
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

// The pattern in the rule editor (RR-04): the words of a merchant key as chips, or the pattern as text
// (docs/features/merchant-rename-rules.md §4.3). Both change `controller`, and a link in the header switches between
// them. It opens with the chips when a choice of words makes the pattern, and with the text field otherwise. Without a
// merchant key there are no chips and no link.
class RenamePatternField extends StatefulWidget {
  const RenamePatternField({
    required this.controller,
    required this.merchantKeys,
    required this.check,
    required this.triedSave,
    required this.asksAgain,
    required this.onChanged,
    super.key,
  });

  // Holds the pattern as it is typed. normalizePattern gives the pattern that is compared and saved.
  final TextEditingController controller;
  // The merchant keys that the chips can show, the best first.
  final List<String> merchantKeys;
  final PatternCheck check;
  // Whether the user has pressed Save. Text that is too short shows its message from then on.
  final bool triedSave;
  // Whether a Save stopped because the pattern is too broad and needs a second tap.
  final bool asksAgain;
  final VoidCallback onChanged;

  @override
  State<RenamePatternField> createState() => _RenamePatternFieldState();
}

class _RenamePatternFieldState extends State<RenamePatternField> {
  final FocusNode focus = FocusNode();
  // The merchant key whose words show. Null while the pattern shows as text.
  late String? merchantKey = widget.merchantKeys
      .where((key) => tokensOfPattern(key, pattern) != null)
      .firstOrNull;

  String get pattern => normalizePattern(widget.controller.text);

  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  void editAsText() {
    setState(() => merchantKey = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) focus.requestFocus();
    });
  }

  void pickWords() {
    minimizeKeyboard(context);
    setState(() => merchantKey = keyForPattern(pattern, widget.merchantKeys));
  }

  void setPattern(String made) {
    widget.controller.value = TextEditingValue(
      text: made,
      selection: TextSelection.collapsed(offset: made.length),
    );
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    String? key = merchantKey;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header(),
        if (key == null) ...[
          TextInput(
            key: const ValueKey("rename-rule-pattern"),
            labelText: "rename-rule-pattern".tr(),
            controller: widget.controller,
            focusNode: focus,
            inputFormatters: [RenamePatternFormatter()],
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            onChanged: (_) => widget.onChanged(),
          ),
          RenameRuleNote(text: "rename-rule-pattern-help".tr()),
        ] else ...[
          RenamePatternWords(merchantKey: key, pattern: pattern, onChanged: setPattern),
          if (pattern.isNotEmpty) patternBox(),
        ],
        RenamePatternGuards(
          check: widget.check,
          showTooShort: widget.triedSave || (key != null && pattern.isNotEmpty),
          asksAgain: widget.asksAgain,
        ),
      ],
    );
  }

  // The pattern that the words make, in a box that a tap turns into the text field.
  Widget patternBox() => Padding(
    padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
    child: Tappable(
      color: externalCardFill(context),
      borderRadius: 15,
      onTap: editAsText,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 12),
        child: Text(
          wrappablePattern(pattern),
          key: const ValueKey("rename-pattern-value"),
          style: renameMonospaceStyle(context).copyWith(fontWeight: FontWeight.bold),
        ),
      ),
    ),
  );

  // "Pattern", with the link to the other way of editing it at the end of the line.
  Widget header() {
    bool words = merchantKey != null;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Flexible(child: RenameRuleSectionHeader(title: "rename-rule-pattern".tr())),
        if (words || widget.merchantKeys.isNotEmpty)
          Flexible(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: 16),
              child: RenameTextLink(
                key: ValueKey(words ? "rename-pattern-as-text" : "rename-pattern-as-words"),
                label: words ? "rename-rule-pattern-as-text".tr() : "rename-rule-pattern-as-words".tr(),
                onTap: words ? editAsText : pickWords,
              ),
            ),
          ),
      ],
    );
  }
}

// The words of a merchant key as chips, and "Starts with" or "Contains". A tap chooses a word or leaves it out, and at
// least one stays chosen. "Starts with" needs the first word: picking it chooses that word, and leaving the word out
// turns the pattern into "Contains" until the word is chosen again. A pattern that no choice of words makes shows
// without chosen words and stays as it is until the user taps one.
class RenamePatternWords extends StatefulWidget {
  const RenamePatternWords({
    required this.merchantKey,
    required this.pattern,
    required this.onChanged,
    super.key,
  });

  final String merchantKey;
  // A normalised pattern.
  final String pattern;
  // Called with the pattern that the chosen words make.
  final ValueChanged<String> onChanged;

  @override
  State<RenamePatternWords> createState() => _RenamePatternWordsState();
}

class _RenamePatternWordsState extends State<RenamePatternWords> {
  late List<RegExpMatch> tokens;
  // The indexes of the chosen words. Empty while the pattern is one that no choice of words makes.
  late Set<int> chosen;
  // The mode the user picked. "Starts with" holds only while the first word is chosen.
  late bool pickedStartsWith;
  // The pattern that the fields above stand for.
  late String shown;

  bool get startsWith => pickedStartsWith && (chosen.isEmpty || chosen.contains(0));

  @override
  void initState() {
    super.initState();
    readPattern();
  }

  @override
  void didUpdateWidget(RenamePatternWords oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.merchantKey != oldWidget.merchantKey || widget.pattern != shown) readPattern();
  }

  void readPattern() {
    shown = widget.pattern;
    tokens = merchantTokens(widget.merchantKey);
    chosen = tokensOfPattern(widget.merchantKey, shown) ?? {};
    pickedStartsWith = patternAnchoredAtStart(shown);
  }

  void choose(Set<int> next) {
    setState(() {
      chosen = next;
      shown = patternOfTokens(widget.merchantKey, chosen, startsWith: startsWith);
    });
    widget.onChanged(shown);
  }

  void tap(int i) {
    if (!chosen.contains(i)) {
      choose({...chosen, i});
    } else if (chosen.length > 1) {
      choose(chosen.difference({i}));
    }
  }

  void setStartsWith(bool value) {
    if (value == startsWith) return;
    pickedStartsWith = value;
    choose(value || chosen.isEmpty ? {...chosen, 0} : chosen);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
          child: chips(),
        ),
        SizedBox(height: 6),
        SelectChips<bool>(
          key: const ValueKey("rename-pattern-mode"),
          items: const [true, false],
          getLabel: (value) =>
              value ? "rename-prompt-starts-with".tr() : "rename-prompt-contains".tr(),
          getSelected: (value) => value == startsWith,
          onSelected: setStartsWith,
          allowMultipleSelected: false,
          wrapped: true,
        ),
      ],
    );
  }

  // The words as chips, with the characters between them faint. The chosen ones are filled.
  Widget chips() {
    ColorScheme colors = Theme.of(context).colorScheme;
    Color faint = getColor(context, "textLight");
    String key = widget.merchantKey;
    List<Widget> parts = [];
    void addPlain(String text) {
      if (text.trim().isEmpty) return;
      parts.add(Text(text.trim(), style: renameMonospaceStyle(context, color: faint)));
    }

    for (int i = 0; i < tokens.length; i++) {
      addPlain(key.substring(i == 0 ? 0 : tokens[i - 1].end, tokens[i].start));
      bool isChosen = chosen.contains(i);
      parts.add(
        Tappable(
          key: ValueKey("rename-pattern-token-$i"),
          color: isChosen ? colors.secondaryContainer : Colors.transparent,
          borderRadius: 8,
          onTap: () => tap(i),
          child: Container(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isChosen ? colors.primary : getColor(context, "textInactive").withValues(alpha: 0.6),
                width: 1.2,
              ),
            ),
            child: Text(
              tokens[i][0]!,
              style: renameMonospaceStyle(
                context,
                color: isChosen ? colors.onSecondaryContainer : null,
              ),
            ),
          ),
        ),
      );
    }
    addPlain(key.substring(tokens.last.end));
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: parts,
    );
  }
}

// The first merchants that the pattern matches, each with the name it shows now. The Matches button of the editor lists
// them all.
class RenameMatchedMerchants extends StatelessWidget {
  const RenameMatchedMerchants({required this.merchants, required this.data, super.key});

  final List<RenameMerchant> merchants;
  final RenameRuleData data;

  static const int shown = 3;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (RenameMerchant merchant in merchants.take(shown))
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: ExternalAmountRow(
                trailingShare: 0.5,
                leading: Text(merchant.key, style: renameMonospaceStyle(context)),
                trailing: TextFont(
                  text: "rename-prompt-now".tr(args: [merchant.nameNow(data.locationTokens)]),
                  fontSize: 13,
                  maxLines: 3,
                  textAlign: TextAlign.end,
                  textColor: faint,
                ),
              ),
            ),
          if (merchants.length > shown)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                text: "rename-prompt-more".tr(args: [(merchants.length - shown).toString()]),
                fontSize: 13,
                textColor: faint,
              ),
            ),
        ],
      ),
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
    this.suggestion,
    this.onSuggestion,
    super.key,
  });

  // Offered at the end of the row while there is no category. A tap fills it in.
  final CategorySuggestion? suggestion;
  final ValueChanged<CategorySuggestion>? onSuggestion;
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
          // The suggestion takes the space of "(Optional)".
          title: category == null && suggestion != null ? "category".tr().capitalizeFirst : "rename-rule-category".tr(),
          description: category?.name ?? "none".tr(),
          icon: externalIcon(Icons.category_outlined, Icons.category_rounded),
          afterWidget: category == null
              ? suggestion == null
                  ? null
                  : SuggestedCategoryChip(
                      suggestion: suggestion!,
                      onTap: () => onSuggestion?.call(suggestion!),
                    )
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
            textColor: change.renamedByRule ? null : getColor(context, "textInactive"),
          ),
        ],
      ),
    );
  }
}
