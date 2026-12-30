import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkedEdits.dart' show EditedMain;
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/transactionItems.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:budget/widgets/transactionItems/itemsBox.dart';
import 'package:flutter/material.dart';

// The box of the items on the add and edit page, with the categories, budgets, goals and transactions that its rows name.
class TransactionItemsSection extends StatefulWidget {
  const TransactionItemsSection({
    required this.items,
    required this.noteLabels,
    required this.onEdit,
    required this.onPickRestCategory,
    required this.onScan,
    required this.onCategoriesDeleted,
    this.photosToAttach = 0,
    this.linkedTo,
    this.backByItem,
    super.key,
  });
  final TransactionItems items;
  // The main transaction whose page opened this one. It may not be saved yet.
  final EditedMain? linkedTo;
  final Map<String, MoneyBack>? backByItem;
  final NoteLabels noteLabels;
  final void Function(int? index) onEdit;
  final void Function(TransactionCategory? current) onPickRestCategory;
  final VoidCallback? onScan;
  // Called when a main category is deleted while the box shows, with the keys of the ones that are left.
  final void Function(Set<String> mains) onCategoriesDeleted;
  final int photosToAttach;

  @override
  State<TransactionItemsSection> createState() => _TransactionItemsSectionState();
}

class _TransactionItemsSectionState extends State<TransactionItemsSection> {
  Map<String, TransactionCategory> categories = {};
  Map<String, Budget> budgets = {};
  Map<String, Objective> goals = {};
  // The main transactions of the linked items, by key. A key without one is being read, or its transaction is gone.
  Map<String, Transaction?> linkTargets = {};
  late final List<StreamSubscription<Object?>> subscriptions;

  @override
  void initState() {
    super.initState();
    subscriptions = [
      database.watchAllCategories().listen((all) {
        Iterable<String> before = categories.keys;
        setState(() => categories = {for (TransactionCategory c in all) c.categoryPk: c});
        if (!before.every(categories.containsKey)) {
          widget.onCategoriesDeleted(categories.keys.toSet());
        }
      }),
      database.watchAllAddableBudgets().listen((all) => setState(() {
            budgets = {for (Budget b in all) b.budgetPk: b};
          })),
      database.watchAllObjectives(objectiveType: ObjectiveType.goal).listen((all) => setState(() {
            goals = {for (Objective o in all) o.objectivePk: o};
          })),
    ];
  }

  @override
  void dispose() {
    for (StreamSubscription<Object?> subscription in subscriptions) {
      subscription.cancel();
    }
    super.dispose();
  }

  Future<void> loadLinkTargets() async {
    List<String> missing = [
      for (String key in {
        for (CompositeItemDraft item in widget.items.draft.items) ?item.mainKey,
        ?widget.items.openLink?.key,
      })
        if (!linkTargets.containsKey(key)) key
    ];
    if (missing.isEmpty) return;
    for (String key in missing) {
      linkTargets[key] = widget.linkedTo?.at(key);
    }
    Map<String, Transaction> found = await mainTransactions(database, missing);
    if (mounted && found.isNotEmpty) setState(() => linkTargets.addAll(found));
  }

  @override
  Widget build(BuildContext context) {
    loadLinkTargets();
    return TransactionItemsBox(
      items: widget.items,
      categories: categories,
      budgets: budgets,
      goals: goals,
      onEdit: widget.onEdit,
      onPickRestCategory: widget.onPickRestCategory,
      onScan: widget.onScan,
      linkTargets: {
        for (MapEntry<String, Transaction?> e in linkTargets.entries)
          if (e.value != null) e.key: e.value!
      },
      backByItem: widget.backByItem,
      unsavedLabels: unsavedLabelsOf(widget.noteLabels),
      photosToAttach: widget.photosToAttach,
    );
  }
}

// The labels made on a page, which the lists of all tags and people lack until the transaction is saved.
List<Label> unsavedLabelsOf(NoteLabels labels) => [
      for (LabelKind kind in LabelKind.values)
        for (Label label in labels.unsaved.of(kind))
          if (labels.isUnsaved(kind, label.pk)) label,
    ];
