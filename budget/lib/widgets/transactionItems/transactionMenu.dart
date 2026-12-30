import 'package:budget/database/tables.dart' show TransactionLinkType;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/linkPickerSheet.dart' show linkTypeIcon;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The ⋮ menu of the edit page (docs/features/transaction-editor.md §3.1). An action that doesn't apply is null, and its
// entry is missing. Without any, there is no menu.
class TransactionMenu extends StatelessWidget {
  const TransactionMenu({
    this.onSplit,
    this.onUndoSplit,
    this.onMerge,
    this.onRefundItems,
    this.onAddRefund,
    this.onAddFee,
    this.onDuplicate,
    this.onDuplicateNow,
    super.key,
  });
  final VoidCallback? onSplit;
  final VoidCallback? onUndoSplit;
  final VoidCallback? onMerge;
  final VoidCallback? onRefundItems;
  final VoidCallback? onAddRefund;
  final VoidCallback? onAddFee;
  final VoidCallback? onDuplicate;
  // Gives the copy the current time, on a long press.
  final VoidCallback? onDuplicateNow;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    List<DropdownItemMenu> entries = [
      if (onSplit != null)
        DropdownItemMenu(
          id: "split-into-items",
          label: "split-into-items".tr(),
          icon: outlined ? Icons.call_split_outlined : Icons.call_split_rounded,
          action: onSplit!,
        ),
      if (onUndoSplit != null)
        DropdownItemMenu(
          id: "undo-split",
          label: "undo-split".tr(),
          icon: outlined ? Icons.merge_outlined : Icons.merge_rounded,
          action: onUndoSplit!,
        ),
      if (onMerge != null)
        DropdownItemMenu(
          id: "merge-items",
          label: "merge-items".tr(),
          icon: outlined ? Icons.merge_outlined : Icons.merge_rounded,
          action: onMerge!,
        ),
      if (onRefundItems != null)
        DropdownItemMenu(
          id: "refund-items",
          label: "refund-items".tr(),
          icon: outlined ? Icons.undo_outlined : Icons.undo_rounded,
          action: onRefundItems!,
        ),
      if (onAddRefund != null)
        DropdownItemMenu(
          id: "add-refund",
          label: "add-refund".tr(),
          icon: outlined ? Icons.undo_outlined : Icons.undo_rounded,
          action: onAddRefund!,
        ),
      if (onAddFee != null)
        DropdownItemMenu(
          id: "add-fee",
          label: "add-fee".tr(),
          icon: linkTypeIcon(TransactionLinkType.fee),
          action: onAddFee!,
        ),
      if (onDuplicate != null)
        DropdownItemMenu(
          id: "duplicate-and-edit",
          label: "duplicate-and-edit".tr(),
          icon: outlined ? Icons.file_copy_outlined : Icons.file_copy_rounded,
          action: onDuplicate!,
          actionOnLongPress: onDuplicateNow,
        ),
    ];
    if (entries.isEmpty) return const SizedBox.shrink();
    return CustomPopupMenuButton(
      showButtons: false,
      keepOutFirst: false,
      showSingleItemInMenu: true,
      items: entries,
    );
  }
}
