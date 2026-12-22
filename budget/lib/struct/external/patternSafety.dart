// The safety check for regular expressions that Gemini writes. Dart's engine backtracks, so a
// repeat inside a repeated group, such as `(\w+\s*)+$`, takes exponential time on a line that almost
// matches. Templates run on the UI thread, where such a pattern freezes the app.

// Finds a quantifier at the position it is matched at. Group 1 is the lower bound of `{n}`, `{n,}`
// and `{n,m}`; group 2 is the comma and group 3 the upper bound.
final RegExp _quantifier = RegExp(r"(?:[*+?]|\{(\d+)(?:(,)(\d*))?\})\??");

// Finds the opening of a group, with the prefix that gives its kind or name.
final RegExp _groupOpening = RegExp(r"\((?:\?(?:[:=!]|<[=!]|<[^>]*>))?");

// Returns true when a group with an unbounded repeat (`*`, `+` or `{n,}`) contains another unbounded
// repeat at any depth. Escaped characters and the contents of character classes are literal. Expects
// a pattern that compiles.
//
// Other slow patterns pass: overlapping alternatives, such as `(\w|\d)*$`, and an unbounded repeat
// in a group with a high but bounded count.
bool hasNestedUnboundedRepeat(String pattern) {
  // One entry per open group, after an entry for the whole pattern: whether it holds an unbounded
  // repeat so far.
  List<bool> holdsRepeat = [false];
  int at = 0;
  while (at < pattern.length) {
    bool atomHoldsRepeat = false;
    switch (pattern[at]) {
      case "(":
        at = _groupOpening.matchAsPrefix(pattern, at)!.end;
        holdsRepeat.add(false);
        continue;
      case ")" when holdsRepeat.length > 1:
        atomHoldsRepeat = holdsRepeat.removeLast();
        at++;
      case "[":
        at = _classEnd(pattern, at);
      case r"\":
        at += 2;
      default:
        at++;
    }
    Match? quantifier = at < pattern.length
        ? _quantifier.matchAsPrefix(pattern, at)
        : null;
    bool unbounded = quantifier != null && _isUnbounded(quantifier);
    if (unbounded && atomHoldsRepeat) return true;
    if (unbounded || atomHoldsRepeat) holdsRepeat.last = true;
    at = quantifier?.end ?? at;
  }
  return false;
}

bool _isUnbounded(Match quantifier) => switch (quantifier[0]![0]) {
  "*" || "+" => true,
  "{" => quantifier[2] != null && quantifier[3]!.isEmpty,
  _ => false,
};

// Returns the position after the character class that opens at `start`.
int _classEnd(String pattern, int start) {
  int at = start + 1;
  while (at < pattern.length && pattern[at] != "]") {
    at += pattern[at] == r"\" ? 2 : 1;
  }
  return at + 1;
}
