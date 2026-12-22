import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

// Reads the `#tags` and `@people` of the notes that already exist, for the offer of tags and for the
// pass that adds people after an upgrade (docs/features/tags-and-people.md §4.7, §5.4 and §6.4).
// The scans write nothing. A note is never changed.

// The device-local flags that the upgrade sets in SharedPreferences. They are not part of the settings
// that sync or back up.
const String peopleFromNotesPendingKey = "peopleFromNotesPending";
const String tagsFromNotesOfferPendingKey = "tagsFromNotesOfferPending";

// The rows a scan reads at a time.
const int scanPageSize = 500;

// A new tag is offered when it appears in at least this many transactions.
const int minTransactionsForNewTag = 2;

// Transactions that make a tag run take a safety snapshot first from this many on.
const int tagRunSnapshotThreshold = 20;

// The place of a word in a note that a scan found.
class ScanHit {
  const ScanHit({
    required this.transactionPk,
    required this.title,
    required this.date,
    required this.walletPk,
    required this.amount,
    required this.note,
    required this.matchStart,
    required this.matchEnd,
  });

  final String transactionPk;
  final String title;
  final DateTime date;
  final String walletPk;
  final double amount;
  final String note;
  final int matchStart;
  final int matchEnd;
}

// All the transactions that name one tag or person.
class ScanGroup {
  ScanGroup({required this.key, required this.name, this.existingPk});

  // The folded words, which is what two spellings share.
  final String key;
  // The name to show: the label's own, or the spelling used most often.
  String name;
  // The key of the tag or person that has this name, or null for a name that no label has yet.
  final String? existingPk;
  final List<ScanHit> hits = [];

  bool get isNew => existingPk == null;
}

class NoteScan {
  NoteScan({
    required this.kind,
    required this.transactionCount,
    required this.rowsWithSigil,
    required this.groups,
    required this.ignored,
    this.leftOut = const [],
  });

  final LabelKind kind;
  // The transactions of the database.
  final int transactionCount;
  // The transactions whose note has the sigil of the kind.
  final int rowsWithSigil;
  // Every group that can be linked or offered, existing labels first and then new names by count.
  final List<ScanGroup> groups;
  // The words left out that are not names, such as a lone `#` followed by a symbol.
  final int ignored;
  // The new tags that appear once and are not offered.
  final List<ScanGroup> leftOut;

  // The number of marks left out: the words that are not names, and the uses of names that appear once.
  int get leftOutCount => ignored + leftOut.fold(0, (n, g) => n + g.hits.length);

  // The groups of labels that already exist.
  List<ScanGroup> get existing => [
    for (ScanGroup group in groups)
      if (!group.isNew && group.hits.isNotEmpty) group,
  ];

  // The names that no label has, offered when they appear often enough.
  List<ScanGroup> get offered => [
    for (ScanGroup group in groups)
      if (group.isNew && _isOffered(group)) group,
  ];

  bool _isOffered(ScanGroup group) =>
      kind == LabelKind.person || group.hits.length >= minTransactionsForNewTag;

  // The number of transactions that existing labels would be linked to, and the number of labels.
  int get existingTransactionCount =>
      existing.expand((g) => g.hits.map((h) => h.transactionPk)).toSet().length;
}

// What the user ticked in the preview and the review list: the new names to create, the groups to
// skip, and single transactions to skip.
class ScanSelection {
  ScanSelection({
    Set<String>? skippedGroups,
    Set<String>? skippedPairs,
    required this.createKeys,
  }) : skippedGroups = skippedGroups ?? {},
       skippedPairs = skippedPairs ?? {};

  // The keys of the new names to create. An unticked new name is left out with its transactions.
  final Set<String> createKeys;
  final Set<String> skippedGroups;
  // `"$groupKey\n$transactionPk"` of a transaction that is unticked in the review list.
  final Set<String> skippedPairs;

  static String pairOf(String groupKey, String transactionPk) =>
      "$groupKey\n$transactionPk";

  // Every offered name and every existing label ticked.
  factory ScanSelection.all(NoteScan scan) => ScanSelection(
    createKeys: {for (ScanGroup group in scan.offered) group.key},
  );

  bool includes(ScanGroup group, ScanHit hit) {
    if (skippedGroups.contains(group.key)) return false;
    if (skippedPairs.contains(pairOf(group.key, hit.transactionPk))) {
      return false;
    }
    return group.isNew ? createKeys.contains(group.key) : true;
  }

  // The links that a run would add: the group, and a transaction of it.
  List<(ScanGroup, ScanHit)> linksOf(NoteScan scan) => [
    for (ScanGroup group in scan.groups)
      for (ScanHit hit in group.hits)
        if (includes(group, hit)) (group, hit),
  ];

  int transactionCount(NoteScan scan) =>
      linksOf(scan).map((l) => l.$2.transactionPk).toSet().length;
}

// What a run changed, so it can be undone.
class ScanRun {
  ScanRun({required this.kind});

  final LabelKind kind;
  // `(transactionPk, labelPk)` of every link the run added.
  final List<(String, String)> links = [];
  // The labels the run created, with the name they got.
  final Map<String, String> created = {};

  int get transactionCount => links.map((l) => l.$1).toSet().length;
}

// Chooses the spelling used most often. Ties go to the lower code point order, so two devices that
// read the same notes pick the same one.
String _chosenSpelling(Map<String, int> counts) {
  List<String> spellings = counts.keys.toList()
    ..sort((a, b) {
      int byCount = counts[b]!.compareTo(counts[a]!);
      if (byCount != 0) return byCount;
      return a.compareTo(b);
    });
  return spellings.first;
}

// Reads the notes that have the sigil of `kind` and returns what they name. Words are matched
// against the tags or the people as they are now, never against the other kind. `transactionPks` limits the
// scan to those transactions.
Future<NoteScan> scanNotes(
  FinanceDatabase db,
  LabelKind kind, {
  int pageSize = scanPageSize,
  Set<String>? transactionPks,
}) async {
  LabelKindSpec spec = labelSpecOf(kind);
  List<Label> labels = await spec.store.getAll();
  HashtagMatcher matcher = HashtagMatcher([
    for (Label label in labels)
      HashtagLabel(
        id: label.pk,
        name: label.name,
        archived: label.archived,
        order: label.order,
      ),
  ]);
  int transactionCount =
      (await db
              .customSelect(
                "SELECT COUNT(*) AS n FROM transactions",
                readsFrom: {db.transactions},
              )
              .getSingle())
          .read<int>("n");
  Map<String, ScanGroup> groups = {};
  Map<String, Map<String, int>> spellings = {};
  int rowsWithSigil = 0;
  int ignored = 0;
  String after = "";
  while (true) {
    List<QueryRow> page = await db
        .customSelect(
          "SELECT transaction_pk, name, note, date_created, wallet_fk, amount "
          "FROM transactions WHERE note LIKE ? AND transaction_pk > ? "
          "ORDER BY transaction_pk LIMIT ?",
          variables: [
            Variable<String>("%${spec.sigil}%"),
            Variable<String>(after),
            Variable<int>(pageSize),
          ],
          readsFrom: {db.transactions},
        )
        .get();
    if (page.isEmpty) break;
    List<String> pks = [for (QueryRow r in page) r.read<String>("transaction_pk")];
    after = pks.last;
    Map<String, List<String>> linked = await spec.store.pksOfTransactions(pks);
    Map<String, List<DismissedHashtag>> dismissed = await db
        .getDismissedHashtagsOfTransactions(pks);
    for (QueryRow row in page) {
      String pk = row.read<String>("transaction_pk");
      if (transactionPks != null && !transactionPks.contains(pk)) continue;
      String note = row.read<String>("note");
      List<HashtagToken> tokens = findHashtags(note, spec.sigil);
      if (tokens.isEmpty) continue;
      rowsWithSigil++;
      Set<String> seen = {};
      Set<String> dismissedKeys = {
        for (DismissedHashtag d in dismissed[pk] ?? const [])
          if (d.kind == spec.hashtagKind) d.token,
      };
      for (HashtagToken token in tokens) {
        HashtagMatch? match = matcher.match(note, token);
        String key;
        String? existingPk;
        String name;
        if (match != null) {
          key = match.key;
          if (match.label.archived) continue;
          existingPk = match.label.id;
          name = match.label.name;
        } else if (token.isCandidate) {
          key = token.key;
          name = token.name;
        } else {
          ignored++;
          continue;
        }
        if (dismissedKeys.contains(key) || !seen.add(key)) continue;
        if (existingPk != null &&
            (linked[pk] ?? const []).contains(existingPk)) {
          continue;
        }
        ScanGroup group = groups.putIfAbsent(
          key,
          () => ScanGroup(key: key, name: name, existingPk: existingPk),
        );
        if (existingPk == null) {
          Map<String, int> counts = spellings.putIfAbsent(key, () => {});
          counts[name] = (counts[name] ?? 0) + 1;
        }
        group.hits.add(
          ScanHit(
            transactionPk: pk,
            title: row.read<String>("name"),
            date: row.read<DateTime>("date_created"),
            walletPk: row.read<String>("wallet_fk"),
            amount: row.read<double>("amount"),
            note: note,
            matchStart: match?.start ?? token.start,
            matchEnd: match?.end ?? token.end,
          ),
        );
      }
    }
    if (page.length < pageSize) break;
  }
  for (MapEntry<String, Map<String, int>> entry in spellings.entries) {
    groups[entry.key]!.name = _chosenSpelling(entry.value);
  }
  List<ScanGroup> ordered = groups.values.toList()
    ..sort((a, b) {
      if (a.isNew != b.isNew) return a.isNew ? 1 : -1;
      int byCount = b.hits.length.compareTo(a.hits.length);
      if (byCount != 0) return byCount;
      return a.key.compareTo(b.key);
    });
  // A new tag that appears once is not offered and counts among the words left out.
  List<ScanGroup> leftOut = [
    if (kind == LabelKind.tag)
      for (ScanGroup group in ordered)
        if (group.isNew && group.hits.length < minTransactionsForNewTag) group,
  ];
  return NoteScan(
    kind: kind,
    transactionCount: transactionCount,
    rowsWithSigil: rowsWithSigil,
    groups: ordered,
    ignored: ignored,
    leftOut: leftOut,
  );
}

Future<void> _insertLinks(
  FinanceDatabase db,
  LabelKind kind,
  Iterable<(String, String)> links,
) async {
  await db.batch((batch) {
    if (kind == LabelKind.tag) {
      batch.insertAll(
        db.transactionToTagLinks,
        [
          for (var (String tx, String label) in links)
            TransactionToTagLinksCompanion.insert(
              transactionPk: Value(tx),
              tagPk: Value(label),
            ),
        ],
        mode: InsertMode.insertOrIgnore,
      );
    } else {
      batch.insertAll(
        db.transactionToPersonLinks,
        [
          for (var (String tx, String label) in links)
            TransactionToPersonLinksCompanion.insert(
              transactionPk: Value(tx),
              personPk: Value(label),
            ),
        ],
        mode: InsertMode.insertOrIgnore,
      );
    }
  });
}

// Creates the ticked tags and links the ticked transactions, in chunks of `scanPageSize`
// transactions. Each chunk is one database transaction that also gives its transactions a new
// modification date, so the next sync sends them. `onProgress` gets the transactions done and the
// links added. `isCancelled` is asked between chunks; what was written stays. Returns the journal.
Future<ScanRun> applyTagScan(
  FinanceDatabase db,
  NoteScan scan,
  ScanSelection selection, {
  void Function(int done, int total, int links)? onProgress,
  bool Function()? isCancelled,
  int chunkSize = scanPageSize,
}) async {
  ScanRun run = ScanRun(kind: scan.kind);
  LabelStore store = labelSpecOf(scan.kind).store;
  Map<String, String> pkOfKey = {
    for (ScanGroup group in scan.groups)
      if (!group.isNew) group.key: group.existingPk!,
  };
  List<(ScanGroup, ScanHit)> planned = selection.linksOf(scan);
  Set<String> neededKeys = {
    for (var (ScanGroup group, ScanHit _) in planned) group.key,
  };
  for (ScanGroup group in scan.groups) {
    if (!group.isNew || !neededKeys.contains(group.key)) continue;
    Label created = await store.create(group.name);
    pkOfKey[group.key] = created.pk;
    run.created[created.pk] = created.name;
  }
  Map<String, List<String>> labelsOfTransaction = {};
  for (var (ScanGroup group, ScanHit hit) in planned) {
    labelsOfTransaction
        .putIfAbsent(hit.transactionPk, () => [])
        .add(pkOfKey[group.key]!);
  }
  List<String> transactionPks = labelsOfTransaction.keys.toList()..sort();
  int links = 0;
  for (int start = 0; start < transactionPks.length; start += chunkSize) {
    if (isCancelled?.call() == true) break;
    List<String> chunk = transactionPks.sublist(
      start,
      (start + chunkSize).clamp(0, transactionPks.length),
    );
    List<(String, String)> chunkLinks = [
      for (String tx in chunk)
        for (String label in labelsOfTransaction[tx]!) (tx, label),
    ];
    await db.transaction(() async {
      await _insertLinks(db, scan.kind, chunkLinks);
      await (db.update(db.transactions)..where((t) => t.transactionPk.isIn(chunk)))
          .write(TransactionsCompanion(dateTimeModified: Value(DateTime.now())));
    });
    run.links.addAll(chunkLinks);
    links += chunkLinks.length;
    onProgress?.call(start + chunk.length, transactionPks.length, links);
    // Lets the interface draw between chunks.
    await Future<void>.delayed(Duration.zero);
  }
  return run;
}

// Removes the links that `run` added, and the labels it created. A created label stays when its
// name changed or when other transactions use it; it is only unlinked then. Returns the number of
// links removed.
Future<int> undoScanRun(FinanceDatabase db, ScanRun run) async {
  LabelStore store = labelSpecOf(run.kind).store;
  Set<String> touched = {for (var (String tx, String _) in run.links) tx};
  await db.transaction(() async {
    for (var (String tx, String label) in run.links) {
      if (run.kind == LabelKind.tag) {
        await (db.delete(db.transactionToTagLinks)
              ..where((l) => l.transactionPk.equals(tx) & l.tagPk.equals(label)))
            .go();
      } else {
        await (db.delete(db.transactionToPersonLinks)
              ..where((l) => l.transactionPk.equals(tx) & l.personPk.equals(label)))
            .go();
      }
    }
    if (touched.isNotEmpty) {
      await (db.update(db.transactions)
            ..where((t) => t.transactionPk.isIn(touched.toList())))
          .write(TransactionsCompanion(dateTimeModified: Value(DateTime.now())));
    }
  });
  Map<String, int> usage = await store.usageCounts();
  List<Label> labels = await store.getAll();
  for (MapEntry<String, String> created in run.created.entries) {
    Label? current = labels.where((l) => l.pk == created.key).firstOrNull;
    if (current == null) continue;
    if (current.name == created.value && (usage[created.key] ?? 0) == 0) {
      await store.delete(created.key);
    }
  }
  return run.links.length;
}

// The namespace of the keys of people that the pass creates.
const String _personKeyNamespace = "6f0c2d4e-4f7a-5b1e-9c3a-7d2e8a1b5c90";

// Returns the key that a person named `foldedName` gets from the pass. It depends only on the name,
// so two devices that read the same notes create the same rows, and sync merges them.
String personKeyOfName(String foldedName) =>
    const Uuid().v5(_personKeyNamespace, foldedName);

// The modification date of the people that the pass creates. It is older than any edit or deletion, so
// a sync keeps what the user did to a person on one device when another device runs its pass later.
final DateTime personFromNotesModified = DateTime.utc(2000);

// Creates every person that the notes name and links each of their transactions, without a preview
// (§6.4). It leaves the modification date of the transactions alone: every device reads the same
// notes, so there is nothing to reconcile. Running it again adds only what is missing: a person that an
// earlier run created and the user renamed gets the links under the new name, and one that the user
// deleted or archived gets none. `transactionPks` limits the pass to those transactions. Returns the
// number of people created.
Future<int> runPeopleFromNotes(
  FinanceDatabase db, {
  Set<String>? transactionPks,
}) async {
  if (transactionPks != null && transactionPks.isEmpty) return 0;
  NoteScan scan = await scanNotes(
    db,
    LabelKind.person,
    transactionPks: transactionPks,
  );
  int created = 0;
  await db.transaction(() async {
    Map<String, Person> people = {
      for (Person person in await db.select(db.people).get())
        person.personPk: person,
    };
    Set<String> deletedPks = {
      for (DeleteLog log in await (db.select(db.deleteLogs)
            ..where((l) => l.type.equalsValue(DeleteLogType.Person)))
          .get())
        log.entryPk,
    };
    List<(String, String)> links = [];
    for (ScanGroup group in scan.groups) {
      String pk = group.existingPk ?? personKeyOfName(group.key);
      Person? known = people[pk];
      if (known == null ? deletedPks.contains(pk) : known.archived) continue;
      if (known == null) {
        await db.createOrUpdatePerson(
          Person(
            personPk: pk,
            name: group.name,
            dateCreated: DateTime.now(),
            order: 0,
            archived: false,
          ),
          insert: true,
          customDateTimeModified: personFromNotesModified,
        );
        created++;
      }
      for (ScanHit hit in group.hits) {
        links.add((hit.transactionPk, pk));
      }
    }
    await _insertLinks(db, LabelKind.person, links);
  });
  return created;
}

// Sets the two flags after an upgrade that adds the people tables. A fresh install does not call it.
Future<void> markNotesReadPending() async {
  try {
    await sharedPreferences.setBool(peopleFromNotesPendingKey, true);
    await sharedPreferences.setBool(tagsFromNotesOfferPendingKey, true);
  } catch (e) {
    print("Could not set the notes flags: " + e.toString());
  }
}

bool get peopleFromNotesPending =>
    sharedPreferences.getBool(peopleFromNotesPendingKey) ?? false;

bool get tagsFromNotesOfferPending =>
    sharedPreferences.getBool(tagsFromNotesOfferPendingKey) ?? false;

// The number of people the last pass created, held until the first home screen tells the user.
int peopleAddedFromNotes = 0;

// Runs the people pass when the upgrade asked for it. The flag is cleared only after the pass
// finished, so an interrupted pass starts again at the next launch. A failure leaves the flag set.
Future<void> runPeopleFromNotesIfPending(FinanceDatabase db) async {
  if (!peopleFromNotesPending) return;
  try {
    peopleAddedFromNotes = await runPeopleFromNotes(db);
    await sharedPreferences.setBool(peopleFromNotesPendingKey, false);
  } catch (e) {
    print("Error reading people from notes: " + e.toString());
  }
}
