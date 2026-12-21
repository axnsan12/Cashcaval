import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/diagnostics/diagnosticsEnvelope.dart';
import 'package:budget/struct/diagnostics/diagnosticsKey.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

// A throwaway key for the tests: SHA-256 of a fixed phrase. It is also in
// test/fixtures/diagnostics/TEST-ONLY-private.pem. The developers' real private key is not here.
final Uint8List testPrivateKey = hexToBytes(
  "6838d27be5138227d5963f16c2e4e0fe81824a2c8b895447bcb121fe8715cd0e",
);

Future<Uint8List> testPublicKey() async {
  SimpleKeyPair pair = await X25519().newKeyPairFromSeed(testPrivateKey);
  return Uint8List.fromList((await pair.extractPublicKey()).bytes);
}

DiagnosticsBundle sampleBundle() {
  DiagnosticsEnvironment environment = const DiagnosticsEnvironment(
    appVersion: "7.0.1",
    buildNumber: "70001",
    platform: "test",
  );
  DiagnosticsReport report =
      DiagnosticsReport(
        kind: "statement",
        environment: environment,
        createdAt: DateTime.utc(2026, 11, 21, 15, 30),
      )..add(
        DiagnosticsStage(
          "open",
          ok: true,
          elapsed: const Duration(milliseconds: 12),
        ),
      );
  return DiagnosticsBundle(
    kind: "statement",
    environment: environment,
    report: report,
    files: [
      DiagnosticsFile.text(
        name: "statement.txt",
        text: "Invented statement text\n01.11.2026  Invented Shop  -10.00",
        description: "The text",
      ),
    ],
  );
}

void main() {
  test("The production public key parses and has the expected fingerprint", () {
    Uint8List key = diagnosticsPublicKey();
    expect(key, hasLength(32));
    expect(publicKeyFingerprint(key), diagnosticsPublicKeyFingerprint);
    expect(
      diagnosticsPublicKeyFingerprint,
      "7cf15296d8cf41eac6fca938e1e104bb547f13af757229a1e55eb50612e91147",
    );
    expect(diagnosticsEmail, "cashcaval@cvjd.me");
  });

  test("An envelope round-trips and every file has its own key", () async {
    Uint8List publicKey = await testPublicKey();
    Uint8List plain = Uint8List.fromList(
      utf8.encode("invented statement bytes"),
    );
    Uint8List first = await encryptDiagnostics(
      plain,
      recipientPublicKey: publicKey,
    );
    Uint8List second = await encryptDiagnostics(
      plain,
      recipientPublicKey: publicKey,
    );
    expect(first.sublist(0, 4), diagnosticsEnvelopeMagic);
    expect(first[4], diagnosticsEnvelopeVersion);
    // A fresh ephemeral key and nonce each time.
    expect(first, isNot(second));
    expect(first.sublist(9, 41), isNot(second.sublist(9, 41)));
    expect(await decryptDiagnostics(first, privateKey: testPrivateKey), plain);
    expect(await decryptDiagnostics(second, privateKey: testPrivateKey), plain);
    // The plain text is not in the file.
    expect(
      utf8.decode(first, allowMalformed: true),
      isNot(contains("invented")),
    );
  });

  test("A flipped byte anywhere fails the decryption", () async {
    Uint8List publicKey = await testPublicKey();
    Uint8List envelope = await encryptDiagnostics([
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      8,
    ], recipientPublicKey: publicKey);
    for (int i = 0; i < envelope.length; i++) {
      Uint8List changed = Uint8List.fromList(envelope);
      changed[i] ^= 0x01;
      await expectLater(
        decryptDiagnostics(changed, privateKey: testPrivateKey),
        throwsA(isA<DiagnosticsEnvelopeException>()),
        reason: "byte $i",
      );
    }
  });

  test(
    "A cut or foreign file, and another key, are refused with their reason",
    () async {
      Uint8List publicKey = await testPublicKey();
      Uint8List envelope = await encryptDiagnostics([
        1,
        2,
        3,
      ], recipientPublicKey: publicKey);
      Future<DiagnosticsEnvelopeProblem> problem(
        List<int> bytes,
        List<int> key,
      ) async {
        try {
          await decryptDiagnostics(bytes, privateKey: key);
        } on DiagnosticsEnvelopeException catch (e) {
          return e.problem;
        }
        throw StateError("opened");
      }

      expect(
        await problem(envelope.sublist(0, 30), testPrivateKey),
        DiagnosticsEnvelopeProblem.notAnEnvelope,
      );
      expect(
        await problem(Uint8List(80), testPrivateKey),
        DiagnosticsEnvelopeProblem.notAnEnvelope,
      );
      expect(
        await problem(envelope, List.filled(32, 7)),
        DiagnosticsEnvelopeProblem.wrongKey,
      );
    },
  );

  test(
    "A bundle packs its report and files into a zip that the envelope holds",
    () async {
      DiagnosticsBundle bundle = sampleBundle();
      expect(bundle.files.first.name, DiagnosticsBundle.reportFileName);
      expect(
        bundle.encryptedFileName,
        "cashcaval-statement-20261121-1530.ccdg",
      );
      Uint8List envelope = await bundle.encrypt(
        recipientPublicKey: await testPublicKey(),
      );
      Uint8List zip = await decryptDiagnostics(
        envelope,
        privateKey: testPrivateKey,
      );
      Archive archive = ZipDecoder().decodeBytes(zip);
      expect(archive.files.map((f) => f.name), [
        "report.json",
        "statement.txt",
      ]);
      Map<String, Object?> report = jsonDecode(
        utf8.decode(archive.files.first.content as List<int>),
      );
      expect(report["kind"], "statement");
      expect((report["app"] as Map)["appVersion"], "7.0.1");
      expect(report["stages"], hasLength(1));
    },
  );

  test("The committed fixture opens in Dart", () async {
    if (Platform.environment["WRITE_DIAGNOSTICS_FIXTURE"] == "1") {
      Uint8List envelope = await sampleBundle().encrypt(
        recipientPublicKey: await testPublicKey(),
      );
      await File("test/fixtures/diagnostics/test-envelope.ccdg")
          .writeAsBytes(envelope);
    }
    Uint8List envelope = await File(
      "test/fixtures/diagnostics/test-envelope.ccdg",
    ).readAsBytes();
    Uint8List zip = await decryptDiagnostics(
      envelope,
      privateKey: testPrivateKey,
    );
    Archive archive = ZipDecoder().decodeBytes(zip);
    expect(archive.files.map((f) => f.name), ["report.json", "statement.txt"]);
  });

  test(
    "scripts/decrypt_diagnostics.py opens a file the Dart code encrypted",
    () async {
      String? python;
      for (String candidate in ["python3", "python"]) {
        try {
          ProcessResult check = await Process.run(candidate, [
            "-I",
            "-c",
            "import cryptography",
          ]);
          if (check.exitCode == 0) {
            python = candidate;
            break;
          }
        } on ProcessException {}
      }
      if (python == null) {
        markTestSkipped(
          "Python 3 with the cryptography package isn't installed",
        );
        return;
      }
      Directory out = await Directory.systemTemp.createTemp("ccdg-");
      try {
        // The envelope is made now, so the script is checked against this run's code.
        File envelope = File("${out.path}/fresh.ccdg");
        await envelope.writeAsBytes(
          await sampleBundle().encrypt(
            recipientPublicKey: await testPublicKey(),
          ),
        );
        for (String path in [
          "test/fixtures/diagnostics/test-envelope.ccdg",
          envelope.path,
        ]) {
          Directory target = Directory("${out.path}/${path.hashCode}");
          ProcessResult result = await Process.run(python, [
            "-I",
            "../scripts/decrypt_diagnostics.py",
            path,
            "test/fixtures/diagnostics/TEST-ONLY-private.pem",
            target.path,
          ]);
          expect(result.exitCode, 0, reason: "${result.stderr}");
          expect(
            await File("${target.path}/statement.txt").readAsString(),
            contains("Invented Shop"),
          );
        }
      } finally {
        await out.delete(recursive: true);
      }
    },
  );
}
