import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:drift/drift.dart';

// Keeps the notes of saved transactions and their tags and people together. A transaction has a tag exactly when its
// note, or the note of the whole receipt that it is an item of, has the tag's word (docs/features/tags-and-people.md
// §1 and §5.3). The links in the database follow from the notes. Everything that changes a saved note or a saved name
// outside the add and edit page goes through this file. `struct/tidyLabels.dart` reads old notes.

// A word as a set holds it: its sigil and its key, such as "#kfc". Turned-off words are stored this way for a receipt,
// and without the sigil for a transaction.
String wordId(String sigil, String key) => sigil + key;

extension NoteWordId on NoteWord {
  String get id => wordId(sigil, key);
}

// A link as a set holds it: the sigil of its kind and the key of its row.
String linkId(LabelKind kind, String pk) => labelSpecOf(kind).sigil + pk;

Set<String> linksOfPks(Iterable<String> tagPks, Iterable<String> personPks) => {
  for (String pk in tagPks) linkId(LabelKind.tag, pk),
  for (String pk in personPks) linkId(LabelKind.person, pk),
};
List<String> pksOfLinks(LabelKind kind, Iterable<String> links) {
  String sigil = labelSpecOf(kind).sigil;
  return [for (String link in links) if (link.startsWith(sigil)) link.substring(sigil.length)];
}

LabelKind kindOfSigil(String sigil) => sigil == tagSigil ? LabelKind.tag : LabelKind.person;

// The turned-off words of a receipt's note as its row stores them. A version without the column stores null.
String encodeOffWords(Set<String> off) => jsonEncode(off.toList()..sort());
Set<String> decodeOffWords(String? stored) => stored == null || stored.isEmpty
    ? {}
    : {for (Object? word in jsonDecode(stored) as List) word.toString()};

// The words of a text from a machine, such as a bank or a receipt. They are turned off, so that they never make a tag.
Set<String> machineWordsOf(String text) => {for (NoteWord word in findNoteWords(text)) word.id};

// The turned-off words of a note that is put together from several, each with its own. A word that counts in one of them
// counts.
Set<String> offWordsOfJoined(Iterable<(String note, Set<String> off)> parts) {
  Set<String> off = {for (var (_, Set<String> words) in parts) ...words};
  for (var (String note, Set<String> words) in parts) {
    off.removeAll(machineWordsOf(note).difference(words));
  }
  return off;
}

// The tags and people of a database, by their words.
class LabelNames {
  LabelNames(Map<LabelKind, List<Label>> labels) {
    labels.forEach((kind, list) => list.forEach((label) => add(kind, label)));
  }

  static Future<LabelNames> load(FinanceDatabase db) async => LabelNames({
    LabelKind.tag: [for (Tag tag in await db.select(db.tags).get()) TagLabel(tag)],
    LabelKind.person: [
      for (Person person in await db.select(db.people).get()) PersonLabel(person),
    ],
  });

  final Map<String, Label> _byWord = {};
  final Map<String, Label> _byLink = {};

  // Of two labels with one name, the one with the smaller key counts, which is the one that merging them keeps.
  void add(LabelKind kind, Label label) {
    _byLink[linkId(kind, label.pk)] = label;
    String word = wordId(labelSpecOf(kind).sigil, labelKey(label.name));
    Label? other = _byWord[word];
    if (other == null || label.pk.compareTo(other.pk) < 0) _byWord[word] = label;
  }

  // The label that a word names.
  Label? named(String wordId) => _byWord[wordId];
  // The label of a link, or null when it is gone.
  Label? linked(String linkId) => _byLink[linkId];

  // The links of the words of a note, in their order, without the words that are turned off.
  Set<String> linksOf(String note, Set<String> off) => {
    for (NoteWord word in findNoteWords(note))
      if (!off.contains(word.id))
        if (_byWord[word.id] case Label label) linkId(kindOfSigil(word.sigil), label.pk),
  };
}

// Returns the tag or person that a page or a sheet read before, as the database has it now, or null when it is gone. A sync
// can have renamed it, deleted it, or merged it into another one with its name, also while a change waits for the merge
// to end.
Label? storedLabel(LabelNames names, Label label) =>
    names.linked(linkId(label.kind, label.pk)) ??
    names.named(wordId(labelSpecOf(label.kind).sigil, labelKey(label.name)));

// The words of a note that make new tags and people. One that is there several times counts each time.
List<NoteWord> newWordsOf(String note, Set<String> off, LabelNames names) => [
  for (NoteWord word in findNoteWords(note))
    if (word.makesLabel && !off.contains(word.id) && names.named(word.id) == null) word,
];

// The note of a transaction, with the words in it that are turned off and its links.
class RowNote {
  RowNote(this.transactionPk, this.note, this.off, this.links)
    : _note = note,
      _off = {...off},
      _links = {...links};

  final String transactionPk;
  String note;
  Set<String> off;
  Set<String> links;

  final String _note;
  final Set<String> _off;
  final Set<String> _links;

  // The note and its turned-off words, for functions that change both.
  (String, Set<String>) get text => (note, off);
  set text((String, Set<String>) text) {
    note = text.$1;
    off = text.$2;
  }

  bool get noteChanged => note != _note;
  bool get offChanged => !_same(off, _off);
  bool get linksChanged => !_same(links, _links);
  bool get changed => noteChanged || offChanged || linksChanged;
  // The links that the row didn't have.
  Set<String> get newLinks => links.difference(_links);
}

bool _same(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);

// The notes of one transaction, or of a receipt with all of its items.
class EntryNotes {
  EntryNotes(this.rows, {this.lostReceipt = false})
    : compositePk = null, sharedNote = "", sharedOff = {}, _note = "", _off = {};

  EntryNotes.receipt(String this.compositePk, this.sharedNote, this.sharedOff, this.rows)
    : lostReceipt = false,
      _note = sharedNote,
      _off = {...sharedOff};

  // The receipt, or null for a transaction without items.
  final String? compositePk;
  // Whether the transaction is an item of a receipt that is gone, as a sync can leave one until `repairComposites` runs.
  final bool lostReceipt;
  // The note of the whole receipt. Its words count for every item.
  String sharedNote;
  Set<String> sharedOff;
  final List<RowNote> rows;

  final String _note;
  final Set<String> _off;

  // The note of the receipt and its turned-off words, for functions that change both.
  (String, Set<String>) get sharedText => (sharedNote, sharedOff);
  set sharedText((String, Set<String>) text) {
    sharedNote = text.$1;
    sharedOff = text.$2;
  }

  bool get isReceipt => compositePk != null;
  bool get headerChanged => sharedNote != _note || !_same(sharedOff, _off);
  bool get changed => headerChanged || rows.any((row) => row.changed);

  // Whether a note of the entry has the word, and it counts.
  bool hasWord(String id) =>
      _counts(sharedNote, sharedOff, id) || rows.any((row) => _counts(row.note, row.off, id));

  // Sets the links to what the notes say, and forgets the turned-off words that are gone.
  void relink(LabelNames names) {
    sharedOff = _present(sharedNote, sharedOff);
    Set<String> shared = names.linksOf(sharedNote, sharedOff);
    for (RowNote row in rows) {
      row.off = _present(row.note, row.off);
      row.links = {...shared, ...names.linksOf(row.note, row.off)};
    }
  }
}

bool _counts(String note, Set<String> off, String id) =>
    !off.contains(id) && findNoteWords(note).any((word) => word.id == id);

Set<String> _present(String note, Set<String> off) => off.isEmpty
    ? off
    : {for (NoteWord word in findNoteWords(note)) if (off.contains(word.id)) word.id};

const int _chunk = 500;

Iterable<List<String>> _chunksOf(Iterable<String> pks) sync* {
  List<String> all = pks.toSet().toList();
  for (int start = 0; start < all.length; start += _chunk) {
    yield all.sublist(start, start + _chunk > all.length ? all.length : start + _chunk);
  }
}

// Reads the notes of transactions and receipts. An item brings its whole receipt along.
Future<List<EntryNotes>> loadEntryNotes(
  FinanceDatabase db, {
  Iterable<String> transactionPks = const [],
  Iterable<String> compositePks = const [],
}) async {
  Set<String> receipts = {...compositePks};
  List<QueryRow> plain = [];
  Future<List<QueryRow>> read(String column, List<String> pks) => db
      .customSelect(
        "SELECT transaction_pk AS pk, note, composite_fk AS receipt FROM transactions "
        "WHERE $column IN (${List.filled(pks.length, "?").join(", ")}) ORDER BY transaction_pk",
        variables: [for (String pk in pks) Variable<String>(pk)],
        readsFrom: {db.transactions},
      )
      .get();
  for (List<String> pks in _chunksOf(transactionPks)) {
    for (QueryRow row in await read("transaction_pk", pks)) {
      String? receipt = row.readNullable<String>("receipt");
      if (receipt == null) {
        plain.add(row);
      } else {
        receipts.add(receipt);
      }
    }
  }
  Map<String, CompositeTransaction> headers = {};
  Map<String, List<QueryRow>> items = {};
  for (List<String> pks in _chunksOf(receipts)) {
    for (CompositeTransaction header in await (db.select(db.compositeTransactions)
          ..where((c) => c.compositePk.isIn(pks)))
        .get()) {
      headers[header.compositePk] = header;
    }
    for (QueryRow row in await read("composite_fk", pks)) {
      items.putIfAbsent(row.read<String>("receipt"), () => []).add(row);
    }
  }
  List<String> all = [
    for (QueryRow row in plain) row.read<String>("pk"),
    for (List<QueryRow> rows in items.values)
      for (QueryRow row in rows) row.read<String>("pk"),
  ];
  Map<String, Set<String>> links = await linksOfRows(db, all);
  Map<String, Set<String>> off = await offWordsOfRows(db, all);
  RowNote rowOf(QueryRow row) {
    String pk = row.read<String>("pk");
    return RowNote(
      pk,
      row.read<String>("note"),
      off[pk] ?? {},
      links[pk] ?? {},
    );
  }

  return [
    for (QueryRow row in plain) EntryNotes([rowOf(row)]),
    for (MapEntry<String, List<QueryRow>> entry in items.entries)
      // The items of a receipt whose header is gone count as transactions of their own.
      if (headers[entry.key] case CompositeTransaction header)
        EntryNotes.receipt(
          entry.key,
          header.note,
          decodeOffWords(header.dismissedHashtags),
          [for (QueryRow row in entry.value) rowOf(row)],
        )
      else
        for (QueryRow row in entry.value) EntryNotes([rowOf(row)], lostReceipt: true),
  ];
}

// Writes what changed in `entries`: the notes, the turned-off words and the links. `modifiedAt` is the time of a
// user's change. Without it the rows keep their modification time, as a cleanup that every device makes by itself does
// (docs/features/storage.md §5.1).
Future<void> writeEntryNotes(
  FinanceDatabase db,
  Iterable<EntryNotes> entries, {
  DateTime? modifiedAt,
}) async {
  String time = modifiedAt == null ? "" : ", date_time_modified = ${modifiedAt.millisecondsSinceEpoch ~/ 1000}";
  await db.batch((batch) {
    for (EntryNotes entry in entries) {
      if (entry.headerChanged) {
        batch.customStatement(
          "UPDATE composite_transactions SET note = ?, dismissed_hashtags = ?$time WHERE composite_pk = ?",
          [entry.sharedNote, encodeOffWords(entry.sharedOff), entry.compositePk],
          [TableUpdate.onTable(db.compositeTransactions, kind: UpdateKind.update)],
        );
      }
      for (RowNote row in entry.rows) {
        if (!row.changed) continue;
        // Writes the row also when only its links changed, because a sync carries them with it.
        batch.customStatement(
          "UPDATE transactions SET note = ?$time WHERE transaction_pk = ?",
          [row.note, row.transactionPk],
          [TableUpdate.onTable(db.transactions, kind: UpdateKind.update)],
        );
        _addLinks(batch, db, row);
      }
    }
  });
}

// Writes the links and the turned-off words of rows, without the rows. A batch takes them to the database in one go,
// because the pass over old notes writes tens of thousands of them.
Future<void> writeLinks(FinanceDatabase db, Iterable<RowNote> rows) =>
    db.batch((batch) => rows.forEach((row) => _addLinks(batch, db, row)));

void _addLinks(Batch batch, FinanceDatabase db, RowNote row) {
  void replace(TableInfo table, String columns, String values, Iterable<List<Object?>> rows) {
    String name = table.actualTableName;
    List<TableUpdate> updates = [TableUpdate.onTable(table)];
    batch.customStatement("DELETE FROM $name WHERE transaction_pk = ?", [row.transactionPk], updates);
    for (List<Object?> cells in rows) {
      batch.customStatement(
        "INSERT OR IGNORE INTO $name (transaction_pk, $columns) VALUES (?, $values)",
        [row.transactionPk, ...cells],
        updates,
      );
    }
  }

  if (row.linksChanged) {
    replace(db.transactionToTagLinks, "tag_pk", "?", [for (String pk in pksOfLinks(LabelKind.tag, row.links)) [pk]]);
    replace(db.transactionToPersonLinks, "person_pk", "?",
        [for (String pk in pksOfLinks(LabelKind.person, row.links)) [pk]]);
  }
  if (row.offChanged) {
    replace(db.transactionDismissedHashtags, "kind, token", "?, ?", [
      for (String word in row.off) [labelSpecOf(kindOfSigil(word[0])).hashtagKind.index, word.substring(1)],
    ]);
  }
}

// Makes the tags and people that the notes of `entries` name and that don't exist.
Future<void> createNamedLabels(FinanceDatabase db, List<EntryNotes> entries, LabelNames names) async {
  for (EntryNotes entry in entries) {
    for (NoteWord word in [
      ...newWordsOf(entry.sharedNote, entry.sharedOff, names),
      for (RowNote row in entry.rows) ...newWordsOf(row.note, row.off, names),
    ]) {
      if (names.named(word.id) != null) continue;
      LabelKind kind = kindOfSigil(word.sigil);
      names.add(kind, await insertLabel(db, kind, labelSpecOf(kind).store.draft(word.name)));
    }
  }
}

// Reads the notes of transactions that were just saved, makes the tags and people that they name, and writes the links.
// The caller saves the rows in the same database transaction.
Future<void> linkNotes(FinanceDatabase db, Iterable<String> transactionPks) async {
  List<EntryNotes> entries = await loadEntryNotes(db, transactionPks: transactionPks);
  if (entries.every((entry) =>
      entry.rows.every((row) => row.links.isEmpty && findNoteWords(row.note).isEmpty) &&
      findNoteWords(entry.sharedNote).isEmpty)) return;
  LabelNames names = await LabelNames.load(db);
  await createNamedLabels(db, entries, names);
  for (EntryNotes entry in entries) {
    entry.relink(names);
  }
  await writeLinks(db, [for (EntryNotes entry in entries) ...entry.rows]);
}

// Writes the links and the turned-off words of a transaction that a page just saved, in the same database transaction.
// `selected` holds the tags and people that the page read in the note. When one of them has another name by now, the note
// gets that name. The words of one that is gone are turned off.
Future<void> linkPageNote(
  FinanceDatabase db,
  String transactionPk, {
  required Set<String> off,
  required Iterable<Label> selected,
}) async {
  LabelNames names = await LabelNames.load(db);
  List<EntryNotes> entries = await loadEntryNotes(db, transactionPks: [transactionPk]);
  for (EntryNotes entry in entries) {
    for (RowNote row in entry.rows) {
      if (row.transactionPk != transactionPk) continue;
      row.off = {...off};
      for (Label label in selected) {
        row.text = noteAfterLabelChange(row.note, row.off, label, storedLabel(names, label));
      }
    }
    entry.relink(names);
  }
  await writeEntryNotes(db, entries);
}

// Sets the words of a transaction's note that are turned off. The caller saves the row.
Future<void> setOffWords(FinanceDatabase db, String transactionPk, Set<String> off) async {
  for (LabelKind kind in LabelKind.values) {
    await db.setDismissedHashtags(transactionPk, labelSpecOf(kind).hashtagKind, pksOfLinks(kind, off));
  }
}

Future<Set<String>> offWordsOfRow(FinanceDatabase db, String transactionPk) async =>
    (await offWordsOfRows(db, [transactionPk]))[transactionPk] ?? {};

// The links of each of the transactions that has some.
Future<Map<String, Set<String>>> linksOfRows(FinanceDatabase db, Iterable<String> transactionPks) async {
  Map<String, List<String>> tags = await db.getTagPksOfTransactions(transactionPks);
  Map<String, List<String>> people = await db.getPersonPksOfTransactions(transactionPks);
  return {
    for (String pk in {...tags.keys, ...people.keys})
      pk: linksOfPks(tags[pk] ?? const [], people[pk] ?? const []),
  };
}

// The turned-off words of each of the transactions that has some.
Future<Map<String, Set<String>>> offWordsOfRows(FinanceDatabase db, Iterable<String> transactionPks) async => {
  for (MapEntry<String, List<DismissedHashtag>> row
      in (await db.getDismissedHashtagsOfTransactions(transactionPks)).entries)
    row.key: {for (DismissedHashtag word in row.value) _offWordOf(word)},
};

String _offWordOf(DismissedHashtag word) =>
    wordId(word.kind == HashtagKind.tag ? tagSigil : personSigil, word.token);

// The words of a note that no tag or person has. They are turned off in a transaction that comes back after a deletion.
Future<Set<String>> unknownWordsOf(FinanceDatabase db, String note) async {
  LabelNames names = await LabelNames.load(db);
  return {for (String word in machineWordsOf(note)) if (names.named(word) == null) word};
}

// Finishes transactions that were just saved, in the same database transaction. `own` holds the links that each of them
// is to have by its own note, and `shared` the ones of the whole receipt. A note that lacks the word of one gets it. A
// full note doesn't, and its transaction then goes without the link. Then the notes decide.
Future<void> settleSavedNotes(
  FinanceDatabase db, {
  required Map<String, Set<String>> own,
  Set<String> shared = const {},
}) async {
  List<EntryNotes> entries = await loadEntryNotes(db, transactionPks: own.keys);
  LabelNames names = await LabelNames.load(db);
  (String, Set<String>) complete((String, Set<String>) text, Iterable<String> links) {
    var (String note, Set<String> off) = text;
    for (String link in links) {
      Label? label = names.linked(link);
      if (label == null) continue;
      String? next = withNoteWord(note, link[0], label.name, limit: NOTE_LIMIT);
      if (next == null) continue;
      note = next;
      off = {...off}..remove(wordId(link[0], labelKey(label.name)));
    }
    return (note, off);
  }

  for (EntryNotes entry in entries) {
    if (entry.isReceipt) {
      entry.sharedText = complete(entry.sharedText, shared);
    }
    Set<String> inReceipt = names.linksOf(entry.sharedNote, entry.sharedOff);
    for (RowNote row in entry.rows) {
      Set<String> wanted = {if (!entry.isReceipt) ...shared, ...?own[row.transactionPk]};
      row.text = complete(row.text, wanted.difference(inReceipt));
    }
  }
  await createNamedLabels(db, entries, names);
  for (EntryNotes entry in entries) {
    entry.relink(names);
  }
  await writeEntryNotes(db, entries);
}

// Returns the note with the words of the tags and people in `links` that it lacks, as far as it has room.
Future<String> noteWithLinks(FinanceDatabase db, String note, Set<String> links) async {
  if (links.isEmpty) return note;
  LabelNames names = await LabelNames.load(db);
  for (String link in links) {
    if (names.linked(link) case Label label) {
      note = withNoteWord(note, link[0], label.name, limit: NOTE_LIMIT) ?? note;
    }
  }
  return note;
}

// Writes the words of the tags and people that transactions have into their notes, for rows that left a receipt whose note
// had the words.
Future<void> keepLinksInNotes(FinanceDatabase db, Iterable<String> transactionPks) async {
  Map<String, Set<String>> links = {
    for (EntryNotes entry in await loadEntryNotes(db, transactionPks: transactionPks))
      for (RowNote row in entry.rows)
        if (row.links.isNotEmpty) row.transactionPk: row.links,
  };
  if (links.isNotEmpty) await settleSavedNotes(db, own: links);
}

// Turns off every word in the notes of transactions that were just saved with a text from a machine, such as a bank, so
// that no later edit makes a tag of one.
Future<void> turnOffNotes(FinanceDatabase db, Iterable<String> transactionPks) async {
  List<EntryNotes> entries = await loadEntryNotes(db, transactionPks: transactionPks);
  LabelNames names = LabelNames(const {});
  for (EntryNotes entry in entries) {
    entry.sharedOff = machineWordsOf(entry.sharedNote);
    for (RowNote row in entry.rows) {
      row.off = machineWordsOf(row.note);
    }
    entry.relink(names);
  }
  await writeEntryNotes(db, entries);
}

// Returns a note and its turned-off words after its tag or person `old` got the name of `now`, or after it went, which is
// null. A word that is left, also because the note has no room for the new name, is turned off.
(String, Set<String>) noteAfterLabelChange(String note, Set<String> off, Label old, Label? now) {
  String sigil = labelSpecOf(old.kind).sigil;
  String key = labelKey(old.name);
  String word = wordId(sigil, key);
  if (!_counts(note, off, word) || now != null && labelKey(now.name) == key) return (note, off);
  String? next = now == null ? null : withNoteWordRenamed(note, sigil, key, now.name);
  if (next == null || !_fits(next, note)) return (note, {...off, word});
  // The new word counts, also when the note had it turned off.
  return (next, {...off}..remove(wordId(sigil, labelKey(now!.name))));
}

// What happens to the notes when a tag is renamed or deleted (§4.5): their words change with it, or they stay and are
// turned off.
enum NotesChoice { edit, unlink }

// The saved notes that have the word of a tag or a person.
class LabelUse {
  const LabelUse(this.entries, this.word);
  final List<EntryNotes> entries;
  final String word;

  Iterable<String> get _notes => [
    for (EntryNotes entry in entries)
      for (var (String note, Set<String> off) in [
        if (entry.isReceipt) entry.sharedText,
        for (RowNote row in entry.rows) row.text,
      ])
        if (_counts(note, off, word)) note,
  ];

  // The number of notes. The note of a receipt counts once, whatever the number of its items.
  int get count => _notes.length;

  // How many of them have no room for `name` in place of the word. Those are unlinked instead.
  int fullFor(String name) =>
      _notes.where((note) => !_fits(withNoteWordRenamed(note, word[0], word.substring(1), name), note)).length;
}

// Whether a changed note may be stored. A note that was too long already may get shorter.
bool _fits(String next, String before) => next.length <= NOTE_LIMIT || next.length <= before.length;

// Returns the saved notes that have the word of `label`.
Future<LabelUse> useOfLabel(FinanceDatabase db, LabelKind kind, Label label) async {
  String word = wordId(labelSpecOf(kind).sigil, labelKey(label.name));
  List<String> linked = [
    for (QueryRow row in await db
        .customSelect(
          kind == LabelKind.tag
              ? "SELECT transaction_pk AS pk FROM transaction_to_tag_links WHERE tag_pk = ?"
              : "SELECT transaction_pk AS pk FROM transaction_to_person_links WHERE person_pk = ?",
          variables: [Variable<String>(label.pk)],
          readsFrom: {db.transactionToTagLinks, db.transactionToPersonLinks},
        )
        .get())
      ?row.readNullable<String>("pk"),
  ];
  return LabelUse([
    for (EntryNotes entry in await loadEntryNotes(db, transactionPks: linked))
      if (entry.hasWord(word)) entry,
  ], word);
}

// Changes the word of a label in the notes of `use`: `edit` returns the note with the change, or null to turn the word
// off in it. A word that is still there after the change is turned off too. Null for `edit` turns it off everywhere.
void _changeWord(LabelUse use, String? Function(String note)? edit, {String? newWord}) {
  (String, Set<String>) change((String, Set<String>) text) {
    var (String note, Set<String> off) = text;
    if (!_counts(note, off, use.word)) return (note, off);
    String? next = edit?.call(note);
    if (next == null || !_fits(next, note) || _counts(next, off, use.word)) return (note, {...off, use.word});
    // The new word counts, also when the note had it turned off.
    return (next, {for (String word in off) if (word != newWord) word});
  }

  for (EntryNotes entry in use.entries) {
    entry.sharedText = change(entry.sharedText);
    for (RowNote row in entry.rows) {
      row.text = change(row.text);
    }
  }
}

// Saves the changes of a tag or a person. When the name becomes another one, `choice` says what happens to the notes that
// have the old one. Case and accents make no other name, so such a change leaves the notes alone.
Future<void> updateLabel(
  FinanceDatabase db,
  LabelKind kind,
  Label label,
  LabelChanges changes, {
  NotesChoice choice = NotesChoice.edit,
}) => db.transaction(() async {
  label = storedLabel(await LabelNames.load(db), label) ?? label;
  String name = changes.name ?? label.name;
  String sigil = labelSpecOf(kind).sigil;
  if (labelKey(name) != labelKey(label.name)) {
    LabelUse use = await useOfLabel(db, kind, label);
    _changeWord(
      use,
      choice == NotesChoice.unlink
          ? null
          : (note) => withNoteWordRenamed(note, sigil, labelKey(label.name), name),
      newWord: wordId(sigil, labelKey(name)),
    );
    await saveLabel(db, kind, labelSpecOf(kind).store.changed(label, changes));
    await _writeRelinked(db, use.entries);
  } else {
    await saveLabel(db, kind, labelSpecOf(kind).store.changed(label, changes));
  }
});

// Deletes a tag or a person, and takes its words out of the notes or turns them off there.
Future<void> deleteLabel(
  FinanceDatabase db,
  LabelKind kind,
  Label label, {
  NotesChoice choice = NotesChoice.edit,
}) => db.transaction(() async {
  label = storedLabel(await LabelNames.load(db), label) ?? label;
  LabelUse use = await useOfLabel(db, kind, label);
  _changeWord(
    use,
    choice == NotesChoice.unlink
        ? null
        : (note) => withoutNoteWord(note, use.word[0], use.word.substring(1)),
  );
  kind == LabelKind.tag ? await db.deleteTag(label.pk) : await db.deletePerson(label.pk);
  await _writeRelinked(db, use.entries);
});

Future<void> _writeRelinked(FinanceDatabase db, List<EntryNotes> entries) async {
  LabelNames names = await LabelNames.load(db);
  for (EntryNotes entry in entries) {
    entry.relink(names);
  }
  await writeEntryNotes(db, entries, modifiedAt: DateTime.now());
}

// Returns how many receipts, and how many items of them, lose a tag or a person when it is taken off the transactions
// `transactionPks`, by its key. Counts the receipts whose note has the word and of which only some items are among them.
Future<Map<String, ({int receipts, int items})>> receiptsWithLabels(
  FinanceDatabase db,
  LabelKind kind,
  Iterable<String> transactionPks,
) async {
  Set<String> selected = transactionPks.toSet();
  LabelNames names = await LabelNames.load(db);
  Map<String, ({int receipts, int items})> found = {};
  for (EntryNotes entry in await loadEntryNotes(db, transactionPks: selected)) {
    if (!entry.isReceipt || entry.rows.every((row) => selected.contains(row.transactionPk))) continue;
    for (String pk in pksOfLinks(kind, names.linksOf(entry.sharedNote, entry.sharedOff))) {
      var (receipts: int receipts, items: int items) = found[pk] ?? (receipts: 0, items: 0);
      found[pk] = (receipts: receipts + 1, items: items + entry.rows.length);
    }
  }
  return found;
}

// What a change of the labels of several transactions did.
class LabelsChange {
  const LabelsChange({required this.changed, required this.full});
  // The transactions that changed. A receipt counts once.
  final int changed;
  // The ones without room for a word in their note. They stay as they are.
  final int full;
}

// Adds tags and people to the transactions `transactionPks` and takes others off them, in their notes (§4.9). What every
// item of a receipt gets goes into the note of the receipt.
Future<LabelsChange> changeLabelsOf(
  FinanceDatabase db,
  Iterable<String> transactionPks, {
  List<(LabelKind, Label)> add = const [],
  List<(LabelKind, Label)> remove = const [],
}) => db.transaction(() async {
  Set<String> selected = transactionPks.toSet();
  List<EntryNotes> entries = await loadEntryNotes(db, transactionPks: selected);
  LabelNames before = await LabelNames.load(db);
  remove = [for (var (LabelKind kind, Label label) in remove) (kind, storedLabel(before, label) ?? label)];
  int full = 0;
  for (EntryNotes entry in entries) {
    List<RowNote> rows = [for (RowNote row in entry.rows) if (selected.contains(row.transactionPk)) row];
    for (var (LabelKind kind, Label label) in remove) {
      String sigil = labelSpecOf(kind).sigil;
      String key = labelKey(label.name);
      if (_counts(entry.sharedNote, entry.sharedOff, sigil + key)) {
        entry.sharedNote = withoutNoteWord(entry.sharedNote, sigil, key);
      }
      for (RowNote row in rows) {
        if (_counts(row.note, row.off, sigil + key)) row.note = withoutNoteWord(row.note, sigil, key);
      }
    }
    bool hasRoom = true;
    for (var (LabelKind kind, Label label) in add) {
      String sigil = labelSpecOf(kind).sigil;
      String id = sigil + labelKey(label.name);
      if (_counts(entry.sharedNote, entry.sharedOff, id)) continue;
      if (entry.isReceipt && rows.length == entry.rows.length) {
        String? next = withNoteWord(entry.sharedNote, sigil, label.name, limit: NOTE_LIMIT);
        if (next == null) {
          hasRoom = false;
        } else {
          entry.sharedNote = next;
          entry.sharedOff = {...entry.sharedOff}..remove(id);
        }
        continue;
      }
      for (RowNote row in rows) {
        String? next = withNoteWord(row.note, sigil, label.name, limit: NOTE_LIMIT);
        if (next == null) {
          hasRoom = false;
        } else {
          row.note = next;
          row.off = {...row.off}..remove(id);
        }
      }
    }
    if (!hasRoom) full++;
  }
  LabelNames names = await LabelNames.load(db);
  for (EntryNotes entry in entries) {
    entry.relink(names);
  }
  await writeEntryNotes(db, entries, modifiedAt: DateTime.now());
  return LabelsChange(changed: entries.where((entry) => entry.changed).length, full: full);
});
