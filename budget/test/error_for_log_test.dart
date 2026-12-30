import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

// What the log says about an error of a storage. Data is invented.

void main() {
  void expectNoNames(String text) {
    for (String name in ["example", "Cashcaval", "ING", "bill", "192.168"]) {
      expect(text, isNot(contains(name)));
    }
  }

  test('an error in the log names neither the server nor the file', () {
    Uri uri = Uri.parse("https://cloud.example.org/files/Cashcaval/Statements/ING/bill.pdf");
    for (Object error in [
      http.ClientException("Connection closed before full header was received", uri),
      http.ClientException("Redirect loop at $uri", uri),
      SocketException("Failed host lookup: 'cloud.example.org'", osError: const OSError("No address", 7)),
      SocketException("Connection refused", address: InternetAddress("192.168.1.20"), port: 443),
      FileSystemException("Cannot open file", "/cache/open/bill.pdf", const OSError("No space left on device", 28)),
      const StorageException(StorageProblem.unreachable),
    ]) {
      expectNoNames(errorForLog(error));
    }
    expect(errorForLog(http.ClientException("Connection closed", uri)), "ClientException: Connection closed");
    expect(
      errorForLog(const SocketException("Failed host lookup", osError: OSError("No address", 7))),
      "SocketException 7",
    );
  });

  test('an error of a real connection does not either', () async {
    ServerSocket server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    int port = server.port;
    await server.close();
    http.Client client = IOClient(HttpClient());
    addTearDown(client.close);
    try {
      await client.get(Uri.parse("http://127.0.0.1:$port/Cashcaval/Statements/ING/bill.pdf"));
      fail("nothing listens there");
    } on http.ClientException catch (e) {
      expect(e.toString(), contains("ING"));
      expectNoNames(errorForLog(e));
    }
  });

  test('an error of the database or of a file names no values', () async {
    FinanceDatabase db = FinanceDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    try {
      await db.customInsert(
        "INSERT INTO transactions (transaction_pk, name, amount) VALUES (?, ?, ?)",
        variables: [Variable("t1"), Variable("ING bill"), Variable(-12.5)],
      );
      fail("the table needs more values");
    } catch (e) {
      expect(e.toString(), allOf(contains("ING bill"), contains("12.5")));
      expectNoNames(errorForLog(e));
      expect(errorForLog(e), allOf(contains("NOT NULL"), contains("INSERT INTO transactions"), isNot(contains("12.5"))));
    }
    try {
      jsonDecode('{"title": "ING bill", }');
      fail("the text is no JSON");
    } on FormatException catch (e) {
      expect(e.toString(), contains("ING bill"));
      expectNoNames(errorForLog(e));
      expect(errorForLog(e), startsWith("FormatException: "));
    }
  });
}
