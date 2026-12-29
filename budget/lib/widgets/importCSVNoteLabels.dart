import 'package:budget/colors.dart';
import 'package:budget/struct/csvNoteLabels.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/labelNotes.dart' show LabelNames;
import 'package:budget/widgets/settingsContainers.dart' show PlatformSwitch;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The switch "Tags and people from notes" of a CSV import (docs/features/tags-and-people.md §4.3, TP-31): the card on the
// column screen and its preview.

// Holds the Notes column of a CSV import and whether its words make tags and people. The column screen's card listens to
// it, and the import reads `on`.
class CsvNoteLabelsController extends ChangeNotifier {
  CsvNoteLabelsController({LabelNames? names, required List<String> notes})
    : _names = names ?? LabelNames(const {}),
      _notes = notes {
    _plan = planCsvNotes(_notes, _names);
  }

  LabelNames _names;
  List<String> _notes;
  late CsvNotePlan _plan;
  bool _on = true;

  CsvNotePlan get plan => _plan;

  // Whether the switch shows: a note has a word that is a tag or a person.
  bool get visible => !_plan.isEmpty;

  // Whether the switch is on. It starts on.
  bool get on => _on;

  // Loads the user's tags and people from the database.
  Future<void> load() async {
    _names = await LabelNames.load(database);
    _plan = planCsvNotes(_notes, _names);
    notifyListeners();
  }

  void setOn(bool value) {
    if (value == _on) return;
    _on = value;
    notifyListeners();
  }

  // Replaces the notes, after the Notes column is assigned to another header.
  void setNotes(List<String> notes) {
    _notes = notes;
    _plan = planCsvNotes(_notes, _names);
    notifyListeners();
  }
}

// Returns "41 rows · 6 tags, 2 of them new · 3 people".
String csvNoteLabelsCountText(CsvNotePlan plan) {
  String counted(int count, int made, String one, String many) => made == 0
      ? (count == 1 ? one.tr() : many.tr(args: [count.toString()]))
      : "csv-notes-new".tr(args: [
          count == 1 ? one.tr() : many.tr(args: [count.toString()]),
          made.toString(),
        ]);
  return [
    plan.rowCount == 1 ? "csv-notes-row".tr() : "csv-notes-rows".tr(args: [plan.rowCount.toString()]),
    if (plan.tags > 0) counted(plan.tags, plan.newTags, "csv-notes-tag", "csv-notes-tags"),
    if (plan.people > 0) counted(plan.people, plan.newPeople, "csv-notes-person", "csv-notes-people"),
  ].join(" · ");
}

// The switch of the column screen, with what the notes name and a preview of up to three of them. It shows only when a
// note names a tag or a person.
class CsvNoteLabelsCard extends StatelessWidget {
  const CsvNoteLabelsCard({
    required this.controller,
    required this.color,
    super.key,
  });

  final CsvNoteLabelsController controller;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.visible) return SizedBox.shrink();
        Color faint = getColor(context, "textLight");
        return Padding(
          padding: const EdgeInsetsDirectional.only(bottom: 5),
          child: Container(
            key: ValueKey("csv-note-labels"),
            padding: const EdgeInsetsDirectional.symmetric(
              vertical: 10,
              horizontal: 15,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadiusDirectional.circular(10),
              color: color,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Tappable(
                  color: Colors.transparent,
                  borderRadius: 8,
                  onTap: () => controller.setOn(!controller.on),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextFont(
                              text: "csv-notes-apply".tr(),
                              fontSize: 15,
                              maxLines: 3,
                            ),
                            TextFont(
                              key: ValueKey("csv-note-labels-count"),
                              text: csvNoteLabelsCountText(controller.plan),
                              fontSize: 13,
                              maxLines: 3,
                              textColor: faint,
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: 8),
                      PlatformSwitch(
                        value: controller.on,
                        onTap: () => controller.setOn(!controller.on),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: 6),
                for (CsvNoteRow row in controller.plan.rows)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 4),
                    child: CsvNotePreviewRow(row: row, faded: !controller.on),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// One note of the file and what it names: "lunch with @Dan → @Dan, #food".
class CsvNotePreviewRow extends StatelessWidget {
  const CsvNotePreviewRow({required this.row, this.faded = false, super.key});

  final CsvNoteRow row;
  // Whether the switch is off, so the row gets nothing.
  final bool faded;

  @override
  Widget build(BuildContext context) {
    Color faint = getColor(context, "textLight");
    return Opacity(
      opacity: faded ? 0.5 : 1,
      child: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TextFont(text: row.note, fontSize: 14, maxLines: 2, textColor: faint),
          TextFont(
            text: "→ " + row.words.join(", "),
            fontSize: 14,
            fontWeight: FontWeight.bold,
            maxLines: 2,
          ),
        ],
      ),
    );
  }
}
