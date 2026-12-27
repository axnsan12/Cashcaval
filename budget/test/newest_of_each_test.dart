import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/newestOfEach.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/settle_io.dart';

// Holds the queries with the comment "slow" until the test lets them go.
class _SlowQueries extends QueryInterceptor {
  Completer<void>? hold;
  int waiting = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    if (statement.contains("slow") && hold != null) {
      waiting++;
      await hold!.future;
      waiting--;
    }
    return executor.runSelect(statement, args);
  }
}

// A total of several queries ends with the newest value of each of them, whatever the order they answer in.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  for (bool pausing in [true, false]) {
    for (List<String> marks in [
      ["fast", "slow"],
      ["fast", "slow", "also fast"],
    ]) {
      test("${marks.length} counts agree after ${pausing ? "a pause in the middle of a round" : "two writes in one round"}",
          () async {
        _SlowQueries slow = _SlowQueries();
        FinanceDatabase db = FinanceDatabase(NativeDatabase.memory().interceptWith(slow));
        await db.customStatement("PRAGMA foreign_keys = OFF");
        Stream<int> count(String mark) => db
            .customSelect("SELECT COUNT(*) AS c FROM associated_titles /* $mark */", readsFrom: {db.associatedTitles})
            .watchSingle()
            .map((row) => row.read<int>("c"));
        Future<void> write(int i) => db.customInsert(
              "INSERT INTO associated_titles (associated_title_pk, category_fk, title, date_created, \"order\") "
              "VALUES ('t$i', '1', 'x$i', 0, $i)",
              updates: {db.associatedTitles},
            );
        List<List<int>> seen = [];
        List<int> all(int n) => [for (String _ in marks) n];
        StreamSubscription<List<int>> subscription = newestOfEach([for (String m in marks) count(m)]).listen(seen.add);
        await waitUntil(() => seen.isNotEmpty);
        expect(seen, [all(0)]);

        slow.hold = Completer();
        await write(1);
        await waitUntil(() => slow.waiting > 0);
        if (pausing) subscription.pause();
        await write(2);
        slow.hold!.complete();
        slow.hold = null;
        if (pausing) subscription.resume();
        await waitUntil(() => seen.last.every((n) => n == 2));

        await write(3);
        await waitUntil(() => seen.last.every((n) => n == 3));
        await subscription.cancel();
        await db.close();
      });
    }
  }

  testWidgets("a write that every stream answers gives one list, and a single answer comes after a moment",
      (tester) async {
    List<StreamController<int>> sources = [for (int i = 0; i < 3; i++) StreamController()];
    List<List<int>> seen = [];
    StreamSubscription<List<int>> subscription =
        newestOfEach([for (StreamController<int> s in sources) s.stream]).listen(seen.add);
    Future<void> answer(int source, int value) async {
      sources[source].add(value);
      await tester.pump(const Duration(milliseconds: 100));
    }

    await answer(0, 1);
    await answer(1, 1);
    await tester.pump(const Duration(minutes: 1));
    expect(seen, isEmpty);
    await answer(2, 1);
    expect(seen, [[1, 1, 1]]);

    for (int i in [2, 0, 1]) await answer(i, 2);
    expect(seen, [[1, 1, 1], [2, 2, 2]]);

    await answer(1, 3);
    expect(seen, hasLength(2));
    await tester.pump(newestOfEachWait);
    expect(seen.last, [2, 3, 2]);

    // While it is paused, nothing comes. Then it goes on with what is newest.
    await answer(0, 4);
    subscription.pause();
    await answer(1, 4);
    await tester.pump(const Duration(minutes: 1));
    expect(seen, hasLength(3));
    subscription.resume();
    await tester.pump(newestOfEachWait);
    expect(seen.last, [4, 4, 2]);

    // The test fails when a timer is left behind.
    await answer(2, 5);
    unawaited(subscription.cancel());
    await tester.pump();
  });

  test("it ends with its streams, and an empty list of them gives nothing", () async {
    expect(await newestOfEach([Stream.value(1), Stream.fromIterable([2, 3])]).last, [1, 3]);
    expect(await newestOfEach(<Stream<int>>[]).toList(), isEmpty);
  });
}
