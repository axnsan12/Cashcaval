import 'package:flutter/material.dart' show DateUtils;
import 'package:flutter/widgets.dart';

/// Keeps the rows of a list from one write to the next.
///
/// A write gives a list all of its data again. A row whose data stayed the same gets the widget it had, and Flutter then
/// leaves the row alone, instead of building all rows that show.
///
/// Belongs to the state that listens to the data. Its `build` calls [clear], because a rebuild from above can come from a
/// changed setting that the rows read by themselves. The builder of the stream inside it takes its rows from [row].
class KeptRows {
  KeptRows({DateTime Function() now = DateTime.now}) : _now = now;

  final DateTime Function() _now;
  final Map<Object, (Object, Widget)> _rows = {};
  DateTime? _day;

  /// Returns the row [key] as it was built last when it was built from the same data, and else builds it. [from] holds
  /// everything that [build] uses and that can change with the data. A record compares its fields by their value.
  Widget row(Object key, Object from, Widget Function() build) {
    // Rows compare their dates with today, such as to leave out the year.
    DateTime day = DateUtils.dateOnly(_now());
    if (day != _day) clear();
    _day = day;
    (Object, Widget)? kept = _rows[key];
    if (kept != null && kept.$1 == from) return kept.$2;
    Widget row = build();
    _rows[key] = (from, row);
    return row;
  }

  void clear() => _rows.clear();

  /// Forgets the rows that aren't in the list any more.
  void keepOnly(Iterable<Object> keys) {
    if (_rows.isEmpty) return;
    Set<Object> listed = keys.toSet();
    _rows.removeWhere((key, _) => !listed.contains(key));
  }
}
