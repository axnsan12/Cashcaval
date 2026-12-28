import 'package:budget/widgets/util/keptRows.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("a row stays while its data has the same value", () {
    KeptRows rows = KeptRows();
    int built = 0;
    Widget row(String key, Object from) => rows.row(key, from, () => SizedBox(width: (built++).toDouble()));

    Widget first = row("a", ("bread", 4.5));
    expect(row("a", ("bread", 4.5)), same(first));
    expect(row("b", ("bread", 4.5)), isNot(same(first)));
    expect(built, 2);
    expect(row("a", ("bread", 5.0)), isNot(same(first)));
    expect(built, 3);
  });

  test("rows that left the list and rows after a rebuild from above are built again", () {
    KeptRows rows = KeptRows();
    int built = 0;
    Widget row(String key) => rows.row(key, 1, () => SizedBox(width: (built++).toDouble()));

    Widget a = row("a");
    Widget b = row("b");
    rows.keepOnly(["b", "c"]);
    expect(row("b"), same(b));
    expect(row("a"), isNot(same(a)));
    rows.clear();
    expect(row("b"), isNot(same(b)));
  });

  test("a new day builds the rows again", () {
    DateTime now = DateTime(2026, 12, 31, 23, 50);
    KeptRows rows = KeptRows(now: () => now);
    int built = 0;
    Widget row() => rows.row("a", 1, () => SizedBox(width: (built++).toDouble()));

    Widget first = row();
    now = DateTime(2026, 12, 31, 23, 59);
    expect(row(), same(first));
    now = DateTime(2027, 1, 1, 0, 1);
    expect(row(), isNot(same(first)));
  });
}
