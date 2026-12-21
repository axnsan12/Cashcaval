import 'package:budget/database/tables.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('archived items stay out of pickers unless already selected', () {
    List<(String, bool)> items = [("a", false), ("b", true), ("c", true)];
    List<(String, bool)> offered = activeOrSelected(items,
        isArchived: (item) => item.$2, isSelected: (item) => item.$1 == "c");
    expect(offered.map((item) => item.$1), ["a", "c"]);
  });
}
