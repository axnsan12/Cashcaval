import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/merchantNames.dart';

// The rows a scan reads from one screen, and why each was kept or left out (docs/features/
// external-accounts.md §5.4). The classifier and the template interpreter both produce them; the
// aligner merges them across snapshots; the diagnostics record them.

// Why a row of a transaction list was not accepted.
enum ScanRejectReason {
  // The row has no amount.
  noAmount,
  // The row has two amounts of one currency and no text says which is the transaction.
  twoAmounts,
  // The row has a number but no currency code or symbol next to it.
  noCurrency,
  // The row has a currency that Cashcaval does not know.
  unknownCurrency,
  // No date in the row and no date heading above it.
  noDate,
  // A template's field pattern did not match.
  templateMismatch,
  // The row prints a date in a language that the scan doesn't read.
  dateLanguage,
}

// What a row of a list turned out to be.
enum ScanRowKind { transaction, heading, noise, rejected }

// A row's fields, as the classifier or a template read them.
class ScanFields {
  ScanFields({
    this.date,
    this.dateText,
    this.timeKnown = false,
    this.amount,
    this.currency,
    this.originalAmount,
    this.originalCurrency,
    this.merchant,
    this.note,
    this.mcc,
    this.status = ExternalRowStatus.booked,
    this.signAssumed = false,
    this.balanceAfter,
  });

  // The row's own date, null when it relies on a heading.
  DateTime? date;
  String? dateText;
  bool timeKnown;
  // Signed: an expense is negative.
  double? amount;
  // Lower-case currency code.
  String? currency;
  double? originalAmount;
  String? originalCurrency;
  String? merchant;
  String? note;
  int? mcc;
  ExternalRowStatus status;
  // True when the row printed no sign and the amount was read as an expense.
  bool signAssumed;
  double? balanceAfter;

  Map<String, Object?> toJson() => {
        if (date != null) "date": date!.toIso8601String(),
        if (dateText != null) "dateText": dateText,
        if (timeKnown) "timeKnown": true,
        if (amount != null) "amount": amount,
        if (currency != null) "currency": currency,
        if (originalAmount != null) "originalAmount": originalAmount,
        if (originalCurrency != null) "originalCurrency": originalCurrency,
        if (merchant != null) "merchant": merchant,
        if (note != null) "note": note,
        if (mcc != null) "mcc": mcc,
        if (status != ExternalRowStatus.booked) "status": status.name,
        if (signAssumed) "signAssumed": true,
        if (balanceAfter != null) "balanceAfter": balanceAfter,
      };

  // Reads the fields of a recorded row.
  static ScanFields fromJson(Map json) => ScanFields(
        date: _recordedDate(json["date"]),
        dateText: json["dateText"] as String?,
        timeKnown: json["timeKnown"] == true,
        amount: (json["amount"] as num?)?.toDouble(),
        currency: json["currency"] as String?,
        originalAmount: (json["originalAmount"] as num?)?.toDouble(),
        originalCurrency: json["originalCurrency"] as String?,
        merchant: json["merchant"] as String?,
        note: json["note"] as String?,
        mcc: (json["mcc"] as num?)?.toInt(),
        status: ExternalRowStatus.values.asNameMap()[json["status"]] ?? ExternalRowStatus.booked,
        signAssumed: json["signAssumed"] == true,
        balanceAfter: (json["balanceAfter"] as num?)?.toDouble(),
      );
}

DateTime? _recordedDate(Object? value) => value is String ? DateTime.tryParse(value) : null;

final RegExp _word = RegExp(r'\p{L}{2}', unicode: true);
final RegExp _digit = RegExp(r'\d');

// One row of a list: the child of the scrollable node, with the texts it holds.
class ScanRow {
  ScanRow({
    required this.texts,
    required this.kind,
    this.fields,
    this.reason,
    this.headingDate,
    this.headingText,
    this.top,
    this.cut = false,
    this.whole,
    this.bare = false,
    this.dateLanguages = const [],
    this.unsteady = false,
    this.apart = false,
    this.firstAt,
  });

  final List<String> texts;
  ScanRowKind kind;
  ScanFields? fields;
  ScanRejectReason? reason;
  // For a heading row: the date it states. For a transaction that relies on a heading: the heading
  // above it in the same snapshot.
  DateTime? headingDate;
  String? headingText;
  // The row's top edge on the screen, for the diagnostics.
  final int? top;
  // Whether the edge of the list hides some of the row's texts, so that `texts` lacks them.
  final bool cut;
  // What a cut row reads as with its hidden texts, which the app keeps in the tree. It links this snapshot with one
  // that shows the row whole, and is no payment of its own.
  final ScanRow? whole;
  // Whether a row that was left out for its amount prints no date either.
  final bool bare;
  // The languages that read the date of a row that was left out as `ScanRejectReason.dateLanguage`.
  final List<String> dateLanguages;
  // Whether the app changed the row while it was read, so that `texts` can mix two payments.
  final bool unsteady;
  // Whether rows can be missing between this one and the row above it in the same reading.
  bool apart;
  // When a snapshot last showed the row as the first one of the whole list. Null when none did.
  DateTime? firstAt;

  bool get isTransaction => kind == ScanRowKind.transaction;

  // Whether the row failed and can still be a payment: it holds a word and a number. The keys of a PIN
  // pad hold one or the other.
  bool get isUnreadPayment =>
      kind == ScanRowKind.rejected &&
      texts.any((t) => t.contains(_word)) &&
      texts.any((t) => t.contains(_digit));

  // The date the row takes effect on: its own, else the heading's.
  DateTime? get date => fields?.date ?? headingDate;

  // Identifies the row across snapshots: its texts, folded. A heading above it can come and go, so it
  // is not part of the key. The session compares the days of two rows with the same key itself.
  late final String key = foldMerchantText(texts.join(" | ")).replaceAll(RegExp(r' +'), " ").trim() +
      "|" +
      texts.length.toString();

  ScanRow copyWith({
    ScanRowKind? kind,
    ScanFields? fields,
    ScanRejectReason? reason,
    DateTime? headingDate,
    String? headingText,
  }) =>
      ScanRow(
        texts: texts,
        kind: kind ?? this.kind,
        fields: fields ?? this.fields,
        reason: reason ?? this.reason,
        headingDate: headingDate ?? this.headingDate,
        headingText: headingText ?? this.headingText,
        top: top,
        cut: cut,
        whole: whole,
        bare: bare,
        dateLanguages: dateLanguages,
        unsteady: unsteady,
        apart: apart,
        firstAt: firstAt,
      );

  Map<String, Object?> toJson() => {
        "kind": kind.name,
        "texts": texts,
        if (reason != null) "reason": reason!.name,
        if (fields != null) "fields": fields!.toJson(),
        if (headingDate != null) "heading": headingDate!.toIso8601String(),
        if (top != null) "top": top,
        if (cut) "cut": true,
        if (dateLanguages.isNotEmpty) "dateLanguages": dateLanguages,
        if (unsteady) "unsteady": true,
        if (apart) "apart": true,
      };

  // Reads a recorded row. A kind that this version doesn't know counts as noise.
  static ScanRow fromJson(Map json) {
    Object? fields = json["fields"];
    return ScanRow(
      texts: [for (Object? text in (json["texts"] as List?) ?? const []) "$text"],
      kind: ScanRowKind.values.asNameMap()[json["kind"]] ?? ScanRowKind.noise,
      fields: fields is Map ? ScanFields.fromJson(fields) : null,
      reason: ScanRejectReason.values.asNameMap()[json["reason"]],
      headingDate: _recordedDate(json["heading"]),
      top: (json["top"] as num?)?.toInt(),
      cut: json["cut"] == true,
      dateLanguages: [for (Object? l in (json["dateLanguages"] as List?) ?? const []) "$l"],
      unsteady: json["unsteady"] == true,
      apart: json["apart"] == true,
    );
  }
}

// Why a screen was or was not read as a transaction list.
enum ScanScreenVerdict {
  // Most rows parse into an amount in a known currency and a date or a heading.
  transactionList,
  // The window has no scrollable list with rows.
  noList,
  // The list has fewer than two rows that parse.
  tooFewRows,
  // Most rows of the list do not parse.
  mostRowsUnparsed,
  // The rows have amounts but no dates and the screen has no date heading.
  noDates,
  // The list's rows carry no text at all: the app hides them from the scan.
  hidden,
}

// The account's balance as a screen shows it.
class ScanBalance {
  const ScanBalance({
    required this.label,
    required this.amount,
    required this.currency,
    this.availableCredit = false,
  });

  // The text the app prints next to the balance, such as "Available credit".
  final String label;
  final double amount;
  final String currency;
  // True for a card's remaining credit rather than the money owed or held (§5.7).
  final bool availableCredit;

  Map<String, Object?> toJson() => {
        "label": label,
        "amount": amount,
        "currency": currency,
        if (availableCredit) "availableCredit": true,
      };
}

// Everything one snapshot gave.
class ScreenReading {
  ScreenReading({
    required this.sequence,
    required this.verdict,
    this.verdictDetail = "",
    this.rows = const [],
    this.fromTop = false,
    this.balance,
    this.iban,
    this.listClass,
    this.listViewId,
    this.listChildren = 0,
    this.elapsedMicros = 0,
  });

  final int sequence;
  final ScanScreenVerdict verdict;
  // A short readable account of the verdict: the counts it rests on.
  final String verdictDetail;
  final List<ScanRow> rows;
  // Whether `rows` starts with the first row of the whole list.
  final bool fromTop;
  final ScanBalance? balance;
  final String? iban;
  final String? listClass;
  final String? listViewId;
  final int listChildren;
  final int elapsedMicros;

  bool get isTransactionList => verdict == ScanScreenVerdict.transactionList;

  Iterable<ScanRow> get transactions => rows.where((r) => r.kind == ScanRowKind.transaction);
  Iterable<ScanRow> get rejected => rows.where((r) => r.kind == ScanRowKind.rejected);
  Iterable<ScanRow> get unreadPayments => rows.where((r) => r.isUnreadPayment);

  Map<String, Object?> toJson() => {
        "seq": sequence,
        "verdict": verdict.name,
        "detail": verdictDetail,
        if (listClass != null) "listClass": listClass,
        if (listViewId != null) "listViewId": listViewId,
        "listChildren": listChildren,
        "micros": elapsedMicros,
        if (balance != null) "balance": balance!.toJson(),
        if (iban != null) "iban": iban,
        "rows": [for (ScanRow row in rows) row.toJson()],
      };

  // Reads a recorded reading, without the balance and the IBAN. Returns null when its verdict is one that
  // this version doesn't know.
  static ScreenReading? fromJson(Map json) {
    ScanScreenVerdict? verdict = ScanScreenVerdict.values.asNameMap()[json["verdict"]];
    if (verdict == null) return null;
    return ScreenReading(
      sequence: (json["seq"] as num?)?.toInt() ?? 0,
      verdict: verdict,
      verdictDetail: json["detail"] as String? ?? "",
      listClass: json["listClass"] as String?,
      listViewId: json["listViewId"] as String?,
      listChildren: (json["listChildren"] as num?)?.toInt() ?? 0,
      elapsedMicros: (json["micros"] as num?)?.toInt() ?? 0,
      rows: [
        for (Object? row in (json["rows"] as List?) ?? const [])
          if (row is Map) ScanRow.fromJson(row),
      ],
    );
  }
}
