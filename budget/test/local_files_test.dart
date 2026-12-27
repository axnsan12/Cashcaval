import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:budget/struct/files/localFiles.dart';
import 'package:budget/struct/files/localFilesNative.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// The files that a phone keeps (docs/features/storage.md §8), in folders of their own. Data is invented.

void main() {
  late Directory root;
  Uint8List content(String text) => utf8.encode(text);

  setUp(() async => root = await Directory.systemTemp.createTemp("cashcaval_files_"));
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Directory waitingFolder() => Directory(p.join(root.path, "waiting"));
  Directory copiesFolder() => Directory(p.join(root.path, "copies"));

  // Each one stands for a start of the app, or for the isolate of a background job.
  FolderLocalFiles open({int limit = 100}) => FolderLocalFiles(
        waitingFolder: () async => waitingFolder(),
        copiesFolder: () async => copiesFolder(),
        limit: limit,
      );

  // Gives the files of a folder times in the order of `names`, because two files can get the same one.
  Future<void> setAges(Directory folder, List<String> names) async {
    for (int i = 0; i < names.length; i++) {
      await File(p.join(folder.path, names[i])).setLastModified(DateTime(2026, 12, 26, 9, i));
    }
  }

  test('a file waits over a start of the app, in the order in which it was added', () async {
    await open().addWaiting("b", content("one"));
    await open().addWaiting("a", content("two"));
    await setAges(waitingFolder(), ["b", "a"]);
    expect(await open().waiting(), ["b", "a"]);
    expect(await open().read("a"), content("two"));
    expect(await open().read("c"), isNull);
  });

  test('half a file from an app that ended while writing it does not count', () async {
    await open().addWaiting("a", content("one"));
    await File(p.join(waitingFolder().path, "b.part")).writeAsBytes(content("ha"));
    expect(await open().waiting(), ["a"]);
    await open().addWaiting("b", content("whole"));
    expect(await open().read("b"), content("whole"));
  });

  test('an uploaded file becomes a copy', () async {
    await open().addWaiting("a", content("one"));
    await open().markUploaded("a");
    expect(await open().waiting(), isEmpty);
    expect(await open().read("a"), content("one"));
    // A second run finds nothing to do.
    await open().markUploaded("a");
    expect(await open().read("a"), content("one"));
  });

  test('the copies that were not used for the longest time go, and files that wait stay', () async {
    FolderLocalFiles files = open(limit: 10);
    await files.addWaiting("w", content("waits, longer than the limit"));
    for (String name in ["a", "b"]) {
      await files.keepCopy(name, content("$name" * 4));
    }
    await setAges(copiesFolder(), ["a", "b"]);
    expect(await files.read("a"), content("aaaa"));
    await files.keepCopy("c", content("cccc"));
    expect(await files.read("b"), isNull);
    expect(await files.read("a"), isNotNull);
    expect(await files.read("c"), isNotNull);
    expect(await files.read("w"), isNotNull);
    await files.keepCopy("d", content("larger than the limit"));
    expect(await files.read("d"), isNull);
  });

  test('deleting everything leaves neither', () async {
    await open().addWaiting("a", content("one"));
    await open().keepCopy("b", content("two"));
    await open().deleteAll();
    expect(await open().waiting(), isEmpty);
    expect(await open().read("b"), isNull);
    await open().deleteAll();
  });

  test('the oldest copies go first until the rest fits', () {
    expect(copiesToDelete([("a", 5), ("b", 4), ("c", 3)], limit: 12), isEmpty);
    expect(copiesToDelete([("a", 5), ("b", 4), ("c", 3)], limit: 6), ["a", "b"]);
  });
}
