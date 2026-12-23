import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/selectCategory.dart';
import 'package:flutter_test/flutter_test.dart';

/// Finds a category in the picker that is open.
Finder categoryInPicker(String categoryPk) => find.descendant(
      of: find.byType(SelectCategory),
      matching: find.byWidgetPredicate(
          (w) => w is CategoryIcon && w.categoryPk == categoryPk),
    );
