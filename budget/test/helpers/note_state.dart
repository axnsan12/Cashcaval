import 'package:flutter/foundation.dart' show setEquals;

// What a note says, for comparing it in a test: its text, its tags and people, and its words that are turned off. Records
// don't work for that, because they compare the sets in them by identity.
class NoteState {
  const NoteState(this.note, this.labels, [this.off = const {}]);

  final String note;
  final Set<String> labels;
  final Set<String> off;

  @override
  bool operator ==(Object other) =>
      other is NoteState && note == other.note && setEquals(labels, other.labels) && setEquals(off, other.off);

  @override
  int get hashCode => note.hashCode;

  @override
  String toString() => '"$note" $labels, off $off';
}
