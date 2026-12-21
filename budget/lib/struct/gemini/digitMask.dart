import 'dart:math' as math;

// Masks the digits of a text before it goes to Gemini (docs/features/external-accounts.md §7.8). Every
// digit becomes a different digit, chosen by a seeded generator. Everything else stays as it is:
// separators, signs, spaces, letters, the length of every number and the shape of every date, so a
// template drafted on the masked text still fits the real text.

// Digit groups with a single space or dash between them, as card numbers, phone numbers and IBANs are
// printed. A group that starts a time such as "14:30" is not part of the number, so a date before a
// time does not join it.
final RegExp _groupedDigits = RegExp(r"\d+(?:[ \-\u2010-\u2015](?!\d{1,2}:\d{2})\d+)*");

final RegExp _nonDigits = RegExp(r"\D");

// Returns `text` with every digit changed to another digit. Only digits in a run of at least `minRun`
// consecutive digits change, so `minRun: 3` leaves a day or a month and masks a year or an
// account number. With `minGrouped`, digit groups with a single space or dash between them also
// change when they have at least that many digits together. The same `seed` gives the same result,
// so the text the sheet shows is the text the request sends.
String maskDigits(String text, {int seed = 0, int minRun = 1, int? minGrouped}) {
  math.Random random = math.Random(seed);
  List<Match> grouped = [
    if (minGrouped != null)
      for (Match m in _groupedDigits.allMatches(text))
        if (m[0]!.replaceAll(_nonDigits, "").length >= minGrouped) m,
  ];
  StringBuffer masked = StringBuffer();
  int i = 0;
  while (i < text.length) {
    if (!_isDigit(text.codeUnitAt(i))) {
      masked.writeCharCode(text.codeUnitAt(i));
      i++;
      continue;
    }
    int end = i;
    while (end < text.length && _isDigit(text.codeUnitAt(end))) {
      end++;
    }
    bool mask = end - i >= minRun || grouped.any((m) => m.start <= i && i < m.end);
    for (; i < end; i++) {
      int code = text.codeUnitAt(i);
      if (mask) {
        // Adds 1 to 9, so the digit always changes.
        masked.writeCharCode(0x30 + ((code - 0x30) + 1 + random.nextInt(9)) % 10);
      } else {
        masked.writeCharCode(code);
      }
    }
  }
  return masked.toString();
}

bool _isDigit(int code) => code >= 0x30 && code <= 0x39;

// Returns whether `text` holds a digit.
bool hasDigits(String text) => RegExp(r'\d').hasMatch(text);
