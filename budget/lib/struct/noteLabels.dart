import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labelNotes.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/linkHighlighter.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show TextEditingValue, TextInputFormatter;
import 'package:flutter/widgets.dart';

// The most suggestions the bar above the keyboard shows.
const int maxBarSuggestions = 5;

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

// What one kind keeps while a note is edited.
class _KindState {
  _KindState(this.spec);

  final LabelKindSpec spec;
  // The keys of the labels that the note names, in the order of the note.
  List<String> selected = [];
  // The labels of the database, and all labels of the page: these and the unsaved ones.
  List<Label> stored = [];
  List<Label> labels = [];
  Map<String, Label> byPk = {};
  Map<String, Label> byKey = {};
  // The keys of the labels to suggest, best first.
  List<String> suggested = [];
  Map<String, int> usage = {};
  StreamSubscription<List<Label>>? subscription;
  // Whether the labels were read. Until then the selection is the saved one.
  bool ready = false;

  void setLabels(List<Label> next) {
    labels = next;
    byPk = {for (Label label in next) label.pk: label};
    byKey = {for (Label label in next.reversed) labelKey(label.name): label};
  }
}

// The tags and the people of the note that a page edits (docs/features/tags-and-people.md §4.1, §4.3 and §6.3). The note
// decides: a label is selected when its word is in the text and isn't turned off. A tap on a chip changes the text.
//
// The page reads the selection from here, shows the rows from it, and calls `save` with the transaction. A word that
// names nothing makes a new label only after the user changed the text, so opening and saving a transaction without
// touching its note changes nothing.
class NoteLabels extends ChangeNotifier {
  NoteLabels({
    required this.noteController,
    this.loaded = true,
    Iterable<String> tagPks = const [],
    Iterable<String> personPks = const [],
    Set<String> offWords = const {},
    this.onChanged,
    this.onFull,
    UnsavedLabels? unsaved,
    // The labels of a page that had this note before and closed. What happened to them since changes the note as if it
    // had been open all the time.
    NoteLabels? closed,
    this.fixedTagPks = const [],
    this.fixedPersonPks = const [],
    this.isOpen,
    // Whether the text counts as entered by the user from the start, as the one of a link that adds a transaction.
    bool entered = false,
    bool watchLabels = true,
  }) : unsaved = unsaved ?? UnsavedLabels(),
       _touched = entered {
    _setSaved(tagPks, personPks, offWords);
    if (closed != null) {
      for (_KindState kind in _kinds.values) {
        kind.stored = closed._kinds[kind.spec.kind]!.stored;
        kind.setLabels(closed.labelsOf(kind.spec.kind));
      }
    }
    _lastText = noteController.text;
    _untyped = findNoteWords(_lastText);
    noteController.addListener(_onNoteChanged);
    this.unsaved.addListener(_onUnsavedChanged);
    this.unsaved.addHolder(_holder);
    if (watchLabels) {
      for (_KindState kind in _kinds.values) {
        kind.subscription = kind.spec.store.watchAll().listen((labels) {
          _refreshLabels(kind, stored: labels);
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
  }

  final TextEditingController noteController;

  // Whether the saved selection has been read. Saving before that would erase it.
  bool loaded;

  // Called after the selection or the turned-off words changed, from a tap or from the text.
  final VoidCallback? onChanged;

  // Called when the note has no room for the word of a label.
  final VoidCallback? onFull;

  // The labels made on this page. `save` creates the ones that the note names.
  final UnsavedLabels unsaved;

  // The labels of the whole receipt, for the note of one of its items. The item has them, but they aren't in its note.
  final List<String> fixedTagPks;
  final List<String> fixedPersonPks;

  // Whether the user can still edit this note. A closed sheet keeps no new label alive while it slides out. Null means
  // always.
  final bool Function()? isOpen;

  final Map<LabelKind, _KindState> _kinds = {
    LabelKind.tag: _KindState(tagSpec),
    LabelKind.person: _KindState(personSpec),
  };
  late final LabelHolder _holder = LabelHolder(
    has: (pk) =>
        isOpen?.call() != false &&
        // A saved label gets its word once the labels are read.
        (_names(pk) || _kinds.values.any((kind) => !kind.ready && kind.selected.contains(pk))),
    replace: (old, now) {
      if (now == null) _turnOffWord(old);
    },
  );

  // The words that are turned off, and the ones that were when they were last read.
  Set<String> _off = {};
  Set<String> _savedOff = {};
  // The words of the text that the user didn't type since the page opened: the ones it had, and the ones that taps wrote.
  List<NoteWord> _untyped = [];
  // The note before and after the last tap that changed it, with the word of its chip, until the text changes.
  (String before, String after, String word)? _tapped;
  // What this class changed in the note by itself: names that changed while the page was open, and words that the saved
  // note lacked.
  final List<String Function(String note)> _ownChanges = [];
  // The selection that `onChanged` was last called with.
  List<String> _reported = [];
  bool _writing = false;
  bool _reading = false;
  String _lastText = "";
  bool _touched;
  bool _focused = false;
  // Whether the keyboard closed while the note kept its focus, and nothing was typed since.
  bool _keyboardClosed = false;
  late TextSelection _lastSelection = noteController.selection;
  bool _disposed = false;

  List<Label> labelsOf(LabelKind kind) => _kinds[kind]!.labels;
  Label? labelOf(LabelKind kind, String pk) => _kinds[kind]!.byPk[pk];
  // The tags and people of the database, as they were last read.
  Iterable<Label> get storedLabels => _kinds.values.expand((kind) => kind.stored);
  List<String> suggestedOf(LabelKind kind) => _kinds[kind]!.suggested;
  Map<String, int> usageOf(LabelKind kind) => _kinds[kind]!.usage;
  List<String> selectedPks(LabelKind kind) => List.unmodifiable(_kinds[kind]!.selected);
  List<String> fixedPks(LabelKind kind) => kind == LabelKind.tag ? fixedTagPks : fixedPersonPks;
  bool isSelected(LabelKind kind, String pk) => _kinds[kind]!.selected.contains(pk);
  bool isFixed(LabelKind kind, String pk) => fixedPks(kind).contains(pk);
  Set<String> get offWords => Set.unmodifiable(_off);

  // The words of the note that are turned off, as labels. One that no label has is made up, so that the row can show it.
  List<Label> offLabelsOf(LabelKind kind) {
    _KindState state = _kinds[kind]!;
    Set<String> seen = {};
    return [
      for (NoteWord word in findNoteWords(noteController.text))
        if (word.sigil == state.spec.sigil && _off.contains(word.id) && seen.add(word.id))
          state.byKey[word.key] ?? state.spec.store.draft(word.name, pk: word.id),
    ];
  }

  // Whether the label was made on this page and is not in the database yet.
  bool isUnsaved(LabelKind kind, String pk) =>
      unsaved.contains(pk) && !_kinds[kind]!.stored.any((label) => label.pk == pk);

  // Whether other words are turned off than the saved ones. The page compares the text itself.
  bool get offWordsChanged => _off.length != _savedOff.length || !_off.containsAll(_savedOff);

  // Returns a saved note with what this class changed in it by itself since the page opened, for telling whether the user
  // changed it.
  String withOwnChanges(String note) => _ownChanges.fold(note, (note, change) => change(note));

  void _setSaved(Iterable<String> tagPks, Iterable<String> personPks, Set<String> offWords) {
    _kinds[LabelKind.tag]!.selected = tagPks.toList();
    _kinds[LabelKind.person]!.selected = personPks.toList();
    _off = {...offWords};
    _savedOff = {...offWords};
    _reported = _selection();
  }

  // What `onChanged` tells about, as one list: the selected tags and people and the words that are off.
  List<String> _selection() => [
    for (_KindState kind in _kinds.values) ...[...kind.selected, ""],
    ..._off.toList()..sort(),
  ];

  // Replaces the saved selection and turned-off words, after they were read from the database.
  void load({
    required Iterable<String> tagPks,
    required Iterable<String> personPks,
    required Set<String> offWords,
  }) {
    _setSaved(tagPks, personPks, offWords);
    loaded = true;
    for (_KindState kind in _kinds.values) {
      if (kind.ready) _writeMissing(kind);
    }
    _read();
  }

  // Replaces the note with a text that the user didn't type, such as the one of merged items. The labels `tagPks` and
  // `personPks` get their words in it.
  void replaceNote(
    String text, {
    Set<String> offWords = const {},
    Iterable<String> tagPks = const [],
    Iterable<String> personPks = const [],
  }) {
    for (MapEntry<LabelKind, Iterable<String>> wanted in {
      LabelKind.tag: tagPks,
      LabelKind.person: personPks,
    }.entries) {
      for (String pk in wanted.value) {
        Label? label = labelOf(wanted.key, pk);
        if (label == null) continue;
        text = withNoteWord(text, labelSpecOf(wanted.key).sigil, label.name, limit: NOTE_LIMIT) ?? text;
      }
    }
    _off = {...offWords};
    for (LabelKind kind in LabelKind.values) {
      for (String pk in kind == LabelKind.tag ? tagPks : personPks) {
        if (labelOf(kind, pk) case Label label) {
          _off.remove(wordId(labelSpecOf(kind).sigil, labelKey(label.name)));
        }
      }
    }
    _writeNote(text);
    _touched = true;
    _read();
  }

  // The room that the words of labels take at the end of a note which has none of them.
  int lengthOfWords(Iterable<String> tagPks, Iterable<String> personPks) => [
    for (String pk in tagPks) labelOf(LabelKind.tag, pk),
    for (String pk in personPks) labelOf(LabelKind.person, pk),
  ].nonNulls.fold(0, (length, label) => length + label.name.length + 2);

  // Replaces the stored labels of a kind without the database, for tests and for pages that hold their own list.
  void setLabels(LabelKind kind, List<Label> labels) => _refreshLabels(_kinds[kind]!, stored: labels);

  // Takes a label off the page: one that was just deleted, without waiting for the list to be read again, or an unsaved
  // one, whose word leaves the note.
  void removeLabel(LabelKind kind, String pk) {
    if (isUnsaved(kind, pk)) {
      Label? label = labelOf(kind, pk);
      String sigil = labelSpecOf(kind).sigil;
      if (label != null) _writeNote(withoutNoteWord(noteController.text, sigil, labelKey(label.name)));
      unsaved.remove(pk);
      _read();
      return;
    }
    setLabels(kind, [
      for (Label label in _kinds[kind]!.stored)
        if (label.pk != pk) label,
    ]);
  }

  // Turns off the words of a label that is about to get another name, for a user who leaves the notes alone. The other
  // notes of the page follow.
  void turnOff(LabelKind kind, String pk) {
    if (labelOf(kind, pk) case Label label) unsaved.replaceInHolders(label, null);
  }

  // Turns off the words of a label that is gone or was renamed. The saved note has them off by then too, or lost them, so
  // this is no change to ask about.
  void _turnOffWord(Label label) {
    String word = wordId(labelSpecOf(label.kind).sigil, labelKey(label.name));
    if (!_kinds[label.kind]!.selected.contains(label.pk)) return;
    _off.add(word);
    _savedOff.add(word);
    _read();
  }

  // Whether the text has the word of a label, also one that is turned off.
  bool _names(String pk) {
    // A label that another note of the page just made can be missing in the lists of this one.
    Label? label = unsaved[pk] ?? labelOf(LabelKind.tag, pk) ?? labelOf(LabelKind.person, pk);
    if (label == null) return false;
    String sigil = labelSpecOf(label.kind).sigil;
    String key = labelKey(label.name);
    return findNoteWords(noteController.text).any((word) => word.names(sigil, key));
  }

  void _onUnsavedChanged() {
    for (_KindState kind in _kinds.values) {
      _refreshLabels(kind);
    }
  }

  // Shows the stored labels, which `stored` replaces, and the unsaved ones. The words of a label that was deleted are
  // turned off, so that they don't make it again. The words of one that got another name follow it.
  void _refreshLabels(_KindState kind, {List<Label>? stored}) {
    if (_disposed) return;
    bool first = !kind.ready && stored != null;
    if (stored != null) {
      kind.stored = stored;
      kind.ready = true;
    }
    Set<String> storedPks = {for (Label label in kind.stored) label.pk};
    Map<String, Label> before = kind.byPk;
    kind.setLabels([
      ...kind.stored,
      for (Label label in unsaved.of(kind.spec.kind))
        if (!storedPks.contains(label.pk)) label,
    ]);
    if (_reading) return;
    String sigil = kind.spec.sigil;
    for (Label old in before.values) {
      String key = labelKey(old.name);
      Label? now = kind.byPk[old.pk] ?? kind.byKey[key];
      if (now != null && now.pk == old.pk && labelKey(now.name) == key) continue;
      if (now == null) {
        unsaved.replaceInHolders(old, null);
        continue;
      }
      if (kind.selected.contains(old.pk) && !kind.byKey.containsKey(key)) {
        var (String text, Set<String> off) = noteAfterLabelChange(noteController.text, _off, old, now);
        if (text == noteController.text) {
          _turnOffWord(old);
        } else {
          _ownChanges.add((note) => withNoteWordRenamed(note, sigil, key, now.name));
          _off = off;
          _writeNote(text);
        }
      }
      unsaved.replaceInHolders(old, now);
    }
    if (first && loaded) _writeMissing(kind);
    _read();
  }

  // Writes the words of saved labels that the note lacks. A note has them all, unless something went wrong.
  void _writeMissing(_KindState kind) {
    String text = noteController.text;
    for (String pk in kind.selected) {
      Label? label = kind.byPk[pk];
      if (label == null) continue;
      String add(String note) => withNoteWord(note, kind.spec.sigil, label.name, limit: NOTE_LIMIT) ?? note;
      if (add(text) != text) _ownChanges.add(add);
      text = add(text);
      _off.remove(wordId(kind.spec.sigil, labelKey(label.name)));
    }
    if (text != noteController.text) _writeNote(text);
  }

  // Tells whether the note box has the focus. The word under the caret is open while it has, unless the keyboard closes.
  void setNoteFocused(bool focused) {
    if (_focused == focused) return;
    _focused = focused;
    _keyboardClosed = false;
    _read();
  }

  // Tells that the keyboard opened or closed under the focused note. Closing it finishes the word under the caret, like a
  // space typed after it, and leaves the text and the caret alone. The word is open again once the keyboard is back, or
  // once the user types or moves the caret without it.
  void setKeyboardShown(bool shown) {
    bool closed = _focused && !shown;
    if (_keyboardClosed == closed) return;
    _keyboardClosed = closed;
    _read();
  }

  // Finishes the word under the caret, before the note is saved.
  void finishWord() {
    if (_caret == null) return;
    _keyboardClosed = true;
    _read();
  }

  void _onNoteChanged() {
    String text = noteController.text;
    TextSelection selection = noteController.selection;
    if (!_writing && (text != _lastText || selection != _lastSelection)) _keyboardClosed = false;
    _lastSelection = selection;
    if (text != _lastText) {
      _followText(_lastText, text);
      _lastText = text;
      if (!_writing) {
        _touched = true;
        _tapped = null;
      }
    }
    if (!_writing) _read();
  }

  // Finds the words of `after` that the user didn't type: the ones from before that the change left alone, and the ones
  // that this class wrote.
  void _followText(String before, String after) {
    int shorter = before.length < after.length ? before.length : after.length;
    int start = 0;
    while (start < shorter && before[start] == after[start]) start++;
    int tail = 0;
    while (tail < shorter - start && before[before.length - 1 - tail] == after[after.length - 1 - tail]) tail++;
    int changedTo = before.length - tail;
    int shift = after.length - before.length;
    Set<(int, String)> kept = {
      for (NoteWord word in _untyped)
        if (word.end <= start)
          (word.start, word.name)
        else if (word.start >= changedTo)
          (word.start + shift, word.name),
    };
    _untyped = [
      for (NoteWord word in findNoteWords(after))
        if (kept.contains((word.start, word.name)) ||
            _writing && word.end > start && word.start < after.length - tail)
          word,
    ];
  }

  bool _isTyped(NoteWord word) =>
      !_untyped.any((other) => other.start == word.start && other.sigil == word.sigil && other.name == word.name);

  int? get _caret {
    TextSelection selection = noteController.selection;
    if (!_focused || _keyboardClosed) return null;
    if (!selection.isValid || !selection.isCollapsed) return null;
    return selection.baseOffset;
  }

  // Reads the note: which labels it names, and which words make new ones. The word under the caret keeps what it was.
  void _read() {
    if (_disposed || _reading) return;
    _reading = true;
    int? caret = _caret;
    List<NoteWord> words = findNoteWords(noteController.text);
    _off = {for (NoteWord word in words) if (_off.contains(word.id)) word.id};
    List<TextRange> accents = [];
    for (_KindState kind in _kinds.values) {
      if (!kind.ready) continue;
      List<String> selected = [];
      for (NoteWord word in words) {
        if (word.sigil != kind.spec.sigil || _off.contains(word.id)) continue;
        bool open = caret != null && caret > word.start && caret <= word.end;
        Label? label = kind.byKey[word.key];
        if (open && !kind.selected.contains(label?.pk)) continue;
        if (label == null) {
          if (!_touched || !word.makesLabel) continue;
          label = kind.spec.store.draft(word.name);
          unsaved.put(kind.spec.kind, label);
        }
        if (!selected.contains(label.pk)) selected.add(label.pk);
        accents.add(TextRange(start: word.start, end: word.end));
      }
      kind.selected = selected;
      // An unsaved label goes with the last word that names it.
      for (Label label in unsaved.of(kind.spec.kind)) {
        if (!_names(label.pk) && !unsaved.isHeld(label.pk, except: _holder)) unsaved.remove(label.pk);
      }
    }
    if (noteController case LinkHighlighter controller) {
      controller.setAccents(accents..sort((a, b) => a.start.compareTo(b.start)));
    }
    _reading = false;
    List<String> selection = _selection();
    if (!listEquals(selection, _reported)) {
      _reported = selection;
      onChanged?.call();
    }
    notifyListeners();
  }

  // Selects or unselects a label from a tap on its chip or its row. A chip of a word that no label has goes by the word.
  void toggle(LabelKind kind, Label label) {
    if (isFixed(kind, label.pk)) return;
    isSelected(kind, label.pk) ? _turnOff(kind, label) : _turnOn(kind, label);
    _read();
  }

  void select(LabelKind kind, Label label) {
    if (isSelected(kind, label.pk) || isFixed(kind, label.pk)) return;
    _turnOn(kind, label);
    _read();
  }

  // Unselects every label of the kind.
  void clear(LabelKind kind) {
    for (String pk in _kinds[kind]!.selected.reversed.toList()) {
      if (labelOf(kind, pk) case Label label) _turnOff(kind, label);
    }
    _read();
  }

  // Puts the note back as it was before the last tap, when that one was on the same chip and nothing changed since.
  bool _undoTap(String word) {
    if (_tapped case (String before, String after, String tapped) when after == noteController.text && tapped == word) {
      _writeNote(before);
      _tapped = null;
      return true;
    }
    return false;
  }

  // Counts the word of the label, or writes it at the end of the note.
  void _turnOn(LabelKind kind, Label label) {
    String word = wordId(labelSpecOf(kind).sigil, labelKey(label.name));
    if (!_undoTap(word)) {
      String text = noteController.text;
      String? next = withNoteWord(text, labelSpecOf(kind).sigil, label.name, limit: NOTE_LIMIT);
      if (next == null) {
        onFull?.call();
        return;
      }
      if (next != text) {
        _writeNote(next);
        _tapped = (text, next, word);
      }
    }
    _touched = true;
    _off.remove(word);
    // The word counts from the tap on, also with the caret still at its end.
    if (labelOf(kind, label.pk) != null) _kinds[kind]!.selected = [..._kinds[kind]!.selected, label.pk];
  }

  // Takes the words of the label out of the note, except the ones that the user typed. Those are turned off.
  void _turnOff(LabelKind kind, Label label) {
    String sigil = labelSpecOf(kind).sigil;
    String text = noteController.text;
    String key = labelKey(label.name);
    _touched = true;
    if (_undoTap(wordId(sigil, key))) return;
    String next = withoutNoteWord(text, sigil, key, keep: _isTyped);
    if (findNoteWords(next).any((word) => word.names(sigil, key))) _off.add(wordId(sigil, key));
    if (next == text) return;
    _writeNote(next);
    _tapped = (text, next, wordId(sigil, key));
  }

  // Replaces the note and puts the caret at its end. This is not an edit of the user.
  void _writeNote(String text) {
    if (text == noteController.text) return;
    _writing = true;
    noteController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _writing = false;
  }

  // Selects the label named `name`, and makes it on the page when there is none.
  void createAndSelect(LabelKind kind, String name) {
    Label? label = _kinds[kind]!.byKey[labelKey(name)];
    label == null ? addLabel(kind, labelSpecOf(kind).store.draft(name)) : select(kind, label);
  }

  // Adds a label that was made on the page, and selects it.
  void addLabel(LabelKind kind, Label label) {
    _reading = true;
    unsaved.put(kind, label);
    _reading = false;
    _turnOn(kind, label);
    _read();
  }

  // The word under the caret after a sigil, or null when the caret is not in one.
  CaretQuery? get caretQuery {
    int? caret = _caret;
    String text = noteController.text;
    if (caret == null || caret > text.length) return null;
    int start = caret - 1;
    while (start >= 0 && caret - start <= maxNewNameLength + 1 && text[start] != tagSigil && text[start] != personSigil) {
      if (text[start].trim().isEmpty) return null;
      start--;
    }
    if (start < 0 || (text[start] != tagSigil && text[start] != personSigil)) return null;
    if (!canStartNoteWord(text, start)) return null;
    return CaretQuery(
      kind: kindOfSigil(text[start]),
      start: start,
      end: caret,
      query: text.substring(start + 1, caret),
    );
  }

  // The labels the bar offers for the word under the caret, at most `maxBarSuggestions`. An empty word gives the
  // suggested labels.
  List<Label> suggestionsFor(CaretQuery query) {
    _KindState state = _kinds[query.kind]!;
    List<Label> active = [
      for (Label label in state.labels)
        if (!label.archived) label,
    ];
    if (query.query.isNotEmpty) {
      return [
        for (SearchHit<Label> hit
            in searchItems<Label>(active, query.query, (label) => label.name).take(maxBarSuggestions))
          hit.item,
      ];
    }
    Map<String, int> rank = {
      for (int i = 0; i < state.suggested.length; i++) state.suggested[i]: i,
    };
    active.sort((a, b) {
      int byRank = (rank[a.pk] ?? 1 << 20).compareTo(rank[b.pk] ?? 1 << 20);
      return byRank != 0 ? byRank : labelKey(a.name).compareTo(labelKey(b.name));
    });
    return active.take(maxBarSuggestions).toList();
  }

  // Replaces the word under the caret with the name of `label` and a space, puts the caret after the space, and returns
  // the new text. The word counts as typed.
  String applySuggestion(CaretQuery query, Label label) {
    String text = noteController.text;
    String insert = labelSpecOf(query.kind).sigil + label.name + " ";
    String next = text.replaceRange(query.start, query.end, insert);
    if (next.length > NOTE_LIMIT && next.length > text.length) {
      onFull?.call();
      return text;
    }
    noteController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: query.start + insert.length),
    );
    return next;
  }

  // Creates the unsaved labels that the note names, and returns the key in the database for the key of each.
  Future<Map<String, String>> createUnsaved() => unsaved.insert({
    for (_KindState kind in _kinds.values) ...kind.selected,
  });

  // Writes the links and the turned-off words for `transactionPk`, and creates the unsaved labels that the note names, in
  // one database transaction. It does nothing before the saved selection was read.
  Future<void> save(String transactionPk) async {
    if (!loaded) return;
    finishWord();
    await database.transaction(() async {
      await createUnsaved();
      await linkPageNote(database, transactionPk, off: _off, selected: [
        for (_KindState kind in _kinds.values)
          for (String pk in kind.selected) ?kind.byPk[pk],
      ]);
    });
  }

  // Keeps the labels as they are now, for a page that closes and whose note is saved later.
  void stopWatching() {
    for (_KindState kind in _kinds.values) {
      kind.subscription?.cancel();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    noteController.removeListener(_onNoteChanged);
    unsaved.removeListener(_onUnsavedChanged);
    unsaved.removeHolder(_holder);
    stopWatching();
    super.dispose();
  }
}

// Keeps a note box at NOTE_LIMIT characters. A longer note from before stays whole, and can only get shorter.
class NoteLimitFormatter extends TextInputFormatter {
  const NoteLimitFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    int longest = oldValue.text.length > NOTE_LIMIT ? oldValue.text.length : NOTE_LIMIT;
    int over = newValue.text.length - longest;
    if (over <= 0) return newValue;
    // What was put in at the caret is cut where the room ends.
    int caret = newValue.selection.isValid ? newValue.selection.baseOffset : newValue.text.length;
    int inserted = newValue.text.length - oldValue.text.length + oldValue.selection.end - oldValue.selection.start;
    if (over >= inserted || caret < over) return oldValue;
    return TextEditingValue(
      text: newValue.text.replaceRange(caret - over, caret, ""),
      selection: TextSelection.collapsed(offset: caret - over),
    );
  }
}

// Reads the saved selection and the turned-off words of a transaction for `labels`.
Future<void> loadNoteLabels(NoteLabels labels, String transactionPk) async {
  Map<String, List<String>> tags = await tagStore.pksOfTransactions([transactionPk]);
  Map<String, List<String>> people = await personStore.pksOfTransactions([transactionPk]);
  Set<String> offWords = await offWordsOfRow(database, transactionPk);
  labels.load(
    tagPks: tags[transactionPk] ?? const [],
    personPks: people[transactionPk] ?? const [],
    offWords: offWords,
  );
}
