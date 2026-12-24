import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:drift/drift.dart';
import 'package:flutter/material.dart' show ChangeNotifier, IconData, Icons;

// The two kinds of label that a note can name: tags with `#` and people with `@`. Everything that
// differs between them sits behind `LabelKind`, `Label` and `LabelStore`. The widgets for both are written
// once and take a kind.
enum LabelKind { tag, person }

// What a tag and a person have in common.
abstract class Label {
  String get pk;
  String get name;
  String? get colour;
  String? get iconName;
  String? get emojiIconName;
  bool get archived;
  int get order;
  DateTime get dateCreated;
}

class TagLabel implements Label {
  const TagLabel(this.tag);
  final Tag tag;
  @override
  String get pk => tag.tagPk;
  @override
  String get name => tag.name;
  @override
  String? get colour => tag.colour;
  @override
  String? get iconName => tag.iconName;
  @override
  String? get emojiIconName => tag.emojiIconName;
  @override
  bool get archived => tag.archived;
  @override
  int get order => tag.order;
  @override
  DateTime get dateCreated => tag.dateCreated;
}

class PersonLabel implements Label {
  const PersonLabel(this.person);
  final Person person;
  @override
  String get pk => person.personPk;
  @override
  String get name => person.name;
  @override
  String? get colour => person.colour;
  @override
  String? get iconName => person.iconName;
  @override
  String? get emojiIconName => person.emojiIconName;
  @override
  bool get archived => person.archived;
  @override
  int get order => person.order;
  @override
  DateTime get dateCreated => person.dateCreated;
}

// The changes of a label that the editors make. A null field stays as it is; `clearIcon` and
// `clearEmoji` remove the icon or the emoji.
class LabelChanges {
  const LabelChanges({
    this.name,
    this.colour,
    this.clearColour = false,
    this.iconName,
    this.emojiIconName,
    this.archived,
  });
  final String? name;
  final String? colour;
  final bool clearColour;
  // An icon replaces the emoji and an emoji replaces the icon. An empty string removes both.
  final String? iconName;
  final String? emojiIconName;
  final bool? archived;
}

// The store of one kind: reads, writes and the links to transactions.
abstract class LabelStore {
  Stream<List<Label>> watchAll();
  Future<List<Label>> getAll();
  // Returns a new label named `name` that is not in the database yet.
  Label draft(String name);
  // Writes a label that `draft` made after the last one, and returns it.
  Future<Label> insert(Label label);
  // Creates a label named `name` after the last one, and returns it.
  Future<Label> create(String name);
  // Returns the label with the changes, without writing it.
  Label changed(Label label, LabelChanges changes);
  Future<void> update(Label label, LabelChanges changes);
  Future<void> delete(String pk);
  Future<Map<String, List<String>>> pksOfTransactions(Iterable<String> transactionPks);
  Future<void> setTransactionLinks(String transactionPk, Iterable<String> pks);
  // The number of transactions that use each label.
  Future<Map<String, int>> usageCounts();
  // The keys of the labels to suggest on a transaction (§6.5), the most recently used first.
  Future<List<String>> suggestedPks();
}

// The most labels the suggestions of a row show.
const int maxSuggestedLabels = 8;

// How many labels `_suggestedPks` returns. A row skips the labels that are selected, so it needs
// more than it shows.
const int _suggestionPool = 100;

// Returns the keys of the labels that transactions use, the one used on the most recently dated
// transaction first. `linkTable` and `pkColumn` name the links of the kind.
Future<List<String>> _suggestedPks(
  String linkTable,
  String pkColumn,
  TableInfo linkTableInfo,
) async {
  return [
    for (QueryRow row in await database
        .customSelect(
          'SELECT l.$pkColumn AS pk, MAX(t.date_created) AS d FROM $linkTable l '
          'JOIN transactions t ON t.transaction_pk = l.transaction_pk '
          'WHERE l.$pkColumn IS NOT NULL GROUP BY l.$pkColumn '
          'ORDER BY d DESC, l.$pkColumn LIMIT ?',
          variables: [Variable<int>(_suggestionPool)],
          readsFrom: {linkTableInfo, database.transactions},
        )
        .get())
      row.read<String>("pk"),
  ];
}

class LabelKindSpec {
  const LabelKindSpec({
    required this.kind,
    required this.sigil,
    required this.titleKey,
    required this.addKey,
    required this.editKey,
    required this.namePlaceholderKey,
    required this.noneFoundKey,
    required this.deleteQuestionKey,
    required this.icon,
    required this.outlinedIcon,
    required this.hashtagKind,
  });
  final LabelKind kind;
  final String sigil;
  // Translation keys.
  final String titleKey;
  final String addKey;
  final String editKey;
  final String namePlaceholderKey;
  final String noneFoundKey;
  final String deleteQuestionKey;
  final IconData icon;
  final IconData outlinedIcon;
  final HashtagKind hashtagKind;

  LabelStore get store => kind == LabelKind.tag ? tagStore : personStore;
}

const LabelKindSpec tagSpec = LabelKindSpec(
  kind: LabelKind.tag,
  sigil: tagSigil,
  titleKey: "tags",
  addKey: "add-tag",
  editKey: "edit-tag",
  namePlaceholderKey: "tag-name-placeholder",
  noneFoundKey: "no-tags-found",
  deleteQuestionKey: "delete-tag-question",
  icon: Icons.label_rounded,
  outlinedIcon: Icons.label_outlined,
  hashtagKind: HashtagKind.tag,
);

const LabelKindSpec personSpec = LabelKindSpec(
  kind: LabelKind.person,
  sigil: personSigil,
  titleKey: "people",
  addKey: "add-person",
  editKey: "edit-person",
  namePlaceholderKey: "person-name-placeholder",
  noneFoundKey: "no-people-found",
  deleteQuestionKey: "delete-person-question",
  icon: Icons.people_rounded,
  outlinedIcon: Icons.people_outlined,
  hashtagKind: HashtagKind.person,
);

LabelKindSpec labelSpecOf(LabelKind kind) =>
    kind == LabelKind.tag ? tagSpec : personSpec;

// The reason a name cannot be saved, or null when it can. `others` are the labels of the same kind. A
// name must start with a letter or a number, and must differ from every other name ignoring case. The
// first-character rule is checked only when `nameChanged`, so a label from old data that starts with
// a symbol can still change its colour or icon.
enum LabelNameProblem { empty, startsWithSymbol, duplicate }

LabelNameProblem? labelNameProblem(
  String name,
  Iterable<Label> others, {
  String? exceptPk,
  bool nameChanged = true,
}) {
  String trimmed = name.trim();
  if (trimmed.isEmpty) return LabelNameProblem.empty;
  if (!nameChanged) return null;
  if (!isValidLabelName(trimmed)) return LabelNameProblem.startsWithSymbol;
  String key = foldKey(trimmed);
  for (Label other in others) {
    if (other.pk != exceptPk && foldKey(other.name) == key) {
      return LabelNameProblem.duplicate;
    }
  }
  return null;
}

// The order of a label that is not in the database yet, past the ones that are. Writing it gives it the
// order after the last one.
const int _afterStored = 1 << 30;

// Applies the editor's changes to a data class's fields.
String? _changedColour(String? current, LabelChanges changes) =>
    changes.clearColour ? null : (changes.colour ?? current);

(String?, String?) _changedIcon(
  String? iconName,
  String? emojiIconName,
  LabelChanges changes,
) {
  if (changes.iconName != null) {
    return changes.iconName == "" ? (null, null) : (changes.iconName, null);
  }
  if (changes.emojiIconName != null) {
    return changes.emojiIconName == "" ? (null, null) : (null, changes.emojiIconName);
  }
  return (iconName, emojiIconName);
}

class TagStore implements LabelStore {
  const TagStore();

  @override
  Stream<List<Label>> watchAll() => database
      .watchAllTags()
      .map((tags) => [for (Tag tag in tags) TagLabel(tag)]);

  @override
  Future<List<Label>> getAll() async => [
    for (Tag tag in await (database.select(database.tags)
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .get())
      TagLabel(tag),
  ];

  @override
  Label draft(String name) => TagLabel(
    Tag(
      tagPk: uuid.v4(),
      name: name,
      dateCreated: DateTime.now(),
      order: _afterStored,
      archived: false,
    ),
  );

  @override
  Future<Label> create(String name) => insert(draft(name));

  @override
  Future<Label> insert(Label label) async {
    Tag tag = (label as TagLabel).tag;
    await database.createOrUpdateTag(tag, insert: true);
    return TagLabel(
      await (database.select(database.tags)
            ..where((t) => t.tagPk.equals(tag.tagPk)))
          .getSingle(),
    );
  }

  @override
  Future<void> update(Label label, LabelChanges changes) =>
      database.createOrUpdateTag((changed(label, changes) as TagLabel).tag);

  @override
  Label changed(Label label, LabelChanges changes) {
    Tag tag = (label as TagLabel).tag;
    var (iconName, emoji) = _changedIcon(tag.iconName, tag.emojiIconName, changes);
    return TagLabel(
      tag.copyWith(
        name: changes.name ?? tag.name,
        colour: Value(_changedColour(tag.colour, changes)),
        iconName: Value(iconName),
        emojiIconName: Value(emoji),
        archived: changes.archived ?? tag.archived,
      ),
    );
  }

  @override
  Future<void> delete(String pk) => database.deleteTag(pk);

  @override
  Future<Map<String, List<String>>> pksOfTransactions(
    Iterable<String> transactionPks,
  ) => database.getTagPksOfTransactions(transactionPks);

  @override
  Future<void> setTransactionLinks(String transactionPk, Iterable<String> pks) =>
      database.setTransactionTags(transactionPk, pks);

  @override
  Future<Map<String, int>> usageCounts() async => {
    for (QueryRow row in await database
        .customSelect(
          'SELECT tag_pk AS pk, COUNT(*) AS n FROM transaction_to_tag_links '
          'WHERE tag_pk IS NOT NULL GROUP BY tag_pk',
          readsFrom: {database.transactionToTagLinks},
        )
        .get())
      row.read<String>("pk"): row.read<int>("n"),
  };

  @override
  Future<List<String>> suggestedPks() => _suggestedPks(
    'transaction_to_tag_links',
    'tag_pk',
    database.transactionToTagLinks,
  );
}

class PersonStore implements LabelStore {
  const PersonStore();

  @override
  Stream<List<Label>> watchAll() => database
      .watchAllPeople()
      .map((people) => [for (Person person in people) PersonLabel(person)]);

  @override
  Future<List<Label>> getAll() async => [
    for (Person person in await (database.select(database.people)
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .get())
      PersonLabel(person),
  ];

  @override
  Label draft(String name) => PersonLabel(
    Person(
      personPk: uuid.v4(),
      name: name,
      dateCreated: DateTime.now(),
      order: _afterStored,
      archived: false,
    ),
  );

  @override
  Future<Label> create(String name) => insert(draft(name));

  @override
  Future<Label> insert(Label label) async {
    Person person = (label as PersonLabel).person;
    await database.createOrUpdatePerson(person, insert: true);
    return PersonLabel(
      await (database.select(database.people)
            ..where((t) => t.personPk.equals(person.personPk)))
          .getSingle(),
    );
  }

  @override
  Future<void> update(Label label, LabelChanges changes) =>
      database.createOrUpdatePerson((changed(label, changes) as PersonLabel).person);

  @override
  Label changed(Label label, LabelChanges changes) {
    Person person = (label as PersonLabel).person;
    var (iconName, emoji) =
        _changedIcon(person.iconName, person.emojiIconName, changes);
    return PersonLabel(
      person.copyWith(
        name: changes.name ?? person.name,
        colour: Value(_changedColour(person.colour, changes)),
        iconName: Value(iconName),
        emojiIconName: Value(emoji),
        archived: changes.archived ?? person.archived,
      ),
    );
  }

  @override
  Future<void> delete(String pk) => database.deletePerson(pk);

  @override
  Future<Map<String, List<String>>> pksOfTransactions(
    Iterable<String> transactionPks,
  ) => database.getPersonPksOfTransactions(transactionPks);

  @override
  Future<void> setTransactionLinks(String transactionPk, Iterable<String> pks) =>
      database.setTransactionPeople(transactionPk, pks);

  @override
  Future<Map<String, int>> usageCounts() async => {
    for (QueryRow row in await database
        .customSelect(
          'SELECT person_pk AS pk, COUNT(*) AS n FROM transaction_to_person_links '
          'WHERE person_pk IS NOT NULL GROUP BY person_pk',
          readsFrom: {database.transactionToPersonLinks},
        )
        .get())
      row.read<String>("pk"): row.read<int>("n"),
  };

  @override
  Future<List<String>> suggestedPks() => _suggestedPks(
    'transaction_to_person_links',
    'person_pk',
    database.transactionToPersonLinks,
  );
}

// A place that has labels while they can still go, apart from the selection of a note: the items of a
// composite, or the lines of a receipt under review.
class LabelHolder {
  const LabelHolder({required this.has, required this.drop});
  final bool Function(String pk) has;
  // Takes a label that is gone off everything here.
  final void Function(String pk) drop;
}

// The tags and people that the user made on a page and that are not in the database yet. Saving a
// transaction creates the ones it has, and leaving the page without saving creates none. The editor of
// a composite shares its own with the sheets of its items and with the review of a receipt scan. Each
// place that keeps item drafts of its own adds a holder.
class UnsavedLabels extends ChangeNotifier {
  final List<LabelHolder> _holders = [];

  void addHolder(LabelHolder holder) => _holders.add(holder);
  void removeHolder(LabelHolder holder) => _holders.remove(holder);

  // Whether a holder other than `except` has the label.
  bool isHeld(String pk, {LabelHolder? except}) =>
      _holders.any((holder) => holder != except && holder.has(pk));

  // Takes a label that is gone off every holder. It can be a stored one that was deleted.
  void dropFromHolders(String pk) {
    for (LabelHolder holder in [..._holders]) {
      holder.drop(pk);
    }
  }

  final Map<LabelKind, Map<String, Label>> _labels = {
    for (LabelKind kind in LabelKind.values) kind: {},
  };

  List<Label> of(LabelKind kind) => _labels[kind]!.values.toList();

  bool contains(String pk) => _labels.values.any((labels) => labels.containsKey(pk));

  // Adds a label, or replaces the one with its key.
  void put(LabelKind kind, Label label) {
    _labels[kind]![label.pk] = label;
    notifyListeners();
  }

  void remove(String pk) => _removeWhere((other) => other == pk);

  // Drops the labels that no holder has.
  void dropUnheld() => _removeWhere((pk) => !isHeld(pk));

  void _removeWhere(bool Function(String pk) test) {
    int before = _count;
    for (Map<String, Label> labels in _labels.values) {
      labels.removeWhere((pk, _) => test(pk));
    }
    if (_count != before) notifyListeners();
  }

  int get _count =>
      _labels.values.fold(0, (count, labels) => count + labels.length);

  // Writes the labels among `pks`, and returns the key in the database for the key of each. A label
  // that got the same name in the meantime, such as from a sync, takes the place of the new one.
  Future<Map<String, String>> insert(Set<String> pks) async {
    Map<String, String> written = {};
    for (LabelKind kind in LabelKind.values) {
      List<Label> wanted = [
        for (Label label in of(kind))
          if (pks.contains(label.pk)) label,
      ];
      if (wanted.isEmpty) continue;
      LabelStore store = labelSpecOf(kind).store;
      List<Label> stored = await store.getAll();
      for (Label label in wanted) {
        String key = foldKey(label.name);
        Label? same;
        for (Label other in stored) {
          if (other.pk == label.pk || foldKey(other.name) == key) same = other;
        }
        written[label.pk] = (same ?? await store.insert(label)).pk;
      }
    }
    return written;
  }
}

const TagStore tagStore = TagStore();
const PersonStore personStore = PersonStore();
