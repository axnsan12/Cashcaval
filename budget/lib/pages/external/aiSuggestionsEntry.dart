import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/aiReconcileFlow.dart';
import 'package:budget/pages/external/aiSuggestionsPage.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature, aiModelLabel;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/aiReconcile.dart' show AiSuggestion;
import 'package:budget/struct/external/aiSuggestionActions.dart' show suggestionsAbout;
import 'package:budget/struct/external/aiSuggestionStore.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The ways to the AI suggestions of an account (EA-46, docs/features/external-accounts.md §5.6). They have a page of
// their own, apart from the review queue, and stay on the device until the user clears them. Once the user
// turned reconciliation with AI off, nothing here shows, and the suggestions wait on the device.

// More open rows than this, and the review queue offers to ask AI about them.
const int askAiFromCount = 5;

// The last answer about an account, and the fingerprints of its open suggestions. When nobody asked about the account
// itself, `run` is the answer about another one that found a transfer between the two.
typedef StoredAnswer = ({ReconcileRun run, bool asked, Set<String> open});

// Reads what the store holds of `accountPks`, and again after each change.
class StoredAnswersBuilder extends StatefulWidget {
  const StoredAnswersBuilder({required this.accountPks, required this.builder, super.key});

  final List<String> accountPks;
  final Widget Function(BuildContext context, Map<String, StoredAnswer> answers) builder;

  @override
  State<StoredAnswersBuilder> createState() => _StoredAnswersBuilderState();
}

class _StoredAnswersBuilderState extends State<StoredAnswersBuilder> {
  final AiSuggestionStore store = aiSuggestionStore;
  Map<String, StoredAnswer> answers = const {};

  @override
  void initState() {
    super.initState();
    store.changes.addListener(read);
    read();
  }

  @override
  void didUpdateWidget(StoredAnswersBuilder old) {
    super.didUpdateWidget(old);
    if (old.accountPks.join(",") != widget.accountPks.join(",")) read();
  }

  @override
  void dispose() {
    store.changes.removeListener(read);
    super.dispose();
  }

  Future<void> read() async {
    Map<String, StoredAnswer> found = {};
    for (String pk in widget.accountPks) {
      ReconcileRun? own = await store.runOf(pk);
      List<AiSuggestion> open = await suggestionsAbout(database, pk);
      ReconcileRun? run = own ?? (open.isEmpty ? null : await store.runOf(open.first.accountPk));
      if (run == null) continue;
      found[pk] = (run: run, asked: own != null, open: {for (AiSuggestion s in open) s.fingerprint});
    }
    if (mounted) setState(() => answers = found);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, answers);
}

// "8 AI suggestions", with the model and the day of the answer. A tap opens their page.
class AiSuggestionsCard extends StatelessWidget {
  const AiSuggestionsCard({required this.answers, this.account, super.key});

  final Iterable<StoredAnswer> answers;
  // The account whose page a tap opens. Null opens the page of every account.
  final ExternalAccount? account;

  @override
  Widget build(BuildContext context) {
    // A transfer is among the suggestions of both its accounts.
    int open = {for (StoredAnswer answer in answers) ...answer.open}.length;
    ReconcileRun newest = answers.map((answer) => answer.run).reduce((a, b) => b.at.isAfter(a.at) ? b : a);
    return ExternalCard(
      key: const ValueKey("ai-suggestions-card"),
      onTap: () => pushRoute(context, AiSuggestionsPage(externalAccountPk: account?.externalAccountPk)),
      child: Row(
        children: [
          Icon(
            externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
            size: 22,
            color: Theme.of(context).colorScheme.primary,
          ),
          SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(
                  text: open == 0 ? "gemini-suggestions".tr() : externalCount("ai-suggestions-count", open),
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  maxLines: 2,
                ),
                TextFont(
                  text: [
                    if (newest.model != null) aiModelLabel(newest.model!),
                    externalDateText(newest.at),
                  ].join(" · "),
                  fontSize: 13,
                  maxLines: 3,
                  textColor: externalSecondaryText(context),
                ),
              ],
            ),
          ),
          SizedBox(width: 8),
          Icon(
            externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
            color: Theme.of(context).colorScheme.secondary,
          ),
        ],
      ),
    );
  }
}

// The card on the page of an external account. Shows nothing while there is no answer.
class AccountAiSuggestions extends StatelessWidget {
  const AccountAiSuggestions({required this.account, super.key});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) => AiFeatureBuilder(
        feature: AiFeature.reconcile,
        builder: (context, shown) => !shown
            ? SizedBox.shrink()
            : StoredAnswersBuilder(
                accountPks: [account.externalAccountPk],
                builder: (context, answers) => answers.isEmpty
                    ? SizedBox.shrink()
                    : AiSuggestionsCard(answers: answers.values, account: account),
              ),
      );
}

// What stands above the tabs of the review queue: the suggestions there are, and "Ask AI" while more than askAiFromCount
// rows are open in accounts without any.
class ReviewQueueAi extends StatelessWidget {
  const ReviewQueueAi({required this.queues, required this.all, super.key});

  final List<ReviewAccountQueue> queues;
  // Whether the page shows the queues of every account.
  final bool all;

  // The queue of every account asks about all of them at once.
  Future<void> ask(BuildContext context, List<ExternalAccount> accounts) async {
    if (!all) {
      await askAiToReconcile(context, accounts.single);
    } else if (await askAiAboutAccounts(context, accounts) && context.mounted) {
      await pushRoute(context, const AiSuggestionsPage(externalAccountPk: null));
    }
  }

  @override
  Widget build(BuildContext context) => AiFeatureBuilder(
        feature: AiFeature.reconcile,
        builder: (context, shown) => shown ? content() : SizedBox.shrink(),
      );

  Widget content() {
    return StoredAnswersBuilder(
      accountPks: [for (ReviewAccountQueue q in queues) q.account.externalAccountPk],
      builder: (context, answers) {
        List<ReviewAccountQueue> open = [
          for (ReviewAccountQueue q in queues)
            if (!(answers[q.account.externalAccountPk]?.asked ?? false) && q.queue.badgeCount > 0) q,
        ];
        int count = ReviewQueues(queues: open, accounts: const {}).badgeCount;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (answers.isNotEmpty)
              AiSuggestionsCard(answers: answers.values, account: all ? null : queues.single.account),
            if (count > askAiFromCount)
              Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
                child: Button(
                  key: const ValueKey("review-ask-ai"),
                  label: "ask-gemini".tr(),
                  icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
                  expandedLayout: true,
                  onTap: () => ask(context, [for (ReviewAccountQueue q in open) q.account]),
                ),
              ),
          ],
        );
      },
    );
  }
}
