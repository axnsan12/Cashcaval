import 'package:budget/database/tables.dart';
import 'package:budget/struct/repeatDay.dart';
import 'package:collection/collection.dart' show ListExtensions;
import 'package:drift/drift.dart';

// A foreign key of a synced table that points at a row of another synced table, which comes earlier in the registry. A
// child row goes with its parent when the parent was deleted at or after the child's last change.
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
  // Whether the choice of the older version of a row still means something on the newer one.
  final bool Function(Map<String, dynamic> newer, Map<String, dynamic> older) appliesTo;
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
    this.choices = const [],
    this.isDerived = false,
  });
  final String name;
  final String primaryKey;
  final int deleteLogType;
  // The log type of Cashew's tables, whose changes `processSyncLogs` applies by hand. Tables without one
  // sync through the generic path below.
  final UpdateLogType? updateLogType;
  final List<SyncParent> parents;
  final List<SyncChoice> choices;
  // Whether the app works out its rows by itself, from rows of other tables or while it asks a bank. Whatever the user
  // changes or imports writes a row of another table too. These rows go along with the next sync and never start one.
  final bool isDerived;

  bool get isGeneric => updateLogType == null;
}

// The day of the month that a repeat falls on. The add page and the next occurrence store a value for
// every monthly or yearly repeat, so a null that is newer than a chosen day comes from a version without
// the column. A repeat that follows its date needs no keeping, because null reads the same.
final SyncChoice _repeatDayChoice = SyncChoice(
  const ["repeat_day"],
  alsoReads: const ["type", "reoccurrence"],
  isMade: (row) => row["repeat_day"] != null && row["repeat_day"] != followsDate,
  appliesTo: (newer, _) {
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
  appliesTo: (newer, _) => newer["category_fk"] == null,
);

// The words of a receipt's note that are turned off. A version with the column stores a list, also an empty one, so null
// comes from an older version, which doesn't say that a word counts again. Words that are gone from the note are
// forgotten by tidyLabels, which runs after every merge.
final SyncChoice _dismissedWordsChoice = SyncChoice(
  const ["dismissed_hashtags"],
  isMade: (row) => (row["dismissed_hashtags"] ?? "[]") != "[]",
  appliesTo: (newer, _) => newer["dismissed_hashtags"] == null,
);

// The original amount of a transaction in another currency. The app writes the amount and its rate together, and
// takes both off together, so a newer row that still has the user's rate in the original currency comes from a
// version without the columns. repairTransactionCurrencies, which runs after every merge, brings them in line
// with an amount that such a version changed.
final SyncChoice _originalAmountChoice = SyncChoice(
  const ["original_amount", "original_currency", "amount_source"],
  alsoReads: const ["exchange_rate", "exchange_rate_currency", "exchange_rate_origin"],
  isMade: (row) => row["original_amount"] != null,
  appliesTo: (newer, older) =>
      newer["original_amount"] == null &&
      newer["exchange_rate"] != null &&
      newer["exchange_rate_currency"] == older["original_currency"] &&
      newer["exchange_rate_origin"] == FixedRateOrigin.user.index,
);

// The other half of a payment and the refund that cancels it out (docs/features/cancelled-pairs.md §4). A
// version with the column stores "" in a decision without one, so null comes from an older version. That one
// also writes decisions again on its own, as when it merges two external transactions, and never knew of the
// pair. A link that the user made there is a decision of its own and ends the pair.
final SyncChoice _pairChoice = SyncChoice(
  const ["kind", "paired_external_fk"],
  isMade: (row) => (row["paired_external_fk"] ?? "") != "",
  appliesTo: (newer, _) =>
      newer["paired_external_fk"] == null &&
      (newer["kind"] == ExternalDecisionKind.ignored.index ||
          newer["kind"] == ExternalDecisionKind.rejected.index),
);

// The link to a whole composite. Taking it off writes linkTakenOff, so a null that is newer than a link comes
// from a version without the column.
final SyncChoice _wholeLinkChoice = SyncChoice(
  const ["linked_composite_fk", "link_type"],
  alsoReads: const ["linked_transaction_fk"],
  isMade: (row) => (row["linked_composite_fk"] ?? linkTakenOff) != linkTakenOff,
  appliesTo: (newer, _) =>
      newer["linked_composite_fk"] == null && newer["linked_transaction_fk"] == null,
);

// Where a file is. A device that adds a file which another one has uploaded already writes a newer row without a place.
// Only a device that hasn't uploaded the file does so, so the place from the other row stays.
final SyncChoice _filePlaceChoice = SyncChoice(
  const ["provider", "path", "drive_file_id"],
  isMade: (row) => row["provider"] != "",
  appliesTo: (newer, _) => newer["provider"] == "",
);

// How often the balance of a shadow account is due to be checked. The app stores a number for every choice, also for the
// default one, so null comes from an older version or from a device where nobody has chosen.
final SyncChoice _checkDaysChoice = SyncChoice(
  const ["check_every_days"],
  isMade: (row) => row["check_every_days"] != null,
  appliesTo: (newer, _) => newer["check_every_days"] == null,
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
    choices: [_repeatDayChoice, _originalAmountChoice, _wholeLinkChoice],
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
  // The files that notes and imports name. The files themselves stay in the storage.
  SyncedTable(
    "named_files",
    "file_pk",
    DeleteLogType.NamedFile.index,
    choices: [_filePlaceChoice],
  ),
  // The headers of composite transactions. Their items are transaction rows; repairComposites runs
  // after each merge and fixes items that another device changed alone.
  SyncedTable(
    "composite_transactions",
    "composite_pk",
    DeleteLogType.CompositeTransaction.index,
    choices: [_compositeCategoryChoice, _dismissedWordsChoice],
  ),
  // External accounts. Unlinking an account or removing a source writes one delete log; the rows below
  // go with it through their parents.
  SyncedTable(
    "external_accounts",
    "external_account_pk",
    DeleteLogType.ExternalAccount.index,
    choices: [_checkDaysChoice],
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
    isDerived: true,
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
    isDerived: true,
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
    isDerived: true,
  ),
  SyncedTable(
    "external_match_decisions",
    "external_transaction_fk",
    DeleteLogType.ExternalMatchDecision.index,
    parents: [_externalAccountParent, _externalTransactionParent],
    choices: [_pairChoice],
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

// How many rows a merge hands to the database at once. The app can't draw a frame while it puts a batch together, so
// a large merge writes many small ones.
const int rowsPerBatch = 500;

// Inserts rows as they are into `table`. A row whose primary key exists already replaces the local row,
// or is skipped when `replace` is false. The rows come from another database of the same schema, so
// their values are already in storage form. They all have the same columns.
Future<void> insertRawRows(
  DatabaseConnectionUser db,
  String table,
  List<Map<String, dynamic>> rows, {
  bool replace = true,
}) async {
  if (rows.isEmpty) return;
  List<String> columns = rows.first.keys.toList();
  String sql =
      (replace ? 'INSERT OR REPLACE INTO ' : 'INSERT OR IGNORE INTO ') +
      _quoted(table) +
      ' (' +
      columns.map(_quoted).join(", ") +
      ') VALUES (' +
      List.filled(columns.length, "?").join(", ") +
      ')';
  for (List<Map<String, dynamic>> part in rows.slices(rowsPerBatch)) {
    await db.batch((batch) {
      for (Map<String, dynamic> row in part) {
        batch.customStatement(sql, [for (String column in columns) row[column]]);
      }
    });
  }
}

// Deletes rows of a generic table.
Future<void> deleteGenericRows(
  DatabaseConnectionUser db,
  SyncedTable table,
  List<String> primaryKeys,
) async {
  if (primaryKeys.isEmpty) return;
  await db.batch((batch) {
    for (String primaryKey in primaryKeys) {
      batch.customStatement(
        'DELETE FROM ${_quoted(table.name)} WHERE ${_quoted(table.primaryKey)} = ?',
        [primaryKey],
      );
    }
  });
}
