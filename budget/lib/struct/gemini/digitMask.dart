import 'dart:math' as math;

// Masks the digits of a text before it goes to Gemini (docs/features/external-accounts.md §7.8). Every
// digit becomes a different digit, chosen by a seeded generator. Everything else stays as it is:
// separators, signs, spaces, letters, the length of every number and the shape of every date, so a
// template drafted on the masked text still fits the real text.

// Returns `text` with every digit changed to another digit. The same `seed` gives the same result, so
// the text the sheet shows is the text the request sends.
String maskDigits(String text, {int seed = 0}) {
  math.Random random = math.Random(seed);
  return text.replaceAllMapped(_digit, (m) => _otherDigit(m[0]!, random));
}

final RegExp _digit = RegExp(r"\d");

// Adds 1 to 9, so the digit always changes.
String _otherDigit(String digit, math.Random random) =>
    ((int.parse(digit) + 1 + random.nextInt(9)) % 10).toString();

// Digit groups with a single space or dash between them, as card numbers, phone numbers and IBANs are
// printed. A group that starts a time such as "14:30" is not part of the number, so a date before a
// time does not join it.
final RegExp _groupedDigits = RegExp(r"\d+(?:[ \-\u2010-\u2015](?!\d{1,2}:\d{2})\d+)*");

final RegExp _nonDigits = RegExp(r"\D");

// Replaces the long numbers in the texts of one request, such as card, phone and invoice numbers, and
// keeps the shorter ones. A number is long with `minRun` digits in a row, or with `minGrouped` digits
// in groups that a single space or dash separates.
//
// A number gets the same replacement in every text, however its digits are grouped, and another number
// gets another one. A reader can then still see which texts share a number. The replacements follow
// from `seed` and the order of the texts. A caller that must keep them secret passes a random seed.
class NumberMask {
  NumberMask({required int seed, required this.minRun, required this.minGrouped})
      : _random = math.Random(seed),
        _longRun = RegExp("\\d{$minRun,}");

  final int minRun;
  final int minGrouped;
  final math.Random _random;
  final RegExp _longRun;
  // The replacement of each number, both as digits alone.
  final Map<String, String> _replacements = {};
  final Set<String> _used = {};

  String apply(String text) => text.replaceAllMapped(_groupedDigits, (m) {
        String group = m[0]!;
        bool long = group.replaceAll(_nonDigits, "").length >= minGrouped;
        // A long run is a number of its own, so "invoice 48210077 12" and "invoice 48210077" agree.
        // The shorter runs between long ones form one number.
        return group.splitMapJoin(
          _longRun,
          onMatch: (run) => _replace(run[0]!),
          onNonMatch: (part) => long ? _replace(part) : part,
        );
      });

  // Returns `printed` with the digits of its number's replacement, and its separators.
  String _replace(String printed) {
    String number = printed.replaceAll(_nonDigits, "");
    if (number.isEmpty) return printed;
    String replacement = _replacements.putIfAbsent(number, () => _draw(number));
    int i = 0;
    return printed.replaceAllMapped(_digit, (_) => replacement[i++]);
  }

  String _draw(String number) {
    String drawn = "";
    // A short number has few replacements, so the search for an unused one ends.
    for (int attempt = 0; attempt < 20; attempt++) {
      drawn = number.replaceAllMapped(_digit, (m) => _otherDigit(m[0]!, _random));
      if (_used.add(drawn)) break;
    }
    return drawn;
  }
}

// Returns whether `text` holds a digit.
bool hasDigits(String text) => _digit.hasMatch(text);
