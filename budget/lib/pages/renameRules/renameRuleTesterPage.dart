import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRuleService.dart';
import 'package:budget/struct/renameRuleTester.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide Column;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The tester of a rename rule (RR-06): a merchant text, its key with the parts the pattern matches,
// which rule names it and why the others don't, and what the rule does to the user's merchants.

// The merchant text of a recent external transaction, for the tester's picker.
class RecentMerchantText {
  const RecentMerchantText({required this.text, required this.accountPk});

  final String text;
  // The external account the transaction belongs to.
  final String accountPk;
}

// Loads the merchant texts of the latest external transactions, newest first, each text once.
Future<List<RecentMerchantText>> loadRecentMerchantTexts(
  FinanceDatabase db, {
  int limit = 20,
}) async {
  List<ExternalTransaction> rows =
      await (db.select(db.externalTransactions)
            ..where((t) => t.counterparty.isNotNull())
            ..orderBy([(t) => OrderingTerm.desc(t.eventDate)])
            ..limit(limit * 10))
          .get();
  Set<String> seen = {};
  List<RecentMerchantText> texts = [];
  for (ExternalTransaction row in rows) {
    String text = row.counterparty!.trim();
    if (text.isEmpty || !seen.add(text)) continue;
    texts.add(RecentMerchantText(text: text, accountPk: row.externalAccountFk));
    if (texts.length == limit) break;
  }
  return texts;
}

// Returns the text the tester starts with: the newest recent text that the rule matches on its
// account, else the merchant text of a merchant it matches, else the newest text of any merchant.
String testerStartText(
  RenameRule rule,
  RenameRuleData data,
  List<RecentMerchantText> recent,
) {
  for (RecentMerchantText r in recent) {
    String key = normalizeMerchant(r.text, locationTokens: data.locationTokens);
    if (rule.appliesToAccount(r.accountPk) &&
        patternMatches(rule.pattern, key)) {
      return r.text;
    }
  }
  RenameMerchant? matched = data.merchantsMatching(rule).firstOrNull;
  if (matched != null) return matched.counterparty ?? matched.key;
  if (recent.isNotEmpty) return recent.first.text;
  RenameMerchant? any = data.merchants.firstOrNull;
  return any?.counterparty ?? any?.key ?? "";
}

// Opens the tester of a rule as the editor shows it (RR-06).
Future<void> openRenameRuleTester(
  BuildContext context, {
  required RenameRule rule,
  required RenameRuleData data,
}) async {
  List<RecentMerchantText> recent = await loadRecentMerchantTexts(database);
  if (!context.mounted) return;
  await pushRoute(
    context,
    RenameRuleTesterPage(rule: rule, data: data, recent: recent),
  );
}

class RenameRuleTesterPage extends StatefulWidget {
  const RenameRuleTesterPage({
    required this.rule,
    required this.data,
    this.recent = const [],
    super.key,
  });

  // The rule as the editor shows it, saved or not.
  final RenameRule rule;
  final RenameRuleData data;
  final List<RecentMerchantText> recent;

  @override
  State<RenameRuleTesterPage> createState() => _RenameRuleTesterPageState();
}

class _RenameRuleTesterPageState extends State<RenameRuleTesterPage> {
  late final TextEditingController controller = TextEditingController(
    text: testerStartText(widget.rule, widget.data, widget.recent),
  );

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  // The external account the text is tested on: the account of the recent transaction it comes
  // from, else the rule's own account.
  String? get accountPk =>
      widget.recent
          .where((r) => r.text == controller.text.trim())
          .firstOrNull
          ?.accountPk ??
      widget.rule.externalAccountFk;

  Future<void> pickRecent() async {
    dynamic picked = await openBottomSheet(
      context,
      RecentMerchantTextsSheet(texts: widget.recent),
    );
    if (picked is! String || !mounted) return;
    setState(() => controller.text = picked);
  }

  @override
  Widget build(BuildContext context) {
    RenameRuleData data = widget.data;
    String text = controller.text;
    String key = normalizeMerchant(text, locationTokens: data.locationTokens);
    return PageFramework(
      title: "rename-tester-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
          child: TextInput(
            key: ValueKey("rename-tester-text"),
            labelText: "rename-tester-merchant-text".tr(),
            controller: controller,
            padding: EdgeInsetsDirectional.zero,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
          ),
        ),
        if (widget.recent.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 13),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: RenameTextLink(
                key: ValueKey("rename-tester-recent"),
                label: "rename-tester-pick-recent".tr(),
                onTap: pickRecent,
              ),
            ),
          ),
        SizedBox(height: 4),
        if (text.trim().isNotEmpty) ...[
          TesterKeyCard(
            text: text,
            merchantKey: key,
            pattern: widget.rule.pattern,
            locationTokens: data.locationTokens,
          ),
          TesterResultCard(
            text: text,
            verdict: testRenameRules(
              key,
              accountPk,
              data.rulesWith(widget.rule),
            ),
            rule: widget.rule,
            locationTokens: data.locationTokens,
          ),
        ],
        SettingsHeader(title: "rename-tester-your-merchants".tr()),
        TesterMerchantList(changes: data.changes(widget.rule)),
        SizedBox(height: 40),
      ],
    );
  }
}

// The recent merchant texts; a tap pops the text.
class RecentMerchantTextsSheet extends StatelessWidget {
  const RecentMerchantTextsSheet({required this.texts, super.key});

  final List<RecentMerchantText> texts;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "rename-tester-recent-title".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (RecentMerchantText text in texts)
            Tappable(
              key: ValueKey("rename-tester-recent-" + text.text),
              color: Colors.transparent,
              borderRadius: 10,
              onTap: () => popRoute(context, text.text),
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                child: Text(
                  text.text,
                  style: renameTextStyle(
                    context,
                    fontSize: 14,
                  ).merge(renamePatternStyle()),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// Returns what a dropped word looked like: "a number", "a place". Empty for a word of no known kind.
String droppedKindName(DroppedTokenKind kind) => switch (kind) {
  DroppedTokenKind.paymentWord => "rename-tester-kind-payment".tr(),
  DroppedTokenKind.date => "rename-tester-kind-date".tr(),
  DroppedTokenKind.number => "rename-tester-kind-number".tr(),
  DroppedTokenKind.webAddress => "rename-tester-kind-web".tr(),
  DroppedTokenKind.countryCode => "rename-tester-kind-country".tr(),
  DroppedTokenKind.place => "rename-tester-kind-place".tr(),
  DroppedTokenKind.other => "",
};

// The merchant key of the text, with the parts the pattern matches highlighted, and the words
// normalising dropped.
class TesterKeyCard extends StatelessWidget {
  const TesterKeyCard({
    required this.text,
    required this.merchantKey,
    required this.pattern,
    this.locationTokens = const {},
    super.key,
  });

  final String text;
  final String merchantKey;
  final String pattern;
  final Set<String> locationTokens;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    Color primary = Theme.of(context).colorScheme.primary;
    List<(int, int)>? ranges = patternMatchRanges(pattern, merchantKey);
    List<DroppedToken> dropped = droppedMerchantTokens(
      text,
      merchantKey,
      locationTokens: locationTokens,
    );
    List<TextSpan> keySpans = [];
    int index = 0;
    for ((int, int) range in ranges ?? const <(int, int)>[]) {
      if (range.$1 > index) {
        keySpans.add(TextSpan(text: merchantKey.substring(index, range.$1)));
      }
      keySpans.add(
        TextSpan(
          text: merchantKey.substring(range.$1, range.$2),
          style: renamePatternStyle(
            color: primary,
            backgroundColor: primary.withValues(alpha: 0.15),
          ),
        ),
      );
      index = range.$2;
    }
    if (index < merchantKey.length) {
      keySpans.add(TextSpan(text: merchantKey.substring(index)));
    }
    return ExternalCard(
      key: ValueKey("rename-tester-key-card"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(
            text: "rename-tester-merchant-key".tr(),
            fontSize: 13,
            textColor: faint,
          ),
          SizedBox(height: 4),
          Text.rich(
            TextSpan(children: keySpans),
            key: ValueKey("rename-tester-key"),
            style: renameTextStyle(
              context,
              fontSize: 16,
            ).merge(renamePatternStyle()),
          ),
          if (dropped.isNotEmpty) ...[
            SizedBox(height: 4),
            TextFont(
              key: ValueKey("rename-tester-dropped"),
              text: "rename-tester-dropped".tr(
                namedArgs: {
                  "words": dropped
                      .map(
                        (token) => token.kind == DroppedTokenKind.other
                            ? token.text
                            : "${token.text} (${droppedKindName(token.kind)})",
                      )
                      .join(", "),
                },
              ),
              fontSize: 13,
              maxLines: 5,
              textColor: faint,
            ),
          ],
          if (ranges == null) ...[
            SizedBox(height: 4),
            RenameRichText(
              key: ValueKey("rename-tester-no-match"),
              template: "rename-tester-pattern-no-match".tr(),
              parts: {"pattern": patternSpan(pattern)},
              fontSize: 13,
              color: getColor(context, "warningOrange"),
            ),
          ],
        ],
      ),
    );
  }
}

// Returns why a rule loses to the winner, as a short phrase.
String lossReasonText(RenameRuleLoss loss, RenameRule? winner) {
  switch (loss.reason) {
    case RenameRuleLossReason.otherAccount:
      return "rename-tester-loses-other-account".tr();
    case RenameRuleLossReason.off:
      return "rename-tester-loses-off".tr();
    case RenameRuleLossReason.otherTarget:
      return "rename-tester-loses-target".tr();
    case RenameRuleLossReason.order:
      return switch (loss.step) {
        RenameRuleOrderStep.priority => "rename-tester-loses-priority".tr(),
        RenameRuleOrderStep.account => "rename-tester-loses-account".tr(),
        RenameRuleOrderStep.specificity => "rename-tester-loses-specificity".tr(
          namedArgs: {
            "count": patternSpecificity(loss.rule.pattern).toString(),
            "other": patternSpecificity(winner?.pattern ?? "").toString(),
          },
        ),
        RenameRuleOrderStep.anchor => "rename-tester-loses-anchor".tr(),
        RenameRuleOrderStep.origin => "rename-tester-loses-origin".tr(),
        RenameRuleOrderStep.dateCreated => "rename-tester-loses-date".tr(),
        RenameRuleOrderStep.pk || null => "rename-tester-loses-pk".tr(),
      };
  }
}

// The result: the rule that names the text and its name, or the fallback name, then each other
// rule that matches and why it loses.
class TesterResultCard extends StatelessWidget {
  const TesterResultCard({
    required this.text,
    required this.verdict,
    required this.rule,
    this.locationTokens = const {},
    super.key,
  });

  final String text;
  final RenameRuleVerdict verdict;
  // The rule under test.
  final RenameRule rule;
  final Set<String> locationTokens;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    RenameRule? winner = verdict.winner;
    return ExternalCard(
      key: ValueKey("rename-tester-result"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (winner != null)
            RenameRichText(
              key: ValueKey("rename-tester-winner"),
              template: "rename-tester-result".tr(),
              parts: {
                "name": boldSpan(winner.displayName),
                "pattern": patternSpan(winner.pattern),
              },
              fontSize: 15,
            )
          else
            RenameRichText(
              key: ValueKey("rename-tester-no-rule"),
              template: "rename-tester-no-rule".tr(),
              parts: {
                "name": boldSpan(
                  fallbackMerchantName(text, locationTokens: locationTokens),
                ),
              },
              fontSize: 15,
            ),
          if (winner != null && winner.pk == rule.pk)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 2),
              child: TextFont(
                text: "rename-tester-this-rule-wins".tr(),
                fontSize: 13,
                textColor: getColor(context, "incomeAmount"),
              ),
            ),
          for (RenameRuleLoss loss in verdict.losers)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6),
              child: RenameRichText(
                key: ValueKey("rename-tester-loser-" + loss.rule.pk),
                template: loss.rule.pk == rule.pk
                    ? "rename-tester-loser-this".tr()
                    : "rename-tester-loser".tr(),
                parts: {
                  "pattern": patternSpan(loss.rule.pattern),
                  "name": TextSpan(text: loss.rule.displayName),
                  "reason": TextSpan(text: lossReasonText(loss, winner)),
                },
                fontSize: 13,
                color: faint,
              ),
            ),
        ],
      ),
    );
  }
}

// Returns what the rule does to one merchant: "now X → will be Y", "already Y", "stays X: rule Z
// wins" or "stays X".
List<InlineSpan> merchantChangeSpans(RenameMerchantChange change) {
  if (change.renamedByRule) {
    if (change.now == change.willBe) {
      return templateSpans("rename-tester-already".tr(), {
        "name": boldSpan(change.willBe),
      });
    }
    return templateSpans("rename-tester-will-be".tr(), {
      "now": TextSpan(text: change.now),
      "name": boldSpan(change.willBe),
    });
  }
  if (change.winner == null) {
    return templateSpans("rename-tester-stays".tr(), {
      "now": TextSpan(text: change.now),
    });
  }
  return templateSpans("rename-tester-stays-other".tr(), {
    "now": TextSpan(text: change.now),
    "pattern": patternSpan(change.winner!.pattern),
  });
}

// Every merchant the rule's pattern matches, with its key and rows, and what the rule does to it.
class TesterMerchantList extends StatelessWidget {
  const TesterMerchantList({required this.changes, super.key});

  final List<RenameMerchantChange> changes;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    if (changes.isEmpty) {
      return Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 28),
        child: TextFont(
          key: ValueKey("rename-tester-no-merchants"),
          text: "rename-tester-no-merchants".tr(),
          fontSize: 14,
          maxLines: 4,
          textColor: faint,
        ),
      );
    }
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < changes.length; i++)
            Padding(
              key: ValueKey(
                "rename-tester-merchant-" + changes[i].merchant.key,
              ),
              padding: EdgeInsetsDirectional.only(top: i == 0 ? 0 : 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        patternSpan(changes[i].merchant.key),
                        TextSpan(
                          text:
                              " · " +
                              externalCount(
                                "rename-tester-rows",
                                changes[i].merchant.rows,
                              ),
                        ),
                      ],
                    ),
                    style: renameTextStyle(context, fontSize: 13, color: faint),
                  ),
                  SizedBox(height: 2),
                  Text.rich(
                    TextSpan(children: merchantChangeSpans(changes[i])),
                    style: renameTextStyle(
                      context,
                      fontSize: 15,
                      color: changes[i].renamedByRule ? null : faint,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
