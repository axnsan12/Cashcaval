import 'package:intl/intl.dart' show DateFormat;

// The clock of a server, as its answers show it (docs/features/storage.md §5.6).

// The format of RFC 9110, such as "Sat, 26 Dec 2026 14:29:31 GMT".
final DateFormat _httpDate = DateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", "en_US");

DateTime? parseHttpDate(String? text) => _httpDate.tryParse(text ?? "", true);

// Works out how far this device's clock is off from the time in a server's answer. That time holds whole seconds, and
// the server set it somewhere between `sent` and `received`, so the error lies in a range. A range that includes zero
// means a right clock. Otherwise the result is the middle of the range. Returns null when the clock was set back while
// the request ran.
int? clockErrorFrom({
  required DateTime server,
  required DateTime sent,
  required DateTime received,
}) {
  if (received.isBefore(sent)) return null;
  int low = server.millisecondsSinceEpoch - received.millisecondsSinceEpoch;
  int high = server.millisecondsSinceEpoch + 1000 - sent.millisecondsSinceEpoch;
  return low <= 0 && high >= 0 ? 0 : (low + high) ~/ 2;
}

// Does the same with the `Date` header of an answer. Returns null when the header is missing, or when a browser hides it.
int? clockErrorOfAnswer(
  Map<String, String> headers, {
  required DateTime sent,
  required DateTime received,
}) {
  DateTime? server = parseHttpDate(headers["date"]);
  return server == null ? null : clockErrorFrom(server: server, sent: sent, received: received);
}
