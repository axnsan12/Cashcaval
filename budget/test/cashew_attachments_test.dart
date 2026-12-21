import 'package:budget/struct/cashewAttachments.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const String a = "1AbCdEfGhIjKlMnOpQrStUvWxYz012345";
  const String b = "1ZyXwVuTsRqPoNmLkJiHgFeDcBa543210";

  test('finds the Drive file ids in notes, each once, and ignores other links', () {
    List<String> ids = driveFileIdsInNotes([
      "Dinner\nhttps://drive.google.com/file/d/$a/view?usp=drivesdk",
      "Receipt https://drive.google.com/open?id=$b and https://example.com/d/$a",
      "Again https://drive.google.com/file/d/$a/view?usp=drivesdk",
      null,
      "No link here",
    ]);
    expect(ids, [a, b]);
  });

  test('reads the id from Drive links of both forms', () {
    expect(
      driveFileIdOf("https://drive.google.com/file/d/$a/view?usp=drivesdk"),
      a,
    );
    expect(driveFileIdOf("https://drive.google.com/open?id=$b"), b);
    expect(driveFileIdOf("https://drive.google.com/drive/my-drive"), isNull);
  });

  test(
    'lists the files Cashcaval cannot read and lets other errors through',
    () async {
      expect(await unreadableDriveFiles([a, b], (id) async => id == a), [b]);
      expect(
        unreadableDriveFiles([a], (id) async => throw "offline"),
        throwsA("offline"),
      );
    },
  );

  test('splits long lists of ids into picker batches', () {
    List<String> ids = [for (int i = 0; i < 120; i++) "id$i"];
    List<List<String>> batches = drivePickerBatches(ids);
    expect(batches.map((batch) => batch.length), [50, 50, 20]);
    expect(batches.expand((batch) => batch), ids);
  });
}
