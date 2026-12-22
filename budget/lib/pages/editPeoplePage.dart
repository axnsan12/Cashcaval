import 'package:budget/pages/editLabelsPage.dart';
import 'package:budget/struct/labels.dart';
import 'package:flutter/material.dart';

// The page of the people: `EditLabelsPage` for people.
class EditPeoplePage extends StatelessWidget {
  const EditPeoplePage({super.key});

  @override
  Widget build(BuildContext context) =>
      const EditLabelsPage(kind: LabelKind.person);
}
