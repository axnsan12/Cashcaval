import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter/widgets.dart';

// The most suggestions the bar above the keyboard shows.
const int maxBarSuggestions = 5;

// The longest word a sigil can start while the bar still follows it. Longer text is not a name.
const int _maxQueryLength = 60;

// The word under the caret that follows a sigil: `#ro` in "lunch #ro|".
class CaretQuery {
  const CaretQuery({
    required this.kind,
    required this.start,
    required this.end,
    required this.query,
  });

  final LabelKind kind;
  // The index of the sigil, and the caret's index.
  final int start;
  final int end;
  // The text between the two, without the sigil.
  final String query;
}

// The setting that makes a tap on a label write its name at the end of the note, and take it out again
// on the next tap while nothing else changed.
const String appendLabelToNoteSetting = "appendLabelToNote";

// The text that a tap appended to the note: the note before and after it.
class _Appended {
  const _Appended(this.kind, this.pk, this.before, this.after);

  final LabelKind kind;
  final String pk;
  final String before;
  final String after;
}

// What one kind keeps while a transaction is edited.
class _KindState {
  _KindState(this.spec)
    : draft = HashtagDraft(
        sigil: spec.sigil,
        matcher: HashtagMatcher(const []),
      );

  final LabelKindSpec spec;
  HashtagDraft draft;
  // The keys that were selected when the selection was last read.
  Set<String> saved = {};
  List<Label> labels = [];
  Map<String, Label> byPk = {};
  // The keys of the labels to suggest, best first.
  List<String> suggested = [];
  Map<String, int> usage = {};
  StreamSubscription<List<Label>>? subscription;
  // Whether the labels were read. The words of the note are not read before, because a name with
  // spaces would show as a shorter word and its dismissal would be dropped.
  bool ready = false;

  void setLabels(List<Label> next) {
    ready = true;
    labels = next;
    byPk = {for (Label label in next) label.pk: label};
    draft.updateMatcher(
      HashtagMatcher([
        for (Label label in next)
          HashtagLabel(
            id: label.pk,
            name: label.name,
            archived: label.archived,
            order: label.order,
          ),
      ]),
    );
  }
}

// The tags and the people of the transaction that one note box edits, kept in step with the note
// (docs/features/tags-and-people.md §4.3 and §6.3). The page reads the selection from here, shows
// the rows and the chips from it, and calls `save` with the transaction.
//
// A note is read only after the user changes its text, so opening and saving a transaction without
// touching its note changes nothing.
class NoteLabels extends ChangeNotifier {
  NoteLabels({
    required this.noteController,
    this.loaded = true,
    Iterable<String> tagPks = const [],
    Iterable<String> personPks = const [],
    Iterable<String> dismissedTags = const [],
    Iterable<String> dismissedPeople = const [],
    this.onSelectionChanged,
    bool watchLabels = true,
  }) {
    _kinds = {
      LabelKind.tag: _KindState(tagSpec),
      LabelKind.person: _KindState(personSpec),
    };
    _setSelection(tagPks, personPks, dismissedTags, dismissedPeople);
    _lastText = noteController.text;
    noteController.addListener(_onNoteChanged);
    if (watchLabels) {
      for (_KindState kind in _kinds.values) {
        kind.subscription = kind.spec.store.watchAll().listen((labels) {
          kind.setLabels(labels);
          _reconcile();
        });
        kind.spec.store.suggestedPks().then((pks) {
          kind.suggested = pks;
          if (!_disposed) notifyListeners();
        });
        kind.spec.store.usageCounts().then((counts) {
          kind.usage = counts;
          if (!_disposed) notifyListeners();
        });
      }
    }
    _reconcile();
  }

  final TextEditingController noteController;

  // Whether the saved selection has been read. Saving before that would erase it.
  bool loaded;

  // Called after the selection of a kind changed, from a tap or from the text.
  final VoidCallback? onSelectionChanged;

  late final Map<LabelKind, _KindState> _kinds;
  // The appends that no edit of the note has followed yet, the latest last.
  final List<_Appended> _appended = [];
  bool _writing = false;
  String _lastText = "";
  bool _touched = false;
  bool _focused = false;
  bool _disposed = false;

  HashtagDraft draftOf(LabelKind kind) => _kinds[kind]!.draft;
  List<Label> labelsOf(LabelKind kind) => _kinds[kind]!.labels;
  Label? labelOf(LabelKind kind, String pk) => _kinds[kind]!.byPk[pk];
  List<String> suggestedOf(LabelKind kind) => _kinds[kind]!.suggested;
  Map<String, int> usageOf(LabelKind kind) => _kinds[kind]!.usage;
  List<String> selectedPks(LabelKind kind) => draftOf(kind).selectedIds;
  Set<String> dismissedKeys(LabelKind kind) => draftOf(kind).dismissedKeys;
  HashtagReadout readoutOf(LabelKind kind) => draftOf(kind).readout;

  // Whether the note has a chip of its own to show under it: one that creates a label, or one for an
  // archived or unselected label.
  bool get hasHashtagChips {
    for (LabelKind kind in LabelKind.values) {
      HashtagReadout readout = readoutOf(kind);
      if (readout.createChips.isNotEmpty ||
          readout.archivedChips.isNotEmpty ||
          readout.dismissedChips.isNotEmpty) {
        return true;
      }
    }
    return false;
  }
  bool isSelected(LabelKind kind, String pk) => draftOf(kind).isSelected(pk);

  // Whether taps left another selection than the saved one, in any order. A label that the words of
  // the note selected does not count: the note changed with it, or a new page opened with that note.
  bool get selectionChanged {
    for (_KindState kind in _kinds.values) {
      List<String> selected = kind.draft.selectedIds;
      if (!selected.toSet().containsAll(kind.saved)) return true;
      for (String pk in selected) {
        if (!kind.saved.contains(pk) &&
            kind.draft.sourceOf(pk) != HashtagSource.text) return true;
      }
    }
    return false;
  }

  // Replaces the saved selection and dismissals, after they were read from the database.
  void load({
    required Iterable<String> tagPks,
    required Iterable<String> personPks,
    required Iterable<String> dismissedTags,
    required Iterable<String> dismissedPeople,
  }) {
    _setSelection(tagPks, personPks, dismissedTags, dismissedPeople);
    loaded = true;
    _reconcile();
  }

  // Shows a selection that changed outside the note, such as the labels that every item of a composite
  // shares after one item changed. The words of the note that name a label which left the selection are
  // dismissed, so they don't select it again. A label that came in loses its dismissal.
  void showSelection({
    required Iterable<String> tagPks,
    required Iterable<String> personPks,
  }) {
    for (MapEntry<LabelKind, Set<String>> entry in {
      LabelKind.tag: tagPks.toSet(),
      LabelKind.person: personPks.toSet(),
    }.entries) {
      HashtagDraft draft = draftOf(entry.key);
      for (String pk in draft.selectedIds) {
        if (!entry.value.contains(pk)) draft.unselect(pk);
      }
      for (String pk in entry.value) {
        if (!draft.isSelected(pk)) draft.select(pk);
      }
    }
    _reconcile();
  }

  // Replaces the labels of a kind without the database, for tests and for pages that hold their
  // own list.
  void setLabels(LabelKind kind, List<Label> labels) {
    _kinds[kind]!.setLabels(labels);
    _reconcile();
  }

  void _setSelection(
    Iterable<String> tagPks,
    Iterable<String> personPks,
    Iterable<String> dismissedTags,
    Iterable<String> dismissedPeople,
  ) {
    for (MapEntry<LabelKind, (Iterable<String>, Iterable<String>)> entry in {
      LabelKind.tag: (tagPks, dismissedTags),
      LabelKind.person: (personPks, dismissedPeople),
    }.entries) {
      _KindState kind = _kinds[entry.key]!;
      kind.saved = entry.value.$1.toSet();
      kind.draft = HashtagDraft(
        sigil: kind.spec.sigil,
        matcher: HashtagMatcher([
          for (Label label in kind.labels)
            HashtagLabel(
              id: label.pk,
              name: label.name,
              archived: label.archived,
              order: label.order,
            ),
        ]),
        selectedIds: entry.value.$1,
        dismissedKeys: entry.value.$2,
      );
    }
  }

  // Tells whether the note box has the focus. The word under the caret is not applied while it
  // has, and it is applied once the focus leaves.
  void setNoteFocused(bool focused) {
    if (_focused == focused) return;
    _focused = focused;
    _reconcile();
  }

  void _onNoteChanged() {
    String text = noteController.text;
    if (text != _lastText) {
      _lastText = text;
      _touched = true;
      if (!_writing) _appended.clear();
    }
    _reconcile();
  }

  int? get _caret {
    TextSelection selection = noteController.selection;
    if (!_focused || !selection.isValid || !selection.isCollapsed) return null;
    return selection.baseOffset;
  }

  // Reads the note again, applies its words to the selection, and tells the listeners.
  void _reconcile() {
    if (_disposed) return;
    String text = noteController.text;
    int? caret = _caret;
    Map<LabelKind, List<String>> before = {
      for (MapEntry<LabelKind, _KindState> e in _kinds.entries)
        e.key: List.of(e.value.draft.selectedIds),
    };
    for (_KindState kind in _kinds.values) {
      if (kind.ready) {
        kind.draft.reconcile(text, caret: caret, applyText: _touched);
      }
    }
    _updateAccents();
    bool changed = false;
    for (MapEntry<LabelKind, _KindState> e in _kinds.entries) {
      if (!_sameList(before[e.key]!, e.value.draft.selectedIds)) changed = true;
    }
    if (changed) onSelectionChanged?.call();
    notifyListeners();
  }

  // Gives the note box the spans of the words that name a selected label.
  void _updateAccents() {
    TextEditingController controller = noteController;
    if (controller is! LinkHighlighter) return;
    List<TextRange> ranges = [];
    for (_KindState kind in _kinds.values) {
      for (HashtagHit hit in kind.draft.readout.hits) {
        if (hit.state == HashtagState.selected) {
          ranges.add(TextRange(start: hit.start, end: hit.end));
        }
      }
    }
    ranges.sort((a, b) => a.start.compareTo(b.start));
    controller.setAccents(ranges);
  }

  bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Selects or unselects a label from a tap on its chip or its row.
  void toggle(LabelKind kind, String pk) {
    if (draftOf(kind).isSelected(pk)) {
      _unselect(kind, pk);
    } else {
      _select(kind, pk);
    }
    _afterTap();
  }

  void select(LabelKind kind, String pk) {
    _select(kind, pk);
    _afterTap();
  }

  // Unselects every label of the kind.
  void clear(LabelKind kind) {
    for (String pk in draftOf(kind).selectedIds.reversed) {
      _unselect(kind, pk);
    }
    _afterTap();
  }

  void _select(LabelKind kind, String pk) {
    draftOf(kind).select(pk);
    _appendName(kind, pk);
  }

  // Unselects the label. The text that its own selecting appended goes first, so the words are not
  // dismissed: that is the case while the label is the latest append and no edit followed.
  void _unselect(LabelKind kind, String pk) {
    int index = _appended.lastIndexWhere((a) => a.kind == kind && a.pk == pk);
    if (index >= 0) {
      _Appended appended = _appended.removeAt(index);
      if (index == _appended.length && noteController.text == appended.after) {
        _writeNote(appended.before);
      }
    }
    draftOf(kind).unselect(pk);
  }

  bool get _appendsNames => appStateSettings[appendLabelToNoteSetting] != false;

  // Writes the name of a label that a tap selected at the end of the note, after a space unless the
  // note is empty or ends in white space, and unless the note names it already.
  void _appendName(LabelKind kind, String pk) {
    Label? label = _kinds[kind]!.byPk[pk];
    if (!_appendsNames || label == null) return;
    String text = noteController.text;
    HashtagDraft draft = draftOf(kind);
    draft.reconcile(text, applyText: false);
    if (draft.readout.hits.any((hit) => hit.label?.id == pk)) return;
    bool separated = text.isEmpty || text.endsWith(" ") || text.endsWith("\n");
    String next = "$text${separated ? "" : " "}${labelSpecOf(kind).sigil}${label.name}";
    _appended.add(_Appended(kind, pk, text, next));
    _writeNote(next);
  }

  // Replaces the note and puts the caret at its end. This is not an edit of the user, so it does
  // not forget the appends.
  void _writeNote(String text) {
    _writing = true;
    noteController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _writing = false;
  }

  // Dismisses the create chip of a word: the text stays and nothing is offered for it.
  void dismiss(LabelKind kind, String key) {
    draftOf(kind).dismissKey(key);
    _afterTap();
  }

  void _afterTap() {
    _reconcile();
    onSelectionChanged?.call();
  }

  // Creates a label named `name`, selects it and returns it. A label that already has the name
  // is selected instead.
  Future<Label> createAndSelect(LabelKind kind, String name) async {
    _KindState state = _kinds[kind]!;
    String key = foldKey(name);
    for (Label label in state.labels) {
      if (foldKey(label.name) == key) {
        select(kind, label.pk);
        return label;
      }
    }
    Label created = await state.spec.store.create(name.trim());
    addLabel(kind, created);
    return created;
  }

  // Adds a label that was just saved, and selects it.
  void addLabel(LabelKind kind, Label label) {
    _KindState state = _kinds[kind]!;
    if (!state.byPk.containsKey(label.pk)) {
      state.setLabels([...state.labels, label]);
    }
    draftOf(kind).selectCreated(label.pk);
    _appendName(kind, label.pk);
    _afterTap();
  }

  // The word under the caret after a sigil, or null when the caret is not in one.
  CaretQuery? get caretQuery {
    int? caret = _caret;
    if (caret == null) return null;
    String text = noteController.text;
    if (caret > text.length) return null;
    int lowest = caret - _maxQueryLength < 0 ? 0 : caret - _maxQueryLength;
    for (int i = caret - 1; i >= lowest; i--) {
      String char = text[i];
      if (char == '\n') return null;
      LabelKind? kind = char == tagSigil
          ? LabelKind.tag
          : char == personSigil
          ? LabelKind.person
          : null;
      if (kind == null) continue;
      if (i > 0 && !_startsWord(text[i - 1])) return null;
      return CaretQuery(
        kind: kind,
        start: i,
        end: caret,
        query: text.substring(i + 1, caret),
      );
    }
    return null;
  }

  bool _startsWord(String before) =>
      before.trim().isEmpty || '([{"\'“„«,;:'.contains(before);

  // The labels the bar offers for the word under the caret, at most `maxBarSuggestions`. An empty
  // word gives the suggested labels. A word with a space gives the labels that start with it.
  List<Label> suggestionsFor(CaretQuery query) {
    _KindState state = _kinds[query.kind]!;
    List<Label> active = [
      for (Label label in state.labels)
        if (!label.archived) label,
    ];
    List<Label> matches;
    String trimmed = query.query.trim();
    if (trimmed.isEmpty) {
      Map<String, int> rank = {
        for (int i = 0; i < state.suggested.length; i++) state.suggested[i]: i,
      };
      matches = List.of(active)
        ..sort((a, b) {
          int byRank = (rank[a.pk] ?? 1 << 20).compareTo(rank[b.pk] ?? 1 << 20);
          if (byRank != 0) return byRank;
          return foldKey(a.name).compareTo(foldKey(b.name));
        });
    } else if (RegExp(r'\s').hasMatch(query.query)) {
      String key = foldKey(query.query);
      matches = [
        for (Label label in active)
          if (foldKey(label.name).startsWith(key) &&
              foldKey(label.name) != key)
            label,
      ];
    } else {
      matches = [
        for (SearchHit<Label> hit in searchItems<Label>(
          active,
          query.query,
          (label) => label.name,
        ))
          hit.item,
      ];
    }
    return matches.take(maxBarSuggestions).toList();
  }

  // Replaces the word under the caret with the name of `label` and a space, puts the caret after
  // the space, and returns the new text. The words are then applied like typed ones.
  String applySuggestion(CaretQuery query, Label label) {
    String text = noteController.text;
    String sigil = labelSpecOf(query.kind).sigil;
    String insert = sigil + label.name + " ";
    String next = text.replaceRange(query.start, query.end, insert);
    noteController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: query.start + insert.length),
    );
    return next;
  }

  // Writes the links and the dismissals of both kinds for `transactionPk`, in one database
  // transaction. It does nothing before the saved selection was read.
  Future<void> save(String transactionPk) async {
    if (!loaded) return;
    await database.transaction(() async {
      for (_KindState kind in _kinds.values) {
        await kind.spec.store.setTransactionLinks(
          transactionPk,
          kind.draft.selectedIds,
        );
        await database.setDismissedHashtags(
          transactionPk,
          kind.spec.hashtagKind,
          kind.draft.dismissedKeys,
        );
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    noteController.removeListener(_onNoteChanged);
    for (_KindState kind in _kinds.values) {
      kind.subscription?.cancel();
    }
    super.dispose();
  }
}

// Reads the saved selection and the dismissals of a transaction for `labels`.
Future<void> loadNoteLabels(NoteLabels labels, String transactionPk) async {
  Map<String, List<String>> tags = await tagStore.pksOfTransactions([
    transactionPk,
  ]);
  Map<String, List<String>> people = await personStore.pksOfTransactions([
    transactionPk,
  ]);
  Set<String> dismissedTags = await database.getDismissedTokens(
    transactionPk,
    HashtagKind.tag,
  );
  Set<String> dismissedPeople = await database.getDismissedTokens(
    transactionPk,
    HashtagKind.person,
  );
  labels.load(
    tagPks: tags[transactionPk] ?? const [],
    personPks: people[transactionPk] ?? const [],
    dismissedTags: dismissedTags,
    dismissedPeople: dismissedPeople,
  );
}
