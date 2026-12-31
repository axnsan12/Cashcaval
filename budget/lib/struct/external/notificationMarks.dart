import 'package:budget/struct/external/notificationOptionalParts.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:flutter/foundation.dart' show setEquals;

// The marks that a user puts on the words of a sample notification, and the pattern that they become
// (docs/features/notification-templates.md §2).
//
// The amount, the merchant and the card are read. Required words have to be in every notification, in the
// sample's order. All other words are free: they can differ, be missing, or have others between them. The original amount
// and the balance are read where they are printed (notificationOptionalParts.dart).

// What the chips of the template page mark.
enum NotificationMark { amount, original, balance, merchant, card, required, income }

// The marked words of a sample, by their index in `notificationTokens`. The merchant and the card are runs of words, from
// the first to the last.
class NotificationMarks {
  const NotificationMarks({
    this.amount,
    this.currency,
    this.original,
    this.balance,
    this.merchant,
    this.card,
    this.added = const {},
    this.freed = const {},
    this.income = const {},
    this.filter = const {},
  });

  // The number with the currency beside it.
  final int? amount;
  // A currency that is a word of its own.
  final int? currency;
  // The amount in the currency that the payment was made in, and the account's balance: a number, with its currency when
  // that is a word of its own.
  final (int, int)? original;
  final (int, int)? balance;
  final (int, int)? merchant;
  final (int, int)? card;
  // The words that the user made required, and those that the user freed, against `defaultRequired`.
  final Set<int> added;
  final Set<int> freed;
  // Words that mean money came in, in lower case.
  final Set<String> income;
  // The texts by which a template of a version up to 7.4.0 tells payments from other notifications. Each keeps doing that
  // while its words are required.
  final Set<String> filter;

  // The amount with a currency that is a word of its own right beside it, from the first to the last.
  (int, int)? amountRun(List<NotificationToken> tokens) {
    if (amount == null) return null;
    if (currency != null && (currency! - amount!).abs() == 1 && tokens[currency!].line == tokens[amount!].line) {
      return currency! < amount! ? (currency!, amount!) : (amount!, currency!);
    }
    return (amount!, amount!);
  }

  bool get isEmpty =>
      amount == null &&
      currency == null &&
      original == null &&
      balance == null &&
      merchant == null &&
      card == null &&
      added.isEmpty &&
      freed.isEmpty &&
      income.isEmpty;

  bool sameAs(NotificationMarks other) =>
      amount == other.amount &&
      currency == other.currency &&
      original == other.original &&
      balance == other.balance &&
      merchant == other.merchant &&
      card == other.card &&
      setEquals(added, other.added) &&
      setEquals(freed, other.freed) &&
      setEquals(income, other.income);

  // Returns what the word at `i` is marked as, or null. Required words aren't counted.
  NotificationMark? markOf(int i) {
    bool within((int, int)? run) => run != null && i >= run.$1 && i <= run.$2;
    if (i == amount || i == currency) return NotificationMark.amount;
    if (within(original)) return NotificationMark.original;
    if (within(balance)) return NotificationMark.balance;
    if (within(merchant)) return NotificationMark.merchant;
    if (within(card)) return NotificationMark.card;
    return null;
  }

  // Returns the words that have to be in every notification.
  Set<int> requiredIn(List<NotificationToken> tokens) => {
        ...defaultRequired(tokens, this).difference(freed),
        ...added,
      }..removeWhere((i) => markOf(i) != null);

  // Returns the marks after a tap on the word at `i` while the chip `mode` is on.
  NotificationMarks tapped(NotificationMark mode, int i, List<NotificationToken> tokens) {
    NotificationToken token = tokens[i];
    int? amount = this.amount;
    int? currency = this.currency;
    (int, int)? original = this.original;
    (int, int)? balance = this.balance;
    (int, int)? merchant = this.merchant;
    (int, int)? card = this.card;
    Set<int> added = {...this.added};
    Set<int> freed = {...this.freed};
    Set<String> income = {...this.income};
    // Takes the word out of the run of another mark. A run ends before it, or starts after it.
    (int, int)? without((int, int)? run, [int? word]) {
      int at = word ?? i;
      if (run == null || at < run.$1 || at > run.$2) return run;
      if (at > run.$1) return (run.$1, at - 1);
      return at < run.$2 ? (at + 1, run.$2) : null;
    }

    bool overlap((int, int)? a, (int, int)? b) => a != null && b != null && a.$1 <= b.$2 && b.$1 <= a.$2;

    switch (mode) {
      case NotificationMark.amount:
        if (token.kind == NotificationTokenKind.currency) {
          currency = i == currency ? null : i;
        } else {
          // A currency beside the number belongs to it.
          int? beside(int amount) => tokens[amount].currency != null || !tokens[amount].isAmount
              ? null
              : [amount - 1, amount + 1]
                  .where((j) =>
                      j >= 0 &&
                      j < tokens.length &&
                      tokens[j].kind == NotificationTokenKind.currency &&
                      tokens[j].line == tokens[amount].line)
                  .firstOrNull;
          if (amount != null && currency != null && (currency - amount).abs() == 1) currency = null;
          amount = i == amount ? null : i;
          if (amount != null) currency = beside(amount) ?? currency;
          if (currency != null) {
            merchant = without(merchant, currency);
            card = without(card, currency);
          }
        }
        merchant = without(merchant);
        card = without(card);
      case NotificationMark.original || NotificationMark.balance:
        bool isBalance = mode == NotificationMark.balance;
        (int, int)? run = markOf(i) == mode ? null : _numberAt(i, tokens);
        if (run == null && markOf(i) != mode) return this;
        // An amount without a currency can't be one in another currency.
        if (run != null && !isBalance && run.$1 == run.$2 && token.currency == null) return this;
        if (run case (int first, int last)) {
          for (int j = first; j <= last; j++) {
            if (j == amount) {
              if (currency != null && (currency - j).abs() == 1) currency = null;
              amount = null;
            }
            if (j == currency) currency = null;
            merchant = without(merchant, j);
            card = without(card, j);
          }
        }
        if (isBalance) {
          balance = run;
          if (overlap(original, run)) original = null;
        } else {
          original = run;
          if (overlap(balance, run)) balance = null;
        }
      case NotificationMark.merchant || NotificationMark.card:
        (int, int)? run = _tappedRun(mode == NotificationMark.merchant ? merchant : card, i);
        if (i == amount) {
          if (currency != null && (currency - i).abs() == 1) currency = null;
          amount = null;
        }
        if (i == currency) currency = null;
        if (mode == NotificationMark.merchant) {
          merchant = run;
          card = without(card);
        } else {
          card = run;
          merchant = without(merchant);
        }
      case NotificationMark.required:
        if (markOf(i) != null) return this;
        if (requiredIn(tokens).contains(i)) {
          added.remove(i);
          freed.add(i);
        } else {
          freed.remove(i);
          added.add(i);
        }
      case NotificationMark.income:
        String word = token.text.toLowerCase();
        if (!income.remove(word)) income.add(word);
    }
    // A number has one mark. The last tap says which.
    if (mode == NotificationMark.amount || mode == NotificationMark.merchant || mode == NotificationMark.card) {
      for (int? j in [i, amount, currency]) {
        if (j == null) continue;
        if (overlap(original, (j, j))) original = null;
        if (overlap(balance, (j, j))) balance = null;
      }
    }
    return NotificationMarks(
      amount: amount,
      currency: currency,
      original: original,
      balance: balance,
      merchant: merchant,
      card: card,
      added: added,
      freed: freed,
      income: income,
      filter: filter,
    );
  }

  // The marks as places in the sample, for a template's definition.
  Map<String, Object?> toJson(List<NotificationToken> tokens) {
    List<int> span(int first, int last) => [tokens[first].start, tokens[last].end];
    return {
      if (amount != null) "amount": span(amount!, amount!),
      if (currency != null) "currency": span(currency!, currency!),
      if (original != null) "original": span(original!.$1, original!.$2),
      if (balance != null) "balance": span(balance!.$1, balance!.$2),
      if (merchant != null) "merchant": span(merchant!.$1, merchant!.$2),
      if (card != null) "card": span(card!.$1, card!.$2),
      "required": [for (int i in requiredIn(tokens).toList()..sort()) span(i, i)],
      if (filter.isNotEmpty) "filter": filter.toList(),
    };
  }

  // Reads the marks of a definition back onto the words of its sample.
  static NotificationMarks fromJson(
    Map<String, Object?> json,
    List<NotificationToken> tokens, {
    Iterable<String> income = const [],
  }) {
    (int, int)? run(Object? span) {
      if (span is! List || span.length != 2 || span[0] is! int || span[1] is! int) return null;
      List<int> within = [
        for (int i = 0; i < tokens.length; i++)
          if (tokens[i].start < span[1] && tokens[i].end > span[0]) i,
      ];
      return within.isEmpty ? null : (within.first, within.last);
    }

    Iterable<int> within((int, int)? run) => run == null ? const [] : [for (int i = run.$1; i <= run.$2; i++) i];
    Iterable<int> amount = within(run(json["amount"]));
    return NotificationMarks(
      amount: amount.where((i) => tokens[i].isAmount).firstOrNull ?? amount.firstOrNull,
      currency: run(json["currency"])?.$1 ??
          amount.where((i) => tokens[i].kind == NotificationTokenKind.currency).firstOrNull,
      original: run(json["original"]),
      balance: run(json["balance"]),
      merchant: run(json["merchant"]),
      card: run(json["card"]),
      income: {for (String word in income) word.toLowerCase()},
      filter: {for (Object? text in json["filter"] as List? ?? const []) text.toString()},
    ).withRequired(
      {
        for (Object? span in json["required"] as List? ?? const [])
          if (run(span) case (int first, int _)) first,
      },
      tokens,
    );
  }

  // Whether these marks have an optional amount that `other` lacks.
  bool hasMoreThan(NotificationMarks other) =>
      original != null && other.original == null || balance != null && other.balance == null;

  // Returns the same marks with the optional amounts that `other` has on words without a mark.
  NotificationMarks withOptionalOf(NotificationMarks other) {
    (int, int)? unmarked((int, int)? run) =>
        run == null || [for (int i = run.$1; i <= run.$2; i++) i].any((i) => markOf(i) != null) ? null : run;
    return NotificationMarks(
      amount: amount,
      currency: currency,
      original: original ?? unmarked(other.original),
      balance: balance ?? unmarked(other.balance),
      merchant: merchant,
      card: card,
      added: added,
      freed: freed,
      income: income,
      filter: filter,
    );
  }

  // Returns the same marks with exactly these required words.
  NotificationMarks withRequired(Set<int> required, List<NotificationToken> tokens) {
    Set<int> usual = defaultRequired(tokens, this);
    return NotificationMarks(
      amount: amount,
      currency: currency,
      original: original,
      balance: balance,
      merchant: merchant,
      card: card,
      added: required.difference(usual),
      freed: usual.difference(required),
      income: income,
      filter: filter,
    );
  }
}

// Returns the number at `i` with a currency beside it that is a word of its own, or null when the word is no part of an
// amount.
(int, int)? _numberAt(int i, List<NotificationToken> tokens) {
  bool isCurrency(int j) =>
      j >= 0 &&
      j < tokens.length &&
      tokens[j].line == tokens[i].line &&
      tokens[j].kind == NotificationTokenKind.currency;
  if (isCurrency(i)) {
    int? number = [i - 1, i + 1]
        .where((j) =>
            j >= 0 &&
            j < tokens.length &&
            tokens[j].line == tokens[i].line &&
            tokens[j].isAmount &&
            tokens[j].currency == null)
        .firstOrNull;
    return number == null ? null : (number < i ? (number, i) : (i, number));
  }
  if (!tokens[i].isAmount) return null;
  if (tokens[i].currency != null) return (i, i);
  return isCurrency(i - 1) ? (i - 1, i) : (isCurrency(i + 1) ? (i, i + 1) : (i, i));
}

// Returns a run of words after a tap on the word at `i`: a tap beside it makes it longer, a tap on its end makes it
// shorter, and a tap anywhere else starts a new one.
(int, int)? _tappedRun((int, int)? run, int i) {
  if (run == null) return (i, i);
  var (start, end) = run;
  if (i == end + 1) return (start, i);
  if (i == start - 1) return (i, end);
  if (start == end && i == start) return null;
  if (i == end) return (start, end - 1);
  if (i == start) return (start + 1, end);
  return (i, i);
}

// Returns the words that are required from the start. They show which amount is meant, and where a name begins and ends:
//
// - up to two words before the amount on its line, with the punctuation and the amounts between them and it, else the
//   word, number, date or time after it, with the punctuation up to that;
// - the word before the card, else the punctuation before it;
// - what stands right beside the merchant, a card's name and a currency that stands apart. After punctuation, the next
//   word counts too, because a name can hold a stop or a bracket of its own.
//
// A payment without an original amount or a balance has to be read as well, so the words of these parts aren't among them,
// and what stands on the other side of such a part is beside the mark.
Set<int> defaultRequired(List<NotificationToken> tokens, NotificationMarks marks) {
  Set<int> found = {};
  // Returns whether the word at `j` is on the line of the one at `i` and has no mark.
  bool beside(int i, int j) =>
      j >= 0 && j < tokens.length && tokens[j].line == tokens[i].line && marks.markOf(j) == null;
  List<OptionalPart> parts = optionalParts(tokens, marks);
  bool isOptional(int j, {bool? balance}) =>
      parts.any((p) => p.contains(j) && (balance == null || p.isBalance == balance));
  // Returns the next word in a direction that belongs to no optional part.
  int next(int j, int step) {
    j += step;
    while (isOptional(j)) {
      j += step;
    }
    return j;
  }

  if (marks.amountRun(tokens) case (int amount, int end)) {
    int words = 0;
    bool amountBefore = false;
    Set<int> before = {};
    for (int j = amount - 1; words < 2; j--) {
      if (isOptional(j, balance: false)) continue;
      if (isOptional(j) || !beside(amount, j)) break;
      // Another amount right before the marked one tells which of the two counts: "12.00 EUR (61.20 RON)".
      if (tokens[j].isAmount ? words > 0 : tokens[j].isSign ? words > 0 : !tokens[j].isWord) break;
      before.add(j);
      if (tokens[j].isAmount) amountBefore = true;
      if (tokens[j].isWord) words++;
    }
    if (words > 0 || amountBefore) {
      found.addAll(before);
    } else {
      int j = end + 1;
      while (isOptional(j, balance: false) || !isOptional(j) && beside(end, j) && tokens[j].isSign) {
        j++;
      }
      if (!isOptional(j) && beside(end, j) && tokens[j].kind != NotificationTokenKind.currency) {
        found.addAll([for (int k = end + 1; k <= j; k++) if (!isOptional(k)) k]);
      }
    }
  }
  void neighbours(int first, int last) {
    for (var (int at, int step) in [(first, -1), (last, 1)]) {
      int j = next(at, step);
      if (!beside(at, j)) continue;
      found.add(j);
      if (tokens[j].isSign && beside(at, next(j, step))) found.add(next(j, step));
    }
  }

  if (marks.merchant case (int first, int last)) neighbours(first, last);
  if (marks.currency case int currency when marks.amountRun(tokens)?.$1 == marks.amountRun(tokens)?.$2) {
    neighbours(currency, currency);
  }
  if (marks.card case (int first, int last)) {
    if (first == last && tokens[first].isDigits) {
      int j = next(first, -1);
      while (beside(first, j) && tokens[j].isSign) {
        j = next(j, -1);
      }
      if (beside(first, j) && tokens[j].isWord) {
        found.add(j);
      } else {
        found.addAll([for (int k = j + 1; k < first; k++) if (beside(first, k) && !isOptional(k)) k]);
      }
    } else {
      neighbours(first, last);
    }
  }
  return found;
}

// Returns the texts that tell a payment from other notifications: the required words right before the amount, else those
// right after it, else every required word. The filter of an earlier version counts too, where its words are required.
List<String> _paymentWords(
  String sample,
  List<NotificationToken> tokens,
  NotificationMarks marks,
  Set<int> required,
) {
  var (int start, int end) = marks.amountRun(tokens)!;
  List<OptionalPart> parts = optionalParts(tokens, marks);
  String? run(int step) {
    int? first;
    int? last;
    for (int j = (step < 0 ? start : end) + step; j >= 0 && j < tokens.length; j += step) {
      if (last == null && !required.contains(j) && parts.any((p) => p.contains(j) && !p.isBalance)) continue;
      if (!required.contains(j)) break;
      if (tokens[j].line != tokens[marks.amount!].line) break;
      if ((tokens[j].isSign || tokens[j].isAmount) && last == null) continue;
      if (!tokens[j].isWord) break;
      last ??= j;
      first = j;
    }
    if (first == null) return null;
    return step < 0
        ? sample.substring(tokens[first].start, tokens[last!].end)
        : sample.substring(tokens[last!].start, tokens[first].end);
  }

  List<String> words = switch (run(-1) ?? run(1)) {
    String words => [words],
    _ => [for (int i in required.toList()..sort()) if (tokens[i].isWord) tokens[i].text],
  };
  return [
    ...words,
    for (String text in marks.filter)
      if (_wordsOf(text, sample, tokens, required.contains) != null && !words.contains(text)) text,
  ];
}

// Returns the words of the sample that make up `text`, or null when none that `fits` do. Case and the kind of space don't
// matter.
List<int>? _wordsOf(String text, String sample, List<NotificationToken> tokens, bool Function(int) fits) {
  RegExp pattern = RegExp(
    text.trim().split(RegExp(r'\s+')).map(RegExp.escape).join(r'\s+'),
    caseSensitive: false,
    unicode: true,
  );
  for (RegExpMatch m in pattern.allMatches(sample)) {
    List<int> words = [
      for (int i = 0; i < tokens.length; i++)
        if (tokens[i].start < m.end && tokens[i].end > m.start) i,
    ];
    if (words.isEmpty || tokens[words.first].start != m.start || tokens[words.last].end != m.end) continue;
    if (words.every(fits)) return words;
  }
  return null;
}

const String _alphanumeric = r'[\p{L}\p{N}]';

// Returns the pattern of a required word. Inside another word, it is none.
String requiredWordPattern(NotificationToken token) {
  switch (token.kind) {
    case NotificationTokenKind.amount:
      return amountPattern(needsCurrency: false, beforeNumber: true);
    case NotificationTokenKind.currency:
      return currencyNamePattern;
    case NotificationTokenKind.date:
      return datePattern;
    case NotificationTokenKind.time:
      return timePattern;
    case NotificationTokenKind.word:
      return "(?<!$_alphanumeric)${RegExp.escape(token.text)}(?!$_alphanumeric)";
    case NotificationTokenKind.sign:
      // A stop inside a name, as in "EXAMPLE.COM", ends no sentence.
      bool ends = RegExp(r'^[.,;:!?]+$').hasMatch(token.text);
      return RegExp.escape(token.text) + (ends ? r'(?=\s|$)' : "");
  }
}

// Builds the template that reads `sample` as it is marked. Its amount has to be marked. With `named`, each required word is
// a group of the pattern, "word" and its index in the sample.
MarkedNotificationTemplate buildMarkedTemplate(
  String sample,
  NotificationMarks marks, {
  String? defaultCategoryFk,
  bool named = false,
}) {
  if (marks.amount == null) throw ArgumentError("A template needs the amount marked");
  List<NotificationToken> tokens = notificationTokens(sample);
  return MarkedNotificationTemplate(
    pattern: _patternOf(sample, tokens, marks, named: named),
    earlierPattern: _patternOf(sample, tokens, marks, forEarlierVersions: true),
    contains: _paymentWords(sample, tokens, marks, marks.requiredIn(tokens)),
    creditWords: marks.income.toList(),
    defaultCategoryFk: defaultCategoryFk,
    sample: sample,
    marks: marks.toJson(tokens),
    originalPattern: optionalNumberPattern(sample, tokens, marks, balance: false),
    balancePattern: optionalNumberPattern(sample, tokens, marks, balance: true),
  );
}

String _patternOf(
  String sample,
  List<NotificationToken> tokens,
  NotificationMarks marks, {
  bool named = false,
  bool forEarlierVersions = false,
}) {
  int amount = marks.amount!;
  Set<int> required = marks.requiredIn(tokens);
  // A part with a word that the user made required isn't optional.
  List<OptionalPart> parts = [
    for (OptionalPart part in optionalParts(tokens, marks))
      if (!required.any(part.contains)) part,
  ];
  bool isOptional(int i) => parts.any((p) => p.contains(i));
  // Whether a word is the first or the last of its line when the optional parts are missing.
  bool isAtEnd(int i, int step) {
    int j = i + step;
    while (isOptional(j)) {
      j += step;
    }
    return j < 0 || j >= tokens.length || tokens[j].line != tokens[i].line;
  }

  bool startsLine(int i) => isAtEnd(i, -1);
  bool endsLine(int i) => isAtEnd(i, 1);
  String optional(OptionalPart part) => "(?:${optionalPartPattern(part, tokens)}\\s*)?";

  // Returns the end of a line behind the word at `i`, with the optional parts before it, and the last word of those.
  (String, int) lineEnd(int i) {
    StringBuffer pattern = StringBuffer();
    int last = i;
    for (OptionalPart part in parts) {
      if (part.first != last + 1 || tokens[part.first].line != tokens[i].line) continue;
      pattern.write("(?:\\s*${optionalPartPattern(part, tokens)})?");
      last = part.last;
    }
    return ("$pattern[^\\S\\n]*(?=\\n|\$)", last);
  }

  // Returns the pattern of a name, and the last word that it holds. A name that ends its line in the sample, such as a
  // title, ends it in every notification, so a number in it is never taken for the amount. Where an optional part follows
  // it, no amount is in the name: one that is printed in other words isn't read as part of it.
  (String, int) name(String group, (int, int) run) {
    if (!endsLine(run.$2)) return ("(?<$group>[^\\n]+?)", run.$2);
    var (String ending, int last) = lineEnd(run.$2);
    String letter = last == run.$2 ? r'[^\n]' : "(?:(?![\\s(\\[]${amountPattern(needsCurrency: true)})[^\\n])";
    return ("(?<$group>$letter+?)$ending", last);
  }

  StringBuffer pattern = StringBuffer();
  // The last word that the pattern holds so far.
  int? last;
  void write(int first, int end, String part, {bool isName = false, String lineStart = ""}) {
    // The optional parts right before the word.
    List<OptionalPart> before = [];
    int from = first;
    for (OptionalPart part in parts.reversed) {
      if (part.last != from - 1 || part.first <= (last ?? -1)) continue;
      before.insert(0, part);
      from = part.first;
    }
    bool free = last == null ? from > 0 : from > last! + 1;
    // Behind words that can differ, they matter only where the pattern could take them for the amount.
    if (free && !isName && first != marks.amountRun(tokens)!.$1) before.clear();
    String gap = free ? r'[\s\S]*?' : r'\s*';
    if (isName && startsLine(first)) {
      bool onLine(OptionalPart part) => tokens[part.last].line == tokens[first].line;
      // The first line is the notification's title, which nothing comes before.
      if (tokens[first].line == 0) {
        pattern.write(r'^\s*');
      } else {
        pattern.write(last == null ? r'\s*' : gap);
        if (last != null) pattern.writeAll(before.where((p) => !onLine(p)).map(optional));
        pattern.write(r'\n\s*');
      }
      pattern.writeAll(before.where(onLine).map(optional));
    } else {
      if (last != null) pattern.write(gap);
      pattern.write(lineStart);
      if (last != null || lineStart.isNotEmpty || !isName) pattern.writeAll(before.map(optional));
    }
    pattern.write(part);
    last = end;
  }

  var (int start, int end) = marks.amountRun(tokens)!;
  // Without a required word on its line, only an amount that has the line to itself as in the sample is meant. "Offer, 10
  // EUR cashback" isn't.
  bool alone = !required.any((i) => tokens[i].line == tokens[amount].line);
  for (int i = 0; i < tokens.length; i++) {
    if (i == start) {
      // After a name on the same line, a space can't tell the thousands of an amount from a number in the name.
      bool afterName = i > 0 &&
          tokens[i - 1].line == tokens[i].line &&
          (marks.markOf(i - 1) == NotificationMark.merchant || marks.markOf(i - 1) == NotificationMark.card);
      String? own = tokens[amount].currency;
      bool beforeNumber = end + 1 < tokens.length && tokens[end + 1].isAmount;
      String part = forEarlierVersions
          ? amountPatternOfEarlierVersions(
              currencyFirst: own != null
                  ? tokens[amount].text.indexOf(own) < tokens[amount].text.indexOf(RegExp(r'\d'))
                  : (end > start ? start < amount : null),
              beforeNumber: beforeNumber,
            )
          : amountPattern(
              needsCurrency: own != null || end > start,
              beforeNumber: beforeNumber,
              spaces: !afterName || RegExp(r'\d \d').hasMatch(tokens[amount].text),
              groups: true,
            );
      var (String ending, int written) = alone && endsLine(end) ? lineEnd(end) : ("", end);
      write(
        start,
        written,
        part + ending,
        lineStart: alone && startsLine(start) ? r'(?<=(?:^|\n)[^\S\n]*)' : "",
      );
      i = end;
    } else if (i == marks.currency) {
      String group = !forEarlierVersions
          ? "?<currencyApart>"
          : (tokens[amount].currency == null ? "?<currency>" : "?:");
      write(i, i, "($group$currencyNamePattern)");
    } else if (marks.merchant case (int first, int end) when i == first) {
      var (String part, int written) = name("merchant", (first, end));
      write(first, written, part, isName: true);
      i = end;
    } else if (marks.card case (int first, int end) when i == first) {
      if (first == end && tokens[first].isDigits) {
        write(first, end, r'(?<![\d.,:/])(?<number>\d+)(?!\d|[.,:/]\d)');
      } else {
        var (String part, int written) = name("number", (first, end));
        write(first, written, part, isName: true);
      }
      i = end;
    } else if (required.contains(i)) {
      write(i, i, named ? "(?<word$i>${requiredWordPattern(tokens[i])})" : requiredWordPattern(tokens[i]));
    }
  }
  return pattern.toString();
}

// What a template reads from the sample that it was made from, and whether those are the marked words.
class MarkedSampleParse {
  const MarkedSampleParse(this.parse, {required this.asMarked});
  final NotificationParse parse;
  final bool asMarked;
}

// Reads the sample that `template` was built from. A template that reads other words than the marked ones needs more
// required words: a name has no clear end, or another amount comes first.
MarkedSampleParse readMarkedSample(
  NotificationTemplate template,
  CapturedNotification sample,
  NotificationMarks marks,
) {
  List<NotificationToken> tokens = notificationTokens(sample.message);
  String? text((int, int)? run) => run == null
      ? null
      : cleanNotificationName(sample.message.substring(tokens[run.$1].start, tokens[run.$2].end));
  int? at = marks.amount;
  String? printed = at == null
      ? null
      : tokens[at].currency ?? (marks.currency == null ? null : tokens[marks.currency!].text);
  String? currency = notificationCurrency(printed);
  double? amount = at == null || !tokens[at].isAmount
      ? null
      : amountBeforeAccount(tokens[at].text, currency: currency)?.abs();
  if (amount == null) {
    return const MarkedSampleParse(
      NotificationParse(problem: NotificationParseProblem.noAmount),
      asMarked: false,
    );
  }
  NotificationParse parse = template.parse(sample);
  // Returns whether an optional amount is read where it is marked, and only there.
  bool sameNumber(PrintedAmount? read, (int, int)? run) =>
      read?.text == (run == null ? null : sample.message.substring(tokens[run.$1].start, tokens[run.$2].end));
  return MarkedSampleParse(
    parse,
    asMarked: parse.ok &&
        parse.amount == amount &&
        parse.currency == currency &&
        sameNumber(parse.printedOriginal, marks.original) &&
        sameNumber(parse.printedBalance, marks.balance) &&
        parse.merchant == text(marks.merchant) &&
        parse.card == text(marks.card),
  );
}

// Returns the marks of a template, to edit it. A template that holds no marks was made before they were stored: its marks
// are the words that its pattern finds in one of the samples. Returns null when they can't be told.
({String sample, NotificationMarks marks})? marksOfTemplate(NotificationTemplate template, List<String> samples) {
  if (template is! MarkedNotificationTemplate) return null;
  if (template.sample case String sample when template.marks != null) {
    return (
      sample: sample,
      marks: NotificationMarks.fromJson(
        template.marks!,
        notificationTokens(sample),
        income: template.creditWords,
      ),
    );
  }
  for (String sample in samples) {
    if (_marksFoundIn(template, sample) case NotificationMarks marks) return (sample: sample, marks: marks);
  }
  return null;
}

// Returns the marks of `sample` on the words of `other` that the same template reads there, or null when it can't read it.
NotificationMarks? marksMovedTo(String other, {required String sample, required NotificationMarks marks}) => marks.amount ==
        null
    ? null
    : _marksFoundIn(buildMarkedTemplate(sample, marks, named: true), other, filter: marks.filter);

// Returns the marks on the words that a template reads from a sample. Returns null when it can't read the sample, when a
// name ends within a word, and when the marks couldn't keep what the template asks of a payment.
NotificationMarks? _marksFoundIn(MarkedNotificationTemplate template, String sample, {Set<String>? filter}) {
  List<NotificationToken> tokens = notificationTokens(sample);
  int cut = sample.indexOf("\n");
  // The sample's first line is its title already, so the text alone reads the same.
  NotificationParse parse = template.parse(
    CapturedNotification(
      id: "",
      package: "",
      postTime: DateTime(0),
      title: cut == -1 ? "" : sample.substring(0, cut),
      text: sample.substring(cut + 1),
    ),
  );
  if (!parse.ok) return null;
  Map<String, (int, int)> places = groupPlaces(
    template.regExp,
    sample.length > NotificationTemplate.maxText ? sample.substring(0, NotificationTemplate.maxText) : sample,
  );
  var (:original, :balance) = template.optionalPlaces(sample);
  List<int> wordsAt((int, int)? place) => [
        if (place != null)
          for (int i = 0; i < tokens.length; i++)
            if (tokens[i].start < place.$2 && tokens[i].end > place.$1) i,
      ];
  // Returns the words of a group, without the punctuation that a sentence puts after a name.
  (int, int)? words(String group) {
    List<int> within = wordsAt(places[group]);
    while (within.length > 1 && RegExp(r'^[.,;:]+$').hasMatch(tokens[within.last].text)) {
      within.removeLast();
    }
    return within.isEmpty ? null : (within.first, within.last);
  }

  int? word(String group, bool Function(NotificationToken) fits) {
    if (words(group) case (int first, int last)) {
      for (int i = first; i <= last; i++) {
        if (fits(tokens[i])) return i;
      }
    }
    return null;
  }

  int? amount = word("amount", (t) => t.isAmount) ?? word("amountFirst", (t) => t.isAmount);
  if (amount == null) return null;
  (int, int)? merchant = words("merchant");
  (int, int)? card = words("number");
  bool reads((int, int)? run, String? name) =>
      (run == null ? null : cleanNotificationName(sample.substring(tokens[run.$1].start, tokens[run.$2].end))) == name;
  if (!reads(merchant, parse.merchant) || !reads(card, parse.card)) return null;
  // Returns the words of an optional amount, unless they are a part of another mark.
  (int, int)? number(OptionalPlace? found) {
    if (found == null) return null;
    List<int> within = wordsAt((found.start, found.end));
    return within.isEmpty || !within.any((i) => tokens[i].isAmount) ? null : (within.first, within.last);
  }

  bool isCurrency(NotificationToken t) => t.kind == NotificationTokenKind.currency;
  NotificationMarks marks = NotificationMarks(
    amount: amount,
    currency: tokens[amount].currency != null
        ? null
        : word("currency", isCurrency) ?? word("currencyAfter", isCurrency) ?? word("currencyApart", isCurrency),
    original: number(original),
    balance: number(balance),
    merchant: merchant,
    card: card,
    income: {for (String word in template.creditWords) word.toLowerCase()},
    filter: filter ?? {for (String text in template.contains) if (text.trim().isNotEmpty) text.trim()},
  );
  if (filter != null) {
    return marks.withRequired(
      {
        for (var MapEntry(key: group, value: place) in places.entries)
          if (group.startsWith("word"))
            for (int i in wordsAt(place)) if (marks.markOf(i) == null) i,
      },
      tokens,
    );
  }
  Set<int> required = marks.requiredIn(tokens);
  for (String text in marks.filter) {
    List<int>? found = _wordsOf(text, sample, tokens, (i) => marks.markOf(i) == null);
    if (found == null) return null;
    required.addAll(found);
  }
  return marks.withRequired(required, tokens);
}
