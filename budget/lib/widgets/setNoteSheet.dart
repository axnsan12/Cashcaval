import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:budget/struct/noteLabels.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/noteLabelWidgets.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/savesOnce.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Sets one note for several transactions (docs/features/tags-and-people.md §4.9, TP-53), with the tags and people of the
// note as on the page of a transaction. The box starts with the note that the transactions share. When their notes differ,
// it starts with the tags and people that all of them have. Returns true once the note is set.
class SetNoteSheet extends StatefulWidget {
  const SetNoteSheet({
    required this.transactions,
    required this.sharedNote,
    required this.sharedOffWords,
    required this.sharedTagPks,
    required this.sharedPersonPks,
    super.key,
  });

  final List<Transaction> transactions;
  // Null when the notes differ.
  final String? sharedNote;
  final Set<String> sharedOffWords;
  final List<String> sharedTagPks;
  final List<String> sharedPersonPks;

  @override
  State<SetNoteSheet> createState() => _SetNoteSheetState();
}

class _SetNoteSheetState extends State<SetNoteSheet> with SavesOnce {
  late final TextEditingController controller =
      LinkHighlighter(initialText: withSpaceAfterLastLink(widget.sharedNote ?? ""));
  // Writes the words of the shared tags and people into the box when it has none of them.
  late final NoteLabels labels = NoteLabels(
    noteController: controller,
    tagPks: widget.sharedTagPks,
    personPks: widget.sharedPersonPks,
    offWords: widget.sharedOffWords,
    onFull: showNoteFull,
  );

  @override
  void initState() {
    super.initState();
    labels;
  }

  @override
  void dispose() {
    labels.dispose();
    controller.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    labels.finishWord();
    String note = controller.text.trim();
    if (note == "") {
      popRoute(context);
      return;
    }
    await saveOnce(() async {
      await database.transaction(() async {
        await labels.createUnsaved();
        await database.changeTransactionsNote(widget.transactions, note);
        for (Transaction transaction in widget.transactions) {
          await setOffWords(database, transaction.transactionPk, labels.offWords);
        }
        await linkNotes(database, [for (Transaction t in widget.transactions) t.transactionPk]);
      });
      if (mounted) popPage(context, true);
    });
  }

  @override
  Widget build(BuildContext context) => withoutTapsWhileSaving(buildSheet(context));

  Widget buildSheet(BuildContext context) {
    return PopupFramework(
      title: "set-note".tr(),
      // The rows of chips reach the edges of the sheet.
      hasPadding: false,
      child: Column(
        children: [
          NoteLabelsFocus(
            labels: labels,
            child: TextInput(
              labelText: "notes-placeholder".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.sticky_note_2_outlined
                  : Icons.sticky_note_2_rounded,
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              controller: controller,
              keyboardType: TextInputType.multiline,
              maxLines: null,
              minLines: 3,
              autoFocus: true,
              inputFormatters: const [NoteLimitFormatter()],
            ),
          ),
          HashtagSuggestionBar(labels: labels, start: 20, top: 8, onReplaced: (_) {}),
          SizedBox(height: 14),
          NoteLabelRow(labels: labels, kind: LabelKind.tag),
          SizedBox(height: 4),
          NoteLabelRow(labels: labels, kind: LabelKind.person),
          if (widget.sharedNote == null)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 4, start: 18, end: 18),
              child: TextFont(
                key: const ValueKey("set-note-replaces"),
                text: "set-note-replaces".tr(args: [widget.transactions.length.toString()]),
                fontSize: 13,
                maxLines: 3,
                textAlign: TextAlign.center,
                textColor: getColor(context, "textLight"),
              ),
            ),
          SizedBox(height: 13),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            child: Button(label: "set-note".tr(), onTap: submit),
          ),
        ],
      ),
    );
  }
}
