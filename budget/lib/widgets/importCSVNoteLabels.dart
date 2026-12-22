import 'package:budget/colors.dart';
import 'package:budget/struct/csvNoteLabels.dart';
import 'package:budget/widgets/settingsContainers.dart' show PlatformSwitch;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The switch "Link #tags and @people from notes" of a CSV import (docs/features/tags-and-people.md
// §6.4, TP-31): the card on the column screen and its preview.

// Holds the Notes column of a CSV import and whether the user wants the notes linked. The column
// screen's card listens to it; the import reads matcherForImport.
class CsvNoteLabelsController extends ChangeNotifier {
  CsvNoteLabelsController({
    CsvNoteLabelMatcher? matcher,
    required List<String> notes,
  }) : _matcher = matcher ?? CsvNoteLabelMatcher(),
       _notes = notes {
    _plan = planCsvNoteLabels(_notes, _matcher);
  }

  CsvNoteLabelMatcher _matcher;
  List<String> _notes;
  late CsvNotePlan _plan;
  bool _on = true;

  CsvNotePlan get plan => _plan;

  // Whether the switch shows: a note names a tag or a person that exists.
  bool get visible => !_plan.isEmpty;

  // Whether the switch is on. It starts on.
  bool get on => _on;

  // The matcher the import links with, or null when it links nothing.
  CsvNoteLabelMatcher? get matcherForImport => visible && _on ? _matcher : null;

  // Loads the user's tags and people from the database.
  Future<void> load() async {
    _matcher = await CsvNoteLabelMatcher.load();
    _plan = planCsvNoteLabels(_notes, _matcher);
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
    _plan = planCsvNoteLabels(_notes, _matcher);
    notifyListeners();
  }
}

// Returns "41 rows match tags or people you already have" or its singular.
String csvNoteLabelsCountText(CsvNotePlan plan) => plan.rowCount == 1
    ? "csv-notes-matches-one".tr()
    : "csv-notes-matches".tr(namedArgs: {"rows": plan.rowCount.toString()});

// The switch of the column screen, with the count of matching rows, a preview of up to three notes
// and what each links to. It shows only when a note names a tag or a person that exists.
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
                for (CsvNoteRow row in controller.plan.preview())
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 4),
                    child: CsvNotePreviewRow(row: row, faded: !controller.on),
                  ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 6),
                  child: TextFont(
                    text: "csv-notes-never-creates".tr(),
                    fontSize: 12,
                    maxLines: 4,
                    textColor: faint,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// One note of the file and what it links to: "lunch with @Dan → @Dan, #food".
class CsvNotePreviewRow extends StatelessWidget {
  const CsvNotePreviewRow({required this.row, this.faded = false, super.key});

  final CsvNoteRow row;
  // Whether the switch is off, so the row links to nothing.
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
            text: "→ " + row.labels.map((label) => label.shown).join(", "),
            fontSize: 14,
            fontWeight: FontWeight.bold,
            maxLines: 2,
          ),
        ],
      ),
    );
  }
}
