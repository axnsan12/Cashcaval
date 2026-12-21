// Reads what a bank writes into a PSD2 transaction's free text: the card merchant and date, the
// original amount of a payment in another currency, the card's last digits, and what kind of
// payment it was. Each of ING, Banca Transilvania, UniCredit and Revolut has its own format; any
// other bank gets a generic parser that reads only the bank's type code. psd2Rows.dart puts the
// result into a ParsedRow.

// What a parser read from one transaction's text.
class RemittanceInfo {
  const RemittanceInfo({
    this.counterparty,
    this.cardDate,
    this.originalAmount,
    this.originalCurrency,
    this.kindHint,
    this.cardLast4,
  });

  // The merchant of a card payment, or the other party of a transfer.
  final String? counterparty;
  // The day the card was used, which the bank books later.
  final DateTime? cardDate;
  // Unsigned, as printed, in originalCurrency: the amount before the bank converted it.
  final double? originalAmount;
  // The upper-case ISO code, as printed.
  final String? originalCurrency;
  // card, transfer, atm, fee, interest, tax, exchange, topup, refund, cashback or instalment.
  final String? kindHint;
  final String? cardLast4;
}

// Returns the transaction's remittance lines, trimmed, without empty ones.
List<String> remittanceLines(Map<String, dynamic> transaction) {
  Object? lines = transaction["remittance_information"];
  return [
    if (lines is List)
      for (Object? line in lines)
        if (line is String && line.trim().isNotEmpty) line.trim(),
    if (lines is String && lines.trim().isNotEmpty) lines.trim(),
  ];
}

// Returns the parser's reading of `transaction`, chosen by the bank's name as Enable Banking spells
// it.
RemittanceInfo parseRemittance(String aspspName, Map<String, dynamic> transaction) {
  String bank = aspspName.trim().toLowerCase();
  if (RegExp(r'^ing\b').hasMatch(bank)) return _parseIng(transaction);
  if (bank.contains("transilvania") || bank == "bt") return _parseBt(transaction);
  if (bank.contains("unicredit")) return _parseUniCredit(transaction);
  if (bank.contains("revolut")) return _parseRevolut(transaction);
  return _parseGeneric(transaction);
}

String? _blankToNull(String? text) {
  if (text == null) return null;
  String trimmed = text.replaceAll(RegExp(r'\s+'), " ").trim();
  return trimmed.isEmpty ? null : trimmed;
}

String? _transactionCurrency(Map<String, dynamic> t) {
  Object? amount = t["transaction_amount"];
  return amount is Map && amount["currency"] is String
      ? (amount["currency"] as String).toUpperCase()
      : null;
}

Map<String, dynamic>? _bankCode(Map<String, dynamic> t) {
  Object? code = t["bank_transaction_code"];
  return code is Map ? code.cast<String, dynamic>() : null;
}

// Returns a text field of bank_transaction_code, such as "code" or "description".
String? _bankCodeText(Map<String, dynamic> t, String field) {
  Object? value = _bankCode(t)?[field];
  return value is String ? _blankToNull(value) : null;
}

// Reads an amount printed with either decimal separator: "1.234,56", "1,234.56", "12,34" or "250".
// One or two digits after the last separator make it the decimal separator; three digits make it a
// thousands separator.
double? parseRemittanceAmount(String text) {
  String core = text.replaceAll(RegExp(r'[\s\u00A0\u202F]'), "").replaceAll(RegExp(r'[^\d.,]'), "");
  if (!RegExp(r'\d').hasMatch(core)) return null;
  RegExpMatch? decimal = RegExp(r'[.,](\d{1,2})$').firstMatch(core);
  String whole = decimal == null ? core : core.substring(0, decimal.start);
  String fraction = decimal == null ? "0" : decimal[1]!;
  whole = whole.replaceAll(RegExp(r'[.,]'), "");
  return double.tryParse("${whole.isEmpty ? "0" : whole}.$fraction");
}

DateTime? _dmy(String? day, String? month, String? year) {
  if (day == null || month == null || year == null) return null;
  int? d = int.tryParse(day);
  int? m = int.tryParse(month);
  int? y = int.tryParse(year);
  if (d == null || m == null || y == null || m < 1 || m > 12 || d < 1 || d > 31) return null;
  if (y < 100) y += 2000;
  DateTime date = DateTime(y, m, d);
  return date.month == m ? date : null;
}

String? _last4(String? cardNumber) {
  if (cardNumber == null) return null;
  return RegExp(r'(\d{4})\D*$').firstMatch(cardNumber)?[1];
}

// Returns the kind that words of a bank's type label or text suggest, checked from the most to the
// least specific. Romanian and English words both count.
String? _kindFromWords(String text) {
  String t = text.toLowerCase();
  bool has(String pattern) => RegExp(pattern).hasMatch(t);
  if (has(r'\brata\s+\d+\s+din\s+\d+')) return "instalment";
  if (has(r'comision|\bfees?\b|commission|\bcharges?\b')) return "fee";
  if (has(r'cashback')) return "cashback";
  if (has(r'refund|\bretur|rambursare\s+tranzac|anulare|reversal|chargeback')) return "refund";
  if (has(r'impozit|withholding|\btax\b')) return "tax";
  if (has(r'dobanda|dobânda|dobânzi|dobanzi|interest')) return "interest";
  if (has(r'cash withdrawal|retragere|numerar|\batm\b')) return "atm";
  if (has(r'schimb valutar|exchange')) return "exchange";
  if (has(r'\bpos\b|\bepos\b|card payment|purchase')) return "card";
  if (has(r'transfer|incasare|încasare|\bp2p\b|\bop\b|ordin de plata|incoming|deposit (creation|closing)')) {
    return "transfer";
  }
  return null;
}

// ING Romania: one line of "Label, value" pairs. A value can hold ", " itself, so a token
// starts a new field only when it is one of the known labels.
const Set<String> _ingLabels = {
  "Card number",
  "Card Owner",
  "Transaction at",
  "Authorization date",
  "Authorization number",
  "Amount",
  "Settlement amount",
  "ING Rate",
  "Beneficiary",
  "To account",
  "Ordering party",
  "From account",
  "Bank",
  "Details",
  "Reference number",
  "Date",
  "Principal",
  "Withholding tax",
};

// Returns the fields of an ING text by label. A label that repeats keeps its first value.
Map<String, String> ingFields(String text) {
  Map<String, String> fields = {};
  String? label;
  List<String> value = [];
  void flush() {
    String? current = label;
    if (current != null) fields.putIfAbsent(current, () => value.join(", ").trim());
  }

  for (String token in text.split(", ")) {
    String trimmed = token.trim();
    if (_ingLabels.contains(trimmed)) {
      flush();
      label = trimmed;
      value = [];
    } else if (label != null) {
      value.add(token);
    }
  }
  flush();
  return fields;
}

RemittanceInfo _parseIng(Map<String, dynamic> t) {
  Map<String, String> f = ingFields(remittanceLines(t).join(", "));
  String? merchant;
  String? place = f["Transaction at"];
  if (place != null) {
    // "<merchant>  <country>  <city>", the columns split by runs of spaces.
    merchant = _blankToNull(place.split(RegExp(r'\s{2,}')).first);
  }
  // ING leaves the creditor and debtor names empty. Rows without a party, such as interest and
  // deposits, take the bank's type description.
  String description = _bankCodeText(t, "description") ?? "";
  String? counterparty = merchant ??
      _blankToNull(f["Beneficiary"] ?? f["Ordering party"] ?? f["Card Owner"]) ??
      _blankToNull(description);

  DateTime? cardDate;
  RegExpMatch? date = RegExp(r'(\d{2})-(\d{2})-(\d{4})').firstMatch(f["Authorization date"] ?? f["Date"] ?? "");
  if (date != null) cardDate = _dmy(date[1], date[2], date[3]);

  double? originalAmount;
  String? originalCurrency;
  RegExpMatch? amount = RegExp(r'^([\d.,\s]+?)\s*([A-Z]{3})$').firstMatch((f["Amount"] ?? "").trim());
  if (amount != null && amount[2] != _transactionCurrency(t)) {
    originalAmount = parseRemittanceAmount(amount[1]!);
    originalCurrency = originalAmount == null ? null : amount[2];
  }

  // A direct debit pays a company's bill; it gets no kind, so the payee never counts as a person.
  bool directDebit = description.toLowerCase().contains("direct debit");
  String? kind = directDebit ? null : _kindFromWords(description);
  if (kind == null && !directDebit) {
    if (merchant != null) {
      kind = "card";
    } else if (f.containsKey("Principal") && f.containsKey("Withholding tax")) {
      kind = "interest";
    } else if (f.containsKey("Beneficiary") || f.containsKey("Ordering party")) {
      kind = "transfer";
    }
  }

  return RemittanceInfo(
    counterparty: counterparty,
    cardDate: cardDate,
    originalAmount: originalAmount,
    originalCurrency: originalCurrency,
    kindHint: kind,
    cardLast4: _last4(f["Card number"]),
  );
}

// Banca Transilvania: fields split by ";": `<type>;<details>;<name>;<IBAN>;<BIC>;REF: <ref>`.
// A card payment's details read `EPOS DD/MM/YYYY <ids> TID:<id> <merchant>  <city> RO <card>
// valoare tranzactie: X RON RRN:<n>`; an instalment of a purchase starts with `Rata N din M
// aferenta tranzactiei` and repeats the purchase's details, its date and full amount included.
final RegExp _btCardDate = RegExp(r'\bE?POS\s+(\d{2})/(\d{2})/(\d{4})\b');
final RegExp _btValue = RegExp(r'valoare\s+[A-Za-z]+\s*:\s*([\d.,]+)\s*([A-Z]{3})', caseSensitive: false);
final RegExp _btInstalment = RegExp(r'\bRata\s+\d+\s+din\s+\d+', caseSensitive: false);

RemittanceInfo _parseBt(Map<String, dynamic> t) {
  List<String> fields = remittanceLines(t).join(" ").split(";").map((f) => f.trim()).toList();
  String type = fields.first;
  String details = fields.length > 1 ? fields[1] : "";
  String? kind = _kindFromWords(type);
  bool instalment = _btInstalment.hasMatch(details) || _btInstalment.hasMatch(type);
  if (instalment) kind = "instalment";

  RegExpMatch? card = _btCardDate.firstMatch(details);
  if (card == null) {
    String? name = fields.length > 2 ? _blankToNull(fields[2]) : null;
    if (name != null && (name.startsWith("REF:") || !RegExp(r'[A-Za-z]').hasMatch(name))) name = null;
    return RemittanceInfo(counterparty: name ?? _blankToNull(type), kindHint: kind);
  }

  kind ??= "card";
  // The descriptor ends before "valoare"; its last token, when there is one, is the card's first and
  // last four digits.
  String descriptor = details.substring(card.end);
  int valueAt = descriptor.toLowerCase().indexOf("valoare");
  if (valueAt != -1) descriptor = descriptor.substring(0, valueAt);
  String? last4 =
      valueAt == -1 ? null : RegExp(r'\b\d{4}(\d{4})\s*$').firstMatch(descriptor)?[1];

  double? originalAmount;
  String? originalCurrency;
  RegExpMatch? value = _btValue.firstMatch(details);
  if (!instalment && value != null && value[2]!.toUpperCase() != _transactionCurrency(t)) {
    originalAmount = parseRemittanceAmount(value[1]!);
    originalCurrency = originalAmount == null ? null : value[2]!.toUpperCase();
  }

  return RemittanceInfo(
    counterparty: _btMerchant(descriptor),
    // An instalment's EPOS date is the purchase's, months before the instalment.
    cardDate: instalment ? null : _dmy(card[1], card[2], card[3]),
    originalAmount: originalAmount,
    originalCurrency: originalCurrency,
    kindHint: kind,
    cardLast4: last4,
  );
}

// Returns the merchant of a BT card descriptor: the text after the terminal IDs, cut at the gap
// before the city, at a parenthesis, or before the address in capitals that follows a merchant
// written in mixed case.
String? _btMerchant(String descriptor) {
  String rest = descriptor;
  RegExpMatch? tid = RegExp(r'\bTID\s*:?\s*\S+').firstMatch(rest);
  if (tid != null) {
    rest = rest.substring(tid.end);
  } else {
    rest = rest.replaceFirst(RegExp(r'^\s*(?:(?:\S*\d\S*|[A-Z]{2,4}(?=\s+\S*\d))\s+)+'), "");
  }
  rest = rest.replaceFirst(RegExp(r'^\s+'), "");
  rest = rest.replaceFirst(RegExp(r'(?:\s+\d{8})?\s*$'), "");
  rest = rest.replaceFirst(RegExp(r'(?:\s+\d{1,3})?\s+ROM?$'), "");
  int gap = rest.indexOf(RegExp(r'\s{2,}'));
  if (gap > 0) rest = rest.substring(0, gap);
  int parenthesis = rest.indexOf(" (");
  if (parenthesis > 0) rest = rest.substring(0, parenthesis);
  List<String> words = rest.trim().split(RegExp(r'\s+'));
  int mixed = words.indexWhere((w) => RegExp(r'[a-z]').hasMatch(w));
  if (mixed != -1) {
    int capitals = words.indexWhere((w) => RegExp(r"^[A-Z][A-Z'.-]+$").hasMatch(w), mixed + 1);
    if (capitals > 0) words = words.sublist(0, capitals);
  }
  return _blankToNull(words.join(" "));
}

// UniCredit Bank Romania: fixed-width columns. A card row reads `+CMS CLT-<n>  Card
// NNNN-NNXX-XXXX-NNNN  YYYY.MM.DD <merchant>  <type>`. Interest, tax, deposit and loan legs carry
// short labels; one entry_reference covers all the legs of an operation.
final RegExp _ucCard = RegExp(r'Card\s+(\S*\d{4})\s+(\d{4})\.(\d{2})\.(\d{2})\s+(.*)$');
final RegExp _ucCardCharge = RegExp(r'Card\s+(\S*\d{4})\s+([\d.,]+)\s+([A-Z]{3})\s+(.*)$');
final RegExp _ucAtm = RegExp(r'RETRAGERI\s+DE\s+NUMERAR\s+DE\s+LA\s+ATM(?:-UL)?\s*$');
final RegExp _ucPos = RegExp(r'CUMPARARE\s+PRIN\s+POS\s*$');
final RegExp _ucExchange = RegExp(r'^([A-Z]{3})\s+([\d.,]+)\s+@\s*[\d.,]+');

RemittanceInfo _parseUniCredit(Map<String, dynamic> t) {
  List<String> lines = remittanceLines(t);
  String text = lines.join("  ");

  RegExpMatch? card = _ucCard.firstMatch(text);
  if (card != null) {
    String rest = card[5]!.trimRight();
    String merchant;
    String type;
    RegExpMatch? known = _ucAtm.firstMatch(rest) ?? _ucPos.firstMatch(rest);
    if (known != null) {
      merchant = rest.substring(0, known.start);
      type = known[0]!;
    } else {
      int gap = rest.lastIndexOf(RegExp(r'\s{2,}'));
      merchant = gap == -1 ? rest : rest.substring(0, gap);
      type = gap == -1 ? "" : rest.substring(gap);
    }
    String? kind = _ucAtm.hasMatch(type) || type.contains("ATM")
        ? "atm"
        : _kindFromWords(type) == "refund"
            ? "refund"
            : "card";
    return RemittanceInfo(
      counterparty: _blankToNull(merchant),
      cardDate: _dmy(card[4], card[3], card[2]),
      kindHint: kind,
      cardLast4: _last4(card[1]),
    );
  }

  RegExpMatch? charge = _ucCardCharge.firstMatch(text);
  if (charge != null) {
    String label = charge[4]!.replaceFirst(RegExp(r'[\s-]+$'), "");
    return RemittanceInfo(
      counterparty: _blankToNull(label),
      kindHint: _kindFromWords(label),
      cardLast4: _last4(charge[1]),
    );
  }

  String first = lines.isEmpty ? "" : lines.first;
  String label = first.split(RegExp(r'\s{2,}')).first.trim();
  RegExpMatch? exchange = _ucExchange.firstMatch(first);
  if (exchange != null) {
    double? amount = parseRemittanceAmount(exchange[2]!);
    bool foreign = exchange[1] != _transactionCurrency(t);
    return RemittanceInfo(
      originalAmount: foreign ? amount : null,
      originalCurrency: foreign && amount != null ? exchange[1] : null,
      kindHint: "exchange",
    );
  }
  RegExpMatch? loan = RegExp(r'^PL:([A-Z]+)/').firstMatch(first);
  if (loan != null) {
    String leg = loan[1]!;
    return RemittanceInfo(
      kindHint: leg == "I"
          ? "interest"
          : leg == "F"
              ? "fee"
              : "instalment",
    );
  }
  if (first.startsWith("TERM DEPOSIT")) {
    String? kind = first.startsWith("TERM DEPOSIT INTEREST")
        ? "interest"
        : first.startsWith("TERM DEPOSIT TAX")
            ? "tax"
            : "transfer";
    return RemittanceInfo(counterparty: _blankToNull(label), kindHint: kind);
  }
  if (RegExp(r'^(DOBANDA|IMPOZIT|COMISION)\b').hasMatch(first)) {
    // "DOBANDA APLICATA CONTULUI 30/11/26" and "IMPOZIT DOB (12,34 RON)" name the leg; the date and
    // the base amount stay in the note.
    String name = label
        .replaceFirst(RegExp(r'\s+\d{2}/\d{2}/\d{2,4}$'), "")
        .replaceFirst(RegExp(r'\s*\(.*\)$'), "");
    return RemittanceInfo(counterparty: _blankToNull(name), kindHint: _kindFromWords(first));
  }
  // Any other text is the payer's message of a transfer, when the other party has a name and an
  // account.
  return RemittanceInfo(kindHint: _otherPartyHasAccount(t) ? "transfer" : _kindFromWords(first));
}

// Returns whether the other party (the creditor of a debit, the debtor of a credit) has a name and
// an account.
bool _otherPartyHasAccount(Map<String, dynamic> t) {
  bool debit = t["credit_debit_indicator"] == "DBIT";
  Object? party = t[debit ? "creditor" : "debtor"];
  Object? account = t[debit ? "creditor_account" : "debtor_account"];
  return party is Map &&
      party["name"] is String &&
      _blankToNull(party["name"] as String) != null &&
      account is Map &&
      account.values.any((v) => v != null && v != "");
}

// Revolut: a short message plus "To <name>" or "From <name>", or the merchant alone, and a
// type in bank_transaction_code.code.
const Map<String, String> _revolutKinds = {
  "TRANSFER": "transfer",
  "CARD_PAYMENT": "card",
  "CARD_REFUND": "refund",
  "EXCHANGE": "exchange",
  "TOPUP": "topup",
  "CHARGE": "fee",
  "FEE": "fee",
  "CHARGE_REFUND": "refund",
  "REFUND": "refund",
  "ATM": "atm",
  "CASHBACK": "cashback",
  "TAX": "tax",
  "INTEREST": "interest",
};

RemittanceInfo _parseRevolut(Map<String, dynamic> t) {
  List<String> lines = remittanceLines(t);
  String? code = _bankCodeText(t, "code")?.toUpperCase();
  String? kind = _revolutKinds[code];
  // The "To" or "From" line follows the payer's message, so the search starts from the end.
  String? counterparty;
  for (String line in lines.reversed) {
    RegExpMatch? party = RegExp(r'^(?:To|From)\s+(.+)$').firstMatch(line);
    if (party != null) {
      counterparty = _blankToNull(party[1]);
      break;
    }
  }
  if (counterparty == null && (kind == "card" || kind == "refund" || kind == "atm") && lines.isNotEmpty) {
    counterparty = lines.first;
  }
  String? last4;
  for (String line in lines) {
    last4 ??= RegExp(r'\*(\d{4})\b').firstMatch(line)?[1];
  }
  return RemittanceInfo(
    counterparty: counterparty,
    kindHint: kind ?? _kindFromWords(lines.join(" ")),
    cardLast4: kind == "topup" ? last4 : null,
  );
}

// Any other bank: the kind from the ISO 20022 family codes or the words of bank_transaction_code,
// else from the text.
const Map<String, String> _isoKinds = {
  "CCRD": "card",
  "POSD": "card",
  "POSP": "card",
  "CWDL": "atm",
  "ICDT": "transfer",
  "RCDT": "transfer",
  "ESCT": "transfer",
  "DMCT": "transfer",
  "FEES": "fee",
  "CHRG": "fee",
  "COMM": "fee",
  "INTR": "interest",
  "TAXE": "tax",
  "FEXC": "exchange",
  "FXCH": "exchange",
};

RemittanceInfo _parseGeneric(Map<String, dynamic> t) {
  Map<String, dynamic>? code = _bankCode(t);
  String? kind;
  for (Object? part in [code?["code"], code?["sub_code"]]) {
    if (part is! String) continue;
    for (String piece in part.toUpperCase().split(RegExp(r'[^A-Z]+'))) {
      kind ??= _isoKinds[piece];
    }
  }
  kind ??= _kindFromWords("${code?["description"] ?? ""} ${remittanceLines(t).join(" ")}");
  return RemittanceInfo(kindHint: kind);
}
