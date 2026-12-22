import 'package:budget/database/tables.dart';
import 'package:budget/pages/editLabelsPage.dart';
import 'package:budget/pages/tagsFromNotesPage.dart';
import 'package:budget/widgets/dropdownSelect.dart' show DropdownItemMenu;
import 'package:easy_localization/easy_localization.dart';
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
  Widget build(BuildContext context) => EditLabelsPage(
        kind: LabelKind.tag,
        extraMenuItems: (context) => [
          DropdownItemMenu(
            id: "tags-from-notes",
            label: "add-tags-from-notes".tr(),
            icon: appStateSettings["outlinedIcons"]
                ? Icons.notes_outlined
                : Icons.notes_rounded,
            action: () => openTagsFromNotes(context),
          ),
          if (lastTagRun != null)
            DropdownItemMenu(
              id: "undo-tags-from-notes",
              label: "undo-last-run".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.undo_outlined
                  : Icons.undo_rounded,
              action: undoLastTagRun,
            ),
        ],
      );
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
