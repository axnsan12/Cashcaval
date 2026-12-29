import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Pieces that the tester, the conflict page, the past-renames page and the external transaction
// detail share: patterns in monospace, a rule as "PATTERN → Name", a rule's account and origin, and
// translated sentences with styled parts.

// Returns the style of a pattern or a merchant key: monospace.
TextStyle renamePatternStyle({Color? color, Color? backgroundColor}) =>
    TextStyle(
      fontFamily: "monospace",
      color: color,
      backgroundColor: backgroundColor,
    );

// Returns the style of running text in the app's font, as TextFont draws it.
TextStyle renameTextStyle(
  BuildContext context, {
  double fontSize = 14,
  Color? color,
  FontWeight fontWeight = FontWeight.normal,
}) => TextStyle(
  fontSize: fontSize,
  fontWeight: fontWeight,
  color: color ?? getColor(context, "black"),
  fontFamily: textFontFamily(),
  fontFamilyFallback: const ["Inter"],
);

// Returns what a target of rename rules is called, such as "Receipts".
String renameRuleTargetName(int target) => switch (target) {
      renameRuleAppliesToExternalRows => "rename-rule-applies-external".tr(),
      renameRuleAppliesToCsvImport => "rename-rule-applies-csv".tr(),
      _ => "rename-rule-applies-receipts".tr(),
    };

final RegExp _placeholder = RegExp(r'\{(\w+)\}');

// Returns the spans of a translated template with each {name} placeholder replaced by the span that
// `parts` holds under that name. A placeholder without a part stays as it is.
List<InlineSpan> templateSpans(String template, Map<String, InlineSpan> parts) {
  List<InlineSpan> spans = [];
  int index = 0;
  for (RegExpMatch match in _placeholder.allMatches(template)) {
    InlineSpan? part = parts[match[1]];
    if (part == null) continue;
    if (match.start > index) {
      spans.add(TextSpan(text: template.substring(index, match.start)));
    }
    spans.add(part);
    index = match.end;
  }
  if (index < template.length)
    spans.add(TextSpan(text: template.substring(index)));
  return spans;
}

final RegExp _joint = RegExp(r'[^\s*.][*.]+(?=[^\s*.])');

// Returns a pattern for display, with a zero-width space after each "*" and "." between two words.
// A long pattern then wraps between its words instead of inside one.
String wrappablePattern(String pattern) =>
    pattern.replaceAllMapped(_joint, (match) => match[0]! + "\u200B");

// Returns a pattern or merchant key as a monospace span.
TextSpan patternSpan(String pattern, {Color? color}) => TextSpan(
  text: pattern,
  style: renamePatternStyle(color: color),
);

TextSpan boldSpan(String text) => TextSpan(
  text: text,
  style: const TextStyle(fontWeight: FontWeight.bold),
);

// A translated sentence whose placeholders take styled parts, such as a pattern in monospace.
class RenameRichText extends StatelessWidget {
  const RenameRichText({
    required this.template,
    required this.parts,
    this.fontSize = 14,
    this.color,
    this.maxLines,
    super.key,
  });

  // The translated text, with its placeholders left in.
  final String template;
  final Map<String, InlineSpan> parts;
  final double fontSize;
  final Color? color;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(children: templateSpans(template, parts)),
      style: renameTextStyle(context, fontSize: fontSize, color: color),
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
    );
  }
}

// A rule as "PATTERN → Name": the pattern in monospace and the name in bold. It wraps when it
// doesn't fit.
class RenameRuleLine extends StatelessWidget {
  const RenameRuleLine({
    required this.pattern,
    required this.name,
    this.fontSize = 15,
    super.key,
  });

  final String pattern;
  final String name;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          patternSpan(wrappablePattern(pattern)),
          TextSpan(
            text: " → ",
            style: TextStyle(color: getColor(context, "textLight")),
          ),
          boldSpan(name),
        ],
      ),
      style: renameTextStyle(context, fontSize: fontSize),
    );
  }
}

// A text link: bold text in the primary colour that runs `onTap`.
class RenameTextLink extends StatelessWidget {
  const RenameTextLink({required this.label, required this.onTap, super.key});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: Colors.transparent,
      borderRadius: 8,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          vertical: 4,
          horizontal: 2,
        ),
        child: TextFont(
          text: label,
          fontSize: 14,
          fontWeight: FontWeight.bold,
          maxLines: 3,
          textColor: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

// Returns the account a rule applies to: "All accounts", or the external account's name.
String renameRuleAccountName(
  RenameRule rule,
  Map<String, String> accountNames,
) => rule.externalAccountFk == null
    ? "rename-rules-all-accounts".tr()
    : accountNames[rule.externalAccountFk] ??
          "rename-conflict-one-account".tr();

String renameRuleOriginName(RenameRuleOrigin origin) => switch (origin) {
  RenameRuleOrigin.manual => "rename-rules-origin-manual".tr(),
  RenameRuleOrigin.learned => "rename-rules-origin-learned".tr(),
  RenameRuleOrigin.fromHistory => "rename-rules-origin-from-history".tr(),
  RenameRuleOrigin.declined => "rename-rules-origin-declined".tr(),
};

// Loads the names of the external accounts by key.
Future<Map<String, String>> loadExternalAccountNames(
  FinanceDatabase db,
) async => {
  for (ExternalAccount account in await db.externalAccountsDao.getAccounts())
    account.externalAccountPk: account.name,
};
