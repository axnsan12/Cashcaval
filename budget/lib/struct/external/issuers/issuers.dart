import 'package:budget/struct/external/issuers/btDirect.dart';
import 'package:budget/struct/external/issuers/issuerParser.dart';
import 'package:budget/struct/external/issuers/uniCredit.dart';
import 'package:budget/struct/external/pdfText.dart';

export 'package:budget/struct/external/issuers/issuerParser.dart';

// The built-in parsers for PDF statements, tried in this order.
const List<StatementIssuerParser> statementIssuerParsers = [
  BtDirectStatementParser(),
  UniCreditStatementParser(),
];

// Returns the parser whose layout `text` has, or null for a layout no built-in parser knows.
StatementIssuerParser? issuerParserFor(
  PdfStatementText text, {
  List<StatementIssuerParser> parsers = statementIssuerParsers,
}) {
  for (StatementIssuerParser parser in parsers) {
    if (parser.recognises(text)) return parser;
  }
  return null;
}
