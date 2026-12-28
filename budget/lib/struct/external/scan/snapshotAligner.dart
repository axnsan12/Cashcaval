// Merges the rows of successive snapshots into one sequence (docs/features/external-accounts.md
// §5.4 step 5 and §7.3). A snapshot is placed where all of its rows that overlap the sequence
// agree, so two identical rows (two coffees of one price on one day) keep their count, and a list
// scrolled down and back up adds nothing twice. Rows with equal keys can still be told apart by
// `conflicts`, as the same payment on two days is. A snapshot that overlaps nothing, as after a fast
// fling, starts a new segment, and a later snapshot that bridges two segments joins them.

// How a snapshot was placed.
enum AlignKind {
  // The snapshot had no rows.
  empty,
  // The first snapshot, or the first after a reset.
  first,
  // Every row was already known.
  contained,
  // The snapshot added rows at the end or at the start of a segment.
  extended,
  // The snapshot overlaps nothing known: rows were skipped in between.
  newSegment,
}

// What the aligner decided for one snapshot, for the diagnostics.
class AlignDecision {
  const AlignDecision({
    required this.kind,
    this.segment = 0,
    this.offset = 0,
    this.overlap = 0,
    this.added = 0,
    this.joinedSegments = 0,
    this.candidates = 0,
  });

  final AlignKind kind;
  // The segment the snapshot went into.
  final int segment;
  // The index in the segment where the snapshot's first row sits. Negative when the snapshot
  // starts above the segment.
  final int offset;
  // How many rows of the snapshot were already in the segment.
  final int overlap;
  final int added;
  // How many segments this snapshot joined into one.
  final int joinedSegments;
  // How many placements agreed equally well before the closest to the last one was chosen.
  final int candidates;

  Map<String, Object?> toJson() => {
        "kind": kind.name,
        "segment": segment,
        "offset": offset,
        "overlap": overlap,
        "added": added,
        if (joinedSegments > 0) "joined": joinedSegments,
        if (candidates > 1) "candidates": candidates,
      };
}

class _Placement {
  const _Placement(this.offset, this.overlap, this.candidates);
  final int offset;
  final int overlap;
  final int candidates;
}

// Aligns lists of rows of type T by a key that is equal for the same row.
class SnapshotAligner<T> {
  SnapshotAligner({required this.key, this.conflicts, this.merge});

  final String Function(T) key;
  // Returns whether two rows with the same key are known to be different rows. Without it, rows with
  // the same key always agree.
  final bool Function(T known, T later)? conflicts;
  // Combines a known row with the same row from a later snapshot, for the data that only one of
  // them has. Without it the known row stays.
  final T Function(T known, T later)? merge;

  final List<List<T>> _segments = [];
  int _lastSegment = 0;
  int _lastOffset = 0;

  // The aligned rows in segments. More than one segment means rows may be missing between them.
  List<List<T>> get segments => [for (List<T> s in _segments) List.unmodifiable(s)];

  // All aligned rows, segment after segment.
  List<T> get rows => [for (List<T> s in _segments) ...s];

  int get segmentCount => _segments.length;

  // The number of places where rows may have been skipped.
  int get gaps => _segments.isEmpty ? 0 : _segments.length - 1;

  void reset() {
    _segments.clear();
    _lastSegment = 0;
    _lastOffset = 0;
  }

  bool _agree(T known, T later) => key(known) == key(later) && !(conflicts?.call(known, later) ?? false);

  // Returns the best placement of `items` on `segment`, or null when none agrees well enough. Every
  // overlapping row has to agree. A placement that adds rows needs two overlapping rows, or one
  // that agrees with no other row of the snapshot or the segment. A snapshot that lies wholly inside
  // the segment adds nothing, so any agreeing placement will do.
  _Placement? _place(List<T> items, List<T> segment, int preferredOffset) {
    _Placement? best;
    int ties = 0;
    for (int p = -(items.length - 1); p < segment.length; p++) {
      int from = p < 0 ? -p : 0;
      int to = (p + items.length > segment.length ? segment.length - p : items.length);
      int overlap = to - from;
      if (overlap <= 0) continue;
      bool agrees = true;
      for (int i = from; i < to; i++) {
        if (!_agree(segment[p + i], items[i])) {
          agrees = false;
          break;
        }
      }
      if (!agrees) continue;
      bool inside = p >= 0 && p + items.length <= segment.length;
      if (!inside && overlap < 2) {
        T later = items[from];
        T known = segment[p + from];
        int inSnapshot = items.where((r) => _agree(known, r)).length;
        int inSegment = segment.where((r) => _agree(r, later)).length;
        if (inSnapshot > 1 || inSegment > 1) continue;
      }
      bool better = best == null ||
          overlap > best.overlap ||
          (overlap == best.overlap &&
              (p - preferredOffset).abs() < (best.offset - preferredOffset).abs());
      if (best == null || overlap > best.overlap) {
        ties = 1;
      } else if (overlap == best.overlap) {
        ties++;
      }
      if (better) best = _Placement(p, overlap, ties);
    }
    return best == null ? null : _Placement(best.offset, best.overlap, ties);
  }

  int _apply(int segmentIndex, List<T> items, _Placement placement) {
    List<T> segment = _segments[segmentIndex];
    int p = placement.offset;
    int added = 0;
    if (merge != null) {
      for (int i = 0; i < items.length; i++) {
        int at = p + i;
        if (at >= 0 && at < segment.length) segment[at] = merge!(segment[at], items[i]);
      }
    }
    if (p < 0) {
      segment.insertAll(0, items.sublist(0, -p));
      added += -p;
      p = 0;
    }
    int end = p + items.length;
    if (end > segment.length) {
      int known = segment.length - p;
      segment.addAll(items.sublist(known));
      added += items.length - known;
    }
    return added;
  }

  // Whether `items` overlap a segment well enough to be placed on it.
  bool fits(List<T> items) => _segments.any((s) => _place(items, s, 0) != null);

  // Places a snapshot's rows and returns what happened.
  AlignDecision add(List<T> items) {
    if (items.isEmpty) return const AlignDecision(kind: AlignKind.empty);
    if (_segments.isEmpty) {
      _segments.add(List.of(items));
      _lastSegment = 0;
      _lastOffset = 0;
      return AlignDecision(kind: AlignKind.first, added: items.length);
    }
    int bestSegment = -1;
    _Placement? best;
    for (int s = 0; s < _segments.length; s++) {
      _Placement? placement = _place(
        items,
        _segments[s],
        s == _lastSegment ? _lastOffset : 0,
      );
      if (placement != null && (best == null || placement.overlap > best.overlap)) {
        best = placement;
        bestSegment = s;
      }
    }
    if (best == null) {
      _segments.add(List.of(items));
      _lastSegment = _segments.length - 1;
      _lastOffset = 0;
      return AlignDecision(
        kind: AlignKind.newSegment,
        segment: _lastSegment,
        added: items.length,
      );
    }
    int added = _apply(bestSegment, items, best);
    _lastSegment = bestSegment;
    _lastOffset = best.offset < 0 ? 0 : best.offset;
    int joined = _joinSegments();
    return AlignDecision(
      kind: added == 0 ? AlignKind.contained : AlignKind.extended,
      segment: _lastSegment,
      offset: best.offset,
      overlap: best.overlap,
      added: added,
      joinedSegments: joined,
      candidates: best.candidates,
    );
  }

  // Joins segments that now overlap, as when the user scrolls back through a gap. Returns how many
  // segments were absorbed.
  int _joinSegments() {
    int joined = 0;
    bool changed = true;
    while (changed && _segments.length > 1) {
      changed = false;
      for (int a = 0; a < _segments.length && !changed; a++) {
        for (int b = 0; b < _segments.length && !changed; b++) {
          if (a == b) continue;
          _Placement? placement = _place(_segments[b], _segments[a], 0);
          if (placement == null) continue;
          _apply(a, _segments[b], placement);
          _segments.removeAt(b);
          if (_lastSegment == b) {
            _lastSegment = a > b ? a - 1 : a;
          } else if (_lastSegment > b) {
            _lastSegment--;
          }
          joined++;
          changed = true;
        }
      }
    }
    return joined;
  }
}
