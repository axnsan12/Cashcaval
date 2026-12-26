import 'package:budget/database/tables.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:drift/drift.dart';

// A foreign key of a synced table that points at a row of another synced table. A child row counts as
// deleted when its parent has a delete log at least as new as the child.
class SyncParent {
  const SyncParent(this.deleteLogType, this.foreignKey);
  // The delete_logs type of the parent table.
  final int deleteLogType;
  final String foreignKey;
}

// Columns that a later schema version added, and that hold a user's choice. Null means that the version
// which wrote the row did not know them, and never that the user removed the choice. When one version
// of a row holds a choice and the newer one holds null, the merge keeps the choice.
class SyncChoice {
  const SyncChoice(
    this.columns, {
    this.alsoReads = const [],
    required this.isMade,
    required this.appliesTo,
  });
  final List<String> columns;
  // The other columns that appliesTo looks at.
  final List<String> alsoReads;
  // Whether a row holds a choice.
  final bool Function(Map<String, dynamic> row) isMade;
  // Whether a choice still means something on the newer version of its row.
  final bool Function(Map<String, dynamic> newer) appliesTo;
}

// A table that syncs: its primary key column, the delete_logs type of its deletions and its parents.
// Every synced table has a `date_time_modified` column.
class SyncedTable {
  const SyncedTable(
    this.name,
    this.primaryKey,
    this.deleteLogType, {
    this.updateLogType,
    this.parents = const [],
    this.choice,
  });
  final String name;
  final String primaryKey;
  final int deleteLogType;
  // The log type of Cashew's tables, whose changes `processSyncLogs` applies by hand. Tables without one
  // sync through the generic path below.
  final UpdateLogType? updateLogType;
  final List<SyncParent> parents;
  final SyncChoice? choice;

  bool get isGeneric => updateLogType == null;
}

// The day of the month that a repeat falls on. The add page and the next occurrence store a value for
// every monthly or yearly repeat, so a null that is newer than a chosen day comes from a version without
// the column. A repeat that follows its date needs no keeping, because null reads the same.
final SyncChoice _repeatDayChoice = SyncChoice(
  const ["repeat_day"],
  alsoReads: const ["type", "reoccurrence"],
  isMade: (row) => row["repeat_day"] != null && row["repeat_day"] != followsDate,
  appliesTo: (newer) {
    int? type = newer["type"] as int?;
    int? reoccurrence = newer["reoccurrence"] as int?;
    return newer["repeat_day"] == null &&
        type != null &&
        repeatsOnSchedule(TransactionSpecialType.values[type]) &&
        reoccurrence != null &&
        usesRepeatDay(BudgetReoccurence.values[reoccurrence]);
  },
);

// The category chosen for a composite as a whole. The app never takes one off to follow the items again,
// so a null that is newer than a choice comes from a version without the column, or from a device where
// the category was deleted. In that case repairComposites, which runs after every merge, takes the
// category off again.
final SyncChoice _compositeCategoryChoice = SyncChoice(
  const ["category_fk", "sub_category_fk"],
  isMade: (row) => row["category_fk"] != null,
  appliesTo: (newer) => newer["category_fk"] == null,
);

final List<SyncedTable> syncedTables = [
  SyncedTable(
    "wallets",
    "wallet_pk",
    DeleteLogType.TransactionWallet.index,
    updateLogType: UpdateLogType.TransactionWallet,
  ),
  SyncedTable(
    "categories",
    "category_pk",
    DeleteLogType.TransactionCategory.index,
    updateLogType: UpdateLogType.TransactionCategory,
  ),
  SyncedTable(
    "budgets",
    "budget_pk",
    DeleteLogType.Budget.index,
    updateLogType: UpdateLogType.Budget,
  ),
  SyncedTable(
    "category_budget_limits",
    "category_limit_pk",
    DeleteLogType.CategoryBudgetLimit.index,
    updateLogType: UpdateLogType.CategoryBudgetLimit,
  ),
  // The values of budgets in past and planned periods. Two devices that change a budget in the same period
  // write the same key.
  SyncedTable(
    "budget_spans",
    "budget_span_pk",
    DeleteLogType.BudgetSpan.index,
    parents: [SyncParent(DeleteLogType.Budget.index, "budget_fk")],
  ),
  SyncedTable(
    "transactions",
    "transaction_pk",
    DeleteLogType.Transaction.index,
    updateLogType: UpdateLogType.Transaction,
    choice: _repeatDayChoice,
  ),
  SyncedTable(
    "associated_titles",
    "associated_title_pk",
    DeleteLogType.TransactionAssociatedTitle.index,
    updateLogType: UpdateLogType.TransactionAssociatedTitle,
  ),
  SyncedTable(
    "objectives",
    "objective_pk",
    DeleteLogType.Objective.index,
    updateLogType: UpdateLogType.Objective,
  ),
  SyncedTable(
    "tags",
    "tag_pk",
    DeleteLogType.Tag.index,
    updateLogType: UpdateLogType.Tag,
  ),
  // People sync like tags, through the generic path. A person's links travel with the transaction row.
  SyncedTable(
    "people",
    "person_pk",
    DeleteLogType.Person.index,
  ),
  SyncedTable(
    "custom_currencies",
    "currency_code",
    DeleteLogType.CustomCurrency.index,
  ),
  SyncedTable(
    "custom_rates",
    "custom_rate_pk",
    DeleteLogType.CustomRate.index,
  ),
  SyncedTable(
    "pinned_transactions",
    "transaction_pk",
    DeleteLogType.PinnedTransaction.index,
    parents: [SyncParent(DeleteLogType.Transaction.index, "transaction_pk")],
  ),
  SyncedTable(
    "scanner_templates",
    "scanner_template_pk",
    DeleteLogType.ScannerTemplate.index,
  ),
  // The headers of composite transactions. Their items are transaction rows; repairComposites runs
  // after each merge and fixes items that another device changed alone.
  SyncedTable(
    "composite_transactions",
    "composite_pk",
    DeleteLogType.CompositeTransaction.index,
    choice: _compositeCategoryChoice,
  ),
  // External accounts. Unlinking an account or removing a source writes one delete log; the rows below
  // go with it through their parents.
  SyncedTable(
    "external_accounts",
    "external_account_pk",
    DeleteLogType.ExternalAccount.index,
  ),
  SyncedTable(
    "external_sources",
    "external_source_pk",
    DeleteLogType.ExternalSource.index,
    parents: [_externalAccountParent],
  ),
  SyncedTable(
    "external_source_states",
    "external_source_fk",
    DeleteLogType.ExternalSourceState.index,
    parents: [_externalSourceParent],
  ),
  SyncedTable(
    "external_imports",
    "external_import_pk",
    DeleteLogType.ExternalImport.index,
    parents: [_externalAccountParent, _externalSourceParent],
  ),
  SyncedTable(
    "external_transactions",
    "external_transaction_pk",
    DeleteLogType.ExternalTransaction.index,
    parents: [_externalAccountParent],
  ),
  SyncedTable(
    "external_source_rows",
    "external_source_row_pk",
    DeleteLogType.ExternalSourceRow.index,
    parents: [_externalAccountParent, _externalSourceParent],
  ),
  SyncedTable(
    "external_matches",
    "external_transaction_fk",
    DeleteLogType.ExternalMatch.index,
    parents: [_externalAccountParent, _externalTransactionParent],
  ),
  SyncedTable(
    "external_match_decisions",
    "external_transaction_fk",
    DeleteLogType.ExternalMatchDecision.index,
    parents: [_externalAccountParent, _externalTransactionParent],
  ),
  SyncedTable(
    "external_balances",
    "external_balance_pk",
    DeleteLogType.ExternalBalance.index,
    parents: [_externalAccountParent, _externalSourceParent],
  ),
  SyncedTable(
    "external_balance_offsets",
    "external_balance_offset_pk",
    DeleteLogType.ExternalBalanceOffset.index,
    parents: [_externalAccountParent],
  ),
  SyncedTable(
    "external_parse_templates",
    "external_parse_template_pk",
    DeleteLogType.ExternalParseTemplate.index,
  ),
  SyncedTable(
    "merchant_rename_rules",
    "merchant_rename_rule_pk",
    DeleteLogType.MerchantRenameRule.index,
  ),
];

final SyncParent _externalAccountParent =
    SyncParent(DeleteLogType.ExternalAccount.index, "external_account_fk");
final SyncParent _externalSourceParent =
    SyncParent(DeleteLogType.ExternalSource.index, "external_source_fk");
final SyncParent _externalTransactionParent =
    SyncParent(DeleteLogType.ExternalTransaction.index, "external_transaction_fk");

String _quoted(String identifier) =>
    '"' + identifier.replaceAll('"', '""') + '"';

// Inserts rows as they are into `table`. A row whose primary key exists already replaces the local row,
// or is skipped when `replace` is false. The rows come from another database of the same schema, so
// their values are already in storage form.
Future<void> insertRawRows(
  DatabaseConnectionUser db,
  String table,
  List<Map<String, dynamic>> rows, {
  bool replace = true,
}) async {
  for (Map<String, dynamic> row in rows) {
    List<String> columns = row.keys.toList();
    await db.customStatement(
      (replace ? 'INSERT OR REPLACE INTO ' : 'INSERT OR IGNORE INTO ') +
          _quoted(table) +
          ' (' +
          columns.map(_quoted).join(", ") +
          ') VALUES (' +
          List.filled(columns.length, "?").join(", ") +
          ')',
      [for (String column in columns) row[column]],
    );
  }
}

// Deletes a row of a generic table.
Future<void> deleteGenericRow(
  DatabaseConnectionUser db,
  SyncedTable table,
  String primaryKey,
) => db.customUpdate(
  'DELETE FROM ${_quoted(table.name)} WHERE ${_quoted(table.primaryKey)} = ?',
  variables: [Variable(primaryKey)],
  updateKind: UpdateKind.delete,
);

// Deletes, without logs of their own, the rows whose parent has a deletion at least as new as them.
// Runs after a merge has copied the other device's delete logs and versions. Returns the names of the tables that
// lost rows. A row counts with its version or its modification time, whichever is newer, as in the merge.
Future<Set<String>> deleteChildrenOfDeletedParents(
  DatabaseConnectionUser db,
  List<SyncedTable> tables,
) async {
  Map<int, String> tableByDeleteLogType = {
    for (SyncedTable table in [...syncedTables, ...tables]) table.deleteLogType: table.name,
  };
  Set<String> changed = {};
  for (SyncedTable table in tables) {
    String child = _quoted(table.name);
    String modified = 'COALESCE($child.date_time_modified, 0) * 1000';
    String childVersion =
        'MAX($modified, COALESCE((SELECT v.changed_at FROM row_versions v WHERE v.synced_table = ? '
        'AND v.row_pk = $child.${_quoted(table.primaryKey)} AND v.deleted = 0), $modified))';
    for (SyncParent parent in table.parents) {
      String parentPk = '$child.${_quoted(parent.foreignKey)}';
      int deleted = await db.customUpdate(
        'DELETE FROM $child WHERE EXISTS (SELECT 1 FROM row_versions p WHERE p.synced_table = ? '
        'AND p.row_pk = $parentPk AND p.deleted = 1 AND p.changed_at >= $childVersion) '
        'OR EXISTS (SELECT 1 FROM delete_logs d WHERE d.type = ? AND d.entry_pk = $parentPk '
        'AND d.date_time_modified * 1000 >= $childVersion)',
        variables: [
          Variable(tableByDeleteLogType[parent.deleteLogType] ?? ""),
          Variable(table.name),
          Variable(parent.deleteLogType),
          Variable(table.name),
        ],
        updateKind: UpdateKind.delete,
      );
      if (deleted > 0) changed.add(table.name);
    }
  }
  return changed;
}
