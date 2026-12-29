import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/hashtags.dart' show labelKey;
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/itemPickerSheet.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionPicker.dart' show PickerFooter;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the user chose for several transactions: the labels to add, some of which may not be in the database yet, and the
// ones to take off.
class BulkLabels {
  const BulkLabels({required this.add, required this.remove});
  final List<Label> add;
  final List<Label> remove;
}

// The labels of one kind while the user chooses among them.
class BulkLabelsChoice extends ChangeNotifier {
  BulkLabelsChoice({
    required this.kind,
    required List<Label> labels,
    required this.counts,
    required this.count,
    this.receipts = const {},
  }) : _labels = [...labels];

  final LabelKind kind;
  // How many of the transactions have each label.
  final Map<String, int> counts;
  // The number of transactions.
  final int count;
  // The receipts that lose a label as a whole, although only some of their items are selected.
  final Map<String, ({int receipts, int items})> receipts;
  final List<Label> _labels;
  // On all transactions or on none. A label without an entry stays as it is.
  final Map<String, bool> _chosen = {};

  List<Label> get labels => List.unmodifiable(_labels);
  bool get isEmpty => _chosen.isEmpty;

  int _countOf(Label label) => counts[label.pk] ?? 0;
  bool isOnAll(Label label) => _chosen[label.pk] ?? _countOf(label) == count;
  bool isPartly(Label label) =>
      _chosen[label.pk] == null && _countOf(label) > 0 && _countOf(label) < count;

  // How many transactions have the label once the choice is applied.
  int countAfter(Label label) => switch (_chosen[label.pk]) {
    true => count,
    false => 0,
    null => _countOf(label),
  };

  // Goes from a dash to all, to none, and back to the dash. Without a dash, a tap goes between all and none.
  void toggle(Label label) {
    int before = _countOf(label);
    bool? now = _chosen[label.pk];
    if (now == null) {
      _chosen[label.pk] = before < count;
    } else if (now && before > 0) {
      _chosen[label.pk] = false;
    } else {
      _chosen.remove(label.pk);
    }
    notifyListeners();
  }

  // Adds a label that the user made here, for all transactions.
  void make(String name) {
    if (_labels.any((label) => labelKey(label.name) == labelKey(name))) return;
    Label label = labelSpecOf(kind).store.draft(name);
    _labels.add(label);
    _chosen[label.pk] = true;
    notifyListeners();
  }

  // One line for each label that comes off whole receipts.
  List<String> get notices => [
    for (Label label in _labels)
      if (_chosen[label.pk] == false)
        if (receipts[label.pk] case (receipts: int receipts, items: int items))
          (receipts == 1 ? "label-off-whole-receipt" : "label-off-whole-receipts").tr(
            args: [labelSpecOf(kind).sigil + label.name, if (receipts > 1) receipts.toString(), items.toString()],
          ),
  ];

  BulkLabels get chosen => BulkLabels(
    add: [for (Label label in _labels) if (_chosen[label.pk] == true) label],
    remove: [for (Label label in _labels) if (_chosen[label.pk] == false) label],
  );
}

// Opens the tags or the people of `count` transactions (docs/features/tags-and-people.md §4.9, TP-52). A row's box is
// ticked when all of them have the label, and has a dash when some do. Nothing is written: the button returns the choice.
Future<BulkLabels?> openBulkLabelsSheet(
  BuildContext context, {
  required LabelKind kind,
  required List<Label> labels,
  required Map<String, int> counts,
  required int count,
  Map<String, ({int receipts, int items})> receipts = const {},
}) async {
  // Never disposed, because the sheet still builds with it while it slides out.
  BulkLabelsChoice choice =
      BulkLabelsChoice(kind: kind, labels: labels, counts: counts, count: count, receipts: receipts);
  dynamic result = await openBottomSheet(
    context,
    fullSnap: true,
    popupWithKeyboard: true,
    BulkLabelsSheet(choice: choice),
    footer: (context) => PickerFooter(
      listenable: choice,
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (String notice in choice.notices.take(3))
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 6),
              child: TextFont(
                text: notice,
                fontSize: 13,
                maxLines: 3,
                textAlign: TextAlign.center,
                textColor: getColor(context, "textLight"),
              ),
            ),
          Button(
            key: const ValueKey("bulk-labels-apply"),
            label: count == 1
                ? "apply-to-one-transaction".tr()
                : "apply-to-n-transactions".tr(args: [count.toString()]),
            color: choice.isEmpty ? Colors.grey : null,
            onTap: () {
              if (!choice.isEmpty) popRoute(context, choice.chosen);
            },
          ),
        ],
      ),
    ),
  );
  return result is BulkLabels ? result : null;
}

class BulkLabelsSheet extends StatelessWidget {
  const BulkLabelsSheet({required this.choice, super.key});
  final BulkLabelsChoice choice;

  @override
  Widget build(BuildContext context) {
    LabelKindSpec spec = labelSpecOf(choice.kind);
    return PopupFramework(
      title: spec.titleKey.tr(),
      subtitle: choice.count == 1
          ? "one-transaction-selected".tr()
          : "n-transactions-selected".tr(args: [choice.count.toString()]),
      child: ItemPickerSheet<Label>(
        embedded: true,
        config: () => ItemPickerConfig<Label>(
          title: "",
          items: [
            ...alphabetical([for (Label label in choice.labels) if (!label.archived) label]),
            ...alphabetical([for (Label label in choice.labels) if (label.archived) label]),
          ],
          getLabel: (label) => spec.sigil + label.name,
          getSearchText: (label) => label.name,
          getGroup: labelGroupOf,
          isArchived: (label) => label.archived,
          getSelected: choice.isOnAll,
          getPartly: choice.isPartly,
          onSelect: choice.toggle,
          getEndInfo: (label) {
            int count = choice.countAfter(label);
            return count == 0
                ? null
                : "labels-count-of".tr(args: [count.toString(), choice.count.toString()]);
          },
          onCreate: (text) async => choice.make(nameFromSearch(choice.kind, text)),
          createLabel: (text) =>
              "create-label-named".tr(args: [spec.sigil + nameFromSearch(choice.kind, text)]),
          getCreateProblem: (text) => createProblemOf(choice.kind, text, choice.labels),
          listTitle: (choice.kind == LabelKind.tag ? "all-tags" : "all-people").tr(),
          showsSelection: false,
        ),
      ),
    );
  }
}

// How many of the transactions `transactionPks` have each tag or person.
Future<Map<String, int>> countLabelsOf(LabelKind kind, List<String> transactionPks) async {
  Map<String, int> counts = {};
  for (List<String> pks
      in (await labelSpecOf(kind).store.pksOfTransactions(transactionPks)).values) {
    for (String pk in pks) {
      counts[pk] = (counts[pk] ?? 0) + 1;
    }
  }
  return counts;
}

// Writes what the user chose in the sheet into the notes.
Future<LabelsChange> applyBulkLabels(
  LabelKind kind,
  List<String> transactionPks,
  BulkLabels labels,
) => database.transaction(() async {
  LabelNames names = await LabelNames.load(database);
  List<Label> add = [
    for (Label label in labels.add)
      storedLabel(names, label) ?? await insertLabel(database, kind, label),
  ];
  return changeLabelsOf(
    database,
    transactionPks,
    add: [for (Label label in add) (kind, label)],
    remove: [for (Label label in labels.remove) (kind, label)],
  );
});
