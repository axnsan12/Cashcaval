import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';

// The `#tags` and `@people` in the Notes column of a CSV import, for the switch on its column screen
// (docs/features/tags-and-people.md §4.3, TP-31). The import itself goes through `linkNotes` or `turnOffNotes`.

// A note of the file and the words of it that are tags or people.
class CsvNoteRow {
  const CsvNoteRow({required this.note, required this.words});

  final String note;
  final List<String> words;
}

// What the notes of a file name.
class CsvNotePlan {
  const CsvNotePlan({
    this.rowCount = 0,
    this.tags = 0,
    this.newTags = 0,
    this.people = 0,
    this.newPeople = 0,
    this.rows = const [],
  });

  // The rows that name a tag or a person.
  final int rowCount;
  final int tags;
  final int newTags;
  final int people;
  final int newPeople;
  // The first of these rows, as many as `csvNotePreviewRows`.
  final List<CsvNoteRow> rows;

  bool get isEmpty => rowCount == 0;
}

// How many rows the switch shows as an example.
const int csvNotePreviewRows = 3;

// Reads the notes of a file. `names` holds the tags and people that exist.
CsvNotePlan planCsvNotes(Iterable<String> notes, LabelNames names) {
  int count = 0;
  Set<String> known = {};
  Set<String> made = {};
  List<CsvNoteRow> rows = [];
  for (String note in notes) {
    Map<String, String> words = {};
    for (NoteWord word in findNoteWords(note)) {
      bool exists = names.named(word.id) != null;
      if (!exists && !word.makesLabel) continue;
      (exists ? known : made).add(word.id);
      words.putIfAbsent(word.id, () => word.sigil + (names.named(word.id)?.name ?? word.name));
    }
    if (words.isEmpty) continue;
    count++;
    if (rows.length < csvNotePreviewRows) rows.add(CsvNoteRow(note: note, words: words.values.toList()));
  }
  int of(LabelKind kind, Set<String> ids) => ids.where((id) => id.startsWith(labelSpecOf(kind).sigil)).length;
  return CsvNotePlan(
    rowCount: count,
    tags: of(LabelKind.tag, known) + of(LabelKind.tag, made),
    newTags: of(LabelKind.tag, made),
    people: of(LabelKind.person, known) + of(LabelKind.person, made),
    newPeople: of(LabelKind.person, made),
    rows: rows,
  );
}
