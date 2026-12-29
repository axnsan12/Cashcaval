import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/merchantNames.dart';

// Merchant rename rules (docs/features/merchant-rename-rules.md §6.2–§6.6): glob patterns, which
// rule wins for a merchant key, learning a pattern from a rename, suggestions from history,
// conflicts, and the past titles a rule may rename. Pure Dart: the app maps its MerchantRenameRules
// rows to RenameRule.

// A rename rule, with the fields of a MerchantRenameRules row (§5) that the engine reads.
class RenameRule {
  const RenameRule({
    required this.pk,
    required this.pattern,
    required this.displayName,
    this.categoryFk,
    this.subCategoryFk,
    this.externalAccountFk,
    this.appliesTo = renameRuleAppliesToExternalRows | renameRuleAppliesToCsvImport,
    this.origin = RenameRuleOrigin.manual,
    this.enabled = true,
    this.priority = 0,
    this.examples = const [],
    required this.dateCreated,
  });

  final String pk;
  // A normalised glob pattern (§6.2), such as "ZIPRIDE*".
  final String pattern;
  final String displayName;
  final String? categoryFk;
  final String? subCategoryFk;
  // Null: every account. Otherwise the rule applies only to this external account's rows.
  final String? externalAccountFk;
  // The targets as the database stores them (renameRuleTargets).
  final int appliesTo;
  final RenameRuleOrigin origin;
  final bool enabled;
  final int priority;
  // Up to five raw merchant texts the rule was learned from.
  final List<String> examples;
  final DateTime dateCreated;

  bool get isDeclined => origin == RenameRuleOrigin.declined;

  // Whether the rule renames anything: on, and not a declined merchant.
  bool get isActive => enabled && !isDeclined;

  // The targets as a set of bits, among renameRuleAppliesToExternalRows, renameRuleAppliesToCsvImport and
  // renameRuleAppliesToReceipts.
  int get targets => renameRuleTargets(appliesTo);

  bool appliesToTarget(int target) => targets & target != 0;

  // Whether the rule applies to the rows of an external account. A null account takes global rules
  // only.
  bool appliesToAccount(String? externalAccountPk) =>
      externalAccountFk == null || externalAccountFk == externalAccountPk;

  @override
  String toString() => 'RenameRule($pk, $pattern → $displayName)';
}

// Returns typed text as a stored pattern: in the key's character set (§6.1 steps 1 and 2), with
// runs of spaces and of '*' collapsed, and trimmed.
String normalizePattern(String text) =>
    foldMerchantText(text).replaceAll(RegExp(' +'), ' ').replaceAll(RegExp(r'\*+'), '*').trim();

// Returns whether a normalised merchant key matches a glob pattern (§6.2). A '*' matches any run of
// characters. Without '*' at its start the pattern must match at the start of the key, and without
// '*' at its end it must match up to the end. A '?' in the key matches any character, because some
// banks write '?' for characters they cannot encode.
bool patternMatches(String pattern, String key) {
  List<String> segments = pattern.split('*');
  if (segments.length == 1) {
    return key.length == pattern.length && _segmentAt(key, pattern, 0);
  }
  String first = segments.first;
  String last = segments.last;
  if (!_segmentAt(key, first, 0)) return false;
  int position = first.length;
  int end = key.length - last.length;
  if (end < position || !_segmentAt(key, last, end)) return false;
  for (int i = 1; i < segments.length - 1; i++) {
    String segment = segments[i];
    if (segment.isEmpty) continue;
    int found = _indexOfSegment(key, segment, position, end);
    if (found < 0) return false;
    position = found + segment.length;
  }
  return true;
}

// Returns whether the segment occurs in the key at the index.
bool _segmentAt(String key, String segment, int index) {
  if (index < 0 || index + segment.length > key.length) return false;
  for (int j = 0; j < segment.length; j++) {
    String c = key[index + j];
    if (c != '?' && c != segment[j]) return false;
  }
  return true;
}

// Returns the first index from start on where the segment occurs and ends by end, or -1.
int _indexOfSegment(String key, String segment, int start, int end) {
  for (int i = start; i + segment.length <= end; i++) {
    if (_segmentAt(key, segment, i)) return i;
  }
  return -1;
}

// Returns the number of literal characters in a pattern (§6.2).
int patternSpecificity(String pattern) => pattern.replaceAll('*', '').length;

bool patternAnchoredAtStart(String pattern) => !pattern.startsWith('*');

// Returns whether `pattern` narrows `other` (§6.6): `other`, used as a glob, matches the text of
// `pattern`, and not the other way round. Two patterns that match each other's text name the same
// merchants, so neither narrows the other.
bool narrows(String pattern, String other) =>
    patternMatches(other, pattern) && !patternMatches(pattern, other);

// The steps of §6.3, in the order they decide which of two rules wins.
enum RenameRuleOrderStep { priority, account, specificity, anchor, origin, dateCreated, pk }

int _compareAt(RenameRuleOrderStep step, RenameRule a, RenameRule b) => switch (step) {
  RenameRuleOrderStep.priority => b.priority.compareTo(a.priority),
  RenameRuleOrderStep.account => _rank(
    a.externalAccountFk != null,
  ).compareTo(_rank(b.externalAccountFk != null)),
  RenameRuleOrderStep.specificity => patternSpecificity(
    b.pattern,
  ).compareTo(patternSpecificity(a.pattern)),
  RenameRuleOrderStep.anchor => _rank(
    patternAnchoredAtStart(a.pattern),
  ).compareTo(_rank(patternAnchoredAtStart(b.pattern))),
  RenameRuleOrderStep.origin => _rank(
    a.origin == RenameRuleOrigin.manual,
  ).compareTo(_rank(b.origin == RenameRuleOrigin.manual)),
  RenameRuleOrderStep.dateCreated => b.dateCreated.compareTo(a.dateCreated),
  RenameRuleOrderStep.pk => a.pk.compareTo(b.pk),
};

// Ranks a preferred rule first.
int _rank(bool preferred) => preferred ? 0 : 1;

// Returns the step of §6.3 that puts one of two rules before the other, or null when they share a
// primary key. Both rules must apply to the same row, so a limited rule is limited to the row's
// account.
RenameRuleOrderStep? ruleOrderStep(RenameRule a, RenameRule b) {
  for (RenameRuleOrderStep step in RenameRuleOrderStep.values) {
    if (_compareAt(step, a, b) != 0) return step;
  }
  return null;
}

// Orders rules by §6.3: a negative result puts `a` first. The order is total, so every device picks
// the same rule.
int compareRules(RenameRule a, RenameRule b) {
  RenameRuleOrderStep? step = ruleOrderStep(a, b);
  return step == null ? 0 : _compareAt(step, a, b);
}

// Returns the active rules that rename a key for a target (renameRuleAppliesToExternalRows,
// renameRuleAppliesToCsvImport or renameRuleAppliesToReceipts) on an external account, the winner first. With a null
// account, only global rules apply.
List<RenameRule> matchingRules(
  String key,
  String? accountPk,
  int target,
  Iterable<RenameRule> rules,
) =>
    rules
        .where(
          (rule) =>
              rule.isActive &&
              rule.appliesToTarget(target) &&
              rule.appliesToAccount(accountPk) &&
              patternMatches(rule.pattern, key),
        )
        .toList()
      ..sort(compareRules);

// Returns the rule that renames a key (§6.3), or null when none matches.
RenameRule? winningRule(String key, String? accountPk, int target, Iterable<RenameRule> rules) {
  List<RenameRule> matching = matchingRules(key, accountPk, target, rules);
  return matching.isEmpty ? null : matching.first;
}

// The guards of §4.8 on patterns.
const int renamePatternMinCharacters = 3;
const int renamePatternBroadKeys = 50;
const double renamePatternBroadShare = 0.2;
// The share guard needs at least this many matched keys, so a small set of merchants doesn't make
// every pattern that matches two of them look broad.
const int renamePatternBroadShareMinKeys = 5;
// The share of links one name needs to count as the merchant's name.
const double dominantNameShare = 0.6;
// The links a merchant key needs before suggestions from history consider it (§6.5).
const int historySuggestionMinLinks = 3;

// What the guards of §4.8 say about a pattern.
class PatternCheck {
  const PatternCheck({
    required this.matchedKeys,
    required this.merchantKeyCount,
    required this.tooShort,
    required this.tooBroad,
    required this.declinedKeys,
  });

  // The user's merchant keys that the pattern matches.
  final List<String> matchedKeys;
  final int merchantKeyCount;
  // Fewer than 3 letters or digits: the rule can't be saved.
  final bool tooShort;
  // More than 50 keys, or more than 20 % of them: saving needs a second tap.
  final bool tooBroad;
  // Matched keys that a declined rule covers: the editor warns and lists them.
  final List<String> declinedKeys;
}

// Checks a pattern against the guards of §4.8. `merchantKeys` are the user's merchant keys, and
// `rules` supplies the declined rules. A pattern that matches one key names one merchant, so it is
// never too broad.
PatternCheck checkPattern(
  String pattern, {
  Iterable<String> merchantKeys = const [],
  Iterable<RenameRule> rules = const [],
}) {
  Set<String> keys = merchantKeys.toSet();
  List<String> matched = keys.where((key) => patternMatches(pattern, key)).toList();
  List<RenameRule> declined = rules.where((rule) => rule.isDeclined).toList();
  int characters = RegExp('[A-Z0-9]').allMatches(pattern).length;
  return PatternCheck(
    matchedKeys: matched,
    merchantKeyCount: keys.length,
    tooShort: characters < renamePatternMinCharacters,
    tooBroad:
        matched.length > renamePatternBroadKeys ||
        (matched.length >= renamePatternBroadShareMinKeys &&
            matched.length > keys.length * renamePatternBroadShare),
    declinedKeys: matched
        .where((key) => declined.any((rule) => patternMatches(rule.pattern, key)))
        .toList(),
  );
}

// A rule offer learned from a rename (§6.4 steps 3–6).
class RenameRuleProposal {
  const RenameRuleProposal({
    required this.pattern,
    required this.check,
    required this.nameCount,
    required this.preferJustThisOne,
  });

  final String pattern;
  final PatternCheck check;
  // The different names the user has given the merchant, the new one included.
  final int nameCount;
  // Whether the prompt defaults to "Just this one" (§4.8): the user has named the merchant several
  // ways, and no name holds 60 %.
  final bool preferJustThisOne;

  // Whether the pattern is "starts with" rather than "contains".
  bool get startsWith => patternAnchoredAtStart(pattern);
}

final RegExp _tokenPattern = RegExp(r'[^ */.]+');
final RegExp _letter = RegExp('[A-Z]');
final RegExp _digit = RegExp('[0-9]');

int _letterCount(String text) => _letter.allMatches(text).length;

// Returns the tokens of a merchant key (§6.4 step 3): the runs between spaces, '*', '/' and '.'.
List<RegExpMatch> merchantTokens(String key) => _tokenPattern.allMatches(key).toList();

// Returns the pattern that some tokens of a merchant key make (§6.2). `chosen` holds the indexes of
// at least one token. Neighbouring tokens keep the text between them, and one '*' stands for the
// tokens left out between two chosen ones. With `startsWith` and the first token chosen, the pattern
// starts where the key starts. Otherwise a '*' comes first. The pattern always matches the key.
String patternOfTokens(String key, Iterable<int> chosen, {required bool startsWith}) {
  List<RegExpMatch> tokens = merchantTokens(key);
  List<int> picked = chosen.toSet().toList()..sort();
  StringBuffer out = StringBuffer(
    startsWith && picked.first == 0 ? key.substring(0, tokens.first.start) : '*',
  );
  for (int i = 0; i < picked.length; i++) {
    RegExpMatch token = tokens[picked[i]];
    if (i > 0) {
      bool neighbours = picked[i] == picked[i - 1] + 1;
      out.write(neighbours ? key.substring(tokens[picked[i - 1]].end, token.start) : '*');
    }
    out.write(token[0]);
  }
  out.write('*');
  return normalizePattern(out.toString());
}

// Returns the tokens of a merchant key that make a pattern, the first ones when a token repeats, or
// null when no choice of tokens makes it. It is the inverse of patternOfTokens.
Set<int>? tokensOfPattern(String key, String pattern) {
  int count = merchantTokens(key).length;
  bool startsWith = patternAnchoredAtStart(pattern);
  // The last token and the pattern length of the choices that lead nowhere.
  Set<(int, int)> deadEnds = {};
  Set<int>? extend(List<int> chosen) {
    if (chosen.isNotEmpty) {
      String made = patternOfTokens(key, chosen, startsWith: startsWith);
      if (made == pattern) return chosen.toSet();
      String text = made.substring(0, made.length - 1);
      if (!pattern.startsWith(text) || !deadEnds.add((chosen.last, text.length))) return null;
    }
    for (int i = chosen.isEmpty ? 0 : chosen.last + 1; i < count; i++) {
      Set<int>? found = extend([...chosen, i]);
      if (found != null) return found;
    }
    return null;
  }

  return extend(const []);
}

// Returns the merchant key whose tokens show a pattern: the first one with a choice of tokens that makes the pattern,
// else the first one that the pattern matches, else the first one. Returns null without a key.
String? keyForPattern(String pattern, List<String> keys) =>
    keys.where((key) => tokensOfPattern(key, pattern) != null).firstOrNull ??
    keys.where((key) => patternMatches(pattern, key)).firstOrNull ??
    keys.firstOrNull;

// Returns the pattern that §6.4 steps 3–5 learn from a merchant key and the user's new name, or
// null when nothing qualifies. The anchor is the first run of tokens whose text equals the folded
// name or starts with it, else the longest run of at least 4 letters that the name starts with.
// Facilitator tokens never anchor, and their letters don't count in step 5.
String? learnPattern(String key, String newName) {
  List<RegExpMatch> tokens = merchantTokens(key);
  String name = foldMerchantText(newName).replaceAll(RegExp(r'[ */.]'), '');
  bool isFacilitator(int i) => paymentFacilitators.contains(tokens[i][0]);
  if (name.isNotEmpty) {
    for (int i = 0; i < tokens.length; i++) {
      if (isFacilitator(i)) continue;
      int? anchorEnd;
      String run = '';
      for (int j = i; j < tokens.length && !isFacilitator(j); j++) {
        run += tokens[j][0]!;
        if (run.startsWith(name)) {
          anchorEnd = j;
          break;
        }
        if (!name.startsWith(run)) break;
        if (_letterCount(run) >= 4) anchorEnd = j;
      }
      if (anchorEnd == null) continue;
      return patternOfTokens(key, [
        for (int j = i; j <= anchorEnd; j++) j,
      ], startsWith: i == 0);
    }
  }
  // No anchor: the leading tokens before the first one with a digit, then the longest token.
  int lead = tokens.indexWhere((token) => token[0]!.contains(_digit));
  if (lead < 0) lead = tokens.length;
  List<int> leading = [for (int i = 0; i < lead; i++) i];
  String leadText = [
    for (int i in leading)
      if (!isFacilitator(i)) tokens[i][0]!,
  ].join();
  int leadLetters = _letterCount(leadText);
  if (leadLetters >= 4) return patternOfTokens(key, leading, startsWith: true);
  int? longest;
  for (int i = 0; i < tokens.length; i++) {
    String token = tokens[i][0]!;
    if (isFacilitator(i) || _letterCount(token) < 4) continue;
    if (longest == null || token.length > tokens[longest][0]!.length) longest = i;
  }
  if (longest == null) return null;
  // The longest word may be a city, as in "VEL 0047 LAKESIDE". A short leading word that looks like
  // the merchant stays in front of it: one of 3 letters, or one that the new name starts with.
  bool keepLead = leadLetters == 3 || (leadLetters > 0 && name.startsWith(leadText));
  return patternOfTokens(key, [if (keepLead) ...leading, longest], startsWith: keepLead);
}

// Returns how often each name occurs, trimmed and ignoring case. Empty names don't count.
Map<String, int> _nameCounts(Iterable<String> names) {
  Map<String, int> counts = {};
  for (String name in names) {
    String folded = name.trim().toLowerCase();
    if (folded.isEmpty) continue;
    counts[folded] = (counts[folded] ?? 0) + 1;
  }
  return counts;
}

// Returns whether the names spread over at least 2 different ones with none holding 60 %.
bool _namesSpread(Map<String, int> counts) {
  if (counts.length < 2) return false;
  int total = counts.values.fold(0, (sum, count) => sum + count);
  return counts.values.reduce(max) < total * dominantNameShare;
}

// Proposes a rule from a rename (§6.4 steps 3–6), or returns null when there is no offer: no
// pattern qualifies, a declined rule matches the key, or the pattern is too short. `merchantKeys`
// are the user's merchant keys and `rules` their rules, declined ones included. `linkedNames` are
// the titles of the Cashcaval transactions linked to the key's external transactions, without the one
// being renamed. Call looksLikePerson first.
RenameRuleProposal? proposePattern(
  String key,
  String newName, {
  Iterable<String> merchantKeys = const [],
  Iterable<RenameRule> rules = const [],
  Iterable<String> linkedNames = const [],
}) {
  String? pattern = learnPattern(key, newName);
  if (pattern == null) return null;
  if (rules.any((rule) => rule.isDeclined && patternMatches(rule.pattern, key))) return null;
  PatternCheck check = checkPattern(pattern, merchantKeys: merchantKeys, rules: rules);
  if (check.tooShort) return null;
  Map<String, int> counts = _nameCounts([...linkedNames, newName]);
  return RenameRuleProposal(
    pattern: pattern,
    check: check,
    nameCount: counts.length,
    preferJustThisOne: _namesSpread(counts),
  );
}

// The kindHint values of a transfer between people (external plan §7.1.1).
const Set<String> personKindHints = {'transfer', 'settleUp'};

// A word of letters, joined by hyphens or apostrophes. A '?' counts as a letter, because some banks
// write '?' for the letters they cannot encode.
final RegExp _alphabeticWord = RegExp(r"^[A-Z?]+(?:['-][A-Z?]+)*$");

// Returns whether the text is 2–4 alphabetic words without digits, '*', '.' or a legal form.
bool _personShaped(String text) {
  List<String> words = normalizeMerchant(text).split(' ').where((w) => w.isNotEmpty).toList();
  return words.length >= 2 &&
      words.length <= 4 &&
      words.every((word) => _alphabeticWord.hasMatch(word) && !isLegalForm(word));
}

Set<String> _wordSet(String text) =>
    normalizeMerchant(text).split(' ').where((word) => word.isNotEmpty).toSet();

// Returns whether a merchant key looks like a person (§6.4 step 2). Cashcaval then offers no rule. A
// transfer or settle-up (`kindHint`) looks like a person when its counterparty is 2–4 alphabetic
// words without digits, '*', '.' or a legal form; `counterparty` defaults to the key. Any key does
// when it has the words of a Splitwise friend's name in any order, or when `linkedNames` spread
// over at least 2 names with none holding 60 %.
bool looksLikePerson(
  String key, {
  String? counterparty,
  String? kindHint,
  Iterable<String> friendNames = const [],
  Iterable<String> linkedNames = const [],
}) {
  if (personKindHints.contains(kindHint) && _personShaped(counterparty ?? key)) return true;
  Set<String> keyWords = _wordSet(key);
  for (String friend in friendNames) {
    Set<String> friendWords = _wordSet(friend);
    if (friendWords.isNotEmpty &&
        friendWords.length == keyWords.length &&
        friendWords.containsAll(keyWords)) {
      return true;
    }
  }
  return _namesSpread(_nameCounts(linkedNames));
}

// Returns whether the text looks like merchant text: it holds digits, '*' or a web address.
bool looksLikeMerchantText(String text) =>
    text.contains(_digit) || text.contains('*') || containsWebAddress(text);

// Returns whether a transaction's old title came from merchant text (§6.4 step 1). It did when it
// equals, ignoring case, the external display name, the raw counterparty or the fallback name, or
// when it holds digits, '*' or a web address. `fallbackName` defaults to the counterparty's.
bool cameFromMerchantText(
  String title, {
  String? displayName,
  String? counterparty,
  String? fallbackName,
}) {
  String folded = title.trim().toLowerCase();
  if (folded.isEmpty) return false;
  fallbackName ??= counterparty == null ? null : fallbackMerchantName(counterparty);
  for (String? name in [displayName, counterparty, fallbackName]) {
    if (name != null && name.trim().toLowerCase() == folded) return true;
  }
  return looksLikeMerchantText(title);
}

// One Cashcaval transaction linked to an external transaction, as suggestions from history see it.
class MerchantLink {
  const MerchantLink({
    required this.key,
    required this.title,
    this.counterparty,
    this.displayName,
    this.kindHint,
  });

  // The external transaction's merchant key.
  final String key;
  // The Cashcaval transaction's title.
  final String title;
  final String? counterparty;
  final String? displayName;
  final String? kindHint;
}

// A rule that suggestions from history propose (§6.5, RR-08).
class HistorySuggestion {
  const HistorySuggestion({
    required this.key,
    required this.pattern,
    required this.displayName,
    required this.count,
    required this.total,
  });

  final String key;
  final String pattern;
  final String displayName;
  // The links named this way, and all the key's links: "8 of 9 named this way".
  final int count;
  final int total;
}

// Proposes rules from the user's links (§6.5). A key qualifies with at least 3 links, one name
// holding at least 60 % of them, no active rule matching it, no declined rule covering it, and no
// sign of a person (looksLikePerson). The name must not come from merchant text
// (cameFromMerchantText). Proposals go by link count, and a pattern shows once.
List<HistorySuggestion> historySuggestions(
  Iterable<MerchantLink> links, {
  Iterable<RenameRule> rules = const [],
  Iterable<String> friendNames = const [],
}) {
  Map<String, List<MerchantLink>> linksByKey = {};
  for (MerchantLink link in links) {
    linksByKey.putIfAbsent(link.key, () => []).add(link);
  }
  List<HistorySuggestion> suggestions = [];
  for (MapEntry<String, List<MerchantLink>> entry in linksByKey.entries) {
    String key = entry.key;
    // Titles that came from merchant text are not names the user chose, so they don't count.
    List<MerchantLink> keyLinks = [
      for (MerchantLink link in entry.value)
        if (!cameFromMerchantText(link.title,
            displayName: link.displayName, counterparty: link.counterparty))
          link,
    ];
    if (keyLinks.length < historySuggestionMinLinks) continue;
    Map<String, int> counts = _nameCounts(keyLinks.map((link) => link.title));
    if (counts.isEmpty) continue;
    MapEntry<String, int> top = counts.entries.reduce((a, b) => b.value > a.value ? b : a);
    if (top.value < keyLinks.length * dominantNameShare) continue;
    String name = _commonSpelling(keyLinks.map((link) => link.title.trim()), top.key);
    if (keyLinks.any(
      (link) => cameFromMerchantText(
        name,
        displayName: link.displayName,
        counterparty: link.counterparty,
      ),
    )) {
      continue;
    }
    if (rules.any((rule) => rule.isActive && patternMatches(rule.pattern, key))) continue;
    List<String> titles = [for (MerchantLink link in keyLinks) link.title];
    if (keyLinks.any(
      (link) => looksLikePerson(
        key,
        counterparty: link.counterparty,
        kindHint: link.kindHint,
        friendNames: friendNames,
        linkedNames: titles,
      ),
    )) {
      continue;
    }
    RenameRuleProposal? proposal = proposePattern(key, name, rules: rules);
    if (proposal == null) continue;
    suggestions.add(
      HistorySuggestion(
        key: key,
        pattern: proposal.pattern,
        displayName: name,
        count: top.value,
        total: keyLinks.length,
      ),
    );
  }
  suggestions.sort((a, b) {
    int byTotal = b.total.compareTo(a.total);
    return byTotal != 0 ? byTotal : a.key.compareTo(b.key);
  });
  Set<String> patterns = {};
  return suggestions.where((suggestion) => patterns.add(suggestion.pattern)).toList();
}

// Returns the most common spelling among the names that fold to `folded`, the first one on a tie.
String _commonSpelling(Iterable<String> names, String folded) {
  Map<String, int> counts = {};
  for (String name in names) {
    if (name.toLowerCase() == folded) counts[name] = (counts[name] ?? 0) + 1;
  }
  return counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
}

// Two rules that name some of the user's merchants differently (§6.6, RR-07).
class RenameRuleConflict {
  const RenameRuleConflict({
    required this.winner,
    required this.loser,
    required this.keys,
    required this.reason,
  });

  // The rule that wins today where both match (§6.3).
  final RenameRule winner;
  final RenameRule loser;
  // The keys both rules match.
  final List<String> keys;
  // The step of §6.3 that makes the winner win.
  final RenameRuleOrderStep reason;
}

// Returns the priority that makes a chosen rule win a conflict: one more than the highest priority
// among the rules in it (§6.6).
int priorityToWin(Iterable<RenameRule> rules) =>
    rules.map((rule) => rule.priority).fold(0, max) + 1;

// Returns whether two rules can rename the same row: their accounts and targets overlap.
bool _canMeet(RenameRule a, RenameRule b) =>
    (a.externalAccountFk == null ||
        b.externalAccountFk == null ||
        a.externalAccountFk == b.externalAccountFk) &&
    a.targets & b.targets != 0;

// Returns the conflicts among the active rules over the user's keys (§6.6). Two rules conflict
// when both match at least one key, they give different names ignoring case, and neither narrows
// the other. The keys are the merchant keys of the external transactions plus the normalised
// titles of Cashcaval transactions that came from merchant text. Rules that never rename the same row,
// by account or by target, don't conflict.
List<RenameRuleConflict> conflicts(Iterable<RenameRule> rules, Iterable<String> keys) {
  List<RenameRule> active = rules.where((rule) => rule.isActive).toList();
  List<String> distinctKeys = keys.toSet().toList();
  List<Set<String>> matched = [
    for (RenameRule rule in active)
      distinctKeys.where((key) => patternMatches(rule.pattern, key)).toSet(),
  ];
  List<RenameRuleConflict> found = [];
  for (int i = 0; i < active.length; i++) {
    for (int j = i + 1; j < active.length; j++) {
      RenameRule a = active[i];
      RenameRule b = active[j];
      if (!_canMeet(a, b)) continue;
      if (a.displayName.trim().toLowerCase() == b.displayName.trim().toLowerCase()) continue;
      if (narrows(a.pattern, b.pattern) || narrows(b.pattern, a.pattern)) continue;
      List<String> shared = distinctKeys
          .where((key) => matched[i].contains(key) && matched[j].contains(key))
          .toList();
      RenameRuleOrderStep? reason = ruleOrderStep(a, b);
      if (shared.isEmpty || reason == null) continue;
      bool aWins = compareRules(a, b) < 0;
      found.add(
        RenameRuleConflict(
          winner: aWins ? a : b,
          loser: aWins ? b : a,
          keys: shared,
          reason: reason,
        ),
      );
    }
  }
  return found;
}

// A Cashcaval transaction's title, as renaming past transactions sees it.
class PastTitle {
  const PastTitle({
    required this.pk,
    required this.title,
    required this.walletPk,
    this.date,
    this.categoryFk,
    this.subCategoryFk,
  });

  final String pk;
  final String title;
  // The transaction's date, when the loader knows it.
  final DateTime? date;
  // The Cashcaval account the transaction belongs to.
  final String walletPk;
  // The transaction's category and subcategory, when the loader knows them.
  final String? categoryFk;
  final String? subCategoryFk;
}

// The merchant text of an external transaction.
class MerchantText {
  const MerchantText({required this.key, this.counterparty, this.displayName, this.fallbackName});

  final String key;
  // The raw counterparty, as the source gave it.
  final String? counterparty;
  // The display name before the rule.
  final String? displayName;
  // Defaults to the counterparty's fallback name.
  final String? fallbackName;
}

// Returns the past titles a rule would rename (§6.4 step 7, RR-12). In scope are the transactions
// of `walletPk`, the Cashcaval account linked to the rule's external account, or of every account for
// a global rule. A title qualifies when it equals, ignoring case, the counterparty, display name or
// fallback name of a key the pattern matches. It also qualifies when the pattern matches its
// normalised form and the title holds digits, '*' or a web address. A title that already equals
// the rule's name doesn't count.
List<PastTitle> rawLookingTitles(
  RenameRule rule,
  Iterable<PastTitle> transactions,
  Iterable<MerchantText> names, {
  String? walletPk,
  Set<String> locationTokens = const {},
}) {
  if (rule.externalAccountFk != null && walletPk == null) return [];
  Set<String> rawNames = {};
  for (MerchantText name in names) {
    if (!patternMatches(rule.pattern, name.key)) continue;
    String? fallback =
        name.fallbackName ??
        (name.counterparty == null
            ? null
            : fallbackMerchantName(name.counterparty!, locationTokens: locationTokens));
    for (String? text in [name.counterparty, name.displayName, fallback]) {
      if (text != null && text.trim().isNotEmpty) rawNames.add(text.trim().toLowerCase());
    }
  }
  return transactions.where((transaction) {
    if (rule.externalAccountFk != null && transaction.walletPk != walletPk) return false;
    String title = transaction.title.trim();
    if (title.isEmpty || title == rule.displayName) return false;
    if (rawNames.contains(title.toLowerCase())) return true;
    return looksLikeMerchantText(title) &&
        patternMatches(rule.pattern, normalizeMerchant(title));
  }).toList();
}
