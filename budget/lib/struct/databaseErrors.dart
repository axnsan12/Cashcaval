import 'package:budget/struct/storage/errorForLog.dart';

// SQLite's codes for a file that it can't open or read, or that is damaged.
const Set<int> _unreadableCodes = {10, 11, 14, 26};

// Whether an error says that a database can't be read, or lacks a part of its schema. Goes by the text, because the error
// can come out of another isolate, which passes on only that. Its first line has SQLite's code and message, and the next
// ones the values of the query. SQLite puts its more precise codes above the first eight bits.
bool isUnreadableDatabase(Object error) {
  String text = error.toString().split("\n").first;
  RegExpMatch? match = RegExp(r"SqliteException\((\d+)\)").firstMatch(text);
  if (match == null) return false;
  int code = int.parse(match[1]!) & 0xff;
  return _unreadableCodes.contains(code) || code == 1 && RegExp("no such (table|column)").hasMatch(text);
}

// Runs one piece of work after the other although one of them fails. Keeps the first error, or the first one that says that
// the database can't be read.
class FirstError {
  Object? _error;
  StackTrace? _stackTrace;

  // Runs `work`, whose errors the log names after `what`.
  Future<void> guard(String what, Future<void> Function() work) async {
    try {
      await work();
    } catch (e, stackTrace) {
      print("Error in $what: " + errorForLog(e));
      if (_error != null && (isUnreadableDatabase(_error!) || !isUnreadableDatabase(e))) return;
      _error = e;
      _stackTrace = stackTrace;
    }
  }

  void rethrowIt() {
    if (_error != null) Error.throwWithStackTrace(_error!, _stackTrace!);
  }
}
