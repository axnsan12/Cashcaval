import 'dart:convert';
import 'dart:typed_data';

import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/files/fileWriter.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_file_storage.dart';

// Writing files into a storage without touching another one (docs/features/storage.md §8). Data is invented.

Uint8List content(String text) => utf8.encode(text);

void main() {
  late FakeFileStorage storage;
  const String path = "Statements/ING/2026-12.pdf";

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    storage = FakeFileStorage();
  });

  // Writes with a writer of its own, as each run of the uploads does.
  Future<String> write(Uint8List bytes, {String to = path, Set<String> taken = const {}, FileWriter? writer}) async =>
      (await (writer ?? FileWriter(storage, place: "cloud")).write(
        bytes,
        filePk: fileKeyOf(bytes),
        path: to,
        mimeType: null,
        takenPaths: taken,
      ))
          .path;

  test('a taken name gets a number, and the other file stays', () async {
    expect(await write(content("one")), path);
    expect(await write(content("two, longer")), "Statements/ING/2026-12 (2).pdf");
    // The same size as the first one.
    expect(await write(content("six")), "Statements/ING/2026-12 (3).pdf");
    expect(storage.files[path], content("one"));
    expect(await write(content("four"), to: "2026-12.pdf"), "2026-12.pdf");
  });

  test('a file that is there already is not written again', () async {
    await write(content("one"));
    await write(content("two"));
    storage.writes.clear();
    expect(await write(content("one")), path);
    expect(await write(content("two")), "Statements/ING/2026-12 (2).pdf");
    expect(storage.writes, isEmpty);
  });

  test('a name counts as taken when it differs only in upper and lower case, or a row has it', () async {
    storage.files["Receipt.jpg"] = content("one");
    expect(await write(content("two"), to: "receipt.JPG"), "receipt (2).JPG");
    expect(await write(content("three"), to: "bill.jpg", taken: {"bill.jpg"}), "bill (2).jpg");
  });

  test('one writer knows the files that it wrote itself', () async {
    FileWriter writer = FileWriter(storage, place: "cloud");
    expect(await write(content("one"), writer: writer), path);
    storage.checksNames = false;
    expect(await write(content("two"), writer: writer), "Statements/ING/2026-12 (2).pdf");
    expect(storage.files[path], content("one"));
  });

  group('another device that writes at the same moment', () {
    test('keeps its file, and this one gets a number', () async {
      storage.beforeWrite = (written) {
        storage.beforeWrite = null;
        storage.files[written] = content("theirs");
      };
      expect(await write(content("mine")), "Statements/ING/2026-12 (2).pdf");
      expect(storage.files[path], content("theirs"));
    });

    test('with the same file leaves one file', () async {
      storage.beforeWrite = (written) {
        storage.beforeWrite = null;
        storage.files[written] = content("the same");
      };
      expect(await write(content("the same")), path);
      expect(storage.files, hasLength(1));
    });

    test('does not keep a server that refuses every name busy forever', () async {
      storage.beforeWrite = (_) => throw const StorageException(StorageProblem.taken, status: 412);
      await expectLater(
        write(content("mine")),
        throwsA(isA<StorageException>().having((e) => e.problem, "problem", StorageProblem.taken)),
      );
    });
  });

  group('half a file from an upload that broke off', () {
    test('is replaced by the device that left it', () async {
      storage.cutsOffAfter = 3;
      await expectLater(write(content("a whole file")), throwsA(isA<StorageException>()));
      expect(storage.files[path], content("a w"));
      expect(await write(content("a whole file")), path);
      expect(storage.files, {path: content("a whole file")});
    });

    test('stays when another device left it, or another file is there by now', () async {
      storage.files[path] = content("a w");
      expect(await write(content("a whole file")), "Statements/ING/2026-12 (2).pdf");

      storage.files.clear();
      storage.cutsOffAfter = 3;
      await expectLater(write(content("a whole file")), throwsA(isA<StorageException>()));
      storage.files[path] = content("other");
      expect(await write(content("a whole file")), "Statements/ING/2026-12 (2).pdf");
      expect(storage.files[path], content("other"));
    });

    test('of the same name in another storage does not count', () async {
      storage.cutsOffAfter = 3;
      await expectLater(write(content("a whole file")), throwsA(isA<StorageException>()));
      FileWriter other = FileWriter(storage, place: "another cloud");
      expect(await write(content("a whole file"), writer: other), "Statements/ING/2026-12 (2).pdf");
    });
  });
}
