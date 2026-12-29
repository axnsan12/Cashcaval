import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editPeoplePage.dart';
import 'package:budget/pages/editTagsPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/tidyLabels.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// A card on Home that says what the reading of all notes did after an upgrade or an import
// (docs/features/tags-and-people.md §4.7, TP-42). OK dismisses it for good.
class HomePageLabelsFromNotesCard extends StatefulWidget {
  const HomePageLabelsFromNotesCard({super.key});

  @override
  State<HomePageLabelsFromNotesCard> createState() => _HomePageLabelsFromNotesCardState();
}

class _HomePageLabelsFromNotesCardState extends State<HomePageLabelsFromNotesCard> {
  // Null while the reading waits for the next start, because it isn't finished then.
  late TidyResult? result = labelsFromNotesPending ? null : labelsFromNotesResult;

  Future<void> dismiss() async {
    await sharedPreferences.remove(labelsFromNotesResultKey);
    if (mounted) setState(() => result = null);
  }

  @override
  Widget build(BuildContext context) {
    TidyResult? result = this.result;
    if (result == null || result.isEmpty) return SizedBox.shrink();
    Widget link(String label, Widget page) => Tappable(
      color: Colors.transparent,
      borderRadius: 8,
      onTap: () => pushRoute(context, page),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(top: 6, bottom: 6, end: 18),
        child: TextFont(
          text: label.tr(),
          fontSize: 14,
          fontWeight: FontWeight.bold,
          textColor: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 13, end: 13, bottom: 13),
      child: Container(
        key: const ValueKey("labels-from-notes-card"),
        padding: const EdgeInsetsDirectional.all(16),
        decoration: BoxDecoration(
          color: getColor(context, "lightDarkAccentHeavyLight"),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFont(
              text: "labels-from-notes".tr(),
              fontSize: 18,
              fontWeight: FontWeight.bold,
              maxLines: 2,
            ),
            SizedBox(height: 6),
            for ((String, int) line in [
              ("labels-from-notes-tags", result.tagsCreated),
              ("labels-from-notes-people", result.peopleCreated),
              ("labels-from-notes-tagged", result.transactionsTagged),
              ("labels-from-notes-completed", result.notesCompleted),
              ("labels-from-notes-renamed", result.renamed),
              ("labels-from-notes-merged", result.merged),
              ("labels-from-notes-full", result.full),
            ])
              if (line.$2 > 0)
                Padding(
                  padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: TextFont(text: line.$1.tr(), fontSize: 14, maxLines: 3)),
                      SizedBox(width: 12),
                      TextFont(text: line.$2.toString(), fontSize: 14, fontWeight: FontWeight.bold),
                    ],
                  ),
                ),
            SizedBox(height: 4),
            Row(
              children: [
                link("tags", const EditTagsPage()),
                link("people", const EditPeoplePage()),
              ],
            ),
            SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Button(flexibleLayout: true, label: "ok".tr(), onTap: dismiss),
            ),
          ],
        ),
      ),
    );
  }
}
