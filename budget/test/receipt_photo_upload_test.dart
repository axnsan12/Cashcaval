import 'dart:typed_data';

import 'package:budget/struct/logging.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The progress of an upload, and the log of errors that nothing catches.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the bytes go out in chunks, and each chunk is counted once it is taken', () async {
    Uint8List bytes = Uint8List.fromList(List.generate(10, (i) => i));
    List<int> counts = [];
    List<List<int>> chunks =
        await countedChunks(bytes, counts.add, chunkSize: 4).toList();
    expect(chunks, [
      [0, 1, 2, 3],
      [4, 5, 6, 7],
      [8, 9],
    ]);
    expect(counts, [4, 8, 10]);
  });

  test('an error that nothing catches is logged while Debug Logging is off', () async {
    await loadTestSettings({"logging": false});
    captureLogs(() async {
      print("an ordinary line");
      throw "invented uncaught error";
    });
    await pumpEventQueue();
    expect(logService.getLogs().first, contains("invented uncaught error"));
    expect(logService.exportLogs(), isNot(contains("an ordinary line")));
  });
}
