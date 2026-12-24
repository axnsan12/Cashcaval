import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/attachmentCompression.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/logging.dart';
import 'package:budget/struct/receiptPhotoUpload.dart';
import 'package:budget/struct/uploadAttachment.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

// The upload of receipt photos after the transaction is saved. Data is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  List<PreparedAttachment> photos(List<int> sizes) => [
        for (int i = 0; i < sizes.length; i++)
          PreparedAttachment(name: "receipt-${i + 1}.jpg", bytes: Uint8List(sizes[i])),
      ];

  setUp(() => loadTestSettings());
  tearDown(() => receiptPhotoUploader = uploadReceiptPhoto);

  test('the bytes go out in chunks, and each chunk is counted once it is taken', () async {
    Uint8List bytes = Uint8List.fromList(List.generate(10, (i) => i));
    List<int> counts = [];
    List<List<int>> chunks =
        await countedChunks(bytes, counts.add, chunkSize: 4).toList();
    expect(chunks, [
      [0, 1, 2, 3],
      [4, 5, 6, 7],
      [8, 9],
    ]);
    expect(counts, [4, 8, 10]);
  });

  test('a second run uploads only the photos that are left', () async {
    List<(String, bool)> sent = [];
    bool broken = true;
    int prepared = 0;
    receiptPhotoUploader = (photo,
        {required mayAskForAccess, required cancellation, required onSent}) async {
      sent.add((photo.name, mayAskForAccess));
      onSent(photo.bytes.length ~/ 2);
      if (photo.name == "receipt-2.jpg" && broken) throw "invented outage";
      return "link of ${photo.name}";
    };
    List<String> links = [];
    List<double?> progress = [];
    ReceiptPhotoUpload upload = ReceiptPhotoUpload(
      prepare: () async {
        prepared++;
        return photos([100, 300]);
      },
      onUploaded: (link) async => links.add(link),
    );
    upload.addListener(() => progress.add(upload.progress));

    await upload.run();
    expect(upload.finished, isTrue);
    expect(upload.complete, isFalse);
    expect(upload.error, "invented outage");
    expect(links, ["link of receipt-1.jpg"]);
    expect(progress, [null, 50 / 400, 100 / 400, 250 / 400, 250 / 400]);

    broken = false;
    await upload.run();
    expect(upload.error, isNull);
    expect(upload.complete, isTrue);
    expect(links, ["link of receipt-1.jpg", "link of receipt-2.jpg"]);
    expect(sent, [
      ("receipt-1.jpg", true),
      ("receipt-2.jpg", false),
      ("receipt-2.jpg", false),
    ]);
    expect(prepared, 1);
  });

  test('a cancelled run stays quiet and stores no link that comes late', () async {
    Completer<String> late = Completer();
    receiptPhotoUploader = (photo,
            {required mayAskForAccess, required cancellation, required onSent}) =>
        late.future;
    List<String> links = [];
    ReceiptPhotoUpload upload = ReceiptPhotoUpload(
      prepare: () async => photos([100]),
      onUploaded: (link) async => links.add(link),
    );
    Future<void> run = upload.run();
    await pumpEventQueue();
    upload.cancel();
    late.complete("link");
    await run;
    expect(links, isEmpty);
    expect(upload.finished, isFalse);
    expect(upload.complete, isFalse);
    expect(upload.error, isNull);
  });

  test('a photo that cannot be prepared is an error', () async {
    ReceiptPhotoUpload upload = ReceiptPhotoUpload(
      prepare: () async => throw "invented bad photo",
      onUploaded: (_) async {},
    );
    await upload.run();
    expect(upload.error, "invented bad photo");
    expect(upload.finished, isTrue);
  });

  test('nothing is sent once the upload is cancelled', () async {
    UploadCancellation cancellation = UploadCancellation()..cancel();
    await expectLater(
      uploadReceiptPhoto(photos([10]).single,
          mayAskForAccess: true, cancellation: cancellation, onSent: (_) {}),
      throwsA(isA<UploadCancelledException>()),
    );
  });

  group('the link goes at the end of the note', () {
    late FinanceDatabase db;
    final DateTime before = DateTime(2026, 3, 1);

    setUp(() async {
      db = FinanceDatabase(NativeDatabase.memory());
      await db.into(db.wallets).insert(WalletsCompanion.insert(
          walletPk: Value("card"), name: "Card", order: 0));
      await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value("food"), name: "Food", order: 0));
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
          transactionPk: Value("shop"),
          name: "Shop",
          amount: -5,
          note: "Weekly shopping\n",
          categoryFk: "food",
          walletFk: Value("card"),
          dateTimeModified: Value(before)));
      await db.into(db.compositeTransactions).insert(
          CompositeTransactionsCompanion.insert(
              compositePk: Value("receipt"),
              name: "Shop",
              note: Value(""),
              dateTimeModified: Value(before)));
    });
    tearDown(() => db.close());

    test('of a plain transaction, which counts as modified for sync', () async {
      await addLinkToEntryNote(
          db, const CashcavalEntryRef(transactionPk: "shop"), "link");
      Transaction row = await db.getTransactionFromPk("shop");
      expect(row.note, "Weekly shopping\nlink");
      expect(row.dateTimeModified!.isAfter(before), isTrue);
    });

    test('of a composite', () async {
      for (String link in ["one", "two"]) {
        await addLinkToEntryNote(
            db, const CashcavalEntryRef(compositePk: "receipt"), link);
      }
      CompositeTransaction header =
          await db.select(db.compositeTransactions).getSingle();
      expect(header.note, "one\ntwo");
      expect(header.dateTimeModified!.isAfter(before), isTrue);
    });

    test('and an entry that is gone is left alone', () async {
      await addLinkToEntryNote(
          db, const CashcavalEntryRef(compositePk: "gone"), "link");
      await addLinkToEntryNote(
          db, const CashcavalEntryRef(transactionPk: "gone"), "link");
      expect(await db.select(db.transactions).get(), hasLength(1));
    });
  });

  test('an error that nothing catches is logged while Debug Logging is off', () async {
    await loadTestSettings({"logging": false});
    captureLogs(() async {
      print("an ordinary line");
      throw "invented uncaught error";
    });
    await pumpEventQueue();
    expect(logService.getLogs().first, contains("invented uncaught error"));
    expect(logService.exportLogs(), isNot(contains("an ordinary line")));
  });
}
