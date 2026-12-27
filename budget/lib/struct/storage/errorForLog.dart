import 'dart:io' show FileSystemException, SocketException;

import 'package:http/http.dart' as http;

// Describes an error for the log, which a user can export and send to somebody. Leaves out the address of a server and the
// path of a file, because they hold the names of the user's server and bank accounts.
String errorForLog(Object error) => switch (error) {
      // Comes first, because the exceptions of a lost connection are of both kinds.
      SocketException(:var osError) => "SocketException" + (osError == null ? "" : " ${osError.errorCode}"),
      FileSystemException(:var osError) => "FileSystemException" + (osError == null ? "" : " ${osError.errorCode}"),
      http.ClientException(:var message) =>
        "ClientException: " + message.replaceAll(RegExp(r'https?://\S+'), "(address)"),
      _ => error.toString(),
    };
