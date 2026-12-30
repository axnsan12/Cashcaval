import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart' show MainAndSubcategory, selectCategorySequence;
import 'package:budget/pages/external/externalWidgets.dart' show externalIcon;
import 'package:budget/pages/renameRules/renameRuleLabels.dart';
import 'package:budget/pages/renameRules/renameRuleWidgets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/itemRenameRules.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The item rename rules (RR-13): the user's own names for the lines of scanned receipts. The review of a scan makes
// them, so the page has no Add button.
class ItemRenameRulesPage extends StatefulWidget {
  const ItemRenameRulesPage({super.key});

  @override
  State<ItemRenameRulesPage> createState() => _ItemRenameRulesPageState();
}

class _ItemRenameRulesPageState extends State<ItemRenameRulesPage> {
  late final StreamSubscription<List<MerchantRenameRule>> subscription;
  // Null until the first load.
  List<ItemRenameRule>? rules;
  Map<String, TransactionCategory> categories = const {};
  String search = "";

  @override
  void initState() {
    super.initState();
    subscription = database.externalAccountsDao.watchItemRules().listen(show);
  }

  @override
  void dispose() {
    subscription.cancel();
    super.dispose();
  }

  Future<void> show(List<MerchantRenameRule> rows) async {
    List<TransactionCategory> all = await database.getAllCategories(includeSubCategories: true);
    if (!mounted) return;
    setState(() {
      rules = ItemRenameRules(rows).sorted();
      categories = {for (TransactionCategory c in all) c.categoryPk: c};
    });
  }

  Future<void> edit(ItemRenameRule rule) => openBottomSheet(
        context,
        popupWithKeyboard: true,
        ItemRenameRuleSheet(
          rule: rule,
          category: categories[rule.categoryPk],
          subCategory: categories[rule.subCategoryPk],
        ),
      );

  @override
  Widget build(BuildContext context) {
    SearchQuery typed = SearchQuery(search);
    List<ItemRenameRule> shown = [
      for (ItemRenameRule rule in rules ?? const [])
        if (typed.isEmpty || typed.matches(rule.printed) || typed.matches(rule.name)) rule,
    ];
    return PageFramework(
      title: "item-rename-rules-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      slivers: [
        if (rules?.isNotEmpty == true)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 4),
              child: TextInput(
                key: const ValueKey("item-rules-search"),
                labelText: "item-rename-rules-search".tr(),
                icon: externalIcon(Icons.search_outlined, Icons.search_rounded),
                onChanged: (value) => setState(() => search = value),
                onSubmitted: (value) => setState(() => search = value),
              ),
            ),
          ),
        if (rules != null && shown.isEmpty)
          SliverToBoxAdapter(
            child: NoResults(
              message: rules!.isEmpty ? "item-rename-rules-none".tr() : "rename-rules-no-match".tr(),
            ),
          ),
        SliverList.builder(
          itemCount: shown.length,
          itemBuilder: (context, i) => _ItemRuleRow(
            key: ValueKey("item-rule-" + itemRuleKey(shown[i].printed)),
            rule: shown[i],
            categories: categories,
            onTap: () => edit(shown[i]),
          ),
        ),
        SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    );
  }
}

// One rule of the list: "MILK 1.5% 1L → Milk", then its category when it has one.
class _ItemRuleRow extends StatelessWidget {
  const _ItemRuleRow({
    required this.rule,
    required this.categories,
    required this.onTap,
    super.key,
  });

  final ItemRenameRule rule;
  final Map<String, TransactionCategory> categories;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    String? category = categoryPathName(rule.categoryPk, rule.subCategoryPk, categories);
    return Tappable(
      onTap: onTap,
      color: Colors.transparent,
      borderRadius: 12,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RenameRuleLine(pattern: rule.printed, name: rule.name),
            if (category != null) ...[
              SizedBox(height: 5),
              Wrap(
                children: [
                  RenameRuleChip(
                    label: category,
                    color: renameChipCategory(categories[rule.categoryPk], context),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// Edits an item rule: its name and category, or Delete. The printed name stays.
class ItemRenameRuleSheet extends StatefulWidget {
  const ItemRenameRuleSheet({
    required this.rule,
    this.category,
    this.subCategory,
    super.key,
  });

  final ItemRenameRule rule;
  final TransactionCategory? category;
  final TransactionCategory? subCategory;

  @override
  State<ItemRenameRuleSheet> createState() => _ItemRenameRuleSheetState();
}

class _ItemRenameRuleSheetState extends State<ItemRenameRuleSheet> {
  late String name = widget.rule.name;
  late TransactionCategory? category = widget.category;
  late TransactionCategory? subCategory = widget.subCategory;
  // Whether the user picked or removed the category here. A category that the app no longer lists shows as none, and
  // the rule keeps it until then.
  bool categoryChanged = false;

  Future<void> pickCategory() async {
    MainAndSubcategory picked = await selectCategorySequence(
      context,
      selectedCategory: category,
      setSelectedCategory: (_) {},
      selectedSubCategory: subCategory,
      setSelectedSubCategory: (_) {},
      selectedIncomeInitial: null,
      allowReorder: false,
    );
    if (picked.main == null || !mounted) return;
    setState(() {
      category = picked.main;
      subCategory = picked.sub;
      categoryChanged = true;
    });
  }

  void removeCategory() => setState(() {
        category = null;
        subCategory = null;
        categoryChanged = true;
      });

  Future<void> save() async {
    if (name.trim().isEmpty) return;
    await saveItemRenameRule(
      database,
      ItemRenameRule(
        printed: widget.rule.printed,
        name: name,
        categoryPk: categoryChanged ? category?.categoryPk : widget.rule.categoryPk,
        subCategoryPk: categoryChanged ? subCategory?.categoryPk : widget.rule.subCategoryPk,
      ),
    );
    if (mounted) popRoute(context);
  }

  Future<void> delete() async {
    DeletePopupAction? answer = await openDeletePopup(
      context,
      title: "rename-rule-delete-title".tr(),
      subtitle: widget.rule.printed + " → " + widget.rule.name,
      description: "item-rename-rule-delete-description".tr(),
    );
    if (answer != DeletePopupAction.Delete) return;
    await deleteItemRenameRule(database, widget.rule.printed);
    if (mounted) popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "rename-rule-edit".tr(),
      subtitle: widget.rule.printed,
      child: Column(
        children: [
          Row(
            children: [
              CategoryIcon(
                key: const ValueKey("item-rule-category"),
                categoryPk: "-1",
                category: subCategory ?? category,
                size: 30,
                canEditByLongPress: false,
                onTap: pickCategory,
              ),
              Expanded(
                child: TextInput(
                  key: const ValueKey("item-rule-name"),
                  labelText: "item-name-placeholder".tr(),
                  bubbly: false,
                  initialValue: name,
                  onChanged: (text) => setState(() => name = text),
                  onSubmitted: (_) => save(),
                  padding: const EdgeInsetsDirectional.symmetric(horizontal: 7),
                  fontSize: 23,
                  fontWeight: FontWeight.bold,
                  topContentPadding: 0,
                ),
              ),
            ],
          ),
          if (category case TransactionCategory main)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, top: 4),
              child: Row(
                children: [
                  Flexible(
                    child: RenameRuleChip(
                      label: [main.name, ?subCategory?.name].join(" › "),
                      color: renameChipCategory(main, context),
                      onTap: pickCategory,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey("item-rule-remove-category"),
                    tooltip: "rename-rule-remove-category".tr(),
                    onPressed: removeCategory,
                    icon: Icon(
                      externalIcon(Icons.close_outlined, Icons.close_rounded),
                      size: 20,
                      color: Theme.of(context).colorScheme.secondary,
                    ),
                  ),
                ],
              ),
            ),
          SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Button(
                  key: const ValueKey("item-rule-delete"),
                  label: "delete".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                  onTap: delete,
                ),
              ),
              SizedBox(width: 13),
              Expanded(
                child: Button(
                  key: const ValueKey("item-rule-save"),
                  label: "save".tr(),
                  expandedLayout: true,
                  disabled: name.trim().isEmpty,
                  onTap: save,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
