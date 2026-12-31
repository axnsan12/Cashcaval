import 'package:budget/struct/external/notificationMarks.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';

// The parts of a notification that only some payments print (docs/features/notification-templates.md §2): the amount in
// the currency that the payment was made in, and the balance.
//
// Both are read by patterns of their own, from a text in which the amount, the merchant and the card are covered. The
// template's pattern only has to get past them. It holds each part, with the words that come and go with it, as one that
// can be missing.

// The words of an optional part, from the first to the last, with the marked number among them. `run` is null for a bracket
// that closes behind the amount: "€21.70 (RON 116.40)".
class OptionalPart {
  const OptionalPart(this.first, this.last, {this.run, this.isBalance = false});
  final int first;
  final int last;
  final (int, int)? run;
  final bool isBalance;

  bool contains(int i) => i >= first && i <= last;
}

final RegExp _opening = RegExp(r'[(\[{/≈~=→]$');
final RegExp _closing = RegExp(r'^[)\]}]');
// What separates two statements on one line. A colon doesn't: "Balance: 500".
final RegExp _separator = RegExp(r'[.!?;,|·•–—\-]');

// Returns the optional parts of a sample, in their order. None of them overlap.
List<OptionalPart> optionalParts(List<NotificationToken> tokens, NotificationMarks marks) {
  List<OptionalPart> parts = [];
  // Returns whether the word at `j` is on the line of the one at `i`.
  bool sameLine(int i, int j) => j >= 0 && j < tokens.length && tokens[j].line == tokens[i].line;
  bool taken(int j) => parts.any((p) => p.contains(j));
  bool isFree(int i, int j) => sameLine(i, j) && marks.markOf(j) == null && !taken(j);
  bool isMarked(int i, int j) => sameLine(i, j) && marks.markOf(j) != null;
  (int, int)? amount = marks.amountRun(tokens);

  bool separates(int j) => tokens[j].isSign && _separator.hasMatch(tokens[j].text);

  // Returns the words that come and go with the number at `run`. The whole statement does: "Your new balance is RON 500".
  // Where it runs into a marked word, only the words up to the nearest one do: "Spending pot balance: RON 500". `whole`
  // says that it runs into none.
  ({int first, int last, bool whole}) statement((int, int) run) {
    var (int start, int end) = run;
    int first = start;
    int last = end;
    int from = start;
    while (isFree(start, from - 1) && !separates(from - 1)) {
      from--;
    }
    int nearest = start;
    while (nearest > from && !tokens[nearest - 1].isWord) {
      nearest--;
    }
    bool wordBefore = nearest > from;
    bool intoMark = isMarked(start, from - 1);
    first = intoMark && wordBefore ? nearest - 1 : from;
    // The separator between a marked word and the statement goes with it as well.
    String? separator;
    if (!intoMark) {
      int before = from;
      while (isFree(start, before - 1) && separates(before - 1)) {
        before--;
      }
      if (before < from && isMarked(start, before - 1)) {
        first = before;
        separator = tokens[from - 1].text;
      }
    }
    int to = end;
    while (isFree(end, to + 1) && !separates(to + 1)) {
      to++;
    }
    if (isMarked(end, to + 1)) {
      intoMark = true;
      if (!wordBefore) {
        int word = end + 1;
        while (word <= to && !tokens[word].isWord) {
          word++;
        }
        if (word <= to) last = word;
      }
    } else {
      last = to;
      // The one after it does, unless it then separates what stands on both sides.
      if (isFree(end, to + 1) && (tokens[to + 1].text != separator || !sameLine(end, to + 2))) last = to + 1;
    }
    return (first: first, last: last, whole: !intoMark);
  }

  if (marks.original case (int start, int end)) {
    int first = start;
    int last = end;
    int after = end + 1;
    while (after < tokens.length && tokens[after].isSign && marks.markOf(after) == null) {
      after++;
    }
    int before = start;
    while (isFree(start, before - 1) && tokens[before - 1].isSign) {
      before--;
    }
    bool opens(int from, int to) => [for (int i = from; i <= to; i++) tokens[i].text].any(_opening.hasMatch);
    int? closer;
    if (after == amount?.$1) {
      // It stands right before the amount. What is between them goes with it.
      last = after - 1;
      int next = amount!.$2 + 1;
      if (opens(end + 1, last) && isFree(amount.$2, next) && _closing.hasMatch(tokens[next].text)) closer = next;
    } else if (!isMarked(start, before - 1) && statement((start, end)).whole) {
      (:first, :last, whole: _) = statement((start, end));
    } else {
      if (isMarked(start, before - 1)) {
        first = before;
      } else {
        while (first > before && _opening.hasMatch(tokens[first - 1].text)) {
          first--;
        }
      }
      if (first < start && opens(first, start - 1) && isFree(end, end + 1) && _closing.hasMatch(tokens[end + 1].text)) {
        last = end + 1;
      }
    }
    parts.add(OptionalPart(first, last, run: (start, end)));
    if (closer != null) parts.add(OptionalPart(closer, closer));
  }

  if (marks.balance case (int, int) run) {
    var (:first, :last, whole: _) = statement(run);
    parts.add(OptionalPart(first, last, run: run, isBalance: true));
  }
  return parts..sort((a, b) => a.first.compareTo(b.first));
}

bool _printsCurrency((int, int) run, List<NotificationToken> tokens) =>
    run.$1 != run.$2 || tokens[run.$1].currency != null;

String _numberPattern((int, int) run, List<NotificationToken> tokens, {bool groups = false}) => amountPattern(
      needsCurrency: _printsCurrency(run, tokens),
      beforeNumber: run.$2 + 1 < tokens.length && tokens[run.$2 + 1].isAmount,
      groups: groups,
    );

// Returns the pattern of a word around a marked number.
String _wordPattern(NotificationToken token) => token.isSign ? RegExp.escape(token.text) : requiredWordPattern(token);

// Returns the pattern that gets past an optional part, for the template's pattern. The punctuation of a sentence can differ
// with what follows: "(€21.70)." and "(€21.70)".
String optionalPartPattern(OptionalPart part, List<NotificationToken> tokens) {
  List<String> words = [];
  for (int i = part.first; i <= part.last; i++) {
    if (part.run case (int start, int end) when i == start) {
      words.add(_numberPattern((start, end), tokens));
      i = end;
    } else {
      RegExpMatch? stop = tokens[i].isSign ? RegExp(r'^(.*?)([.,;!?]+)$').firstMatch(tokens[i].text) : null;
      words.add(stop == null
          ? _wordPattern(tokens[i])
          : "${RegExp.escape(stop[1]!)}(?:${RegExp.escape(stop[2]!)})?");
    }
  }
  return words.join(r'\s*');
}

// Returns the pattern that reads the number of an optional part from a text with placeholders, or null when the sample
// marks none. It goes by what stands around the number in the sample: the amount right beside it, the nearest words, or the
// line that it has to itself.
String? optionalNumberPattern(
  String sample,
  List<NotificationToken> tokens,
  NotificationMarks marks, {
  required bool balance,
}) {
  (int, int)? run = balance ? marks.balance : marks.original;
  if (run == null) return null;
  String covered = sample;
  void cover((int, int)? run, String placeholder) {
    if (run == null) return;
    int start = tokens[run.$1].start;
    int end = tokens[run.$2].end;
    covered = covered.replaceRange(start, end, placeholder * (end - start));
  }

  cover(marks.amountRun(tokens), amountPlaceholder);
  cover(marks.merchant, namePlaceholder);
  cover(marks.card, namePlaceholder);
  if (balance) cover(marks.original, namePlaceholder);
  String number = _numberPattern(run, tokens, groups: true);
  int start = tokens[run.$1].start;
  int end = tokens[run.$2].end;
  String? last;
  for (String around in _surroundings(tokens, marks, run, balance: balance)) {
    String pattern = around.replaceFirst(_numberHere, number);
    last = pattern;
    var found = MarkedNotificationTemplate.optionalPlace(pattern, covered);
    if (found != null && found.start == start && found.end == end) return pattern;
  }
  return last;
}

const String _numberHere = "\uE002";

// Returns what can tell the number at `run`, the best first, with `_numberHere` in its place.
Iterable<String> _surroundings(
  List<NotificationToken> tokens,
  NotificationMarks marks,
  (int, int) run, {
  required bool balance,
}) sync* {
  var (int start, int end) = run;
  String before(Iterable<String> words) => "(?<=${words.join(r'\s*')}\\s*)$_numberHere";
  String after(Iterable<String> words) => "$_numberHere(?=\\s*${words.join(r'\s*')})";

  // Returns the pattern of the marked word beside the number, with the signs between them.
  String? besideMark(int step, bool Function(NotificationMark) fits) {
    List<String> signs = [];
    int j = (step < 0 ? start : end) + step;
    while (j >= 0 && j < tokens.length && tokens[j].isSign && marks.markOf(j) == null) {
      signs.add(_wordPattern(tokens[j]));
      j += step;
    }
    if (j < 0 || j >= tokens.length) return null;
    NotificationMark? mark = marks.markOf(j);
    if (mark == null || !fits(mark)) return null;
    String placeholder = mark == NotificationMark.amount ? amountPlaceholder : namePlaceholder;
    return step < 0 ? before([placeholder, ...signs.reversed]) : after([...signs, placeholder]);
  }

  bool isAmount(NotificationMark mark) => mark == NotificationMark.amount;
  Iterable<String> besideAmount() => [?besideMark(-1, isAmount), ?besideMark(1, isAmount)];

  // One word tells the number when it isn't a short one, such as "at" or "is", or when punctuation ties it to the number:
  // "bal. 500".
  Iterable<String> words(int step) sync* {
    int origin = step < 0 ? start : end;
    List<String> found = [];
    int letters = 0;
    int count = 0;
    List<String> weak = [];
    // "Balance: 500" and "Balance 500" are the same.
    const String colon = "(?:[:=])?";
    for (int j = origin + step; j >= 0 && j < tokens.length; j += step) {
      NotificationToken token = tokens[j];
      if (token.line != tokens[origin].line || marks.markOf(j) != null || count == 3) break;
      String word = token.isSign && RegExp(r'^[:=]$').hasMatch(token.text) ? colon : _wordPattern(token);
      if (step < 0 && token.isWord && found.isEmpty) found.add(colon);
      if (step < 0) {
        found.insert(0, word);
      } else {
        found.add(word);
      }
      if (!token.isWord) continue;
      count++;
      letters += token.text.length;
      String pattern = step < 0 ? before(found) : after(found);
      bool tied = step < 0 && count == 1 && j + 1 < start && RegExp(r'^[.:=]$').hasMatch(tokens[j + 1].text);
      if (letters >= 4 || tied) {
        yield pattern;
      } else {
        weak.insert(0, pattern);
      }
    }
    yield* weak;
  }

  if (!balance) yield* besideAmount();
  yield* words(-1);
  if (!balance) yield* [?besideMark(-1, (_) => true)];
  yield* words(1);
  if (balance) yield* besideAmount();
  yield "(?<=(?:^|\\n)[^\\S\\n]*)$_numberHere(?=[^\\S\\n]*(?:\\n|\$))";
  yield* [?besideMark(-1, (_) => true), ?besideMark(1, (_) => true)];
}
