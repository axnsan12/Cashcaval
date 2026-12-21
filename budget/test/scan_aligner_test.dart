import 'package:budget/struct/external/scan/snapshotAligner.dart';
import 'package:flutter_test/flutter_test.dart';

SnapshotAligner<String> aligner() => SnapshotAligner<String>(key: (s) => s);

List<String> rows(String letters) => letters.split("");

void main() {
  test("the first snapshot is the sequence", () {
    SnapshotAligner<String> a = aligner();
    AlignDecision d = a.add(rows("ABC"));
    expect(d.kind, AlignKind.first);
    expect(a.rows, rows("ABC"));
  });

  test("a snapshot scrolled down extends the end", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("ABCD"));
    AlignDecision d = a.add(rows("CDEF"));
    expect(d.kind, AlignKind.extended);
    expect(d.offset, 2);
    expect(d.overlap, 2);
    expect(d.added, 2);
    expect(a.rows, rows("ABCDEF"));
  });

  test("scrolling back adds nothing, and scrolling above the start prepends", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("CDEF"));
    expect(a.add(rows("DEF")).kind, AlignKind.contained);
    AlignDecision d = a.add(rows("ABCD"));
    expect(d.kind, AlignKind.extended);
    expect(d.offset, -2);
    expect(a.rows, rows("ABCDEF"));
    expect(a.add(rows("ABCD")).kind, AlignKind.contained);
    expect(a.rows, rows("ABCDEF"));
  });

  test("identical rows keep their count", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("XAAB"));
    // The second snapshot shows the same two As and a new row.
    a.add(rows("AABC"));
    expect(a.rows, rows("XAABC"));
    // A snapshot of just the two As is contained, not a third A.
    expect(a.add(rows("AA")).kind, AlignKind.contained);
    expect(a.rows, rows("XAABC"));
    // A single A somewhere in the middle is contained too.
    expect(a.add(rows("A")).kind, AlignKind.contained);
    expect(a.rows, rows("XAABC"));
  });

  test("a run of identical rows grows only when the snapshot shows more of them", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("QAAA"));
    a.add(rows("AAAZ"));
    expect(a.rows, rows("QAAAZ"));
  });

  test("a snapshot that disagrees where it overlaps starts a new segment", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("ABCD"));
    AlignDecision d = a.add(rows("BXD"));
    expect(d.kind, AlignKind.newSegment);
    expect(a.gaps, 1);
  });

  test("a fast fling leaves a gap, and a later snapshot that bridges it joins the segments", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("ABCD"));
    AlignDecision fling = a.add(rows("IJKL"));
    expect(fling.kind, AlignKind.newSegment);
    expect(a.gaps, 1);
    expect(a.segments, [rows("ABCD"), rows("IJKL")]);
    // The user scrolls back through the skipped rows.
    a.add(rows("DEFG"));
    expect(a.gaps, 1);
    AlignDecision bridge = a.add(rows("FGHIJ"));
    expect(bridge.joinedSegments, 1);
    expect(a.gaps, 0);
    expect(a.rows, rows("ABCDEFGHIJKL"));
  });

  test("a single overlapping row joins only when no other row repeats it", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("ABC"));
    expect(a.add(rows("CD")).kind, AlignKind.extended);
    expect(a.rows, rows("ABCD"));
    SnapshotAligner<String> b = aligner();
    b.add(rows("ABA"));
    // The A could be either of the two: not enough to place the snapshot.
    expect(b.add(rows("AZ")).kind, AlignKind.newSegment);
  });

  test("two similar snapshots on a repeating list pick the placement nearest the last one", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("ABABAB"));
    AlignDecision d = a.add(rows("ABAB"));
    expect(d.kind, AlignKind.contained);
    expect(d.candidates, greaterThan(1));
  });

  test("merges data that only a later snapshot has", () {
    SnapshotAligner<List<String>> a = SnapshotAligner<List<String>>(
      key: (r) => r.first,
      merge: (known, later) => known.length >= later.length ? known : later,
    );
    a.add([["A"], ["B", "heading"]]);
    a.add([["B"], ["C"]]);
    expect(a.rows.map((r) => r.length), [1, 2, 1]);
    a.reset();
    a.add([["A"], ["B"]]);
    a.add([["A", "x"], ["B", "y"], ["C"]]);
    expect(a.rows.map((r) => r.length), [2, 2, 1]);
  });

  test("an empty snapshot changes nothing", () {
    SnapshotAligner<String> a = aligner();
    a.add(rows("AB"));
    expect(a.add([]).kind, AlignKind.empty);
    expect(a.rows, rows("AB"));
  });
}
