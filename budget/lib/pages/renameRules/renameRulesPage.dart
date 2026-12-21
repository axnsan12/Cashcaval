import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
import 'package:budget/pages/renameRules/historySuggestionsPage.dart';
import 'package:budget/pages/renameRules/renameRuleConflictPage.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The rule list (RR-01). With `externalAccountPk`, it opens filtered to that account's rules and
// the global ones.
class RenameRulesPage extends StatefulWidget {
  const RenameRulesPage({this.externalAccountPk, super.key});

  final String? externalAccountPk;

  @override
  State<RenameRulesPage> createState() => _RenameRulesPageState();
}

// Returns whether a rule matches the search: its pattern, its name, or one of the merchants it
// matches. Typed text also matches in its normalised form, so "café" finds CAFE LUNA.
bool renameRuleMatchesSearch(
  RenameRule rule,
  RenameRuleData data,
  String query,
) {
  String text = query.trim().toLowerCase();
  if (text.isEmpty) return true;
  String folded = normalizePattern(query).toLowerCase();
  bool hit(String? value) {
    if (value == null) return false;
    String lower = value.toLowerCase();
    return lower.contains(text) ||
        (folded.isNotEmpty && lower.contains(folded));
  }

  if (hit(rule.pattern) || hit(rule.displayName)) return true;
  return data
      .merchantsMatching(rule)
      .any((m) => hit(m.key) || hit(m.counterparty) || hit(m.displayName));
}

// What a long press on a rule picked.
enum _RuleAction { toggle, delete }

class _RenameRulesPageState extends State<RenameRulesPage> {
  late final StreamSubscription<List<MerchantRenameRule>> subscription;
  RenameRuleScreenData? screen;
  // The rules that suggestions from history propose (RR-08).
  List<HistorySuggestion> suggestions = const [];
  int generation = 0;
  String search = "";
  bool showOff = false;

  @override
  void initState() {
    super.initState();
    // The watch emits once on listening, which loads the page, and again after each rule change.
    subscription = database.externalAccountsDao.watchRules().listen(
      (_) => reload(),
    );
  }

  @override
  void dispose() {
    subscription.cancel();
    super.dispose();
  }

  // Loads the rules, the user's data and the suggestions from history, and shows them unless a
  // later load started meanwhile. Returns the screen data it loaded either way.
  Future<RenameRuleScreenData> reload() async {
    int current = ++generation;
    RenameRuleScreenData next = await loadRenameRuleScreenData(database);
    List<HistorySuggestion> suggested = await loadHistorySuggestions(database);
    if (mounted && current == generation) {
      setState(() {
        screen = next;
        suggestions = suggested;
      });
    }
    return next;
  }

  Future<void> openSuggestions() async {
    await pushRoute(context, const HistorySuggestionsPage());
    if (mounted) await reload();
  }

  bool inScope(RenameRule rule) =>
      widget.externalAccountPk == null ||
      rule.externalAccountFk == null ||
      rule.externalAccountFk == widget.externalAccountPk;

  // Opens a rule, or a new one without `rulePk`. After a save, offers to rename past transactions.
  Future<void> openEditor({String? rulePk}) async {
    dynamic saved = await pushRoute(
      context,
      EditRenameRulePage(
        rulePk: rulePk,
        externalAccountPk: rulePk == null ? widget.externalAccountPk : null,
      ),
    );
    RenameRuleScreenData next = await reload();
    if (saved is String) offerPastRename(saved, next);
  }

  // Shows "Rule saved. Rename N past transactions too?" when the saved rule has past titles to
  // rename (§4.9). Every save offers it, also one that changed nothing.
  void offerPastRename(String rulePk, RenameRuleScreenData next) {
    RenameRule? rule = next.data.rules.where((r) => r.pk == rulePk).firstOrNull;
    if (rule == null) return;
    int count = next.data.pastTitles(rule).length;
    if (count == 0) return;
    openSnackbar(
      SnackbarMessage(
        title: externalCount("rename-rules-saved-past", count),
        description: "rename-rules-tap-to-review".tr(),
        icon: renameRuleIcon(),
        timeout: const Duration(seconds: 7),
        onTap: () => reviewPastRename(rule, next.data),
      ),
    );
  }

  Future<void> reviewPastRename(RenameRule rule, RenameRuleData data) async {
    BuildContext? target = mounted ? context : navigatorKey.currentContext;
    if (target == null) return;
    await RenameRuleScreens.pastTransactions(target, rule: rule, data: data);
    if (mounted) await reload();
  }

  // Opens the conflict page from a red chip and applies the choice.
  Future<void> resolveConflict(RenameRuleConflict conflict) async {
    RenameRuleScreenData? current = screen;
    if (current == null) return;
    RenameConflictChoice? choice = await RenameRuleScreens.conflict(
      context,
      conflict: conflict,
      data: current.data,
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case RenameConflictChoice.useWinner:
        await pickConflictWinner(database, conflict, conflict.winner);
      case RenameConflictChoice.useLoser:
        await pickConflictWinner(database, conflict, conflict.loser);
      case RenameConflictChoice.editWinner:
        await openEditor(rulePk: conflict.winner.pk);
      case RenameConflictChoice.editLoser:
        await openEditor(rulePk: conflict.loser.pk);
    }
    if (mounted) await reload();
  }

  // Turn off or on, or Delete after asking.
  Future<void> showActions(RenameRule rule) async {
    dynamic action = await openBottomSheet(
      context,
      RenameRuleActionsSheet(rule: rule),
    );
    MerchantRenameRule? row = screen?.rows[rule.pk];
    if (action is! _RuleAction || row == null || !mounted) return;
    if (action == _RuleAction.toggle) {
      await saveRenameRule(
        database,
        row.toCompanion(false).copyWith(enabled: Value(!row.enabled)),
        previous: row,
      );
    } else {
      DeletePopupAction? answer = await openDeletePopup(
        context,
        title: "rename-rule-delete-title".tr(),
        subtitle: row.pattern + " → " + row.displayName,
        description: rule.isDeclined
            ? "rename-rules-delete-declined-description".tr()
            : "rename-rule-delete-description".tr(),
      );
      if (answer != DeletePopupAction.Delete) return;
      await deleteRenameRule(database, row);
    }
    if (mounted) await reload();
  }

  @override
  Widget build(BuildContext context) {
    RenameRuleScreenData? current = screen;
    return PageFramework(
      title: "rename-rules-page-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      floatingActionButton: AnimateFABDelayed(
        fab: AddFAB(
          key: const ValueKey("rename-rules-add"),
          tooltip: "rename-rule-new".tr(),
          onTap: () => openEditor(),
        ),
      ),
      listWidgets: [
        searchField(),
        if (suggestions.isNotEmpty)
          HistorySuggestionsTile(
            key: const ValueKey("rename-rules-suggestions"),
            count: suggestions.length,
            onTap: openSuggestions,
          ),
        if (current != null) ...sections(current),
        SizedBox(height: 90),
      ],
    );
  }

  Widget searchField() {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 4),
      child: TextInput(
        key: const ValueKey("rename-rules-search"),
        labelText: "rename-rules-search".tr(),
        icon: externalIcon(Icons.search_outlined, Icons.search_rounded),
        onChanged: (value) => setState(() => search = value),
        onSubmitted: (value) => setState(() => search = value),
      ),
    );
  }

  // "Rules" with the active rules, then the collapsed "Off and declined" section.
  List<Widget> sections(RenameRuleScreenData current) {
    List<RenameRule> shown = [
      for (RenameRule rule in current.data.rules)
        if (inScope(rule) &&
            renameRuleMatchesSearch(rule, current.data, search))
          rule,
    ]..sort(_byName);
    List<RenameRule> active = [
      for (RenameRule r in shown)
        if (r.isActive) r,
    ];
    List<RenameRule> off = [
      for (RenameRule r in shown)
        if (!r.isActive) r,
    ];
    String? accountName = current.accounts[widget.externalAccountPk]?.name;
    return [
      if (accountName != null)
        RenameRuleNote(
          text: "rename-rules-for-account".tr(args: [accountName]),
        ),
      RenameRuleSectionHeader(title: "rename-rules-rules".tr()),
      if (active.isEmpty)
        NoResults(
          message: search.trim().isEmpty
              ? "rename-rules-none".tr()
              : "rename-rules-no-match".tr(),
        ),
      for (RenameRule rule in active) row(rule, current),
      if (off.isNotEmpty) ...[
        RenameRulesOffHeader(
          count: off.length,
          expanded: showOff,
          onTap: () => setState(() => showOff = !showOff),
        ),
        if (showOff)
          for (RenameRule rule in off) row(rule, current),
      ],
    ];
  }

  Widget row(RenameRule rule, RenameRuleScreenData current) {
    return RenameRuleRow(
      key: ValueKey("rename-rule-row-" + rule.pk),
      rule: rule,
      screen: current,
      onTap: () => openEditor(rulePk: rule.pk),
      onLongPress: () => showActions(rule),
      onConflict: resolveConflict,
    );
  }

  static int _byName(RenameRule a, RenameRule b) {
    int byName = a.displayName.toLowerCase().compareTo(
      b.displayName.toLowerCase(),
    );
    return byName != 0 ? byName : a.pattern.compareTo(b.pattern);
  }
}

// One rule of the list: "ZIPRIDE* → ZipRide", then chips for its account, category, origin, match
// count and conflict. The Conflict chip opens the conflict page.
class RenameRuleRow extends StatelessWidget {
  const RenameRuleRow({
    required this.rule,
    required this.screen,
    required this.onTap,
    required this.onLongPress,
    required this.onConflict,
    super.key,
  });

  final RenameRule rule;
  final RenameRuleScreenData screen;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final ValueChanged<RenameRuleConflict> onConflict;

  @override
  Widget build(BuildContext context) {
    RenameRuleConflict? conflict = rule.isActive
        ? screen.conflictOf(rule.pk)
        : null;
    String? category = renameRuleCategoryName(rule, screen.categories);
    Color grey = renameChipGrey(context);
    return Tappable(
      onTap: onTap,
      onLongPress: onLongPress,
      color: Colors.transparent,
      borderRadius: 12,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 18,
          vertical: 9,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RenameRuleLine(pattern: rule.pattern, name: rule.displayName),
            SizedBox(height: 5),
            Wrap(
              spacing: 5,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                RenameRuleChip(
                  label: renameRuleAccountName(rule, screen.accountNames),
                  color: grey,
                ),
                if (category != null)
                  RenameRuleChip(
                    label: category,
                    color: renameChipCategory(
                      screen.categories[rule.categoryFk],
                      context,
                    ),
                  ),
                RenameRuleChip(
                  label: renameRuleOriginName(rule.origin),
                  color: Theme.of(context).colorScheme.primary,
                ),
                if (!rule.enabled && !rule.isDeclined)
                  RenameRuleChip(label: "rename-rules-off".tr(), color: grey),
                if (!rule.isDeclined)
                  RenameRuleChip(
                    key: ValueKey("rename-rule-matches-" + rule.pk),
                    label: externalCount(
                      "rename-rules-matches",
                      screen.data.rowCount(rule),
                    ),
                    color: getColor(context, "incomeAmount"),
                  ),
                if (conflict != null)
                  RenameRuleChip(
                    key: ValueKey("rename-rule-conflict-" + rule.pk),
                    label: "rename-rules-conflict".tr(),
                    color: getColor(context, "expenseAmount"),
                    onTap: () => onConflict(conflict),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// "Off and Declined (2)" with a chevron that turns when the section opens.
class RenameRulesOffHeader extends StatelessWidget {
  const RenameRulesOffHeader({
    required this.count,
    required this.expanded,
    required this.onTap,
    super.key,
  });

  final int count;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      key: const ValueKey("rename-rules-off-header"),
      onTap: onTap,
      color: Colors.transparent,
      borderRadius: 12,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(top: 6),
        child: Row(
          children: [
            Expanded(
              child: RenameRuleSectionHeader(
                title: "rename-rules-off-and-declined".tr(
                  args: [count.toString()],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 14, top: 10),
              child: AnimatedRotation(
                turns: expanded ? 0.5 : 0,
                duration: const Duration(milliseconds: 200),
                child: Icon(
                  externalIcon(
                    Icons.expand_more_outlined,
                    Icons.expand_more_rounded,
                  ),
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// The long-press menu of a rule: Turn off or on, and Delete. A declined merchant offers Delete only;
// turning it into a rule goes through the editor. Pops the action.
class RenameRuleActionsSheet extends StatelessWidget {
  const RenameRuleActionsSheet({required this.rule, super.key});

  final RenameRule rule;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: rule.displayName,
      subtitle: rule.pattern,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!rule.isDeclined)
            SettingsContainer(
              key: const ValueKey("rename-rule-action-toggle"),
              title: rule.enabled
                  ? "turn-off".tr()
                  : "rename-rules-turn-on".tr(),
              icon: rule.enabled
                  ? externalIcon(
                      Icons.toggle_off_outlined,
                      Icons.toggle_off_rounded,
                    )
                  : externalIcon(
                      Icons.toggle_on_outlined,
                      Icons.toggle_on_rounded,
                    ),
              onTap: () => popRoute(context, _RuleAction.toggle),
            ),
          SettingsContainer(
            key: const ValueKey("rename-rule-action-delete"),
            title: "delete".tr(),
            icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
            onTap: () => popRoute(context, _RuleAction.delete),
          ),
        ],
      ),
    );
  }
}

// The Rename Rules row of an external account's page: the count of rules that apply to the
// account, its own and the global ones, opening the rule list for the account.
class RenameRulesAccountRow extends StatefulWidget {
  const RenameRulesAccountRow({required this.externalAccountPk, super.key});

  final String externalAccountPk;

  @override
  State<RenameRulesAccountRow> createState() => _RenameRulesAccountRowState();
}

class _RenameRulesAccountRowState extends State<RenameRulesAccountRow> {
  late final Stream<List<MerchantRenameRule>> rules = database
      .externalAccountsDao
      .watchRules();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<MerchantRenameRule>>(
      stream: rules,
      builder: (context, snapshot) {
        int count = (snapshot.data ?? const [])
            .where(
              (r) =>
                  r.origin != RenameRuleOrigin.declined &&
                  (r.externalAccountFk == null ||
                      r.externalAccountFk == widget.externalAccountPk),
            )
            .length;
        return SettingsContainer(
          key: const ValueKey("external-account-rename-rules"),
          title: "rename-rules-row-title".tr(),
          description: count == 0
              ? "rename-rules-count-none".tr()
              : externalCount("rename-rules-count", count),
          icon: renameRuleIcon(),
          onTap: () => pushRoute(
            context,
            RenameRulesPage(externalAccountPk: widget.externalAccountPk),
          ),
        );
      },
    );
  }
}
