import 'package:budget/pages/editLabelsPage.dart';
import 'package:budget/struct/labels.dart';
import 'package:flutter/material.dart';

// The page of the tags: `EditLabelsPage` for tags.
class EditTagsPage extends StatelessWidget {
  const EditTagsPage({super.key});

  @override
  Widget build(BuildContext context) => const EditLabelsPage(kind: LabelKind.tag);
}
