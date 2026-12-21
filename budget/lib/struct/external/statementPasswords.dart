import 'dart:typed_data';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/secureSecrets.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

// Saved statement passwords (docs/features/external-accounts.md §5.4 "Saved passwords", §6.6,
// §11.3). Banks protect every statement of an account with the same password, so Cashcaval keeps it
// per external account and per device in secure storage, under `statement.password.<account>`. It
// never enters the settings JSON, the database, sync, backups, exports or the log. The web build
// never saves one: the browser would hold the key that protects it.

String statementPasswordKey(String externalAccountPk) => "statement.password.$externalAccountPk";

class StatementPasswords {
  StatementPasswords({SecretStore? store, bool? web}) : _store = store, web = web ?? kIsWeb;

  final SecretStore? _store;
  // In the browser nothing is saved and nothing is read.
  final bool web;

  SecretStore get store => _store ?? secretStore;

  // Whether this device keeps passwords: false in the browser.
  bool get canSave => !web;

  // Returns the password saved for an external account on this device, or null. Secure storage
  // that can't be read counts as no saved password, so the prompt asks.
  Future<String?> read(String externalAccountPk) async {
    if (web) return null;
    String? saved;
    try {
      saved = await store.read(statementPasswordKey(externalAccountPk));
    } catch (_) {
      return null;
    }
    return saved == null || saved.isEmpty ? null : saved;
  }

  Future<bool> isSaved(String externalAccountPk) async => await read(externalAccountPk) != null;

  // Saves or replaces the password of an external account. Does nothing in the browser. A save
  // that secure storage refuses leaves no password, and the next upload asks again.
  Future<void> save(String externalAccountPk, String password) async {
    if (web || password.isEmpty) return;
    try {
      await store.write(statementPasswordKey(externalAccountPk), password);
    } catch (_) {}
  }

  // Removes the saved password. Secure storage that can't be written leaves nothing to remove.
  Future<void> remove(String externalAccountPk) async {
    if (web) return;
    try {
      await store.write(statementPasswordKey(externalAccountPk), null);
    } catch (_) {}
  }
}

// The passwords the statement upload and the statement source page use. Tests replace it.
StatementPasswords statementPasswords = StatementPasswords();

// What the password prompt (EA-07) gets.
class StatementPasswordPrompt {
  const StatementPasswordPrompt({
    required this.savedFailed,
    required this.canRemember,
    required this.attempt,
  });

  // Whether the saved password was tried and didn't open the file.
  final bool savedFailed;
  // Whether the prompt offers Remember: false in the browser.
  final bool canRemember;
  // Tries a password. Returns the statement's text, or null when the password doesn't open it.
  // Throws PdfOpenException when the file can't be read at all.
  final Future<PdfStatementText?> Function(String password) attempt;
}

// What the password prompt returns once a password opened the file.
class StatementPasswordAnswer {
  const StatementPasswordAnswer({
    required this.password,
    required this.text,
    this.remember = false,
    this.keep,
  });

  final String password;
  final PdfStatementText text;
  final bool remember;
  // The copy to keep in Drive, when the prompt asked: at the source's first upload.
  final ExternalKeptCopy? keep;
}

// An opened PDF statement.
class UnlockedStatementPdf {
  const UnlockedStatementPdf({required this.text, this.password, this.keep});

  final PdfStatementText text;
  // The password that opened it. Null when it opened without one.
  final String? password;
  // The copy to keep that the prompt asked for. Null when the prompt didn't ask.
  final ExternalKeptCopy? keep;
}

// Opens a PDF statement of an external account. A file without a user password opens at once.
// Otherwise the password saved on this device is tried first. Without one, or when it fails,
// `ask` shows the prompt, which tries passwords until one opens the file. With Remember, that
// password is saved, replacing a saved one that failed; a saved password that fails is otherwise
// kept. Returns null when the user cancelled. Throws PdfOpenException(unreadable) for a file that
// isn't a readable PDF.
Future<UnlockedStatementPdf?> unlockStatementPdf({
  required PdfStatementReader reader,
  required StatementPasswords passwords,
  required String externalAccountPk,
  required Uint8List bytes,
  required Future<StatementPasswordAnswer?> Function(StatementPasswordPrompt prompt) ask,
}) async {
  try {
    return UnlockedStatementPdf(text: await reader.read(bytes));
  } on PdfOpenException catch (e) {
    if (e.problem != PdfOpenProblem.needsPassword) rethrow;
  }

  bool savedFailed = false;
  String? saved = await passwords.read(externalAccountPk);
  if (saved != null) {
    try {
      return UnlockedStatementPdf(
        text: await reader.read(bytes, password: saved),
        password: saved,
      );
    } on PdfOpenException catch (e) {
      if (e.problem == PdfOpenProblem.unreadable) rethrow;
      savedFailed = true;
    }
  }

  // The passwords that opened the file, so only a password that worked is ever saved.
  Set<String> opened = {};
  StatementPasswordAnswer? answer = await ask(
    StatementPasswordPrompt(
      savedFailed: savedFailed,
      canRemember: passwords.canSave,
      attempt: (password) async {
        if (password.isEmpty) return null;
        try {
          PdfStatementText text = await reader.read(bytes, password: password);
          opened.add(password);
          return text;
        } on PdfOpenException catch (e) {
          if (e.problem == PdfOpenProblem.unreadable) rethrow;
          return null;
        }
      },
    ),
  );
  if (answer == null || !opened.contains(answer.password)) return null;
  if (answer.remember && passwords.canSave) {
    await passwords.save(externalAccountPk, answer.password);
  }
  return UnlockedStatementPdf(text: answer.text, password: answer.password, keep: answer.keep);
}
