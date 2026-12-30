import 'dart:io' show FileSystemException, SocketException;

import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:http/http.dart' as http;
import 'package:sqlite3/common.dart' show SqliteException;

// Describes an error for the log, which a user can export and send to somebody. Leaves out the address of a server and the
// path of a file, because they hold the names of the user's server and bank accounts. Leaves out the values of a failed
// query and the text that could not be read too: they are the user's transactions, notifications or files.
String errorForLog(Object error) => switch (error) {
      // Comes first, because the exceptions of a lost connection are of both kinds.
      SocketException(:var osError) => "SocketException" + (osError == null ? "" : " ${osError.errorCode}"),
      FileSystemException(:var osError) => "FileSystemException" + (osError == null ? "" : " ${osError.errorCode}"),
      http.ClientException(:var message) =>
        "ClientException: " + message.replaceAll(RegExp(r'https?://\S+'), "(address)"),
      SqliteException(:var extendedResultCode, :var message, :var causingStatement) =>
        "SqliteException $extendedResultCode: $message" + (causingStatement == null ? "" : "\n$causingStatement"),
      // An error of the isolate that runs the queries.
      DriftRemoteException(:var remoteCause) => errorForLog(remoteCause),
      FormatException(:var message) => "FormatException: $message",
      _ => error.toString(),
    };
