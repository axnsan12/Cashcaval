import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/enableBanking/remittanceParsers.dart';
import 'package:budget/struct/external/parsedRow.dart';

// Turns an Enable Banking transaction into a ParsedRow (docs/features/external-accounts.md §7.1.1,
// §7.1.2): status, signed amount, event and booking dates, counterparty and kind, with the bank's
// free text read by remittanceParsers.dart. The entry_reference becomes the row's sourceId, from
// which replacement.dart builds the PSD2 source reference, and its groupRef.

const String psd2ParserVersion = "psd2@1";

String? _text(Object? value) {
  if (value is num) return value.toString();
  if (value is! String) return null;
  String trimmed = value.replaceAll(RegExp(r'\s+'), " ").trim();
  return trimmed.isEmpty ? null : trimmed;
}

Map<String, dynamic>? _map(Object? value) =>
    value is Map ? value.cast<String, dynamic>() : null;

// Reads a calendar date as local midnight. Some banks fill a missing date with 1970-01-01, which
// counts as no date.
DateTime? _date(Object? value) {
  String? text = _text(value);
  if (text == null) return null;
  RegExpMatch? match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(text);
  if (match == null) return null;
  int year = int.parse(match[1]!);
  if (year <= 1970) return null;
  return DateTime(year, int.parse(match[2]!), int.parse(match[3]!));
}

double? _number(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

ExternalRowStatus _status(Object? status) {
  switch (_text(status)?.toUpperCase()) {
    case "PDNG":
    case "HOLD":
    case "SCHD":
      return ExternalRowStatus.pending;
    case "CNCL":
    case "RJCT":
      return ExternalRowStatus.voided;
    default:
      return ExternalRowStatus.booked;
  }
}

// Returns the row for transaction `t` of an account in `accountCurrency`, at the bank Enable Banking
// calls `aspspName`.
//
// - The amount is signed by credit_debit_indicator, an expense negative. In another currency than the
//   account's, it is kept only as the original amount; otherwise the original amount of a card payment
//   abroad is the instructed amount of the exchange rate, else the one the bank printed in its text.
// - The event date is the transaction date, else the card date in the text, else the booking date,
//   else the value date; the last two set eventDateFromBooking. A transaction with no date at all
//   takes `fetchedAt`; without it, psd2Row throws a FormatException.
// - The counterparty is the creditor of a debit or the debtor of a credit, else what the parser read,
//   else the first line of text.
ParsedRow psd2Row(
  Map<String, dynamic> t, {
  required String aspspName,
  required String accountCurrency,
  DateTime? fetchedAt,
}) {
  RemittanceInfo info = parseRemittance(aspspName, t);
  List<String> lines = remittanceLines(t);

  Map<String, dynamic>? money = _map(t["transaction_amount"]);
  String? rawAmount = _text(money?["amount"]);
  double? value = _number(rawAmount)?.abs();
  String? currency = _text(money?["currency"])?.toUpperCase();
  String? indicator = _text(t["credit_debit_indicator"])?.toUpperCase();
  bool debit = indicator == "DBIT" || (indicator != "CRDT" && (rawAmount ?? "").startsWith("-"));
  double? signed = value == null ? null : (debit ? -value : value);
  String account = accountCurrency.trim().toUpperCase();
  bool foreign = currency != null && currency != account;

  Map<String, dynamic>? instructed = _map(_map(t["exchange_rate"])?["instructed_amount"]);
  double instructedAmount = _number(_text(instructed?["amount"]))?.abs() ?? 0;
  String? instructedCurrency = _text(instructed?["currency"])?.toUpperCase();

  double? originalAmount;
  String? originalCurrency;
  if (foreign) {
    originalAmount = signed;
    originalCurrency = currency.toLowerCase();
  } else if (instructedAmount != 0 && instructedCurrency != null && instructedCurrency != account) {
    originalAmount = debit ? -instructedAmount : instructedAmount;
    originalCurrency = instructedCurrency.toLowerCase();
  } else if (info.originalAmount != null &&
      info.originalCurrency != null &&
      info.originalCurrency!.toUpperCase() != account) {
    originalAmount = debit ? -info.originalAmount!.abs() : info.originalAmount!.abs();
    originalCurrency = info.originalCurrency!.toLowerCase();
  }

  DateTime? bookingDate = _date(t["booking_date"]);
  DateTime? eventDate = _date(t["transaction_date"]) ?? info.cardDate;
  bool fromBooking = false;
  if (eventDate == null) {
    eventDate = bookingDate ?? _date(t["value_date"]) ?? fetchedAt;
    fromBooking = true;
  }
  if (eventDate == null) {
    throw FormatException("The transaction has no transaction, booking or value date");
  }

  String? name = _text(_map(t[debit ? "creditor" : "debtor"])?["name"]);
  String? counterparty = name ?? info.counterparty ?? (lines.isEmpty ? null : _text(lines.first));

  Map<String, dynamic>? after = _map(t["balance_after_transaction"]);
  Map<String, dynamic>? afterAmount = _map(after?["balance_amount"]) ?? after;
  String? afterCurrency = _text(afterAmount?["currency"])?.toUpperCase();
  double? balanceAfter = afterCurrency == null || afterCurrency == account
      ? _number(afterAmount?["amount"])
      : null;

  String? entryReference = _text(t["entry_reference"]);
  return ParsedRow(
    status: _status(t["status"]),
    eventDate: eventDate,
    eventDateFromBooking: fromBooking,
    bookingDate: bookingDate,
    amount: foreign ? null : signed,
    originalAmount: originalAmount,
    originalCurrency: originalCurrency,
    counterparty: counterparty,
    note: lines.isEmpty ? null : lines.join(" · "),
    mcc: int.tryParse(_text(t["merchant_category_code"]) ?? ""),
    balanceAfter: balanceAfter,
    kindHint: info.kindHint,
    groupRef: entryReference,
    sourceId: entryReference,
    raw: t,
    parserVersion: psd2ParserVersion,
  );
}

// Maps an Enable Banking balance type to the stored one.
ExternalBalanceType externalBalanceTypeOf(String ebType) {
  switch (ebType.trim().toUpperCase()) {
    case "CLBD":
      return ExternalBalanceType.closingBooked;
    case "ITAV":
      return ExternalBalanceType.interimAvailable;
    case "XPCD":
      return ExternalBalanceType.expected;
    default:
      return ExternalBalanceType.other;
  }
}
