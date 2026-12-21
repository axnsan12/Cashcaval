import 'package:budget/database/externalEnums.dart';

// One transaction as a parser read it from a source (docs/features/external-accounts.md §7.1.1). Every
// parser (statement, notification, scan, bank, API) returns these; the importer turns each into a row
// of external_source_rows, with its merchant key and source reference.
class ParsedRow {
  ParsedRow({
    required this.eventDate,
    this.status = ExternalRowStatus.booked,
    this.eventTimeKnown = false,
    this.eventDateFromBooking = false,
    this.bookingDate,
    this.amount,
    this.originalAmount,
    this.originalCurrency,
    this.exchangeRate,
    this.counterparty,
    this.note,
    this.mcc,
    this.balanceAfter,
    this.kindHint,
    this.groupRef,
    this.lineText,
    this.sourceId,
    this.raw,
    this.parserVersion,
  });

  ExternalRowStatus status;
  // The day the payment happened, with the time when the source has it.
  DateTime eventDate;
  bool eventTimeKnown;
  // True when the source gave only a booking date, so eventDate may lag the purchase.
  bool eventDateFromBooking;
  DateTime? bookingDate;
  // Signed, in the account's currency: an expense is negative. Null when only the original amount is
  // known.
  double? amount;
  double? originalAmount;
  String? originalCurrency;
  double? exchangeRate;
  String? counterparty;
  String? note;
  int? mcc;
  double? balanceAfter;
  // What the parser recognised: card, transfer, atm, fee, interest, tax, exchange, topup, refund,
  // cashback, instalment, settleUp.
  String? kindHint;
  // A reference that the source shares between the legs of one operation.
  String? groupRef;
  // The text that identifies a statement line in its source reference: the line as printed, or a
  // table row's description and note cells.
  String? lineText;
  // The source's own identifier for the row, when it has one: a bank's entry reference, a
  // notification's key or an API's ID.
  String? sourceId;
  // The row as the source gave it, kept as JSON for re-parsing and the detail screen.
  Map<String, Object?>? raw;
  String? parserVersion;

  // Whether money came in.
  bool get isCredit => (amount ?? originalAmount ?? 0) > 0;
}
