import 'dart:io' show Platform;

import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/issuers/issuerParser.dart'
    show PdfStatementParse;
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/pdfiumText.dart';
import 'package:budget/struct/external/statementImport.dart' show StatementFile;
import 'package:budget/struct/external/statementTextTemplate.dart';
import 'package:budget/struct/external/statementTotals.dart';
import 'package:budget/struct/settings.dart';
import 'package:flutter/foundation.dart';

// The diagnostics of a PDF statement that does not read (docs/diagnostics.md). A read attempt keeps
// the file, its text and the report of what was tried. The bundle built from it holds the plain
// statement, so it is built only for the confirmation sheet and sent only when the user confirms.
//
// The statement's password is never part of a bundle: the attempt keeps it only to write the
// decrypted copy, and nothing in the report or the files takes it.

// Returns the app version, the build number and the platform of this run.
DiagnosticsEnvironment currentDiagnosticsEnvironment() =>
    DiagnosticsEnvironment(
      appVersion: packageInfoGlobal?.version ?? "unknown",
      buildNumber: packageInfoGlobal?.buildNumber ?? "0",
      platform: kIsWeb ? "web" : Platform.operatingSystem,
    );

// One PDF statement that no parser read, or that a saved template misread.
class StatementReadAttempt {
  StatementReadAttempt({
    required this.file,
    required this.report,
    this.text,
    this.decimals = 2,
  });

  final StatementFile file;
  // What PDFium read. Null when the file did not open as a PDF.
  final PdfStatementText? text;
  final DiagnosticsReport report;
  // The account's minor units, for the totals checks.
  final int decimals;

  // Starts an attempt for a PDF that opened but that no parser reads. `builtInParsers` are the ids
  // of the parsers that did not recognise it, and `savedTemplates` is how many stored templates
  // were tried.
  factory StatementReadAttempt.unknownLayout({
    required StatementFile file,
    required PdfStatementText text,
    required List<String> builtInParsers,
    required int savedTemplates,
    int decimals = 2,
    DiagnosticsEnvironment? environment,
    Duration openElapsed = Duration.zero,
  }) {
    DiagnosticsReport report = _openedReport(
      file,
      text,
      builtInParsers,
      environment: environment,
      openElapsed: openElapsed,
    );
    report.add(
      DiagnosticsStage(
        "saved-templates",
        ok: false,
        detail: savedTemplates == 0
            ? "No saved template."
            : "No saved template recognised the layout or read a line.",
        data: {"tried": savedTemplates},
      ),
    );
    return StatementReadAttempt(
      file: file,
      report: report,
      text: text,
      decimals: decimals,
    );
  }

  // Starts an attempt for a statement that a saved template read, but whose rows don't add up to the
  // totals it prints. `parse` is what the template read, and `totals` is the check that failed.
  factory StatementReadAttempt.savedLayoutFailed({
    required StatementFile file,
    required PdfStatementText text,
    required List<String> builtInParsers,
    required StatementTextTemplate template,
    required PdfStatementParse parse,
    required StatementTotalsResult totals,
    int decimals = 2,
    DiagnosticsEnvironment? environment,
  }) {
    DiagnosticsReport report = _openedReport(
      file,
      text,
      builtInParsers,
      environment: environment,
    );
    report.add(
      DiagnosticsStage(
        "saved-templates",
        ok: false,
        detail:
            "The rows a saved template read do not add up to the statement's totals.",
        data: {
          "template": template.toJson(),
          "rows": parse.rows.length,
          "unreadLines": parse.issues.length,
          "totals": totals.toJson(),
        },
      ),
    );
    return StatementReadAttempt(
      file: file,
      report: report,
      text: text,
      decimals: decimals,
    );
  }

  // Starts the report of a PDF that opened and that no built-in parser recognised.
  static DiagnosticsReport _openedReport(
    StatementFile file,
    PdfStatementText text,
    List<String> builtInParsers, {
    DiagnosticsEnvironment? environment,
    Duration openElapsed = Duration.zero,
  }) {
    DiagnosticsReport report = DiagnosticsReport(
      kind: "statement",
      environment: environment ?? currentDiagnosticsEnvironment(),
    );
    report.facts["fileBytes"] = file.bytes.length;
    report.facts["fileSha256"] = file.sha256;
    report.facts["pages"] = text.pages.length;
    report.facts["rows"] = text.rows.length;
    report.facts["passwordProtected"] = text.protected;
    report.add(
      DiagnosticsStage(
        "open-pdf",
        ok: true,
        elapsed: openElapsed,
        data: {"pages": text.pages.length, "rows": text.rows.length},
      ),
    );
    report.add(
      DiagnosticsStage(
        "built-in-parsers",
        ok: false,
        detail: "No built-in parser recognised the layout.",
        data: {"tried": builtInParsers},
      ),
    );
    return report;
  }

  // Starts an attempt for a file that did not open as a PDF. `cause` says why.
  factory StatementReadAttempt.unreadable({
    required StatementFile file,
    required String cause,
    DiagnosticsEnvironment? environment,
  }) {
    DiagnosticsReport report = DiagnosticsReport(
      kind: "statement",
      environment: environment ?? currentDiagnosticsEnvironment(),
    );
    report.facts["fileBytes"] = file.bytes.length;
    report.facts["fileSha256"] = file.sha256;
    report.add(DiagnosticsStage("open-pdf", ok: false, detail: cause));
    return StatementReadAttempt(file: file, report: report);
  }
}

Map<String, Object?> _layoutJson(PdfStatementText text) => {
  "pages": [
    for (PdfTextPage page in text.pages)
      {
        "index": page.index,
        "width": page.width,
        "height": page.height,
        "rows": [
          for (PdfTextRow row in page.rows)
            {
              "cells": [
                for (PdfTextCell cell in row.cells)
                  {
                    "text": cell.text,
                    "left": cell.left,
                    "top": cell.top,
                    "right": cell.right,
                    "bottom": cell.bottom,
                  },
              ],
            },
        ],
      },
  ],
};

// Builds the bundle of `attempt`: the report, the statement as a PDF without its password, the text
// PDFium read and where it sits on the page. A protected PDF is decrypted with `reader`; a file
// that did not open is sent as it is. Throws what the decryption throws.
Future<DiagnosticsBundle> buildStatementDiagnostics(
  StatementReadAttempt attempt, {
  PdfStatementReader? reader,
}) async {
  PdfStatementText? text = attempt.text;
  Uint8List bytes = attempt.file.bytes;
  if (text != null && text.protected && attempt.file.isPdf) {
    bytes = await (reader ?? statementPdfReader).decryptedCopy(
      attempt.file.bytes,
      password: attempt.file.password,
    );
  }
  return DiagnosticsBundle(
    kind: "statement",
    environment: attempt.report.environment,
    report: attempt.report,
    files: [
      DiagnosticsFile(
        name: attempt.file.isPdf
            ? "statement.pdf"
            : "statement${attempt.file.extension}",
        bytes: bytes,
        description: text == null
            ? "diagnostics-file-statement-as-is"
            : "diagnostics-file-statement-plain",
      ),
      if (text != null) ...[
        DiagnosticsFile.text(
          name: "text.txt",
          text: text.text,
          description: "diagnostics-file-text",
        ),
        DiagnosticsFile.json(
          name: "layout.json",
          json: _layoutJson(text),
          description: "diagnostics-file-layout",
        ),
      ],
    ],
  );
}
