import 'package:budget/database/externalEnums.dart';

// What the user edited in an external transaction (docs/features/external-accounts.md §7.2.6), and how the decision of
// the external transaction stores it: as entries of its own in the list of what the user said about it, next to the
// title of a merge by hand (pickedTexts.dart).

// Whether a source is taken at its word: the bank connection and the API of another service. The user can't edit a
// transaction that one of them reported, and what it states comes before an earlier edit.
bool isTrustedKind(ExternalSourceKind kind) =>
    kind == ExternalSourceKind.psd2 || kind == ExternalSourceKind.api;

// Whether one of the sources in `sourceKinds`, a bit for each kind, is taken at its word.
bool hasTrustedKind(int sourceKinds) =>
    ExternalSourceKind.values.any((k) => isTrustedKind(k) && sourceKinds & (1 << k.index) != 0);

class EditedValues {
  const EditedValues({
    this.amount,
    this.originalAmount,
    this.date,
    this.timeKnown = false,
    this.name,
    this.note,
  });

  static const EditedValues none = EditedValues();

  // Null for a value that follows the sources. The amounts are signed.
  final double? amount;
  // In the currency that the sources name.
  final double? originalAmount;
  final DateTime? date;
  // Whether `date` has the time of the payment, and not only its day.
  final bool timeKnown;
  final String? name;
  // Empty when the user removed the note of the sources.
  final String? note;

  bool get isEmpty => !hasFigures && name == null && note == null;

  // Whether the user changed what tells one payment from another: an amount or the day.
  bool get hasFigures => amount != null || originalAmount != null || date != null;

  // Returns these edits with what `stated` says in place of the amounts and the day that the user edited, for a source
  // that is taken at its word. What it doesn't state stays the user's.
  EditedValues settledBy(EditedValues stated) => EditedValues(
        amount: amount == null ? null : stated.amount ?? amount,
        originalAmount: originalAmount == null ? null : stated.originalAmount ?? originalAmount,
        date: date == null ? null : stated.date ?? date,
        timeKnown: date != null && (stated.date == null ? timeKnown : stated.timeKnown),
        name: name,
        note: note,
      );

  // Returns these edits, with those of `other` for the values that these leave alone.
  EditedValues orElse(EditedValues other) => EditedValues(
        amount: amount ?? other.amount,
        originalAmount: originalAmount ?? other.originalAmount,
        date: date ?? other.date,
        timeKnown: date == null ? other.timeKnown : timeKnown,
        name: name ?? other.name,
        note: note ?? other.note,
      );

  @override
  bool operator ==(Object other) =>
      other is EditedValues &&
      other.amount == amount &&
      other.originalAmount == originalAmount &&
      other.date == date &&
      other.timeKnown == timeKnown &&
      other.name == name &&
      other.note == note;

  @override
  int get hashCode => Object.hash(amount, originalAmount, date, timeKnown, name, note);
}

const String _amountPrefix = "edit-amount:";
const String _originalPrefix = "edit-original:";
const String _dayPrefix = "edit-day:";
const String _timePrefix = "edit-time:";
const String _namePrefix = "edit-name:";
const String _notePrefix = "edit-note:";

bool _isEdit(String said) => const [
      _amountPrefix,
      _originalPrefix,
      _dayPrefix,
      _timePrefix,
      _namePrefix,
      _notePrefix,
    ].any(said.startsWith);

// Returns the edits in the list of a decision.
EditedValues editedValuesOf(Iterable<String>? said) {
  String? text(String prefix) =>
      said?.where((s) => s.startsWith(prefix)).firstOrNull?.substring(prefix.length);
  // A moment and not a calendar day, as every date of an external transaction is stored, so that two devices in
  // different time zones work out the same values.
  DateTime? moment(String prefix) {
    int? seconds = int.tryParse(text(prefix) ?? "");
    return seconds == null ? null : DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  }

  DateTime? time = moment(_timePrefix);
  EditedValues edits = EditedValues(
    amount: double.tryParse(text(_amountPrefix) ?? ""),
    originalAmount: double.tryParse(text(_originalPrefix) ?? ""),
    date: time ?? moment(_dayPrefix),
    timeKnown: time != null,
    name: text(_namePrefix),
    note: text(_notePrefix),
  );
  return edits.isEmpty ? EditedValues.none : edits;
}

// Returns the list of a decision with `edits` in place of those that it holds.
List<String> withEditedValues(Iterable<String>? said, EditedValues edits) => [
      for (String s in said ?? const <String>[])
        if (!_isEdit(s)) s,
      if (edits.amount != null) _amountPrefix + edits.amount!.toString(),
      if (edits.originalAmount != null) _originalPrefix + edits.originalAmount!.toString(),
      if (edits.date != null)
        (edits.timeKnown ? _timePrefix : _dayPrefix) +
            (edits.date!.millisecondsSinceEpoch ~/ 1000).toString(),
      if (edits.name != null) _namePrefix + edits.name!,
      if (edits.note != null) _notePrefix + edits.note!,
    ];
