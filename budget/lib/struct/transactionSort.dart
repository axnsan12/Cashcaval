import 'package:budget/struct/settings.dart';

/// The fields the Transactions page can sort by.
enum TransactionSortField {
  dateCreated,
  dateModified,
  amount,
  title,
}

extension TransactionSortFieldLabels on TransactionSortField {
  /// The translation key of the field's label in the sort sheet.
  String get labelKey {
    switch (this) {
      case TransactionSortField.dateCreated:
        return "sort-date-created";
      case TransactionSortField.dateModified:
        return "sort-date-modified";
      case TransactionSortField.amount:
        return "sort-amount";
      case TransactionSortField.title:
        return "sort-title";
    }
  }

  /// The direction a field starts in when it is picked: dates newest first,
  /// amounts largest first and titles from A to Z.
  bool get startsDescending => this != TransactionSortField.title;
}

/// The order of the Transactions page: a field and a direction.
class TransactionSort {
  const TransactionSort(this.field, {required this.descending});

  final TransactionSortField field;
  final bool descending;

  /// Date created, newest first: the order of every other list.
  static const TransactionSort defaultSort =
      TransactionSort(TransactionSortField.dateCreated, descending: true);

  /// The settings key that stores the Transactions page's sort.
  static const String settingsKey = "transactionsListPageSort";

  /// The settings key that stores the sort of the budget pages' lists. One
  /// value serves every budget.
  static const String budgetPagesSettingsKey = "budgetTransactionsSort";

  /// Returns the settings value, for example "amount:desc".
  String encode() => field.name + ":" + (descending ? "desc" : "asc");

  /// Reads a value written by [encode]. Returns [defaultSort] for null and for
  /// any value it does not recognise.
  static TransactionSort decode(Object? value) {
    if (value is! String) return defaultSort;
    List<String> parts = value.split(":");
    if (parts.length != 2) return defaultSort;
    TransactionSortField? field;
    for (TransactionSortField candidate in TransactionSortField.values) {
      if (candidate.name == parts[0]) field = candidate;
    }
    if (field == null) return defaultSort;
    if (parts[1] == "desc") return TransactionSort(field, descending: true);
    if (parts[1] == "asc") return TransactionSort(field, descending: false);
    return defaultSort;
  }

  /// Reads the Transactions page's sort from [settings], which defaults to
  /// [appStateSettings].
  static TransactionSort ofTransactionsListPage(
      [Map<String, dynamic>? settings]) {
    return decode((settings ?? appStateSettings)[settingsKey]);
  }

  /// Reads the budget pages' sort from [settings], which defaults to
  /// [appStateSettings].
  static TransactionSort ofBudgetPages([Map<String, dynamic>? settings]) {
    return decode((settings ?? appStateSettings)[budgetPagesSettingsKey]);
  }

  /// True when the list keeps its day groups and date banners. Only date
  /// created order groups by day; the other fields draw one flat list.
  bool get groupsByDay => field == TransactionSortField.dateCreated;

  /// True for date created, newest first, the only order that collapses
  /// future transactions under a header at the top.
  bool get newestFirst => groupsByDay && descending;

  /// Returns the sort after a tap on the row of [tapped]. A tap on the
  /// selected field flips the direction; any other field starts in its own
  /// direction.
  TransactionSort afterTap(TransactionSortField tapped) {
    if (tapped == field) return TransactionSort(field, descending: !descending);
    return TransactionSort(tapped, descending: tapped.startsDescending);
  }

  @override
  bool operator ==(Object other) =>
      other is TransactionSort &&
      other.field == field &&
      other.descending == descending;

  @override
  int get hashCode => Object.hash(field, descending);

  @override
  String toString() => encode();
}
