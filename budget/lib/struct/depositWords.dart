// Words that mark a deposit, or deposit money coming back, in a title or on a receipt line. A receipt
// is printed in its shop's language, which need not be the app's, so every word applies in every
// language. The list covers countries with deposit return schemes.
class DepositWord {
  const DepositWord(this.text, {this.insideWords = false, this.wholeWord = false});

  // The word in lower case. It matches at the start of a word: "deposit" in "Deposits".
  final String text;

  // Also matches inside a compound word: "pfand" in "Flaschenpfand".
  final bool insideWords;

  // Matches only as a whole word: "pant" but not "pantry".
  final bool wholeWord;
}

const List<DepositWord> depositWords = [
  // English; also Spanish and Portuguese "deposito"
  DepositWord("deposit"),
  DepositWord("btl dep"),
  DepositWord("bottle dep"),
  DepositWord("crv", wholeWord: true), // California Redemption Value
  DepositWord("drs", wholeWord: true), // deposit return scheme
  DepositWord("bcrs", wholeWord: true), // Malta
  // Romanian
  DepositWord("sgr", wholeWord: true),
  DepositWord("returo"),
  DepositWord("garanție ambalaj"),
  DepositWord("garantie ambalaj"),
  // German
  DepositWord("pfand", insideWords: true),
  DepositWord("leergut", insideWords: true),
  // Dutch
  DepositWord("statiegeld"),
  // Danish, Norwegian, Swedish, Estonian
  DepositWord("pant", wholeWord: true),
  DepositWord("pantbon"),
  DepositWord("pantkvitto"),
  DepositWord("pantelapp"),
  DepositWord("returpant"),
  // Finnish
  DepositWord("pantti", insideWords: true),
  // Estonian
  DepositWord("pandipakend"),
  DepositWord("taara"),
  // Latvian; also Turkish "depozito"
  DepositWord("depozīt"),
  DepositWord("depozit"),
  // Lithuanian
  DepositWord("užstat"),
  DepositWord("uzstat"),
  // Polish
  DepositWord("kaucj"),
  // Slovak and Czech: the adjective of a deposit-bearing pack, since "záloha" alone also means an
  // advance payment
  DepositWord("zálohovan"),
  DepositWord("zalohovan"),
  // Hungarian
  DepositWord("betétdíj"),
  DepositWord("betetdij"),
  // Croatian
  DepositWord("povratna naknada"),
  // French
  DepositWord("consigne"),
  // Spanish, Portuguese
  DepositWord("depósito"),
  // Italian
  DepositWord("cauzione"),
  DepositWord("vuoto a rendere"),
];

final RegExp _depositPattern = RegExp(
  depositWords.map((w) {
    String start = w.insideWords ? "" : r"(?<![\p{L}\p{N}])";
    String end = w.wholeWord ? r"(?![\p{L}\p{N}])" : "";
    return start + RegExp.escape(w.text) + end;
  }).join("|"),
  unicode: true,
  caseSensitive: false,
);

// Whether `text` holds one of the deposit words.
bool mentionsDeposit(String text) => _depositPattern.hasMatch(text);
