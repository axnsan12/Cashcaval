import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart';
import 'package:budget/struct/diagnostics/diagnosticsEnvelope.dart';
import 'package:budget/struct/external/statementDiagnostics.dart';
import 'package:budget/struct/external/statementImport.dart';
import 'package:budget/struct/userFolders.dart';
import 'package:budget/widgets/diagnosticsSheet.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import 'diagnostics_envelope_test.dart' show testPrivateKey, testPublicKey;
import 'fakes/fake_pdf_reader.dart';
import 'fakes/fake_user_folders.dart';
import 'ai_ui_test.dart' show phone;
import 'helpers/app_harness.dart';
import 'helpers/template_statement_fixtures.dart';
import 'helpers/settle_io.dart';
import 'helpers/widget_harness.dart';

class _Delivery extends DiagnosticsDelivery {
  final List<String> calls = [];
  Uint8List? bytes;
  DiagnosticsDeliveryResult result = const DiagnosticsDeliveryResult(
    mailOpened: true,
    attached: true,
  );
  // Whether the user closes the folder picker.
  bool pickerClosed = false;
  // Whether the folder takes no file.
  bool saveFails = false;
  UserFolder? folder;

  @override
  Future<DiagnosticsDeliveryResult> sendByMail({
    required String fileName,
    required Uint8List bytes,
    required String subject,
    required String body,
  }) async {
    calls.add("mail:$subject:$body");
    this.bytes = bytes;
    return result;
  }

  @override
  Future<DiagnosticsDeliveryResult> saveFile({
    required String fileName,
    required Uint8List bytes,
    required UserFolder? folder,
  }) async {
    calls.add("save:$fileName");
    this.bytes = bytes;
    this.folder = folder;
    if (pickerClosed) return const DiagnosticsDeliveryResult.cancelled();
    if (saveFails) return const DiagnosticsDeliveryResult(error: "x");
    return DiagnosticsDeliveryResult(
      savedTo: "${folder?.name ?? "C:/Users/test/Downloads"}/$fileName",
    );
  }
}

const String _password = "hunter2-statement-password";

Future<DiagnosticsBundle> passwordProtectedBundle() async {
  StatementFile file =
      StatementFile(
          name: "aurora.pdf",
          bytes: Uint8List.fromList(utf8.encode("%PDF-1.7 encrypted aurora")),
        )
        ..password = _password
        ..protected = true;
  StatementReadAttempt attempt = StatementReadAttempt.unknownLayout(
    file: file,
    text: auroraStatement(protected: true),
    builtInParsers: const ["btDirect", "uniCredit"],
    savedTemplates: 0,
    environment: const DiagnosticsEnvironment(
      appVersion: "7.0.1",
      buildNumber: "70001",
      platform: "test",
    ),
  );
  return buildStatementDiagnostics(
    attempt,
    reader: FakePdfReader(auroraStatement(), password: _password),
  );
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadTestSettings();
    await loadAppFonts();
  });

  group('the bundle', () {
    test('holds the plain statement, its text and layout and a report, and never the password', () async {
      DiagnosticsBundle bundle = await passwordProtectedBundle();
      expect(bundle.files.map((f) => f.name), [
        "report.json",
        "statement.pdf",
        "text.txt",
        "layout.json",
      ]);
      // The statement file is the decrypted copy, not the protected original.
      expect(utf8.decode(bundle.files[1].bytes), "%PDF-1.4 decrypted copy");
      expect(utf8.decode(bundle.files[2].bytes), contains("FRESHMART STORE"));
      for (DiagnosticsFile file in bundle.files) {
        expect(
          latin1.decode(file.bytes),
          isNot(contains(_password)),
          reason: file.name,
        );
      }
      expect(
        bundle.reportHasSecret([_password, "fake-gemini-key-1234", null, ""]),
        isFalse,
      );
      Map report = jsonDecode(utf8.decode(bundle.files.first.bytes));
      expect(report["kind"], "statement");
      expect((report["app"] as Map)["platform"], "test");
      List stages = report["stages"];
      expect(stages.map((s) => s["stage"]), [
        "open-pdf",
        "built-in-parsers",
        "saved-templates",
      ]);
      expect(stages[1]["ok"], isFalse);
      expect(stages[1]["data"]["tried"], ["btDirect", "uniCredit"]);
      expect(report["facts"]["passwordProtected"], isTrue);
      expect(report["facts"].toString(), isNot(contains(_password)));
      // The zip and the envelope hold the same files and no password either.
      Uint8List zip = bundle.toZip();
      expect(
        ZipDecoder().decodeBytes(zip).files.map((f) => f.name),
        bundle.files.map((f) => f.name),
      );
      expect(latin1.decode(zip), isNot(contains(_password)));
      Uint8List envelope = await bundle.encrypt(
        recipientPublicKey: await testPublicKey(),
      );
      Uint8List opened = await decryptDiagnostics(
        envelope,
        privateKey: testPrivateKey,
      );
      expect(opened, zip);
    });

    test('flags a secret that reached the report', () async {
      DiagnosticsBundle bundle = await passwordProtectedBundle();
      DiagnosticsReport report =
          DiagnosticsReport(kind: "statement", environment: bundle.environment)
            ..add(
              DiagnosticsStage(
                "leak",
                ok: false,
                detail: "opened with $_password",
              ),
            );
      DiagnosticsBundle leaky = DiagnosticsBundle(
        kind: "statement",
        environment: bundle.environment,
        report: report,
        files: const [],
      );
      expect(leaky.reportHasSecret([_password]), isTrue);
    });

    test(
      'a file that did not open goes as it is, without text or layout',
      () async {
        StatementFile file = StatementFile(
          name: "broken.pdf",
          bytes: Uint8List.fromList([1, 2, 3]),
        );
        DiagnosticsBundle bundle = await buildStatementDiagnostics(
          StatementReadAttempt.unreadable(
            file: file,
            cause: "PdfOpenException(unreadable)",
            environment: const DiagnosticsEnvironment(
              appVersion: "7.0.1",
              buildNumber: "1",
              platform: "test",
            ),
          ),
        );
        expect(bundle.files.map((f) => f.name), [
          "report.json",
          "statement.pdf",
        ]);
        expect(bundle.files[1].bytes, [1, 2, 3]);
      },
    );
  });

  group('the confirmation sheet', () {
    late _Delivery delivery;
    late DiagnosticsBundle bundle;
    late FakeUserFolders folders;

    setUp(() async {
      delivery = _Delivery();
      diagnosticsDelivery = delivery;
      userFolders = folders = FakeUserFolders();
      bundle = await passwordProtectedBundle();
    });
    tearDown(() {
      diagnosticsDelivery = const PlatformDiagnosticsDelivery();
      userFolders = const PlatformUserFolders();
    });

    Future<Widget> sheet() async => SendToDevelopersSheet(
      bundle: bundle,
      warning: "This sends your statement as a plain PDF. It is no longer password-protected, and it holds all its real names, account numbers and transactions. People and automated tools, including AI coding assistants, may read it.",
      acknowledgement: "I understand that people and automated tools, including AI, may read my statement",
      recipientPublicKey: await testPublicKey(),
    );

    testWidgets(
      'says the statement goes plain, lists the files and needs the confirmation',
      (tester) async {
        phone(tester, height: 2400);
        await pumpApp(
          tester,
          Scaffold(body: SingleChildScrollView(child: await sheet())),
        );
        expect(find.textContaining("plain PDF"), findsOneWidget);
        expect(
          find.textContaining("no longer password-protected"),
          findsOneWidget,
        );
        expect(
          find.textContaining("real names, account numbers and transactions"),
          findsWidgets,
        );
        expect(
          find.textContaining("Nothing is sent automatically."),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            "Never included: the statement's password, your API keys",
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining("only the developers can open it"),
          findsOneWidget,
        );
        expect(find.textContaining("7cf1 5296 d8cf 41ea"), findsOneWidget);
        for (String name in [
          "report.json",
          "statement.pdf",
          "text.txt",
          "layout.json",
        ]) {
          expect(find.text(name), findsOneWidget);
        }
        expect(find.textContaining("without its password"), findsOneWidget);

        // Both buttons do nothing until the acknowledgement is ticked.
        Finder mail = find.byKey(const ValueKey("diagnostics-send-by-mail"));
        Finder save = find.byKey(const ValueKey("diagnostics-save-file"));
        await tester.tap(mail);
        await tester.tap(save);
        await tester.pump(const Duration(milliseconds: 200));
        expect(delivery.calls, isEmpty);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);

        await tester.tap(find.byKey(const ValueKey("diagnostics-understood")));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
        await tester.tap(mail);
        await settleIo(tester, until: () async => delivery.calls.isNotEmpty);
        await tester.pump(const Duration(milliseconds: 300));
        expect(delivery.calls, hasLength(1));
        expect(
          delivery.calls.single,
          startsWith("mail:Cashcaval statement diagnostics 7.0.1:"),
        );
        // The mail's words hold no statement data and no password.
        expect(delivery.calls.single, isNot(contains("FRESHMART")));
        expect(delivery.calls.single, isNot(contains(_password)));
        // The delivered bytes open with the key and hold the bundle.
        Uint8List opened = await decryptDiagnostics(
          delivery.bytes!,
          privateKey: testPrivateKey,
        );
        expect(opened, bundle.toZip());
      },
    );

    // What the sheet says about "Send by Email" before and after the tap. Android hands the file to an email
    // app. The other platforms save the file and start an email without it.
    const Map<TargetPlatform, (String before, String after, String draft)> mailTexts = {
      TargetPlatform.android: (
        "Nothing is sent automatically. After “Send by Email”, press Send in your email app. “Save Encrypted File” and “Save Unencrypted File” only save the file.",
        "Press Send in your email app. Nothing is sent until you do.",
        "is attached.",
      ),
      TargetPlatform.windows: (
        "Nothing is sent automatically. “Send by Email” saves the encrypted file and starts an email. Attach the file to it and press Send there. “Save Encrypted File” and “Save Unencrypted File” only save the file.",
        "The encrypted file was saved to C:/Users/test/Downloads/file.ccdg. Attach it to your email to cashcaval@cvjd.me and press Send there. Nothing is sent until you do.",
        "Please attach",
      ),
    };
    for (double scale in [1.0, 1.5]) {
      testWidgets(
        'says how the email is sent on each platform, before and after the tap, at text scale $scale',
        (tester) async {
          phone(tester, height: 900);
          var (String before, String after, String draft) = mailTexts[defaultTargetPlatform]!;
          if (defaultTargetPlatform != TargetPlatform.android) {
            delivery.result = const DiagnosticsDeliveryResult(
              mailOpened: true,
              savedTo: "C:/Users/test/Downloads/file.ccdg",
            );
          }
          await pumpApp(
            tester,
            Scaffold(body: SingleChildScrollView(child: await sheet())),
            textScale: scale,
          );
          void expectWhole(String key, String text) {
            Finder shown = find.byKey(ValueKey(key));
            expect(tester.widget<TextFont>(shown).text, text);
            RenderParagraph paragraph = tester.renderObject(
              find.descendant(of: shown, matching: find.byType(RichText)),
            );
            expect(paragraph.didExceedMaxLines, isFalse, reason: key);
            expect(tester.getRect(shown).left, greaterThanOrEqualTo(0), reason: key);
            expect(tester.getRect(shown).right, lessThanOrEqualTo(360), reason: key);
            expect(tester.takeException(), isNull);
          }

          expectWhole("diagnostics-nothing-automatic", before);
          for (String key in ["diagnostics-understood", "diagnostics-send-by-mail"]) {
            await tester.ensureVisible(find.byKey(ValueKey(key)));
            await tester.pump(const Duration(milliseconds: 200));
            await tester.tap(find.byKey(ValueKey(key)));
            await tester.pump(const Duration(milliseconds: 200));
          }
          await settleIo(tester, until: appears(find.byKey(const ValueKey("diagnostics-outcome"))));
          await tester.pump(const Duration(milliseconds: 300));
          expectWhole("diagnostics-outcome", after);
          expect(delivery.calls.single, contains(draft));
        },
        variant: TargetPlatformVariant(mailTexts.keys.toSet()),
      );
    }

    for (String language in ["en", "ro"]) {
      test('the text before the tap quotes the buttons as they are written ($language)', () {
        Map<String, dynamic> texts = jsonDecode(
          File("assets/translations/generated/$language.json").readAsStringSync(),
        );
        for (String key in ["diagnostics-nothing-automatic", "diagnostics-nothing-automatic-save"]) {
          for (String button in [
            "diagnostics-send-by-mail",
            "diagnostics-save-file",
            "diagnostics-save-plain-file",
          ]) {
            expect(
              texts[key],
              contains(language == "ro" ? "„${texts[button]}”" : "“${texts[button]}”"),
              reason: "$button in $key",
            );
          }
        }
      });
    }

    testWidgets('the unencrypted file needs no confirmation, and says that anyone can read it', (tester) async {
      phone(tester, height: 2400);
      await pumpApp(
        tester,
        Scaffold(body: SingleChildScrollView(child: await sheet())),
      );
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      expect(find.text("Anyone who gets the unencrypted file can read everything in it."), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("diagnostics-save-plain-file")));
      await settleIo(tester, until: appears(find.byKey(const ValueKey("diagnostics-outcome"))));
      await tester.pump(const Duration(milliseconds: 300));
      expect(delivery.calls, ["save:${bundle.plainFileName}"]);
      expect(bundle.plainFileName, bundle.encryptedFileName.replaceAll(".ccdg", ".zip"));
      Archive zip = ZipDecoder().decodeBytes(delivery.bytes!);
      expect(zip.files.map((f) => f.name), bundle.files.map((f) => f.name));
      expect(zip.findFile("statement.pdf")!.readBytes(), bundle.files[1].bytes);
      expect(find.textContaining("Saved to Downloads/${bundle.plainFileName}"), findsOneWidget);
      expect(find.textContaining("Anyone who gets this file can read everything in it"), findsOneWidget);
      // Neither the address of the developers nor the word on who can open the encrypted file stands beside it.
      expect(find.textContaining("cashcaval@cvjd.me"), findsNothing);
      expect(find.textContaining("Only the developers can open"), findsNothing);
    });

    for (double textScale in [1.0, 1.3]) {
      testWidgets('both files go to the folder that the user picks, at text scale $textScale', (tester) async {
        phone(tester, height: 3000);
        await pumpApp(tester, Scaffold(body: SingleChildScrollView(child: await sheet())), textScale: textScale);
        expect(tester.takeException(), isNull);
        Finder field = find.byKey(const ValueKey("folder-field"));
        Finder plain = find.byKey(const ValueKey("diagnostics-save-plain-file"));
        Finder encrypted = find.byKey(const ValueKey("diagnostics-save-file"));
        expect(find.descendant(of: field, matching: find.text("Downloads")), findsOneWidget);
        // The user reads where the files go before the buttons that save them.
        expect(tester.getRect(field).bottom, lessThanOrEqualTo(tester.getRect(plain).top));
        expect(tester.getRect(field).bottom, lessThan(tester.getRect(encrypted).top));

        folders.picks.add(FakeUserFolders.folder("Documents"));
        await tester.tap(field);
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey("diagnostics-understood")));
        await tester.pump(const Duration(milliseconds: 200));
        delivery.pickerClosed = true;
        for (Finder button in [plain, encrypted]) {
          delivery.folder = null;
          await tester.tap(button);
          await settleIo(tester, until: () async => delivery.folder != null);
          expect(delivery.folder?.name, "Documents");
        }
      });
    }

    testWidgets('a folder that takes no file is named, and another try goes to another folder', (tester) async {
      phone(tester, height: 2400);
      delivery.saveFails = true;
      folders.picks.addAll([FakeUserFolders.folder("Card"), FakeUserFolders.folder("Documents")]);
      await pumpApp(tester, Scaffold(body: SingleChildScrollView(child: await sheet())));
      Finder field = find.byKey(const ValueKey("folder-field"));
      Finder plain = find.byKey(const ValueKey("diagnostics-save-plain-file"));
      await tester.tap(field);
      await settle(tester);
      await tester.tap(plain);
      await settleIo(tester, until: appears(find.byKey(const ValueKey("diagnostics-outcome"))));
      expect(find.text("Files can't be saved in Card"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("diagnostics-try-again")));
      await settle(tester);
      delivery.saveFails = false;
      await tester.tap(field);
      await settle(tester);
      await tester.tap(plain);
      await settleIo(tester, until: appears(find.byKey(const ValueKey("diagnostics-outcome"))));
      expect(find.text("Saved to Documents/${bundle.plainFileName}."), findsOneWidget);
    });

    testWidgets('closing the folder picker leaves the sheet as it was', (tester) async {
      phone(tester, height: 2400);
      delivery.pickerClosed = true;
      await pumpApp(
        tester,
        Scaffold(body: SingleChildScrollView(child: await sheet())),
      );
      await tester.tap(find.byKey(const ValueKey("diagnostics-understood")));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const ValueKey("diagnostics-save-file")));
      await settleIo(tester, until: () async => delivery.calls.isNotEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey("diagnostics-outcome")), findsNothing);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);

      delivery.pickerClosed = false;
      await tester.tap(find.byKey(const ValueKey("diagnostics-save-file")));
      await settleIo(tester, until: appears(find.byKey(const ValueKey("diagnostics-outcome"))));
      expect(find.byKey(const ValueKey("diagnostics-outcome")), findsOneWidget);
      expect(find.byKey(const ValueKey("diagnostics-outcome-note")), findsOneWidget);
    });

    testWidgets('saving says where the file went and what to do next', (
      tester,
    ) async {
      phone(tester, height: 2400);
      await pumpApp(
        tester,
        Scaffold(body: SingleChildScrollView(child: await sheet())),
      );
      await tester.tap(find.byKey(const ValueKey("diagnostics-understood")));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const ValueKey("diagnostics-save-file")));
      await settleIo(tester, until: () async => delivery.calls.isNotEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      expect(delivery.calls.single, startsWith("save:cashcaval-statement-"));
      expect(
        find.textContaining(
          "Saved to Downloads/cashcaval-statement-",
        ),
        findsOneWidget,
      );
      expect(find.textContaining("cashcaval@cvjd.me"), findsOneWidget);
    });

    testWidgets(
      'a failed delivery says nothing left the app and offers to try again',
      (tester) async {
        phone(tester, height: 2400);
        delivery.result = const DiagnosticsDeliveryResult(error: "x");
        await pumpApp(
          tester,
          Scaffold(body: SingleChildScrollView(child: await sheet())),
        );
        await tester.tap(find.byKey(const ValueKey("diagnostics-understood")));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(
          find.byKey(const ValueKey("diagnostics-send-by-mail")),
        );
        await settleIo(tester, until: appears(find.textContaining("Nothing left the app.")));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining("Nothing left the app."), findsOneWidget);
        // There is no file that the user could delete later.
        expect(find.byKey(const ValueKey("diagnostics-outcome-note")), findsNothing);
        await tester.tap(find.byKey(const ValueKey("diagnostics-try-again")));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey("diagnostics-send-by-mail")),
          findsOneWidget,
        );
      },
    );

    // Every warning with the line that the user ticks under it.
    const Map<String, String> consents = {
      "diagnostics-warning-statement": "diagnostics-understood-statement",
      "diagnostics-warning-statement-as-is": "diagnostics-understood-statement",
      "scan-diagnostics-warning": "scan-diagnostics-understood",
      "diagnostics-warning-reconcile": "diagnostics-understood-reconcile",
      "diagnostics-warning-reconcile-shown": "diagnostics-understood-reconcile",
      "diagnostics-warning-notifications": "diagnostics-understood-notifications",
      "diagnostics-warning-receipt": "diagnostics-understood-receipt",
      "diagnostics-warning-receipt-categories": "diagnostics-understood-receipt",
      "diagnostics-warning-receipt-failed": "diagnostics-understood-receipt",
      "diagnostics-warning-receipt-failed-categories": "diagnostics-understood-receipt",
    };
    for (var (String language, String readers, String tools) in [
      ("en", "People and automated tools, including AI coding assistants", "people and automated tools, including AI"),
      ("ro", "de oameni și de instrumente automate, inclusiv de asistenți AI", "de oameni și de instrumente automate, inclusiv AI"),
    ]) {
      testWidgets(
        'every warning names people and automated tools, and none is cut off ($language)',
        (tester) async {
          phone(tester, height: 900);
          Map<String, dynamic> texts = jsonDecode(
            File("assets/translations/generated/$language.json").readAsStringSync(),
          );
          List<int> key = await testPublicKey();
          for (var MapEntry(key: warning, value: acknowledgement) in consents.entries) {
            expect(texts[warning], contains(readers), reason: warning);
            expect(texts[acknowledgement], contains(tools), reason: acknowledgement);
            await pumpApp(
              tester,
              Scaffold(
                body: SingleChildScrollView(
                  child: SendToDevelopersSheet(
                    key: ValueKey(warning),
                    bundle: bundle,
                    warning: texts[warning],
                    acknowledgement: texts[acknowledgement],
                    recipientPublicKey: key,
                  ),
                ),
              ),
              textScale: 1.5,
            );
            for (String shown in ["diagnostics-warning", "diagnostics-acknowledgement"]) {
              RenderParagraph paragraph = tester.renderObject(
                find.descendant(of: find.byKey(ValueKey(shown)), matching: find.byType(RichText)),
              );
              expect(paragraph.didExceedMaxLines, isFalse, reason: "$shown of $warning");
            }
            expect(tester.takeException(), isNull);
          }
        },
      );
    }

    for (double scale in [1.0, 1.5]) {
      testWidgets(
        'fits a 360 dp screen at text scale $scale without overflow',
        (tester) async {
          phone(tester, height: 900);
          await pumpApp(
            tester,
            Scaffold(body: SingleChildScrollView(child: await sheet())),
            textScale: scale,
          );
          expect(tester.takeException(), isNull);
          for (String key in [
            "diagnostics-send-by-mail",
            "diagnostics-save-file",
            "diagnostics-save-plain-file",
            "diagnostics-cancel",
          ]) {
            Finder button = find.byKey(ValueKey(key));
            await tester.ensureVisible(button);
            await tester.pump();
            Rect box = tester.getRect(button);
            expect(box.left, greaterThanOrEqualTo(0), reason: key);
            expect(box.right, lessThanOrEqualTo(360), reason: key);
          }
          Rect warning = tester.getRect(
            find.byKey(const ValueKey("diagnostics-warning")),
          );
          expect(warning.right, lessThanOrEqualTo(360));
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
