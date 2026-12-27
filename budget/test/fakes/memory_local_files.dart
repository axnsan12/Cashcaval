import 'dart:typed_data';

import 'package:budget/struct/files/localFiles.dart';

// The files that the device keeps, in memory.
class MemoryLocalFiles implements LocalFiles {
  final Map<String, Uint8List> waitingFiles = {};
  final Map<String, Uint8List> copies = {};

  @override
  Future<void> addWaiting(String filePk, Uint8List bytes) async => waitingFiles[filePk] = bytes;

  @override
  Future<List<String>> waiting() async => [...waitingFiles.keys];

  @override
  Future<void> markUploaded(String filePk) async {
    Uint8List? file = waitingFiles.remove(filePk);
    if (file != null) copies[filePk] = file;
  }

  @override
  Future<void> keepCopy(String filePk, Uint8List bytes) async => copies[filePk] = bytes;

  @override
  Future<Uint8List?> read(String filePk) async => waitingFiles[filePk] ?? copies[filePk];

  @override
  Future<void> deleteAll() async {
    waitingFiles.clear();
    copies.clear();
  }
}
