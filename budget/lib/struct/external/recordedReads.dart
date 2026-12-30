import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:drift/drift.dart';

// Tells whether a computation over the database would come out the same again, without running it
// (docs/features/external-accounts.md §7.10). A computation that depends on nothing but its queries returns the same
// result as long as each query returns the same rows. A recording keeps a fingerprint of the rows of each query, and
// making the queries again shows whether any of them changed. Nothing has to say which rows a computation reads, or
// which account a write belongs to.

// A query of a computation, with a fingerprint of the rows that it returned.
class RecordedQuery {
  const RecordedQuery(this.sql, this.args, this.fingerprint);
  final String sql;
  final List<Object?> args;
  final int fingerprint;

  // Whether the query reads one of `tables`. The name of a longer table that contains the name counts too, which only
  // costs a query.
  bool reads(Set<String> tables) => tables.any(sql.contains);
}

// The queries of one computation, in the order it made them.
typedef RecordedReads = List<RecordedQuery>;

int _mix(int hash, int value) {
  hash = 0x1fffffff & (hash + value);
  hash = 0x1fffffff & (hash + ((0x0007ffff & hash) << 10));
  return hash ^ (hash >> 6);
}

int _hashOf(Object? value) =>
    value is List ? value.fold(value.length, (hash, item) => _mix(hash, _hashOf(item))) : value.hashCode;

// Returns the fingerprint of the rows of a query. It is the same in every isolate, unlike Object.hash.
int fingerprintOf(List<Map<String, Object?>> rows) {
  int hash = rows.length;
  for (Map<String, Object?> row in rows) {
    for (Object? value in row.values) {
      hash = _mix(hash, _hashOf(value));
    }
  }
  return hash;
}

class _Query {
  _Query(this.sql, this.args);
  final String sql;
  final List<Object?> args;

  @override
  late final int hashCode = Object.hash(sql, Object.hashAll(args));

  @override
  bool operator ==(Object other) {
    if (other is! _Query || other.sql != sql || other.args.length != args.length) return false;
    for (int i = 0; i < args.length; i++) {
      if (other.args[i] != args[i]) return false;
    }
    return true;
  }
}

// The reads of one job. A query that comes up twice runs once, whichever computation or check makes it. Refuses writes,
// because the rows it keeps would then be wrong. A computation must not open a stream, not even for its first event:
// drift shares equal streams, so a page that watches the same rows would get the kept ones.
class ReadSession extends QueryInterceptor {
  ReadSession(this.db, {this.beforeQuery});

  final FinanceDatabase db;
  // Runs before each query that goes to the database.
  final Future<void> Function()? beforeQuery;
  final Map<_Query, (List<Map<String, Object?>>, int)> _rows = {};
  RecordedReads _recording = [];
  bool _refused = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(
      QueryExecutor executor, String statement, List<Object?> args) async {
    _Query query = _Query(statement, args);
    var (List<Map<String, Object?>> rows, int fingerprint) = _rows[query] ??= await () async {
      await beforeQuery?.call();
      List<Map<String, Object?>> read = await executor.runSelect(statement, args);
      return (read, fingerprintOf(read));
    }();
    _recording.add(RecordedQuery(statement, args, fingerprint));
    return rows;
  }

  // Runs a computation and returns its result with what it read.
  Future<(T, RecordedReads)> record<T>(Future<T> Function() compute) async {
    RecordedReads recording = _recording = [];
    T result = await db.runWithInterceptor(compute, interceptor: this);
    return (result, recording);
  }

  // Whether the queries of a recording still return the same rows. With `tables`, only those that changed since, makes
  // only the queries that read one of them. Stops at the first query that returns something else.
  Future<bool> unchanged(RecordedReads reads, {Set<String>? tables}) => db.runWithInterceptor(() async {
        for (RecordedQuery query in reads) {
          if (tables != null && !query.reads(tables)) continue;
          _recording = [];
          await db.customSelect(query.sql, variables: [for (Object? arg in query.args) Variable(arg)]).get();
          if (_recording.single.fingerprint != query.fingerprint) return false;
        }
        return true;
      }, interceptor: this);

  // Whether `work` comes to its end without a write. Lets a caller find out that it has nothing to do. An error counts
  // as a write: the caller then meets it itself. So does the error of a future that `work` doesn't wait for, which would
  // otherwise end the isolate of the job.
  Future<bool> writesNothing(Future<Object?> Function() work) {
    _refused = false;
    Completer<bool> result = Completer();
    void end(bool nothing) {
      if (!result.isCompleted) result.complete(nothing);
    }

    runZonedGuarded(() async {
      await record(work);
      end(!_refused);
    }, (_, __) => end(false));
    return result.future;
  }

  // Forgets the rows it has read, once no other computation needs them.
  void forget() => _rows.clear();

  Never _refuse() {
    _refused = true;
    throw const WriteRefused();
  }

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) => _refuse();
  @override
  QueryExecutor beginExclusive(QueryExecutor parent) => _refuse();
  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements statements) async => _refuse();
  @override
  Future<void> runCustom(QueryExecutor executor, String statement, List<Object?> args) async => _refuse();
  @override
  Future<int> runInsert(QueryExecutor executor, String statement, List<Object?> args) async => _refuse();
  @override
  Future<int> runUpdate(QueryExecutor executor, String statement, List<Object?> args) async => _refuse();
  @override
  Future<int> runDelete(QueryExecutor executor, String statement, List<Object?> args) async => _refuse();
}

// What a ReadSession throws for a write.
class WriteRefused implements Exception {
  const WriteRefused();
}
