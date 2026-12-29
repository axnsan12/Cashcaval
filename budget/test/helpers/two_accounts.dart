import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/parsedRow.dart';
import 'package:drift/drift.dart';

import 'matching_fixture.dart';

// A second external account beside the one of a MatchingFixture, for transfers between the two. All data is invented.
class SecondAccount {
  SecondAccount._(this.f, this.account, this._source);

  final MatchingFixture f;
  final ExternalAccount account;
  final ExternalSource _source;

  String get pk => account.externalAccountPk;

  // Links another Cashcaval account of the fixture, "savings" when no other is named.
  static Future<SecondAccount> open(
    MatchingFixture f, {
    String wallet = "savings",
    String currency = "ron",
    String name = "Northbank savings",
    DateTime? matchFrom,
  }) async {
    ExternalAccount account = await f.db.externalAccountsDao.createAccount(
      walletPk: wallet,
      currency: currency,
      name: name,
      kind: ExternalAccountKind.bankAccount,
      matchFrom: matchFrom ?? DateTime(2026, 10, 1),
    );
    ExternalSource source = await f.db.externalAccountsDao
        .sourceOfKind(account.externalAccountPk, ExternalSourceKind.notification, label: "Notifications");
    return SecondAccount._(f, account, source);
  }

  // Adds rows that a notification source of this account saw.
  Future<void> notify(List<ParsedRow> rows) => ExternalImporter(f.db)
      .apply(ExternalImportRequest(accountPk: pk, sourcePk: _source.externalSourcePk, rows: rows));

  // Returns the external transaction of this account with the counterparty.
  Future<ExternalTransaction> external(String counterparty) => (f.db.select(f.db.externalTransactions)
        ..where((x) => x.externalAccountFk.equals(pk) & x.counterparty.equals(counterparty)))
      .getSingle();
}
