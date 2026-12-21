import 'dart:math' as math;

// Masks the digits of a text before it goes to Gemini (docs/features/external-accounts.md §7.8). Every
// digit becomes a different digit, chosen by a seeded generator. Everything else stays as it is:
// separators, signs, spaces, letters, the length of every number and the shape of every date, so a
// template drafted on the masked text still fits the real text.

// Returns `text` with every digit changed to another digit. Only digits in a run of at least `minRun`
// consecutive digits change, so `minRun: 3` leaves a day or a month and masks a year or an
// account number. The same `seed` gives the same result, so the text the sheet shows is the text
// the request sends.
String maskDigits(String text, {int seed = 0, int minRun = 1}) {
  math.Random random = math.Random(seed);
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
    bool mask = end - i >= minRun;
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
