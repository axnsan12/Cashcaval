import 'package:budget/functions.dart';
import 'package:budget/pages/promptPreviewPage.dart';
import 'package:budget/struct/ai/categoryRequestStore.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/dateDivider.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The requests that the category suggestions sent from this device (CS-09): each title as it was sent, what the model
// said, and what the user picked instead. A tap shows the whole request.
class CategoryRequestsPage extends StatefulWidget {
  const CategoryRequestsPage({super.key});

  @override
  State<CategoryRequestsPage> createState() => _CategoryRequestsPageState();
}

class _CategoryRequestsPageState extends State<CategoryRequestsPage> {
  // Null until they are read.
  List<SentCategoryRequest>? requests;

  @override
  void initState() {
    super.initState();
    categoryRequestStore.changes.addListener(load);
    load();
  }

  @override
  void dispose() {
    categoryRequestStore.changes.removeListener(load);
    super.dispose();
  }

  Future<void> load() async {
    List<SentCategoryRequest> read = await categoryRequestStore.all();
    if (mounted) setState(() => requests = read);
  }

  @override
  Widget build(BuildContext context) {
    // A day before its titles.
    List<Object> rows = [];
    DateTime? day;
    for (SentCategoryRequest sent in requests ?? const <SentCategoryRequest>[]) {
      DateTime of = DateTime(sent.at.year, sent.at.month, sent.at.day);
      if (of != day) rows.add(day = of);
      for (SentTitle title in sent.titles) {
        rows.add((sent, title));
      }
    }
    return PageFramework(
      title: "category-requests".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      actions: [
        if (rows.isNotEmpty)
          CustomPopupMenuButton(
            showButtons: false,
            keepOutFirst: false,
            items: [
              DropdownItemMenu(
                id: "clear-list",
                label: "clear-list".tr(),
                icon: appStateSettings["outlinedIcons"] == true
                    ? Icons.delete_sweep_outlined
                    : Icons.delete_sweep_rounded,
                action: categoryRequestStore.clear,
              ),
            ],
          ),
      ],
      slivers: [
        if (requests != null && rows.isEmpty)
          SliverToBoxAdapter(child: NoResults(message: "category-requests-none".tr())),
        SliverList.builder(
          itemCount: rows.length,
          itemBuilder: (context, index) => switch (rows[index]) {
            DateTime day => DateDivider(date: day, useHorizontalPaddingConstrained: false),
            (SentCategoryRequest sent, SentTitle title) => _SentTitleRow(sent: sent, title: title),
            _ => const SizedBox.shrink(),
          },
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    );
  }
}

class _SentTitleRow extends StatelessWidget {
  const _SentTitleRow({required this.sent, required this.title});

  final SentCategoryRequest sent;
  final SentTitle title;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    Color secondary = aiSecondaryText(context);
    String answer = title.category?.name ??
        (title.answered ? "category-request-no-suggestion" : "category-request-no-answer").tr();
    return Tappable(
      color: Colors.transparent,
      onTap: () => pushRoute(context, PromptPreviewPage(request: sent.request)),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              height: 44,
              child: title.category == null
                  ? Icon(outlined ? Icons.block_outlined : Icons.block_rounded, size: 22, color: secondary)
                  : CategoryIcon(
                      categoryPk: title.category!.pk,
                      size: 24,
                      sizePadding: 20,
                      margin: EdgeInsetsDirectional.zero,
                      canEditByLongPress: false,
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: title.title, fontSize: 16, maxLines: 2),
                  TextFont(text: answer, fontSize: 14, maxLines: 2, textColor: secondary),
                  if (title.saved != null)
                    TextFont(
                      text: "category-request-picked".tr(args: [title.saved!]),
                      fontSize: 14,
                      maxLines: 2,
                      textColor: secondary,
                    ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                TextFont(text: getWordedTime(null, sent.at), fontSize: 12, textColor: secondary),
                if (title.category != null && title.certainty != null)
                  TextFont(
                    text: convertToPercent(title.certainty! * 100),
                    fontSize: 14,
                    textColor: secondary,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
