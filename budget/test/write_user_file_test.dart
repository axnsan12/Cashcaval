import 'dart:io';

import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart';
import 'package:budget/struct/writeUserFile.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// Saving a file when the Download folder can't be written, as for the second user of an Android phone. The machine
// that runs the tests has no such folder either.
void main() {
  late Directory folder;
  late int asked;
  // What the user picks: a folder, or null when they close the picker.
  String? picked;
  final Future<String?> Function() realPicker = userFolderPicker;
  final Uint8List bytes = Uint8List.fromList([1, 2, 3]);

  setUp(() {
    folder = Directory.systemTemp.createTempSync("cashcaval-user-file");
    asked = 0;
    picked = folder.path;
    userFolderPicker = () async {
      asked++;
      return picked;
    };
  });
  tearDown(() {
    userFolderPicker = realPicker;
    debugDefaultTargetPlatformOverride = null;
    folder.deleteSync(recursive: true);
  });

  Future<DiagnosticsDeliveryResult> saveDiagnostics() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    return const PlatformDiagnosticsDelivery().saveFile(fileName: "report.ccdg", bytes: bytes);
  }

  test('a diagnostics file goes to the folder that the user picks', () async {
    DiagnosticsDeliveryResult result = await saveDiagnostics();
    expect(asked, 1);
    expect(result.ok, isTrue);
    expect(result.savedTo, "${folder.path}${Platform.pathSeparator}report.ccdg");
    expect(File(result.savedTo!).readAsBytesSync(), bytes);
  });

  test('closing the picker cancels the save, without an error', () async {
    picked = null;
    DiagnosticsDeliveryResult result = await saveDiagnostics();
    expect(asked, 1);
    expect(result.cancelled, isTrue);
    expect(result.error, isNull);
    expect(result.ok, isFalse);
    expect(folder.listSync(), isEmpty);
  });

  test('a picked folder that cannot be written either is an error', () async {
    picked = "${folder.path}/missing";
    DiagnosticsDeliveryResult result = await saveDiagnostics();
    expect(result.cancelled, isFalse);
    expect(result.error, isNotNull);
  });

  test('a folder that can be written is used without a question', () async {
    String? path = await writeUserFile(folder: folder.path, fileName: "export.csv", bytes: bytes);
    expect(asked, 0);
    expect(File(path!).readAsBytesSync(), bytes);
  });
}
