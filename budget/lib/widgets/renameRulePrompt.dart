import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show SelectText;
import 'package:budget/pages/external/externalAccountCards.dart'
    show ExternalButtonRow;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
import 'package:budget/pages/renameRules/renamePastTransactionsPage.dart';
import 'package:budget/pages/renameRules/renameRuleConflictPage.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRulePromptStore.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Learning a rename rule from an edit (docs/features/merchant-rename-rules.md §4.2, §6.4): the
// prompt (RR-02), the pattern editor (RR-04) and the "Rename all" snackbar (RR-03).
//
// Entry points:
// - offerRenameRule: call it after saving a transaction created from an external transaction
//   (EA-26), with the external transaction, the title the page started with (its display name) and
//   the title saved. It opens the prompt. With `snackbar: true` it shows "Renamed to ZipRide.
//   Rename all ZIPRIDE*?" instead, and a tap on it opens the prompt.
// - offerRenameRuleForTransaction: call it after the title of an existing Cashcaval transaction
//   changes. It finds the external transaction linked to it and runs offerRenameRule with the
//   snackbar (RR-03). A transaction without a link gets nothing.
// - renameMerchant: "Rename merchant" on an external transaction (EA-23). It asks for the new name,
//   then opens the prompt. When §6.4 offers no pattern, it opens the rule editor prefilled instead.
// The first two do nothing when §6.4 finds no offer (a typed title, a person, a declined merchant)
// or when the merchant was answered "Just this one" in the last 30 days. They may run after the
// calling page has closed: without a mounted context they use the app's navigator.

// Offers a rule after a rename tied to an external transaction (§4.2). `oldTitle` is the title
// before the rename and `newTitle` the title saved; `categoryPk` and `subCategoryPk` are the
// category the user chose, which "Also set category" offers to the rule.
Future<void> offerRenameRule(
  BuildContext context, {
  required String externalTransactionPk,
  required String oldTitle,
  required String newTitle,
  String? categoryPk,
  String? subCategoryPk,
  bool snackbar = false,
}) async {
  if (oldTitle.trim() == newTitle.trim()) return;
  RenameRuleOffer? offer = await loadRenameRuleOffer(
    database,
    externalTransactionPk: externalTransactionPk,
    oldTitle: oldTitle,
    newTitle: newTitle,
    categoryPk: categoryPk,
    subCategoryPk: subCategoryPk,
  );
  if (offer == null || renamePromptSnoozed(offer.key)) return;
  if (snackbar) {
    showRenameAllSnackbar(offer);
    return;
  }
  BuildContext? target = context.mounted ? context : navigatorKey.currentContext;
  if (target == null) return;
  await openRenameRulePrompt(target, offer);
}

// Offers a rule after the title of a Cashcaval transaction changed, when an external transaction is
// linked to it (RR-03).
Future<void> offerRenameRuleForTransaction(
  BuildContext context, {
  required String transactionPk,
  required String oldTitle,
  required String newTitle,
  String? categoryPk,
  String? subCategoryPk,
}) async {
  if (oldTitle.trim() == newTitle.trim()) return;
  String? externalTransactionPk = await externalTransactionLinkedTo(
    database,
    CashcavalEntryRef(transactionPk: transactionPk),
  );
  if (externalTransactionPk == null) return;
  await offerRenameRule(
    context,
    externalTransactionPk: externalTransactionPk,
    oldTitle: oldTitle,
    newTitle: newTitle,
    categoryPk: categoryPk,
    subCategoryPk: subCategoryPk,
    snackbar: true,
  );
}

// "Rename merchant" on an external transaction (EA-23): asks for the new name, then opens the
// prompt. "Just this one" doesn't apply here, so the prompt offers Cancel instead.
Future<void> renameMerchant(
  BuildContext context, {
  required String externalTransactionPk,
}) async {
  ExternalTransaction? x = await database.externalAccountsDao.getTransaction(
    externalTransactionPk,
  );
  if (x == null || !context.mounted) return;
  String raw = (x.counterparty ?? "").trim();
  String current = (x.displayName ?? raw).trim();
  dynamic typed = await openBottomSheet(
    context,
    popupWithKeyboard: true,
    PopupFramework(
      title: "rename-prompt-rename-merchant".tr(),
      subtitle: raw.isEmpty ? null : raw,
      child: SelectText(
        key: const ValueKey("rename-merchant-name"),
        setSelectedText: (_) {},
        selectedText: current,
        labelText: "rename-prompt-new-name".tr(),
        buttonLabel: "next".tr(),
        textCapitalization: TextCapitalization.words,
      ),
    ),
  );
  if (typed is! String || !context.mounted) return;
  String name = typed.trim();
  if (name.isEmpty || name == current) return;
  RenameRuleOffer? offer = await loadRenameRuleOffer(
    database,
    externalTransactionPk: externalTransactionPk,
    newTitle: name,
    source: RenameOfferSource.merchant,
  );
  if (!context.mounted) return;
  if (offer != null) {
    await openRenameRulePrompt(context, offer);
    return;
  }
  String key = x.merchantKey ?? normalizeMerchant(raw);
  await pushRoute(
    context,
    EditRenameRulePage(
      initialPattern: learnPattern(key, name) ?? key,
      initialName: name,
      examples: [if (raw.isNotEmpty) raw],
    ),
  );
}

// Shows "Renamed to ZipRide. Rename all ZIPRIDE*?"; a tap opens the prompt (RR-03).
void showRenameAllSnackbar(RenameRuleOffer offer) {
  openSnackbar(
    SnackbarMessage(
      title: "rename-prompt-snackbar".tr(
        namedArgs: {"name": offer.newName, "pattern": offer.proposal.pattern},
      ),
      description: "rename-prompt-snackbar-action".tr(),
      icon: renameRuleIcon(),
      timeout: const Duration(seconds: 7),
      onTap: () {
        BuildContext? target = navigatorKey.currentContext;
        if (target != null) openRenameRulePrompt(target, offer);
      },
    ),
  );
}

// Opens the learning prompt (RR-02) for an offer.
Future<void> openRenameRulePrompt(BuildContext context, RenameRuleOffer offer) =>
    openBottomSheet(
      context,
      fullSnap: true,
      RenameRulePromptSheet(offer: offer),
    );

// What the prompt shows for the rule as it stands: the guards, the external transactions it renames
// and the past titles it may rename.
class _PromptFacts {
  const _PromptFacts({
    required this.check,
    required this.rows,
    required this.pastTitles,
  });

  final PatternCheck check;
  final int rows;
  final List<PastTitle> pastTitles;
}

// The learning prompt (RR-02): "Rename all ZIPRIDE* to ZipRide?" with the merchant text, the
// pattern and Edit Pattern (RR-04), the rows it matches, the past transactions it may rename, the
// category and the accounts. Create Rule stores a learned rule, Just This One waits 30 days before
// asking about the merchant again, and Never for This Merchant stores a declined rule. A merchant
// the user named several ways starts on Just This One.
class RenameRulePromptSheet extends StatefulWidget {
  const RenameRulePromptSheet({required this.offer, super.key});

  final RenameRuleOffer offer;

  @override
  State<RenameRulePromptSheet> createState() => _RenameRulePromptSheetState();
}

class _RenameRulePromptSheetState extends State<RenameRulePromptSheet> {
  late final String pk = uuid.v4();
  final DateTime openedAt = DateTime.now();
  late String pattern = widget.offer.proposal.pattern;
  late bool setCategory = widget.offer.categoryDiffers;
  late RenameRuleData data = widget.offer.data;
  late List<MerchantRenameRule> rows = widget.offer.rows.values.toList();
  bool onlyAccount = false;
  bool renamePast = false;
  // The past transactions ticked on Show. Null ticks every one.
  Set<String>? pickedPast;
  // Raised when the user picks this rule on the conflict page.
  int priority = 0;
  // The pattern a Create warned about as too broad. Creating it again keeps it.
  String? broadWarningFor;
  bool working = false;

  String? factsKey;
  _PromptFacts? facts;

  RenameRuleOffer get offer => widget.offer;
  bool get forMerchant => offer.source == RenameOfferSource.merchant;

  RenameRule get draft => RenameRule(
    pk: pk,
    pattern: pattern,
    displayName: offer.newName,
    categoryFk: setCategory ? offer.category?.categoryPk : null,
    subCategoryFk: setCategory ? offer.subCategory?.categoryPk : null,
    externalAccountFk: onlyAccount ? offer.external.externalAccountFk : null,
    origin: RenameRuleOrigin.learned,
    priority: priority,
    examples: [if (offer.merchantText.isNotEmpty) offer.merchantText],
    dateCreated: openedAt,
  );

  // Computes the guards and counts once per pattern, account and load of the data.
  _PromptFacts factsOf(RenameRule rule) {
    String key = [
      rule.pattern,
      rule.externalAccountFk,
      identityHashCode(data),
    ].join("\u0000");
    if (key != factsKey || facts == null) {
      factsKey = key;
      facts = _PromptFacts(
        check: data.check(rule.pattern),
        rows: data.rowCount(rule),
        pastTitles: data.pastTitles(rule),
      );
    }
    return facts!;
  }

  // Returns the ticked past transactions among the titles.
  List<String> pickedOf(List<PastTitle> titles) => [
    for (PastTitle t in titles)
      if (pickedPast?.contains(t.pk) ?? true) t.pk,
  ];

  Future<void> reloadData() async {
    RenameRuleData next = await loadRenameRuleData(database);
    List<MerchantRenameRule> stored = await database.externalAccountsDao.getRules();
    if (mounted) {
      setState(() {
        data = next;
        rows = stored;
      });
    }
  }

  Future<void> editPattern() async {
    dynamic picked = await openBottomSheet(
      context,
      fullSnap: true,
      RenamePatternSheet(merchantKey: offer.key, rule: draft, data: data),
    );
    if (picked is! String || picked == pattern || !mounted) return;
    setState(() {
      pattern = picked;
      pickedPast = null;
      priority = 0;
    });
  }

  Future<void> showPast(List<PastTitle> titles) async {
    Set<String>? ticked = await pickRenamePastTransactions(
      context,
      rule: draft,
      titles: titles,
      ticked: pickedPast,
    );
    if (ticked == null || !mounted) return;
    setState(() {
      pickedPast = ticked;
      renamePast = ticked.isNotEmpty;
    });
  }

  void togglePast() => setState(() {
    renamePast = !renamePast;
    if (renamePast && pickedPast != null && pickedPast!.isEmpty) {
      pickedPast = null;
    }
  });

  static String otherPk(RenameRuleConflict conflict, String rulePk) =>
      conflict.winner.pk == rulePk ? conflict.loser.pk : conflict.winner.pk;

  // Shows each conflict the new rule would take part in (RR-07) and applies the choice, as the rule
  // editor does before a save. Picking this rule raises its priority; picking the other rule saves
  // the other rule's priority. Returns whether the rule may be created.
  Future<bool> settleConflicts() async {
    Set<String> shown = {};
    while (mounted) {
      RenameRule rule = draft;
      RenameRuleConflict? conflict = data
          .conflictsOf(rule)
          .where((c) => !shown.contains(otherPk(c, rule.pk)))
          .firstOrNull;
      if (conflict == null) return true;
      shown.add(otherPk(conflict, rule.pk));
      RenameConflictChoice? choice = await RenameRuleScreens.conflict(
        context,
        conflict: conflict,
        data: data,
        beforeSave: true,
      );
      if (choice == null || !mounted) return false;
      RenameRule picked = switch (choice) {
        RenameConflictChoice.useWinner ||
        RenameConflictChoice.editWinner => conflict.winner,
        RenameConflictChoice.useLoser ||
        RenameConflictChoice.editLoser => conflict.loser,
      };
      if (choice == RenameConflictChoice.editWinner ||
          choice == RenameConflictChoice.editLoser) {
        if (picked.pk == rule.pk) {
          await editPattern();
        } else {
          await pushRoute(context, EditRenameRulePage(rulePk: picked.pk));
          await reloadData();
        }
        return false;
      }
      if (picked.pk == rule.pk) {
        setState(
          () => priority = priorityToWin([conflict.winner, conflict.loser]),
        );
      } else {
        await pickConflictWinner(database, conflict, picked);
        await reloadData();
      }
    }
    return false;
  }

  // Creates the rule, or gives an active rule of the same pattern the new name, and renames the
  // ticked past transactions when the switch is on. A pattern that is too broad needs a second tap.
  Future<void> create() async {
    if (working) return;
    RenameRule rule = draft;
    PatternCheck check = data.check(rule.pattern);
    if (check.tooShort) return;
    if (check.tooBroad && broadWarningFor != rule.pattern) {
      setState(() => broadWarningFor = rule.pattern);
      return;
    }
    setState(() => working = true);
    try {
      MerchantRenameRule? existing = activeRuleWithPattern(
        rows,
        rule.pattern,
        rule.externalAccountFk,
      );
      if (existing == null) {
        if (!await settleConflicts() || !mounted) return;
        rule = draft;
      }
      List<String> past = renamePast ? pickedOf(data.pastTitles(rule)) : const [];
      RenameRule saved = await saveLearnedRule(database, rule, existing: existing);
      PastRename? renamed = past.isEmpty
          ? null
          : await renamePastTransactions(database, saved, past);
      if (mounted) popRoute(context, true);
      if (renamed != null && renamed.count > 0) {
        showPastRenameUndo(renamed);
      } else {
        openSnackbar(
          SnackbarMessage(
            title: "rename-prompt-created".tr(),
            description: saved.pattern + " → " + saved.displayName,
            icon: renameRuleIcon(),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  // "Just this one": nothing is stored but the answer, on this device.
  Future<void> justThisOne() async {
    await snoozeRenamePrompt(offer.key);
    if (mounted) popRoute(context, false);
  }

  // "Never for this merchant": a declined rule, which every device respects.
  Future<void> never() async {
    if (working) return;
    setState(() => working = true);
    await declineRenamePattern(
      database,
      pattern: pattern,
      name: offer.newName,
      examples: [if (offer.merchantText.isNotEmpty) offer.merchantText],
    );
    if (!mounted) return;
    popRoute(context, false);
    openSnackbar(
      SnackbarMessage(
        title: "rename-prompt-declined".tr(),
        icon: renameRuleIcon(),
      ),
    );
  }

  void manageRules() {
    popRoute(context, false);
    BuildContext? target = navigatorKey.currentContext;
    if (target != null) pushRoute(target, const RenameRulesPage());
  }

  @override
  Widget build(BuildContext context) {
    RenameRule rule = draft;
    _PromptFacts known = factsOf(rule);
    Color faint = getColor(context, "textLight");
    return PopupFramework(
      title: "rename-prompt-title".tr(
        namedArgs: {"pattern": pattern, "name": offer.newName},
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (offer.merchantText.isNotEmpty)
            Text(
              offer.merchantText,
              key: const ValueKey("rename-prompt-merchant-text"),
              style: renameMonospaceStyle(context, color: faint),
            ),
          SizedBox(height: 8),
          patternRow(),
          RenameGuardLines(
            check: known.check,
            broadText: broadWarningFor == pattern
                ? "rename-prompt-too-broad"
                : null,
          ),
          SizedBox(height: 4),
          TextFont(
            key: const ValueKey("rename-prompt-matches"),
            text: externalCount("rename-prompt-matches", known.rows),
            fontSize: 14,
            maxLines: 3,
            textColor: faint,
          ),
          if (offer.proposal.preferJustThisOne)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: TextFont(
                key: const ValueKey("rename-prompt-named-ways"),
                text: "rename-prompt-named-ways".tr(
                  args: [offer.proposal.nameCount.toString()],
                ),
                fontSize: 14,
                maxLines: 4,
                textColor: getColor(context, "warningOrange"),
              ),
            ),
          SizedBox(height: 4),
          if (known.pastTitles.isNotEmpty) pastRow(known.pastTitles),
          if (offer.category != null) categoryRow(),
          if (offer.account != null) ...accountChoice(offer.account!),
          SizedBox(height: 10),
          buttons(known.check),
          SizedBox(height: 6),
          links(),
        ],
      ),
    );
  }

  // The pattern as a chip, with Edit Pattern (RR-04).
  Widget patternRow() {
    ColorScheme colors = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Tappable(
          key: const ValueKey("rename-prompt-pattern"),
          color: colors.secondaryContainer,
          borderRadius: 8,
          onTap: editPattern,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 10,
              vertical: 5,
            ),
            child: Text(
              pattern,
              style: renameMonospaceStyle(
                context,
                color: colors.onSecondaryContainer,
              ),
            ),
          ),
        ),
        RenameTextLink(
          key: const ValueKey("rename-prompt-edit-pattern"),
          label: "rename-prompt-edit-pattern".tr(),
          onTap: editPattern,
        ),
      ],
    );
  }

  // "Also rename N past transactions", off at first, with Show for the list of RR-12. Its count
  // follows the ticks made there.
  Widget pastRow(List<PastTitle> titles) {
    int count = pickedOf(titles).length;
    bool on = renamePast && count > 0;
    Set<String> distinct = {for (PastTitle t in titles) t.title.trim().toLowerCase()};
    String titled = (distinct.length > 1
            ? "rename-prompt-past-titled-more"
            : "rename-prompt-past-titled")
        .tr(args: [titles.first.title.trim()]);
    return SettingsContainer(
      key: const ValueKey("rename-prompt-past"),
      title: externalCount("rename-prompt-past", count),
      descriptionWidget: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TextFont(
            text: titled + " · ",
            fontSize: 14,
            maxLines: 3,
            textColor: getColor(context, "textLight"),
          ),
          RenameTextLink(
            key: const ValueKey("rename-prompt-show-past"),
            label: "rename-prompt-show".tr(),
            onTap: () => showPast(titles),
          ),
        ],
      ),
      afterWidget: KeyedSubtree(
        key: const ValueKey("rename-prompt-past-switch"),
        child: PlatformSwitch(value: on, onTap: togglePast),
      ),
      onTap: togglePast,
      horizontalPadding: 0,
      verticalPadding: 6,
    );
  }

  // "Also set category: Transport", checked when the chosen category differs from what associated
  // titles would pick for the new name.
  Widget categoryRow() {
    TransactionCategory category = offer.category!;
    String name = offer.subCategory == null
        ? category.name
        : category.name + " › " + offer.subCategory!.name;
    return SettingsContainer(
      key: const ValueKey("rename-prompt-category"),
      title: "rename-prompt-category".tr(),
      description: "rename-prompt-category-chosen".tr(args: [name]),
      afterWidget: KeyedSubtree(
        key: const ValueKey("rename-prompt-category-switch"),
        child: PlatformSwitch(
          value: setCategory,
          onTap: () => setState(() => setCategory = !setCategory),
        ),
      ),
      onTap: () => setState(() => setCategory = !setCategory),
      horizontalPadding: 0,
      verticalPadding: 6,
    );
  }

  // "For: All accounts / Only Northbank card".
  List<Widget> accountChoice(ExternalAccount account) => [
    Padding(
      padding: const EdgeInsetsDirectional.only(top: 6, bottom: 6),
      child: TextFont(
        text: "rename-prompt-for".tr(),
        fontSize: 14,
        fontWeight: FontWeight.bold,
        textColor: getColor(context, "textLight"),
      ),
    ),
    SelectChips<bool>(
      key: const ValueKey("rename-prompt-account"),
      items: const [false, true],
      getLabel: (only) => only
          ? "rename-prompt-only-account".tr(args: [account.name])
          : "rename-rules-all-accounts".tr(),
      getSelected: (only) => only == onlyAccount,
      onSelected: (only) => setState(() {
        onlyAccount = only;
        pickedPast = null;
      }),
      allowMultipleSelected: false,
      wrapped: true,
      padding: EdgeInsetsDirectional.zero,
      maxLabelWidth: 260,
    ),
  ];

  // Just This One and Create Rule, with the default filled. "Rename merchant" offers Cancel in
  // place of Just This One.
  Widget buttons(PatternCheck check) {
    ColorScheme colors = Theme.of(context).colorScheme;
    bool justFirst = offer.proposal.preferJustThisOne && !forMerchant;
    Button secondary(Key key, String label, VoidCallback onTap, {bool disabled = false}) =>
        Button(
          key: key,
          label: label,
          expandedLayout: true,
          disabled: disabled,
          color: colors.secondaryContainer,
          textColor: colors.onSecondaryContainer,
          onTap: onTap,
        );
    Widget createButton = justFirst
        ? secondary(
            const ValueKey("rename-prompt-create"),
            "rename-prompt-create".tr(),
            create,
            disabled: working || check.tooShort,
          )
        : Button(
            key: const ValueKey("rename-prompt-create"),
            label: "rename-prompt-create".tr(),
            expandedLayout: true,
            disabled: working || check.tooShort,
            onTap: create,
          );
    Widget other = forMerchant
        ? secondary(
            const ValueKey("rename-prompt-cancel"),
            "cancel".tr(),
            () => popRoute(context, false),
          )
        : justFirst
        ? Button(
            key: const ValueKey("rename-prompt-just-this-one"),
            label: "rename-prompt-just-this-one".tr(),
            expandedLayout: true,
            onTap: justThisOne,
          )
        : secondary(
            const ValueKey("rename-prompt-just-this-one"),
            "rename-prompt-just-this-one".tr(),
            justThisOne,
          );
    return ExternalButtonRow(children: [other, createButton]);
  }

  // Never for This Merchant and Manage Rules.
  Widget links() {
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 18,
      children: [
        if (!forMerchant)
          RenameTextLink(
            key: const ValueKey("rename-prompt-never"),
            label: "rename-prompt-never".tr(),
            onTap: never,
          ),
        RenameTextLink(
          key: const ValueKey("rename-prompt-manage"),
          label: "rename-prompt-manage".tr(),
          onTap: manageRules,
        ),
      ],
    );
  }
}

// The guard lines of §4.8 under a pattern in the prompt and the pattern editor: too short, too broad
// and declined merchants. `broadText` is the translation key of the too-broad line; the pattern
// editor states the count only, and the prompt asks for a second tap after a first Create.
class RenameGuardLines extends StatelessWidget {
  const RenameGuardLines({required this.check, this.broadText, super.key});

  final PatternCheck check;
  final String? broadText;

  @override
  Widget build(BuildContext context) {
    int share = check.merchantKeyCount == 0
        ? 0
        : (check.matchedKeys.length * 100 / check.merchantKeyCount).round();
    Widget line(String key, String text, Color color) => Padding(
      padding: const EdgeInsetsDirectional.only(top: 4),
      child: TextFont(
        key: ValueKey(key),
        text: text,
        fontSize: 13,
        maxLines: 8,
        textColor: color,
      ),
    );
    Color warning = getColor(context, "warningOrange");
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (check.tooShort)
          line(
            "rename-rule-too-short",
            "rename-rule-too-short".tr(),
            getColor(context, "expenseAmount"),
          ),
        if (check.tooBroad && broadText != null)
          line(
            "rename-rule-too-broad",
            broadText!.tr(
              args: [check.matchedKeys.length.toString(), share.toString()],
            ),
            warning,
          ),
        if (check.declinedKeys.isNotEmpty)
          line(
            "rename-rule-declined-keys",
            "rename-rule-declined-keys".tr(args: [check.declinedKeys.join(", ")]),
            warning,
          ),
      ],
    );
  }
}

// The tokens of a merchant key, as §6.4 step 3 splits it: on spaces, '*', '/' and '.'.
final RegExp _keyToken = RegExp(r'[^ */.]+');

// The pattern editor (RR-04): the merchant key as token chips, "Starts with" or "Contains", the
// pattern they make, the merchants it matches with their current names, and the guards. Tapping a
// token outside the chosen run extends the run to it; tapping an end of the run drops that token,
// and tapping inside cuts the run there. "Starts with" always starts at the first token. It pops
// the chosen pattern.
class RenamePatternSheet extends StatefulWidget {
  const RenamePatternSheet({
    required this.merchantKey,
    required this.rule,
    required this.data,
    super.key,
  });

  final String merchantKey;
  // The rule as the prompt shows it. Its pattern is where the editor starts.
  final RenameRule rule;
  final RenameRuleData data;

  @override
  State<RenamePatternSheet> createState() => _RenamePatternSheetState();
}

class _RenamePatternSheetState extends State<RenamePatternSheet> {
  late final List<RegExpMatch> tokens = _keyToken
      .allMatches(widget.merchantKey)
      .toList();
  int start = 0;
  int end = 0;
  bool startsWith = true;

  static const int shownMerchants = 12;

  @override
  void initState() {
    super.initState();
    String pattern = widget.rule.pattern;
    startsWith = patternAnchoredAtStart(pattern);
    end = tokens.isEmpty ? 0 : tokens.length - 1;
    String body = pattern.replaceAll(RegExp(r'^\*+|\*+$'), '');
    for (int i = 0; i < tokens.length; i++) {
      if (startsWith && i > 0) break;
      for (int j = i; j < tokens.length; j++) {
        if (widget.merchantKey.substring(tokens[i].start, tokens[j].end) == body) {
          start = i;
          end = j;
          return;
        }
      }
    }
  }

  int get first => startsWith ? 0 : start;

  String get pattern {
    if (tokens.isEmpty) return widget.rule.pattern;
    String run = widget.merchantKey.substring(tokens[first].start, tokens[end].end);
    return normalizePattern((startsWith ? "" : "*") + run + "*");
  }

  RenameRule get rule => RenameRule(
    pk: widget.rule.pk,
    pattern: pattern,
    displayName: widget.rule.displayName,
    categoryFk: widget.rule.categoryFk,
    subCategoryFk: widget.rule.subCategoryFk,
    externalAccountFk: widget.rule.externalAccountFk,
    origin: widget.rule.origin,
    priority: widget.rule.priority,
    examples: widget.rule.examples,
    dateCreated: widget.rule.dateCreated,
  );

  void tap(int i) => setState(() {
    if (startsWith) {
      end = i;
    } else if (i < start) {
      start = i;
    } else if (i > end) {
      end = i;
    } else if (start == end) {
      return;
    } else if (i == start) {
      start++;
    } else if (i == end) {
      end--;
    } else {
      end = i;
    }
  });

  void setStartsWith(bool value) => setState(() {
    startsWith = value;
    if (!value && start > end) start = end;
  });

  @override
  Widget build(BuildContext context) {
    RenameRule current = rule;
    PatternCheck check = widget.data.check(current.pattern);
    List<RenameMerchantChange> changes = widget.data.changes(current);
    String? facilitator = [
      for (RegExpMatch t in tokens)
        if (paymentFacilitators.contains(t[0])) t[0]!,
    ].firstOrNull;
    Color faint = getColor(context, "textLight");
    return PopupFramework(
      title: "rename-prompt-edit-pattern".tr(),
      subtitle: "rename-prompt-pattern-help".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: "rename-tester-merchant-key".tr(),
            fontSize: 13,
            textColor: faint,
          ),
          SizedBox(height: 6),
          tokenChips(),
          SizedBox(height: 10),
          SelectChips<bool>(
            key: const ValueKey("rename-pattern-mode"),
            items: const [true, false],
            getLabel: (value) => value
                ? "rename-prompt-starts-with".tr()
                : "rename-prompt-contains".tr(),
            getSelected: (value) => value == startsWith,
            onSelected: setStartsWith,
            allowMultipleSelected: false,
            wrapped: true,
            padding: EdgeInsetsDirectional.zero,
          ),
          ExternalCard(
            child: Row(
              children: [
                TextFont(
                  text: "rename-rule-pattern".tr(),
                  fontSize: 14,
                  textColor: faint,
                ),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    current.pattern,
                    key: const ValueKey("rename-pattern-value"),
                    textAlign: TextAlign.end,
                    style: renameMonospaceStyle(context).copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
          RenameGuardLines(check: check, broadText: "rename-prompt-broad"),
          SizedBox(height: 8),
          TextFont(
            key: const ValueKey("rename-pattern-matched"),
            text: externalCount("rename-prompt-matched", changes.length),
            fontSize: 15,
            fontWeight: FontWeight.bold,
            maxLines: 3,
          ),
          for (RenameMerchantChange change in changes.take(shownMerchants))
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4),
              child: ExternalAmountRow(
                trailingShare: 0.5,
                leading: Text(
                  change.merchant.key,
                  style: renameMonospaceStyle(context),
                ),
                trailing: TextFont(
                  text: "rename-prompt-now".tr(args: [change.now]),
                  fontSize: 13,
                  maxLines: 3,
                  textAlign: TextAlign.end,
                  textColor: faint,
                ),
              ),
            ),
          if (changes.length > shownMerchants)
            TextFont(
              text: "rename-prompt-more".tr(
                args: [(changes.length - shownMerchants).toString()],
              ),
              fontSize: 13,
              textColor: faint,
            ),
          if (facilitator != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: TextFont(
                text: "rename-prompt-facilitator".tr(args: [facilitator]),
                fontSize: 13,
                maxLines: 4,
                textColor: faint,
              ),
            ),
          SizedBox(height: 12),
          Button(
            key: const ValueKey("rename-pattern-use"),
            label: "rename-prompt-use-pattern".tr(),
            expandedLayout: true,
            disabled: check.tooShort,
            onTap: () => popRoute(context, current.pattern),
          ),
        ],
      ),
    );
  }

  // The key's tokens as chips, with the characters between them faint. The chosen run is filled.
  Widget tokenChips() {
    ColorScheme colors = Theme.of(context).colorScheme;
    Color faint = getColor(context, "textLight");
    String key = widget.merchantKey;
    List<Widget> parts = [];
    for (int i = 0; i < tokens.length; i++) {
      String between = key
          .substring(i == 0 ? 0 : tokens[i - 1].end, tokens[i].start)
          .trim();
      if (between.isNotEmpty) {
        parts.add(Text(between, style: renameMonospaceStyle(context, color: faint)));
      }
      bool chosen = i >= first && i <= end;
      parts.add(
        Tappable(
          key: ValueKey("rename-pattern-token-$i"),
          color: chosen ? colors.secondaryContainer : Colors.transparent,
          borderRadius: 8,
          onTap: () => tap(i),
          child: Container(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 9,
              vertical: 5,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: chosen ? colors.primary : faint.withValues(alpha: 0.6),
                width: 1.2,
              ),
            ),
            child: Text(
              tokens[i][0]!,
              style: renameMonospaceStyle(
                context,
                color: chosen ? colors.onSecondaryContainer : null,
              ),
            ),
          ),
        ),
      );
    }
    String after = tokens.isEmpty ? key : key.substring(tokens.last.end).trim();
    if (after.isNotEmpty) {
      parts.add(Text(after, style: renameMonospaceStyle(context, color: faint)));
    }
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: parts,
    );
  }
}
