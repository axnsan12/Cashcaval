import 'package:budget/database/externalEnums.dart';
import 'package:budget/database/tables.dart' show ExternalImport, FinanceDatabase;
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/storageConnection.dart' show storageConnection;
import 'package:intl/intl.dart';

// Statement files in the user's storage (docs/features/external-accounts.md §5.4, "Keeping statement
// files"): Statements › <external account name>, in the folder of the provider.

const String statementsFolderName = "Statements";

// Returns the extension of a picked file, lowercased and with its dot, or "" when it has none.
String fileExtensionOf(String fileName) {
  int dot = fileName.lastIndexOf(".");
  if (dot <= 0 || dot == fileName.length - 1) return "";
  return fileName.substring(dot).toLowerCase();
}

// The extension of the file an import read, for a statement source's badge.
String? statementExtensionOf(ExternalImport? import) {
  String name = (import?.fileName ?? "").toLowerCase();
  int dot = name.lastIndexOf(".");
  return dot < 0 ? null : name.substring(dot);
}

// Returns the extension of an account's last statement, for the badges of its transactions.
Future<String?> lastStatementExtension(FinanceDatabase db, String accountPk) async => statementExtensionOf(
    await db.externalAccountsDao.lastImportOfKind(accountPk, ExternalSourceKind.statement));

// The path of a statement file: "Statements/<account>/<period end> <account> statement<extension>".
String statementPath({required DateTime periodEnd, required String accountName, required String extension}) => [
  statementsFolderName,
  safeFileName(accountName),
  safeFileName("${DateFormat("yyyy-MM-dd").format(periodEnd)} ${accountName.trim()} statement$extension"),
].join("/");

// The copy to keep that is selected when a source asks for the first time. Without a storage, the file has nowhere to go.
ExternalKeptCopy get suggestedKeptCopy =>
    storageConnection == null ? ExternalKeptCopy.none : ExternalKeptCopy.original;

// Reads the "keep files" setting from a statement source's config. The original file is the
// default.
ExternalKeptCopy keptCopyOf(Map<String, dynamic> config) {
  Object? value = config["keepFiles"];
  for (ExternalKeptCopy copy in ExternalKeptCopy.values) {
    if (copy.name == value) return copy;
  }
  return ExternalKeptCopy.original;
}
