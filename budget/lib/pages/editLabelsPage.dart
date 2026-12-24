import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addCategoryPage.dart' show IconPreview;
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/editRowEntry.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectCategoryImage.dart';
import 'package:budget/widgets/selectColor.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

enum LabelSort { order, name, used }

// The page of one kind of label, tags or people: a search field, a count, one row per label with the number of
// transactions that use it, and a menu. `extraMenuItems` adds the entries that only one kind has.
class EditLabelsPage extends StatefulWidget {
  const EditLabelsPage({
    required this.kind,
    this.extraMenuItems,
    super.key,
  });
  final LabelKind kind;
  final List<DropdownItemMenu> Function(BuildContext context)? extraMenuItems;

  @override
  State<EditLabelsPage> createState() => _EditLabelsPageState();
}

class _EditLabelsPageState extends State<EditLabelsPage> {
  late final LabelKindSpec spec = labelSpecOf(widget.kind);
  List<Label>? labels;
  Map<String, int> usage = {};
  StreamSubscription<List<Label>>? subscription;
  String query = "";
  bool hideArchived = false;
  LabelSort sort = LabelSort.order;

  @override
  void initState() {
    super.initState();
    subscription = spec.store.watchAll().listen((all) async {
      Map<String, int> counts = await spec.store.usageCounts();
      if (!mounted) return;
      setState(() {
        labels = all;
        usage = counts;
      });
    });
  }

  @override
  void dispose() {
    subscription?.cancel();
    super.dispose();
  }

  List<Label> shown() {
    List<Label> all = [
      for (Label label in labels ?? const <Label>[])
        if (!(hideArchived && label.archived)) label,
    ];
    if (sort == LabelSort.name) {
      all.sort((a, b) => foldKey(a.name).compareTo(foldKey(b.name)));
    } else if (sort == LabelSort.used) {
      // Equal counts keep the order of the list.
      all.sort((a, b) => (usage[b.pk] ?? 0).compareTo(usage[a.pk] ?? 0));
    }
    if (query.trim().isEmpty) return all;
    return [
      for (SearchHit<Label> hit
          in searchItems<Label>(all, query, (label) => label.name))
        if (hit.score > 0) hit.item,
    ];
  }

  String countText() {
    int total = labels?.length ?? 0;
    int archived = labels?.where((label) => label.archived).length ?? 0;
    bool tags = widget.kind == LabelKind.tag;
    if (query.trim().isNotEmpty) {
      return "labels-count-of".tr(args: [shown().length.toString(), total.toString()]);
    }
    if (archived == 0) {
      return (tags ? "labels-count-tags" : "labels-count-people")
          .tr(args: [total.toString()]);
    }
    return (tags ? "labels-count-tags-archived" : "labels-count-people-archived")
        .tr(args: [total.toString(), archived.toString()]);
  }

  @override
  Widget build(BuildContext context) {
    List<Label> rows = shown();
    bool tags = widget.kind == LabelKind.tag;
    return PageFramework(
      dragDownToDismiss: true,
      title: spec.titleKey.tr(),
      actions: [
        CustomPopupMenuButton(
          showButtons: false,
          keepOutFirst: false,
          items: [
            DropdownItemMenu(
              id: "add",
              label: spec.addKey.tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.add_outlined
                  : Icons.add_rounded,
              action: () => openEditLabelPopup(context, widget.kind),
            ),
            ...?widget.extraMenuItems?.call(context),
            DropdownItemMenu(
              id: "hide-archived",
              label: (hideArchived ? "labels-show-archived" : "labels-hide-archived").tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.archive_outlined
                  : Icons.archive_rounded,
              action: () => setState(() => hideArchived = !hideArchived),
            ),
            for ((LabelSort, String) option in [
              (LabelSort.order, "labels-sort-order"),
              (LabelSort.name, "labels-sort-name"),
              (LabelSort.used, "labels-sort-used"),
            ])
              DropdownItemMenu(
                id: "sort-" + option.$1.name,
                label: option.$2.tr(),
                icon: appStateSettings["outlinedIcons"]
                    ? Icons.sort_outlined
                    : Icons.sort_rounded,
                selected: sort == option.$1,
                action: () => setState(() => sort = option.$1),
              ),
          ],
        ),
      ],
      floatingActionButton: AnimateFABDelayed(
        fab: AddFAB(
          tooltip: spec.addKey.tr(),
          onTap: () => openEditLabelPopup(context, widget.kind),
        ),
      ),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsetsDirectional.only(top: 4, bottom: 4),
            child: TextInput(
              key: const ValueKey("labels-search"),
              labelText: (tags ? "search-tags" : "search-people").tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.search_outlined
                  : Icons.search_rounded,
              onChanged: (text) => setState(() => query = text),
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 20),
            ),
          ),
        ),
        if (labels != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: 28, vertical: 6),
              child: TextFont(
                key: const ValueKey("labels-count"),
                text: countText(),
                fontSize: 13,
                textColor: getColor(context, "textLight"),
              ),
            ),
          ),
        if (labels != null && labels!.isEmpty)
          SliverToBoxAdapter(
            child: NoResults(message: spec.noneFoundKey.tr()),
          )
        else if (labels != null && rows.isEmpty)
          SliverToBoxAdapter(
            child: NoResults(
              message: spec.noneFoundKey.tr(),
              noSearchResultsVariation: true,
            ),
          )
        else
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                Label label = rows[index];
                return EditRowEntry(
                  key: ValueKey(label.pk),
                  index: index,
                  canReorder: false,
                  hideReorder: true,
                  currentReorder: false,
                  archived: label.archived,
                  onToggleArchived: () => spec.store.update(
                      label, LabelChanges(archived: !label.archived)),
                  opacity: label.archived ? 0.5 : 1,
                  onTap: () => openEditLabelPopup(context, widget.kind, label: label),
                  openPage: const SizedBox.shrink(),
                  padding: const EdgeInsetsDirectional.symmetric(
                      vertical: 7, horizontal: 15),
                  content: Padding(
                    // Gives the row room above and below the name.
                    padding: const EdgeInsetsDirectional.symmetric(vertical: 9),
                    child: Row(
                      children: [
                        // Keeps the sigil off the rounded edge of the row.
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFont(
                            text: spec.sigil + label.name,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextFont(
                          text: (usage[label.pk] ?? 0).toString(),
                          fontSize: 14,
                          textColor: getColor(context, "textLight"),
                        ),
                      ],
                    ),
                  ),
                  onDelete: () async {
                    return (await deleteLabelPopup(context, widget.kind, label,
                            usage[label.pk] ?? 0)) ==
                        DeletePopupAction.Delete;
                  },
                );
              },
              childCount: rows.length,
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 85)),
      ],
    );
  }
}

// Asks before deleting a label, and says how many transactions lose it.
Future<DeletePopupAction?> deleteLabelPopup(
  BuildContext context,
  LabelKind kind,
  Label label,
  int usageCount,
) async {
  LabelKindSpec spec = labelSpecOf(kind);
  DeletePopupAction? action = await openDeletePopup(
    context,
    title: spec.deleteQuestionKey.tr(),
    subtitle: spec.sigil + label.name,
    description: labelDeleteEffect(kind, usageCount),
  );
  if (action == DeletePopupAction.Delete) {
    await spec.store.delete(label.pk);
  }
  return action;
}

// What deleting a label that `usageCount` saved transactions use does to them.
String labelDeleteEffect(LabelKind kind, int usageCount) {
  bool tag = kind == LabelKind.tag;
  if (usageCount == 0) {
    return (tag ? "label-delete-unused-tag" : "label-delete-unused-person").tr();
  }
  if (usageCount == 1) {
    return (tag ? "label-delete-usage-tag-one" : "label-delete-usage-person-one").tr();
  }
  return (tag ? "label-delete-usage-tags" : "label-delete-usage-people")
      .tr(args: [usageCount.toString()]);
}

// Opens the editor of a label, or of a new one. Returns the saved label, or null when the user closed
// the editor or deleted the label. From a transaction page, `page`, a new label and an unsaved one are
// returned without being written.
Future<Label?> openEditLabelPopup(
  BuildContext context,
  LabelKind kind, {
  Label? label,
  String? initialName,
  NoteLabels? page,
}) async {
  return await openBottomSheet(
    context,
    popupWithKeyboard: true,
    EditLabelPopup(
      kind: kind,
      label: label,
      initialName: initialName,
      page: page,
    ),
  ) as Label?;
}

// The editor of a label: name, colour, icon or emoji, and how many transactions use it. It refuses a name that
// does not start with a letter or a number and a name that another label of the kind has, ignoring case.
class EditLabelPopup extends StatefulWidget {
  const EditLabelPopup({
    required this.kind,
    this.label,
    this.initialName,
    this.page,
    super.key,
  });
  final LabelKind kind;
  final Label? label;
  final String? initialName;
  // The tags and people of the transaction that the editor was opened from. There, a label can only be
  // deleted while no saved transaction uses it.
  final NoteLabels? page;

  @override
  State<EditLabelPopup> createState() => _EditLabelPopupState();
}

class _EditLabelPopupState extends State<EditLabelPopup> {
  late final LabelKindSpec spec = labelSpecOf(widget.kind);
  late String name = widget.label?.name ?? widget.initialName ?? "";
  late Color? colour =
      widget.label?.colour == null ? null : HexColor(widget.label!.colour);
  late String? iconName = widget.label?.iconName;
  late String? emojiIconName = widget.label?.emojiIconName;
  late List<Label> others = widget.page?.labelsOf(widget.kind) ?? [];
  // Null until the transactions are counted.
  int? usageCount;
  bool submitted = false;

  // Whether the label is only on the transaction page, or will be once it is added.
  late final bool unsaved = widget.page != null &&
      (widget.label == null ||
          widget.page!.isUnsaved(widget.kind, widget.label!.pk));

  bool get canDelete =>
      widget.label != null &&
      (unsaved || usageCount != null && (widget.page == null || usageCount == 0));

  @override
  void initState() {
    super.initState();
    () async {
      List<Label> all = await spec.store.getAll();
      Map<String, int> counts = await spec.store.usageCounts();
      if (!mounted) return;
      setState(() {
        others = [
          ...all,
          ...?widget.page?.unsaved.of(widget.kind),
        ];
        usageCount = counts[widget.label?.pk] ?? 0;
      });
    }();
  }

  LabelNameProblem? get problem => labelNameProblem(
        name,
        others,
        exceptPk: widget.label?.pk,
        nameChanged: widget.label == null || name.trim() != widget.label!.name,
      );

  String? get problemText {
    // An empty name shows no message until the user tries to save.
    if (problem == null || (problem == LabelNameProblem.empty && !submitted)) {
      return null;
    }
    switch (problem!) {
      case LabelNameProblem.empty:
        return null;
      case LabelNameProblem.startsWithSymbol:
        return "label-name-needs-letter".tr();
      case LabelNameProblem.duplicate:
        return (widget.kind == LabelKind.tag ? "tag-name-exists" : "person-name-exists").tr();
    }
  }

  Future save() async {
    setState(() => submitted = true);
    if (problem != null) return;
    String trimmed = name.trim();
    LabelChanges changes = LabelChanges(
      name: trimmed,
      colour: colour == null ? null : toHexString(colour),
      clearColour: colour == null,
      iconName: iconName ?? (emojiIconName == null ? "" : null),
      emojiIconName: emojiIconName,
    );
    if (unsaved) {
      popRoute(
        context,
        spec.store.changed(widget.label ?? spec.store.draft(trimmed), changes),
      );
      return;
    }
    String pk;
    if (widget.label == null) {
      Label created = await spec.store.create(trimmed);
      pk = created.pk;
      await spec.store.update(created, changes);
    } else {
      pk = widget.label!.pk;
      await spec.store.update(widget.label!, changes);
    }
    Label saved = (await spec.store.getAll()).firstWhere((l) => l.pk == pk);
    if (!mounted) return;
    popRoute(context, saved);
  }

  // Deletes the label. An unsaved one leaves the page without a question, because nothing was created.
  Future<void> deleteLabel() async {
    Label label = widget.label!;
    if (!unsaved) {
      int count = (await spec.store.usageCounts())[label.pk] ?? 0;
      if (!mounted) return;
      setState(() => usageCount = count);
      if (!canDelete) return;
      DeletePopupAction? action =
          await deleteLabelPopup(context, widget.kind, label, count);
      if (action != DeletePopupAction.Delete || !mounted) return;
    }
    widget.page?.removeLabel(widget.kind, label.pk);
    popRoute(context);
  }

  // The lines about where the label is used, and why it can't be deleted here.
  String? get usageText {
    if (unsaved) return "label-created-on-save".tr();
    int count = usageCount ?? 0;
    if (widget.label == null || count == 0) return null;
    String used = (count == 1 ? "label-used-by-one" : "label-used-by")
        .tr(args: [count.toString()]);
    if (widget.page == null) return used;
    return used +
        "\n" +
        (widget.kind == LabelKind.tag
                ? "label-delete-on-tags-page"
                : "label-delete-on-people-page")
            .tr();
  }

  void pickIcon() {
    openBottomSheet(
      context,
      PopupFramework(
        title: "select-icon".tr(),
        child: SelectCategoryImage(
          setSelectedImage: (String? image) => setState(() {
            iconName = (image ?? "").replaceFirst("assets/categories/", "");
            emojiIconName = null;
          }),
          setSelectedEmoji: (String? emoji) => setState(() {
            emojiIconName = emoji;
            iconName = null;
          }),
          selectedImage: iconName == null ? null : "assets/categories/" + iconName!,
          setSelectedTitle: (_) {},
        ),
      ),
      showScrollbar: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    String? error = problemText;
    bool canSave = problem == null;
    return PopupFramework(
      title: widget.label == null ? spec.addKey.tr() : spec.editKey.tr(),
      titleAction: canDelete
          ? PopupTitleButton(
              key: const ValueKey("label-delete"),
              iconData: appStateSettings["outlinedIcons"]
                  ? Icons.delete_outlined
                  : Icons.delete_rounded,
              tooltip: "delete".tr(),
              onPressed: deleteLabel,
            )
          : null,
      child: Column(
        children: [
          TextInput(
            key: const ValueKey("label-name"),
            labelText: spec.namePlaceholderKey.tr(),
            bubbly: false,
            initialValue: name,
            autoFocus: true,
            onChanged: (text) => setState(() => name = text),
            onSubmitted: (_) => save(),
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 7),
            fontSize: 23,
            fontWeight: FontWeight.bold,
            topContentPadding: 0,
          ),
          if (error != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 7, vertical: 4),
                child: TextFont(
                  key: const ValueKey("label-name-error"),
                  text: error,
                  fontSize: 13,
                  textColor: Theme.of(context).colorScheme.error,
                  maxLines: 2,
                ),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              GestureDetector(
                key: const ValueKey("label-icon"),
                behavior: HitTestBehavior.opaque,
                onTap: pickIcon,
                child: IconPreview(
                  selectedImage: iconName,
                  selectedEmoji: emojiIconName,
                  selectedColor: colour,
                  smallPreview: true,
                ),
              ),
              Expanded(
                child: SizedBox(
                  height: 65,
                  child: SelectColor(
                    horizontalList: true,
                    selectedColor: colour,
                    setSelectedColor: (Color? color) =>
                        setState(() => colour = color),
                  ),
                ),
              ),
            ],
          ),
          if (usageText != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 8),
              child: TextFont(
                key: const ValueKey("label-usage"),
                text: usageText!,
                textAlign: TextAlign.center,
                maxLines: 5,
                fontSize: 13,
                textColor: getColor(context, "textLight"),
              ),
            ),
          const SizedBox(height: 4),
          Button(
            label: widget.label == null ? spec.addKey.tr() : "save-changes".tr(),
            width: MediaQuery.sizeOf(context).width,
            onTap: save,
            color: canSave ? null : Colors.grey,
          ),
        ],
      ),
    );
  }
}
