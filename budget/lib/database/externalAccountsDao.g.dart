// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'externalAccountsDao.dart';

// ignore_for_file: type=lint
mixin _$ExternalAccountsDaoMixin on DatabaseAccessor<FinanceDatabase> {
  $WalletsTable get wallets => attachedDatabase.wallets;
  $ExternalAccountsTable get externalAccounts =>
      attachedDatabase.externalAccounts;
  $ExternalSourcesTable get externalSources => attachedDatabase.externalSources;
  $ExternalSourceStatesTable get externalSourceStates =>
      attachedDatabase.externalSourceStates;
  $ExternalImportsTable get externalImports => attachedDatabase.externalImports;
  $ExternalTransactionsTable get externalTransactions =>
      attachedDatabase.externalTransactions;
  $ExternalSourceRowsTable get externalSourceRows =>
      attachedDatabase.externalSourceRows;
  $ExternalMatchesTable get externalMatches => attachedDatabase.externalMatches;
  $ExternalMatchDecisionsTable get externalMatchDecisions =>
      attachedDatabase.externalMatchDecisions;
  $ExternalBalancesTable get externalBalances =>
      attachedDatabase.externalBalances;
  $ExternalBalanceOffsetsTable get externalBalanceOffsets =>
      attachedDatabase.externalBalanceOffsets;
  $ExternalParseTemplatesTable get externalParseTemplates =>
      attachedDatabase.externalParseTemplates;
  $CategoriesTable get categories => attachedDatabase.categories;
  $MerchantRenameRulesTable get merchantRenameRules =>
      attachedDatabase.merchantRenameRules;
  ExternalAccountsDaoManager get managers => ExternalAccountsDaoManager(this);
}

class ExternalAccountsDaoManager {
  final _$ExternalAccountsDaoMixin _db;
  ExternalAccountsDaoManager(this._db);
  $$WalletsTableTableManager get wallets =>
      $$WalletsTableTableManager(_db.attachedDatabase, _db.wallets);
  $$ExternalAccountsTableTableManager get externalAccounts =>
      $$ExternalAccountsTableTableManager(
        _db.attachedDatabase,
        _db.externalAccounts,
      );
  $$ExternalSourcesTableTableManager get externalSources =>
      $$ExternalSourcesTableTableManager(
        _db.attachedDatabase,
        _db.externalSources,
      );
  $$ExternalSourceStatesTableTableManager get externalSourceStates =>
      $$ExternalSourceStatesTableTableManager(
        _db.attachedDatabase,
        _db.externalSourceStates,
      );
  $$ExternalImportsTableTableManager get externalImports =>
      $$ExternalImportsTableTableManager(
        _db.attachedDatabase,
        _db.externalImports,
      );
  $$ExternalTransactionsTableTableManager get externalTransactions =>
      $$ExternalTransactionsTableTableManager(
        _db.attachedDatabase,
        _db.externalTransactions,
      );
  $$ExternalSourceRowsTableTableManager get externalSourceRows =>
      $$ExternalSourceRowsTableTableManager(
        _db.attachedDatabase,
        _db.externalSourceRows,
      );
  $$ExternalMatchesTableTableManager get externalMatches =>
      $$ExternalMatchesTableTableManager(
        _db.attachedDatabase,
        _db.externalMatches,
      );
  $$ExternalMatchDecisionsTableTableManager get externalMatchDecisions =>
      $$ExternalMatchDecisionsTableTableManager(
        _db.attachedDatabase,
        _db.externalMatchDecisions,
      );
  $$ExternalBalancesTableTableManager get externalBalances =>
      $$ExternalBalancesTableTableManager(
        _db.attachedDatabase,
        _db.externalBalances,
      );
  $$ExternalBalanceOffsetsTableTableManager get externalBalanceOffsets =>
      $$ExternalBalanceOffsetsTableTableManager(
        _db.attachedDatabase,
        _db.externalBalanceOffsets,
      );
  $$ExternalParseTemplatesTableTableManager get externalParseTemplates =>
      $$ExternalParseTemplatesTableTableManager(
        _db.attachedDatabase,
        _db.externalParseTemplates,
      );
  $$CategoriesTableTableManager get categories =>
      $$CategoriesTableTableManager(_db.attachedDatabase, _db.categories);
  $$MerchantRenameRulesTableTableManager get merchantRenameRules =>
      $$MerchantRenameRulesTableTableManager(
        _db.attachedDatabase,
        _db.merchantRenameRules,
      );
}
