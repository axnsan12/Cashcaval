import 'package:budget/database/tables.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:drift/drift.dart';

// Links the `#tags` and `@people` in the Notes column of a CSV import to the tags and people that
// already exist (docs/features/tags-and-people.md §6.4, TP-31). An import never creates a tag or a
// person, and it never changes a note.

// A tag or person that a note names.
class CsvNoteLabel {
  const CsvNoteLabel({required this.kind, required this.pk, required this.name});

  final LabelKind kind;
  final String pk;
  final String name;

  String get shown => labelSpecOf(kind).sigil + name;
}

// Finds the existing, unarchived tags and people that a note names.
class CsvNoteLabelMatcher {
  CsvNoteLabelMatcher({
    List<HashtagLabel> tags = const [],
    List<HashtagLabel> people = const [],
  }) : _tags = HashtagMatcher(tags),
       _people = HashtagMatcher(people);

  final HashtagMatcher _tags;
  final HashtagMatcher _people;

  // Reads the tags and people from the database.
  static Future<CsvNoteLabelMatcher> load() async {
    Future<List<HashtagLabel>> read(LabelKind kind) async => [
      for (Label label in await labelSpecOf(kind).store.getAll())
        HashtagLabel(
          id: label.pk,
          name: label.name,
          archived: label.archived,
          order: label.order,
        ),
    ];
    return CsvNoteLabelMatcher(
      tags: await read(LabelKind.tag),
      people: await read(LabelKind.person),
    );
  }

  // Returns each label that `note` names once, tags first, in the order they appear.
  List<CsvNoteLabel> labelsIn(String note) {
    List<CsvNoteLabel> found = [];
    for (LabelKind kind in LabelKind.values) {
      LabelKindSpec spec = labelSpecOf(kind);
      if (!note.contains(spec.sigil)) continue;
      HashtagMatcher matcher = kind == LabelKind.tag ? _tags : _people;
      Set<String> seen = {};
      for (HashtagToken token in findHashtags(note, spec.sigil)) {
        HashtagMatch? match = matcher.match(note, token);
        if (match == null || match.label.archived) continue;
        if (!seen.add(match.label.id)) continue;
        found.add(
          CsvNoteLabel(kind: kind, pk: match.label.id, name: match.label.name),
        );
      }
    }
    return found;
  }
}

// A note of the file and the labels it names.
class CsvNoteRow {
  const CsvNoteRow({required this.note, required this.labels});

  final String note;
  final List<CsvNoteLabel> labels;
}

// What the notes of a file name: how many rows link to something, and a few rows to show.
class CsvNotePlan {
  const CsvNotePlan({required this.rowCount, required this.rows});

  static const CsvNotePlan empty = CsvNotePlan(rowCount: 0, rows: []);

  // The rows that name at least one existing tag or person.
  final int rowCount;
  // The first matching rows, as many as `csvNotePreviewRows`.
  final List<CsvNoteRow> rows;

  bool get isEmpty => rowCount == 0;

  List<CsvNoteRow> preview() => rows;
}

// How many rows the switch shows as an example.
const int csvNotePreviewRows = 3;

CsvNotePlan planCsvNoteLabels(
  Iterable<String> notes,
  CsvNoteLabelMatcher matcher,
) {
  int count = 0;
  List<CsvNoteRow> rows = [];
  for (String note in notes) {
    if (!note.contains('#') && !note.contains('@')) continue;
    List<CsvNoteLabel> labels = matcher.labelsIn(note);
    if (labels.isEmpty) continue;
    count++;
    if (rows.length < csvNotePreviewRows) {
      rows.add(CsvNoteRow(note: note, labels: labels));
    }
  }
  return CsvNotePlan(rowCount: count, rows: rows);
}

// Links the imported transactions to the labels their notes name. `rows` pairs each transaction key
// with its note. Existing links stay. Returns the number of links written.
Future<int> linkImportedNotes(
  FinanceDatabase db,
  CsvNoteLabelMatcher matcher,
  Iterable<(String, String)> rows,
) async {
  List<(String, CsvNoteLabel)> links = [
    for (var (String pk, String note) in rows)
      for (CsvNoteLabel label in matcher.labelsIn(note)) (pk, label),
  ];
  if (links.isEmpty) return 0;
  await db.batch((batch) {
    batch.insertAll(
      db.transactionToTagLinks,
      [
        for (var (String pk, CsvNoteLabel label) in links)
          if (label.kind == LabelKind.tag)
            TransactionToTagLinksCompanion.insert(
              transactionPk: Value(pk),
              tagPk: Value(label.pk),
            ),
      ],
      mode: InsertMode.insertOrIgnore,
    );
    batch.insertAll(
      db.transactionToPersonLinks,
      [
        for (var (String pk, CsvNoteLabel label) in links)
          if (label.kind == LabelKind.person)
            TransactionToPersonLinksCompanion.insert(
              transactionPk: Value(pk),
              personPk: Value(label.pk),
            ),
      ],
      mode: InsertMode.insertOrIgnore,
    );
  });
  return links.length;
}
