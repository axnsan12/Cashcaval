import 'dart:typed_data';

import 'package:budget/struct/files/localFilesUnsupported.dart'
    if (dart.library.io) 'package:budget/struct/files/localFilesNative.dart'
    if (dart.library.js_interop) 'package:budget/struct/files/localFilesWeb.dart';

// The files that this device keeps, by their key (docs/features/storage.md §8): those that wait for their upload, and
// copies of those that were added or opened here. Where a file lies says whether it waits. There is no other record, so
// the app can end at any step, and a background job sees the same.
abstract class LocalFiles {
  // Keeps a file until its upload. Once this returns, the file outlasts the end of the app.
  Future<void> addWaiting(String filePk, Uint8List bytes);
  // The keys of the files that wait, in the order in which they were added.
  Future<List<String>> waiting();
  // Turns a file that waits into a copy, in one step.
  Future<void> markUploaded(String filePk);
  // Keeps a copy of a file. The copies that nobody used for the longest time go once they take too much space.
  Future<void> keepCopy(String filePk, Uint8List bytes);
  // Returns the file, waiting or a copy, or null.
  Future<Uint8List?> read(String filePk);
  Future<void> deleteAll();
}

// Tests replace it.
LocalFiles localFiles = createLocalFiles();

// How much space the copies may take, in bytes.
const int localCopiesLimit = 200 * 1024 * 1024;
const int localCopiesLimitWeb = 50 * 1024 * 1024;

// Returns the copies to delete, from the one that wasn't used for the longest time. `copies` holds the key and the size of
// each, in the order in which they were last used.
List<String> copiesToDelete(List<(String, int)> copies, {required int limit}) {
  int total = copies.fold(0, (sum, copy) => sum + copy.$2);
  List<String> gone = [];
  for (var (String filePk, int size) in copies) {
    if (total <= limit) break;
    gone.add(filePk);
    total -= size;
  }
  return gone;
}
