import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/attachedReceipts.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/files/fileReader.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/photoPixels.dart';
import 'package:budget/struct/platformPhotoDecoder.dart';
import 'package:budget/struct/receiptPhotos.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/fake_drive_files.dart';
import 'helpers/file_storage.dart';
import 'helpers/widget_harness.dart';

String linkTo(String id) => "https://drive.google.com/file/d/$id/view?usp=drivesdk";

// Bytes that start like an AVIF photo.
final Uint8List avif = Uint8List.fromList(
    [0, 0, 0, 32, ..."ftypavif".codeUnits, ...List.filled(20, 0)]);

void main() {
  final Uint8List pdf = Uint8List.fromList("%PDF-1.7 invented receipt".codeUnits);
  final Uint8List jpeg = img.encodeJpg(img.Image(width: 30, height: 60));
  late FakeDriveFiles files;
  late TestFiles stored;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await loadTestSettings();
    global.database = FinanceDatabase(NativeDatabase.memory());
    stored = await connectTestFiles();
    files = FakeDriveFiles();
    attachmentDriveFiles = () async => files;
    signedInAttachmentDriveFiles = () async => files;
    googleConnectionCheck = () async => true;
  });
  tearDown(() => global.database.close());

  // Adds the row of a file that the storage has, and returns its link.
  Future<String> addNamed(String path, Uint8List content, {String? driveFileId}) async {
    await global.database.into(global.database.namedFiles).insert(NamedFilesCompanion.insert(
        filePk: fileKeyOf(content), provider: testServerPlace, path: path, size: content.length,
        driveFileId: Value(driveFileId)));
    stored.storage.files[path] = content;
    return fileLinkOf(fileKeyOf(content));
  }

  Future<AttachedReceiptException> problemOf(Future<void> Function() read) async {
    try {
      await read();
    } on AttachedReceiptException catch (e) {
      return e;
    }
    fail("The read should have failed");
  }

  group('links', () {
    test('only links to files are attachments', () {
      expect(attachedFileIdOf(linkTo("abcdefghij12")), "abcdefghij12");
      expect(attachedFileIdOf("https://drive.google.com/open?id=abcdefghij12"),
          "abcdefghij12");
      expect(attachedFileIdOf("https://docs.google.com/document/d/abcdefghij12/edit"),
          isNull);
      expect(attachedFileIdOf("https://drive.google.com/drive/folders/abcdefghij12"),
          isNull);
      expect(attachedFileIdOf("https://example.com/file/d/abcdefghij12/view"), isNull);
    });

    test('a note gives each attached file once, in order, the last one included', () {
      String first = linkTo("abcdefghij12"), second = linkTo("klmnopqrst34");
      expect(
          attachedFileLinks("Lunch $first\nhttps://example.com/menu \n$first $second"),
          [first, second]);
      expect(attachedFileLinks("No links"), isEmpty);
    });

    test('photos count as attached only while the note has all their links', () {
      String first = linkTo("abcdefghij12"), second = linkTo("klmnopqrst34");
      ReceiptPhotoSet photos =
          ReceiptPhotoSet(files: const [], photos: const [], links: [first, second]);
      expect(photosAreAttachedTo(photos, "$second \n$first "), isTrue);
      expect(photosAreAttachedTo(photos, "$second "), isFalse);
      expect(
          photosAreAttachedTo(
              const ReceiptPhotoSet(files: [], photos: []), "$first "),
          isFalse);
    });
  });

  group('named files', () {
    test('are described and read without Google, next to old links to Drive', () async {
      String named = await addNamed("2026-03-04-093000bill.pdf", pdf);
      String inDrive = linkTo(files.addContent("2026-03-04-093100photo.jpg", jpeg));
      expect(attachedFileLinks("Lunch $named\n$inDrive"), [named, inDrive]);
      Map<String, AttachedFile> described = await describeAttachedFiles([named, inDrive]);
      expect(described[named]!.name, "bill.pdf");
      expect(described[named]!.uploaded, DateTime(2026, 3, 4));
      expect(described[inDrive]!.name, "photo.jpg");
      List<double> shares = [];
      List<PickedReceiptFile> read = await readAttachedReceipts([named, inDrive], onProgress: shares.add);
      expect(read.map((file) => file.bytes), [pdf, jpeg]);
      expect(read.first.name, "bill.pdf");
      expect(shares.last, 1);

      googleConnectionCheck = () async => fail("Google was asked");
      attachmentDriveFiles = signedInAttachmentDriveFiles = () async => fail("Google was asked");
      expect((await readAttachedReceipts([named])).single.bytes, pdf);
      expect(await describeAttachedFiles([named]), hasLength(1));
    });

    test('are found behind an old link to Drive once they are copied', () async {
      await addNamed("bill.pdf", pdf, driveFileId: "copied-from-drive");
      attachmentDriveFiles = signedInAttachmentDriveFiles = () async => fail("Google was asked");
      String link = linkTo("copied-from-drive");
      expect((await describeAttachedFiles([link]))[link]!.name, "bill.pdf");
      expect((await readAttachedReceipts([link])).single.bytes, pdf);
    });

    test('that are no receipt or unknown are not read', () async {
      String table = await addNamed("rows.csv", jpeg);
      expect((await problemOf(() => readAttachedReceipts([table]))).problem, AttachedReceiptProblem.notReceipt);
      await expectLater(
        readAttachedReceipts([fileLinkOf(fileKeyOf(pdf))]),
        throwsA(isA<FileProblemException>().having((e) => e.problem, "problem", FileProblem.unknown)),
      );
      expect(stored.storage.calls, 0);
    });
  });

  group('file details', () {
    AttachedFile file(String name, String? mimeType) => AttachedFile(drive.File()
      ..name = name
      ..mimeType = mimeType);

    test('the name shows without the time of the upload', () {
      AttachedFile uploaded = file("2026-03-04-093000receipt-1.avif", "image/avif");
      expect(uploaded.name, "receipt-1.avif");
      expect(uploaded.uploaded, DateTime(2026, 3, 4));
      expect(file("receipt.jpg", "image/jpeg").name, "receipt.jpg");
      expect(file("receipt.jpg", "image/jpeg").uploaded, isNull);
      expect(file("2026-03-04-093000", null).name, "2026-03-04-093000");
    });

    test('images and PDFs can be receipts, also when Drive does not know the type', () {
      expect(file("a", "image/heic").canBeReceipt, isTrue);
      expect(file("a", "application/pdf").canBeReceipt, isTrue);
      expect(file("a.avif", "application/octet-stream").canBeReceipt, isTrue);
      expect(file("a.PDF", null).canBeReceipt, isTrue);
      expect(file("a.csv", "text/csv").canBeReceipt, isFalse);
      expect(file("a.docx", null).canBeReceipt, isFalse);
    });

    test('a file that Drive does not find is left out of the names', () async {
      String known = linkTo(files.addContent("2026-03-04-093000bill.pdf", pdf));
      Map<String, AttachedFile> described =
          await describeAttachedFiles([known, linkTo("deleted-file")]);
      expect(described.keys, [known]);
      expect(described[known]!.name, "bill.pdf");
    });

    test('nothing is asked while signed out', () async {
      signedInAttachmentDriveFiles = () async => null;
      expect(await describeAttachedFiles([linkTo("abcdefghij12")]), isEmpty);
    });
  });

  group('reading', () {
    test('returns the files in the order of the links', () async {
      String bill = linkTo(files.addContent("2026-03-04-093000bill.pdf", pdf,
          mimeType: "application/pdf"));
      String photo = linkTo(files.addContent("2026-03-04-093100photo.jpg", jpeg,
          mimeType: "image/jpeg"));
      List<double> shares = [];
      List<PickedReceiptFile> read =
          await readAttachedReceipts([photo, bill], onProgress: shares.add);
      expect(read.map((file) => file.name), ["photo.jpg", "bill.pdf"]);
      expect(read.map((file) => file.bytes), [jpeg, pdf]);
      expect(shares.last, 1);
    });

    test('takes the files of the last scan from memory', () async {
      String kept = linkTo(files.addContent("kept.pdf", pdf));
      String other = linkTo(files.addContent("other.jpg", jpeg));
      ReceiptPhotoSet last = ReceiptPhotoSet(
        files: [PickedReceiptFile(name: "kept.pdf", bytes: pdf)],
        photos: const [],
        links: [kept],
      );
      googleConnectionCheck = () async => false;
      expect((await readAttachedReceipts([kept], kept: last)).single.bytes, pdf);
      expect(files.downloads, 0);

      googleConnectionCheck = () async => true;
      expect(await readAttachedReceipts([other, kept], kept: last), hasLength(2));
      expect(files.downloads, 1);
    });

    test('names each problem', () async {
      String link = linkTo(files.addContent("receipt.jpg", jpeg));
      Future<AttachedReceiptProblem> problem() async =>
          (await problemOf(() => readAttachedReceipts([link]))).problem;

      files.readFailure = http.ClientException("Failed to fetch");
      expect(await problem(), AttachedReceiptProblem.offline);
      files.readFailure = drive.DetailedApiRequestError(401, "Invalid credentials");
      expect(await problem(), AttachedReceiptProblem.signedOut);
      files.readFailure = drive.DetailedApiRequestError(403, "Rate limit");
      expect(await problem(), AttachedReceiptProblem.failed);
      files.readFailure = drive.DetailedApiRequestError(500, "Backend error");
      expect(await problem(), AttachedReceiptProblem.failed);
      files.readFailure = TimeoutException("No answer");
      expect(await problem(), AttachedReceiptProblem.failed);

      files.readFailure = null;
      attachmentDriveFiles = () async => throw "Error signing in";
      expect(await problem(), AttachedReceiptProblem.signedOut);
      googleConnectionCheck = () async => false;
      expect(await problem(), AttachedReceiptProblem.offline);
    });

    test('Google Drive answers over HTTP', () async {
      String link = linkTo("abcdefghij12");
      late http.Response Function(http.Request request) answer;
      attachmentDriveFiles = () async =>
          DriveApiFiles(drive.DriveApi(MockClient((request) async => answer(request))));
      const Map<String, String> json = {"content-type": "application/json"};

      answer = (request) => request.url.queryParameters["alt"] == "media"
          ? http.Response.bytes(pdf, 200, headers: {
              "content-type": "application/pdf",
              "content-length": "${pdf.length}",
            })
          : http.Response(
              jsonEncode({
                "id": "abcdefghij12",
                "name": "2026-03-04-093000bill.pdf",
                "mimeType": "application/pdf",
                "size": "${pdf.length}",
              }),
              200,
              headers: json);
      PickedReceiptFile read = (await readAttachedReceipts([link])).single;
      expect(read.name, "bill.pdf");
      expect(read.bytes, pdf);

      Future<AttachedReceiptProblem> refusedWith(int status, String reason) async {
        answer = (_) => http.Response(
            jsonEncode({
              "error": {
                "code": status,
                "message": "Refused",
                "errors": [
                  {"reason": reason, "message": "Refused"}
                ],
              }
            }),
            status,
            headers: json);
        return (await problemOf(() => readAttachedReceipts([link]))).problem;
      }

      expect(await refusedWith(404, "notFound"), AttachedReceiptProblem.unavailable);
      expect(await refusedWith(403, "insufficientPermissions"),
          AttachedReceiptProblem.signedOut);
      expect(await refusedWith(403, "userRateLimitExceeded"),
          AttachedReceiptProblem.failed);
    });

    test('downloads nothing when a file is missing or is no receipt', () async {
      String photo = linkTo(files.addContent("receipt.jpg", jpeg));
      String table = linkTo(files.addContent("2026-03-04-093000table.csv", pdf,
          mimeType: "text/csv"));

      AttachedReceiptException missing = await problemOf(
          () => readAttachedReceipts([photo, linkTo("deleted-file"), table]));
      expect(missing.problem, AttachedReceiptProblem.unavailable);
      expect(missing.fileIds, ["deleted-file"]);

      AttachedReceiptException wrong =
          await problemOf(() => readAttachedReceipts([photo, table]));
      expect(wrong.problem, AttachedReceiptProblem.notReceipt);
      expect(wrong.name, "table.csv");
      expect(files.downloads, 0);
    });
  });

  group('AVIF photos', () {
    tearDown(() => platformPhotoDecoder = decodePhotoOnPlatform);

    test('are decoded by the platform, scaled and sent as JPEG', () async {
      platformPhotoDecoder = (bytes) async {
        expect(bytes, avif);
        return PhotoPixels(
          width: 1080,
          height: 3200,
          rgba: Uint8List(1080 * 3200 * 4)..fillRange(0, 1080 * 3200 * 4, 255),
        );
      };
      AiAttachment photo = (await prepareReceiptFiles(
              [PickedReceiptFile(name: "receipt-1.avif", bytes: avif)]))
          .single;
      expect(photo.mimeType, "image/jpeg");
      expect((photo.width, photo.height), (540, receiptPhotoMaxSide));
      img.Image decoded = img.decodeJpg(photo.bytes)!;
      expect(decoded.getPixel(10, 10).r, greaterThan(250));
    });

    test('that the platform cannot read are named', () async {
      platformPhotoDecoder = (_) async => throw Exception("Invalid image data");
      expect(
          () => prepareReceiptFiles(
              [PickedReceiptFile(name: "receipt-1.avif", bytes: avif)]),
          throwsA(isA<ReceiptPhotoException>()
              .having((e) => e.name, "name", "receipt-1.avif")));
    });
  });
}
