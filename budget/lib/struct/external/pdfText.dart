import 'dart:math' as math;
import 'dart:typed_data';

// The text of a PDF statement with its positions (docs/features/external-accounts.md §5.4, EA4).
// PDFium reads the characters and their boxes (pdfiumText.dart); this file groups them into words,
// rows and cells in plain Dart, so the issuer parsers and their tests need no PDFium.
//
// Coordinates are points from the page's top-left corner: y grows downwards.

// A rectangle on a page.
abstract class PdfTextBox {
  const PdfTextBox();

  int get page;
  double get left;
  double get top;
  double get right;
  double get bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;

  // Returns how far this box and `other` overlap vertically, in points; 0 when they don't.
  double verticalOverlap(PdfTextBox other) =>
      math.max(0, math.min(bottom, other.bottom) - math.max(top, other.top));

  // Returns how far this box and `other` overlap horizontally, in points; 0 when they don't.
  double horizontalOverlap(PdfTextBox other) =>
      math.max(0, math.min(right, other.right) - math.max(left, other.left));
}

// One word: a run of characters without a space or a wide gap between them.
class PdfTextFragment extends PdfTextBox {
  const PdfTextFragment(
    this.text, {
    this.page = 0,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final String text;
  @override
  final int page;
  @override
  final double left;
  @override
  final double top;
  @override
  final double right;
  @override
  final double bottom;

  @override
  String toString() => "PdfTextFragment($text @ $page: $left, $top, $right, $bottom)";
}

// Words of one row that sit close together: a table cell, or a label with its words.
class PdfTextCell extends PdfTextBox {
  PdfTextCell(this.words)
    : assert(words.isNotEmpty),
      text = words.map((word) => word.text).join(" ");

  // Left to right.
  final List<PdfTextFragment> words;
  // The words joined with single spaces.
  final String text;

  @override
  int get page => words.first.page;
  @override
  double get left => words.map((w) => w.left).reduce(math.min);
  @override
  double get top => words.map((w) => w.top).reduce(math.min);
  @override
  double get right => words.map((w) => w.right).reduce(math.max);
  @override
  double get bottom => words.map((w) => w.bottom).reduce(math.max);
}

// Where a pattern matched in a row: the cell, the match, and the box of the words it covers.
class PdfTextMatch extends PdfTextBox {
  const PdfTextMatch({
    required this.row,
    required this.cell,
    required this.match,
    required this.left,
    required this.right,
  });

  final PdfTextRow row;
  final PdfTextCell cell;
  final RegExpMatch match;
  @override
  final double left;
  @override
  final double right;

  @override
  int get page => row.page;
  @override
  double get top => cell.top;
  @override
  double get bottom => cell.bottom;
}

// The words of a page that overlap vertically, as cells from left to right.
class PdfTextRow extends PdfTextBox {
  PdfTextRow(this.cells) : assert(cells.isNotEmpty);

  final List<PdfTextCell> cells;

  // Every word of the row, left to right.
  List<PdfTextFragment> get words => [for (PdfTextCell cell in cells) ...cell.words];

  // The cells' text, two spaces between cells.
  String get text => cells.map((cell) => cell.text).join("  ");

  @override
  int get page => cells.first.page;
  @override
  double get left => cells.first.left;
  @override
  double get top => cells.map((c) => c.top).reduce(math.min);
  @override
  double get right => cells.last.right;
  @override
  double get bottom => cells.map((c) => c.bottom).reduce(math.max);

  // Returns the first match of `pattern` in a cell of the row, with the box of the words the
  // match covers. Null when no cell matches.
  PdfTextMatch? find(RegExp pattern) {
    for (PdfTextCell cell in cells) {
      RegExpMatch? match = pattern.firstMatch(cell.text);
      if (match == null) continue;
      double? left;
      double? right;
      int offset = 0;
      for (PdfTextFragment word in cell.words) {
        int end = offset + word.text.length;
        if (end > match.start && offset < math.max(match.end, match.start + 1)) {
          left ??= word.left;
          right = word.right;
        }
        offset = end + 1;
      }
      return PdfTextMatch(
        row: this,
        cell: cell,
        match: match,
        left: left ?? cell.left,
        right: right ?? cell.right,
      );
    }
    return null;
  }

  @override
  String toString() => "PdfTextRow($page: $text)";
}

// One page: its size and its words.
class PdfTextPage {
  PdfTextPage({required this.index, required this.width, required this.height, required this.words});

  final int index;
  final double width;
  final double height;
  final List<PdfTextFragment> words;

  // The rows of the page, top to bottom.
  late final List<PdfTextRow> rows = pdfTextRows(words);
}

// The text of a whole statement.
class PdfStatementText {
  PdfStatementText(this.pages, {this.protected = false});

  final List<PdfTextPage> pages;
  // Whether the file has a security handler: a user or an owner password.
  final bool protected;

  // Every row, page by page and top to bottom.
  late final List<PdfTextRow> rows = [for (PdfTextPage page in pages) ...page.rows];

  // The rows' text, one row per line.
  late final String text = rows.map((row) => row.text).join("\n");
}

// The box of one character, as PDFium gives it, in top-down page coordinates.
class PdfCharBox {
  const PdfCharBox(this.left, this.top, this.right, this.bottom);

  final double left;
  final double top;
  final double right;
  final double bottom;
}

bool _isSpace(int code) =>
    code <= 0x20 || code == 0xA0 || code == 0x2028 || code == 0x2029 || code == 0xFEFF;

// Builds the words of a page from its characters and their boxes. A space, a line break or a gap
// wider than `gapFactor` times the character height ends a word, and so does a character more than
// a point above or below the word. Control characters are dropped. `boxes` has one box per UTF-16
// unit of `text`.
List<PdfTextFragment> pdfWordsFromChars(
  String text,
  List<PdfCharBox> boxes, {
  int page = 0,
  double gapFactor = 0.6,
}) {
  List<PdfTextFragment> words = [];
  StringBuffer current = StringBuffer();
  double left = 0, top = 0, right = 0, bottom = 0;
  double lastRight = 0;

  void close() {
    if (current.isEmpty) return;
    words.add(
      PdfTextFragment(
        current.toString(),
        page: page,
        left: left,
        top: top,
        right: right,
        bottom: bottom,
      ),
    );
    current.clear();
  }

  int count = math.min(text.length, boxes.length);
  for (int i = 0; i < count; i++) {
    int code = text.codeUnitAt(i);
    PdfCharBox box = boxes[i];
    if (_isSpace(code)) {
      close();
      continue;
    }
    if (code < 0x20 || (code >= 0x7F && code < 0xA0) || code == 0xFFFE || code == 0xFFFF) {
      continue;
    }
    double height = math.max(box.bottom - box.top, 1);
    if (current.isNotEmpty) {
      double wordHeight = math.max(bottom - top, 1);
      bool overlaps = math.min(bottom, box.bottom) - math.max(top, box.top) >= -1;
      bool near = box.left - lastRight <= gapFactor * math.max(height, wordHeight) &&
          box.left >= left - 1;
      if (!overlaps || !near) close();
    }
    if (current.isEmpty) {
      left = box.left;
      top = box.top;
      right = box.right;
      bottom = box.bottom;
    } else {
      left = math.min(left, box.left);
      top = math.min(top, box.top);
      right = math.max(right, box.right);
      bottom = math.max(bottom, box.bottom);
    }
    lastRight = box.right;
    current.writeCharCode(code);
  }
  close();
  return words;
}

// Drops the words that repeat an earlier word's text at almost the same place: within a quarter
// of the word's height, and at least half a point. Some statements draw their text two or four
// times, slightly offset, to make it look bold, and PDFium returns every copy.
List<PdfTextFragment> dropOverprintedWords(List<PdfTextFragment> words) {
  Map<String, List<PdfTextFragment>> keptByText = {};
  List<PdfTextFragment> kept = [];
  for (PdfTextFragment word in words) {
    double tolerance = math.max(0.5, word.height / 4);
    List<PdfTextFragment> same = keptByText.putIfAbsent(word.text, () => []);
    bool repeat = same.any(
      (other) =>
          other.page == word.page &&
          (other.left - word.left).abs() <= tolerance &&
          (other.top - word.top).abs() <= tolerance,
    );
    if (repeat) continue;
    same.add(word);
    kept.add(word);
  }
  return kept;
}

double _median(List<double> values) {
  if (values.isEmpty) return 0;
  List<double> sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

// Groups the words of one page into rows and each row's words into cells. A word joins a row when
// they overlap vertically by at least half the smaller height; marks such as "-" and "." have tiny
// boxes, which sit inside their row. A glyph more than `tallFactor` times the page's typical word
// height, such as a barcode beside a summary box, joins the row it overlaps most without stretching
// it, so it never pulls two lines into one row; tall words that overlap no row, such as a title,
// form rows of their own. Copies of a word drawn over itself count once (dropOverprintedWords).
// Within a row, two words share a cell when the gap between them is at most
// `cellGapFactor` times the row's typical word height: about two spaces. Rows come top to bottom,
// cells left to right.
List<PdfTextRow> pdfTextRows(
  List<PdfTextFragment> words, {
  double cellGapFactor = 0.75,
  double tallFactor = 2.5,
}) {
  words = dropOverprintedWords(words);
  double typicalHeight = math.max(_median([for (PdfTextFragment w in words) w.height]), 1);
  bool isTall(PdfTextFragment word) => word.height > tallFactor * typicalHeight;
  _RowGroups groups = _RowGroups()..addAll(words.where((w) => !isTall(w)));
  List<PdfTextFragment> alone = [];
  for (PdfTextFragment word in words.where(isTall)) {
    int? best;
    double bestOverlap = 0;
    for (int r = 0; r < groups.rows.length; r++) {
      double overlap =
          math.min(groups.bottoms[r], word.bottom) - math.max(groups.tops[r], word.top);
      double rowHeight = math.max(groups.bottoms[r] - groups.tops[r], 1);
      if (overlap >= 0.5 * rowHeight && overlap > bestOverlap) {
        best = r;
        bestOverlap = overlap;
      }
    }
    if (best == null) {
      alone.add(word);
    } else {
      groups.rows[best].add(word);
    }
  }
  _RowGroups tall = _RowGroups()..addAll(alone);
  List<List<PdfTextFragment>> rows = [...groups.rows, ...tall.rows];

  List<PdfTextRow> result = [];
  for (List<PdfTextFragment> row in rows) {
    row.sort((a, b) => a.left.compareTo(b.left));
    double typical = math.max(_median([for (PdfTextFragment w in row) w.height]), 3);
    double gap = cellGapFactor * typical;
    List<PdfTextCell> cells = [];
    List<PdfTextFragment> cell = [row.first];
    double cellRight = row.first.right;
    for (PdfTextFragment word in row.skip(1)) {
      if (word.left - cellRight <= gap) {
        cell.add(word);
      } else {
        cells.add(PdfTextCell(cell));
        cell = [word];
      }
      cellRight = math.max(cellRight, word.right);
    }
    cells.add(PdfTextCell(cell));
    result.add(PdfTextRow(cells));
  }
  result.sort((a, b) => a.top.compareTo(b.top));
  return result;
}

// Rows of words with their vertical extents. Words join in order of their vertical centre.
class _RowGroups {
  final List<List<PdfTextFragment>> rows = [];
  final List<double> tops = [];
  final List<double> bottoms = [];

  void addAll(Iterable<PdfTextFragment> words) {
    List<PdfTextFragment> sorted = [...words]
      ..sort((a, b) {
        int byY = a.centerY.compareTo(b.centerY);
        return byY != 0 ? byY : a.left.compareTo(b.left);
      });
    for (PdfTextFragment word in sorted) {
      double wordHeight = math.max(word.height, 1);
      double wordTop = word.centerY - wordHeight / 2;
      double wordBottom = word.centerY + wordHeight / 2;
      int? joined;
      for (int r = rows.length - 1; r >= 0 && r >= rows.length - 3; r--) {
        double rowHeight = math.max(bottoms[r] - tops[r], 1);
        double overlap = math.min(bottoms[r], wordBottom) - math.max(tops[r], wordTop);
        if (overlap >= 0.5 * math.min(rowHeight, wordHeight)) {
          joined = r;
          break;
        }
      }
      if (joined == null) {
        rows.add([word]);
        tops.add(wordTop);
        bottoms.add(wordBottom);
      } else {
        rows[joined].add(word);
        tops[joined] = math.min(tops[joined], wordTop);
        bottoms[joined] = math.max(bottoms[joined], wordBottom);
      }
    }
  }
}

// Why a PDF didn't open.
enum PdfOpenProblem {
  // The file has a user password and none was given.
  needsPassword,
  // The given password doesn't open the file.
  wrongPassword,
  // The file isn't a PDF that PDFium can read.
  unreadable,
}

class PdfOpenException implements Exception {
  const PdfOpenException(this.problem, [this.cause]);
  final PdfOpenProblem problem;
  // The error behind an unreadable file, such as PDFium failing to load.
  final Object? cause;

  @override
  String toString() => "PdfOpenException(${problem.name}${cause == null ? "" : ": $cause"})";
}

// Opens PDF statements. The app uses PDFium (pdfiumText.dart); tests use fakes.
abstract class PdfStatementReader {
  const PdfStatementReader();

  // Returns the text of `bytes`, opened with `password`. Throws PdfOpenException.
  Future<PdfStatementText> read(Uint8List bytes, {String? password});

  // Returns a copy of `bytes` without its security handler: the same pages, text and layout, and
  // no password. Throws PdfOpenException when `password` doesn't open the file.
  Future<Uint8List> decryptedCopy(Uint8List bytes, {String? password});
}
