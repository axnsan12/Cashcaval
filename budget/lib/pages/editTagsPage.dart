import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/editRowEntry.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Lists the tags with an archive toggle, rename on tap and delete.
class EditTagsPage extends StatelessWidget {
  const EditTagsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      dragDownToDismiss: true,
      title: "tags".tr(),
      floatingActionButton: AnimateFABDelayed(
        fab: AddFAB(
          tooltip: "add-tag".tr(),
          onTap: () => openEditTagPopup(context),
        ),
      ),
      slivers: [
        StreamBuilder<List<Tag>>(
          stream: database.watchAllTags(),
          builder: (context, snapshot) {
            List<Tag> tags = snapshot.data ?? [];
            if (snapshot.hasData && tags.isEmpty) {
              return SliverToBoxAdapter(
                child: NoResults(message: "no-tags-found".tr()),
              );
            }
            return SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  Tag tag = tags[index];
                  return EditRowEntry(
                    key: ValueKey(tag.tagPk),
                    index: index,
                    canReorder: false,
                    hideReorder: true,
                    currentReorder: false,
                    archived: tag.archived,
                    onToggleArchived: () => database.createOrUpdateTag(
                        tag.copyWith(archived: !tag.archived)),
                    opacity: tag.archived ? 0.5 : 1,
                    onTap: () => openEditTagPopup(context, tag: tag),
                    openPage: SizedBox.shrink(),
                    padding: EdgeInsetsDirectional.symmetric(
                        vertical: 7, horizontal: 15),
                    content: TextFont(
                      text: "#" + tag.name,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                    onDelete: () async {
                      return (await deleteTagPopup(context, tag)) ==
                          DeletePopupAction.Delete;
                    },
                  );
                },
                childCount: tags.length,
              ),
            );
          },
        ),
        SliverToBoxAdapter(child: SizedBox(height: 85)),
      ],
    );
  }
}

Future<DeletePopupAction?> deleteTagPopup(BuildContext context, Tag tag) async {
  DeletePopupAction? action = await openDeletePopup(
    context,
    title: "delete-tag-question".tr(),
    subtitle: "#" + tag.name,
  );
  if (action == DeletePopupAction.Delete) {
    await database.deleteTag(tag.tagPk);
  }
  return action;
}

// Opens a popup to name a new tag, or to rename the given one. Returns the saved tag's name.
Future<String?> openEditTagPopup(BuildContext context, {Tag? tag}) async {
  return await openBottomSheet(
    context,
    popupWithKeyboard: true,
    EditTagPopup(tag: tag),
  );
}

class EditTagPopup extends StatefulWidget {
  const EditTagPopup({this.tag, super.key});
  final Tag? tag;

  @override
  State<EditTagPopup> createState() => _EditTagPopupState();
}

class _EditTagPopupState extends State<EditTagPopup> {
  late String name = widget.tag?.name ?? "";

  Future save() async {
    if (name.trim().isEmpty) return;
    await database.createOrUpdateTag(
      insert: widget.tag == null,
      widget.tag?.copyWith(name: name) ??
          Tag(
            tagPk: "-1",
            name: name,
            dateCreated: DateTime.now(),
            order: 0,
            archived: false,
          ),
    );
    popRoute(context, name.trim());
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: widget.tag == null ? "add-tag".tr() : "edit-tag".tr(),
      child: Column(
        children: [
          TextInput(
            labelText: "tag-name-placeholder".tr(),
            bubbly: false,
            initialValue: name,
            autoFocus: true,
            onChanged: (text) => setState(() => name = text),
            onSubmitted: (_) => save(),
            padding: EdgeInsetsDirectional.symmetric(horizontal: 7),
            fontSize: 23,
            fontWeight: FontWeight.bold,
            topContentPadding: 0,
          ),
          SizedBox(height: 12),
          Button(
            label: widget.tag == null ? "add-tag".tr() : "save-changes".tr(),
            width: MediaQuery.sizeOf(context).width,
            onTap: save,
            color: name.trim().isEmpty ? Colors.grey : null,
          ),
        ],
      ),
    );
  }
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
