import 'dart:io';
import 'dart:typed_data';

import 'package:budget/struct/cloudBackups.dart';
import 'package:budget/struct/driveFolders.dart';
import 'package:budget/struct/googleAuthClient.dart';
import 'package:budget/struct/storage/driveFileStorage.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/storageCopy.dart';
import 'package:budget/struct/storage/storageErrorText.dart';
import 'package:budget/struct/tidyLabels.dart' show OldNotesUnreadException;
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fakes/fake_drive_files.dart';
import 'fakes/fake_file_storage.dart';
import 'fakes/fake_google_server.dart';
import 'fakes/fake_google_sign_in.dart';
import 'helpers/widget_harness.dart';

// The client that sends Google an access token that still holds. Accounts and files are invented.
void main() {
  late FakeGoogleSignIn google;
  late GoogleSignInPlatform platform;
  late FakeDriveFiles files;
  late FakeGoogleServer server;

  setUpAll(TestWidgetsFlutterBinding.ensureInitialized);

  setUp(() async {
    platform = GoogleSignInPlatform.instance;
    GoogleSignInPlatform.instance = google = FakeGoogleSignIn()..granted = {...googleBaseScopes};
    await loadTestSettings({"hasSignedIn": true, "currentUserEmail": "mira@example.com"});
    await initializeGoogleSignIn();
    googleUser = GoogleUser.fromStoredAccount();
    googleScopes = [...googleBaseScopes];
    files = FakeDriveFiles();
    server = FakeGoogleServer(files, token: () => google.token);
  });

  tearDown(() {
    googleUser = null;
    GoogleSignInPlatform.instance = platform;
  });

  Future<drive.DriveApi> api({Duration reuseTokenFor = const Duration(minutes: 1)}) async =>
      drive.DriveApi(await GoogleAuthClient.open(client: server.client, reuseTokenFor: reuseTokenFor));

  test('a token that has run out is replaced before Google sees it', () async {
    drive.DriveApi drives = await api(reuseTokenFor: Duration.zero);
    await drives.files.list(q: "trashed = false");
    google.replaceToken();
    await drives.files.list(q: "trashed = false");
    expect((server.answered, server.refused, google.clearedTokens), (2, 0, 0));
  });

  test('one that is a few seconds old is used again', () async {
    drive.DriveApi drives = await api();
    for (int i = 0; i < 5; i++) {
      await drives.files.list(q: "trashed = false");
    }
    expect((server.answered, google.tokenRequests), (5, 1));
  });

  test('a request that Google refuses runs once more with a new token', () async {
    drive.DriveApi drives = await api();
    google.replaceToken();
    await drives.files.list(q: "trashed = false");
    expect((server.answered, server.refused, google.clearedTokens, google.prompts), (1, 1, 1, 0));
  });

  test('a small body is sent again as it was, and a file is not', () async {
    List<(String, int)> sent = [];
    http.Client client = await GoogleAuthClient.open(client: MockClient((request) async {
      sent.add((request.headers["Authorization"]!, request.bodyBytes.length));
      return http.Response("{}", request.headers["Authorization"] == "Bearer ${google.token}" ? 200 : 401);
    }));
    Uri url = Uri.parse("https://www.googleapis.com/drive/v3/files");
    google.replaceToken();
    expect((await client.post(url, body: '{"name": "Backups"}')).statusCode, 200);
    expect(sent, [("Bearer token", 19), ("Bearer token1", 19)]);
    sent.clear();
    google.replaceToken();
    expect((await client.post(url, body: Uint8List(100000))).statusCode, 401);
    expect(sent, hasLength(1));
  });

  test('the refusal reaches the caller when Google wants the user, and says what to do', () async {
    drive.DriveApi drives = await api();
    google
      ..replaceToken()
      ..granted = {};
    Object? error;
    try {
      await drives.files.list(q: "trashed = false");
    } catch (e) {
      error = StorageCopyException(e, whileReading: true);
    }
    expect((server.refused, google.prompts), (1, 0));
    expect(needsGoogleSignIn(error!), isTrue);
    expect(needsGoogleSignIn(GoogleGrantMissing()), isTrue);
  });

  test('a copy of the backups goes on when the token runs out on the way', () async {
    drive.File folder(String name, List<String> parents) =>
        drive.File(name: name, mimeType: driveFolderMimeType, parents: parents);
    String root = files.add(folder(cashcavalDriveFolderName, []));
    String backups = files.add(folder("Backups", [root]));
    for (int day in [20, 21, 22]) {
      String id = files.addContent("cashcaval-2026-12-$day-090000-Pixel-v1016.sqlite", Uint8List.fromList([day]));
      files.files[id]!.$1.parents = [backups];
    }
    FakeFileStorage next = FakeFileStorage();
    CloudBackups old = CloudBackups(DriveFileStorage(DriveApiFiles(await api())));
    StorageCopy copy = StorageCopy(await backupsToCopy(await old.list(), next));
    expect(copy.count, 3);
    int listed = server.answered;
    // While the user reads the question, and between two files.
    server.before[listed] = server.before[listed + 2] = google.replaceToken;
    expect(await copy.run(shouldStop: () => false, onProgress: () {}), isTrue);
    expect(next.files.values, [[22], [21], [20]]);
    expect(server.refused, 2);
  });

  test('errors of a storage have words for the user', () async {
    String text(int status) => storageErrorText(drive.DetailedApiRequestError(status, "Request had invalid credentials."));

    // Without translations, a text is its key.
    expect(text(401), "sign-in-again");
    expect(text(403), "storage-denied · 403");
    expect(text(404), "storage-missing · 404");
    expect(text(503), "storage-failed · 503");
    expect(storageErrorText(const SocketException("Failed host lookup: 'www.googleapis.com'")), "storage-unreachable");
    expect(storageErrorText(const StorageCopyException(StorageException(StorageProblem.full, status: 507), whileReading: false)),
        "storage-full · 507");
    expect(storageErrorText(DriveFileAccessMissing()), "cloud-backup-needs-drive-access");
    expect(storageErrorText(OldNotesUnreadException()), "old-notes-unread");
  });
}
