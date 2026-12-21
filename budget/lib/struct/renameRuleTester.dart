import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRules.dart';

// The tester of a rename rule (docs/features/merchant-rename-rules.md §4.3, RR-06): where a pattern
// matches a merchant key, what normalising dropped from the merchant text, and which rule names the
// key and why the others don't. Pure Dart.

// Returns the ranges of the key that the literal segments of a pattern match, in order, or null
// when the pattern doesn't match the key. A range is a start index and the index after its end.
// The segments sit where patternMatches finds them: the first at the start, the last at the end,
// and each middle one at its first place after the previous one.
List<(int, int)>? patternMatchRanges(String pattern, String key) {
  if (!patternMatches(pattern, key)) return null;
  List<String> segments = pattern.split('*');
  if (segments.length == 1) return pattern.isEmpty ? [] : [(0, key.length)];
  String first = segments.first;
  String last = segments.last;
  List<(int, int)> ranges = [if (first.isNotEmpty) (0, first.length)];
  int position = first.length;
  int end = key.length - last.length;
  for (int i = 1; i < segments.length - 1; i++) {
    String segment = segments[i];
    if (segment.isEmpty) continue;
    int found = _indexOfSegment(key, segment, position, end);
    if (found < 0) return null;
    ranges.add((found, found + segment.length));
    position = found + segment.length;
  }
  if (last.isNotEmpty) ranges.add((end, key.length));
  return ranges;
}

// Returns the first index from start on where the segment occurs and ends by end, or -1. A '?' in
// the key matches any character.
int _indexOfSegment(String key, String segment, int start, int end) {
  for (int i = start; i + segment.length <= end; i++) {
    bool same = true;
    for (int j = 0; j < segment.length && same; j++) {
      String c = key[i + j];
      same = c == '?' || c == segment[j];
    }
    if (same) return i;
  }
  return -1;
}

// What a word that normalising dropped looked like.
enum DroppedTokenKind { paymentWord, date, number, webAddress, countryCode, place, other }

// A word of a merchant text that its key leaves out.
class DroppedToken {
  const DroppedToken(this.text, this.kind);

  final String text;
  final DroppedTokenKind kind;

  @override
  String toString() => 'DroppedToken($text, ${kind.name})';
}

const Set<String> _paymentWords = {'POS', 'EPOS', 'PURCHASE', 'CARD'};
final RegExp _dateOrTime = RegExp(
  r'^(?:\d{1,4}[./-]\d{1,2}(?:[./-]\d{1,4})?|\d{1,2}:\d{2}(?::\d{2})?)$',
);
final RegExp _digit = RegExp('[0-9]');
final RegExp _shortLetters = RegExp(r'^[A-Z]{2,3}$');

DroppedTokenKind _kindOf(String word, Set<String> locationTokens, {required bool leading}) {
  if (leading && _paymentWords.contains(word)) return DroppedTokenKind.paymentWord;
  if (_dateOrTime.hasMatch(word)) return DroppedTokenKind.date;
  if (locationTokens.contains(word)) return DroppedTokenKind.place;
  if (containsWebAddress(word)) return DroppedTokenKind.webAddress;
  if (word.contains(_digit)) return DroppedTokenKind.number;
  // Normalising drops short words from the end only when they are country codes.
  if (!leading && _shortLetters.hasMatch(word)) return DroppedTokenKind.countryCode;
  return DroppedTokenKind.other;
}

// Returns the words of a merchant text that its key leaves out (§6.1 steps 3 and 5), with what each
// looked like. The key is the text's normalised form. Returns an empty list when the key isn't a
// run of the text's words.
List<DroppedToken> droppedMerchantTokens(
  String text,
  String key, {
  Set<String> locationTokens = const {},
}) {
  List<String> words = foldMerchantText(text).split(' ').where((w) => w.isNotEmpty).toList();
  List<String> kept = key.split(' ').where((w) => w.isNotEmpty).toList();
  if (kept.isEmpty) return [];
  for (int start = 0; start + kept.length <= words.length; start++) {
    bool same = true;
    for (int j = 0; j < kept.length && same; j++) {
      same = words[start + j] == kept[j];
    }
    if (!same) continue;
    return [
      for (String word in words.take(start))
        DroppedToken(word, _kindOf(word, locationTokens, leading: true)),
      for (String word in words.skip(start + kept.length))
        DroppedToken(word, _kindOf(word, locationTokens, leading: false)),
    ];
  }
  return [];
}

// Why a rule whose pattern matches a key doesn't name it.
enum RenameRuleLossReason {
  // Another rule comes first in the order of §6.3.
  order,
  // The rule is limited to another external account.
  otherAccount,
  // The rule is turned off.
  off,
  // The rule applies to CSV imports only.
  otherTarget,
}

// A rule that matches a key but doesn't name it.
class RenameRuleLoss {
  const RenameRuleLoss(this.rule, this.reason, {this.step});

  final RenameRule rule;
  final RenameRuleLossReason reason;
  // With RenameRuleLossReason.order: the step of §6.3 that puts the winner first.
  final RenameRuleOrderStep? step;
}

// Which rule names a key on an external account, and why the other rules that match it don't.
class RenameRuleVerdict {
  const RenameRuleVerdict({required this.winner, required this.losers});

  final RenameRule? winner;
  // The rules the winner beats, in the order of §6.3, then the rules that can't name the row.
  final List<RenameRuleLoss> losers;
}

// Tests a key of an external account's row against the rules (§6.3). With a null account, only
// global rules can name the row. Declined rules take no part.
RenameRuleVerdict testRenameRules(String key, String? accountPk, Iterable<RenameRule> rules) {
  if (key.isEmpty) return const RenameRuleVerdict(winner: null, losers: []);
  List<RenameRule> matching = matchingRules(key, accountPk, renameRuleAppliesToExternalRows, rules);
  RenameRule? winner = matching.firstOrNull;
  List<RenameRuleLoss> losers = [
    for (RenameRule rule in matching.skip(1))
      RenameRuleLoss(rule, RenameRuleLossReason.order, step: ruleOrderStep(winner!, rule)),
  ];
  for (RenameRule rule in rules) {
    if (rule.isDeclined || matching.contains(rule) || !patternMatches(rule.pattern, key)) {
      continue;
    }
    losers.add(
      RenameRuleLoss(
        rule,
        !rule.enabled
            ? RenameRuleLossReason.off
            : !rule.appliesToTarget(renameRuleAppliesToExternalRows)
            ? RenameRuleLossReason.otherTarget
            : RenameRuleLossReason.otherAccount,
      ),
    );
  }
  return RenameRuleVerdict(winner: winner, losers: losers);
}
