import 'package:budget/struct/external/patternSafety.dart';
import 'package:flutter_test/flutter_test.dart';

// The check that keeps a pattern written by Gemini from hanging the parse.
void main() {
  void expectAll(List<String> patterns, bool nested) {
    for (String pattern in patterns) {
      RegExp(pattern);
      expect(hasNestedUnboundedRepeat(pattern), nested, reason: pattern);
    }
  }

  test('finds an unbounded repeat inside a repeated group', () {
    expectAll([
      r"(\w+\s*)+$",
      r"(?:a*)*",
      r"(?<description>\w+ ?)+$",
      r"(\w+?\s)+?$",
      r"(\w{2,}\s?){1,}$",
      r"([a-z]+)*$",
      r"([)\]]+)+$",
      r"^(?<date>\d{2})(?:\s+\w)*$",
    ], true);
  });

  test('finds it through groups that do not repeat or have a bounded count', () {
    expectAll([
      r"((\w+)\s)+$",
      r"((?:\w+){2}\s)+$",
      r"((?:\w+)?\s)*$",
      r"(a|(b|c+))+$",
      r"(?:(?=\w+)\w)+$",
      r"(?:(?<!x+)\w)+$",
    ], true);
  });

  test('accepts repeats that are not nested, and bounded repeats', () {
    expectAll([
      r"",
      r"\w+\s*\d{2,}$",
      r"(\w+)\s+(\d+)",
      r"(\w+\s*)?$",
      r"(\w+\s*){2}$",
      r"(?:\d{1,3}\.)*\d{2}",
      r"(\d{1,3}(?:[.,]\d{3})*)[.,]\d{2}",
      r"(?:a?b)+",
      r"(?<sign>[+-])?(?<amount>[\d.,]+)",
    ], false);
  });

  test('reads escapes, character classes and literal braces as text', () {
    expectAll([
      r"(\+\*)+",
      r"\(\w+\)+",
      r"([+*])+",
      r"([(\]+*])+",
      r"[(]\w+[)]+",
      r"(\\)+",
      r"(a{,3})+",
      r"(a{x})+",
    ], false);
  });
}
