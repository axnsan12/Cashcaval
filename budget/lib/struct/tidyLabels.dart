import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/oldNoteNames.dart';
import 'package:budget/struct/settings.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

// Brings the notes and the tags and people of a database together (docs/features/tags-and-people.md §6.2 and §6.4): it
// reads the words of old notes, writes the words that are missing, gives names that can't be typed another spelling, and
// makes one of several tags with the same name. The first start after an upgrade runs it over everything, and a sync
// over what it brought.
//
// It is a cleanup that every device makes by itself: it leaves the modification times alone, and two devices with the
// same data come to the same result.

// The namespaces of the keys that follow from a name. Two devices that read the same notes make the same rows.
const String _personKeyNamespace = "6f0c2d4e-4f7a-5b1e-9c3a-7d2e8a1b5c90";
const String _tagKeyNamespace = "b7d5a1f2-3c86-5e0b-8f47-1a9c6e2d4b73";

// Returns the key that a tag or a person gets from the word of a note that names it.
String labelPkOfWord(LabelKind kind, String key) =>
    const Uuid().v5(kind == LabelKind.tag ? _tagKeyNamespace : _personKeyNamespace, key);

// The modification time of the tags and people that are made from old notes. It is older than any edit or deletion, so
// that a sync keeps what a user did to one on another device.
final DateTime labelFromNotesModified = DateTime.utc(2000);

// What `tidyLabels` did.
class TidyResult {
  int tagsCreated = 0;
  int peopleCreated = 0;
  // The transactions that got a tag or a person which they didn't have, and the ones whose note got a word that was
  // missing. A receipt counts once.
  int transactionsTagged = 0;
  int notesCompleted = 0;
  // The tags and people whose name had characters that a name can't have, such as a space or an emoji. The ones that went
  // into another one count as merged instead.
  int renamed = 0;
  // The tags and people that went into another one with the same name.
  int merged = 0;
  // The transactions that lost a tag or a person because their note has no room for the word.
  int full = 0;

  bool get isEmpty =>
      tagsCreated + peopleCreated + transactionsTagged + notesCompleted + renamed + merged + full == 0;

  Map<String, int> toJson() => {
    "tags": tagsCreated,
    "people": peopleCreated,
    "tagged": transactionsTagged,
    "completed": notesCompleted,
    "renamed": renamed,
    "merged": merged,
    "full": full,
  };

  static TidyResult? tryParse(String? json) {
    if (json == null) return null;
    try {
      Map<String, dynamic> map = jsonDecode(json);
      int read(String key) => (map[key] as num?)?.toInt() ?? 0;
      return TidyResult()
        ..tagsCreated = read("tags")
        ..peopleCreated = read("people")
        ..transactionsTagged = read("tagged")
        ..notesCompleted = read("completed")
        ..renamed = read("renamed")
        ..merged = read("merged")
        ..full = read("full");
    } catch (e) {
      return null;
    }
  }
}

// The part of the data that a sync brought, with what the two devices knew before it.
class TidyScope {
  TidyScope({
    this.transactionPks = const {},
    this.compositePks = const {},
    this.localNames = const {},
    this.otherNames = const {},
    this.links = const {},
  });

  // Transactions that can have a tag or a person: by their note, by a link, or by the receipt that they are an item of.
  final Set<String> transactionPks;
  final Set<String> compositePks;
  // The name that each tag and person had before the sync, by its link, on this device and on the other one. A note can
  // still have one of them after the tag was renamed, merged into another one or deleted.
  final Map<String, String> localNames;
  final Map<String, String> otherNames;
  // The links that the transactions had on the other device, by their key. The database lacks the ones to a tag that is
  // gone here.
  final Map<String, Set<String>> links;
}

// One name after the tidying: the label that stays, and the ones that go into it.
class _Merged {
  _Merged(this.kind, this.name, this.labels);
  final LabelKind kind;
  final String name;
  // The one that stays is first.
  final List<Label> labels;
  Label get kept => labels.first;
}

class _Plan {
  _Plan(this.merged, this.oldTagNames, this.oldPersonNames, this.names);
  final List<_Merged> merged;
  final OldNoteNames oldTagNames;
  final OldNoteNames oldPersonNames;
  // The labels that stay, under the names that they get.
  final LabelNames names;
  // The link that a link becomes.
  final Map<String, String> targets = {};
}

DateTime _modified(Label label) => label.dateTimeModified ?? DateTime.fromMillisecondsSinceEpoch(0);

// Returns the names that the labels of a kind get, by their keys. A name of which nothing can be typed gets one from the
// first four characters of the label's key, or from more of them when another label has the same.
Map<String, String> _newNames(LabelKind kind, List<Label> labels) {
  Map<String, String> names = {for (Label label in labels) label.pk: typableName(label.name)};
  String charactersOf(String pk) => pk.replaceAll(RegExp('[^0-9A-Za-z]'), '').toLowerCase();
  String prefix = kind == LabelKind.tag ? "tag_" : "person_";
  Map<String, String> unnamed = {
    for (MapEntry<String, String> name in names.entries) if (name.value.isEmpty) name.key: charactersOf(name.key),
  };
  if (unnamed.isEmpty) return names;
  Set<String> taken = {for (String name in names.values) labelKey(name)};
  unnamed.forEach((pk, characters) {
    String part = characters;
    for (int length = 4; length < characters.length; length *= 2) {
      part = characters.substring(0, length);
      if (!taken.contains(prefix + part) &&
          unnamed.entries.every((other) => other.key == pk || !other.value.startsWith(part))) break;
      part = characters;
    }
    names[pk] = prefix + part;
  });
  return names;
}

// Orders labels by their last change, and equal ones by their key, so that every device comes to the same order.
int _newestFirst(Label a, Label b) {
  int byTime = _modified(b).compareTo(_modified(a));
  return byTime != 0 ? byTime : a.pk.compareTo(b.pk);
}

// `oldNames` holds the names that the old notes can have, by their links. Without it they are the ones of the database.
Future<_Plan> _planOf(FinanceDatabase db, {Map<String, String>? oldNames}) async {
  Map<LabelKind, List<Label>> labels = {
    LabelKind.tag: [for (Tag tag in await db.select(db.tags).get()) TagLabel(tag)],
    LabelKind.person: [
      for (Person person in await db.select(db.people).get()) PersonLabel(person),
    ],
  };
  List<_Merged> merged = [];
  Map<LabelKind, List<(String, String)>> spellings = {for (LabelKind kind in LabelKind.values) kind: []};
  LabelNames names = LabelNames(const {});
  Map<String, String> targets = {};
  labels.forEach((kind, all) {
    Map<String, String> newNames = _newNames(kind, all);
    Map<String, List<Label>> byName = {};
    for (Label label in all) {
      byName.putIfAbsent(labelKey(newNames[label.pk]!), () => []).add(label);
    }
    for (List<Label> same in byName.values) {
      same.sort((a, b) => a.pk.compareTo(b.pk));
      _Merged group = _Merged(kind, newNames[(List.of(same)..sort(_newestFirst)).first.pk]!, same);
      merged.add(group);
      names.add(kind, labelSpecOf(kind).store.changed(group.kept, LabelChanges(name: group.name)));
      for (Label label in same) {
        if (oldNames == null) spellings[kind]!.add((label.name, group.name));
        targets[linkId(kind, label.pk)] = linkId(kind, group.kept.pk);
      }
    }
  });
  oldNames?.forEach((link, name) {
    String newName = typableName(name);
    if (newName.isNotEmpty) spellings[kindOfSigil(link[0])]!.add((name, newName));
  });
  return _Plan(
    merged,
    OldNoteNames(tagSigil, spellings[LabelKind.tag]!),
    OldNoteNames(personSigil, spellings[LabelKind.person]!),
    names,
  )..targets.addAll(targets);
}

// Tidies the whole database, or what `scope` names. `oldData` says that the notes come from a version up to 7.3.0,
// where a tag could be without its word and a word without its tag. Otherwise the notes decide alone.
//
// The names change last, once all notes are written. `onNotesDone` runs before that, and `notesDone` says that a run
// before came that far: reading the notes with the old rules again would find names with spaces in them that nobody wrote.
//
// A sync calls it inside its own database transaction, so `scope` leaves the stored filters to the caller.
Future<TidyResult> tidyLabels(
  FinanceDatabase db, {
  TidyScope? scope,
  bool oldData = true,
  TidyResult? before,
  bool notesDone = false,
  Future<void> Function()? onNotesDone,
  Future<void> Function(TidyResult result)? onPage,
  void Function(double progress)? onProgress,
}) async {
  TidyResult result = before ?? TidyResult();
  _Plan plan = await _planOf(db, oldNames: scope?.otherNames);
  _Tidier tidier = _Tidier(db, plan, scope, oldData, result);
  if (!notesDone) {
    await _tidyNotes(tidier, onPage: onPage, onProgress: onProgress);
    await onNotesDone?.call();
  }
  Map<String, String> moved = await db.transaction(tidier.finish);
  if (scope != null) return result;
  if (moved.isNotEmpty) await followInStoredFilters(moved);
  db.notifyUpdates({for (TableInfo table in tidiedTables(db)) TableUpdate(table.actualTableName)});
  return result;
}

// The tables that the tidying writes.
List<TableInfo> tidiedTables(FinanceDatabase db) => [
  db.tags,
  db.people,
  db.transactions,
  db.compositeTransactions,
  db.transactionToTagLinks,
  db.transactionToPersonLinks,
  db.transactionDismissedHashtags,
];

Future<void> _tidyNotes(
  _Tidier tidier, {
  Future<void> Function(TidyResult result)? onPage,
  void Function(double progress)? onProgress,
}) async {
  FinanceDatabase db = tidier.db;
  _Plan plan = tidier.plan;
  await tidier.load();
  // The entries with a name that no tag or person has wait for the others, because its most used spelling counts.
  Map<String, Map<String, int>> spellings = {};
  List<_Page> waiting = [];
  bool countNewNames(EntryNotes entry) {
    List<NoteWord> words = [
      ...newWordsOf(entry.sharedNote, entry.sharedOff, plan.names),
      for (RowNote row in entry.rows) ...newWordsOf(row.note, row.off, plan.names),
    ];
    for (NoteWord word in words) {
      Map<String, int> counts = spellings.putIfAbsent(word.id, () => {});
      counts[word.name] = (counts[word.name] ?? 0) + 1;
    }
    return words.isNotEmpty;
  }

  int done = 0;
  Future<void> tidy(_Page page, {bool namesAreMade = false}) async {
    List<EntryNotes> later = [];
    // Reads the notes in the transaction that writes them, so that it never writes one back that has changed since.
    await db.transaction(() async {
      List<EntryNotes> ready = [];
      for (EntryNotes entry in await tidier.entriesOf(page)) {
        tidier.read(entry);
        if (!namesAreMade && countNewNames(entry)) {
          later.add(entry);
        } else {
          tidier.settle(entry);
          ready.add(entry);
        }
      }
      await writeEntryNotes(db, ready);
    });
    if (later.isNotEmpty) waiting.add(_Page.of(later));
    await onPage?.call(tidier.result);
    done++;
    onProgress?.call(done / (tidier.pages.length + waiting.length));
    // Lets the interface draw between the pages.
    if (tidier.scope == null) await Future<void>.delayed(Duration.zero);
  }

  for (_Page page in tidier.pages) {
    await tidy(page);
  }
  if (waiting.isEmpty) return;
  await db.transaction(() => tidier.create(spellings));
  await onPage?.call(tidier.result);
  for (_Page page in List.of(waiting)) {
    await tidy(page, namesAreMade: true);
  }
}

const int _pageSize = 500;

Iterable<List<String>> _pagesOf(List<String> pks) sync* {
  for (int start = 0; start < pks.length; start += _pageSize) {
    yield pks.sublist(start, start + _pageSize > pks.length ? pks.length : start + _pageSize);
  }
}

// The keys of up to `_pageSize` receipts, or of as many other transactions.
class _Page {
  const _Page({this.compositePks = const [], this.transactionPks = const []});

  _Page.of(List<EntryNotes> entries)
    : compositePks = [for (EntryNotes entry in entries) ?entry.compositePk],
      transactionPks = [
        for (EntryNotes entry in entries)
          if (!entry.isReceipt) entry.rows.single.transactionPk,
      ];

  final List<String> compositePks;
  final List<String> transactionPks;
}

class _Tidier {
  _Tidier(this.db, this.plan, this.scope, this.oldData, this.result);

  final FinanceDatabase db;
  final _Plan plan;
  final TidyScope? scope;
  final bool oldData;
  final TidyResult result;

  // The words in the notes of the bank rows that are linked to an entry, by the entry.
  final Map<String, Set<String>> _bankWords = {};
  // The keys of the tags and people that a user deleted.
  final Set<String> _deleted = {};
  // The label whose key follows from a word that names nothing, by the word: an earlier run made it from that word, and a
  // user renamed it.
  final Map<String, Label?> _renamed = {};
  // The links of the tags and people that had another name before the sync, by the word of that name, in order.
  final Map<String, List<String>> _oldWords = {};
  // The words of the tags and people that were deleted.
  final Set<String> _goneWords = {};
  // The label that has the name of one that went into it, by the link of the one that is gone.
  final Map<String, String> _successors = {};
  // What there is to tidy: the receipts first, because reading one brings all of its items. Without a scope, every receipt
  // and the other transactions that have a word or a link. With one, only what can have a tag or a person.
  final List<_Page> pages = [];

  Future<void> load() async {
    for (DeleteLog log in await (db.select(db.deleteLogs)
          ..where((l) => l.type.isInValues([DeleteLogType.Tag, DeleteLogType.Person])))
        .get()) {
      _deleted.add(linkId(log.type == DeleteLogType.Tag ? LabelKind.tag : LabelKind.person, log.entryPk));
    }
    if (oldData) {
      for (String table in ["external_matches", "external_match_decisions"]) {
        for (QueryRow row in await db
            .customSelect(
              "SELECT m.entry_ref AS entry, x.note AS note FROM $table m "
              "JOIN external_transactions x ON x.external_transaction_pk = m.external_transaction_fk "
              "WHERE m.entry_ref IS NOT NULL AND (x.note LIKE '%#%' OR x.note LIKE '%@%')",
            )
            .get()) {
          _bankWords.putIfAbsent(row.read<String>("entry"), () => {}).addAll([
            for (NoteWord word in findNoteWords(row.read<String>("note"))) word.id,
          ]);
        }
      }
    }
    if (scope == null) {
      Future<List<String>> read(String sql) async =>
          [for (QueryRow row in await db.customSelect(sql).get()) row.read<String>("pk")];
      _addPages(
        await read("SELECT composite_pk AS pk FROM composite_transactions ORDER BY pk"),
        await read(
        "SELECT transaction_pk AS pk FROM transactions "
        "WHERE (composite_fk IS NULL OR composite_fk NOT IN (SELECT composite_pk FROM composite_transactions)) "
        "AND (note LIKE '%#%' OR note LIKE '%@%' "
        "OR transaction_pk IN (SELECT transaction_pk FROM transaction_to_tag_links) "
        "OR transaction_pk IN (SELECT transaction_pk FROM transaction_to_person_links)) ORDER BY pk",
        ),
      );
    }
    if (scope case TidyScope scope) {
      _compareNames(scope);
      // The other transactions of a tag whose name changed have to be read too.
      Set<String> changed = {
        for (List<String> links in _oldWords.values) ...links,
        for (_Merged group in plan.merged)
          for (Label label in group.labels)
            if (label.name != group.name && !isTypableName(label.name)) linkId(group.kind, label.pk),
      };
      Set<String> rows = {...scope.transactionPks};
      for (LabelKind kind in LabelKind.values) {
        rows.addAll(await _transactionsOf(kind, pksOfLinks(kind, changed)));
      }
      Map<String, String> receipts = await _receiptsOf(rows);
      _addPages(
        {
          ...await _withWordsOrLinks({...scope.compositePks, ...receipts.values}),
          for (MapEntry<String, String> item in receipts.entries)
            if (scope.links[item.key]?.isNotEmpty == true) item.value,
        }.toList()..sort(),
        rows.where((pk) => !receipts.containsKey(pk)).toList()..sort(),
      );
    }
  }

  void _addPages(List<String> compositePks, List<String> transactionPks) => pages.addAll([
    for (List<String> page in _pagesOf(compositePks)) _Page(compositePks: page),
    for (List<String> page in _pagesOf(transactionPks)) _Page(transactionPks: page),
  ]);

  // Finds out what became of the tags and people that the two devices had before a sync.
  void _compareNames(TidyScope scope) {
    for (String link in {...scope.localNames.keys, ...scope.otherNames.keys}.toList()..sort()) {
      String kept = plan.targets[link] ?? link;
      Label? label = plan.names.linked(kept);
      for (String name in {?scope.localNames[link], ?scope.otherNames[link]}) {
        String typed = typableName(name);
        if (typed.isEmpty) continue;
        String word = wordId(link[0], labelKey(typed));
        if (label != null) {
          if (labelKey(label.name) != labelKey(typed)) _oldWords.putIfAbsent(word, () => []).add(kept);
        } else if (plan.names.named(word) case Label successor) {
          _successors[link] = linkId(kindOfSigil(link[0]), successor.pk);
        } else {
          _goneWords.add(word);
        }
      }
    }
  }

  Future<List<String>> _transactionsOf(LabelKind kind, List<String> pks) async => [
    for (List<String> page in _pagesOf(pks))
      for (QueryRow row in await db
          .customSelect(
            "SELECT transaction_pk AS pk FROM ${_linkTable(kind)} "
            "WHERE ${_linkColumn(kind)} IN (${List.filled(page.length, "?").join(", ")})",
            variables: [for (String pk in page) Variable<String>(pk)],
          )
          .get())
        ?row.readNullable<String>("pk"),
  ];

  // The receipt of each transaction that is an item of one.
  Future<Map<String, String>> _receiptsOf(Set<String> transactionPks) async => {
    for (List<String> page in _pagesOf(transactionPks.toList()))
      for (QueryRow row in await db
          .customSelect(
            "SELECT t.transaction_pk AS pk, c.composite_pk AS receipt FROM transactions t "
            "JOIN composite_transactions c ON c.composite_pk = t.composite_fk "
            "WHERE t.transaction_pk IN (${List.filled(page.length, "?").join(", ")})",
            variables: [for (String pk in page) Variable<String>(pk)],
          )
          .get())
        row.read<String>("pk"): row.read<String>("receipt"),
  };

  // The receipts among `compositePks` whose note, or an item, has a word or a link.
  Future<List<String>> _withWordsOrLinks(Set<String> compositePks) async => [
    for (List<String> page in _pagesOf(compositePks.toList()))
      for (QueryRow row in await db
          .customSelect(
            "SELECT composite_pk AS pk FROM composite_transactions c "
            "WHERE composite_pk IN (${List.filled(page.length, "?").join(", ")}) "
            "AND (note LIKE '%#%' OR note LIKE '%@%' "
            "OR EXISTS (SELECT 1 FROM transactions t WHERE t.composite_fk = c.composite_pk "
            "AND (t.note LIKE '%#%' OR t.note LIKE '%@%' "
            "OR EXISTS (SELECT 1 FROM transaction_to_tag_links l WHERE l.transaction_pk = t.transaction_pk) "
            "OR EXISTS (SELECT 1 FROM transaction_to_person_links l WHERE l.transaction_pk = t.transaction_pk))))",
            variables: [for (String pk in page) Variable<String>(pk)],
          )
          .get())
        row.read<String>("pk"),
  ];

  // Whether the links of an entry count without their words: those of old data, and those of an item whose receipt is gone
  // on this device. The item had them by the note of the receipt.
  bool _linksCount(EntryNotes entry) => oldData || entry.lostReceipt;

  // Reads the entries of a page. A transaction whose links count keeps the tag that went into another one here.
  Future<List<EntryNotes>> entriesOf(_Page page) async {
    Set<String> transactionPks = {...page.transactionPks};
    List<EntryNotes> entries = [
      for (EntryNotes entry
          in await loadEntryNotes(db, transactionPks: transactionPks, compositePks: page.compositePks))
        // The other items of a receipt that is gone come along, and have a page of their own when they are to be tidied.
        if (entry.isReceipt || transactionPks.contains(entry.rows.single.transactionPk)) entry,
    ];
    if (_successors.isNotEmpty) {
      for (EntryNotes entry in entries.where(_linksCount)) {
        for (RowNote row in entry.rows) {
          Set<String> links = scope?.links[row.transactionPk] ?? const {};
          row.links = {...row.links, for (String link in links) ?_successors[link]};
        }
      }
    }
    return entries;
  }

  // Reads the notes of an entry the way the version that wrote them did: gives the old spellings of names the new ones,
  // and finds the words that are turned off.
  void read(EntryNotes entry) {
    Map<RowNote, Set<String>> stored = {for (RowNote row in entry.rows) row: row.off};
    Set<String> bank = {
      if (entry.compositePk case String pk) ...?_bankWords[storedEntryRef(CashcavalEntryRef(compositePk: pk))],
    };
    entry.sharedText = _read(
      entry.sharedNote,
      entry.sharedOff,
      links: {for (RowNote row in entry.rows) ...row.links},
      machineWords: bank,
    );
    for (RowNote row in entry.rows) {
      row.text = _read(
        row.note,
        row.off,
        links: row.links,
        machineWords: {
          ...bank,
          ...?_bankWords[storedEntryRef(CashcavalEntryRef(transactionPk: row.transactionPk))],
        },
      );
    }
    if (!oldData || !entry.isReceipt) return;
    // A transaction that was split into items left its note to the receipt, and the words that were turned off in it to
    // one of the items.
    Set<String> linked = _kept({for (RowNote row in entry.rows) ...row.links});
    for (NoteWord word in findNoteWords(entry.sharedNote)) {
      if (plan.names.named(word.id) case Label label when linked.contains(linkId(label.kind, label.pk))) continue;
      List<String> forms = [word.id, ..._oldForms(entry.sharedNote, word)];
      if (entry.rows.any((row) =>
          forms.any(stored[row]!.contains) && !findNoteWords(row.note).any((other) => other.id == word.id))) {
        entry.sharedOff = {...entry.sharedOff, word.id};
      }
    }
  }

  // The links with the label that stays in place of each one that goes into it.
  Set<String> _kept(Set<String> links) => {for (String link in links) plan.targets[link] ?? link};

  (String, Set<String>) _read(
    String note,
    Set<String> stored, {
    required Set<String> links,
    required Set<String> machineWords,
  }) {
    if (!canHaveNoteWords(note)) return (note, {});
    Set<String> off = {...stored};
    if (oldData) {
      note = plan.oldTagNames.respell(note, off);
      note = plan.oldPersonNames.respell(note, off);
    }
    Set<String> linked = _kept(links);
    for (NoteWord word in findNoteWords(note)) {
      if (off.contains(word.id) || plan.names.named(word.id) != null) continue;
      Label? renamed;
      // A tag that one of the devices renamed. The note of a receipt can be newer than the items, which then no longer
      // have the tag, so the word counts without a link.
      if (_oldWords[word.id] case List<String> named) {
        renamed = plan.names.linked(named.firstWhere(linked.contains, orElse: () => named.first));
      } else if (oldData) {
        renamed = _renamed.putIfAbsent(word.id, () => _madeFrom(word));
      }
      if (renamed != null) note = _renamedIn(note, off, renamed, word);
    }
    Set<String> now = {};
    for (NoteWord word in findNoteWords(note)) {
      Label? label = plan.names.named(word.id);
      bool declined = off.contains(word.id) || oldData && _oldForms(note, word).any(off.contains);
      // A tag that the transaction has counts also when a bank wrote the word.
      bool hasIt = label != null && linked.contains(linkId(kindOfSigil(word.sigil), label.pk));
      if (declined ||
          !hasIt && machineWords.contains(word.id) ||
          label == null && (_goneWords.contains(word.id) || _wasDeleted(word))) {
        now.add(word.id);
      }
    }
    return (note, now);
  }

  // The forms in which a version up to 7.3.0 stored the word when a user turned it off. It read "@dan's" as one word.
  Iterable<String> _oldForms(String note, NoteWord word) => [
    word.sigil + oldLabelKey(word.name),
    if (note.length >= word.end + 2 && "'’".contains(note[word.end]))
      word.sigil + oldLabelKey(note.substring(word.start + 1, word.end + 2)),
  ];

  // Returns the note with the name of `label` in place of `word`. A note that has no room for it gets the word turned off.
  String _renamedIn(String note, Set<String> off, Label label, NoteWord word) {
    String next = withNoteWordRenamed(note, word.sigil, word.key, label.name);
    if (next.length > NOTE_LIMIT && next.length > note.length) {
      off.add(word.id);
      return note;
    }
    return next;
  }

  List<String> _pksFrom(NoteWord word) => [
    labelPkOfWord(kindOfSigil(word.sigil), word.key),
    // Versions from 1005 on made people from the notes under the key of the old form.
    if (word.sigil == personSigil) labelPkOfWord(LabelKind.person, oldLabelKey(word.name)),
  ];

  Label? _madeFrom(NoteWord word) {
    for (String pk in _pksFrom(word)) {
      String link = word.sigil + pk;
      Label? label = plan.names.linked(plan.targets[link] ?? link);
      if (label != null) return label;
    }
    return null;
  }

  bool _wasDeleted(NoteWord word) =>
      _deleted.isNotEmpty && _pksFrom(word).any((pk) => _deleted.contains(word.sigil + pk));

  // Makes the tags and people that the notes name. `spellings` counts how often each spelling of a word is used.
  Future<void> create(Map<String, Map<String, int>> spellings) async {
    for (String id in spellings.keys.toList()..sort()) {
      Map<String, int> counts = spellings[id]!;
      List<String> byUse = counts.keys.toList()
        ..sort((a, b) {
          int byCount = counts[b]!.compareTo(counts[a]!);
          return byCount != 0 ? byCount : a.compareTo(b);
        });
      LabelKind kind = kindOfSigil(id[0]);
      String key = id.substring(1);
      String pk = labelPkOfWord(kind, key);
      // A tag keeps the key of its first word after a user renamed it. No word has a space, so the next key is free for
      // this one alone.
      for (int i = 2; plan.targets.containsKey(linkId(kind, pk)) || plan.names.linked(linkId(kind, pk)) != null; i++) {
        pk = labelPkOfWord(kind, "$key $i");
      }
      Label made = labelSpecOf(kind).store.draft(byUse.first, pk: pk);
      plan.names.add(kind, await insertLabel(db, kind, made, modifiedAt: labelFromNotesModified));
      kind == LabelKind.tag ? result.tagsCreated++ : result.peopleCreated++;
    }
  }

  // Brings the notes and the links of an entry together, after `read`. The notes decide, except where the links count
  // without their words, which then get written.
  void settle(EntryNotes entry) {
    if (!_linksCount(entry)) return entry.relink(plan.names);
    // The tags and people of each row as they are now. Those that are gone don't count.
    Map<RowNote, Set<String>> before = {
      for (RowNote row in entry.rows)
        row: {
          for (String link in row.links)
            if (plan.names.linked(plan.targets[link] ?? link) != null) plan.targets[link] ?? link,
        },
    };
    if (entry.rows.length > 1) {
      // A word of the receipt's note whose tag some items lack: a user took it off them.
      for (String link in plan.names.linksOf(entry.sharedNote, entry.sharedOff)) {
        List<RowNote> having = [for (RowNote row in entry.rows) if (before[row]!.contains(link)) row];
        if (having.isEmpty || having.length == entry.rows.length) continue;
        Label label = plan.names.linked(link)!;
        entry.sharedOff = {...entry.sharedOff, wordId(link[0], labelKey(label.name))};
      }
    }
    Set<String> shared = plan.names.linksOf(entry.sharedNote, entry.sharedOff);
    bool completed = false;
    bool full = false;
    Set<String> missing(RowNote row) => before[row]!.difference({
      ...shared,
      ...plan.names.linksOf(row.note, row.off),
    });
    String? withWord(String note, String link) =>
        withNoteWord(note, link[0], plan.names.linked(link)!.name, limit: NOTE_LIMIT);

    if (entry.isReceipt && entry.rows.isNotEmpty) {
      // What all items have goes into the receipt's note.
      Set<String> all = entry.rows.map(missing).reduce((a, b) => a.intersection(b));
      for (String link in _inOrder(all)) {
        String word = wordId(link[0], labelKey(plan.names.linked(link)!.name));
        if (entry.sharedOff.contains(word)) continue;
        String? next = withWord(entry.sharedNote, link);
        if (next == null) continue;
        entry.sharedNote = next;
        shared.add(link);
        completed = true;
      }
    }
    for (RowNote row in entry.rows) {
      for (String link in _inOrder(missing(row))) {
        String? next = withWord(row.note, link);
        if (next == null) {
          full = true;
          continue;
        }
        row.off = {...row.off}..remove(wordId(link[0], labelKey(plan.names.linked(link)!.name)));
        row.note = next;
        completed = true;
      }
    }
    entry.relink(plan.names);
    if (entry.rows.any((row) => row.links.difference(before[row]!).isNotEmpty)) result.transactionsTagged++;
    if (completed) result.notesCompleted++;
    if (full) result.full++;
  }

  // The words that are added to a note go tags first, by name, so that every device writes the same text.
  List<String> _inOrder(Set<String> links) => links.toList()
    ..sort((a, b) {
      int byKind = a[0].compareTo(b[0]);
      if (byKind != 0) return byKind;
      return labelKey(plan.names.linked(a)!.name).compareTo(labelKey(plan.names.linked(b)!.name));
    });

  // Writes the new names, and makes one of the tags and people with the same name. Reads them again, because one can have
  // changed since the start. Returns the link that takes the place of each one that is gone.
  Future<Map<String, String>> finish() async {
    Map<String, String> moved = {};
    for (_Merged group in (await _planOf(db)).merged) {
      Label kept = group.kept;
      Label settled = _settled(group);
      if (!isTypableName(kept.name)) result.renamed++;
      if (!sameLabel(kept, settled)) await saveLabel(db, group.kind, settled, modifiedAt: _modified(settled));
      for (Label label in group.labels.skip(1)) {
        moved[linkId(group.kind, label.pk)] = linkId(group.kind, kept.pk);
        await _mergeInto(group.kind, label, kept.pk);
        result.merged++;
      }
    }
    return moved;
  }

  Future<void> _mergeInto(LabelKind kind, Label label, String pk) async {
    String table = _linkTable(kind);
    String column = _linkColumn(kind);
    List<Variable> variables = [Variable<String>(pk), Variable<String>(label.pk)];
    // The transactions carry their links in a sync, so they count as changed.
    await db.customUpdate(
      "UPDATE transactions SET note = note WHERE transaction_pk IN (SELECT transaction_pk FROM $table WHERE $column = ?)",
      variables: [variables.last],
    );
    await db.customUpdate("UPDATE OR IGNORE $table SET $column = ? WHERE $column = ?", variables: variables);
    await db.customUpdate("DELETE FROM $table WHERE $column = ?", variables: [variables.last]);
    // The deletion is as old as the last change of the tag. A later change on another device wins over it, and the next
    // merge takes that one in.
    await db.into(db.deleteLogs).insert(
      DeleteLogsCompanion.insert(
        entryPk: label.pk,
        type: kind == LabelKind.tag ? DeleteLogType.Tag : DeleteLogType.Person,
        dateTimeModified: Value(_modified(label)),
      ),
    );
    kind == LabelKind.tag
        ? await (db.delete(db.tags)..where((t) => t.tagPk.equals(label.pk))).go()
        : await (db.delete(db.people)..where((t) => t.personPk.equals(label.pk))).go();
  }
}

String _linkTable(LabelKind kind) =>
    kind == LabelKind.tag ? "transaction_to_tag_links" : "transaction_to_person_links";
String _linkColumn(LabelKind kind) => kind == LabelKind.tag ? "tag_pk" : "person_pk";

// The label that stays, with what the ones of the same name bring: the name of the newest one, the newest colour and
// the newest icon that there is. It is archived when all of them are.
Label _settled(_Merged group) {
  List<Label> newest = List.of(group.labels)..sort(_newestFirst);
  Label? coloured = newest.where((label) => label.colour != null).firstOrNull;
  Label? pictured = newest
      .where((label) => label.iconName != null || label.emojiIconName != null)
      .firstOrNull;
  return settledLabel(
    group.kept,
    name: group.name,
    colour: coloured?.colour,
    iconName: pictured?.iconName,
    emojiIconName: pictured?.emojiIconName,
    archived: group.labels.every((label) => label.archived),
    order: group.labels.map((label) => label.order).reduce((a, b) => a < b ? a : b),
    modifiedAt: _modified(newest.first),
  );
}

// The settings that hold the filters of a page, which name tags and people by their keys.
const List<String> storedFilterSettings = [
  "searchTransactionsSetFiltersString",
  "allSpendingSetFiltersString",
  "transactionsListPageSetFiltersString",
  "calendarPageSetFiltersString",
];

// Puts the new links in the stored filters. `moved` holds the link that takes the place of each one that is gone, or an
// empty text when none does.
Future<void> followInStoredFilters(Map<String, String> moved) async {
  if (settingsAreReadOnly) return;
  for (String setting in storedFilterSettings) {
    Object? stored = appStateSettings[setting];
    if (stored is! String) continue;
    String next = stored;
    moved.forEach((from, to) {
      String field = from[0] == tagSigil ? "tagPks" : "personPks";
      String part(String link) => "$field:-:${link.substring(1)}:-:";
      if (!next.contains(part(from))) return;
      next = next.replaceAll(part(from), to.isEmpty || next.contains(part(to)) ? "" : part(to));
    });
    if (next != stored) await updateSettings(setting, next, updateGlobalState: false);
  }
}

// Takes the tags and people that are gone out of the stored filters. A background sync can't write the settings when it
// merges or deletes one.
Future<void> dropGoneFromStoredFilters(FinanceDatabase db) async {
  RegExp part = RegExp(r'(tagPks|personPks):-:(.*?):-:');
  Set<String> named = {
    for (String setting in storedFilterSettings)
      if (appStateSettings[setting] case String stored)
        for (RegExpMatch match in part.allMatches(stored))
          (match[1] == "tagPks" ? tagSigil : personSigil) + match[2]!,
  };
  if (named.isEmpty) return;
  LabelNames names = await LabelNames.load(db);
  await followInStoredFilters({
    for (String link in named) if (names.linked(link) == null) link: "",
  });
}

// Set by an upgrade, and cleared once the pass is through. It belongs to this device and isn't part of a backup.
const String labelsFromNotesPendingKey = "labelsFromNotesPending";
// Set once the pass has written all notes and only the names are left. An app that ends right after the names were
// written, with the flag above still set, then goes on from there.
const String labelsFromNotesWrittenKey = "labelsFromNotesWritten";
// What the pass did, for the card on Home, until the user has seen it.
const String labelsFromNotesResultKey = "labelsFromNotesResult";

// Asks for the pass over all notes at this start. A fresh install doesn't call it.
Future<void> markLabelsFromNotesPending() async {
  try {
    await sharedPreferences.remove(labelsFromNotesWrittenKey);
    await sharedPreferences.setBool(labelsFromNotesPendingKey, true);
    await sharedPreferences.remove(labelsFromNotesResultKey);
    // The flags of schema versions 1005 to 1017, which this pass takes the place of.
    await sharedPreferences.remove("peopleFromNotesPending");
    await sharedPreferences.remove("tagsFromNotesOfferPending");
  } catch (e) {
    print("Could not set the notes flag: " + e.toString());
  }
}

bool get labelsFromNotesPending => sharedPreferences.getBool(labelsFromNotesPendingKey) ?? false;

TidyResult? get labelsFromNotesResult =>
    TidyResult.tryParse(sharedPreferences.getString(labelsFromNotesResultKey));

// The pass over all notes fails, so nothing may be synced (`syncWithStorage`).
class OldNotesUnreadException implements Exception {
  @override
  String toString() => "The tags in the old notes could not be read";
}

// Runs the pass over all notes when an upgrade asked for it. A pass that the end of the app cuts off starts again at the
// next start, and adds to the counts from before.
Future<void> tidyLabelsIfPending(FinanceDatabase db, {void Function(double progress)? onProgress}) async {
  if (!labelsFromNotesPending) return;
  Stopwatch watch = Stopwatch()..start();
  try {
    Future<void> store(TidyResult result) =>
        sharedPreferences.setString(labelsFromNotesResultKey, jsonEncode(result.toJson()));
    TidyResult result = await tidyLabels(
      db,
      before: labelsFromNotesResult,
      notesDone: sharedPreferences.getBool(labelsFromNotesWrittenKey) ?? false,
      onNotesDone: () => sharedPreferences.setBool(labelsFromNotesWrittenKey, true),
      onPage: store,
      onProgress: onProgress,
    );
    if (result.isEmpty) {
      await sharedPreferences.remove(labelsFromNotesResultKey);
    } else {
      await store(result);
    }
    await sharedPreferences.setBool(labelsFromNotesPendingKey, false);
    await sharedPreferences.remove(labelsFromNotesWrittenKey);
    print("Read the tags and people of the notes in ${watch.elapsedMilliseconds} ms: ${result.toJson()}");
  } catch (e, stackTrace) {
    print("Error reading the tags and people of the notes: $e\n$stackTrace");
  }
}
