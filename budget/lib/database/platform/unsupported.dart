// unsupported.dart
import 'dart:io';
import 'dart:typed_data';
import 'package:budget/database/tables.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;

Future<FinanceDatabase> constructDb(String dbName,
        {Uint8List? initialDataWeb}) =>
    throw UnimplementedError();

Future<Uint8List> readDatabaseSnapshot(
        {void Function(CommonDatabase snapshot)? transform}) =>
    throw UnimplementedError();

Future<void> writeDatabaseSnapshot(File target) => throw UnimplementedError();

Future overwriteDefaultDB(Uint8List dataStore,
        {required Future<void> Function() closeDatabase}) =>
    throw UnimplementedError();

Future<void> closeDefaultDB() => throw UnimplementedError();

Future deleteDefaultDB() => throw UnimplementedError();

Future<bool> canReadInBackground(FinanceDatabase db) => throw UnimplementedError();
