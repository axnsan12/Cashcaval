import 'dart:math';

// Merchant text (docs/features/merchant-rename-rules.md §6.1 and §6.7): the merchant key that
// rename rules and matching compare, the name shown when no rule matches, and the text similarity
// that matching uses. Pure Dart, shared by the rename rules and the
// external accounts.

// Letters with diacritics, and the base letter each folds to at the same index. The table holds
// what Unicode NFKD followed by dropping combining marks gives for Latin-1, Latin Extended-A and
// the Romanian comma-below letters.
const String _accented =
    'ÀÁÂÃÄÅÇÈÉÊËÌÍÎÏÑÒÓÔÕÖÙÚÛÜÝàáâãäåçèéêëìíîïñòóôõöùúûüýÿĀāĂăĄąĆćĈĉĊċČčĎďĒēĔĕĖėĘęĚěĜ'
    'ĝĞğĠġĢģĤĥĨĩĪīĬĭĮįİĴĵĶķĹĺĻļĽľŃńŅņŇňŌōŎŏŐőŔŕŖŗŘřŚśŜŝŞşŠšŢţŤťŨũŪūŬŭŮůŰűŲųŴŵŶŷŸŹźŻżŽ'
    'žſȘșȚț';
const String _unaccented =
    'AAAAAACEEEEIIIINOOOOOUUUUYaaaaaaceeeeiiiinooooouuuuyyAaAaAaCcCcCcCcDdEeEeEeEeEeG'
    'gGgGgGgHhIiIiIiIiIJjKkLlLlLlNnNnNnOoOoOoRrRrRrSsSsSsSsTtTtUuUuUuUuUuUuWwYyYZzZzZ'
    'zsSsTt';

// Letters that NFKD leaves alone, folded to the ASCII letters a reader would write for them.
const Map<String, String> _foldsBeyondNfkd = {
  'Æ': 'AE',
  'æ': 'ae',
  'Ø': 'O',
  'ø': 'o',
  'Œ': 'OE',
  'œ': 'oe',
  'ß': 'ss',
  'Ł': 'L',
  'ł': 'l',
  'Đ': 'D',
  'đ': 'd',
  'Ð': 'D',
  'ð': 'd',
  'Þ': 'TH',
  'þ': 'th',
  'Ħ': 'H',
  'ħ': 'h',
  'ı': 'i',
  'Ĳ': 'IJ',
  'ĳ': 'ij',
};

final Map<int, String> _folds = {
  for (int i = 0; i < _accented.length; i++) _accented.codeUnitAt(i): _unaccented[i],
  for (MapEntry<String, String> entry in _foldsBeyondNfkd.entries)
    entry.key.codeUnitAt(0): entry.value,
};

// Words that only say how the payment was made. §6.1 step 3 drops them from the start of the text.
const Set<String> _paymentWords = {'POS', 'EPOS', 'PURCHASE', 'CARD'};

// Payment facilitators that write their own name before the merchant's. They are never the anchor
// of a learned pattern, and the fallback name leaves them out. PAYFLOW is the facilitator of the
// plan's invented samples.
const Set<String> paymentFacilitators = {
  'PAYU',
  'SUMUP',
  'SQ',
  'PAYPAL',
  'GOOGLE',
  'ZTL',
  'PAYFLOW',
};

// Legal forms of companies, compared without dots ("S.R.L." counts as SRL).
const Set<String> legalForms = {'SRL', 'SA', 'LTD', 'GMBH', 'INC'};

// ISO 3166-1 alpha-2 and alpha-3 country codes. §6.1 step 5 strips them from the end of a key.
const String _alpha2CountryCodes =
    'AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ '
    'BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM '
    'DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS '
    'GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN '
    'KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ '
    'MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM '
    'PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV '
    'SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI '
    'VN VU WF WS YE YT ZA ZM ZW';
const String _alpha3CountryCodes =
    'ABW AFG AGO AIA ALA ALB AND ARE ARG ARM ASM ATA ATF ATG AUS AUT AZE BDI BEL BEN BES BFA BGD '
    'BGR BHR BHS BIH BLM BLR BLZ BMU BOL BRA BRB BRN BTN BVT BWA CAF CAN CCK CHE CHL CHN CIV CMR '
    'COD COG COK COL COM CPV CRI CUB CUW CXR CYM CYP CZE DEU DJI DMA DNK DOM DZA ECU EGY ERI ESH '
    'ESP EST ETH FIN FJI FLK FRA FRO FSM GAB GBR GEO GGY GHA GIB GIN GLP GMB GNB GNQ GRC GRD GRL '
    'GTM GUF GUM GUY HKG HMD HND HRV HTI HUN IDN IMN IND IOT IRL IRN IRQ ISL ISR ITA JAM JEY JOR '
    'JPN KAZ KEN KGZ KHM KIR KNA KOR KWT LAO LBN LBR LBY LCA LIE LKA LSO LTU LUX LVA MAC MAF MAR '
    'MCO MDA MDG MDV MEX MHL MKD MLI MLT MMR MNE MNG MNP MOZ MRT MSR MTQ MUS MWI MYS MYT NAM NCL '
    'NER NFK NGA NIC NIU NLD NOR NPL NRU NZL OMN PAK PAN PCN PER PHL PLW PNG POL PRI PRK PRT PRY '
    'PSE PYF QAT REU ROU RUS RWA SAU SDN SEN SGP SGS SHN SJM SLB SLE SLV SMR SOM SPM SRB SSD STP '
    'SUR SVK SVN SWE SWZ SXM SYC SYR TCA TCD TGO THA TJK TKL TKM TLS TON TTO TUN TUR TUV TWN TZA '
    'UGA UKR UMI URY USA UZB VAT VCT VEN VGB VIR VNM VUT WLF WSM YEM ZAF ZMB ZWE';
final Set<String> _countryCodes = {
  ..._alpha2CountryCodes.split(' '),
  ..._alpha3CountryCodes.split(' '),
};

final RegExp _datePattern = RegExp(r'^\d{1,4}[./-]\d{1,2}(?:[./-]\d{1,4})?$');
final RegExp _timePattern = RegExp(r'^\d{1,2}:\d{2}(?::\d{2})?$');
final RegExp _numberPattern = RegExp(r'^(?:\d{3,}|#\d+)$');
final RegExp _referencePattern = RegExp(r'^(?:TID|RRN)\d*$');
final RegExp _cardMaskPattern = RegExp(r'^[*X]{2,}\d{2,4}$');
// A host name ending in a two-letter country domain or a common generic one, with an optional path.
final RegExp _webAddressPattern = RegExp(
  r'^(?:[A-Z0-9-]+\.)+(?:[A-Z]{2}|COM|NET|ORG|INFO|BIZ|APP|SHOP|STORE|ONLINE|SITE)(?:/\S*)?$',
);
// Labels that sit under a country domain as a second level, as in "shop.co.uk" or "shop.com.ro".
const Set<String> _secondLevelDomains = {'CO', 'COM', 'NET', 'ORG', 'GOV', 'EDU', 'AC'};
// Text that only names a payment processor or a terminal, written before the merchant: a
// facilitator or payment word, optionally followed by '*' or '/', a code of 1 to 3 letters followed
// by '*' ("EA*", "SP *"), or a lone '*'. Matches folded text, and the empty text does not match.
final RegExp _processorPrefix = RegExp(
  '^(?:(?:${[...paymentFacilitators, ..._paymentWords].join('|')})\\s*[*/]?\\s*'
  '|[A-Z]{1,3}\\s*\\*\\s*|\\*\\s*)+\$',
);

// Returns the text with diacritics removed and its case kept: "Café Luna" gives "Cafe Luna". Drops
// combining marks too, so decomposed text folds the same way.
String foldDiacritics(String text) {
  StringBuffer out = StringBuffer();
  for (int unit in text.codeUnits) {
    if (unit >= 0x300 && unit <= 0x36F) continue;
    String? folded = _folds[unit];
    if (folded != null) {
      out.write(folded);
    } else {
      out.writeCharCode(unit);
    }
  }
  return out.toString();
}

bool _isDigit(String c) => c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39;

bool _isKeyCharacter(String c) {
  int unit = c.codeUnitAt(0);
  if (unit >= 0x41 && unit <= 0x5A) return true;
  if (unit >= 0x30 && unit <= 0x39) return true;
  return " *.&'/+-#?".contains(c);
}

// Returns the text in the key's character set (§6.1 steps 1 and 2): folded, upper case, and every
// other character turned into a space. A ':' between two digits stays, so a time such as 18:42
// lasts until the noise is stripped.
String foldMerchantText(String text) {
  String upper = foldDiacritics(text).toUpperCase();
  StringBuffer out = StringBuffer();
  for (int i = 0; i < upper.length; i++) {
    String c = upper[i];
    bool timeColon =
        c == ':' &&
        i > 0 &&
        i < upper.length - 1 &&
        _isDigit(upper[i - 1]) &&
        _isDigit(upper[i + 1]);
    out.write(_isKeyCharacter(c) || timeColon ? c : ' ');
  }
  return out.toString();
}

List<String> _words(String text) => text.split(' ').where((word) => word.isNotEmpty).toList();

bool _isLeadingNoise(String token) =>
    _paymentWords.contains(token) ||
    _datePattern.hasMatch(token) ||
    _timePattern.hasMatch(token) ||
    _cardMaskPattern.hasMatch(token);

bool _isTrailingNoise(String token, Set<String> locationTokens) =>
    _datePattern.hasMatch(token) ||
    _timePattern.hasMatch(token) ||
    _numberPattern.hasMatch(token) ||
    _referencePattern.hasMatch(token) ||
    _cardMaskPattern.hasMatch(token) ||
    _webAddressPattern.hasMatch(token) ||
    _countryCodes.contains(token) ||
    locationTokens.contains(token);

final RegExp _shortCodePattern = RegExp(r'^[A-Z]{1,3}$');

// Returns whether folded text that stands before a web address leaves the address as the merchant.
// That is so for nothing, for a processor or terminal prefix (`_processorPrefix`), and for words of
// 1 to 3 letters only, such as "EA" in "EA BARSHAKER.RO": a name that short would stand for a much
// longer text, so the longer address is the better name.
bool _isOnlyPrefix(String before) =>
    before.isEmpty ||
    _processorPrefix.hasMatch(before) ||
    _words(before).every(_shortCodePattern.hasMatch);

// Returns whether the last word of `parts[start..end)` is a web address that names the merchant:
// only a prefix (`_isOnlyPrefix`) stands before it. A web address after a merchant name is trailing
// noise, as in "ZIPRIDE *TRIP HELP.ZIPRIDE.COM".
bool _domainIsMerchant(List<List<String>> parts, int start, int end) {
  List<String> last = parts[end - 1];
  if (last.length != 1 || !_webAddressPattern.hasMatch(last.first)) return false;
  return _isOnlyPrefix(parts.sublist(start, end - 1).expand((tokens) => tokens).join(' '));
}

// Returns the range of words that stays after §6.1 steps 3 and 5. Leading payment words, and the
// dates, times and card masks among them, go first. Trailing noise goes next, one word at a time,
// except a web address that names the merchant. Both stop while one word is left. `parts` holds the
// key tokens of each word, and a word without any counts as noise.
(int, int) _keptRange(List<List<String>> parts, Set<String> locationTokens) {
  int start = 0;
  int end = parts.length;
  while (end - start > 1 && parts[start].every(_isLeadingNoise)) {
    start++;
  }
  while (end - start > 1 &&
      parts[end - 1].every((token) => _isTrailingNoise(token, locationTokens)) &&
      !_domainIsMerchant(parts, start, end)) {
    end--;
  }
  return (start, end);
}

// Returns the merchant key of a merchant text (§6.1). learnLocationTokens supplies
// `locationTokens`.
String normalizeMerchant(String text, {Set<String> locationTokens = const {}}) {
  List<String> tokens = _words(foldMerchantText(text));
  var (start, end) = _keptRange([
    for (String token in tokens) [token],
  ], locationTokens);
  return tokens.sublist(start, end).join(' ');
}

// Learns the location tokens of §6.1 step 5 from the user's merchant keys, each normalised without
// location tokens. A location token ends the keys of at least 3 different merchants and starts
// none. The merchant of a key is what stays once its last token and the noise before that are
// stripped.
Set<String> learnLocationTokens(Iterable<String> keys) {
  Set<String> firstTokens = {};
  Map<String, Set<String>> merchantsByLastToken = {};
  for (String key in keys) {
    List<String> tokens = _words(key);
    if (tokens.isEmpty) continue;
    firstTokens.add(tokens.first);
    if (tokens.length < 2) continue;
    List<String> rest = tokens.sublist(0, tokens.length - 1);
    var (start, end) = _keptRange([
      for (String token in rest) [token],
    ], const {});
    merchantsByLastToken.putIfAbsent(tokens.last, () => {}).add(rest.sublist(start, end).join(' '));
  }
  return {
    for (MapEntry<String, Set<String>> entry in merchantsByLastToken.entries)
      if (entry.value.length >= 3 && !firstTokens.contains(entry.key)) entry.key,
  };
}

// Returns whether a word is a legal form such as SRL or "Ltd.".
bool isLegalForm(String word) =>
    legalForms.contains(foldMerchantText(word).replaceAll('.', '').trim());

final RegExp _facilitatorPrefix = RegExp(
  '^(?:${paymentFacilitators.join('|')})\\s*[*/\\s]\\s*',
  caseSensitive: false,
);

// Returns the registered domain of a web address: the label before the domain suffix and the
// suffix, without subdomains such as "www", "help" or "shop" and without a path.
// "help.zipride.com/orders" gives "zipride.com" and "www.shop.co.uk" gives "shop.co.uk". The text
// keeps its case and diacritics.
String _registeredDomain(String address) {
  List<String> labels = address.split('/').first.split('.');
  int suffixLength = 1;
  if (labels.length > 2 &&
      _secondLevelDomains.contains(foldMerchantText(labels[labels.length - 2]))) {
    suffixLength = 2;
  }
  return labels.sublist(labels.length - suffixLength - 1).join('.');
}

// Returns the text with its first web address replaced by the address's registered domain when the
// address names the merchant, and the text itself otherwise. The address names the merchant when
// only a prefix stands before it (`_isOnlyPrefix`, "EA*BARSHAKER.RO"). The flag is null when
// the text is unchanged, and otherwise tells whether the domain was written in lower case, which the
// caller capitalises.
(String, bool?) _withRegisteredDomain(String text) {
  for (RegExpMatch piece in RegExp(r'[^\s*]+').allMatches(text)) {
    List<String> folded = _words(foldMerchantText(piece[0]!));
    if (folded.isEmpty || !_webAddressPattern.hasMatch(folded.first)) continue;
    String before = _words(foldMerchantText(text.substring(0, piece.start))).join(' ');
    if (!_isOnlyPrefix(before)) return (text, null);
    String domain = _registeredDomain(piece[0]!);
    return (domain + text.substring(piece.end), domain == domain.toLowerCase());
  }
  return (text, null);
}

// Returns the name shown for a merchant when no rule matches (§6.7). It keeps the counterparty's
// case and diacritics and applies the stripping of §6.1 steps 3–5. A web address that names the
// merchant becomes its registered domain. It then drops a facilitator prefix, cuts the text at the
// first '*' or '/', and drops a trailing legal form. Text in capitals is title-cased:
// "ZIPRIDE *TRIP HELP.ZIPRIDE.COM NL" gives "Zipride", and "EA*BARSHAKER.RO" gives "Barshaker.ro".
String fallbackMerchantName(String counterparty, {Set<String> locationTokens = const {}}) {
  List<String> words = _words(counterparty.replaceAll(RegExp(r'\s'), ' '));
  var (start, end) = _keptRange([
    for (String word in words) _words(foldMerchantText(word)),
  ], locationTokens);
  String text = words.sublist(start, end).join(' ');
  var (withDomain, domainIsLower) = _withRegisteredDomain(text);
  text = withDomain;
  String withoutFacilitator = text.replaceFirst(_facilitatorPrefix, '');
  if (withoutFacilitator.trim().isNotEmpty) text = withoutFacilitator;
  text = text
      .split(RegExp(r'[*/]'))
      .map((part) => part.trim())
      .firstWhere((part) => part.isNotEmpty, orElse: () => '');
  List<String> nameWords = _words(text);
  if (nameWords.length > 1 && isLegalForm(nameWords.last)) {
    nameWords.removeLast();
    text = nameWords.join(' ').replaceFirst(RegExp(r'[\s,;-]+$'), '');
  }
  if (text == text.toUpperCase() && text != text.toLowerCase()) text = _titleCase(text);
  if (domainIsLower == true && text.isNotEmpty) {
    text = text[0].toUpperCase() + text.substring(1);
  }
  return text;
}

String _titleCase(String text) => text
    .split(' ')
    .map((word) => word.isEmpty ? word : word[0].toUpperCase() + word.substring(1).toLowerCase())
    .join(' ');

// Returns the names worth offering for a merchant text: its fallback name, and when that starts with
// a web address, the same name without the domain suffix. "EA*BARSHAKER.RO" gives "Barshaker.ro"
// and "Barshaker".
List<String> merchantNameChoices(String counterparty, {Set<String> locationTokens = const {}}) {
  String name = fallbackMerchantName(counterparty, locationTokens: locationTokens);
  List<String> words = _words(name);
  if (words.isEmpty) return [];
  String first = words.first;
  if (!_webAddressPattern.hasMatch(foldMerchantText(first).trim())) return [name];
  words[0] = first.substring(0, first.indexOf('.'));
  return [name, words.join(' ')];
}

// Returns whether the text holds a web address, such as "help.zipride.com" or "GADGETHUB.RO". A
// '*' ends a word, so "EA*BARSHAKER.RO" holds one.
bool containsWebAddress(String text) =>
    _words(foldMerchantText(text).replaceAll('*', ' ')).any(_webAddressPattern.hasMatch);

// Words that occur in so many bank texts that they say nothing about who was paid: transfer,
// balance, currency codes, legal forms and the parts of a web address that no merchant owns.
const Set<String> _similarityStopWords = {
  'www',
  'com',
  'net',
  'org',
  'info',
  'biz',
  'transfer',
  'balance',
  'srl',
  'ltd',
  'gmbh',
  'inc',
  'ron',
  'eur',
  'usd',
  'gbp',
  'chf',
  'huf',
  'pln',
  'czk',
  'sek',
  'nok',
  'dkk',
  'bgn',
  'mdl',
  'uah',
  'rsd',
  'jpy',
  'cny',
  'cad',
  'aud',
};

final RegExp _similarityWord = RegExp('[a-z]{3,}');

// The words of the texts that were asked for so far. The matching compares every bank row with every payment near it,
// so it asks for the same few hundred names thousands of times.
final Map<String, Set<String>> _wordsOfTexts = {};
const int _maxWordsOfTexts = 5000;

// Returns the words that text similarity compares: the text folded to ASCII lower case, cut into
// runs of 3 or more letters, without stop words.
Set<String> similarityWords(String text) {
  Set<String>? known = _wordsOfTexts[text];
  if (known != null) return known;
  if (_wordsOfTexts.length >= _maxWordsOfTexts) _wordsOfTexts.clear();
  return _wordsOfTexts[text] = Set.unmodifiable(_similarityWord
      .allMatches(foldDiacritics(text).toLowerCase())
      .map((match) => match[0]!)
      .where((word) => !_similarityStopWords.contains(word)));
}

// Returns how much two texts agree, from 0 to 1. The score is the share of the smaller word set
// that the other set matches. A word matches another when either is a prefix of the other. With
// sets of equal size the better direction counts.
double textSimilarity(String a, String b) {
  Set<String> left = similarityWords(a);
  Set<String> right = similarityWords(b);
  if (left.isEmpty || right.isEmpty) return 0;
  double share(Set<String> from, Set<String> to) =>
      from
          .where((word) => to.any((other) => other.startsWith(word) || word.startsWith(other)))
          .length /
      from.length;
  if (left.length < right.length) return share(left, right);
  if (right.length < left.length) return share(right, left);
  return max(share(left, right), share(right, left));
}
