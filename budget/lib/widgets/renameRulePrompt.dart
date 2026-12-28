import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart'
    show ExternalButtonRow;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/editRenameRulePage.dart';
import 'package:budget/pages/renameRules/renameNameField.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/notificationSource.dart' show defaultCategoriesOf;
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRulePromptStore.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/struct/titleSuggestions.dart' show TitleSuggestionIndex;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/whenPageOpened.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Learning a rename rule from an edit (docs/features/merchant-rename-rules.md §4.2, §6.4): the
// prompt (RR-02) and the "Rename all" snackbar (RR-03). The rule itself is made in the rule editor (RR-05).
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
//   then opens the rule editor.
// - openMerchantRuleEditor: the rule editor for an external transaction's merchant. The prompt, "Rename merchant" and
//   "Add a Rule" (RR-09) all open it.
// The first two do nothing when §6.4 finds no offer (a typed title, a person, a declined merchant)
// or when the merchant was answered "Just this one" in the last 30 days. They may run after the
// calling page has closed: without a mounted context they use the app's navigator.

// Offers a rule after a rename tied to an external transaction (§4.2). `oldTitle` is the title
// before the rename and `newTitle` the title saved; `categoryPk` and `subCategoryPk` are the
// category the user chose, which the rule editor starts with.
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
// linked to it (RR-03). `oldCategoryPk` and `oldSubCategoryPk` are the category before the edit.
// When the edit kept both and a notification template fills them in by default, the user didn't
// choose them, so the rule editor starts without a category.
Future<void> offerRenameRuleForTransaction(
  BuildContext context, {
  required CashcavalEntryRef entry,
  required String oldTitle,
  required String newTitle,
  String? oldCategoryPk,
  String? oldSubCategoryPk,
  String? categoryPk,
  String? subCategoryPk,
}) async {
  if (oldTitle.trim() == newTitle.trim()) return;
  String? externalTransactionPk = await externalTransactionLinkedTo(
    database,
    entry,
  );
  if (externalTransactionPk == null) return;
  bool filledIn =
      categoryPk != null &&
      categoryPk == oldCategoryPk &&
      subCategoryPk == oldSubCategoryPk &&
      (await defaultCategoriesOf(database, externalTransactionPk))
          .contains((categoryPk, subCategoryPk));
  await offerRenameRule(
    context,
    externalTransactionPk: externalTransactionPk,
    oldTitle: oldTitle,
    newTitle: newTitle,
    categoryPk: filledIn ? null : categoryPk,
    subCategoryPk: filledIn ? null : subCategoryPk,
    snackbar: true,
  );
}

// "Rename merchant" on an external transaction (EA-23): asks for the new name, then opens the rule
// editor. An external transaction takes its name from the rules or from the bank's text, so only a rule can rename it.
// The rule counts as learned when §6.4 offers one, and as the user's own otherwise. Leaving the editor without a rule
// asks for the name again, with the typed name in the field.
Future<void> renameMerchant(
  BuildContext context, {
  required String externalTransactionPk,
}) async {
  ExternalTransaction? x = await database.externalAccountsDao.getTransaction(
    externalTransactionPk,
  );
  if (x == null) return;
  String raw = (x.counterparty ?? "").trim();
  String current = (x.displayName ?? raw).trim();
  String name = current;
  while (context.mounted) {
    dynamic typed = await openBottomSheet(
      context,
      popupWithKeyboard: true,
      _MerchantNameSheet(merchantText: raw, initialName: name),
    );
    if (typed is! String || !context.mounted) return;
    name = typed.trim();
    if (name.isEmpty || name == current) return;
    RenameRuleOffer? offer = await loadRenameRuleOffer(
      database,
      externalTransactionPk: externalTransactionPk,
      newTitle: name,
      source: RenameOfferSource.merchant,
    );
    if (!context.mounted) return;
    RenameRule? saved = await openMerchantRuleEditor(
      context,
      x,
      name: name,
      pattern: offer?.proposal.pattern,
      categoryPk: offer?.category?.categoryPk,
      subCategoryPk: offer?.subCategory?.categoryPk,
      origin: offer == null ? RenameRuleOrigin.manual : RenameRuleOrigin.learned,
    );
    if (saved != null) return;
  }
}

// Opens the rule editor (RR-05) to name the merchant of an external transaction, with its text as the example. It opens
// the active rule of the same pattern when there is one, with the new name and category in its fields, and a new rule
// otherwise. `pattern` defaults to the one learned from the merchant's key and the name. Returns the rule as saved, or
// null when the user left without saving.
Future<RenameRule?> openMerchantRuleEditor(
  BuildContext context,
  ExternalTransaction x, {
  required String name,
  String? pattern,
  String? categoryPk,
  String? subCategoryPk,
  RenameRuleOrigin origin = RenameRuleOrigin.manual,
}) async {
  String raw = (x.counterparty ?? "").trim();
  String key = x.merchantKey ?? normalizeMerchant(raw);
  String learned = pattern ?? learnPattern(key, name) ?? key;
  MerchantRenameRule? existing = activeRuleWithPattern(
    await database.externalAccountsDao.getRules(),
    learned,
    x.externalAccountFk,
  );
  if (!context.mounted) return null;
  RenameRule? saved;
  await pushRoute(
    context,
    EditRenameRulePage(
      rulePk: existing?.merchantRenameRulePk,
      initialPattern: learned,
      initialName: name,
      initialCategoryPk: categoryPk,
      initialSubCategoryPk: subCategoryPk,
      examples: [if (raw.isNotEmpty) raw],
      origin: origin,
      onSaved: (rule) => saved = rule,
    ),
  );
  return saved;
}

// Asks for the new name of a merchant and closes with it. The field suggests the names that the rule editor's does
// (§4.3).
class _MerchantNameSheet extends StatefulWidget {
  const _MerchantNameSheet({required this.merchantText, required this.initialName});

  final String merchantText;
  final String initialName;

  @override
  State<_MerchantNameSheet> createState() => _MerchantNameSheetState();
}

class _MerchantNameSheetState extends State<_MerchantNameSheet> {
  late final TextEditingController name = TextEditingController(text: widget.initialName);
  TitleSuggestionIndex suggestions = TitleSuggestionIndex();
  // The names the merchant has without a rule.
  List<String> ownNames = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) whenPageOpened(context, load);
    });
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> load() async {
    RenameRuleScreenData screen = await loadRenameRuleScreenData(database);
    if (!mounted) return;
    setState(() {
      suggestions = screen.nameSuggestions();
      ownNames = merchantNameChoices(widget.merchantText, locationTokens: screen.data.locationTokens);
    });
  }

  void done() => popRoute(context, name.text);

  @override
  Widget build(BuildContext context) => PopupFramework(
        title: "rename-prompt-rename-merchant".tr(),
        subtitle: widget.merchantText.isEmpty ? null : widget.merchantText,
        child: Column(
          children: [
            RenameNameField(
              key: const ValueKey("rename-merchant-name"),
              labelText: "rename-prompt-new-name".tr(),
              controller: name,
              index: suggestions,
              merchantNames: ownNames,
              icon: externalIcon(Icons.title_outlined, Icons.title_rounded),
              autoFocus: true,
              padding: EdgeInsetsDirectional.zero,
              onSubmitted: done,
              onListChanged: () => updateBottomSheet(context, keepScroll: true),
            ),
            SizedBox(height: 15),
            Button(label: "next".tr(), onTap: done),
          ],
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

// The learning prompt (RR-02): "Rename all ZIPRIDE* to ZipRide?" with the merchant text and the rows the pattern
// matches. Create Rule opens the rule editor (RR-05) with the pattern, the name and the category filled in. A saved rule
// closes the prompt, and leaving the editor without one comes back to it. Just This One waits 30 days before asking about
// the merchant again, and Never for This Merchant stores a declined rule. A merchant the user named several ways starts
// on Just This One.
class RenameRulePromptSheet extends StatefulWidget {
  const RenameRulePromptSheet({required this.offer, super.key});

  final RenameRuleOffer offer;

  @override
  State<RenameRulePromptSheet> createState() => _RenameRulePromptSheetState();
}

class _RenameRulePromptSheetState extends State<RenameRulePromptSheet> {
  bool working = false;
  // How many bank and statement rows the pattern matches.
  late final int rows = [
    for (RenameMerchant m in offer.data.merchants)
      if (patternMatches(offer.proposal.pattern, m.key)) m.rows,
  ].fold(0, (sum, rows) => sum + rows);

  RenameRuleOffer get offer => widget.offer;

  Future<void> createRule() async {
    if (working) return;
    working = true;
    RenameRule? saved = await openMerchantRuleEditor(
      context,
      offer.external,
      name: offer.newName,
      pattern: offer.proposal.pattern,
      categoryPk: offer.category?.categoryPk,
      subCategoryPk: offer.subCategory?.categoryPk,
      origin: RenameRuleOrigin.learned,
    );
    working = false;
    if (saved == null) return;
    if (mounted) popRoute(context, true);
    // With past titles to rename, the editor's own message says that the rule is saved.
    if (offer.data.pastTitles(saved).isNotEmpty) return;
    openSnackbar(
      SnackbarMessage(
        title: "rename-prompt-saved".tr(),
        description: saved.pattern + " → " + saved.displayName,
        icon: renameRuleIcon(),
      ),
    );
  }

  // "Just this one": nothing is stored but the answer, on this device.
  Future<void> justThisOne() async {
    await snoozeRenamePrompt(offer.key);
    if (mounted) popRoute(context, false);
  }

  // "Never for this merchant": a declined rule, which every device respects.
  Future<void> never() async {
    if (working) return;
    working = true;
    await declineRenamePattern(
      database,
      pattern: offer.proposal.pattern,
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
    Color faint = getColor(context, "textLight");
    return PopupFramework(
      title: "rename-prompt-title".tr(
        namedArgs: {"pattern": wrappablePattern(offer.proposal.pattern), "name": offer.newName},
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
          SizedBox(height: 4),
          TextFont(
            key: const ValueKey("rename-prompt-matches"),
            text: externalCount("rename-prompt-matches", rows),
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
          SizedBox(height: 14),
          buttons(),
          SizedBox(height: 6),
          links(),
        ],
      ),
    );
  }

  // Just This One and Create Rule, with the default filled.
  Widget buttons() {
    ColorScheme colors = Theme.of(context).colorScheme;
    bool justFirst = offer.proposal.preferJustThisOne;
    Button button(String key, String label, VoidCallback onTap, {required bool filled}) => Button(
      key: ValueKey(key),
      label: label,
      expandedLayout: true,
      color: filled ? null : colors.secondaryContainer,
      textColor: filled ? null : colors.onSecondaryContainer,
      onTap: onTap,
    );
    return ExternalButtonRow(
      children: [
        button(
          "rename-prompt-just-this-one",
          "rename-prompt-just-this-one".tr(),
          justThisOne,
          filled: justFirst,
        ),
        button("rename-prompt-create", "rename-prompt-create".tr(), createRule, filled: !justFirst),
      ],
    );
  }

  // Never for This Merchant and Manage Rules.
  Widget links() {
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 18,
      children: [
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
