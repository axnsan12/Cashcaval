import 'package:budget/database/tables.dart';
import 'package:budget/pages/editLabelsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The page of the tags: `EditLabelsPage` for tags.
class EditTagsPage extends StatelessWidget {
  const EditTagsPage({super.key});

  @override
  Widget build(BuildContext context) =>
      const EditLabelsPage(kind: LabelKind.tag);
}

// Opens the tag editor for a new tag, or for the given one. Returns the saved tag's name.
Future<String?> openEditTagPopup(BuildContext context, {Tag? tag}) async {
  Label? saved = await openEditLabelPopup(
    context,
    LabelKind.tag,
    label: tag == null ? null : TagLabel(tag),
  );
  return saved?.name;
}

// Chips to pick the tags of a transaction, with a button that creates a new tag and selects it.
class TagPicker extends StatelessWidget {
  const TagPicker({
    required this.selectedTagPks,
    required this.onChanged,
    super.key,
  });
  final List<String> selectedTagPks;
  final Function(List<String> tagPks) onChanged;

  @override
  Widget build(BuildContext context) {
    AllTags allTags = Provider.of<AllTags>(context);
    return SelectChips(
      allowMultipleSelected: true,
      items: allTags.activeWith(selectedTagPks),
      getLabel: (Tag tag) => "#" + tag.name,
      getSelected: (Tag tag) => selectedTagPks.contains(tag.tagPk),
      onSelected: (Tag tag) {
        onChanged(selectedTagPks.contains(tag.tagPk)
            ? (List.of(selectedTagPks)..remove(tag.tagPk))
            : [...selectedTagPks, tag.tagPk]);
      },
      onLongPress: (Tag tag) => openEditTagPopup(context, tag: tag),
      extraWidgetAfter: SelectChipsAddButtonExtraWidget(
        openPage: null,
        iconData: appStateSettings["outlinedIcons"]
            ? Icons.new_label_outlined
            : Icons.new_label_rounded,
        onTap: () async {
          String? name = await openEditTagPopup(context);
          if (name == null) return;
          List<Tag> tags = await database.watchAllTags().first;
          Tag? created = tags.where((tag) => tag.name == name).lastOrNull;
          if (created != null && !selectedTagPks.contains(created.tagPk)) {
            onChanged([...selectedTagPks, created.tagPk]);
          }
        },
      ),
    );
  }
}
