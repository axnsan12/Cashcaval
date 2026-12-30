import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:flutter/foundation.dart' show setEquals;

// The marks that a user puts on the words of a sample notification, and the pattern that they become
// (docs/features/notification-templates.md §2).
//
// The amount, the merchant and the card are read. Required words have to be in every notification, in the
// sample's order. All other words are free: they can differ, be missing, or have others between them.

// What the chips of the template page mark.
enum NotificationMark { amount, merchant, card, required, income }

// The marked words of a sample, by their index in `notificationTokens`. The merchant and the card are runs of words, from
// the first to the last.
class NotificationMarks {
  const NotificationMarks({
    this.amount,
    this.currency,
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
      merchant == null &&
      card == null &&
      added.isEmpty &&
      freed.isEmpty &&
      income.isEmpty;

  bool sameAs(NotificationMarks other) =>
      amount == other.amount &&
      currency == other.currency &&
      merchant == other.merchant &&
      card == other.card &&
      setEquals(added, other.added) &&
      setEquals(freed, other.freed) &&
      setEquals(income, other.income);

  // Returns what the word at `i` is marked as, or null. Required words aren't counted.
  NotificationMark? markOf(int i) {
    bool within((int, int)? run) => run != null && i >= run.$1 && i <= run.$2;
    if (i == amount || i == currency) return NotificationMark.amount;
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
    return NotificationMarks(
      amount: amount,
      currency: currency,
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

  // Returns the same marks with exactly these required words.
  NotificationMarks withRequired(Set<int> required, List<NotificationToken> tokens) {
    Set<int> usual = defaultRequired(tokens, this);
    return NotificationMarks(
      amount: amount,
      currency: currency,
      merchant: merchant,
      card: card,
      added: required.difference(usual),
      freed: usual.difference(required),
      income: income,
      filter: filter,
    );
  }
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
Set<int> defaultRequired(List<NotificationToken> tokens, NotificationMarks marks) {
  Set<int> found = {};
  // Returns whether the word at `j` is on the line of the one at `i` and has no mark.
  bool beside(int i, int j) =>
      j >= 0 && j < tokens.length && tokens[j].line == tokens[i].line && marks.markOf(j) == null;

  if (marks.amountRun(tokens) case (int amount, int end)) {
    int words = 0;
    bool amountBefore = false;
    Set<int> before = {};
    for (int j = amount - 1; words < 2 && beside(amount, j); j--) {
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
      while (beside(end, j) && tokens[j].isSign) {
        j++;
      }
      if (beside(end, j) && tokens[j].kind != NotificationTokenKind.currency) {
        found.addAll([for (int k = end + 1; k <= j; k++) k]);
      }
    }
  }
  void neighbours(int first, int last) {
    for (var (int at, int step) in [(first, -1), (last, 1)]) {
      int j = at + step;
      if (!beside(at, j)) continue;
      found.add(j);
      if (tokens[j].isSign && beside(at, j + step)) found.add(j + step);
    }
  }

  if (marks.merchant case (int first, int last)) neighbours(first, last);
  if (marks.currency case int currency when marks.amountRun(tokens)?.$1 == marks.amountRun(tokens)?.$2) {
    neighbours(currency, currency);
  }
  if (marks.card case (int first, int last)) {
    if (first == last && tokens[first].isDigits) {
      int j = first - 1;
      while (beside(first, j) && tokens[j].isSign) {
        j--;
      }
      if (beside(first, j) && tokens[j].isWord) {
        found.add(j);
      } else {
        found.addAll([for (int k = j + 1; k < first; k++) k]);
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
  String? run(int step) {
    int? first;
    int? last;
    for (int j = (step < 0 ? start : end) + step; j >= 0 && j < tokens.length && required.contains(j); j += step) {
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
String _requiredPattern(NotificationToken token) {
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
  bool startsLine(int i) => i == 0 || tokens[i - 1].line < tokens[i].line;
  bool endsLine(int i) => i == tokens.length - 1 || tokens[i + 1].line > tokens[i].line;

  // Returns the pattern of a name. A name that ends its line in the sample, such as a title, ends it in every
  // notification, so a number in it is never taken for the amount.
  String name(String group, (int, int) run) =>
      "(?<$group>[^\\n]+?)" + (endsLine(run.$2) ? r'[^\S\n]*(?=\n|$)' : "");

  StringBuffer pattern = StringBuffer();
  // The last word that the pattern holds so far.
  int? last;
  void write(int first, int end, String part, {bool isName = false}) {
    bool free = last == null ? first > 0 : first > last! + 1;
    if (isName && startsLine(first)) {
      // The first line is the notification's title, which nothing comes before.
      if (tokens[first].line == 0) {
        pattern.write(r'^\s*');
      } else {
        pattern.write((last != null && free ? r'[\s\S]*?' : r'\s*') + r'\n\s*');
      }
    } else if (last != null) {
      pattern.write(free ? r'[\s\S]*?' : r'\s*');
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
      write(
        start,
        end,
        (alone && startsLine(start) ? r'(?<=(?:^|\n)[^\S\n]*)' : "") +
            part +
            (alone && endsLine(end) ? r'[^\S\n]*(?=\n|$)' : ""),
      );
      i = end;
    } else if (i == marks.currency) {
      String group = !forEarlierVersions
          ? "?<currencyApart>"
          : (tokens[amount].currency == null ? "?<currency>" : "?:");
      write(i, i, "($group$currencyNamePattern)");
    } else if (marks.merchant case (int first, int end) when i == first) {
      write(first, end, name("merchant", (first, end)), isName: true);
      i = end;
    } else if (marks.card case (int first, int end) when i == first) {
      if (first == end && tokens[first].isDigits) {
        write(first, end, r'(?<![\d.,:/])(?<number>\d+)(?!\d|[.,:/]\d)');
      } else {
        write(first, end, name("number", (first, end)), isName: true);
      }
      i = end;
    } else if (required.contains(i)) {
      write(i, i, named ? "(?<word$i>${_requiredPattern(tokens[i])})" : _requiredPattern(tokens[i]));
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
  return MarkedSampleParse(
    parse,
    asMarked: parse.ok &&
        parse.amount == amount &&
        parse.currency == currency &&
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
  Map<String, (int, int)> places = _placesOf(
    template.regExp,
    sample.length > NotificationTemplate.maxText ? sample.substring(0, NotificationTemplate.maxText) : sample,
  );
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
  bool isCurrency(NotificationToken t) => t.kind == NotificationTokenKind.currency;
  NotificationMarks marks = NotificationMarks(
    amount: amount,
    currency: tokens[amount].currency != null
        ? null
        : word("currency", isCurrency) ?? word("currencyAfter", isCurrency) ?? word("currencyApart", isCurrency),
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

// Returns where the named groups of a pattern are in a text that it matches, from the first character to after the last.
// Each group gets a look at everything before it, whose length is the group's place.
Map<String, (int, int)> _placesOf(RegExp pattern, String text) {
  RegExpMatch? match = RegExp(
    pattern.pattern.replaceAllMapped(
      RegExp(r'\(\?<([A-Za-z]\w*)>'),
      (m) => "(?<=(?<before_${m[1]}>[\\s\\S]*))${m[0]}",
    ),
    caseSensitive: false,
    unicode: true,
  ).firstMatch(text);
  if (match == null) return const {};
  Map<String, (int, int)> places = {};
  for (String name in match.groupNames) {
    if (name.startsWith("before_")) continue;
    String? found = match.namedGroup(name);
    if (found == null || found.trim().isEmpty) continue;
    int start = match.namedGroup("before_$name")!.length + found.length - found.trimLeft().length;
    places[name] = (start, start + found.trim().length);
  }
  return places;
}
