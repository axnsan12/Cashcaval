import 'dart:convert';

import 'package:budget/database/tables.dart' show NamedFile;
import 'package:budget/functions.dart';
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' show Intl;

// The keys, links and names of files (docs/features/storage.md §8). Data is invented.

void main() {
  final String filePk = fileKeyOf(utf8.encode("Cashcaval"));

  test('the key is the start of the SHA-256 in base32', () {
    expect(fileKeyOf(const []), "4oymiquy7qobjgx36tejs35zeq");
    expect(filePk, hasLength(26));
    expect(filePk, isNot(fileKeyOf(utf8.encode("cashcaval"))));
  });

  group('the link', () {
    final String link = fileLinkOf(filePk);

    test('takes 57 characters and gives the key back', () {
      expect(link, hasLength(57));
      expect(fileKeyOfLink(link), filePk);
      expect(fileKeyOfLink("https://cashcaval.cvjd.me/faq.html#$filePk"), isNull);
      expect(fileKeyOfLink("https://cashcaval.cvjd.me/file#short"), isNull);
      expect(fileKeysIn("Lunch $link\n$link and $link"), {filePk});
    });

    test('counts at the end of a note, and next to text typed right after it', () {
      expect(extractLinks("Lunch\n$link"), [link]);
      expect(extractLinks("${link}Lunch https://example.com/menu "), [link, "https://example.com/menu"]);
    });

    test('shows the name of the file in a note', () {
      knownFiles.show([
        NamedFile(
          filePk: filePk,
          provider: "",
          path: "2026-12-26-093000receipt-1.avif",
          size: 9,
          driveFileId: "invented-drive-id",
          dateCreated: DateTime(2026, 12, 26),
        ),
      ]);
      addTearDown(() => knownFiles.show(const []));
      expect(cleanupNoteStringWithURLs("Lunch $link"), "Lunch receipt-1.avif");
      expect(cleanupNoteStringWithURLs(driveLinkOf("invented-drive-id")), "receipt-1.avif");
      expect(cleanupNoteStringWithURLs(driveLinkOf("another-drive-id")), "drive.google.com");
      expect(knownFiles.labelOf("https://example.com"), isNull);
    });

    test('gives way to the link to Google Drive for other apps, where the file is there', () {
      String other = fileLinkOf(fileKeyOf(const []));
      expect(
        withDriveLinks("Lunch\n$link\n$other", {filePk: "invented-drive-id"}),
        "Lunch\nhttps://drive.google.com/file/d/invented-drive-id/view?usp=drivesdk\n$other",
      );
    });
  });

  group('names', () {
    test('are safe for every storage', () {
      expect(safeFileName("Rent 3/4: “May”?.pdf"), "Rent 3-4- “May”-.pdf");
      expect(safeFileName(" ING. "), "ING");
      expect(safeFileName("..."), "file");
      String long = safeFileName("${"ș" * 300}.pdf");
      expect(utf8.encode(long).length, lessThanOrEqualTo(200));
      expect(long, endsWith("ș.pdf"));
    });

    test('of attachments start with the time, and show without it', () {
      String path = attachmentPath("receipt/1.jpg", DateTime(2026, 12, 26, 9, 30));
      expect(path, "2026-12-26-093000receipt-1.jpg");
      expect(pickedNameOf(path), "receipt-1.jpg");
      expect(attachedDayOf(path), DateTime(2026, 12, 26));
      expect(pickedNameOf("2026-12-26-093000"), "2026-12-26-093000");
      expect(attachedDayOf("receipt.jpg"), isNull);
      // The hours count to 24, so the names sort by time.
      expect(attachmentPath("a.pdf", DateTime(2026, 12, 26, 20, 27, 5)), "2026-12-26-202705a.pdf");
      expect(attachmentPath("a.pdf", DateTime(2026, 12, 26)), "2026-12-26-000000a.pdf");
    });

    test('of attachments have the same digits in every language', () async {
      await initializeDateFormatting();
      String? before = Intl.defaultLocale;
      addTearDown(() => Intl.defaultLocale = before);
      for (String locale in ["fa", "bn", "mr", "ar", "ro"]) {
        Intl.defaultLocale = locale;
        String path = attachmentPath("a.pdf", DateTime(2026, 12, 26, 20, 27, 5));
        expect(path, "2026-12-26-202705a.pdf", reason: locale);
        expect(pickedNameOf(path), "a.pdf", reason: locale);
      }
    });

    test('of statements lead to a folder of the account', () {
      expect(
        statementPath(periodEnd: DateTime(2026, 11, 5), accountName: " Meridian / RON ", extension: ".pdf"),
        "Statements/Meridian - RON/2026-11-05 Meridian - RON statement.pdf",
      );
    });

    test('get a number in front of the extension', () {
      expect(numberedPath("Statements/ING/a.b.pdf", 1), "Statements/ING/a.b.pdf");
      expect(numberedPath("Statements/ING/a.b.pdf", 2), "Statements/ING/a.b (2).pdf");
      expect(numberedPath("receipt", 3), "receipt (3)");
    });

    test('stay in the folder of the provider', () {
      for (String path in ["a.pdf", "Statements/ING/a..b.pdf", "Statements/ING/.a"]) {
        expect(isPathInside(path), isTrue, reason: path);
        expect(pathInside(path), path);
      }
      for (var (String path, String safe) in [
        ("../a.pdf", "a.pdf"),
        ("Statements/../../a.pdf", "a.pdf"),
        ("Statements/ .. /a.pdf", "a.pdf"),
        ("/etc/a.pdf", "a.pdf"),
        ("Statements//a.pdf", "a.pdf"),
        ("./a.pdf", "a.pdf"),
        (r"Statements\..\a.pdf", "Statements-..-a.pdf"),
        ("a\n.pdf", "a-.pdf"),
        ("Statements/..", "file"),
        ("Statements/", "file"),
        ("", "file"),
      ]) {
        expect(isPathInside(path), isFalse, reason: path);
        expect(pathInside(path), safe, reason: path);
      }
    });

    test('of copies that sync apps make are known', () {
      expect(isCopyName("a.sync-conflict-20261226-093000-ABCDEFG.pdf", of: "a.pdf"), isTrue);
      expect(isCopyName("a (conflicted copy 2026-12-26 093000).pdf", of: "a.pdf"), isTrue);
      expect(isCopyName("a.pdf", of: "a.pdf"), isFalse);
      expect(isCopyName("b.pdf", of: "a.pdf"), isFalse);
      // A copy to another storage gave the file a number.
      expect(isCopyName("a.pdf", of: "a (2).pdf"), isTrue);
    });

    test('tell images and PDFs apart, also without a type', () {
      expect(isImageFile("a.AVIF", null), isTrue);
      expect(isImageFile("a", "image/heic"), isTrue);
      expect(isPdfFile("a.PDF", "application/octet-stream"), isTrue);
      expect(isImageFile("a.csv", "text/csv") || isPdfFile("a.csv", "text/csv"), isFalse);
      expect(mimeTypeOf("a.unknown"), "application/octet-stream");
    });
  });
}
