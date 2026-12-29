import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/externalImporter.dart' show renameRuleOf;
import 'package:budget/struct/renameRulePromptStore.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Suggestions from history (docs/features/merchant-rename-rules.md §4.5, §6.5): the page of
// suggested rules (RR-08), the row that opens it from the rule list (RR-01), and the one-time card
// of the review queue.

// The suggested rules (RR-08): one card per merchant the user names the same way, with Add and
// Dismiss, then Add All and a note on transfers to people. Add saves a rule from history; Dismiss
// stores a declined rule, so the merchant isn't suggested again.
class HistorySuggestionsPage extends StatefulWidget {
  const HistorySuggestionsPage({super.key});

  @override
  State<HistorySuggestionsPage> createState() => _HistorySuggestionsPageState();
}

class _HistorySuggestionsPageState extends State<HistorySuggestionsPage> {
  List<HistorySuggestion>? suggestions;
  bool working = false;

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    List<HistorySuggestion> next = await loadHistorySuggestions(database);
    if (mounted) setState(() => suggestions = next);
  }

  // Runs one change at a time, then shows the suggestions left.
  Future<void> act(Future<void> Function() change) async {
    if (working) return;
    setState(() => working = true);
    try {
      await change();
      await reload();
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> addAll(List<HistorySuggestion> shown) => act(() async {
    for (HistorySuggestion suggestion in shown) {
      await addHistorySuggestion(database, suggestion);
    }
    openSnackbar(
      SnackbarMessage(
        title: externalCount("rename-history-added", shown.length),
        icon: renameRuleIcon(),
      ),
    );
  });

  @override
  Widget build(BuildContext context) {
    List<HistorySuggestion>? shown = suggestions;
    return PageFramework(
      title: "rename-history-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        RenameRuleNote(text: "rename-history-intro".tr()),
        SizedBox(height: 6),
        if (shown != null && shown.isEmpty)
          NoResults(message: "rename-history-none".tr()),
        if (shown != null)
          for (HistorySuggestion suggestion in shown)
            HistorySuggestionCard(
              key: ValueKey("rename-history-suggestion-" + suggestion.key),
              suggestion: suggestion,
              disabled: working,
              onAdd: () => act(() => addHistorySuggestion(database, suggestion)),
              onDismiss: () =>
                  act(() => dismissHistorySuggestion(database, suggestion)),
            ),
        if (shown != null && shown.length > 1)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 13,
              vertical: 6,
            ),
            child: Button(
              key: const ValueKey("rename-history-add-all"),
              label: "rename-history-add-all".tr(args: [shown.length.toString()]),
              expandedLayout: true,
              disabled: working,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => addAll(shown),
            ),
          ),
        ExternalCard(
          key: const ValueKey("rename-history-people"),
          borderColor: getColor(context, "textInactive").withValues(alpha: 0.4),
          child: TextFont(
            text: "rename-history-people".tr(),
            fontSize: 13,
            maxLines: 5,
            textColor: getColor(context, "textLight"),
          ),
        ),
        SizedBox(height: 40),
      ],
    );
  }
}

// One suggestion: "*GADGETHUB* → GadgetHub", "8 of 9 named this way · from PAYFLOW*GADGETHUB.RO",
// and Add and Dismiss.
class HistorySuggestionCard extends StatelessWidget {
  const HistorySuggestionCard({
    required this.suggestion,
    required this.onAdd,
    required this.onDismiss,
    this.disabled = false,
    super.key,
  });

  final HistorySuggestion suggestion;
  final VoidCallback onAdd;
  final VoidCallback onDismiss;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          RenameRuleLine(
            pattern: suggestion.pattern,
            name: suggestion.displayName,
          ),
          SizedBox(height: 3),
          RenameRichText(
            template: "rename-history-named".tr(),
            parts: {
              "count": TextSpan(text: suggestion.count.toString()),
              "total": TextSpan(text: suggestion.total.toString()),
              "key": patternSpan(suggestion.key),
            },
            fontSize: 13,
            color: getColor(context, "textLight"),
          ),
          SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Button(
                key: ValueKey("rename-history-add-" + suggestion.key),
                label: "add".tr(),
                fontSize: 14,
                disabled: disabled,
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                onTap: onAdd,
              ),
              Button(
                key: ValueKey("rename-history-dismiss-" + suggestion.key),
                label: "rename-history-dismiss".tr(),
                fontSize: 14,
                disabled: disabled,
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                color: colors.secondaryContainer,
                textColor: colors.onSecondaryContainer,
                onTap: onDismiss,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// A tinted card: "3 suggested from your history", "Merchants you already name the same way", and a
// chevron, or a close button with `onClose`.
class HistorySuggestionsTile extends StatelessWidget {
  const HistorySuggestionsTile({
    required this.count,
    required this.onTap,
    this.onClose,
    super.key,
  });

  final int count;
  final VoidCallback onTap;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    ColorScheme colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      child: Tappable(
        color: colors.secondaryContainer,
        borderRadius: 15,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(
            start: 15,
            end: 8,
            top: 12,
            bottom: 12,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(
                      text: externalCount("rename-history-count", count),
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      maxLines: 3,
                      textColor: colors.onSecondaryContainer,
                    ),
                    SizedBox(height: 2),
                    TextFont(
                      text: "rename-history-subtitle".tr(),
                      fontSize: 13,
                      maxLines: 3,
                      textColor: colors.onSecondaryContainer.withValues(alpha: 0.75),
                    ),
                  ],
                ),
              ),
              onClose == null
                  ? Padding(
                      padding: const EdgeInsetsDirectional.symmetric(horizontal: 6),
                      child: Icon(
                        externalIcon(
                          Icons.chevron_right_outlined,
                          Icons.chevron_right_rounded,
                        ),
                        color: colors.onSecondaryContainer,
                      ),
                    )
                  : IconButton(
                      key: const ValueKey("rename-history-card-close"),
                      tooltip: "close".tr(),
                      onPressed: onClose,
                      icon: Icon(
                        externalIcon(Icons.close_outlined, Icons.close_rounded),
                        color: colors.onSecondaryContainer,
                      ),
                    ),
            ],
          ),
        ),
      ),
    );
  }
}

// The links the review queue's card waits for before it shows, so a first large import of history
// gets the card rather than the first few matches.
const int historySuggestionsCardMinLinks = 20;

// The card of suggestions from history for the review queue (§4.5). It shows once per device: the
// first time the user's links number at least `minLinks` and suggest a rule, it records on the
// device that it was shown. It then stays until the page that holds it closes, or until the close
// button. A tap opens the suggested rules (RR-08); back from there, its count follows what is left.
class HistorySuggestionsCard extends StatefulWidget {
  const HistorySuggestionsCard({
    this.minLinks = historySuggestionsCardMinLinks,
    super.key,
  });

  final int minLinks;

  @override
  State<HistorySuggestionsCard> createState() => _HistorySuggestionsCardState();
}

class _HistorySuggestionsCardState extends State<HistorySuggestionsCard> {
  int count = 0;
  bool visible = false;

  @override
  void initState() {
    super.initState();
    if (!historySuggestionsCardShown()) load();
  }

  Future<void> load() async {
    List<RenameLink> links = await loadRenameLinks(database);
    if (links.length < widget.minLinks) return;
    List<HistorySuggestion> suggestions = historySuggestions(
      [for (RenameLink l in links) l.link],
      rules: [
        for (MerchantRenameRule r in await database.externalAccountsDao.getRules())
          renameRuleOf(r),
      ],
    );
    if (suggestions.isEmpty || !mounted) return;
    await markHistorySuggestionsCardShown();
    if (mounted) {
      setState(() {
        count = suggestions.length;
        visible = true;
      });
    }
  }

  Future<void> open() async {
    await pushRoute(context, const HistorySuggestionsPage());
    int left = (await loadHistorySuggestions(database)).length;
    if (mounted) {
      setState(() {
        count = left;
        visible = left > 0;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!visible) return SizedBox.shrink();
    return HistorySuggestionsTile(
      key: const ValueKey("rename-history-card"),
      count: count,
      onTap: open,
      onClose: () => setState(() => visible = false),
    );
  }
}
