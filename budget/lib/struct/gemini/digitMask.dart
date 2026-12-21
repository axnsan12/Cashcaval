import 'dart:math' as math;

// Masks the digits of a text before it goes to Gemini (docs/features/external-accounts.md §7.8). Every
// digit becomes a different digit, chosen by a seeded generator. Everything else stays as it is:
// separators, signs, spaces, letters, the length of every number and the shape of every date, so a
// template drafted on the masked text still fits the real text.

// Returns `text` with every digit changed to another digit. The same `seed` gives the same result,
// so the text the sheet shows is the text the request sends.
String maskDigits(String text, {required int seed}) {
  math.Random random = math.Random(seed);
  StringBuffer masked = StringBuffer();
  for (int i = 0; i < text.length; i++) {
    int code = text.codeUnitAt(i);
    if (code >= 0x30 && code <= 0x39) {
      int digit = code - 0x30;
      // Adds 1 to 9, so the digit always changes.
      masked.writeCharCode(0x30 + (digit + 1 + random.nextInt(9)) % 10);
    } else {
      masked.writeCharCode(code);
    }
  }
  return masked.toString();
}

// Returns whether `text` holds a digit.
bool hasDigits(String text) => RegExp(r'\d').hasMatch(text);
