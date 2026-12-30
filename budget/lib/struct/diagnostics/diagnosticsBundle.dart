import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:budget/struct/diagnostics/diagnosticsEnvelope.dart';

// A diagnostics bundle: the files that explain a failure and a JSON report, packed into one zip and
// encrypted to the developers (docs/diagnostics.md). The statement parser sends one when a
// statement does not parse; the accessibility scan and the reconciliation use the same bundle.
//
// A bundle is built on the device and shows its files to the user before anything leaves. Nothing
// here sends or saves a file; delivery is separate (diagnosticsDelivery.dart).

// One file in a bundle.
class DiagnosticsFile {
  const DiagnosticsFile({
    required this.name,
    required this.bytes,
    required this.description,
  });

  // The file's name inside the zip.
  final String name;
  final Uint8List bytes;
  // What the file holds, in the user's words, for the confirmation sheet.
  final String description;

  int get size => bytes.length;

  DiagnosticsFile.text({
    required String name,
    required String text,
    required String description,
  }) : this(
         name: name,
         bytes: Uint8List.fromList(utf8.encode(text)),
         description: description,
       );

  DiagnosticsFile.json({
    required String name,
    required Object? json,
    required String description,
  }) : this.text(
         name: name,
         text: const JsonEncoder.withIndent("  ").convert(json),
         description: description,
       );
}

// What produced the bundle: the app and the device.
class DiagnosticsEnvironment {
  const DiagnosticsEnvironment({
    required this.appVersion,
    required this.buildNumber,
    required this.platform,
  });

  final String appVersion;
  final String buildNumber;
  // The platform, such as "android", "web" or "windows".
  final String platform;

  String get versionLabel => "$appVersion+$buildNumber";

  Map<String, Object?> toJson() => {
    "appVersion": appVersion,
    "buildNumber": buildNumber,
    "platform": platform,
  };
}

// One step of a read that the report describes: which stage ran, whether it worked, and where it
// failed.
class DiagnosticsStage {
  DiagnosticsStage(
    this.name, {
    required this.ok,
    this.detail,
    this.elapsed = Duration.zero,
    this.data,
  });

  final String name;
  final bool ok;
  // Why the stage failed, or what it found.
  final String? detail;
  final Duration elapsed;
  // Further facts about the stage, as JSON values.
  final Map<String, Object?>? data;

  Map<String, Object?> toJson() => {
    "stage": name,
    "ok": ok,
    "detail": ?detail,
    "elapsedMs": elapsed.inMilliseconds,
    "data": ?data,
  };
}

// Collects the stages of one read and builds the JSON report. Never give it a secret: the report
// holds what the stages say, so a password or key passed in would be sent.
class DiagnosticsReport {
  DiagnosticsReport({
    required this.kind,
    required this.environment,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  // What was read, such as "statement".
  final String kind;
  final DiagnosticsEnvironment environment;
  final DateTime createdAt;
  final List<DiagnosticsStage> stages = [];
  // Facts about the whole read, such as the file's size and page count.
  final Map<String, Object?> facts = {};

  void add(DiagnosticsStage stage) => stages.add(stage);

  // Runs `body` as the stage `name`, times it and records the outcome. `body` returns the stage's
  // data, or throws: the stage then fails with the exception's text and the exception is rethrown.
  Future<T> run<T>(
    String name,
    Future<T> Function() body, {
    Map<String, Object?>? Function(T value)? describe,
  }) async {
    Stopwatch watch = Stopwatch()..start();
    try {
      T value = await body();
      add(
        DiagnosticsStage(
          name,
          ok: true,
          elapsed: watch.elapsed,
          data: describe?.call(value),
        ),
      );
      return value;
    } catch (e) {
      add(
        DiagnosticsStage(
          name,
          ok: false,
          detail: e.toString(),
          elapsed: watch.elapsed,
        ),
      );
      rethrow;
    }
  }

  Duration get totalElapsed =>
      stages.fold(Duration.zero, (sum, stage) => sum + stage.elapsed);

  Map<String, Object?> toJson() => {
    "format": 1,
    "kind": kind,
    "createdAt": createdAt.toUtc().toIso8601String(),
    "app": environment.toJson(),
    "facts": facts,
    "stages": [for (DiagnosticsStage stage in stages) stage.toJson()],
    "totalElapsedMs": totalElapsed.inMilliseconds,
  };
}

// The files of a bundle and its report.
class DiagnosticsBundle {
  DiagnosticsBundle({
    required this.kind,
    required this.environment,
    required this.report,
    required List<DiagnosticsFile> files,
    String reportDescription = "diagnostics-file-report-description",
    DateTime? createdAt,
  }) : files = List.unmodifiable([
         DiagnosticsFile.json(
           name: reportFileName,
           json: report.toJson(),
           description: reportDescription,
         ),
         ...files,
       ]),
       createdAt = createdAt ?? report.createdAt;

  static const String reportFileName = "report.json";

  final String kind;
  final DiagnosticsEnvironment environment;
  final DiagnosticsReport report;
  // The report first, then the files the caller gave.
  final List<DiagnosticsFile> files;
  final DateTime createdAt;

  int get size => files.fold(0, (sum, file) => sum + file.size);

  // The file name of the encrypted bundle, such as "cashcaval-statement-20261121-1530.ccdg".
  String get encryptedFileName => _fileName + ".ccdg";

  // The file name of the bundle's plain zip.
  String get plainFileName => _fileName + ".zip";

  String get _fileName {
    String two(int n) => n.toString().padLeft(2, "0");
    DateTime t = createdAt.toUtc();
    return "cashcaval-$kind-${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}";
  }

  // Returns the files packed into one zip.
  Uint8List toZip() {
    Archive archive = Archive();
    for (DiagnosticsFile file in files) {
      // The bundle's own time, so the same bundle always packs to the same zip.
      archive.addFile(
        ArchiveFile(file.name, file.size, file.bytes)
          ..lastModTime = createdAt.millisecondsSinceEpoch ~/ 1000,
      );
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  // Returns the zip encrypted to the developers' key (or `recipientPublicKey`, in tests).
  Future<Uint8List> encrypt({List<int>? recipientPublicKey}) =>
      encryptDiagnostics(toZip(), recipientPublicKey: recipientPublicKey);

  // Whether the report holds any of `secrets`, such as a statement password or an API key. The report
  // is the part that stage details can leak into; a user's own files can hold anything.
  bool reportHasSecret(Iterable<String?> secrets) {
    String text = utf8.decode(files.first.bytes);
    for (String? secret in secrets) {
      if (secret != null && secret.isNotEmpty && text.contains(secret))
        return true;
    }
    return false;
  }
}
