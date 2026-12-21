import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart'
    show MainAndSubcategory, selectCategorySequence;
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/renameNameField.dart';
import 'package:budget/pages/renameRules/renameRuleConflictPage.dart';
import 'package:budget/pages/renameRules/renameRuleEditorParts.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/externalImporter.dart' show renameRuleOf;
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/merchantNames.dart' show merchantNameChoices;
import 'package:budget/struct/renameRules.dart';
import 'package:budget/struct/titleSuggestions.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The rule editor, which is also the rule's page (RR-05). Without `rulePk` it makes a new rule,
// prefilled with the given pattern, name, account and examples. A save pops the saved rule's
// primary key, which the rule list uses to offer renaming past transactions.
class EditRenameRulePage extends StatefulWidget {
  const EditRenameRulePage({
    this.rulePk,
    this.initialPattern,
    this.initialName,
    this.externalAccountPk,
    this.examples = const [],
    super.key,
  });

  final String? rulePk;
  final String? initialPattern;
  final String? initialName;
  final String? externalAccountPk;
  final List<String> examples;

  @override
  State<EditRenameRulePage> createState() => _EditRenameRulePageState();
}

// What the editor shows for the rule as it stands: the guards, the external transactions it
// renames and the past titles it would rename.
class _DraftFacts {
  const _DraftFacts({
    required this.check,
    required this.rows,
    required this.pastTitles,
  });

  final PatternCheck check;
  final int rows;
  final int pastTitles;
}

class _EditRenameRulePageState extends State<EditRenameRulePage> {
  late final String pk = widget.rulePk ?? uuid.v4();
  final DateTime openedAt = DateTime.now();
  late final TextEditingController pattern = TextEditingController(
    text: normalizePattern(widget.initialPattern ?? ""),
  );
  late final TextEditingController name = TextEditingController(
    text: widget.initialName ?? "",
  );

  RenameRuleScreenData? screen;
  // The names the field suggests, built once per load.
  TitleSuggestionIndex suggestions = TitleSuggestionIndex();
  MerchantRenameRule? stored;
  bool filled = false;
  bool missing = false;
  bool busy = false;

  TransactionCategory? category;
  TransactionCategory? subCategory;
  // Whether the category was filled in by picking a name, so that picking another name may replace
  // it. A category the user chose is kept.
  bool categoryFromName = false;
  String? accountPk;
  int appliesTo =
      renameRuleAppliesToExternalRows | renameRuleAppliesToCsvImport;
  bool enabled = true;
  int priority = 0;
  RenameRuleOrigin origin = RenameRuleOrigin.manual;
  late List<String> examples = widget.examples;

  // Set by the first Save: the too-short message shows from then on.
  bool triedSave = false;
  // The pattern a Save warned about as too broad. Saving it again keeps it.
  String? broadWarningFor;

  String? factsKey;
  RenameRuleData? factsData;
  _DraftFacts? facts;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    pattern.dispose();
    name.dispose();
    super.dispose();
  }

  // Loads the rules and the user's data. The first load fills the fields from the stored rule.
  Future<void> load() async {
    RenameRuleScreenData next = await loadRenameRuleScreenData(database);
    if (!mounted) return;
    MerchantRenameRule? row = next.rows[pk];
    setState(() {
      screen = next;
      suggestions = TitleSuggestionIndex(
        ruleNames: [
          for (RenameRule r in next.data.rules)
            if (r.pk != pk) r.displayName,
        ],
        titles: [for (PastTitle t in next.data.titles) (t.title, t.date)],
        associatedTitles: next.associatedTitles,
        ruleCategories: {
          for (RenameRule r in next.data.rules)
            if (r.pk != pk && r.categoryFk != null)
              r.displayName: (main: r.categoryFk!, sub: r.subCategoryFk),
        },
        titleCategories: [
          for (PastTitle t in next.data.titles)
            if (t.categoryFk != null) (t.title, (main: t.categoryFk!, sub: t.subCategoryFk)),
        ],
        associatedCategories: next.associatedCategories,
      );
      if (widget.rulePk != null && row == null && !filled) missing = true;
      if (row != null) stored = row;
      if (!filled) fill(row, next);
    });
  }

  void fill(MerchantRenameRule? row, RenameRuleScreenData next) {
    filled = true;
    if (row == null) {
      String? account = widget.externalAccountPk;
      accountPk = next.accounts.containsKey(account) ? account : null;
      return;
    }
    pattern.text = row.pattern;
    name.text = row.displayName;
    category = next.categories[row.categoryFk];
    subCategory = next.categories[row.subCategoryFk];
    accountPk = row.externalAccountFk;
    appliesTo = row.appliesTo;
    enabled = row.enabled;
    priority = row.priority;
    origin = row.origin;
    examples = row.examples ?? const [];
  }

  // The rule as the editor shows it. Turning on a declined merchant makes it a manual rule.
  RenameRule get draft => RenameRule(
    pk: pk,
    pattern: normalizePattern(pattern.text),
    displayName: name.text.trim(),
    categoryFk: category?.categoryPk,
    subCategoryFk: category == null ? null : subCategory?.categoryPk,
    externalAccountFk: accountPk,
    appliesTo: appliesTo,
    origin: origin == RenameRuleOrigin.declined && enabled
        ? RenameRuleOrigin.manual
        : origin,
    enabled: enabled,
    priority: priority,
    examples: examples,
    dateCreated: stored?.dateCreated ?? openedAt,
  );

  // Whether the editor holds changes the database doesn't have. A new rule always does.
  bool get unsaved {
    MerchantRenameRule? row = stored;
    if (row == null) return true;
    RenameRule saved = renameRuleOf(row);
    RenameRule now = draft;
    return saved.pattern != now.pattern ||
        saved.displayName != now.displayName ||
        saved.categoryFk != now.categoryFk ||
        saved.subCategoryFk != now.subCategoryFk ||
        saved.externalAccountFk != now.externalAccountFk ||
        saved.appliesTo != now.appliesTo ||
        saved.enabled != now.enabled ||
        saved.origin != now.origin ||
        saved.priority != now.priority;
  }

  // Computes the guards and counts once per load and per change of the fields they read.
  _DraftFacts factsOf(RenameRule rule, RenameRuleData data) {
    String key = [
      rule.pattern,
      rule.externalAccountFk,
      rule.isActive,
      rule.displayName,
    ].join("\u0000");
    if (key != factsKey || !identical(data, factsData) || facts == null) {
      factsKey = key;
      factsData = data;
      facts = _DraftFacts(
        check: data.check(rule.pattern),
        rows: data.rowCount(rule),
        pastTitles: data.pastTitles(rule).length,
      );
    }
    return facts!;
  }

  // Runs the guards and the conflict check before a save. Returns the rule to save, or null when a
  // guard stopped it or the user went back from a conflict.
  Future<RenameRule?> prepare() async {
    RenameRuleScreenData? current = screen;
    if (current == null) return null;
    RenameRule rule = draft;
    PatternCheck check = current.data.check(rule.pattern);
    setState(() => triedSave = true);
    if (rule.pattern.isEmpty || rule.displayName.isEmpty || check.tooShort) {
      return null;
    }
    if (check.tooBroad && broadWarningFor != rule.pattern) {
      setState(() => broadWarningFor = rule.pattern);
      return null;
    }
    return settleConflicts();
  }

  static String otherPk(RenameRuleConflict conflict, String rulePk) =>
      conflict.winner.pk == rulePk ? conflict.loser.pk : conflict.winner.pk;

  // Returns the conflicts to show before saving `rule`. A conflict the stored rule already had and
  // that a priority settles was decided on the conflict page, so it doesn't show again.
  List<RenameRuleConflict> conflictsToShow(
    RenameRule rule,
    RenameRuleData data,
  ) {
    List<RenameRuleConflict> found = data.conflictsOf(rule);
    MerchantRenameRule? row = stored;
    if (row == null || found.isEmpty) return found;
    Set<String> settled = {
      for (RenameRuleConflict c in data.conflictsOf(renameRuleOf(row)))
        if (c.reason == RenameRuleOrderStep.priority) otherPk(c, rule.pk),
    };
    return [
      for (RenameRuleConflict c in found)
        if (!settled.contains(otherPk(c, rule.pk))) c,
    ];
  }

  // Shows each conflict the rule would take part in (RR-07) and applies the user's choice. Picking
  // this rule raises its priority in the editor; picking the other rule saves the other rule's
  // priority. Returns the rule to save, or null when the user went back or chose to edit a rule.
  Future<RenameRule?> settleConflicts() async {
    Set<String> shown = {};
    while (mounted) {
      RenameRuleData data = screen!.data;
      RenameRule rule = draft;
      RenameRuleConflict? conflict = conflictsToShow(
        rule,
        data,
      ).where((c) => !shown.contains(otherPk(c, rule.pk))).firstOrNull;
      if (conflict == null) return rule;
      shown.add(otherPk(conflict, rule.pk));
      RenameConflictChoice? choice = await RenameRuleScreens.conflict(
        context,
        conflict: conflict,
        data: data,
        beforeSave: true,
      );
      if (choice == null || !mounted) return null;
      RenameRule picked = switch (choice) {
        RenameConflictChoice.useWinner ||
        RenameConflictChoice.editWinner => conflict.winner,
        RenameConflictChoice.useLoser ||
        RenameConflictChoice.editLoser => conflict.loser,
      };
      if (choice == RenameConflictChoice.editWinner ||
          choice == RenameConflictChoice.editLoser) {
        if (picked.pk != rule.pk) {
          await pushRoute(context, EditRenameRulePage(rulePk: picked.pk));
          await load();
        }
        return null;
      }
      if (picked.pk == rule.pk) {
        setState(
          () => priority = priorityToWin([conflict.winner, conflict.loser]),
        );
      } else {
        await pickConflictWinner(database, conflict, picked);
        await load();
      }
    }
    return null;
  }

  // Writes the rule and refreshes the display names it touches. Returns true once saved.
  Future<bool> commit(RenameRule rule) async {
    MerchantRenameRule? row = stored;
    String patternText = _limit(rule.pattern);
    String nameText = _limit(rule.displayName);
    MerchantRenameRulesCompanion companion = row == null
        ? MerchantRenameRulesCompanion.insert(
            merchantRenameRulePk: Value(rule.pk),
            pattern: patternText,
            displayName: nameText,
            categoryFk: Value(rule.categoryFk),
            subCategoryFk: Value(rule.subCategoryFk),
            externalAccountFk: Value(rule.externalAccountFk),
            appliesTo: Value(rule.appliesTo),
            origin: rule.origin,
            enabled: Value(rule.enabled),
            priority: Value(rule.priority),
            examples: Value(rule.examples),
            dateCreated: Value(rule.dateCreated),
          )
        : row
              .toCompanion(false)
              .copyWith(
                pattern: Value(patternText),
                displayName: Value(nameText),
                categoryFk: Value(rule.categoryFk),
                subCategoryFk: Value(rule.subCategoryFk),
                externalAccountFk: Value(rule.externalAccountFk),
                appliesTo: Value(rule.appliesTo),
                origin: Value(rule.origin),
                enabled: Value(rule.enabled),
                priority: Value(rule.priority),
              );
    await saveRenameRule(database, companion, previous: row);
    MerchantRenameRule? saved = (await database.externalAccountsDao.getRules())
        .where((r) => r.merchantRenameRulePk == rule.pk)
        .firstOrNull;
    if (mounted) {
      setState(() {
        stored = saved;
        origin = saved?.origin ?? origin;
      });
    }
    return saved != null;
  }

  static String _limit(String text) =>
      text.substring(0, min(text.length, NAME_LIMIT));

  Future<void> save() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      RenameRule? rule = await prepare();
      if (rule == null || !mounted) return;
      if (await commit(rule) && mounted) popRoute(context, rule.pk);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> delete() async {
    MerchantRenameRule? row = stored;
    if (row == null) return;
    DeletePopupAction? answer = await openDeletePopup(
      context,
      title: "rename-rule-delete-title".tr(),
      subtitle: row.pattern + " → " + row.displayName,
      description: "rename-rule-delete-description".tr(),
    );
    if (answer != DeletePopupAction.Delete || !mounted) return;
    await deleteRenameRule(database, row);
    if (mounted) popRoute(context);
  }

  // Opens the past titles the rule would rename (RR-12). With unsaved changes, the guards and the
  // conflict check run first, and the preview saves the rule before it renames.
  Future<void> applyToPast() async {
    if (busy || screen == null) return;
    setState(() => busy = true);
    try {
      bool needsSave = unsaved;
      RenameRule? rule = needsSave ? await prepare() : draft;
      if (rule == null || !mounted) return;
      RenameRule ready = rule;
      await RenameRuleScreens.pastTransactions(
        context,
        rule: ready,
        data: screen!.data,
        saveFirst: needsSave ? () => commit(ready) : null,
      );
      await load();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> pickCategory() async {
    MainAndSubcategory picked = await selectCategorySequence(
      context,
      skipIfSet: false,
      selectedCategory: category,
      setSelectedCategory: (_) {},
      selectedSubCategory: subCategory,
      setSelectedSubCategory: (_) {},
      selectedIncomeInitial: null,
    );
    if (picked.main == null || !mounted) return;
    setState(() {
      category = picked.main;
      subCategory = picked.sub;
      categoryFromName = false;
    });
  }

  // Fills the category of a picked name when none is set, or when the last pick set it. A name
  // without a category leaves the field as it is.
  void fillCategoryOf(TitleSuggestion suggestion) {
    TitleCategory? wanted = suggestion.category;
    Map<String, TransactionCategory>? known = screen?.categories;
    if (wanted == null || known == null) return;
    TransactionCategory? main = known[wanted.main];
    if (main == null || (category != null && !categoryFromName)) return;
    setState(() {
      category = main;
      subCategory = known[wanted.sub];
      categoryFromName = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    RenameRuleScreenData? current = screen;
    bool ready = current != null && !missing;
    return PageFramework(
      title: widget.rulePk == null
          ? "rename-rule-new".tr()
          : "rename-rule-edit".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      actions: [
        if (stored != null)
          CustomPopupMenuButton(
            showButtons: true,
            keepOutFirst: true,
            items: [
              DropdownItemMenu(
                id: "delete-rename-rule",
                label: "delete".tr(),
                icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
                action: delete,
              ),
            ],
          ),
      ],
      staticOverlay: ready
          ? Align(
              alignment: AlignmentDirectional.bottomCenter,
              child: SaveBottomButton(
                key: const ValueKey("rename-rule-save"),
                label: "save".tr(),
                disabled:
                    busy ||
                    normalizePattern(pattern.text).isEmpty ||
                    name.text.trim().isEmpty,
                onTap: save,
              ),
            )
          : null,
      listWidgets: [
        if (missing)
          RenameRuleNote(text: "rename-rule-not-found".tr())
        else if (current != null)
          form(current),
      ],
    );
  }

  // Returns the names the merchants the rule matches show without a rule, the busiest merchant
  // first, then those of the texts the rule was learned from.
  List<String> merchantNamesOf(RenameRule rule, RenameRuleData data) {
    List<RenameMerchant> merchants = rule.pattern.isEmpty
        ? []
        : (data.merchantsMatching(rule)..sort((a, b) => b.rows.compareTo(a.rows)));
    return [
      for (String text in [
        for (RenameMerchant m in merchants.take(3))
          if (m.counterparty != null) m.counterparty!,
        ...examples,
      ])
        ...merchantNameChoices(text, locationTokens: data.locationTokens),
    ];
  }

  Widget form(RenameRuleScreenData current) {
    RenameRule rule = draft;
    _DraftFacts known = factsOf(rule, current.data);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextInput(
          key: const ValueKey("rename-rule-pattern"),
          labelText: "rename-rule-pattern".tr(),
          controller: pattern,
          inputFormatters: [RenamePatternFormatter()],
          textCapitalization: TextCapitalization.characters,
          autocorrect: false,
          onChanged: (_) => setState(() {}),
        ),
        RenameRuleNote(text: "rename-rule-pattern-help".tr()),
        RenamePatternGuards(
          check: known.check,
          showTooShort: triedSave,
          showTooBroad: broadWarningFor == rule.pattern,
        ),
        SizedBox(height: 12),
        RenameNameField(
          key: const ValueKey("rename-rule-name"),
          labelText: "name-placeholder".tr(),
          controller: name,
          index: suggestions,
          merchantNames: merchantNamesOf(rule, current.data),
          onPicked: fillCategoryOf,
          onChanged: () => setState(() {}),
        ),
        SizedBox(height: 8),
        RenameRuleCategoryField(
          category: category,
          subCategory: subCategory,
          onPick: pickCategory,
          onClear: () => setState(() {
            category = null;
            subCategory = null;
            categoryFromName = false;
          }),
          onSubCategory: (sub) => setState(
            () => subCategory = sub.categoryPk == subCategory?.categoryPk
                ? null
                : sub,
          ),
        ),
        RenameRuleSectionHeader(title: "account".tr()),
        accountChips(current),
        RenameRuleSectionHeader(title: "rename-rule-applies-to".tr()),
        appliesToChips(),
        SettingsContainerSwitch(
          key: const ValueKey("rename-rule-enabled"),
          title: "rename-rule-on".tr(),
          initialValue: enabled,
          icon: externalIcon(
            Icons.power_settings_new_outlined,
            Icons.power_settings_new_rounded,
          ),
          onSwitched: (value) => setState(() => enabled = value),
        ),
        if (origin == RenameRuleOrigin.declined && !enabled)
          RenameRuleNote(text: "rename-rule-declined-note".tr()),
        if (examples.isNotEmpty) ...learnedFrom(),
        SizedBox(height: 6),
        pastRow(known.pastTitles),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 18,
            vertical: 8,
          ),
          child: ExternalButtonRow(
            children: [
              Button(
                key: const ValueKey("rename-rule-test"),
                label: "rename-rule-test".tr(),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => RenameRuleScreens.tester(
                  context,
                  rule: draft,
                  data: current.data,
                ),
              ),
              Button(
                key: const ValueKey("rename-rule-matches"),
                label: externalCount("rename-rules-matches", known.rows),
                expandedLayout: true,
                color: Theme.of(context).colorScheme.secondaryContainer,
                textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                onTap: () => openBottomSheet(
                  context,
                  RenameRuleMatchesSheet(rule: draft, data: current.data),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: 110),
      ],
    );
  }

  Widget accountChips(RenameRuleScreenData current) {
    return SelectChips<String?>(
      key: const ValueKey("rename-rule-account"),
      items: [
        null,
        for (ExternalAccount a in current.accountList) a.externalAccountPk,
      ],
      getLabel: (pk) => pk == null
          ? "rename-rules-all-accounts".tr()
          : current.accounts[pk]?.name ?? pk,
      getSelected: (pk) => pk == accountPk,
      onSelected: (pk) => setState(() => accountPk = pk),
      allowMultipleSelected: false,
      wrapped: true,
    );
  }

  // The two targets of a rule. At least one stays on.
  Widget appliesToChips() {
    return SelectChips<int>(
      key: const ValueKey("rename-rule-applies-to"),
      items: const [
        renameRuleAppliesToExternalRows,
        renameRuleAppliesToCsvImport,
      ],
      getLabel: (bit) => bit == renameRuleAppliesToExternalRows
          ? "rename-rule-applies-external".tr()
          : "rename-rule-applies-csv".tr(),
      getSelected: (bit) => appliesTo & bit != 0,
      onSelected: (bit) {
        int next = appliesTo ^ bit;
        if (next != 0) setState(() => appliesTo = next);
      },
      wrapped: true,
    );
  }

  List<Widget> learnedFrom() {
    Color faint = externalSecondaryText(context);
    return [
      RenameRuleSectionHeader(title: "rename-rule-learned-from".tr()),
      for (String example in examples.take(5))
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 18,
            vertical: 2,
          ),
          child: Text(
            example,
            style: renameMonospaceStyle(context, color: faint),
          ),
        ),
    ];
  }

  // "Apply to past transactions" with the count of raw-looking titles the rule would rename.
  Widget pastRow(int count) {
    return SettingsContainer(
      key: const ValueKey("rename-rule-past"),
      title: "rename-rule-past".tr(),
      description: count == 0
          ? "rename-rule-past-none".tr()
          : externalCount("rename-rule-past-count", count),
      icon: externalIcon(Icons.history_outlined, Icons.history_rounded),
      afterWidget: count == 0
          ? null
          : Icon(
              externalIcon(
                Icons.chevron_right_outlined,
                Icons.chevron_right_rounded,
              ),
              color: Theme.of(context).colorScheme.secondary,
            ),
      onTap: count == 0 ? null : applyToPast,
    );
  }
}
