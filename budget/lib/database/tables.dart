import 'package:budget/functions.dart';
import 'package:budget/pages/homePage/homePageLineGraph.dart';
import 'package:budget/pages/objectivesListPage.dart';
import 'package:budget/pages/transactionFilters.dart';
import 'package:budget/struct/balanceTransfer.dart' show followingLeg;
import 'package:budget/struct/budgetHistoryStorage.dart' show deleteSpansOfBudget;
import 'package:budget/struct/bulkEdit.dart';
import 'package:budget/struct/calendarGrid.dart';
import 'package:budget/struct/compositeTransactions.dart' show totalsFollowItems;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/database/budgetSpansTable.dart';
import 'package:budget/database/externalAccountsDao.dart';
import 'package:budget/database/externalTables.dart';
import 'package:budget/database/namedFilesTable.dart';
import 'package:budget/database/rowVersions.dart';
import 'package:budget/database/placeholderTransaction.dart';
import 'package:budget/database/searchFunctions.dart';
import 'package:budget/struct/accountMerge.dart';
import 'package:budget/struct/categoryMerge.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart'
    show CashcavalEntryRef, legsFollowItems, receiptNamesOf, totalsFollowItems;
import 'package:budget/struct/depositsCategory.dart' show depositsCategoryPk;
import 'package:budget/struct/purchaseParts.dart' show takeAccountOutOfComposites;
import 'package:budget/struct/syncRegistry.dart' show SyncedTable, rowsPerBatch, syncedTables;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/struct/labelNotes.dart'
    show keepLinksInNotes, linksOfRows, offWordsOfRow, offWordsOfRows;
import 'package:budget/struct/tidyLabels.dart' show markLabelsFromNotesPending;
import 'package:budget/struct/textSearch.dart' show foldForSearch;
import 'package:budget/struct/transactionCurrency.dart';
import 'package:budget/struct/transactionLinks.dart' show isWholeComposite;
import 'package:budget/struct/transactionSort.dart';
import 'package:budget/widgets/periodCyclePicker.dart';
import 'package:budget/widgets/walletEntry.dart';
import 'dart:async';
import 'package:async/async.dart';
import 'package:drift/drift.dart';
export 'platform/shared.dart';
export 'package:budget/database/budgetSpansTable.dart';
export 'package:budget/database/externalTables.dart';
export 'package:budget/database/namedFilesTable.dart';
export 'package:budget/database/externalAccountsDao.dart';
import 'dart:convert';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/external/slateKeys.dart' show firstSlatePrefix;
import 'package:collection/collection.dart' show ListEquality, ListExtensions, MapEquality;
import 'package:flutter/foundation.dart';
import 'schema_versions.dart';
import 'package:budget/database/bankRowSql.dart';
import 'package:budget/database/datedRatesSql.dart';
import 'package:budget/database/transferLinks.dart';
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:budget/pages/activityPage.dart';
import 'package:budget/struct/futureOnDemand.dart';
import 'package:budget/struct/newestOfEach.dart';

import 'package:flutter/material.dart' show RangeValues;
import 'package:easy_localization/easy_localization.dart';
part 'tables.g.dart';

int schemaVersionGlobal = 1020;

// Whether budgets and the Summary count a refund, cashback or reimbursement with the transaction it
// is linked to: on that transaction's date and side ("Count with the Purchase").
bool linkedCountsWithOriginal() => appStateSettings["linkedCountWithOriginal"] != false;

// The newest Cashew schema Cashcaval can import. Cashcaval's own schema versions start at 1000, so a newer
// Cashew file is never taken for a Cashcaval one.
const int newestCashewSchemaVersion = 49;

// The first schema version with people, their links and the dismissed hashtags.
const int peopleSchemaVersion = 1005;

// The first schema version with the values of budgets in their past periods.
const int budgetSpansSchemaVersion = 1011;

// Cashcaval: the schema version from which on a transaction has a tag or a person exactly when its note has the word.
const int labelNotesSchemaVersion = 1018;

// Marks a database file as Cashcaval's. The value spells "CCVL". Cashew's files carry 0. Every open
// writes it, so an imported Cashew file carries it from then on.
const int cashcavalApplicationId = 0x4343564C;

// Returns the schema version of a database file, from user_version in the SQLite header (bytes 60 to 63,
// big-endian).
int databaseFileVersion(Uint8List bytes) =>
    ByteData.sublistView(bytes, 60, 64).getUint32(0);

// Whether the end of a database file is missing, as after an upload that stopped halfway. The header holds the number of
// pages. It is valid only when the two counters next to it match (SQLite file format, §1.3.7).
bool _isCutOff(Uint8List bytes) {
  ByteData header = ByteData.sublistView(bytes, 0, 100);
  int pageSize = header.getUint16(16);
  if (pageSize == 1) pageSize = 65536;
  return header.getUint32(24) == header.getUint32(92) &&
      bytes.length < pageSize * header.getUint32(28);
}

// Returns why a database file cannot be imported, as a message for the user, or null when it can. It
// reads the SQLite header: the magic string and the schema version.
String? databaseFileProblem(Uint8List bytes) {
  const String sqliteMagic = "SQLite format 3\u0000";
  if (bytes.length < 100 ||
      String.fromCharCodes(bytes.sublist(0, 16)) != sqliteMagic) {
    return "import-not-a-database".tr();
  }
  int version = databaseFileVersion(bytes);
  if (version == 0) return "import-not-a-database".tr();
  if (_isCutOff(bytes)) return "backup-incomplete".tr();
  bool isCashewFile = version < 1000;
  if (isCashewFile
      ? version <= newestCashewSchemaVersion
      : version <= schemaVersionGlobal) {
    return null;
  }
  return isCashewFile
      ? "import-newer-cashew".tr(
          args: [version.toString(), newestCashewSchemaVersion.toString()])
      : "import-newer-cashcaval".tr();
}

// Returns whether a database file that databaseFileProblem accepts comes from Cashew. Cashew's schema
// versions are below 1000.
bool isCashewDatabaseFile(Uint8List bytes) =>
    bytes.length >= 100 && databaseFileVersion(bytes) < 1000;


// To update and migrate the database, check the README

// Character Limits
const int NAME_LIMIT = 250;
const int NOTE_LIMIT = 2000;
const int COLOUR_LIMIT = 50;

// Query Constants
const int DEFAULT_LIMIT = 100000;
const int DEFAULT_OFFSET = 0;

enum BudgetReoccurence { custom, daily, weekly, monthly, yearly }

enum TransactionSpecialType {
  upcoming,
  subscription,
  repetitive,
  credit, //lent, withdraw, owed
  debt, //borrowed, deposit, owe
}

enum ObjectiveType {
  goal,
  loan, //income==true ? lent (loan) : borrowed
}

enum SharedOwnerMember {
  owner,
  member,
}

enum ExpenseIncome {
  income,
  expense,
}

enum PaidStatus {
  paid,
  notPaid,
  skipped,
}

// You should explain what each one does to the user in ViewBudgetTransactionFilterInfo
// Implement the default and behavior here: onlyShowIfFollowsFilters
// Also add the default to the onboarding page budget creation: OnBoardingPageBodyState
enum BudgetTransactionFilters {
  addedToOtherBudget,
  sharedToOtherBudget,
  includeIncome, //disabled by default (as set by the function below: isFilterSelectedWithDefaults -> offByDefault)
  includeDebtAndCredit, //disabled by default (as set by the function below:isFilterSelectedWithDefaults ->  offByDefault)
  addedToObjective,
  defaultBudgetTransactionFilters, //if default is in the list, use the default behavior
  includeBalanceCorrection, //disabled by default
}

enum HomePageWidgetDisplay {
  WalletSwitcher,
  WalletList,
  NetWorth,
  AllSpendingSummary, //Income/Expense homescreen
  PieChart,
  // Cashew 6.x values, in Cashew's order so imported pins keep their meaning.
  StackedBarGraph, // The home stacked bar graph
  LineGraph, // The home line graph, when it shows all transactions
}

List<HomePageWidgetDisplay> defaultWalletHomePageWidgetDisplay = [
  HomePageWidgetDisplay.WalletSwitcher,
  HomePageWidgetDisplay.WalletList,
];

bool isFilterSelectedWithDefaults(
    List<BudgetTransactionFilters>? filters, BudgetTransactionFilters filter) {
  if (filters == null) return true;

  List<BudgetTransactionFilters> offByDefault = [
    BudgetTransactionFilters.includeIncome,
    BudgetTransactionFilters.includeDebtAndCredit,
    BudgetTransactionFilters.includeBalanceCorrection,
  ];

  if (filters
      .contains(BudgetTransactionFilters.defaultBudgetTransactionFilters)) {
    if (offByDefault.contains(filter)) {
      return false;
    }
    return true;
  } else {
    return filters.contains(filter);
  }
}

enum ThemeSetting { dark, light }

// Cashcaval: where a cached exchange rate came from. Stored by index in exchange_rates.source. Append
// only.
enum ExchangeRateSource { snapshot, customEndpoint }

// Cashcaval: who fixed a transaction's exchange rate. Stored by index in transactions.exchange_rate_origin.
// Append only.
enum FixedRateOrigin { user, statement }

// Cashcaval: where the account amount of a transaction with an original amount comes from. Stored by index in
// transactions.amount_source; append only.
// - dayRate: the original amount at the rate of its day.
// - userRate: the original amount at a rate that the user typed.
// - userAmount: typed by the user as what the account was charged.
// - bankPending: reported by the bank while the payment is pending.
// - bankBooked: booked by the bank.
enum AccountAmountSource { dayRate, userRate, userAmount, bankPending, bankBooked }

enum MethodAdded {
  email,
  shared,
  csv,
  preview,
  appLink,
}

enum SharedStatus { waiting, shared, error }

class IntListInColumnConverter extends TypeConverter<List<int>, String> {
  const IntListInColumnConverter();
  @override
  List<int> fromSql(String string_from_db) {
    return new List<int>.from(json.decode(string_from_db));
  }

  @override
  String toSql(List<int> ints) {
    return json.encode(ints);
  }
}

class BudgetTransactionFiltersListInColumnConverter
    extends TypeConverter<List<BudgetTransactionFilters>, String> {
  const BudgetTransactionFiltersListInColumnConverter();
  @override
  List<BudgetTransactionFilters> fromSql(String string_from_db) {
    List<int> ints = List<int>.from(json.decode(string_from_db));
    List<BudgetTransactionFilters> filters = ints
        .where((i) => i >= 0 && i < BudgetTransactionFilters.values.length)
        .map((i) => BudgetTransactionFilters.values[i])
        .toList();
    return filters;
  }

  @override
  String toSql(List<BudgetTransactionFilters> filters) {
    List<int> ints = filters.map((filter) => filter.index).toList();
    return json.encode(ints);
  }
}

class HomePageWidgetDisplayListInColumnConverter
    extends TypeConverter<List<HomePageWidgetDisplay>, String> {
  const HomePageWidgetDisplayListInColumnConverter();
  @override
  List<HomePageWidgetDisplay> fromSql(String string_from_db) {
    List<int> ints = List<int>.from(json.decode(string_from_db));
    List<HomePageWidgetDisplay> widgetDisplays = ints
        .where((i) => i >= 0 && i < HomePageWidgetDisplay.values.length)
        .map((i) => HomePageWidgetDisplay.values[i])
        .toList();
    return widgetDisplays;
  }

  @override
  String toSql(List<HomePageWidgetDisplay> filters) {
    List<int> ints = filters.map((filter) => filter.index).toList();
    return json.encode(ints);
  }
}

class StringListInColumnConverter extends TypeConverter<List<String>, String> {
  const StringListInColumnConverter();
  @override
  List<String> fromSql(String string_from_db) {
    List<dynamic> dynamicList = List<dynamic>.from(json.decode(string_from_db));
    List<String> stringList =
        dynamicList.map((dynamic item) => item.toString()).toList();
    return stringList;
  }

  @override
  String toSql(List<String> strings) {
    return json.encode(strings);
  }
}

class DoubleListInColumnConverter extends TypeConverter<List<double>, String> {
  const DoubleListInColumnConverter();
  @override
  List<double> fromSql(String string_from_db) {
    return new List<double>.from(json.decode(string_from_db));
  }

  @override
  String toSql(List<double> doubles) {
    return json.encode(doubles);
  }
}

// Stored by index in delete_logs.type. The order matches Cashew 6.x (schema 47 and later), which
// removed ScannerTemplate and added Tag. The 46 to 47 migration renumbers older delete logs.
// Stored by index. Cashcaval's own types come after Tag, the last of Cashew 6.x.
enum DeleteLogType {
  TransactionWallet,
  TransactionCategory,
  Budget,
  CategoryBudgetLimit,
  Transaction,
  TransactionAssociatedTitle,
  Objective,
  Unused,
  Tag,
  CustomCurrency,
  CustomRate,
  PinnedTransaction,
  ScannerTemplate,
  CompositeTransaction,
  ExternalAccount,
  ExternalSource,
  ExternalSourceState,
  ExternalImport,
  ExternalSourceRow,
  ExternalTransaction,
  ExternalMatch,
  ExternalMatchDecision,
  ExternalBalance,
  ExternalBalanceOffset,
  ExternalParseTemplate,
  MerchantRenameRule,
  Person,
  BudgetSpan,
  NamedFile,
}

// Mirrors DeleteLogType.
enum UpdateLogType {
  TransactionWallet,
  TransactionCategory,
  Budget,
  CategoryBudgetLimit,
  Transaction,
  TransactionAssociatedTitle,
  Objective,
  Unused,
  Tag,
  CustomCurrency,
  CustomRate,
  PinnedTransaction,
  ScannerTemplate,
  CompositeTransaction,
  ExternalAccount,
  ExternalSource,
  ExternalSourceState,
  ExternalImport,
  ExternalSourceRow,
  ExternalTransaction,
  ExternalMatch,
  ExternalMatchDecision,
  ExternalBalance,
  ExternalBalanceOffset,
  ExternalParseTemplate,
  MerchantRenameRule,
  Person,
  BudgetSpan,
  NamedFile,
}

@DataClassName('DeleteLog')
class DeleteLogs extends Table {
  TextColumn get deleteLogPk => text().clientDefault(() => uuid.v4())();
  TextColumn get entryPk => text()();
  IntColumn get type => intEnum<DeleteLogType>()();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now()))();

  @override
  Set<Column> get primaryKey => {deleteLogPk};
}

@DataClassName('TransactionWallet')
class Wallets extends Table {
  TextColumn get walletPk => text().clientDefault(() => uuid.v4())();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get colour => text().withLength(max: COLOUR_LIMIT).nullable()();
  TextColumn get iconName => text().nullable()(); // Money symbol
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  IntColumn get order => integer()();
  TextColumn get currency => text().nullable()();
  TextColumn get currencyFormat => text().nullable()();
  IntColumn get decimals => integer().withDefault(Constant(2))();
  TextColumn get homePageWidgetDisplay => text()
      .nullable()
      .withDefault(const Constant(null))
      .map(const HomePageWidgetDisplayListInColumnConverter())();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get emojiIconName => text().nullable()();

  @override
  Set<Column> get primaryKey => {walletPk};
}

// Cashew 6.x's indexes (schema 49). Exports leave them out, as Cashew's do, and every database creates
// any that are missing when it opens.
@TableIndex(
    name: 'transactions_category_date', columns: {#categoryFk, #dateCreated})
@TableIndex(
    name: 'transactions_subcategory_date',
    columns: {#subCategoryFk, #dateCreated})
@TableIndex(
    name: 'transactions_date_time_modified', columns: {#dateTimeModified})
@TableIndex(name: 'transactions_wallet_date_totals', columns: {
  #walletFk, #dateCreated, #paid, #amount, #categoryFk, #subCategoryFk, #income, #type, #skipPaid, #objectiveFk, #objectiveLoanFk, #sharedReferenceBudgetPk, #transactionPk
})
@TableIndex(name: 'transactions_date_wallet_totals', columns: {
  #dateCreated, #walletFk, #paid, #amount, #categoryFk, #subCategoryFk, #income, #type, #skipPaid, #objectiveFk, #objectiveLoanFk, #sharedReferenceBudgetPk, #transactionPk
})
@TableIndex(name: 'transactions_composite', columns: {#compositeFk})
// Holds linked rows only, so a query for unlinked rows (linked_transaction_fk IS NULL) does not walk
// it, and budget totals keep the date indexes.
@TableIndex.sql(
    'CREATE INDEX transactions_linked ON transactions (linked_transaction_fk) '
    'WHERE linked_transaction_fk IS NOT NULL')
// Holds the rows linked to a whole composite only, like transactions_linked.
@TableIndex.sql(
    'CREATE INDEX transactions_linked_composite ON transactions (linked_composite_fk) '
    'WHERE linked_composite_fk IS NOT NULL')
@DataClassName('Transaction')
class Transactions extends Table {
  TextColumn get transactionPk => text().clientDefault(() => uuid.v4())();
  TextColumn get pairedTransactionFk => text()
      .references(Transactions, #transactionPk)
      .withDefault(const Constant(null))
      .nullable()();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  RealColumn get amount => real()();
  TextColumn get note => text().withLength(max: NOTE_LIMIT)();
  TextColumn get categoryFk => text().references(Categories, #categoryPk)();
  TextColumn get subCategoryFk => text()
      .references(Categories, #categoryPk)
      .withDefault(const Constant(null))
      .nullable()();
  TextColumn get walletFk =>
      text().references(Wallets, #walletPk).withDefault(const Constant("0"))();
  // TextColumn get labelFks =>
  //     text().map(const IntListInColumnConverter()).nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  // DateTimeColumn get dateTimeCreated =>
  //     dateTime().withDefault(Constant(DateTime.now())).nullable()();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  // The original date the transaction was due. When a transaction is paid, the date gets set to the current time
  // This stores the original date it was supposed to be due on.
  DateTimeColumn get originalDateDue =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  BoolColumn get income => boolean().withDefault(const Constant(false))();
  // Subscriptions and Repetitive payments
  IntColumn get periodLength => integer().nullable()();
  IntColumn get reoccurrence => intEnum<BudgetReoccurence>().nullable()();
  DateTimeColumn get endDate => dateTime().nullable()();
  BoolColumn get upcomingTransactionNotification =>
      boolean().withDefault(const Constant(true)).nullable()();
  IntColumn get type => intEnum<TransactionSpecialType>().nullable()();
  // For credit and debts, paid will be true initially, then false when it is received/paid
  // this is the opposite of what is expected - but taht's because we only want it to count for the totals
  // until it is recieved/paid off resulting in a net of 0
  BoolColumn get paid => boolean().withDefault(const Constant(false))();
  // If user sets to paid and then un pays it will not create a new transaction
  BoolColumn get createdAnotherFutureTransaction =>
      boolean().withDefault(const Constant(false)).nullable()();
  BoolColumn get skipPaid => boolean().withDefault(const Constant(false))();
  // methodAdded will be shared if downloaded from shared server
  IntColumn get methodAdded => intEnum<MethodAdded>().nullable()();
  // Attributes to configure sharing of transactions:
  // Note: a transaction has not been published until methodAdded is shared and sharedKey is not null
  TextColumn get transactionOwnerEmail => text().nullable()();
  TextColumn get transactionOriginalOwnerEmail => text().nullable()();
  TextColumn get sharedKey => text().nullable()();
  TextColumn get sharedOldKey => text()
      .nullable()(); // when a transaction removed shared, this will be sharedKey
  IntColumn get sharedStatus => intEnum<SharedStatus>().nullable()();
  DateTimeColumn get sharedDateUpdated => dateTime().nullable()();
  // the budget this transaction belongs to
  TextColumn get sharedReferenceBudgetPk => text().nullable()();
  TextColumn get objectiveFk =>
      text().references(Objectives, #objectivePk).nullable()();
  TextColumn get objectiveLoanFk =>
      text().references(Objectives, #objectivePk).nullable()();
  TextColumn get budgetFksExclude =>
      text().map(const StringListInColumnConverter()).nullable()();
  // Cashcaval: a rate fixed for this transaction: 1 unit of the account's currency equals exchangeRate
  // units of exchangeRateCurrency. Null uses the rate of the day.
  RealColumn get exchangeRate => real().nullable()();
  TextColumn get exchangeRateCurrency => text().nullable()();
  // Cashcaval: who fixed the rate. `user` with no rate means the user chose the rate of the day, and
  // statements leave the row alone. A rate with no origin counts as the user's.
  IntColumn get exchangeRateOrigin => intEnum<FixedRateOrigin>().nullable()();
  // Cashcaval: the composite transaction this row is an item of.
  TextColumn get compositeFk => text()
      .nullable()
      .references(CompositeTransactions, #compositePk)();
  // Cashcaval: the item's position in its composite, from 0.
  IntColumn get compositeOrder => integer().nullable()();
  // Cashcaval: how many units the item holds, such as 2 or 0.512. Null when the item has no quantity.
  RealColumn get quantity => real().nullable()();
  // Cashcaval: the unit of quantity, such as "kg" or "l". Null means pieces.
  TextColumn get quantityUnit => text().withLength(max: 8).nullable()();
  // Cashcaval: the price of one unit in the account's currency. It is unsigned and not rounded, because
  // fuel and loose goods print three decimals; amount stays the signed, rounded value that every
  // total reads.
  RealColumn get unitPrice => real().nullable()();
  // Cashcaval: the main transaction that this one belongs to: the purchase that a refund, cashback or a
  // third party's reimbursement gives money back for, or the transaction that a fee was paid for. A main
  // transaction is never linked itself. `struct/transactionLinks.dart` holds the rules.
  TextColumn get linkedTransactionFk =>
      text().nullable().references(Transactions, #transactionPk)();
  // Cashcaval: how this transaction relates to the one it is linked to. Set exactly when linkedTransactionFk
  // or linkedCompositeFk names one.
  IntColumn get linkType => intEnum<TransactionLinkType>().nullable()();
  // Cashcaval: the day of the month that a monthly or yearly repeat falls on, from 1 to 31, where a
  // shorter month uses its last day. 0 means the day of dateCreated. Null means the same, on a row that
  // does not repeat by the month or that a version without the column wrote. See struct/repeatDay.dart.
  IntColumn get repeatDay => integer().nullable()();
  // Cashcaval: what was paid, signed like amount, in originalCurrency. Null for a transaction in its account's
  // currency. struct/transactionCurrency.dart writes this column and the two below, all three or none.
  RealColumn get originalAmount => real().nullable()();
  // Cashcaval: the currency the payment was made in, a lower-case code as in wallets.currency. Never the
  // account's own.
  TextColumn get originalCurrency => text().nullable()();
  // Cashcaval: where amount comes from while there is an original amount.
  IntColumn get amountSource => intEnum<AccountAmountSource>().nullable()();
  // Cashcaval: the composite that this transaction is linked to as a whole. At most one of
  // linkedTransactionFk and linkedCompositeFk is set. The composite of which this row is an item is in
  // compositeFk. Null means no link, or a row written by a version without this column. Taking the link off
  // writes linkTakenOff instead, so that a merge can tell the two apart (SyncChoice).
  TextColumn get linkedCompositeFk => text()
      .nullable()
      .references(CompositeTransactions, #compositePk)();

  @override
  Set<Column> get primaryKey => {transactionPk};
}

// Cashcaval: how a linked transaction relates to its main one: it gives money back for it, or it is a fee
// that was paid with it. Stored by index in transactions.link_type; append only.
enum TransactionLinkType { refund, cashback, reimbursement, fee }

// Cashcaval: the value of transactions.linked_composite_fk on a row whose link to a whole composite was taken
// off.
const String linkTakenOff = "";

// Cashcaval: the header of a composite transaction, one payment split into items. Each item is a row in
// transactions whose compositeFk names this row. The payment's total is the sum of its items.
@DataClassName('CompositeTransaction')
class CompositeTransactions extends Table {
  TextColumn get compositePk => text().clientDefault(() => uuid.v4())();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get note =>
      text().withLength(max: NOTE_LIMIT).withDefault(const Constant(""))();
  // The amount the items must add up to, signed like transactions.amount. Null when the total
  // follows the items ("Keep Total" off).
  RealColumn get total => real().nullable()();
  IntColumn get source => intEnum<CompositeSource>().nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  // Set in code on every write. It has no table default, because a constant default would hold the
  // time the table was created.
  DateTimeColumn get dateTimeModified => dateTime().nullable()();
  // Schema 1007: the category and subcategory chosen for the whole payment. Null means that nobody
  // chose one, and the payment shows the category that holds most of its items' value. Totals,
  // budgets and filters read the items' categories only.
  TextColumn get categoryFk =>
      text().nullable().references(Categories, #categoryPk)();
  TextColumn get subCategoryFk =>
      text().nullable().references(Categories, #categoryPk)();
  // Schema 1018: the `#words` and `@words` of the note that the user turned off, as a JSON list of their keys with the
  // sigil. Null in a row that a version without the column wrote.
  TextColumn get dismissedHashtags => text().nullable()();

  @override
  Set<Column> get primaryKey => {compositePk};
}

// Cashcaval: how a composite transaction was made. Stored by index in composite_transactions.source;
// append only.
enum CompositeSource { manual, split, receiptScan, external }

@DataClassName('TransactionCategory')
class Categories extends Table {
  TextColumn get categoryPk => text().clientDefault(() => uuid.v4())();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get colour => text().withLength(max: COLOUR_LIMIT).nullable()();
  TextColumn get iconName => text().nullable()();
  TextColumn get emojiIconName => text().nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  IntColumn get order => integer()();
  BoolColumn get income => boolean().withDefault(const Constant(false))();
  IntColumn get methodAdded => intEnum<MethodAdded>().nullable()();
  // If mainCategoryPk is null, it is a main category and can have sub categories
  // If mainCategoryPk is NOT null, it is a subcategory
  TextColumn get mainCategoryPk => text()
      .references(Categories, #categoryPk)
      .withDefault(const Constant(null))
      .nullable()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();

  // Attributes to configure sharing of transactions:
  // sharedKey will have the key referencing the entry in the firebase database, if this is null, it is not shared
  // TextColumn get sharedKey => text().nullable()();
  // IntColumn get sharedOwnerMember => intEnum<SharedOwnerMember>().nullable()();
  // DateTimeColumn get sharedDateUpdated => dateTime().nullable()();
  // TextColumn get sharedMembers =>
  //     text().map(const StringListInColumnConverter()).nullable()();

  @override
  Set<Column> get primaryKey => {categoryPk};
}

@DataClassName('CategoryBudgetLimit')
class CategoryBudgetLimits extends Table {
  TextColumn get categoryLimitPk => text().clientDefault(() => uuid.v4())();
  TextColumn get categoryFk => text().references(Categories, #categoryPk)();
  TextColumn get budgetFk => text().references(Budgets, #budgetPk)();
  RealColumn get amount => real()();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  TextColumn get walletFk =>
      text().references(Wallets, #walletPk).withDefault(const Constant("0"))();

  @override
  Set<Column> get primaryKey => {categoryLimitPk};
}

//If a title is in a smart label, automatically choose this category
// For e.g. for Food category
// smartLabels = ["apple", "pear"]
// Then when user sets title to pineapple, it will set the category to Food. Because "apple" is in "pineapple".
@DataClassName('TransactionAssociatedTitle')
class AssociatedTitles extends Table {
  TextColumn get associatedTitlePk => text().clientDefault(() => uuid.v4())();
  TextColumn get categoryFk => text().references(Categories, #categoryPk)();
  TextColumn get title => text().withLength(max: NAME_LIMIT)();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  IntColumn get order => integer()();
  BoolColumn get isExactMatch => boolean().withDefault(const Constant(false))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {associatedTitlePk};
}

// @DataClassName('TransactionLabel')
// class Labels extends Table {
//   IntColumn get label_pk => integer().autoIncrement()();
//   TextColumn get name => text().withLength(max: NAME_LIMIT)();
//   IntColumn get categoryFk => integer().references(Categories, #categoryPk)();
//   DateTimeColumn get dateCreated =>
//       dateTime().clientDefault(() => new DateTime.now())();
//   DateTimeColumn get dateTimeModified =>
//       dateTime().withDefault(Constant(DateTime.now())).nullable()();
//   IntColumn get order => integer()();
// }

@DataClassName('Budget')
class Budgets extends Table {
  TextColumn get budgetPk => text().clientDefault(() => uuid.v4())();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  RealColumn get amount => real()();
  TextColumn get colour => text()
      .withLength(max: COLOUR_LIMIT)
      .nullable()(); // if null we are using the themes color
  DateTimeColumn get startDate => dateTime()();
  DateTimeColumn get endDate => dateTime()();
  TextColumn get walletFks =>
      text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get categoryFks =>
      text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get categoryFksExclude =>
      text().map(const StringListInColumnConverter()).nullable()();
  // BoolColumn get allCategoryFks => boolean()();
  BoolColumn get income => boolean().withDefault(const Constant(false))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  BoolColumn get addedTransactionsOnly =>
      boolean().withDefault(const Constant(false))();
  IntColumn get periodLength => integer()();
  IntColumn get reoccurrence => intEnum<BudgetReoccurence>().nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  IntColumn get order => integer()();
  TextColumn get walletFk =>
      text().references(Wallets, #walletPk).withDefault(const Constant("0"))();
  TextColumn get budgetTransactionFilters => text()
      .nullable()
      .withDefault(const Constant(null))
      .map(const BudgetTransactionFiltersListInColumnConverter())();
  TextColumn get memberTransactionFilters => text()
      .nullable()
      .withDefault(const Constant(null))
      .map(const StringListInColumnConverter())();
  // Attributes to configure sharing of transactions:
  // sharedKey will have the key referencing the entry in the firebase database, if this is null, it is not shared
  TextColumn get sharedKey => text().nullable()();
  IntColumn get sharedOwnerMember => intEnum<SharedOwnerMember>().nullable()();
  DateTimeColumn get sharedDateUpdated => dateTime().nullable()();
  TextColumn get sharedMembers =>
      text().map(const StringListInColumnConverter()).nullable()();
  TextColumn get sharedAllMembersEver =>
      text().map(const StringListInColumnConverter()).nullable()();
  BoolColumn get isAbsoluteSpendingLimit =>
      boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {budgetPk};
}
// Server entry

@DataClassName('AppSetting')
class AppSettings extends Table {
  // We can keep it as an IntColumn, there will only ever be one entry at id 0
  IntColumn get settingsPk => integer().autoIncrement()();
  TextColumn get settingsJSON =>
      text()(); // This is the JSON stored as a string for shared prefs 'userSettings'
  DateTimeColumn get dateUpdated =>
      dateTime().clientDefault(() => new DateTime.now())();
}

@DataClassName('ScannerTemplate')
class ScannerTemplates extends Table {
  TextColumn get scannerTemplatePk => text().clientDefault(() => uuid.v4())();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  TextColumn get templateName => text().withLength(max: NAME_LIMIT)();
  TextColumn get contains => text().withLength(max: NAME_LIMIT)();
  TextColumn get titleTransactionBefore => text().withLength(max: NAME_LIMIT)();
  TextColumn get titleTransactionAfter => text().withLength(max: NAME_LIMIT)();
  TextColumn get amountTransactionBefore =>
      text().withLength(max: NAME_LIMIT)();
  TextColumn get amountTransactionAfter => text().withLength(max: NAME_LIMIT)();
  TextColumn get defaultCategoryFk =>
      text().references(Categories, #categoryPk)();
  TextColumn get walletFk =>
      text().references(Wallets, #walletPk).withDefault(const Constant("0"))();
  // TODO: if it contains certain keyword ignore these emails
  BoolColumn get ignore => boolean().withDefault(const Constant(false))();
  TextColumn get defaultTitle =>
      text().nullable().withDefault(const Constant(null))();

  @override
  Set<Column> get primaryKey => {scannerTemplatePk};
}

// Tags, added in Cashew 6.x (schema 47/48). The column order follows Cashew's table.
@DataClassName('Tag')
class Tags extends Table {
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();
  IntColumn get order => integer()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get colour => text().withLength(max: COLOUR_LIMIT).nullable()();
  TextColumn get iconName => text().nullable()();
  TextColumn get emojiIconName => text().nullable()();
  TextColumn get tagPk => text().clientDefault(() => uuid.v4())();

  @override
  Set<Column> get primaryKey => {tagPk};
}

// Local-only index: usage counts, deleting a tag and the tag filter read the links by tag.
@TableIndex(name: 'transaction_to_tag_links_tag', columns: {#tagPk, #transactionPk})
@DataClassName('TransactionToTagLink')
class TransactionToTagLinks extends Table {
  TextColumn get transactionPk =>
      text().nullable().references(Transactions, #transactionPk)();
  TextColumn get tagPk => text().nullable().references(Tags, #tagPk)();

  @override
  Set<Column> get primaryKey => {transactionPk, tagPk};
}

// Cashcaval: a person, such as "Dan", tied to transactions with "@dan" in the notes. It has the shape
// of a tag (docs/features/tags-and-people.md §5.1).
@DataClassName('Person')
class People extends Table {
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();
  IntColumn get order => integer()();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get colour => text().withLength(max: COLOUR_LIMIT).nullable()();
  TextColumn get iconName => text().nullable()();
  TextColumn get emojiIconName => text().nullable()();
  TextColumn get personPk => text().clientDefault(() => uuid.v4())();

  @override
  Set<Column> get primaryKey => {personPk};
}

// Local-only index, like the one of the tag links.
@TableIndex(
    name: 'transaction_to_person_links_person',
    columns: {#personPk, #transactionPk})
@DataClassName('TransactionToPersonLink')
class TransactionToPersonLinks extends Table {
  TextColumn get transactionPk =>
      text().nullable().references(Transactions, #transactionPk)();
  TextColumn get personPk => text().nullable().references(People, #personPk)();

  @override
  Set<Column> get primaryKey => {transactionPk, personPk};
}

// The two kinds of `#word` and `@word` in a note. Stored by index.
enum HashtagKind { tag, person }

// Cashcaval: a `#word` or `@word` in a transaction's note that is turned off, so that it is no tag or person while the
// text stays. `token` is the key of the word (labelKey), without the sigil.
@DataClassName('DismissedHashtag')
class TransactionDismissedHashtags extends Table {
  TextColumn get transactionPk =>
      text().references(Transactions, #transactionPk)();
  IntColumn get kind => intEnum<HashtagKind>()();
  TextColumn get token => text().withLength(max: NAME_LIMIT)();

  @override
  Set<Column> get primaryKey => {transactionPk, kind, token};
}

// Cashcaval: a currency the user added on the Exchange Rates page.
@DataClassName('CustomCurrency')
class CustomCurrencies extends Table {
  // Lower-case code, as in wallets.currency.
  TextColumn get currencyCode => text()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified =>
      dateTime().clientDefault(() => DateTime.now()).nullable()();

  @override
  Set<Column> get primaryKey => {currencyCode};
}

// Cashcaval: a custom rate for a currency from `day` on. A null rate removes the custom rate from that
// day.
@DataClassName('CustomRate')
class CustomRates extends Table {
  // "<currency>:<day>", so two devices that set a rate for the same currency on the same day write
  // the same row.
  TextColumn get customRatePk => text()();
  // Lower-case code, as in wallets.currency.
  TextColumn get currencyCode => text()();
  // YYYY-MM-DD.
  TextColumn get day => text().withLength(min: 10, max: 10)();
  RealColumn get unitsPerUsd => real().nullable()();
  DateTimeColumn get dateTimeModified =>
      dateTime().clientDefault(() => DateTime.now()).nullable()();

  @override
  Set<Column> get primaryKey => {customRatePk};
}

// Cashcaval: daily exchange rates, cached from the dated snapshots of the currency API: units of
// `currency` per US dollar on `day`. A local cache: it is in backups, and a device copies rows it
// lacks from the files of other devices in a sync, but no delete or update logs track it.
@DataClassName('DatedExchangeRate')
class ExchangeRates extends Table {
  // Lower-case code, as in wallets.currency.
  TextColumn get currency => text()();
  // The snapshot's date, YYYY-MM-DD.
  TextColumn get day => text().withLength(min: 10, max: 10)();
  RealColumn get unitsPerUsd => real()();
  IntColumn get source => intEnum<ExchangeRateSource>()();

  @override
  Set<Column> get primaryKey => {currency, day};
}

// Cashcaval: a pinned transaction and its place among the pins.
@DataClassName('PinnedTransaction')
class PinnedTransactions extends Table {
  TextColumn get transactionPk =>
      text().references(Transactions, #transactionPk)();
  IntColumn get order => integer()();
  DateTimeColumn get dateTimeModified =>
      dateTime().clientDefault(() => DateTime.now()).nullable()();

  @override
  Set<Column> get primaryKey => {transactionPk};
}

// Objective, savings jars, payment goals, installments, targets etc.
@DataClassName('Objective')
class Objectives extends Table {
  TextColumn get objectivePk => text().clientDefault(() => uuid.v4())();
  IntColumn get type => intEnum<ObjectiveType>().withDefault(Constant(0))();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  RealColumn get amount => real()();
  IntColumn get order => integer()();
  TextColumn get colour => text()
      .withLength(max: COLOUR_LIMIT)
      .nullable()(); // if null we are using the themes color
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => new DateTime.now())();
  DateTimeColumn get endDate => dateTime().nullable()();
  DateTimeColumn get dateTimeModified =>
      dateTime().withDefault(Constant(DateTime.now())).nullable()();
  TextColumn get iconName => text().nullable()();
  TextColumn get emojiIconName => text().nullable()();
  BoolColumn get income => boolean().withDefault(const Constant(false))();
  BoolColumn get pinned => boolean().withDefault(const Constant(true))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get walletFk =>
      text().references(Wallets, #walletPk).withDefault(const Constant("0"))();

  @override
  Set<Column> get primaryKey => {objectivePk};
}

class TransactionWithCategory {
  final TransactionCategory category;
  final Transaction transaction;
  final TransactionWallet? wallet;
  final Budget? budget;
  final Objective? objective;
  final TransactionCategory? subCategory;
  final Objective? objectiveLoan;
  TransactionWithCategory({
    required this.category,
    required this.transaction,
    this.wallet,
    this.budget,
    this.objective,
    this.subCategory,
    required this.objectiveLoan,
  });

  // A list keeps the row of an entry that equals the one before a write.
  @override
  bool operator ==(Object other) =>
      other is TransactionWithCategory &&
      other.transaction == transaction &&
      other.category == category &&
      other.wallet == wallet &&
      other.budget == budget &&
      other.objective == objective &&
      other.subCategory == subCategory &&
      other.objectiveLoan == objectiveLoan;

  @override
  int get hashCode => transaction.transactionPk.hashCode;
}

/// What the totals of a list need of one of its transactions.
typedef TransactionInList = ({
  String pk,
  DateTime date,
  double amount,
  String walletFk,
  String categoryFk,
  bool paid,
  double? originalAmount,
  String? originalCurrency,
  double? exchangeRate,
  String? exchangeRateCurrency,
});

/// Which transactions a list has. Every part that is given narrows it down.
class TransactionListFilter {
  const TransactionListFilter({
    this.start,
    this.end,
    this.search = "",
    this.categoryFks,
    this.categoryFksExclude,
    this.walletFks = const [],
    this.budgetTransactionFilters,
    this.memberTransactionFilters,
    this.member,
    this.onlyShowTransactionsBelongingToBudgetPk,
    this.searchFilters,
    this.budget,
  });

  final DateTime? start;
  final DateTime? end;
  final String search;
  final List<String>? categoryFks;
  final List<String>? categoryFksExclude;
  final List<String> walletFks;
  final List<BudgetTransactionFilters>? budgetTransactionFilters;
  final List<String>? memberTransactionFilters;
  final String? member;
  final String? onlyShowTransactionsBelongingToBudgetPk;
  final SearchFilters? searchFilters;
  final Budget? budget;
}

class TransactionActivityLog {
  final DateTime dateTime;
  final Transaction? transaction;
  final TransactionWithCategory? transactionWithCategory;
  final DeleteLog? deleteLog;

  TransactionActivityLog({
    required this.dateTime,
    required this.transaction,
    this.transactionWithCategory,
    this.deleteLog,
  });
}

class CategoryWithDetails {
  final TransactionCategory category;
  final int? numberTransactions;
  CategoryWithDetails({
    required this.category,
    this.numberTransactions,
  });
}

class WalletWithDetails {
  final TransactionWallet wallet;
  final double? totalSpent;
  final int? numberTransactions;
  WalletWithDetails({
    required this.wallet,
    this.totalSpent,
    this.numberTransactions,
  });
}

// The people and the people of each transaction, the twin of AllTags.
class AllPeople {
  final List<Person> list;
  final Map<String, List<Person>> byTransactionPk;
  AllPeople({required this.list, required this.byTransactionPk});

  List<Person> forTransaction(String transactionPk) =>
      byTransactionPk[transactionPk] ?? const [];

  // The people to offer for selection: the ones not archived, plus the selected ones.
  List<Person> activeWith(Iterable<String> selectedPersonPks) {
    return list
        .where((person) =>
            person.archived == false || selectedPersonPks.contains(person.personPk))
        .toList();
  }
}

class AllTags {
  final List<Tag> list;
  final Map<String, List<Tag>> byTransactionPk;
  AllTags({required this.list, required this.byTransactionPk});

  List<Tag> forTransaction(String transactionPk) =>
      byTransactionPk[transactionPk] ?? const [];

  // The tags to offer for selection: the ones not archived, plus the selected ones.
  List<Tag> activeWith(Iterable<String> selectedTagPks) {
    return list
        .where((tag) => tag.archived == false || selectedTagPks.contains(tag.tagPk))
        .toList();
  }
}

// The items to offer in a picker: the ones not archived, plus archived ones that are already selected,
// so editing an entry keeps showing what it links to.
List<T> activeOrSelected<T>(
  Iterable<T> items, {
  required bool Function(T item) isArchived,
  required bool Function(T item) isSelected,
}) {
  return items.where((item) => !isArchived(item) || isSelected(item)).toList();
}

class AllWallets {
  final List<TransactionWallet> list;
  final Map<String, TransactionWallet> indexedByPk;
  AllWallets({
    required this.list,
    required this.indexedByPk,
    this.showsHidden = false,
  });

  // Whether amounts formatted with these wallets show although private mode hides them.
  final bool showsHidden;

  // The same wallets for amounts that private mode must not hide: a text that is compared, stored or sent, and the
  // amounts of a page that the user has unlocked.
  late final AllWallets unhidden = showsHidden
      ? this
      : AllWallets(list: list, indexedByPk: indexedByPk, showsHidden: true);

  // The wallets to offer for selection: the ones not archived, plus the wallet with selectedWalletPk
  // so that editing an entry in an archived wallet still shows its wallet.
  List<TransactionWallet> activeWith(String? selectedWalletPk) {
    return list
        .where((wallet) =>
            wallet.archived == false || wallet.walletPk == selectedWalletPk)
        .toList();
  }

  bool allContainSameCurrency() {
    if (list.isEmpty) {
      return false;
    }
    final String? firstCurrency = list.first.currency;
    return list.every((wallet) => wallet.currency == firstCurrency);
  }

  bool containsMultipleAccountsWithSameCurrency() {
    if (list.isEmpty) {
      return false;
    }

    final Set<String> uniqueCurrencies = {};

    for (TransactionWallet wallet in list) {
      final String? currency = wallet.currency;

      if (uniqueCurrencies.contains(currency)) {
        return true;
      } else {
        uniqueCurrencies.add(currency!);
      }
    }

    return false;
  }
}

class SelectedWalletPk with ChangeNotifier {
  String selectedWalletPk;
  SelectedWalletPk({required this.selectedWalletPk});
}

class CategoryWithTotal {
  final TransactionCategory category;
  final CategoryBudgetLimit? categoryBudgetLimit;
  final double total;
  final int transactionCount;

  CategoryWithTotal({
    required this.category,
    required this.total,
    this.transactionCount = 0,
    this.categoryBudgetLimit,
  });

  @override
  String toString() {
    return 'CategoryWithTotal {'
        'category: ${category.name}, '
        'total: $total, '
        '}';
  }

  CategoryWithTotal copyWith({
    TransactionCategory? category,
    CategoryBudgetLimit? categoryBudgetLimit,
    double? total,
    int? transactionCount,
  }) {
    return CategoryWithTotal(
      category: category ?? this.category,
      categoryBudgetLimit: categoryBudgetLimit ?? this.categoryBudgetLimit,
      total: total ?? this.total,
      transactionCount: transactionCount ?? this.transactionCount,
    );
  }
}

// bool canAddToBudget(bool? income, TransactionSpecialType? transactionType) {
//   return income != true &&
//       transactionType != TransactionSpecialType.credit &&
//       transactionType != TransactionSpecialType.debt;
// }

// when adding a new table, make sure to enable syncing and that
// all relevant delete queries create delete logs
// Modify processSyncLogs to process the update/creation and delete!
// Modify syncData to process the newly created!
@DriftDatabase(tables: [
  Wallets,
  Transactions,
  Categories,
  CategoryBudgetLimits,
  // Labels,
  AssociatedTitles,
  Budgets,
  BudgetSpans,
  AppSettings,
  ScannerTemplates,
  DeleteLogs,
  Objectives,
  Tags,
  TransactionToTagLinks,
  People,
  TransactionToPersonLinks,
  TransactionDismissedHashtags,
  CustomCurrencies,
  CustomRates,
  PinnedTransactions,
  ExchangeRates,
  CompositeTransactions,
  ExternalAccounts,
  ExternalSources,
  ExternalSourceStates,
  ExternalImports,
  ExternalSourceRows,
  ExternalTransactions,
  ExternalMatches,
  ExternalMatchDecisions,
  ExternalBalances,
  ExternalBalanceOffsets,
  ExternalParseTemplates,
  MerchantRenameRules,
  RowVersions,
  NamedFiles,
], daos: [
  ExternalAccountsDao,
])
class FinanceDatabase extends _$FinanceDatabase {
  // FinanceDatabase() : super(_openConnection());
  FinanceDatabase(QueryExecutor e, {this.isMainDatabase = false}) : super(e);

  // Whether this is the app's own database, and not one of another device that a sync downloaded. Only the
  // upgrade of the app's own database asks for the pass over its notes.
  final bool isMainDatabase;

  // you should bump this number whenever you change or add a table definition
  @override
  int get schemaVersion => schemaVersionGlobal;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
      },
      // import 'package:drift_dev/api/migrations.dart';
      // beforeOpen: (details) async {
      //   try {
      //     await validateDatabaseSchema();
      //   } catch (e) {
      //     print("Database mismatch " + e.toString());
      //   }
      // },
      onUpgrade: (migrator, from, to) async {
        print("Migrating from: " + from.toString() + " to " + to.toString());
        if (from <= 9) {
          await migrator.createTable(appSettings);
        }
        if (from <= 10) {
          await migrator.alterTable(TableMigration(budgets));
          await migrator.alterTable(TableMigration(categories));
          await migrator.alterTable(TableMigration(wallets));
        }
        if (from <= 12) {
          await migrator.addColumn(
              transactions, transactions.createdAnotherFutureTransaction);
        }
        if (from <= 13) {
          await migrator.createTable(scannerTemplates);
        }
        if (from <= 14) {
          await migrator.addColumn(
              transactions, transactions.transactionOwnerEmail);
          await migrator.addColumn(transactions, transactions.sharedKey);
          await migrator.addColumn(scannerTemplates, scannerTemplates.ignore);
          // await migrator.addColumn(categories, categories.sharedKey);
          // await migrator.addColumn(
          //     transactions, transactions.dateTimeCreated);
        }
        if (from <= 15) {
          // await migrator.addColumn(categories, categories.sharedOwnerMember);
          // await migrator.addColumn(categories, categories.sharedDateUpdated);
        }
        if (from <= 19) {
          await migrator.addColumn(transactions, transactions.sharedStatus);
        }
        if (from <= 20) {
          await migrator.addColumn(
              transactions, transactions.sharedDateUpdated);
          // await migrator.addColumn(budgets, budgets.sharedTransactionsShow);
        }
        if (from <= 21) {
          await migrator.addColumn(
              transactions, transactions.transactionOriginalOwnerEmail);
          // await migrator.addColumn(categories, categories.sharedMembers);
        }
        if (from <= 21) {
          await migrator.addColumn(wallets, wallets.currency);
        }
        if (from <= 23) {
          await migrator.addColumn(budgets, budgets.sharedKey);
          await migrator.addColumn(budgets, budgets.sharedOwnerMember);
          await migrator.addColumn(budgets, budgets.sharedDateUpdated);
          await migrator.addColumn(budgets, budgets.sharedMembers);
          await migrator.addColumn(
              transactions, transactions.sharedReferenceBudgetPk);
          await migrator.addColumn(transactions, transactions.sharedOldKey);
          await migrator.addColumn(categories, categories.methodAdded);
        }
        if (from <= 24) {
          try {
            await migrator.addColumn(budgets, budgets.sharedAllMembersEver);
          } catch (e) {
            print(e.toString);
          }
        }
        if (from <= 25) {
          try {
            await migrator.addColumn(budgets, budgets.addedTransactionsOnly);
          } catch (e) {
            print(e.toString);
          }
        }
        if (from <= 26) {
          try {
            await migrator.addColumn(
                transactions, transactions.upcomingTransactionNotification);
          } catch (e) {
            print(e.toString);
          }
        }
        if (from <= 27) {
          await migrator.createTable(categoryBudgetLimits);
        }
        if (from <= 28) {
          try {
            await migrator.addColumn(budgets, budgets.budgetTransactionFilters);
          } catch (e) {
            print(e.toString);
          }
          try {
            await migrator.addColumn(budgets, budgets.memberTransactionFilters);
          } catch (e) {
            print(e.toString);
          }
        }
        if (from <= 29) {
          try {
            await migrator.addColumn(budgets, budgets.dateTimeModified);
          } catch (e) {
            print(e.toString);
          }
          await migrator.alterTable(TableMigration(budgets));
        }
        if (from <= 30) {
          try {
            await migrator.addColumn(wallets, wallets.dateTimeModified);
          } catch (e) {
            print(e.toString);
          }
          try {
            await migrator.addColumn(
                transactions, transactions.dateTimeModified);
          } catch (e) {
            print(e.toString);
          }
          try {
            await migrator.addColumn(categories, categories.dateTimeModified);
          } catch (e) {
            print(e.toString);
          }
          try {
            await migrator.addColumn(
                categoryBudgetLimits, categoryBudgetLimits.dateTimeModified);
          } catch (e) {
            print(e.toString);
          }
          try {
            await migrator.addColumn(
                associatedTitles, associatedTitles.dateTimeModified);
          } catch (e) {
            print(e.toString);
          }
          try {
            await migrator.addColumn(budgets, budgets.dateTimeModified);
          } catch (e) {
            print(e.toString);
          }
          try {
            await migrator.addColumn(
                scannerTemplates, scannerTemplates.dateTimeModified);
          } catch (e) {
            print(e.toString);
          }
          // await migrator.addColumn(labels, labels.dateTimeModified);
        }
        if (from <= 31) {
          await migrator.alterTable(TableMigration(budgets));
        }
        if (from <= 32) {
          await migrator.createTable(deleteLogs);
          await migrator.alterTable(TableMigration(categories));
          await migrator.alterTable(TableMigration(transactions));
          await migrator.deleteTable("Labels");
        }
        await migrator.runMigrationSteps(
          from: from,
          to: to,
          steps: migrationSteps(
            from33To34: (m, schema) async {
              await m.addColumn(schema.wallets, schema.wallets.decimals);
            },
            from34To35: (m, schema) async {
              await m.addColumn(
                  schema.budgets, schema.budgets.isAbsoluteSpendingLimit);
            },
            from35To36: (m, schema) async {
              await m.alterTable(TableMigration(schema.transactions));
            },
            from36To37: (m, schema) async {
              await m.alterTable(
                TableMigration(schema.deleteLogs, columnTransformer: {
                  schema.deleteLogs.deleteLogPk:
                      schema.deleteLogs.deleteLogPk.cast<String>(),
                  schema.deleteLogs.entryPk:
                      schema.deleteLogs.entryPk.cast<String>(),
                }),
              );
              await m.alterTable(
                TableMigration(schema.wallets, columnTransformer: {
                  schema.wallets.walletPk:
                      schema.wallets.walletPk.cast<String>(),
                }),
              );
              await m.alterTable(
                TableMigration(schema.transactions, columnTransformer: {
                  schema.transactions.transactionPk:
                      schema.transactions.transactionPk.cast<String>(),
                  schema.transactions.categoryFk:
                      schema.transactions.categoryFk.cast<String>(),
                  schema.transactions.walletFk:
                      schema.transactions.walletFk.cast<String>(),
                  schema.transactions.sharedReferenceBudgetPk: schema
                      .transactions.sharedReferenceBudgetPk
                      .cast<String>(),
                }),
              );
              await m.alterTable(
                TableMigration(schema.categories, columnTransformer: {
                  schema.categories.categoryPk:
                      schema.categories.categoryPk.cast<String>(),
                }),
              );
              await m.alterTable(
                TableMigration(schema.categoryBudgetLimits, columnTransformer: {
                  schema.categoryBudgetLimits.categoryLimitPk: schema
                      .categoryBudgetLimits.categoryLimitPk
                      .cast<String>(),
                  schema.categoryBudgetLimits.categoryFk:
                      schema.categoryBudgetLimits.categoryFk.cast<String>(),
                  schema.categoryBudgetLimits.budgetFk:
                      schema.categoryBudgetLimits.budgetFk.cast<String>(),
                }),
              );
              await m.alterTable(
                TableMigration(schema.associatedTitles, columnTransformer: {
                  schema.associatedTitles.associatedTitlePk:
                      schema.associatedTitles.associatedTitlePk.cast<String>(),
                  schema.associatedTitles.categoryFk:
                      schema.associatedTitles.categoryFk.cast<String>(),
                }),
              );
              await m.alterTable(
                TableMigration(schema.budgets, columnTransformer: {
                  schema.budgets.budgetPk:
                      schema.budgets.budgetPk.cast<String>(),
                  schema.budgets.walletFk:
                      schema.budgets.walletFk.cast<String>(),
                }),
              );
              await m.alterTable(
                TableMigration(schema.scannerTemplates, columnTransformer: {
                  schema.scannerTemplates.scannerTemplatePk:
                      schema.scannerTemplates.scannerTemplatePk.cast<String>(),
                  schema.scannerTemplates.defaultCategoryFk:
                      schema.scannerTemplates.defaultCategoryFk.cast<String>(),
                  schema.scannerTemplates.walletFk:
                      schema.scannerTemplates.walletFk.cast<String>(),
                }),
              );
            },
            from37To38: (m, schema) async {
              print("37 to 38");
              try {
                await m.addColumn(
                    schema.transactions, schema.transactions.originalDateDue);
              } catch (e) {
                print(
                    "Migration Error: Error creating column originalDateDue " +
                        e.toString());
              }
            },
            from38To39: (m, schema) async {
              print("38 to 39");
              // We should try and catch for upgrades - why?
              // If a user imports a backup from a newer schema when they are on an older
              // App version, it will import correctly. However, when they do update the app
              // The migrator will run and it will error out!
              try {
                await m.addColumn(
                    schema.categories, schema.categories.emojiIconName);
              } catch (e) {
                print("Migration Error: Error creating column emojiIconName " +
                    e.toString());
              }
            },
            from39To40: (m, schema) async {
              print("39 to 40");
              try {
                await m.addColumn(
                    schema.transactions, schema.transactions.objectiveFk);
              } catch (e) {
                print("Migration Error: Error creating column objectiveFk " +
                    e.toString());
              }
              try {
                await migrator.createTable(objectives);
              } catch (e) {
                print("Migration Error: Error creating table ObjectivesTable " +
                    e.toString());
              }
            },
            from40To41: (m, schema) async {
              print("40 to 41");
              try {
                await m.addColumn(
                    schema.budgets, schema.budgets.categoryFksExclude);
              } catch (e) {
                print(
                    "Migration Error: Error creating column categoryFksExclude " +
                        e.toString());
              }
              try {
                await m.alterTable(TableMigration(budgets));
              } catch (e) {
                print("Migration Error: Error deleting includeAllCategories " +
                    e.toString());
              }
              try {
                List<Budget> allBudgets = await getAllBudgets();
                List<Budget> budgetsInserting = [];
                for (Budget budget in allBudgets) {
                  if (budget.budgetTransactionFilters == null &&
                      budget.addedTransactionsOnly == false) {
                    budgetsInserting.add(budget.copyWith(
                        budgetTransactionFilters: Value([
                      BudgetTransactionFilters.defaultBudgetTransactionFilters
                    ])));
                  }
                }
                await updateBatchBudgetsOnly(budgetsInserting);
              } catch (e) {
                print(
                    "Migration Error: Error upgrading transaction filters default for budgets " +
                        e.toString());
              }
            },
            from41To42: (m, schema) async {
              print("41 to 42");
              try {
                await m.addColumn(
                    schema.categories, schema.categories.mainCategoryPk);
              } catch (e) {
                print("Migration Error: Error creating column mainCategoryPk " +
                    e.toString());
              }
              try {
                await m.addColumn(
                    schema.wallets, schema.wallets.homePageWidgetDisplay);
              } catch (e) {
                print(
                    "Migration Error: Error creating column homePageWidgetDisplay " +
                        e.toString());
              }
              try {
                await m.addColumn(
                    schema.transactions, schema.transactions.subCategoryFk);
              } catch (e) {
                print("Migration Error: Error creating column subCategoryFk " +
                    e.toString());
              }
              // Also see beforeOpen
              // We modify the entries of homePageWidgetDisplay of wallet entries after this migration
              // Since this code prevents the other migrations from running after, and it existed before,
              // the budgetFksExclude in 42to43 may have not run properly...
              // Therefore we also have code to check if this was properly created in beforeOpen
            },
            from42To43: (m, schema) async {
              print("42 to 43");
              try {
                await m.addColumn(
                    schema.transactions, schema.transactions.budgetFksExclude);
              } catch (e) {
                print(
                    "Migration Error: Error creating column budgetFksExclude " +
                        e.toString());
              }
            },
            from43To44: (m, schema) async {
              print("43 to 44");
              try {
                await m.addColumn(
                    schema.transactions, schema.transactions.endDate);
              } catch (e) {
                print(
                    "Migration Error: Error creating column transactions.endDate" +
                        e.toString());
              }
              try {
                await m.addColumn(schema.objectives, schema.objectives.endDate);
              } catch (e) {
                print(
                    "Migration Error: Error creating column objectives.endDate " +
                        e.toString());
              }
            },
            from44To45: (m, schema) async {
              print("44 to 45");
              try {
                await m.addColumn(schema.budgets, schema.budgets.walletFks);
              } catch (e) {
                print(
                    "Migration Error: Error creating column budgets.walletFks" +
                        e.toString());
              }
              try {
                await m.addColumn(schema.budgets, schema.budgets.income);
              } catch (e) {
                print("Migration Error: Error creating column budgets.income " +
                    e.toString());
              }
              try {
                await m.addColumn(
                    schema.objectives, schema.objectives.walletFk);
              } catch (e) {
                print(
                    "Migration Error: Error creating column objectives.walletFk " +
                        e.toString());
              }
              try {
                await m.addColumn(schema.categoryBudgetLimits,
                    schema.categoryBudgetLimits.walletFk);
              } catch (e) {
                print(
                    "Migration Error: Error creating column categoryBudgetLimits.walletFk " +
                        e.toString());
              }
            },
            from45To46: (m, schema) async {
              try {
                await m.addColumn(schema.transactions,
                    schema.transactions.pairedTransactionFk);
              } catch (e) {
                print(
                    "Migration Error: Error creating column transactions.pairedTransactionFk " +
                        e.toString());
              }
              try {
                await m.addColumn(
                    schema.transactions, schema.transactions.objectiveLoanFk);
              } catch (e) {
                print(
                    "Migration Error: Error creating column transactions.objectiveLoanFk " +
                        e.toString());
              }
              try {
                await m.addColumn(
                    schema.wallets, schema.wallets.currencyFormat);
              } catch (e) {
                print(
                    "Migration Error: Error creating column wallets.currencyFormat " +
                        e.toString());
              }
              try {
                await m.addColumn(schema.budgets, schema.budgets.archived);
              } catch (e) {
                print(
                    "Migration Error: Error creating column budgets.archived " +
                        e.toString());
              }
              try {
                await m.addColumn(
                    schema.objectives, schema.objectives.archived);
              } catch (e) {
                print(
                    "Migration Error: Error creating column objectives.archived " +
                        e.toString());
              }
              try {
                await m.addColumn(schema.objectives, schema.objectives.type);
              } catch (e) {
                print(
                    "Migration Error: Error creating column objectives.type " +
                        e.toString());
              }
            },
            from46To47: (m, schema) async {
              await _addCashewV47V48Changes();
              // Cashew 6.x removed DeleteLogType.ScannerTemplate (index 6), which moved Objective from
              // 7 to 6 and Unused from 8 to 7.
              await customStatement('DELETE FROM delete_logs WHERE type = 6');
              await customStatement(
                  'UPDATE delete_logs SET type = type - 1 WHERE type IN (7, 8)');
            },
            from47To48: (m, schema) async {
              await _addCashewV47V48Changes();
            },
            // Version 49 changed no tables, only added indexes.
            from48To49: (m, schema) async {
              await createLocalIndexes(schema.entities.whereType<Index>());
            },
            // Cashcaval's first schema: data that Cashew keeps in its settings moves into tables.
            from49To1000: (m, schema) async {
              await m.createTable(schema.customCurrencies);
              await m.createTable(schema.customRates);
              await m.createTable(schema.pinnedTransactions);
            },
            // Historical exchange rates: the cache of daily rates and a rate fixed per transaction.
            from1000To1001: (m, schema) async {
              await m.createTable(schema.exchangeRates);
              for (GeneratedColumn column in [
                schema.transactions.exchangeRate,
                schema.transactions.exchangeRateCurrency,
                schema.transactions.exchangeRateOrigin,
              ]) {
                await _addColumnOnce(m, schema.transactions, column);
              }
            },
            // Composite transactions: the header table, and the item columns on transactions.
            from1001To1002: (m, schema) async {
              await m.createTable(schema.compositeTransactions);
              for (GeneratedColumn column in [
                schema.transactions.compositeFk,
                schema.transactions.compositeOrder,
                schema.transactions.quantity,
                schema.transactions.quantityUnit,
                schema.transactions.unitPrice,
              ]) {
                await _addColumnOnce(m, schema.transactions, column);
              }
              await createLocalIndexes(schema.entities.whereType<Index>());
            },
            // Linked transactions: the transaction a refund, cashback or reimbursement gives money
            // back for, and how.
            from1002To1003: (m, schema) async {
              await _addColumnOnce(
                  m, schema.transactions, schema.transactions.linkedTransactionFk);
              await _addColumnOnce(
                  m, schema.transactions, schema.transactions.linkType);
              await createLocalIndexes(schema.entities.whereType<Index>());
            },
            // External accounts and merchant rename rules: new tables, and Cashew's notification
            // configurations converted into Cashcaval's notification templates.
            from1003To1004: (m, schema) async {
              for (TableInfo table in [
                schema.externalAccounts,
                schema.externalSources,
                schema.externalSourceStates,
                schema.externalImports,
                schema.externalSourceRows,
                schema.externalTransactions,
                schema.externalMatches,
                schema.externalMatchDecisions,
                schema.externalBalances,
                schema.externalBalanceOffsets,
                schema.externalParseTemplates,
                schema.merchantRenameRules,
              ]) {
                await m.createTable(table);
              }
              await createLocalIndexes(schema.entities.whereType<Index>());
              await externalAccountsDao.convertCashewScannerTemplates(removeCopies: false);
            },
            // People, and the hashtags that the user dismissed on a transaction. The tables start
            // empty: the pass over old notes that fills them runs after the upgrade.
            from1004To1005: (m, schema) async {
              await m.createTable(schema.people);
              await m.createTable(schema.transactionToPersonLinks);
              await m.createTable(schema.transactionDismissedHashtags);
              await createLocalIndexes(schema.entities.whereType<Index>());
            },
            // The day of the month that a repeating transaction falls on. Existing transactions keep
            // null, which means the day of their date.
            from1005To1006: (m, schema) async {
              await _addColumnOnce(
                  m, schema.transactions, schema.transactions.repeatDay);
            },
            // The category of a composite transaction as a whole. Existing ones stay null, which
            // follows their items: a filled-in value would look like the user's choice in a sync.
            from1006To1007: (m, schema) async {
              await _addColumnOnce(m, schema.compositeTransactions,
                  schema.compositeTransactions.categoryFk);
              await _addColumnOnce(m, schema.compositeTransactions,
                  schema.compositeTransactions.subCategoryFk);
            },
            // The source kind `manual`, for the rows that the user inserted. No table changes. The version
            // makes older versions of the app refuse a file with a source kind that they don't know.
            from1007To1008: (m, schema) async {},
            // Clean slates. Each external account gets one on its Match from day, without a balance, so the
            // update changes no account's balance. Its key and its old date are the same on every device, so
            // that one which the user changed or deleted elsewhere wins in a sync.
            from1008To1009: (m, schema) async {
              await _addColumnOnce(
                  m, schema.externalBalances, schema.externalBalances.cleanSlate);
              await customStatement(
                "INSERT OR IGNORE INTO external_balances (external_balance_pk, external_account_fk, type, "
                "amount, reference_date, entered_by_user, clean_slate, date_time_modified) "
                "SELECT ? || external_account_pk, external_account_pk, ?, 0, match_from, 1, 1, date_created "
                "FROM external_accounts",
                [firstSlatePrefix, ExternalBalanceType.other.index],
              );
            },
            // The version of each synced row. Rows and deletions from before start with their modification time.
            from1009To1010: (m, schema) async {
              await m.createTable(schema.rowVersions);
              await seedRowVersions(this, {
                for (TableInfo table in schema.entities.whereType<TableInfo>())
                  table.actualTableName,
              });
            },
            // The values that budgets have in their past and planned periods. The table starts empty: a past period
            // without a span has the values of the budget's row.
            from1010To1011: (m, schema) async {
              await m.createTable(schema.budgetSpans);
            },
            // What a sync needs to correct the versions that a wrong clock gave. The versions from before stay as
            // they are.
            from1011To1012: (m, schema) async {
              await _addColumnOnce(m, schema.rowVersions, schema.rowVersions.writtenAt);
              await _addColumnOnce(m, schema.rowVersions, schema.rowVersions.replacedAt);
            },
            // The links between the two sides of transfers. The app pairs rows by their link alone, so transfers from
            // before the link get one here, by their time. No table changes. In a file from another device the step
            // only adds links: that device can lack a row that is there for the others.
            from1012To1013: (m, schema) async {
              if (isMainDatabase) {
                await repairTransferLinks(this, upgrading: true);
              }
              await linkTransfersByTime(this, upgrading: true);
            },
            // The other half of a payment and the refund that cancels it out. No stored decision has one.
            from1013To1014: (m, schema) async {
              await _addColumnOnce(m, schema.externalMatchDecisions,
                  schema.externalMatchDecisions.pairedExternalFk);
            },
            // Transactions in another currency. Existing transactions keep null in the three columns, which means that
            // they are in their account's currency.
            from1014To1015: (m, schema) async {
              for (GeneratedColumn column in [
                schema.transactions.originalAmount,
                schema.transactions.originalCurrency,
                schema.transactions.amountSource,
              ]) {
                await _addColumnOnce(m, schema.transactions, column);
              }
            },
            // Links to a whole composite, and the link type `fee`. Existing links stay as they are.
            from1015To1016: (m, schema) async {
              await _addColumnOnce(
                  m, schema.transactions, schema.transactions.linkedCompositeFk);
              await createLocalIndexes(schema.entities.whereType<Index>());
            },
            // Files that notes and imports name by a key. The table starts empty: attachments from before are links to
            // Google Drive, and stay that way.
            from1016To1017: (m, schema) async {
              await m.createTable(schema.namedFiles);
              await _addColumnOnce(m, schema.externalImports, schema.externalImports.namedFileFk);
            },
            // The turned-off words of a receipt's note. What the notes of all transactions name is read after the upgrade.
            from1017To1018: (m, schema) async {
              await _addColumnOnce(m, schema.compositeTransactions,
                  schema.compositeTransactions.dismissedHashtags);
            },
            // How often the balance of a shadow account is due to be checked. Accounts without a value have the default.
            from1018To1019: (m, schema) async {
              await _addColumnOnce(m, schema.externalAccounts, schema.externalAccounts.checkEveryDays);
            },
            // Balances of the type `notification` (9), which earlier versions can't read. An account whose bank shows
            // another amount in its app shows it in its notifications too, so they follow the setting of the readings (6).
            from1019To1020: (m, schema) async {
              await customStatement("UPDATE external_accounts SET offset_applies_to = offset_applies_to | 512 "
                  "WHERE offset_applies_to & 64 != 0");
            },
          ),
        );
      },
      beforeOpen: (details) async {
        await customStatement('PRAGMA application_id = $cashcavalApplicationId');
        try {
          await createLocalIndexes();
        } catch (e) {
          print("Error creating local indexes: " + e.toString());
        }

        // Cashcaval: only the app's own database is written to, apart from what a merge does.
        if (isMainDatabase) await createRowVersionTriggers(this);

        // Cashcaval: frees the key of unsaved transactions when a stored row has it.
        try {
          await rekeyPlaceholderTransaction(this);
        } catch (e) {
          print("Error moving the transaction with the placeholder key: " +
              e.toString());
        }

        // This code exists because migration 42to43 may have not run correctly...
        // See explanation in 41to42
        try {
          final m = createMigrator();
          await m.addColumn(transactions, transactions.budgetFksExclude);
          print("Migration successfully fixed budgetFksExclude");
        } catch (e) {
          // The column already existed
        }

        if (details.hadUpgrade && details.versionBefore != null) {
          print(
              "Migration Version Before: " + details.versionBefore.toString());
          print("Migration Version After: " + details.versionNow.toString());

          if (isMainDatabase && details.versionBefore! < labelNotesSchemaVersion) {
            // Cashcaval: the upgrade asks for the pass that brings the notes and the tags together.
            await markLabelsFromNotesPending();
          }

          if (details.versionBefore! < 42) {
            // Migration 41to42
            print(
                "Migration updating wallet homePageWidgetDisplay entries to default values");
            try {
              List<TransactionWallet> allWallets = await getAllWallets();
              List<TransactionWallet> walletsInserting = [];
              for (TransactionWallet wallet in allWallets) {
                walletsInserting.add(wallet.copyWith(
                    homePageWidgetDisplay:
                        Value(defaultWalletHomePageWidgetDisplay)));
              }
              await updateBatchWalletsOnly(walletsInserting);
            } catch (e) {
              print(
                  "Migration Error: Error upgrading home page widget display default for wallets " +
                      e.toString());
            }
          }
          if (details.versionBefore! < 45) {
            // Migration 44to45
            print(
                "Migration updating wallet objectives.walletFk to current wallet");
            try {
              List<Objective> allObjectives =
                  await getAllObjectivesWithoutType();
              List<Objective> objectivesInserting = [];
              for (Objective objective in allObjectives) {
                objectivesInserting.add(objective.copyWith(
                    walletFk: appStateSettings["selectedWalletPk"]));
              }
              await updateBatchObjectivesOnly(objectivesInserting);
            } catch (e) {
              print(
                  "Migration Error: Error upgrading objectives.walletFk to current wallet " +
                      e.toString());
            }

            print(
                "Migration updating wallet budget.walletFk to current wallet");
            try {
              List<Budget> allBudgets = await getAllBudgets();
              List<Budget> budgetsInserting = [];
              for (Budget budget in allBudgets) {
                budgetsInserting.add(budget.copyWith(
                    walletFk: appStateSettings["selectedWalletPk"]));
              }
              await updateBatchBudgetsOnly(budgetsInserting);
            } catch (e) {
              print(
                  "Migration Error: Error upgrading objectives.walletFk to current wallet " +
                      e.toString());
            }

            print(
                "Migration updating wallet categoryBudgetLimits.walletFk to current wallet");
            try {
              List<CategoryBudgetLimit> allCategoryBudgetLimits =
                  await getAllCategorySpendingLimits();
              List<CategoryBudgetLimit> categoryBudgetLimitsInserting = [];
              for (CategoryBudgetLimit categoryBudgetLimit
                  in allCategoryBudgetLimits) {
                categoryBudgetLimitsInserting.add(categoryBudgetLimit.copyWith(
                    walletFk: appStateSettings["selectedWalletPk"]));
              }
              await updateBatchCategoryLimitsOnly(
                  categoryBudgetLimitsInserting);
            } catch (e) {
              print(
                  "Migration Error: Error upgrading objectives.walletFk to current wallet " +
                      e.toString());
            }
          }
        }
      },
    );
  }

  Stream<List<Tag>> watchAllTags({bool hideArchived = false}) {
    return (select(tags)
          ..where((t) =>
              hideArchived ? t.archived.equals(false) : Constant(true))
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .watch();
  }

  // Saves a tag. With `insert` the tag is new: it keeps its key, or gets a fresh one when the key is "-1",
  // and takes the place after the last tag.
  Future<int> createOrUpdateTag(Tag tag,
      {bool insert = false, DateTime? customDateTimeModified}) async {
    tag = tag.copyWith(
      name: tag.name.trim(),
      dateTimeModified: Value(customDateTimeModified ?? DateTime.now()),
    );
    TagsCompanion companionToInsert = tag.toCompanion(true);
    if (insert) {
      companionToInsert = companionToInsert.copyWith(
          tagPk: tag.tagPk == "-1" ? Value.absent() : Value(tag.tagPk),
          order: Value(_orderAfterLast(
              (await select(tags).get()).map((other) => other.order))));
    }
    return into(tags)
        .insert(companionToInsert, mode: InsertMode.insertOrReplace);
  }

  // Returns the place after the last one. A deletion leaves a gap, so the number of rows can name a place
  // that is taken.
  int _orderAfterLast(Iterable<int> orders) =>
      orders.fold(-1, (int last, int order) => order > last ? order : last) + 1;

  Future deleteTag(String tagPk) async {
    await createDeleteLog(DeleteLogType.Tag, tagPk);
    await (delete(transactionToTagLinks)..where((l) => l.tagPk.equals(tagPk)))
        .go();
    await (delete(tags)..where((t) => t.tagPk.equals(tagPk))).go();
  }

  Future<List<String>> getTagPksOfTransaction(String transactionPk) async {
    return (await getTagPksOfTransactions([transactionPk]))[transactionPk] ??
        [];
  }

  // Returns the tag keys of each of the given transactions that has tags.
  Future<Map<String, List<String>>> getTagPksOfTransactions(
      Iterable<String> transactionPks) async {
    Map<String, List<String>> tagPksByTransaction = {};
    List<String> pks = transactionPks.toList();
    // Queries in chunks to stay below SQLite's limit on bound variables.
    for (int start = 0; start < pks.length; start += 500) {
      List<String> chunk = pks.sublist(start, (start + 500).clamp(0, pks.length));
      for (TransactionToTagLink link in await (select(transactionToTagLinks)
            ..where((l) => l.transactionPk.isIn(chunk)))
          .get()) {
        if (link.transactionPk == null || link.tagPk == null) continue;
        tagPksByTransaction
            .putIfAbsent(link.transactionPk!, () => [])
            .add(link.tagPk!);
      }
    }
    return tagPksByTransaction;
  }

  // Replaces the tags of a transaction. The transaction itself must be saved separately, which also
  // updates its modification time so that sync carries the new tags.
  Future setTransactionTags(
      String transactionPk, Iterable<String> tagPks) async {
    await transaction(() async {
      await (delete(transactionToTagLinks)
            ..where((l) => l.transactionPk.equals(transactionPk)))
          .go();
      await batch((batch) {
        batch.insertAll(
          transactionToTagLinks,
          [
            for (String tagPk in tagPks.toSet())
              TransactionToTagLinksCompanion.insert(
                  transactionPk: Value(transactionPk), tagPk: Value(tagPk))
          ],
          mode: InsertMode.insertOrIgnore,
        );
      });
    });
  }

  Stream<AllTags> watchAllTagsIndexed() {
    return StreamGroup.merge([
      select(tags).watch(),
      select(transactionToTagLinks).watch(),
    ]).asyncMap((_) async {
      List<Tag> allTags = await (select(tags)
            ..orderBy([(t) => OrderingTerm.asc(t.order)]))
          .get();
      Map<String, Tag> tagsByPk = {for (Tag tag in allTags) tag.tagPk: tag};
      Map<String, List<Tag>> byTransactionPk = {};
      for (TransactionToTagLink link
          in await select(transactionToTagLinks).get()) {
        Tag? tag = tagsByPk[link.tagPk];
        if (tag == null || link.transactionPk == null) continue;
        byTransactionPk.putIfAbsent(link.transactionPk!, () => []).add(tag);
      }
      for (List<Tag> transactionTags in byTransactionPk.values) {
        transactionTags.sort((a, b) => a.order.compareTo(b.order));
      }
      return AllTags(list: allTags, byTransactionPk: byTransactionPk);
    }).distinct((a, b) =>
        listEquals(a.list, b.list) &&
        const MapEquality<String, List<Tag>>(values: ListEquality())
            .equals(a.byTransactionPk, b.byTransactionPk));
  }

  // Gives each copy the tags, the people and the turned-off words of its original. `copyPks` holds the
  // key of each copy by the key of its original. A copy has the note of its original. The copy of a receipt's item gets
  // the words of the tags that it had from the receipt's note.
  Future copyTransactionLabels(Map<String, String> copyPks) async {
    Map<String, List<String>> tagPks =
        await getTagPksOfTransactions(copyPks.keys);
    Map<String, List<String>> personPks =
        await getPersonPksOfTransactions(copyPks.keys);
    Map<String, List<DismissedHashtag>> dismissed =
        await getDismissedHashtagsOfTransactions(copyPks.keys);
    await transaction(() async {
      for (MapEntry<String, List<String>> entry in tagPks.entries) {
        await setTransactionTags(copyPks[entry.key]!, entry.value);
      }
      for (MapEntry<String, List<String>> entry in personPks.entries) {
        await setTransactionPeople(copyPks[entry.key]!, entry.value);
      }
      for (MapEntry<String, List<DismissedHashtag>> entry
          in dismissed.entries) {
        for (HashtagKind kind in HashtagKind.values) {
          await setDismissedHashtags(copyPks[entry.key]!, kind, [
            for (DismissedHashtag row in entry.value)
              if (row.kind == kind) row.token,
          ]);
        }
      }
      await keepLinksInNotes(this, copyPks.values);
    });
  }

  // Removes links whose transaction or tag no longer exists, the people links and dismissed hashtags
  // of transactions that no longer exist.
  Future deleteOrphanTagLinks() async {
    await customStatement('DELETE FROM transaction_to_tag_links WHERE '
        'transaction_pk IS NULL OR tag_pk IS NULL OR '
        'transaction_pk NOT IN (SELECT transaction_pk FROM transactions) OR '
        'tag_pk NOT IN (SELECT tag_pk FROM tags)');
    await customStatement('DELETE FROM transaction_to_person_links WHERE '
        'transaction_pk IS NULL OR person_pk IS NULL OR '
        'transaction_pk NOT IN (SELECT transaction_pk FROM transactions)');
    await customStatement('DELETE FROM transaction_dismissed_hashtags WHERE '
        'transaction_pk NOT IN (SELECT transaction_pk FROM transactions)');
  }

  // Removes the links to people that no longer exist. A merge calls it after it has written the people
  // of the other device, because people reach the database after the transactions that link to them.
  Future deleteOrphanPersonLinks() async {
    await customStatement('DELETE FROM transaction_to_person_links WHERE '
        'person_pk NOT IN (SELECT person_pk FROM people)');
  }

  Stream<List<Person>> watchAllPeople({bool hideArchived = false}) {
    return (select(people)
          ..where((t) =>
              hideArchived ? t.archived.equals(false) : Constant(true))
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .watch();
  }

  // Saves a person. With `insert` the person is new and takes the place after the last person.
  Future<int> createOrUpdatePerson(Person person,
      {bool insert = false, DateTime? customDateTimeModified}) async {
    person = person.copyWith(
      name: person.name.trim(),
      dateTimeModified: Value(customDateTimeModified ?? DateTime.now()),
    );
    PeopleCompanion companionToInsert = person.toCompanion(true);
    if (insert) {
      companionToInsert = companionToInsert.copyWith(
          order: Value(_orderAfterLast(
              (await select(people).get()).map((other) => other.order))));
    }
    return into(people)
        .insert(companionToInsert, mode: InsertMode.insertOrReplace);
  }

  Future deletePerson(String personPk) async {
    await createDeleteLog(DeleteLogType.Person, personPk);
    await (delete(transactionToPersonLinks)
          ..where((l) => l.personPk.equals(personPk)))
        .go();
    await (delete(people)..where((t) => t.personPk.equals(personPk))).go();
  }

  Future<List<String>> getPersonPksOfTransaction(String transactionPk) async {
    return (await getPersonPksOfTransactions([transactionPk]))[transactionPk] ??
        [];
  }

  // Returns the person keys of each of the given transactions that has people.
  Future<Map<String, List<String>>> getPersonPksOfTransactions(
      Iterable<String> transactionPks) async {
    Map<String, List<String>> personPksByTransaction = {};
    List<String> pks = transactionPks.toList();
    for (int start = 0; start < pks.length; start += 500) {
      List<String> chunk = pks.sublist(start, (start + 500).clamp(0, pks.length));
      for (TransactionToPersonLink link in await (select(transactionToPersonLinks)
            ..where((l) => l.transactionPk.isIn(chunk)))
          .get()) {
        if (link.transactionPk == null || link.personPk == null) continue;
        personPksByTransaction
            .putIfAbsent(link.transactionPk!, () => [])
            .add(link.personPk!);
      }
    }
    return personPksByTransaction;
  }

  // Replaces the people of a transaction. Like setTransactionTags, it leaves the saving of the
  // transaction, and so its modification time, to the caller.
  Future setTransactionPeople(
      String transactionPk, Iterable<String> personPks) async {
    await transaction(() async {
      await (delete(transactionToPersonLinks)
            ..where((l) => l.transactionPk.equals(transactionPk)))
          .go();
      await batch((batch) {
        batch.insertAll(
          transactionToPersonLinks,
          [
            for (String personPk in personPks.toSet())
              TransactionToPersonLinksCompanion.insert(
                  transactionPk: Value(transactionPk), personPk: Value(personPk))
          ],
          mode: InsertMode.insertOrIgnore,
        );
      });
    });
  }

  // Returns the dismissed hashtag tokens of each of the given transactions that has any.
  Future<Map<String, List<DismissedHashtag>>> getDismissedHashtagsOfTransactions(
      Iterable<String> transactionPks) async {
    Map<String, List<DismissedHashtag>> byTransaction = {};
    List<String> pks = transactionPks.toList();
    for (int start = 0; start < pks.length; start += 500) {
      List<String> chunk = pks.sublist(start, (start + 500).clamp(0, pks.length));
      for (DismissedHashtag row in await (select(transactionDismissedHashtags)
            ..where((d) => d.transactionPk.isIn(chunk)))
          .get()) {
        byTransaction.putIfAbsent(row.transactionPk, () => []).add(row);
      }
    }
    return byTransaction;
  }

  Future<Set<String>> getDismissedTokens(
      String transactionPk, HashtagKind kind) async {
    return {
      for (DismissedHashtag row in (await getDismissedHashtagsOfTransactions(
              [transactionPk]))[transactionPk] ??
          [])
        if (row.kind == kind) row.token,
    };
  }

  // Replaces the dismissed tokens of one kind on a transaction. The caller saves the transaction.
  Future setDismissedHashtags(
      String transactionPk, HashtagKind kind, Iterable<String> tokens) async {
    await transaction(() async {
      await (delete(transactionDismissedHashtags)
            ..where((d) =>
                d.transactionPk.equals(transactionPk) & d.kind.equals(kind.index)))
          .go();
      await batch((batch) {
        batch.insertAll(
          transactionDismissedHashtags,
          [
            for (String token in tokens.toSet())
              TransactionDismissedHashtagsCompanion.insert(
                  transactionPk: transactionPk, kind: kind, token: token)
          ],
          mode: InsertMode.insertOrIgnore,
        );
      });
    });
  }

  Stream<AllPeople> watchAllPeopleIndexed() {
    return StreamGroup.merge([
      select(people).watch(),
      select(transactionToPersonLinks).watch(),
    ]).asyncMap((_) async {
      List<Person> allPeople = await (select(people)
            ..orderBy([(t) => OrderingTerm.asc(t.order)]))
          .get();
      Map<String, Person> peopleByPk = {
        for (Person person in allPeople) person.personPk: person
      };
      Map<String, List<Person>> byTransactionPk = {};
      for (TransactionToPersonLink link
          in await select(transactionToPersonLinks).get()) {
        Person? person = peopleByPk[link.personPk];
        if (person == null || link.transactionPk == null) continue;
        byTransactionPk.putIfAbsent(link.transactionPk!, () => []).add(person);
      }
      for (List<Person> transactionPeople in byTransactionPk.values) {
        transactionPeople.sort((a, b) => a.order.compareTo(b.order));
      }
      return AllPeople(list: allPeople, byTransactionPk: byTransactionPk);
    }).distinct((a, b) =>
        listEquals(a.list, b.list) &&
        const MapEquality<String, List<Person>>(values: ListEquality())
            .equals(a.byTransactionPk, b.byTransactionPk));
  }

  // Applies the changes of Cashew's schema versions 47 and 48. Cashew's backups do not show which of
  // the two versions made which change, so both steps run this, and it skips what already exists.
  // The DDL is Cashew's own, taken from a v49 export.
  Future<void> _addCashewV47V48Changes() async {
    const String archived =
        'INTEGER NOT NULL DEFAULT (0) CHECK ("archived" IN (0, 1))';
    await _addColumnIfMissing("wallets", "archived", archived);
    await _addColumnIfMissing("wallets", "emoji_icon_name", "TEXT NULL");
    await _addColumnIfMissing("categories", "archived", archived);
    await _addColumnIfMissing("associated_titles", "archived", archived);
    await _addColumnIfMissing(
        "scanner_templates", "default_title", "TEXT NULL DEFAULT (NULL)");
    await customStatement('CREATE TABLE IF NOT EXISTS "tags" ('
        '"date_created" INTEGER NOT NULL, "date_time_modified" INTEGER NULL, '
        '"order" INTEGER NOT NULL, '
        '"archived" INTEGER NOT NULL DEFAULT 0 CHECK ("archived" IN (0, 1)), '
        '"name" TEXT NOT NULL, "colour" TEXT NULL, "icon_name" TEXT NULL, '
        '"emoji_icon_name" TEXT NULL, "tag_pk" TEXT NOT NULL, '
        'PRIMARY KEY ("tag_pk"))');
    await customStatement(
        'CREATE TABLE IF NOT EXISTS "transaction_to_tag_links" ('
        '"transaction_pk" TEXT NULL REFERENCES transactions (transaction_pk), '
        '"tag_pk" TEXT NULL REFERENCES tags (tag_pk), '
        'PRIMARY KEY ("transaction_pk", "tag_pk"))');
  }

  Future<bool> _hasColumn(String table, String column) async =>
      (await customSelect('PRAGMA table_info("' + table + '")').get())
          .any((row) => row.read<String>("name") == column);

  // Adds a column of an upgrade step's schema, unless the table already has it. drift stores the new
  // version only once the whole upgrade is done, so an upgrade that was cut off starts again at its
  // first step, on tables that can have some of the new columns. Migrator.createTable needs no such
  // check: it skips a table that exists.
  Future<void> _addColumnOnce(
      Migrator m, TableInfo table, GeneratedColumn column) async {
    if (await _hasColumn(table.actualTableName, column.name)) return;
    await m.addColumn(table, column);
  }

  Future<void> _addColumnIfMissing(
      String table, String column, String definition) async {
    if (await _hasColumn(table, column)) return;
    await customStatement('ALTER TABLE "' +
        table +
        '" ADD COLUMN "' +
        column +
        '" ' +
        definition);
  }

  // The schema's indexes. Exports leave them out, so an imported file may lack them.
  Iterable<Index> get localIndexes => allSchemaEntities.whereType<Index>();

  // Creates any of `indexes` that the database lacks, by default the current schema's. A migration
  // step passes its own version's indexes, because a newer index can name a column that the step's
  // version does not have yet.
  Future<void> createLocalIndexes([Iterable<Index>? indexes]) async {
    for (Index index in indexes ?? localIndexes) {
      await customStatement(index.createIndexStmt
          .replaceFirst("CREATE INDEX ", "CREATE INDEX IF NOT EXISTS "));
    }
  }

  // Migration history
  // Use the line with global schema version
  // git log -p -L 22,22:lib\database\tables.dart

  // -int schemaVersionGlobal = 31;
  // +int schemaVersionGlobal = 33;
  // commit 2c8e50bbee8d8f75e2d537ab8ee28d1a2bb288c5
  // Tue Mar 21 02:22:21 2023 -0400

  // -int schemaVersionGlobal = 33;
  // +int schemaVersionGlobal = 34;
  // commit 812c0ada7ec346970d21e711d46f4fa11967b951
  // Tue Apr 25 01:18:51 2023 -0400

  // -int schemaVersionGlobal = 34;
  // +int schemaVersionGlobal = 35;
  // commit 339d6662acc413b03f0fdfbd828c6bca95897f17
  // Sun Jun 18 17:50:44 2023 -0400

  // -int schemaVersionGlobal = 35;
  // +int schemaVersionGlobal = 36;
  // commit 867daa0847f43c504b6a9b75f5613eb4d5b0fc71
  // Mon Jun 26 02:03:47 2023 -0400

  // -int schemaVersionGlobal = 36;
  // +int schemaVersionGlobal = 37;
  // Thu Aug 10 18:40:26 2023 -0400
  // commit c5099cd91c20d05d84bb271e87ca051f55080665

  // -int schemaVersionGlobal = 37;
  // +int schemaVersionGlobal = 38;
  // Sat Aug 12 03:26:31 2023 -0400
  // commit 3b1e604950ec04eba0a545991ba743954156246e

  Future<void> deleteEverything() {
    return transaction(() async {
      for (final table in allTables) {
        await delete(table).go();
      }
    });
  }

  // Future<bool> updateDateCreatedColumn() async {
  //   List<Transaction> transactionsList = await (select(transactions)).get();

  //   await batch((batch) {
  //     for (Transaction transaction in transactionsList) {
  //       batch.update(
  //         transactions,
  //         TransactionsCompanion(
  //           dateCreated: Value(
  //             DateTime(
  //               transaction.dateCreated.year,
  //               transaction.dateCreated.month,
  //               transaction.dateCreated.day,
  //               transaction.dateTimeCreated?.hour ?? 0,
  //               transaction.dateTimeCreated?.minute ?? 0,
  //             ),
  //           ),
  //         ),
  //         where: (t) => t.transactionPk.equals(transaction.transactionPk),
  //       );
  //     }
  //   });
  //   return true;
  // }

  // get all filtered transactions from earliest to oldest date created, paginated
  // Stream<List<Transaction>> watchAllTransactionsFiltered(
  //     {int? categoryPk, String? itemPk, int? limit, int? offset}) {
  //   return (categoryPk != null
  //           ? (select(transactions)
  //             ..where((tbl) => tbl.categoryFk.equals(categoryPk)))
  //           : itemPk != null
  //               ? (select(transactions)
  //                 ..where((tbl) => tbl.labelFks.contains(itemPk)))
  //               : select(transactions)
  //         ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)])
  //         ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
  //       .watch();
  // }

  //get transactions that occurred on a given date
  (Stream<List<Transaction>>, Future<List<Transaction>>) getTransactionWithDate(
      DateTime date) {
    final SimpleSelectStatement<$TransactionsTable, Transaction> query =
        select(transactions)..where((tbl) => tbl.dateCreated.equals(date));
    return (query.watch(), FutureOnDemand(query.get));
  }

  // get the net total of the list of transactions that would come before a start date (i.e. total net at that point in time)
  // Used for net date banner total setting
  Stream<double?> watchTotalNetBeforeStartDateTransactionCategoryWithDay({
    required AllWallets allWallets,
    DateTime? start,
    required DateTime? end,
    String search = "",
    // Search will be ignored... if these params are passed in
    List<String>? categoryFks,
    List<String>? categoryFksExclude,
    List<String> walletFks = const [],
    required List<BudgetTransactionFilters>? budgetTransactionFilters,
    required List<String>? memberTransactionFilters,
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    SearchFilters? searchFilters,
    int? limit,
    Budget? budget,
  }) {
    final $CategoriesTable subCategories = alias(categories, 'subCategories');
    final $ObjectivesTable objectiveLoans = alias(objectives, 'objectiveLoans');

    // the date, which acts as the end point and everything before this day is inclusive
    // for onlyShowBasedOnTimeRange, but we don't want to include this day
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts in accountsByCurrency(
            accountsToTotal(allWallets, searchFilters?.walletPks), null)
        .entries) {
      final totalAmt =
          transactions.amount.sum(filter: transactions.paid.equals(true));
      final query = selectOnly(transactions)
        ..join([
          innerJoin(categories,
              categories.categoryPk.equalsExp(transactions.categoryFk)),
          leftOuterJoin(
            budgets,
            budgets.budgetPk.equalsExp(transactions.sharedReferenceBudgetPk),
          ),
          leftOuterJoin(
            objectives,
            objectives.objectivePk.equalsExp(transactions.objectiveFk),
          ),
          leftOuterJoin(
            objectiveLoans,
            objectiveLoans.objectivePk.equalsExp(transactions.objectiveLoanFk),
          ),
          leftOuterJoin(subCategories,
              subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
        ])
        ..addColumns([totalAmt])
        ..where(transactions.walletFk.isIn(accounts.value) &
            // If we use a budget time period,
            // Only calculate the net spending within that period!
            (end == null
                ? onlyShowBasedOnTimeRange(transactions, start, end, budget)
                : budget == null
                    // Does this need to be isSmallerThanValue?
                    ? transactions.dateCreated.isSmallerOrEqualValue(end)
                    : onlyShowBasedOnTimeRange(
                        transactions, start, end, budget)) &
            // Should match that of getTransactionCategoryWithDay
            onlyShowTransactionBasedOnSearchQuery(
              transactions,
              search,
              withCategories: true,
              joinedWithSubcategoriesTable: subCategories,
              withBudgets: true,
              withObjectives: true,
              joinedWithObjectiveLoans: objectiveLoans,
            ) &
            // Pass in the subcategories table so we can search name based on subcategory
            onlyShowIfFollowsSearchFilters(
              transactions,
              searchFilters,
              joinedWithSubcategoriesTable: subCategories,
              joinedWithObjectiveLoans: objectiveLoans,
              joinedWithBudgets: true,
              joinedWithCategories: true,
              joinedWithObjectives: true,
            ) &
            onlyShowIfFollowsFilters(transactions,
                budget: budget,
                budgetTransactionFilters: budgetTransactionFilters,
                memberTransactionFilters: memberTransactionFilters) &
            onlyShowBasedOnExcludedCategoryFks(
                transactions, categoryFksExclude) &
            (onlyShowBasedOnCategoryFks(
                    transactions, categoryFks, categoryFksExclude) |
                onlyShowBasedOnSubcategoryFks(transactions, categoryFks)) &
            onlyShowBasedOnWalletFks(transactions, walletFks) &
            onlyShowIfMember(transactions, member) &
            onlyShowIfNotExcludedFromBudget(transactions, budget?.budgetPk) &
            onlyShowIfCertainBudget(
                transactions, onlyShowTransactionsBelongingToBudgetPk));
      mergedStreams.add(query
          .map((row) =>
              (row.read(totalAmt) ?? 0) *
              (amountRatioToPrimaryCurrency(allWallets, accounts.key)))
          .watchSingle());
    }
    return totalDoubleStream(mergedStreams);
  }

  //get transactions that occurred on a given day and category
  Stream<List<TransactionWithCategory>> getTransactionCategoryWithDay(
    DateTime? start,
    DateTime? end, {
    String search = "",
    // Search will be ignored... if these params are passed in
    List<String>? categoryFks,
    List<String>? categoryFksExclude,
    List<String> walletFks = const [],
    required List<BudgetTransactionFilters>? budgetTransactionFilters,
    required List<String>? memberTransactionFilters,
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    SearchFilters? searchFilters,
    int? limit,
    Budget? budget,
    // Orders the list; null keeps date created, newest first.
    TransactionSort? sort,
  }) =>
      watchTransactionList(
        TransactionListFilter(
          start: start,
          end: end,
          search: search,
          categoryFks: categoryFks,
          categoryFksExclude: categoryFksExclude,
          walletFks: walletFks,
          budgetTransactionFilters: budgetTransactionFilters,
          memberTransactionFilters: memberTransactionFilters,
          member: member,
          onlyShowTransactionsBelongingToBudgetPk:
              onlyShowTransactionsBelongingToBudgetPk,
          searchFilters: searchFilters,
          budget: budget,
        ),
        limit: limit,
        sort: sort,
      );

  // The transactions that pass [filter], with what their rows show. With
  // [days], only those from the first to the last day of one of these ranges.
  Stream<List<TransactionWithCategory>> watchTransactionList(
    TransactionListFilter filter, {
    int? limit,
    TransactionSort? sort,
    List<DateTimeRange>? days,
  }) {
    final Budget? budget = filter.budget;
    final $CategoriesTable subCategories = alias(categories, 'subCategories');
    final $ObjectivesTable objectiveLoans = alias(objectives, 'objectiveLoans');
    final query = _transactionListQuery(
        filter, subCategories, objectiveLoans, sort, days)
      ..limit(limit ?? DEFAULT_LIMIT, offset: null);
    return query.watch().map((rows) => rows.map((row) {
          Transaction transaction = row.readTable(transactions);
          if (budget?.budgetPk != null &&
              transaction.budgetFksExclude != null &&
              transaction.budgetFksExclude?.contains(budget?.budgetPk) ==
                  true) {
            transaction = transaction.copyWith(paid: false);
          }
          return TransactionWithCategory(
            category: row.readTable(categories),
            transaction: transaction,
            budget: row.readTableOrNull(budgets),
            objective: row.readTableOrNull(objectives),
            subCategory: row.readTableOrNull(subCategories),
            objectiveLoan: row.readTableOrNull(objectiveLoans),
          );
        }).toList());
  }

  // Reads what the totals of a list need of each transaction that passes
  // [filter], newest first, without building its objects. With [chunk], each
  // query reads about that many, and a page can draw in between.
  Future<List<TransactionInList>> readTransactionsInList(
      TransactionListFilter filter,
      {int? chunk}) async {
    List<TransactionInList> entries = [];
    DateTime? until;
    int? limit = chunk;
    while (true) {
      final query = _transactionListQuery(
          filter,
          alias(categories, 'subCategories'),
          alias(objectives, 'objectiveLoans'),
          null,
          null,
          columns: [
            transactions.transactionPk,
            transactions.dateCreated,
            transactions.amount,
            transactions.walletFk,
            transactions.categoryFk,
            transactions.paid,
            transactions.originalAmount,
            transactions.originalCurrency,
            transactions.exchangeRate,
            transactions.exchangeRateCurrency,
          ]);
      if (until != null)
        query.where(transactions.dateCreated.isSmallerOrEqualValue(until));
      if (limit != null) query.limit(limit);
      // Plain values: drift takes ten times as long as the query to turn each
      // of them into its type.
      final GenerationContext context = query.constructQuery();
      final List<QueryRow> rows = await customSelect(context.sql, variables: [
        for (Object? value in context.boundVariables) Variable(value),
      ]).get();
      List<TransactionInList> read = [
        for (QueryRow row in rows)
          (
            pk: row.data["transactions.transaction_pk"] as String,
            date: DateTime.fromMillisecondsSinceEpoch(
                (row.data["transactions.date_created"] as int) * 1000),
            amount: (row.data["transactions.amount"] as num).toDouble(),
            walletFk: row.data["transactions.wallet_fk"] as String,
            categoryFk: row.data["transactions.category_fk"] as String,
            paid: row.data["transactions.paid"] == 1,
            originalAmount:
                (row.data["transactions.original_amount"] as num?)?.toDouble(),
            originalCurrency:
                row.data["transactions.original_currency"] as String?,
            exchangeRate:
                (row.data["transactions.exchange_rate"] as num?)?.toDouble(),
            exchangeRateCurrency:
                row.data["transactions.exchange_rate_currency"] as String?,
          ),
      ];
      if (limit == null || read.length < limit) return entries..addAll(read);
      // More transactions can have the time of the last one, so the next query
      // starts with that time.
      await Future<void>.delayed(Duration.zero);
      DateTime last = read.last.date;
      int whole = read.indexWhere((entry) => entry.date == last);
      if (whole == 0) {
        limit *= 2;
        continue;
      }
      entries.addAll(read.take(whole));
      until = last;
      limit = chunk;
    }
  }

  // The query of a list. With [columns], it reads only these.
  JoinedSelectStatement<HasResultSet, dynamic> _transactionListQuery(
    TransactionListFilter filter,
    $CategoriesTable subCategories,
    $ObjectivesTable objectiveLoans,
    TransactionSort? sort,
    List<DateTimeRange>? days, {
    List<Expression>? columns,
  }) {
    final List<Join> joins = [
      innerJoin(
          categories, categories.categoryPk.equalsExp(transactions.categoryFk)),
      leftOuterJoin(
        budgets,
        budgets.budgetPk.equalsExp(transactions.sharedReferenceBudgetPk),
      ),
      leftOuterJoin(
        objectives,
        objectives.objectivePk.equalsExp(transactions.objectiveFk),
      ),
      leftOuterJoin(
        objectiveLoans,
        objectiveLoans.objectivePk.equalsExp(transactions.objectiveLoanFk),
      ),
      leftOuterJoin(subCategories,
          subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
    ];
    return (columns == null
        ? select(transactions).join(joins)
        : (selectOnly(transactions)
          ..join(joins)
          ..addColumns(columns)))
      ..orderBy([
        // This will bring unpaid transactions to the top of the list
        // Before it brought it to the top of the day, but now
        // This returns all transactions within a time range
        // (t) => OrderingTerm(
        //       expression: (t.type
        //                   .equalsValue(TransactionSpecialType.repetitive) |
        //               t.type.equalsValue(
        //                   TransactionSpecialType.subscription) |
        //               t.type.equalsValue(TransactionSpecialType.upcoming)) &
        //           t.paid.equals(false),
        //       mode: OrderingMode.desc,
        //     ),
        ...transactionListOrder(sort ?? TransactionSort.defaultSort),
      ])
      ..where((days == null
              ? const Constant(true)
              : Expression.or([
                  // Plain bounds, so that the index on the dates finds the days.
                  for (DateTimeRange range in days)
                    transactions.dateCreated.isBiggerOrEqualValue(range.start.justDay()) &
                        transactions.dateCreated.isSmallerThanValue(range.end.justDay(dayOffset: 1)),
                ])) &
        // Should match that of getTransactionCategoryWithDay
        onlyShowTransactionBasedOnSearchQuery(transactions, filter.search,
                withCategories: true,
                joinedWithSubcategoriesTable: subCategories,
                withBudgets: true,
                withObjectives: true,
                joinedWithObjectiveLoans: objectiveLoans) &
            // Pass in the subcategories table so we can search name based on subcategory
            onlyShowIfFollowsSearchFilters(
              transactions,
              filter.searchFilters,
              joinedWithSubcategoriesTable: subCategories,
              joinedWithBudgets: true,
              joinedWithCategories: true,
              joinedWithObjectives: true,
              joinedWithObjectiveLoans: objectiveLoans,
            ) &
            onlyShowIfFollowsFilters(transactions,
                budget: filter.budget,
                budgetTransactionFilters: filter.budgetTransactionFilters,
                memberTransactionFilters: filter.memberTransactionFilters) &
            onlyShowBasedOnTimeRange(transactions, filter.start, filter.end, filter.budget) &
            onlyShowBasedOnExcludedCategoryFks(
                transactions, filter.categoryFksExclude) &
            (onlyShowBasedOnCategoryFks(
                    transactions, filter.categoryFks, filter.categoryFksExclude) |
                onlyShowBasedOnSubcategoryFks(transactions, filter.categoryFks)) &
            onlyShowBasedOnWalletFks(transactions, filter.walletFks) &
            onlyShowIfMember(transactions, filter.member) &
            //onlyShowIfNotExcludedFromBudget(transactions, budget?.budgetPk) &
            onlyShowIfCertainBudget(
                transactions, filter.onlyShowTransactionsBelongingToBudgetPk),
      );
  }

  // Returns the ordering terms of getTransactionCategoryWithDay for [sort].
  // The query must join the categories table. Amount compares absolute values,
  // in each transaction's own currency. Title compares the shown title: the
  // name, or the category's name when the name is blank. Date created, newest
  // first, breaks ties.
  List<OrderingTerm> transactionListOrder(TransactionSort sort) {
    OrderingMode mode = sort.descending ? OrderingMode.desc : OrderingMode.asc;
    List<OrderingTerm> newestFirst = [
      OrderingTerm.desc(transactions.dateCreated),
      OrderingTerm.desc(transactions.dateTimeModified),
    ];
    switch (sort.field) {
      case TransactionSortField.dateCreated:
        return [
          OrderingTerm(expression: transactions.dateCreated, mode: mode),
          OrderingTerm(expression: transactions.dateTimeModified, mode: mode),
        ];
      case TransactionSortField.dateModified:
        return [
          OrderingTerm(expression: transactions.dateTimeModified, mode: mode),
          ...newestFirst,
        ];
      case TransactionSortField.amount:
        return [
          OrderingTerm(expression: transactions.amount.abs(), mode: mode),
          ...newestFirst,
        ];
      case TransactionSortField.title:
        Expression<String> shownTitle = CaseWhenExpression<String>(
          cases: [
            CaseWhen(transactions.name.trim().equals(""),
                then: categories.name),
          ],
          orElse: transactions.name,
        );
        return [
          OrderingTerm(expression: shownTitle.lower(), mode: mode),
          ...newestFirst,
        ];
    }
  }

  // Returns the Calendar's totals per local day for the transactions from
  // [start] to [end], both days included, that pass [searchFilters]. The joins
  // and filters match getTransactionCategoryWithDay, so a day's totals cover
  // the transactions its list shows. Amounts are converted to the primary
  // currency.
  Stream<Map<DateTime, CalendarDayTotal>> watchCalendarDayTotals({
    required AllWallets allWallets,
    required DateTime start,
    required DateTime end,
    SearchFilters? searchFilters,
  }) {
    final Expression<double> convertedAmount = anyAccountAmountIn(
        this, transactions, allWallets, primaryCurrency(allWallets));
    final $CategoriesTable subCategories = alias(categories, 'subCategories');
    final $ObjectivesTable objectiveLoans = alias(objectives, 'objectiveLoans');
    final query = selectOnly(transactions)
      ..join([
        innerJoin(categories,
            categories.categoryPk.equalsExp(transactions.categoryFk)),
        leftOuterJoin(
          budgets,
          budgets.budgetPk.equalsExp(transactions.sharedReferenceBudgetPk),
        ),
        leftOuterJoin(
          objectives,
          objectives.objectivePk.equalsExp(transactions.objectiveFk),
        ),
        leftOuterJoin(
          objectiveLoans,
          objectiveLoans.objectivePk.equalsExp(transactions.objectiveLoanFk),
        ),
        leftOuterJoin(subCategories,
            subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
      ])
      ..addColumns([
        convertedAmount,
        transactions.dateCreated,
        transactions.amount,
        transactions.walletFk,
        transactions.categoryFk,
        transactions.paid,
      ])
      ..where(
        onlyShowIfFollowsSearchFilters(
              transactions,
              searchFilters,
              joinedWithSubcategoriesTable: subCategories,
              joinedWithBudgets: true,
              joinedWithCategories: true,
              joinedWithObjectives: true,
              joinedWithObjectiveLoans: objectiveLoans,
            ) &
            onlyShowBasedOnTimeRange(transactions, start, end, null),
      );
    return query.watch().map((rows) => groupCalendarDayTotals(
          rows.map((row) => CalendarTransactionRow(
                date: row.read(transactions.dateCreated)!,
                amount: row.read(convertedAmount) ?? 0,
                walletFk: row.read(transactions.walletFk) ?? "0",
                categoryFk: row.read(transactions.categoryFk) ?? "",
                paid: row.read(transactions.paid) ?? false,
              )),
          // The amounts are already in the primary currency.
          (String walletFk) => 1,
        ));
  }

  Expression<bool> isOnDay(
      GeneratedColumn<DateTime> dateColumn, DateTime date) {
    return dateColumn.isBetweenValues(date.justDay(),
        date.justDay(dayOffset: 1).subtract(Duration(milliseconds: 1)));
  }

  Stream<RangeValues> getHighestLowestAmount(SearchFilters searchFilters) {
    final max = transactions.amount.max();
    final min = transactions.amount.min();
    final query = selectOnly(transactions)
      ..where(onlyShowIfFollowsSearchFilters(
        transactions,
        searchFilters,
        joinedWithBudgets: false,
        joinedWithCategories: false,
        joinedWithObjectives: false,
        joinedWithSubcategoriesTable: null,
        joinedWithObjectiveLoans: null,
      ))
      ..addColumns([max, min]);
    return query
        .map((row) => RangeValues(row.read(min) ?? 0, row.read(max) ?? 0))
        .watchSingle();
  }

  // Unused
  Stream<List<DateTime?>> getUniqueDates({
    required DateTime? start,
    required DateTime? end,
    String search = "",
    // Search will be ignored... if these params are passed in
    List<String>? categoryFks,
    List<String>? categoryFksExclude,
    List<String> walletFks = const [],
    bool? income,
    required List<BudgetTransactionFilters>? budgetTransactionFilters,
    required List<String>? memberTransactionFilters,
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    Budget? budget,
    int? limit,
    SearchFilters? searchFilters,
  }) {
    DateTime? startDate = start == null ? null : start.justDay();
    DateTime? endDate = end == null ? null : end.justDay();
    final $CategoriesTable subCategories = alias(categories, 'subCategories');

    final query = selectOnly(transactions, distinct: true)
      ..join([
        leftOuterJoin(categories,
            categories.categoryPk.equalsExp(transactions.categoryFk)),
        leftOuterJoin(subCategories,
            subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
      ])
      ..orderBy([OrderingTerm.desc(transactions.dateCreated)])
      ..where(
        onlyShowTransactionBasedOnSearchQuery(transactions, search,
                withCategories: true,
                joinedWithSubcategoriesTable: subCategories,
                joinedWithObjectiveLoans: null) &
            onlyShowIfFollowsSearchFilters(
              transactions,
              searchFilters,
              joinedWithCategories: true,
              joinedWithSubcategoriesTable: subCategories,
              joinedWithBudgets: false,
              joinedWithObjectives: false,
              joinedWithObjectiveLoans: null,
            ) &
            onlyShowIfFollowsFilters(transactions,
                budget: budget,
                budgetTransactionFilters: budgetTransactionFilters,
                memberTransactionFilters: memberTransactionFilters) &
            onlyShowBasedOnTimeRange(transactions, startDate, endDate, budget) &
            onlyShowBasedOnExcludedCategoryFks(
                transactions, categoryFksExclude) &
            (onlyShowBasedOnCategoryFks(
                    transactions, categoryFks, categoryFksExclude) |
                onlyShowBasedOnSubcategoryFks(transactions, categoryFks)) &
            onlyShowBasedOnWalletFks(transactions, walletFks) &
            onlyShowBasedOnIncome(transactions, income) &
            onlyShowIfMember(transactions, member) &
            onlyShowIfNotExcludedFromBudget(transactions, budget?.budgetPk) &
            onlyShowIfCertainBudget(
                transactions, onlyShowTransactionsBelongingToBudgetPk),
      )
      ..addColumns([transactions.dateCreated])
      ..where(transactions.dateCreated.isNotNull())
      ..limit(limit ?? DEFAULT_LIMIT, offset: null);

    if (limit == null)
      return query.map((row) => row.read(transactions.dateCreated)).watch();
    else
      return query
          .map((row) => row.read(transactions.dateCreated))
          .watch()
          .map((list) => list.reversed.toList());
  }

  Future<List<String?>> getUniqueCurrenciesFromWallets() {
    final query = selectOnly(wallets, distinct: true)
      ..addColumns([wallets.currency])
      ..where(wallets.currency.isNotNull());

    return query.map((row) => row.read(wallets.currency)).get();
  }

  // Stream<List<TransactionWithCategory>> getTransactionCategoryWithMonth(
  //   DateTime date, {
  //   String search = "",
  //   // Search will be ignored... if these params are passed in
  //   List<String> categoryFks = const [],
  // }) {
  //   JoinedSelectStatement<HasResultSet, dynamic> query;
  //   if (categoryFks.length > 0) {
  //     query = (select(transactions)
  //           ..where((tbl) {
  //             final dateCreated = tbl.dateCreated;
  //             return isOnDay(dateCreated, date) &
  //                 tbl.categoryFk.isIn(categoryFks);
  //           }))
  //         .join([
  //       leftOuterJoin(categories,
  //           categories.categoryPk.equalsExp(transactions.categoryFk))
  //     ]);
  //   } else if (search == "") {
  //     query = (select(transactions)
  //           ..where((tbl) {
  //             final dateCreated = tbl.dateCreated;
  //             return isOnDay(dateCreated, date);
  //           }))
  //         .join([
  //       leftOuterJoin(categories,
  //           categories.categoryPk.equalsExp(transactions.categoryFk))
  //     ]);
  //   } else {
  //     query = ((select(transactions)
  //           ..where((tbl) {
  //             final dateCreated = tbl.dateCreated;
  //             return isOnDay(dateCreated, date);
  //           }))
  //         .join([
  //       innerJoin(categories,
  //           categories.categoryPk.equalsExp(transactions.categoryFk))
  //     ]))
  //       ..where(categories.name.lower().like("%" + search.toLowerCase() + "%") |
  //           transactions.name.like("%" + search + "%"));
  //   }

  //   return query.watch().map((rows) => rows.map((row) {
  //         return TransactionWithCategory(
  //             category: row.readTable(categories),
  //             transaction: row.readTable(transactions));
  //       }).toList());
  // }

  //get the days that a transaction occurs on, specify search term, categories, or time period to list these
  // Stream<List<DateTime?>> watchDatesOfTransaction(
  //     {DateTime? startDate,
  //     DateTime? endDate,
  //     String search = "",
  //     // Search will be ignored... if these params are passed in
  //     List<String> categoryFks = const []}) {
  //   if (categoryFks.length > 0) {
  //     final query = (select(transactions)
  //       ..where((tbl) {
  //         if (startDate != null && endDate != null) {
  //           return tbl.dateCreated.isBiggerOrEqualValue(startDate) &
  //               tbl.dateCreated.isSmallerOrEqualValue(endDate) &
  //               tbl.categoryFk.isIn(categoryFks);
  //         } else {
  //           return tbl.categoryFk.isIn(categoryFks);
  //         }
  //       })
  //       ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]));
  //     DateTime previousDate = DateTime.now();
  //     return query.map((tbl) {
  //       DateTime currentDate = tbl.dateCreated.justDay();
  //       if (previousDate != currentDate) {
  //         previousDate = currentDate;
  //         return currentDate;
  //       } else {
  //         previousDate = currentDate;
  //         return null;
  //       }
  //     }).watch();
  //   } else if (search == "") {
  //     final query = (select(transactions)
  //       ..where((tbl) {
  //         if (startDate != null && endDate != null) {
  //           return tbl.dateCreated.isBiggerOrEqualValue(startDate) &
  //               tbl.dateCreated.isSmallerOrEqualValue(endDate);
  //         } else {
  //           return tbl.walletFk.isNotNull();
  //         }
  //       })
  //       ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]));
  //     DateTime previousDate = DateTime.now();
  //     return query.map((tbl) {
  //       DateTime currentDate = tbl.dateCreated.justDay();
  //       if (previousDate != currentDate) {
  //         previousDate = currentDate;
  //         return currentDate;
  //       } else {
  //         previousDate = currentDate;
  //         return null;
  //       }
  //     }).watch();
  //   } else {
  //     final query = ((select(transactions)
  //           ..where((tbl) {
  //             if (startDate != null && endDate != null) {
  //               return tbl.dateCreated.isBiggerOrEqualValue(startDate) &
  //                   tbl.dateCreated.isSmallerOrEqualValue(endDate);
  //             } else {
  //               return tbl.walletFk.isNotNull();
  //             }
  //           })
  //           ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)]))
  //         .join([
  //       innerJoin(categories,
  //           categories.categoryPk.equalsExp(transactions.categoryFk))
  //     ]))
  //       ..where(categories.name.lower().like("%" + search.toLowerCase() + "%") |
  //           transactions.name.like("%" + search + "%"));
  //     DateTime previousDate = DateTime.now();
  //     return query.watch().map((rows) => rows.map((row) {
  //           DateTime currentDate = row.readTable(transactions).dateCreated.justDay();
  //           if (previousDate != currentDate) {
  //             previousDate = currentDate;
  //             return currentDate;
  //           } else {
  //             previousDate = currentDate;
  //             return null;
  //           }
  //         }).toList());
  //   }
  // }

  //watch all transactions sorted by date
  Stream<List<Transaction>> watchAllTransactions(
      {int? limit, DateTime? startDate, DateTime? endDate}) {
    return (select(transactions)
          ..where((tbl) {
            if (startDate != null && endDate != null) {
              return tbl.dateCreated.isBiggerOrEqualValue(startDate) &
                  tbl.dateCreated.isSmallerOrEqualValue(endDate);
            } else {
              return tbl.walletFk.isNotNull();
            }
          })
          ..orderBy([(b) => OrderingTerm.desc(b.dateCreated)])
          ..limit(limit ?? DEFAULT_LIMIT))
        .watch();
  }

  // This gets all overdue subscription transactions
  (Stream<List<Transaction>>, Future<List<Transaction>>) getAllSubscriptions() {
    final query = select(transactions)
      ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)])
      ..where(
        (transaction) =>
            transactions.paid.equals(false) &
            transactions.type
                .equals(TransactionSpecialType.subscription.index) &
            transactions.skipPaid.equals(false),
      );
    return (query.watch(), FutureOnDemand(query.get));
  }

  // This gets all overdue upcoming transactions
  (Stream<List<Transaction>>, Future<List<Transaction>>)
      getAllOverdueUpcomingTransactions() {
    final query = select(transactions)
      ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)])
      ..where(
        (transaction) =>
            transactions.paid.equals(false) &
            transactions.type.equals(TransactionSpecialType.upcoming.index) &
            transactions.skipPaid.equals(false),
      );
    return (query.watch(), FutureOnDemand(query.get));
  }

  // This gets all overdue repetitive transactions
  (Stream<List<Transaction>>, Future<List<Transaction>>)
      getAllOverdueRepetitiveTransactions() {
    final query = select(transactions)
      ..orderBy([(t) => OrderingTerm.asc(t.dateCreated)])
      ..where(
        (transaction) =>
            transactions.paid.equals(false) &
            transactions.type.equals(TransactionSpecialType.repetitive.index) &
            transactions.skipPaid.equals(false),
      );
    return (query.watch(), FutureOnDemand(query.get));
  }

  // This only gets upcoming transactions that are past the current time
  Future<List<Transaction>> getAllUpcomingTransactions(
      {int? limit, DateTime? startDate, DateTime? endDate}) {
    final query = select(transactions)
      ..orderBy([(b) => OrderingTerm.asc(b.dateCreated)])
      ..where((transaction) =>
          transactions.skipPaid.equals(false) &
          transactions.paid.equals(false) &
          transactions.dateCreated
              .isBiggerThanValue(startDate ?? DateTime.now()) &
          transactions.dateCreated.isSmallerThanValue(
              endDate ?? DateTime.now().add(Duration(days: 1000))) &
          (transactions.type.equals(TransactionSpecialType.subscription.index) |
              transactions.type
                  .equals(TransactionSpecialType.repetitive.index) |
              transactions.type.equals(TransactionSpecialType.upcoming.index)));
    return query.get();
  }

  Stream<List<Transaction>> watchAllUpcomingTransactions(String? searchString,
      {int? limit, DateTime? startDate, DateTime? endDate, bool? isIncome}) {
    final query = select(transactions)
      ..orderBy([(b) => OrderingTerm.asc(b.dateCreated)])
      ..where((transactions) =>
          onlyShowBasedOnIncome(transactions, isIncome) &
          transactions.skipPaid.equals(false) &
          transactions.paid.equals(false) &
          transactions.dateCreated
              .isBiggerThanValue(startDate ?? DateTime.now()) &
          transactions.dateCreated.isSmallerThanValue(
              endDate ?? DateTime.now().add(Duration(days: 1000))) &
          (transactions.type.equals(TransactionSpecialType.subscription.index) |
              transactions.type
                  .equals(TransactionSpecialType.repetitive.index) |
              transactions.type.equals(TransactionSpecialType.upcoming.index)));
    return query.watch();
  }

  Stream<List<Transaction>> watchAllOverdueUpcomingTransactions(
      bool? isOverdueTransactions,
      {int? limit,
      String? searchString}) {
    final $CategoriesTable subCategories = alias(categories, 'subCategories');
    final query = select(transactions).join([
      innerJoin(
          categories, categories.categoryPk.equalsExp(transactions.categoryFk)),
      leftOuterJoin(subCategories,
          subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
    ])
      ..orderBy([OrderingTerm.asc(transactions.dateCreated)])
      ..where(onlyShowTransactionBasedOnSearchQuery(
            transactions,
            searchString,
            withCategories: true,
            joinedWithSubcategoriesTable: subCategories,
            joinedWithObjectiveLoans: null,
          ) &
          transactions.skipPaid.equals(false) &
          transactions.paid.equals(false) &
          (isOverdueTransactions == null
              ? Constant(true)
              : isOverdueTransactions == true
                  ? transactions.dateCreated.isSmallerThanValue(DateTime.now())
                  : transactions.dateCreated
                      .isBiggerThanValue(DateTime.now())) &
          (transactions.type.equals(TransactionSpecialType.subscription.index) |
              transactions.type
                  .equals(TransactionSpecialType.repetitive.index) |
              transactions.type.equals(TransactionSpecialType.upcoming.index)));

    return query.map((row) => row.readTable(transactions)).watch();
  }

  //get dates of all transactions in the month and year
  Stream<List<DateTime>> getTransactionDays(DateTime date) {
    final query = (select(transactions)
      ..where((tbl) {
        final dateCreated = tbl.dateCreated;
        return dateCreated.year.equals(date.year) &
            dateCreated.month.equals(date.month);
      }));

    return query.map((tbl) => tbl.dateCreated.justDay()).watch();
  }

  // watch all labels in a category (if given)
  // Stream<List<TransactionLabel>> watchAllLabelsInCategory(int? categoryPk) {
  //   return (categoryPk != null
  //           ? (select(labels)
  //             ..where((label) => label.categoryFk.equals(categoryPk)))
  //           : select(labels))
  //       .watch();
  // }

  // // watch all labels grouped by all category
  // Stream<List<TypedResult>> watchAllLabelsGroupedByCategory() {
  //   return (select(categories).join([
  //     innerJoin(labels, labels.categoryFk.equalsExp(categories.categoryPk))
  //   ])
  //         ..groupBy([categories.categoryPk]))
  //       .watch();
  // }

  // watch all budgets that have been created
  Stream<List<Budget>> watchAllBudgets({
    String? searchFor,
    int? limit,
    int? offset,
    bool hideArchived = false,
    bool archivedLast = false,
  }) {
    return (select(budgets)
          ..where((b) =>
              (hideArchived == true
                  ? b.archived.equals(false)
                  : Constant(true)) &
              (searchFor == null
                  ? Constant(true)
                  : b.name.matchesSearch(searchFor)))
          ..orderBy([
            if (archivedLast) (b) => OrderingTerm.asc(b.archived),
            (b) => OrderingTerm.asc(b.order)
          ])
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .watch();
  }

  List<TransactionAssociatedTitleWithCategory>
      removeDuplicateTransactionAssociatedTitleWithCategory(
    List<TransactionAssociatedTitleWithCategory> inputList,
  ) {
    Set<String> uniqueTitlePks = Set<String>();
    List<TransactionAssociatedTitleWithCategory> result = [];

    for (TransactionAssociatedTitleWithCategory associatedTitleWithCategory
        in inputList) {
      if (uniqueTitlePks
          .add(associatedTitleWithCategory.title.associatedTitlePk)) {
        result.add(associatedTitleWithCategory);
      }
    }

    return result;
  }

  // Returns the associated titles, and then the categories, whose name holds the given title. The
  // suggestions while the user types ignore diacritics. What the app looks up by itself, such as whether a
  // title exists already, passes false for ignoreDiacritics and keeps "Cafe" and "Café" apart.
  Future<List<TransactionAssociatedTitleWithCategory>>
      getSimilarAssociatedTitles({
    required String title,
    List<String> excludeTitles = const [],
    int? limit,
    int? offset,
    bool alsoSearchCategories = true,
    bool tryToCompleteSearch = false,
    bool ignoreDiacritics = true,
  }) async {
    limit = limit ?? DEFAULT_LIMIT;
    Expression<bool> holdsTitle(Expression<String> name) => ignoreDiacritics
        ? name.matchesSearch(title)
        : name.collate(Collate.noCase).like("%" + title + "%");

    List<TransactionAssociatedTitleWithCategory> list =
        (await (select(associatedTitles).join([
      innerJoin(categories,
          categories.categoryPk.equalsExp(associatedTitles.categoryFk)),
    ])
                  ..where(holdsTitle(associatedTitles.title) &
                      associatedTitles.title.isNotIn(excludeTitles) &
                      associatedTitles.archived.equals(false) &
                      categories.archived.equals(false))
                  // Group by happens before the orderby,
                  // so we get titles with the least order if they are grouped
                  // Therefore we cannot use group by
                  //..groupBy([associatedTitles.title])
                  // Remove duplicate title titles only if not searching categories
                  ..orderBy([OrderingTerm.desc(associatedTitles.order)])
                  ..limit(limit, offset: offset ?? DEFAULT_OFFSET))
                .get())
            .map((rows) {
      return TransactionAssociatedTitleWithCategory(
        title: rows.readTable(associatedTitles),
        category: rows.readTable(categories),
        type: TitleType.TitleExists,
      );
    }).toList();

    if (list.length > limit) return list;
    if (limit - list.length < 0)
      limit = 0;
    else
      limit = limit - list.length;

    // Search based on individual words
    if (tryToCompleteSearch)
      list.addAll((await (select(associatedTitles).join([
        innerJoin(categories,
            categories.categoryPk.equalsExp(associatedTitles.categoryFk)),
      ])
                ..where(associatedTitles.title.foldedForSearch
                        .isIn(foldForSearch(title).split(" ")) &
                    associatedTitles.archived.equals(false) &
                    categories.archived.equals(false))
                ..orderBy([OrderingTerm.desc(associatedTitles.order)])
                ..limit(limit, offset: offset ?? DEFAULT_OFFSET))
              .get())
          .map((rows) {
        TransactionAssociatedTitle foundTitle =
            rows.readTable(associatedTitles);
        return TransactionAssociatedTitleWithCategory(
          title: foundTitle.copyWith(
              title: completePartialTitle(title, foundTitle.title)),
          category: rows.readTable(categories),
          type: TitleType.PartialTitleExists,
          partialTitleString: foundTitle.title,
        );
      }).toList());

    if (list.length > limit)
      return removeDuplicateTransactionAssociatedTitleWithCategory(list);
    if (limit - list.length < 0)
      limit = 0;
    else
      limit = limit - list.length;

    // // Search based on last word, complete last word
    // String? lastWord = title.split(" ").lastOrNull;
    // if (lastWord != null && lastWord.trim() != "" && lastWord.length > 1)
    //   list.addAll((await (select(associatedTitles).join([
    //     innerJoin(categories,
    //         categories.categoryPk.equalsExp(associatedTitles.categoryFk)),
    //   ])
    //             ..where(associatedTitles.title
    //                 .collate(Collate.noCase)
    //                 .like("%" + lastWord + "%"))
    //             ..orderBy([OrderingTerm.desc(associatedTitles.order)])
    //             ..limit(limit, offset: offset ?? DEFAULT_OFFSET))
    //           .get())
    //       .map((rows) {
    //     TransactionAssociatedTitle foundTitle =
    //         rows.readTable(associatedTitles);
    //     return TransactionAssociatedTitleWithCategory(
    //       title: foundTitle.copyWith(
    //           title: completePartialTitle(title, foundTitle.title)),
    //       category: rows.readTable(categories),
    //       type: TitleType.PartialTitleExists,
    //       partialTitleString: foundTitle.title,
    //     );
    //   }).toList());

    // if (alsoSearchCategories == false || list.length > limit)
    //   return removeDuplicateTransactionAssociatedTitleWithCategory(list);
    // if (limit - list.length < 0)
    //   limit = 0;
    // else
    //   limit = limit - list.length;

    // Search category names
    if (alsoSearchCategories)
      list.addAll((await (select(categories)
                ..where((c) =>
                    holdsTitle(c.name) & c.archived.equals(false))
                ..orderBy([
                  (c) => OrderingTerm.asc(c.mainCategoryPk),
                  (c) => OrderingTerm.asc(c.order),
                ])
                ..limit(limit, offset: offset ?? DEFAULT_OFFSET))
              .get())
          .map((TransactionCategory category) {
        return TransactionAssociatedTitleWithCategory(
          title: TransactionAssociatedTitle(
            archived: false,
            associatedTitlePk: "-1",
            categoryFk: category.categoryPk,
            title: category.name,
            dateCreated: category.dateCreated,
            order: -1,
            isExactMatch: false,
          ),
          category: category,
          type: category.mainCategoryPk == null
              ? TitleType.CategoryName
              : TitleType.SubCategoryName,
        );
      }).toList());

    return removeDuplicateTransactionAssociatedTitleWithCategory(list);
  }

  // Returns the typed text with each word that is the title, apart from case and diacritics, written as the
  // title is.
  String completePartialTitle(String typedText, String titleText) {
    String folded = foldForSearch(titleText);
    return [
      for (String word in typedText.split(" "))
        foldForSearch(word) == folded ? titleText : word
    ].join(" ");
  }

  (Stream<List<TransactionWallet>>, Future<List<TransactionWallet>>)
      getAllPinnedWallets(HomePageWidgetDisplay homePageWidgetDisplay) {
    final query = (select(wallets)
      ..where((tbl) => tbl.homePageWidgetDisplay
          .contains(homePageWidgetDisplay.index.toString()))
      ..orderBy([(b) => OrderingTerm.asc(b.order)]));
    return (query.watch(), FutureOnDemand(query.get));
  }

  // watch all budgets that have been created that are pinned
  (Stream<List<Budget>>, Future<List<Budget>>) getAllPinnedBudgets(
      {int? limit, int? offset}) {
    final query = (select(budgets)
      ..where((tbl) => tbl.pinned.equals(true))
      ..orderBy([(b) => OrderingTerm.asc(b.order)])
      ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET));
    return (query.watch(), FutureOnDemand(query.get));
  }

  (Stream<List<Objective>>, Future<List<Objective>>) getAllPinnedObjectives(
      {int? limit,
      int? offset,
      required ObjectiveType objectiveType,
      bool? showDifferenceLoans}) {
    final query = (select(objectives)
      ..where((tbl) =>
          (showDifferenceLoans == null
              ? Constant(true)
              : getIsDifferenceOnlyLoanFromTable(tbl)
                  .equals(showDifferenceLoans)) &
          tbl.type.equals(objectiveType.index) &
          tbl.pinned.equals(true))
      ..orderBy([(b) => OrderingTerm.asc(b.order)])
      ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET));
    return (query.watch(), FutureOnDemand(query.get));
  }

  Stream<Budget> getBudget(String budgetPk) {
    return (select(budgets)..where((b) => b.budgetPk.equals(budgetPk)))
        .watchSingle();
  }

  Stream<Objective> getObjective(String objectivePk) {
    return (select(objectives)..where((o) => o.objectivePk.equals(objectivePk)))
        .watchSingle();
  }

  Stream<TransactionWallet> getWallet(String walletPk) {
    return (select(wallets)..where((w) => w.walletPk.equals(walletPk)))
        .watchSingle();
  }

  Future<int> getAmountOfBudgets() async {
    return (await select(budgets).get()).length;
  }

  Future<List<Transaction>> getAllPreviewTransactions() {
    return (select(transactions)
          ..where((tbl) =>
              tbl.methodAdded.equalsValue(MethodAdded.preview) &
              tbl.methodAdded.isNotNull()))
        .get();
  }

  Future moveBudget(String budgetPk, int newPosition, int oldPosition) async {
    List<Budget> budgetsList = await (select(budgets)
          ..orderBy([(b) => OrderingTerm.asc(b.order)]))
        .get();

    await batch((batch) {
      if (newPosition > oldPosition) {
        for (Budget budget in budgetsList) {
          batch.update(
            budgets,
            BudgetsCompanion(
              order: Value(budget.order - 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (b) =>
                b.budgetPk.equals(budget.budgetPk) &
                b.order.isBiggerOrEqualValue(oldPosition) &
                b.order.isSmallerOrEqualValue(newPosition),
          );
        }
      } else {
        for (Budget budget in budgetsList) {
          batch.update(
            budgets,
            BudgetsCompanion(
              order: Value(budget.order + 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (b) =>
                b.budgetPk.equals(budget.budgetPk) &
                b.order.isBiggerOrEqualValue(newPosition) &
                b.order.isSmallerOrEqualValue(oldPosition),
          );
        }
      }
      batch.update(
        budgets,
        BudgetsCompanion(
          order: Value(newPosition),
          dateTimeModified: Value(DateTime.now()),
        ),
        where: (b) => b.budgetPk.equals(budgetPk),
      );
    });
  }

  Future moveObjective(String objectivePk, int newPosition, int oldPosition,
      {required ObjectiveType objectiveType}) async {
    List<Objective> objectivesList = await (select(objectives)
          ..where((t) => t.type.equals(objectiveType.index))
          ..orderBy([(b) => OrderingTerm.asc(b.order)]))
        .get();

    await batch((batch) {
      if (newPosition > oldPosition) {
        for (Objective objective in objectivesList) {
          batch.update(
            objectives,
            ObjectivesCompanion(
              order: Value(objective.order - 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (b) =>
                b.objectivePk.equals(objective.objectivePk) &
                b.order.isBiggerOrEqualValue(oldPosition) &
                b.order.isSmallerOrEqualValue(newPosition),
          );
        }
      } else {
        for (Objective objective in objectivesList) {
          batch.update(
            objectives,
            ObjectivesCompanion(
              order: Value(objective.order + 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (b) =>
                b.objectivePk.equals(objective.objectivePk) &
                b.order.isBiggerOrEqualValue(newPosition) &
                b.order.isSmallerOrEqualValue(oldPosition),
          );
        }
      }
      batch.update(
        objectives,
        ObjectivesCompanion(
          order: Value(newPosition),
          dateTimeModified: Value(DateTime.now()),
        ),
        where: (b) => b.objectivePk.equals(objectivePk),
      );
    });
  }

  Future<bool> shiftBudgets(int direction, int pastIndexIncluding) async {
    List<Budget> budgetsList = await (select(budgets)
          ..orderBy([(b) => OrderingTerm.asc(b.order)]))
        .get();
    if (direction == -1 || direction == 1) {
      for (Budget budget in budgetsList) {
        await (update(budgets)
              ..where(
                (b) =>
                    b.order.isBiggerOrEqualValue(pastIndexIncluding) &
                    b.budgetPk.equals(budget.budgetPk),
              ))
            .write(
          BudgetsCompanion(
            order: Value(budget.order + direction),
            dateTimeModified: Value(DateTime.now()),
          ),
        );
      }
    } else {
      return false;
    }
    return true;
  }

  Future<bool> shiftObjectives(int direction, int pastIndexIncluding,
      {required ObjectiveType objectiveType}) async {
    List<Objective> objectivesList = await (select(objectives)
          ..where((t) => t.type.equals(objectiveType.index))
          ..orderBy([(b) => OrderingTerm.asc(b.order)]))
        .get();
    if (direction == -1 || direction == 1) {
      for (Objective objective in objectivesList) {
        await (update(objectives)
              ..where(
                (b) =>
                    b.order.isBiggerOrEqualValue(pastIndexIncluding) &
                    b.objectivePk.equals(objective.objectivePk),
              ))
            .write(
          ObjectivesCompanion(
            order: Value(objective.order + direction),
            dateTimeModified: Value(DateTime.now()),
          ),
        );
      }
    } else {
      return false;
    }
    return true;
  }

  Future<Map<String, TransactionCategory>> getAllCategoriesIndexed() async {
    List<TransactionCategory> allCategories = (await ((select(categories)
          ..orderBy([(w) => OrderingTerm.asc(w.order)]))
        .get()));
    Map<String, TransactionCategory> indexedByPk = {
      for (TransactionCategory category in allCategories)
        category.categoryPk: category,
    };
    return indexedByPk;
  }

  Stream<AllWallets> watchAllWalletsIndexed() {
    return (select(wallets)..orderBy([(w) => OrderingTerm.asc(w.order)]))
        .watch()
        .map((wallets) {
      Map<String, TransactionWallet> indexedByPk = {
        for (TransactionWallet wallet in wallets) wallet.walletPk: wallet,
      };
      return AllWallets(
        list: wallets,
        indexedByPk: indexedByPk,
      );
    });
  }

  Stream<List<TransactionWallet>> watchAllWallets(
      {String? searchFor, int? limit, int? offset}) {
    return (select(wallets)
          ..where((w) => (searchFor == null
              ? Constant(true)
              : w.name.matchesSearch(searchFor)))
          ..orderBy([(w) => OrderingTerm.asc(w.order)])
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .watch();
  }

  Stream<List<WalletWithDetails>> watchAllWalletsWithDetails(
      {String? searchFor,
      HomePageWidgetDisplay? homePageWidgetDisplay,
      bool mergeLikeCurrencies = false,
      bool hideArchived = false}) {
    JoinedSelectStatement<HasResultSet, dynamic> query;
    final totalCount = transactions.transactionPk.count();
    final totalSpent =
        transactions.amount.sum(filter: transactions.paid.equals(true));
    query = (select(wallets)
          ..where((w) => ((hideArchived
                  ? w.archived.equals(false)
                  : Constant(true)) &
              (homePageWidgetDisplay != null
                  ? w.homePageWidgetDisplay
                      .contains(homePageWidgetDisplay.index.toString())
                  : Constant(true)) &
              (searchFor == null
                  ? Constant(true)
                  : w.name.matchesSearch(searchFor))))
          ..orderBy([(w) => OrderingTerm.asc(w.order)]))
        .join([
      leftOuterJoin(
          transactions, transactions.walletFk.equalsExp(wallets.walletPk)),
    ])
      // ..where(transactions.walletFk.isNull() |
      //     onlyShowIfFollowCustomPeriodCycle(
      //         transactions, homePageWidgetDisplay != null,
      //         cycleSettingsExtension: homePageWidgetDisplay ==
      //                 HomePageWidgetDisplay.WalletSwitcher
      //             ? "Wallets"
      //             : homePageWidgetDisplay == HomePageWidgetDisplay.WalletList
      //                 ? "WalletsList"
      //                 : ""))
      ..groupBy(mergeLikeCurrencies ? [wallets.currency] : [wallets.walletPk])
      ..addColumns([totalCount, totalSpent]);

    return query.watch().map((rows) => rows.map((row) {
          return WalletWithDetails(
            wallet: row.readTable(wallets),
            numberTransactions: row.read(totalCount),
            totalSpent: row.read(totalSpent),
          );
        }).toList());
  }

  Stream<List<ScannerTemplate>> watchAllScannerTemplates(
      {int? limit, int? offset}) {
    return (select(scannerTemplates)
          ..orderBy([(s) => OrderingTerm.asc(s.dateCreated)])
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .watch();
  }

  Future<List<ScannerTemplate>> getAllScannerTemplates(
      {int? limit, int? offset}) {
    return (select(scannerTemplates)
          ..orderBy([(s) => OrderingTerm.asc(s.dateCreated)])
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .get();
  }

  Future<List<TransactionWallet>> getAllWallets({int? limit, int? offset}) {
    return (select(wallets)
          ..orderBy([(w) => OrderingTerm.asc(w.order)])
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .get();
  }

  Future<List<TransactionWithCategory>>
      getAllTransactionsWithCategoryWalletBudgetObjectiveSubCategory(
          Expression<bool> Function($TransactionsTable) filter) async {
    final subCategories = alias(categories, 'subCategories');
    final $ObjectivesTable objectiveLoans = alias(objectives, 'objectiveLoans');
    final query = (select(transactions)
          ..where(filter)
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
        .join([
      innerJoin(
        categories,
        categories.categoryPk.equalsExp(transactions.categoryFk),
      ),
      innerJoin(
        wallets,
        wallets.walletPk.equalsExp(transactions.walletFk),
      ),
      leftOuterJoin(
        budgets,
        budgets.budgetPk.equalsExp(transactions.sharedReferenceBudgetPk),
      ),
      leftOuterJoin(
        objectives,
        objectives.objectivePk.equalsExp(transactions.objectiveFk),
      ),
      leftOuterJoin(
        objectiveLoans,
        objectiveLoans.objectivePk.equalsExp(transactions.objectiveLoanFk),
      ),
      leftOuterJoin(subCategories,
          subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
    ]);

    final rows = await query.get();

    return rows.map((row) {
      return TransactionWithCategory(
        category: row.readTable(categories),
        transaction: row.readTable(transactions),
        wallet: row.readTableOrNull(wallets),
        budget: row.readTableOrNull(budgets),
        objective: row.readTableOrNull(objectives),
        subCategory: row.readTableOrNull(subCategories),
        objectiveLoan: row.readTableOrNull(objectiveLoans),
      );
    }).toList();
  }

  Future getAmountOfWallets() async {
    return (await select(budgets).get()).length;
  }

  Future moveWallet(String walletPk, int newPosition, int oldPosition) async {
    List<TransactionWallet> walletsList = await (select(wallets)
          ..orderBy([(w) => OrderingTerm.asc(w.order)]))
        .get();
    await batch((batch) {
      if (newPosition > oldPosition) {
        for (TransactionWallet wallet in walletsList) {
          batch.update(
            wallets,
            WalletsCompanion(
              order: Value(wallet.order - 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (w) =>
                w.walletPk.equals(wallet.walletPk) &
                w.order.isBiggerOrEqualValue(oldPosition) &
                w.order.isSmallerOrEqualValue(newPosition),
          );
        }
      } else {
        for (TransactionWallet wallet in walletsList) {
          batch.update(
            wallets,
            WalletsCompanion(
              order: Value(wallet.order + 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (w) =>
                w.walletPk.equals(wallet.walletPk) &
                w.order.isBiggerOrEqualValue(newPosition) &
                w.order.isSmallerOrEqualValue(oldPosition),
          );
        }
      }
      batch.update(
        wallets,
        WalletsCompanion(
          order: Value(newPosition),
          dateTimeModified: Value(DateTime.now()),
        ),
        where: (w) => w.walletPk.equals(walletPk),
      );
    });
  }

  Future<bool> shiftWallets(int direction, int pastIndexIncluding) async {
    List<TransactionWallet> walletsList = await (select(wallets)
          ..orderBy([(b) => OrderingTerm.asc(b.order)]))
        .get();
    if (direction == -1 || direction == 1) {
      for (TransactionWallet wallet in walletsList) {
        await (update(wallets)
              ..where(
                (w) =>
                    w.order.isBiggerOrEqualValue(pastIndexIncluding) &
                    w.walletPk.equals(wallet.walletPk),
              ))
            .write(
          WalletsCompanion(
            order: Value(wallet.order + direction),
            dateTimeModified: Value(DateTime.now()),
          ),
        );
      }
    } else {
      return false;
    }
    return true;
  }

  Future<List<DeleteLog>> getAllDeleteLogs() async {
    return select(deleteLogs).get();
  }

  Future<bool> createDeleteLog(DeleteLogType type, String deletedPk,
      {Transaction? transaction}) async {
    Transaction? deleted;
    Set<String> offWords = {};
    Set<String> links = {};
    if (type == DeleteLogType.Transaction) {
      deleted = await database.tryGetTransactionFromPk(deletedPk);
      if (deleted != null) {
        deleted = await namingItsOtherSide(deleted);
        offWords = await offWordsOfRow(database, deletedPk);
        links = (await linksOfRows(database, [deletedPk]))[deletedPk] ?? {};
      }
    }
    await into(deleteLogs).insert(
      DeleteLogsCompanion.insert(
        type: type,
        entryPk: deletedPk,
        dateTimeModified: Value(DateTime.now()),
      ),
    );
    // Follows the write, because a trial run (recordedReads.dart) stops at the first write. It then leaves the list and
    // the preferences alone, which its isolate doesn't have.
    if (deleted != null) addTransactionToRecentlyDeleted(deleted, offWords: offWords, links: links, save: true);
    // print((await getAllDeleteLogs()).length);
    return true;
  }

  Future<bool> createDeleteLogs(
      DeleteLogType type, List<String> deletedPks) async {
    List<DeleteLogsCompanion> deleteLogsToInsert = [];
    Map<String, Transaction?> fetchedTransactions = {};
    Map<String, Set<String>> offWords = type == DeleteLogType.Transaction
        ? await offWordsOfRows(database, deletedPks)
        : {};
    Map<String, Set<String>> links = type == DeleteLogType.Transaction
        ? await linksOfRows(database, deletedPks)
        : {};
    Map<String, String> titles = type == DeleteLogType.Transaction
        ? await receiptNamesOf(database, deletedPks)
        : {};

    await Future.wait(deletedPks.map((deletePk) async {
      deleteLogsToInsert.add(
        DeleteLogsCompanion.insert(
          type: type,
          entryPk: deletePk,
          dateTimeModified: Value(DateTime.now()),
        ),
      );
      if (type == DeleteLogType.Transaction) {
        Transaction? transactionToDelete =
            await database.tryGetTransactionFromPk(deletePk);
        fetchedTransactions[deletePk] = transactionToDelete == null
            ? null
            : await namingItsOtherSide(transactionToDelete);
      }
    }));

    await database.batch((batch) {
      batch.insertAll(deleteLogs, deleteLogsToInsert, mode: InsertMode.replace);
    });

    // Follows the write, as in createDeleteLog.
    fetchedTransactions.forEach((deletePk, transactionToDelete) {
      if (transactionToDelete != null)
        addTransactionToRecentlyDeleted(transactionToDelete,
            offWords: offWords[deletePk] ?? {},
            links: links[deletePk] ?? {},
            title: titles[deletePk],
            save: false);
    });
    saveRecentlyDeletedTransactions();

    return true;
  }

  //Overwrite settings entry, it will always have id 0
  Future<int> createOrUpdateSettings(AppSetting setting) {
    return into(appSettings).insertOnConflictUpdate(setting);
  }

  Future<AppSetting> getSettings() {
    return (select(appSettings)..where((s) => s.settingsPk.equals(0)))
        .getSingle();
  }

  //create or update a new wallet
  Future<int> createOrUpdateWallet(TransactionWallet wallet,
      {DateTime? customDateTimeModified, bool insert = false}) {
    wallet = wallet.copyWith(name: wallet.name.trim());
    wallet = wallet.copyWith(
        dateTimeModified: Value(customDateTimeModified ?? DateTime.now()));
    WalletsCompanion companionToInsert = wallet.toCompanion(true);

    if (insert) {
      // Use auto incremented ID when inserting
      companionToInsert = companionToInsert.copyWith(
        walletPk: Value.absent(),
        homePageWidgetDisplay: Value(defaultWalletHomePageWidgetDisplay),
      );
    }

    return into(wallets)
        .insert((companionToInsert), mode: InsertMode.insertOrReplace);
  }

  //create or update a new objective
  Future<int> createOrUpdateObjective(Objective objective,
      {DateTime? customDateTimeModified, bool insert = false}) async {
    objective = objective.copyWith(name: objective.name.trim());
    objective = objective.copyWith(
        dateTimeModified: Value(customDateTimeModified ?? DateTime.now()));
    ObjectivesCompanion companionToInsert = objective.toCompanion(true);

    if (insert) {
      // Use auto incremented ID when inserting
      companionToInsert =
          companionToInsert.copyWith(objectivePk: Value.absent());

      // Objective loans should always have offset of 0 when inserted for the first time
      if (objective.type == ObjectiveType.loan &&
          getIsDifferenceOnlyLoan(objective) == false) {
        companionToInsert = companionToInsert.copyWith(amount: Value(0));
      }

      // If homepage section disabled and user added an objective, enable homepage section
      // if (appStateSettings[objective.type == ObjectiveType.goal
      //             ? "showObjectives"
      //             : "showObjectiveLoans"] ==
      //         false &&
      //     objective.pinned == true) {
      //   int amountObjectives =
      //       (await getAllObjectives(objectiveType: objective.type)).length;
      //   if (amountObjectives <= 0) {
      //     await updateSettings(
      //       objective.type == ObjectiveType.goal
      //           ? "showObjectives"
      //           : "showObjectiveLoans",
      //       true,
      //       updateGlobalState: false,
      //       pagesNeedingRefresh: [0],
      //     );
      //     await updateSettings(
      //       objective.type == ObjectiveType.goal
      //           ? "showObjectivesFullScreen"
      //           : "showObjectivesFullScreen",
      //       true,
      //       updateGlobalState: false,
      //       pagesNeedingRefresh: [0],
      //     );
      //   }
      // }
    }

    return into(objectives)
        .insert((companionToInsert), mode: InsertMode.insertOrReplace);
  }

  //create or update a new wallet
  Future<int> createOrUpdateScannerTemplate(ScannerTemplate scannerTemplate,
      {bool insert = false}) {
    scannerTemplate =
        scannerTemplate.copyWith(dateTimeModified: Value(DateTime.now()));
    ScannerTemplatesCompanion companionToInsert =
        scannerTemplate.toCompanion(true);

    if (insert) {
      // Use auto incremented ID when inserting
      companionToInsert =
          companionToInsert.copyWith(scannerTemplatePk: Value.absent());
    }

    return into(scannerTemplates)
        .insert((companionToInsert), mode: InsertMode.insertOrReplace);
  }

  Future<int> createOrUpdateCategoryLimit(CategoryBudgetLimit categoryLimit,
      {bool insert = false}) async {
    double maxAmount = 999999999999;
    if (categoryLimit.amount >= maxAmount)
      categoryLimit = categoryLimit.copyWith(amount: maxAmount);
    else if (categoryLimit.amount <= -maxAmount)
      categoryLimit = categoryLimit.copyWith(amount: -maxAmount);

    categoryLimit =
        categoryLimit.copyWith(dateTimeModified: Value(DateTime.now()));

    CategoryBudgetLimitsCompanion companionToInsert =
        categoryLimit.toCompanion(true);

    if (insert) {
      // Use auto incremented ID when inserting
      companionToInsert =
          companionToInsert.copyWith(categoryLimitPk: Value.absent());
    }

    return into(categoryBudgetLimits)
        .insert((companionToInsert), mode: InsertMode.insertOrReplace);
  }

  Stream<List<TransactionAssociatedTitleWithCategory>> watchAllAssociatedTitles(
      {String? searchFor, int? limit, int? offset}) {
    return (select(associatedTitles).join([
      // Inner instead of outer because transaction category is required
      // If we do an outer join and the title does not have a category, the query will fail
      innerJoin(categories,
          categories.categoryPk.equalsExp(associatedTitles.categoryFk)),
    ])
          ..where(searchFor == null
              ? Constant(true)
              : associatedTitles.title.matchesSearch(searchFor))
          ..orderBy([OrderingTerm.desc(associatedTitles.order)])
        // ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET)
        )
        .watch()
        .map((rows) => rows.map((row) {
              return TransactionAssociatedTitleWithCategory(
                title: row.readTable(associatedTitles),
                category: row.readTable(categories),
                type: TitleType.TitleExists,
              );
            }).toList());
  }

  Future<List<TransactionAssociatedTitle>> getAllAssociatedTitles(
      {int? limit, int? offset}) {
    return (select(associatedTitles)
          ..orderBy([(t) => OrderingTerm.desc(t.order)])
        // ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET)
        )
        .get();
  }

  Future<TransactionCategory?> getRelatingCategory(String searchFor,
      {bool onlySubCategories = false,
      String? mainCategoryPkMustBe = null}) async {
    Future<TransactionCategory?> getCategory(
            Expression<bool> nameMatching) async =>
        (await (select(categories)
                  ..where((c) =>
                      (onlySubCategories
                          ? onlyShowMainCategoryListing(c).not()
                          : onlyShowMainCategoryListing(c)) &
                      evaluateIfNull(
                          c.mainCategoryPk.equals(mainCategoryPkMustBe ?? ""),
                          mainCategoryPkMustBe,
                          true) &
                      nameMatching)
                  ..orderBy([(c) => OrderingTerm.desc(c.order)])
                  ..limit(1))
                .get())
            .firstOrNull;

    TransactionCategory? category;
    category = await getCategory(categories.name.equals(searchFor));
    if (category == null)
      category = await getCategory(categories.name
          .lower()
          .trim()
          .equals(searchFor.toLowerCase().trim()));
    if (category == null)
      category = await getCategory(
          categories.name.collate(Collate.noCase).like("%" + searchFor + "%"));
    return category;
  }

  Future<TransactionWallet?> getRelatingWallet(String searchFor) async {
    Future<TransactionWallet?> getCategory(
            Expression<bool> nameMatching) async =>
        (await (select(wallets)
                  ..where((w) => nameMatching)
                  ..limit(1)
                  ..orderBy([(w) => OrderingTerm.desc(w.order)]))
                .get())
            .firstOrNull;

    TransactionWallet? wallet;
    wallet = await getCategory(wallets.name.equals(searchFor));
    if (wallet == null)
      wallet = await getCategory(
          wallets.name.lower().trim().equals(searchFor.toLowerCase().trim()));
    if (wallet == null)
      wallet = await getCategory(
          wallets.name.collate(Collate.noCase).like("%" + searchFor + "%"));
    return wallet;
  }

  Stream<List<TransactionAssociatedTitle>> watchAllAssociatedTitlesInCategory(
      String categoryFk,
      {int? limit}) {
    return (select(associatedTitles)
          ..where((t) => t.categoryFk.equals(categoryFk))
          ..orderBy([(t) => OrderingTerm.desc(t.order)])
          ..limit(
            limit ?? DEFAULT_LIMIT,
          ))
        .watch();
  }

  Stream<List<MethodAdded?>> watchAllDistinctMethodAdded(
      {SearchFilters? searchFilters}) {
    final query = selectOnly(transactions, distinct: true)
      ..addColumns([transactions.methodAdded])
      ..where(onlyShowIfFollowsSearchFilters(
        transactions,
        searchFilters,
        joinedWithSubcategoriesTable: null,
        joinedWithCategories: false,
        joinedWithBudgets: false,
        joinedWithObjectives: false,
        joinedWithObjectiveLoans: null,
      ));
    return query
        .map((row) => row.read(transactions.methodAdded) == null
            ? null
            : MethodAdded.values[row.read(transactions.methodAdded) ?? 0])
        .watch();
  }

  Future<List<TransactionAssociatedTitle>> getAllAssociatedTitlesInCategory(
    String categoryFk,
  ) {
    return (select(associatedTitles)
          ..where((t) => t.categoryFk.equals(categoryFk))
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .get();
  }

  Stream<List<CategoryBudgetLimit>> watchAllCategoryLimitsInBudget(
      String budgetPk) {
    return (select(categoryBudgetLimits)
          ..where((t) => t.budgetFk.equals(budgetPk)))
        .watch();
  }

  Stream<List<CategoryWithTotal>> watchAllCategoryLimitsInBudgetWithCategory(
      String budgetPk) {
    final query = (select(categories));
    return (query.join([
      leftOuterJoin(
          categoryBudgetLimits,
          categoryBudgetLimits.categoryFk.equalsExp(categories.categoryPk) &
              categoryBudgetLimits.budgetFk.equals(budgetPk))
    ])
          ..groupBy([categories.categoryPk]))
        .map((row) {
      final TransactionCategory category = row.readTable(categories);
      CategoryBudgetLimit? categoryBudgetLimit =
          row.readTableOrNull(categoryBudgetLimits);
      return CategoryWithTotal(
        category: category,
        categoryBudgetLimit: categoryBudgetLimit,
        total: 0,
        transactionCount: -1, // This indicates that it does not have this data
      );
    }).watch();
  }

  Expression<bool> evaluateIfNull(
      Expression<bool> expression, value, evaluationIfValueNull) {
    if (value == null) return Constant(evaluationIfValueNull);
    return expression;
  }

  (Stream<CategoryBudgetLimit?>, Future<CategoryBudgetLimit?>) getCategoryLimit(
      String? budgetPk, String? categoryPk) {
    SimpleSelectStatement<$CategoryBudgetLimitsTable, CategoryBudgetLimit>
        query = (select(categoryBudgetLimits)
          ..where((t) =>
              evaluateIfNull(
                  t.budgetFk.equals(budgetPk ?? "0"), budgetPk, true) &
              evaluateIfNull(
                  t.categoryFk.equals(categoryPk ?? "0"), categoryPk, true)));
    return (query.watchSingleOrNull(), FutureOnDemand(query.getSingleOrNull));
  }

  (Stream<CategoryBudgetLimit>, Future<CategoryBudgetLimit>)
      getCategoryBudgetLimitInstance(String categoryLimitPk) {
    final SimpleSelectStatement<$CategoryBudgetLimitsTable, CategoryBudgetLimit>
        query = (select(categoryBudgetLimits)
          ..where((t) => t.categoryLimitPk.equals(categoryLimitPk)));
    return (query.watchSingle(), FutureOnDemand(query.getSingle));
  }

  Stream<TransactionCategory> watchCategory(String categoryPk) {
    return (select(categories)..where((t) => t.categoryPk.equals(categoryPk)))
        .watchSingle();
  }

  Stream<TransactionCategory?> watchBalanceCorrectionCategory() {
    return (select(categories)..where((t) => t.categoryPk.equals("0")))
        .watchSingleOrNull();
  }

  (Stream<TransactionCategory>, Future<TransactionCategory>) getCategory(
      String categoryPk) {
    final SimpleSelectStatement<$CategoriesTable, TransactionCategory> query =
        (select(categories)..where((c) => c.categoryPk.equals(categoryPk)));
    return (query.watchSingle(), FutureOnDemand(query.getSingle));
  }

  (Stream<TransactionAssociatedTitle>, Future<TransactionAssociatedTitle>)
      getAssociatedTitleInstance(String associatedTitlePk) {
    final SimpleSelectStatement<$AssociatedTitlesTable,
        TransactionAssociatedTitle> query = (select(associatedTitles)
      ..where((t) => t.associatedTitlePk.equals(associatedTitlePk)));
    return (query.watchSingle(), FutureOnDemand(query.getSingle));
  }

  (Stream<List<CategoryBudgetLimit>>, Future<List<CategoryBudgetLimit>>)
      getCategoryLimits() {
    final SimpleSelectStatement<$CategoryBudgetLimitsTable, CategoryBudgetLimit>
        query = (select(categoryBudgetLimits));
    return (query.watch(), FutureOnDemand(query.get));
  }

  //create or update a new associatedTitle
  Future<int> createOrUpdateAssociatedTitle(
    TransactionAssociatedTitle associatedTitle, {
    insert = false,
  }) {
    associatedTitle =
        associatedTitle.copyWith(title: associatedTitle.title.trim());
    associatedTitle =
        associatedTitle.copyWith(dateTimeModified: Value(DateTime.now()));
    AssociatedTitlesCompanion companionToInsert =
        associatedTitle.toCompanion(true);

    if (insert) {
      // Use auto incremented ID when inserting
      companionToInsert =
          companionToInsert.copyWith(associatedTitlePk: Value.absent());
    }

    return into(associatedTitles)
        .insert((companionToInsert), mode: InsertMode.insertOrReplace);
  }

  Future moveAssociatedTitle(
      String associatedTitlePk, int newPosition, int oldPosition) async {
    List<TransactionAssociatedTitle> associatedTitlesList =
        await (select(associatedTitles)
              ..orderBy([(t) => OrderingTerm.asc(t.order)]))
            .get();
    await batch((batch) {
      if (newPosition > oldPosition) {
        for (TransactionAssociatedTitle associatedTitle
            in associatedTitlesList) {
          batch.update(
            associatedTitles,
            AssociatedTitlesCompanion(
              order: Value(associatedTitle.order - 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (t) =>
                t.associatedTitlePk.equals(associatedTitle.associatedTitlePk) &
                t.order.isBiggerOrEqualValue(oldPosition) &
                t.order.isSmallerOrEqualValue(newPosition),
          );
        }
      } else {
        for (TransactionAssociatedTitle associatedTitle
            in associatedTitlesList) {
          batch.update(
            associatedTitles,
            AssociatedTitlesCompanion(
              order: Value(associatedTitle.order + 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (t) =>
                t.associatedTitlePk.equals(associatedTitle.associatedTitlePk) &
                t.order.isBiggerOrEqualValue(newPosition) &
                t.order.isSmallerOrEqualValue(oldPosition),
          );
        }
      }
      batch.update(
        associatedTitles,
        AssociatedTitlesCompanion(
          order: Value(newPosition),
          dateTimeModified: Value(DateTime.now()),
        ),
        where: (t) => t.associatedTitlePk.equals(associatedTitlePk),
      );
    });
  }

  Future<bool> fixOrderBudgets() async {
    List<Budget> budgetsList = await (select(budgets)
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .get();
    bool requiresUpdate = false;
    for (int i = 0; i < budgetsList.length; i++) {
      if (budgetsList[i].order != i && requiresUpdate == false)
        requiresUpdate = true;
      budgetsList[i] = budgetsList[i].copyWith(
        order: i,
        // Don't update the dateTimeModified, opening the page will cause them all to have a new dateTimeModified... when something was actually not modified
        // dateTimeModified: Value(DateTime.now()),
      );
    }
    if (requiresUpdate) {
      print("Fixing order for budgets");
      await batch((batch) {
        batch.insertAll(budgets, budgetsList, mode: InsertMode.replace);
      });
    }
    return true;
  }

  Future<bool> fixOrderObjectives(
      {required ObjectiveType objectiveType}) async {
    List<Objective> objectivesList = await (select(objectives)
          ..where((t) => t.type.equals(objectiveType.index))
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .get();
    bool requiresUpdate = false;
    for (int i = 0; i < objectivesList.length; i++) {
      if (objectivesList[i].order != i && requiresUpdate == false)
        requiresUpdate = true;
      objectivesList[i] = objectivesList[i].copyWith(
        order: i,
        // Don't update the dateTimeModified, opening the page will cause them all to have a new dateTimeModified... when something was actually not modified
        // dateTimeModified: Value(DateTime.now()),
      );
    }
    if (requiresUpdate) {
      print("Fixing order for objectives");
      await batch((batch) {
        batch.insertAll(objectives, objectivesList, mode: InsertMode.replace);
      });
    }
    return true;
  }

  Future<bool> fixOrderCategories(
      {String? mainCategoryPkIfSubCategoryOrderFixing}) async {
    List<TransactionCategory> categoriesList = await (select(categories)
          ..where((c) => mainCategoryPkIfSubCategoryOrderFixing == null
              ? onlyShowMainCategoryListing(c)
              : c.mainCategoryPk.equals(mainCategoryPkIfSubCategoryOrderFixing))
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .get();
    bool requiresUpdate = false;
    for (int i = 0; i < categoriesList.length; i++) {
      if (categoriesList[i].order != i && requiresUpdate == false)
        requiresUpdate = true;
      categoriesList[i] = categoriesList[i].copyWith(
        order: i,
        // Don't update the dateTimeModified, opening the page will cause them all to have a new dateTimeModified... when something was actually not modified
        // dateTimeModified: Value(DateTime.now()),
      );
    }
    if (requiresUpdate) {
      print("Fixing order for categories");
      await batch((batch) {
        batch.insertAll(categories, categoriesList, mode: InsertMode.replace);
      });
    }
    return true;
  }

  Future<bool> fixOrderWallets() async {
    List<TransactionWallet> walletsList = await (select(wallets)
          ..orderBy([(t) => OrderingTerm.asc(t.order)]))
        .get();
    bool requiresUpdate = false;
    for (int i = 0; i < walletsList.length; i++) {
      if (walletsList[i].order != i && requiresUpdate == false)
        requiresUpdate = true;
      walletsList[i] = walletsList[i].copyWith(
        order: i,
        // Don't update the dateTimeModified, opening the page will cause them all to have a new dateTimeModified... when something was actually not modified
        // dateTimeModified: Value(DateTime.now()),
      );
    }
    if (requiresUpdate) {
      print("Fixing order for wallets");
      await batch((batch) {
        batch.insertAll(wallets, walletsList, mode: InsertMode.replace);
      });
    }
    return true;
  }

  Future<bool> fixDuplicateAssociatedTitles() async {
    List<Map<String, String>> duplicatedTitles = (await customSelect(
      'SELECT associated_titles.* FROM (SELECT title, category_fk FROM associated_titles GROUP BY title, category_fk HAVING COUNT(*) >= 2) T1 JOIN associated_titles ON T1.title = associated_titles.title AND T1.category_fk = associated_titles.category_fk ORDER BY associated_titles.title, associated_titles."order" DESC',
      readsFrom: {associatedTitles},
    ).get())
        .map((row) {
      return {
        "associated_title_pk": row.read<String>('associated_title_pk'),
        "title": row.read<String>('title')
      };
    }).toList();

    Set<String> seenTitles = {};
    Set<String> titlesToDelete = {};

    for (Map<String, String> entry in duplicatedTitles) {
      String title = entry['title']!;
      if (seenTitles.contains(title)) {
        titlesToDelete.add(entry['associated_title_pk'] ?? "");
      } else {
        seenTitles.add(title);
      }
    }

    if (duplicatedTitles.length > 0) {
      await batch((batch) {
        batch.deleteWhere(
            associatedTitles, (t) => t.associatedTitlePk.isIn(titlesToDelete));
      });
      print("Removed " + duplicatedTitles.length.toString() + " titles");
    }

    return true;
  }

  Future<bool> fixOrderAssociatedTitles() async {
    List<TransactionAssociatedTitle> associatedTitlesList =
        await (select(associatedTitles)
              ..orderBy([(t) => OrderingTerm.asc(t.order)]))
            .get();
    bool requiresUpdate = false;
    for (int i = 0; i < associatedTitlesList.length; i++) {
      if (associatedTitlesList[i].order != i && requiresUpdate == false)
        requiresUpdate = true;
      associatedTitlesList[i] = associatedTitlesList[i].copyWith(
        order: i,
        // Don't update the dateTimeModified, opening the page will cause them all to have a new dateTimeModified... when something was actually not modified
        // dateTimeModified: Value(DateTime.now()),
      );
    }
    if (requiresUpdate) {
      print("Fixing order for titles");
      // An update of the order alone keeps the time of each title, so a sync takes it for a cleanup.
      await batch((batch) {
        for (TransactionAssociatedTitle title in associatedTitlesList) {
          batch.update(associatedTitles,
              AssociatedTitlesCompanion(order: Value(title.order)),
              where: (t) =>
                  t.associatedTitlePk.equals(title.associatedTitlePk) &
                  t.order.equals(title.order).not());
        }
      });
    }

    return true;
  }

  Future<bool> shiftAssociatedTitles(
      int direction, int pastIndexIncluding) async {
    List<TransactionAssociatedTitle> associatedTitlesList =
        await (select(associatedTitles)
              ..orderBy([(t) => OrderingTerm.asc(t.order)]))
            .get();
    if (direction == -1 || direction == 1) {
      List<TransactionAssociatedTitle> associatedTitlesNeedUpdating = [];
      for (TransactionAssociatedTitle associatedTitle in associatedTitlesList) {
        if (associatedTitle.order >= pastIndexIncluding)
          associatedTitlesNeedUpdating.add(associatedTitle.copyWith(
            order: associatedTitle.order + direction,
            dateTimeModified: Value(DateTime.now()),
          ));
      }
      await batch((batch) {
        batch.insertAll(associatedTitles, associatedTitlesNeedUpdating,
            mode: InsertMode.replace);
      });
    } else {
      return false;
    }
    return true;
  }

  Future<List<int?>> getTotalCountOfAssociatedTitles() async {
    final totalCount = associatedTitles.associatedTitlePk.count();
    final query = selectOnly(associatedTitles)..addColumns([totalCount]);
    return query.map((row) => row.read(totalCount)).get();
  }

  Future<Transaction> getTransactionFromRowId(int rowId) {
    return (select(transactions)..where((t) => t.rowId.equals(rowId)))
        .getSingle();
  }

  Future<Budget> getBudgetFromRowId(int rowId) {
    return (select(budgets)..where((t) => t.rowId.equals(rowId))).getSingle();
  }

  Future<TransactionWallet> getWalletFromRowId(int rowId) {
    return (select(wallets)..where((w) => w.rowId.equals(rowId))).getSingle();
  }

  Future<TransactionCategory> getCategoryFromRowId(int rowId) {
    return (select(categories)..where((c) => c.rowId.equals(rowId)))
        .getSingle();
  }

  Future<Objective> getObjectiveFromRowId(int rowId) {
    return (select(objectives)..where((t) => t.rowId.equals(rowId)))
        .getSingle();
  }

  Transaction cleanseTransactionForLongTermLoan(Transaction transaction) {
    if (transaction.objectiveLoanFk != null) {
      transaction = transaction.copyWith(objectiveFk: Value(null));
      if (transaction.type == TransactionSpecialType.credit ||
          transaction.type == TransactionSpecialType.debt) {
        transaction = transaction.copyWith(type: Value(null));
      }
    }
    if (transaction.objectiveFk != null) {
      transaction = transaction.copyWith(objectiveLoanFk: Value(null));
    }
    if (transaction.type == TransactionSpecialType.credit ||
        transaction.type == TransactionSpecialType.debt) {
      transaction = transaction.copyWith(objectiveLoanFk: Value(null));
    }
    return transaction;
  }

  // create or update a new transaction
  Future<int?>? createOrUpdateTransaction(
    Transaction transaction, {
    bool insert = false,
    bool updateSharedEntry = true,
    Transaction? originalTransaction,
  }) async {
    // Cashcaval: a whole composite as one transaction stands for its header and its items. It has no row of its own.
    if (!insert && isWholeComposite(transaction)) {
      throw ArgumentError.value(transaction.transactionPk, "transactionPk", "names a whole composite");
    }
    if (updateSharedEntry == true && appStateSettings["sharedBudgets"] == false)
      updateSharedEntry = false;
    double maxAmount = 999999999999;
    if (transaction.amount >= maxAmount)
      transaction = transaction.copyWith(amount: maxAmount);
    else if (transaction.amount <= -maxAmount)
      transaction = transaction.copyWith(amount: -maxAmount);

    if (transaction.amount == double.infinity ||
        transaction.amount == double.negativeInfinity ||
        transaction.amount.isNaN) {
      return null;
    }

    transaction = transaction.copyWith(
      name: transaction.name.trim(),
      // The note's text field puts back the space that a link at the end needs (withSpaceAfterLastLink).
      note: transaction.note.trim(),
    );

    if (transaction.type == TransactionSpecialType.credit) {
      transaction = transaction.copyWith(
          income: false, amount: transaction.amount.abs() * -1);
    } else if (transaction.type == TransactionSpecialType.debt) {
      transaction =
          transaction.copyWith(income: true, amount: transaction.amount.abs());
    }

    // Preserve order of balance correction transaction
    // Negative entries at 30 seconds on the minute
    // Positive entries at 31 seconds on the minute
    if (transaction.categoryFk == "0") {
      if (transaction.amount < 0) {
        transaction = transaction.copyWith(
            dateCreated: transaction.dateCreated
                .copyWith(second: 30, millisecond: 0, microsecond: 0));
      } else if (transaction.amount > 0) {
        transaction = transaction.copyWith(
            dateCreated: transaction.dateCreated
                .copyWith(second: 31, millisecond: 0, microsecond: 0));
      }
    }

    // we are saying we still need this category! - for syncing
    try {
      TransactionCategory categoryInUse =
          await getCategoryInstance(transaction.categoryFk);

      // Somehow a subcategory got selected as the main category!
      // Lets swap them - otherwise the wandering transactions algorithm will delete it!
      if (categoryInUse.mainCategoryPk != null) {
        transaction = transaction.copyWith(
          categoryFk: categoryInUse.mainCategoryPk,
          subCategoryFk: Value(transaction.categoryFk),
        );
        categoryInUse = await getCategoryInstance(transaction.categoryFk);
      }

      await createOrUpdateCategory(
        categoryInUse.copyWith(dateTimeModified: Value(DateTime.now())),
        updateSharedEntry: false,
      );
    } catch (e) {
      throw ("category-no-longer-exists");
    }

    // we are saying we still need this subcategory! - for syncing
    if (transaction.subCategoryFk != null) {
      try {
        TransactionCategory subCategoryInUse =
            await getCategoryInstance(transaction.subCategoryFk!);
        await createOrUpdateCategory(
          subCategoryInUse.copyWith(dateTimeModified: Value(DateTime.now())),
          updateSharedEntry: false,
        );
      } catch (e) {
        print("subcategory no longer exists");
        transaction = transaction.copyWith(subCategoryFk: Value(null));
      }
    }

    // Restrict transaction details when added to long term loan
    transaction = cleanseTransactionForLongTermLoan(transaction);


    // Cashcaval: only a balance correction is a side of a transfer. The other side loses its link below.
    bool leavesTransfer = false;
    if (transaction.categoryFk != "0") {
      transaction = transaction.copyWith(pairedTransactionFk: Value(null));
      leavesTransfer = insert == false &&
          (await tryGetTransactionFromPk(transaction.transactionPk))
                  ?.categoryFk ==
              "0";
    }

    transaction = transaction.copyWith(dateTimeModified: Value(DateTime.now()));
    TransactionsCompanion companionToInsert = transaction.toCompanion(true);

    if (insert) {
      // Use auto incremented ID when inserting
      companionToInsert =
          companionToInsert.copyWith(transactionPk: Value.absent());
    }

    if (insert == false && transaction.methodAdded == MethodAdded.preview) {
      companionToInsert = companionToInsert.copyWith(methodAdded: Value(null));
    }

    int rowId = await into(transactions)
        .insert((companionToInsert), mode: InsertMode.insertOrReplace);
    if (leavesTransfer) await clearLostTransferLinks(this);
    return rowId;
  }

  // ************************************************************
  // The following functions should only be used for data sync
  // Unless another use case makes sense
  // These are also not logged into the Delete log!
  // Cashcaval: the merge has decided on each deletion, so they apply whatever the row's modification time is.
  // ************************************************************

  Future<bool> processSyncLogs(List<SyncLog> syncLogs) async {
    // We want InsertMode.insertOrReplace because
    // if null values are inserted we want to overwrite it with a null
    // For example when a transactions subCategoryPk is set to null
    // We need to set it to null, nt keep the default when syncing!

    syncLogs.sort(
        (a, b) => a.transactionDateTime!.compareTo(b.transactionDateTime!));

    Future<void> write(List<SyncLog> syncLogs) => batch((batch) {
      // The other device's tags, people and dismissed hashtags of a transaction replace the local ones. A single
      // statement deletes those of all the transactions.
      List<String> transactionsWith(Object? Function(SyncLog log) rows) => [
            for (SyncLog log in syncLogs)
              if (log.updateLogType == UpdateLogType.Transaction &&
                  rows(log) != null)
                log.pk
          ];
      List<String> withTags = transactionsWith((log) => log.tagPks);
      if (withTags.isNotEmpty) {
        batch.deleteWhere(transactionToTagLinks,
            (tbl) => tbl.transactionPk.isIn(withTags));
      }
      List<String> withPeople = transactionsWith((log) => log.personPks);
      if (withPeople.isNotEmpty) {
        batch.deleteWhere(transactionToPersonLinks,
            (tbl) => tbl.transactionPk.isIn(withPeople));
      }
      List<String> withDismissed =
          transactionsWith((log) => log.dismissedHashtags);
      if (withDismissed.isNotEmpty) {
        batch.deleteWhere(transactionDismissedHashtags,
            (tbl) => tbl.transactionPk.isIn(withDismissed));
      }

      for (SyncLog syncLog in syncLogs) {
        if (syncLog.deleteLogType == DeleteLogType.TransactionWallet) {
          batch.deleteWhere(
            wallets,
            (tbl) =>
                tbl.walletPk.equals(syncLog.pk),
          );
        } else if (syncLog.deleteLogType == DeleteLogType.TransactionCategory) {
          batch.deleteWhere(
            categories,
            (tbl) =>
                tbl.categoryPk.equals(syncLog.pk),
          );
        } else if (syncLog.deleteLogType == DeleteLogType.Budget) {
          batch.deleteWhere(
            budgets,
            (tbl) =>
                tbl.budgetPk.equals(syncLog.pk),
          );
        } else if (syncLog.deleteLogType == DeleteLogType.CategoryBudgetLimit) {
          batch.deleteWhere(
            categoryBudgetLimits,
            (tbl) =>
                tbl.categoryLimitPk.equals(syncLog.pk),
          );
        } else if (syncLog.deleteLogType == DeleteLogType.Tag) {
          batch.deleteWhere(
              transactionToTagLinks, (tbl) => tbl.tagPk.equals(syncLog.pk));
          batch.deleteWhere(
            tags,
            (tbl) =>
                tbl.tagPk.equals(syncLog.pk),
          );
        } else if (syncLog.deleteLogType == DeleteLogType.Transaction) {
          batch.deleteWhere(
            transactions,
            (tbl) =>
                tbl.transactionPk.equals(syncLog.pk),
          );
        } else if (syncLog.deleteLogType ==
            DeleteLogType.TransactionAssociatedTitle) {
          batch.deleteWhere(
            associatedTitles,
            (tbl) =>
                tbl.associatedTitlePk.equals(syncLog.pk),
          );
        } else if (syncLog.deleteLogType == DeleteLogType.Objective) {
          batch.deleteWhere(
            objectives,
            (tbl) =>
                tbl.objectivePk.equals(syncLog.pk),
          );
        } else if (syncLog.updateLogType == UpdateLogType.TransactionWallet) {
          batch.insert(wallets, syncLog.itemToUpdate,
              mode: InsertMode.insertOrReplace);
        } else if (syncLog.updateLogType == UpdateLogType.TransactionCategory) {
          batch.insert(categories, syncLog.itemToUpdate,
              mode: InsertMode.insertOrReplace);
        } else if (syncLog.updateLogType == UpdateLogType.Budget) {
          batch.insert(budgets, syncLog.itemToUpdate,
              mode: InsertMode.insertOrReplace);
        } else if (syncLog.updateLogType == UpdateLogType.CategoryBudgetLimit) {
          batch.insert(categoryBudgetLimits, syncLog.itemToUpdate,
              mode: InsertMode.insertOrReplace);
        } else if (syncLog.updateLogType == UpdateLogType.Transaction) {
          batch.insert(transactions, syncLog.itemToUpdate,
              mode: InsertMode.insertOrReplace);
          if (syncLog.tagPks != null) {
            batch.insertAll(
              transactionToTagLinks,
              [
                for (String tagPk in syncLog.tagPks!)
                  TransactionToTagLinksCompanion.insert(
                      transactionPk: Value(syncLog.pk), tagPk: Value(tagPk))
              ],
              mode: InsertMode.insertOrIgnore,
            );
          }
          if (syncLog.personPks != null) {
            batch.insertAll(
              transactionToPersonLinks,
              [
                for (String personPk in syncLog.personPks!)
                  TransactionToPersonLinksCompanion.insert(
                      transactionPk: Value(syncLog.pk),
                      personPk: Value(personPk))
              ],
              mode: InsertMode.insertOrIgnore,
            );
          }
          if (syncLog.dismissedHashtags != null) {
            batch.insertAll(
              transactionDismissedHashtags,
              [
                for (DismissedHashtag row in syncLog.dismissedHashtags!)
                  TransactionDismissedHashtagsCompanion.insert(
                      transactionPk: syncLog.pk,
                      kind: row.kind,
                      token: row.token)
              ],
              mode: InsertMode.insertOrIgnore,
            );
          }
        } else if (syncLog.updateLogType == UpdateLogType.Tag) {
          batch.insert(tags, syncLog.itemToUpdate,
              mode: InsertMode.insertOrReplace);
        } else if (syncLog.updateLogType ==
            UpdateLogType.TransactionAssociatedTitle) {
          batch.insert(associatedTitles, syncLog.itemToUpdate,
              mode: InsertMode.insertOrReplace);
        } else if (syncLog.updateLogType == UpdateLogType.Objective) {
          batch.insert(objectives, syncLog.itemToUpdate,
              mode: InsertMode.insertOrReplace);
        }
      }
    });
    for (List<SyncLog> part in syncLogs.slices(rowsPerBatch)) {
      await write(part);
    }
    await deleteOrphanTagLinks();
    return true;
  }

  // This doesn't handle shared transactions!
  // updateShared is always false
  // This cannot create new entries, we need a companion for that! (use the function below!)
  // This is good for a migration!
  Future<bool> updateBatchTransactionsOnly(
      List<Transaction> transactionsInserting) async {
    await batch((batch) {
      batch.insertAll(transactions, transactionsInserting,
          mode: InsertMode.insertOrReplace);
    });
    return true;
  }

  Future<bool> createBatchTransactionsOnly(
      List<TransactionsCompanion> transactionsInserting) async {
    await batch((batch) {
      batch.insertAll(transactions, transactionsInserting,
          mode: InsertMode.insert);
    });
    return true;
  }

  Future<bool> createBatchAssociatedTitlesOnly(
      List<AssociatedTitlesCompanion> titlesInserting) async {
    await batch((batch) {
      batch.insertAll(associatedTitles, titlesInserting,
          mode: InsertMode.insert);
    });
    return true;
  }

  Future<bool> updateBatchWalletsOnly(
      List<TransactionWallet> walletsInserting) async {
    await batch((batch) {
      batch.insertAll(wallets, walletsInserting,
          mode: InsertMode.insertOrReplace);
    });
    return true;
  }

  Future<bool> updateBatchCategoriesOnly(
      List<TransactionCategory> categoriesInserting) async {
    await batch((batch) {
      batch.insertAll(categories, categoriesInserting,
          mode: InsertMode.insertOrReplace);
    });
    return true;
  }

  // This doesn't handle order of budgets!
  Future<bool> updateBatchBudgetsOnly(List<Budget> budgetsInserting) async {
    await batch((batch) {
      batch.insertAll(budgets, budgetsInserting,
          mode: InsertMode.insertOrReplace);
    });
    return true;
  }

  Future<bool> updateBatchCategoryLimitsOnly(
      List<CategoryBudgetLimit> limitsInserting) async {
    await batch((batch) {
      batch.insertAll(categoryBudgetLimits, limitsInserting,
          mode: InsertMode.insertOrReplace);
    });
    return true;
  }

  Future<bool> updateBatchObjectivesOnly(
      List<Objective> objectivesInserting) async {
    await batch((batch) {
      batch.insertAll(objectives, objectivesInserting,
          mode: InsertMode.insertOrReplace);
    });
    return true;
  }

  // Future<bool> createOrUpdateBatchScannerTemplatesOnly(
  //     List<ScannerTemplate> templatesInserting) async {
  //   await batch((batch) {
  //     batch.insertAll(scannerTemplates, templatesInserting,
  //         mode: InsertMode.insertOrReplace);
  //   });
  //   return true;
  // }

  // This doesn't handle order of titles!
  Future<bool> updateBatchAssociatedTitlesOnly(
      List<TransactionAssociatedTitle> associatedTitlesInserting) async {
    await batch((batch) {
      batch.insertAll(associatedTitles, associatedTitlesInserting,
          mode: InsertMode.insertOrReplace);
    });
    return true;
  }

  // Future<int> deleteBatchWalletsGivenPks(List<int> walletPks) async {
  //   return (delete(wallets)..where((tbl) => tbl.walletPk.isIn(walletPks))).go();
  // }

  // Future<bool> deleteBatchWallets(
  //     List<TransactionWallet> walletsDeleting) async {
  //   await batch((batch) {
  //     for (TransactionWallet wallet in walletsDeleting)
  //       batch.delete(wallets, wallet);
  //   });
  //   return true;
  // }

  // Future<int> deleteBatchCategoriesGivenPks(List<int> categoryPks) async {
  //   return (delete(categories)
  //         ..where((tbl) => tbl.categoryPk.isIn(categoryPks)))
  //       .go();
  // }

  // Future<bool> deleteBatchCategories(
  //     List<TransactionCategory> categoriesDeleting) async {
  //   await batch((batch) {
  //     for (TransactionCategory category in categoriesDeleting)
  //       batch.delete(categories, category);
  //   });
  //   return true;
  // }

  // Future<int> deleteBatchBudgetsGivenPks(List<int> budgetPks) async {
  //   return (delete(budgets)..where((tbl) => tbl.budgetPk.isIn(budgetPks))).go();
  // }

  // // This doesn't handle shared budgets!
  // Future<bool> deleteBatchBudgets(List<Budget> budgetsDeleting) async {
  //   await batch((batch) {
  //     for (Budget budget in budgetsDeleting) batch.delete(budgets, budget);
  //   });
  //   return true;
  // }

  // Future<int> deleteBatchCategoryBudgetLimitsGivenPks(
  //     List<int> categoryLimitPks) async {
  //   return (delete(categoryBudgetLimits)
  //         ..where((tbl) => tbl.categoryLimitPk.isIn(categoryLimitPks)))
  //       .go();
  // }

  // Future<bool> deleteBatchCategoryBudgetLimit(
  //     List<CategoryBudgetLimit> categoryBudgetLimitDeleting) async {
  //   await batch((batch) {
  //     for (CategoryBudgetLimit categoryBudgetLimit
  //         in categoryBudgetLimitDeleting)
  //       batch.delete(categoryBudgetLimits, categoryBudgetLimit);
  //   });
  //   return true;
  // }

  // Future<int> deleteBatchAssociatedTitlesGivenTransactionPks(
  //     List<int> associatedTitlePks) async {
  //   return (delete(associatedTitles)
  //         ..where((tbl) => tbl.associatedTitlePk.isIn(associatedTitlePks)))
  //       .go();
  // }

  // // This doesn't handle order of titles!
  // Future<bool> deleteBatchAssociatedTitles(
  //     List<TransactionAssociatedTitle> associatedTitlesDeleting) async {
  //   await batch((batch) {
  //     for (TransactionAssociatedTitle associatedTitle
  //         in associatedTitlesDeleting)
  //       batch.delete(associatedTitles, associatedTitle);
  //   });
  //   return true;
  // }

  // Future<int> deleteBatchTransactionsGivenPks(List<int> transactionPks) async {
  //   return (delete(transactions)
  //         ..where((tbl) => tbl.transactionPk.isIn(transactionPks)))
  //       .go();
  // }

  // // This doesn't handle shared transactions!
  // // updateShared is always false
  // Future<bool> deleteBatchTransactions(
  //     List<Transaction> transactionsDeleting) async {
  //   await batch((batch) {
  //     for (Transaction transaction in transactionsDeleting)
  //       batch.delete(transactions, transaction);
  //   });
  //   return true;
  // }

  // Future<int> deleteBatchScannerTemplatesGivenPks(
  //     List<int> scannerTemplatePks) async {
  //   return (delete(scannerTemplates)
  //         ..where((tbl) => tbl.scannerTemplatePk.isIn(scannerTemplatePks)))
  //       .go();
  // }

  // Future<bool> deleteBatchScannerTemplates(
  //     List<ScannerTemplate> scannerTemplatesDeleting) async {
  //   await batch((batch) {
  //     for (ScannerTemplate scannerTemplate in scannerTemplatesDeleting)
  //       batch.delete(scannerTemplates, scannerTemplate);
  //   });
  //   return true;
  // }

  // ************************************************************
  // ************************************************************

  // create or update a category
  Future<int> createOrUpdateCategory(
    TransactionCategory category, {
    bool updateSharedEntry = true,
    DateTime? customDateTimeModified,
    bool insert = false,
  }) async {
    if (updateSharedEntry == true && appStateSettings["sharedBudgets"] == false)
      updateSharedEntry = false;

    category = category.copyWith(name: category.name.trim());
    category = category.copyWith(
        dateTimeModified: Value(customDateTimeModified ?? DateTime.now()));
    CategoriesCompanion companionToInsert = category.toCompanion(true);

    if (insert) {
      // Use auto incremented ID when inserting
      companionToInsert =
          companionToInsert.copyWith(categoryPk: Value.absent());
    }

    // We need to ensure the value is set back to null, so insert/replace
    int result = await into(categories)
        .insert((companionToInsert), mode: InsertMode.insertOrReplace);

    return result;
  }

  Future<int> createOrUpdateFromSharedBudget(Budget budget,
      {insert = false}) async {
    if (budget.sharedKey != null) {
      Budget sharedBudget;

      try {
        // entry exists, update it
        List<Budget> sharedBudgets = await (select(budgets)
              ..where((t) => t.sharedKey.equals(budget.sharedKey ?? "")))
            .get();
        if (sharedBudgets.isEmpty) throw ("Need to make a new entry");
        sharedBudget = sharedBudgets.first;
        sharedBudget = budget.copyWith(
            budgetPk: sharedBudget.budgetPk,
            order: sharedBudget.order,
            pinned: sharedBudget.pinned);
        // Returns the update without awaiting it, so its errors reach the
        // caller rather than the new-entry path below.
        // ignore: unawaited_return_in_try_block
        return into(budgets).insertOnConflictUpdate(
            sharedBudget.copyWith(dateTimeModified: Value(DateTime.now())));
      } catch (e) {
        int numberOfBudgets = (await database.getAmountOfBudgets());
        // new entry is needed
        sharedBudget = budget.copyWith(
            dateTimeModified: Value(DateTime.now()), order: numberOfBudgets);
        BudgetsCompanion companionToInsert = sharedBudget.toCompanion(true);
        if (insert) {
          // Use auto incremented ID when inserting
          companionToInsert =
              companionToInsert.copyWith(budgetPk: Value.absent());
        }
        return into(budgets).insert((companionToInsert));
      }
    } else {
      return 0;
    }
  }

  Future<Budget> getSharedBudget(String sharedKey) async {
    return (await (select(budgets)..where((t) => t.sharedKey.equals(sharedKey)))
            .get())
        .first;
  }

  Future<List<Transaction>> getAllTransactionsFromCategory(String categoryPk) {
    return (select(transactions)
          ..where((tbl) {
            return tbl.categoryFk.equals(categoryPk);
          })
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
        .get();
  }

  Future<List<Transaction>> getAllTransactionsFromSubCategory(
      String categoryPk) {
    return (select(transactions)
          ..where((tbl) {
            return tbl.subCategoryFk.equals(categoryPk);
          })
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
        .get();
  }

  Future<List<Transaction>> getAllTransactionsFromWallet(String walletPk) {
    return (select(transactions)
          ..where((tbl) {
            return tbl.walletFk.equals(walletPk) & tbl.paid.equals(true);
          })
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
        .get();
  }

  Future<List<Transaction>> getAllTransactionsBelongingToSharedBudget(
      String budgetPk) {
    return (select(transactions)
          ..where((tbl) {
            return tbl.sharedReferenceBudgetPk.equals(budgetPk);
            // & tbl.paid.equals(true);
          })
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
        .get();
  }

  Future<List<Transaction>> getAllTransactionsBelongingToExcludedBudget(
      String budgetPk) {
    return (select(transactions)
          ..where((tbl) {
            return tbl.budgetFksExclude.contains(budgetPk);
          }))
        .get();
  }

  Future<List<Transaction>> getAllTransactionsBelongingToObjective(
      String objectivePk) {
    return (select(transactions)
          ..where((tbl) {
            return tbl.objectiveFk.equals(objectivePk) |
                tbl.objectiveLoanFk.equals(objectivePk);
          })
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
        .get();
  }

  Future<int> createOrUpdateFromSharedTransaction(Transaction transaction,
      {bool insert = false}) async {
    if (transaction.sharedKey != null) {
      Transaction sharedTransaction;
      try {
        // entry exists, update it
        List<Transaction> sharedTransactions = await (select(transactions)
              ..where((t) =>
                  t.sharedKey.equals(transaction.sharedKey ?? "") |
                  t.sharedOldKey.equals(transaction.sharedKey ?? "")))
            .get();
        if (sharedTransactions.isEmpty) throw ("Need to make a new entry");
        sharedTransaction = sharedTransactions[0];
        sharedTransaction = transaction.copyWith(
            transactionPk: sharedTransaction.transactionPk);
        // Returns the update without awaiting it, so its errors reach the
        // caller rather than the new-entry path below.
        // ignore: unawaited_return_in_try_block
        return into(transactions).insertOnConflictUpdate(sharedTransaction
            .copyWith(dateTimeModified: Value(DateTime.now())));
      } catch (e) {
        print(e.toString());
        // new entry is needed
        transaction =
            transaction.copyWith(dateTimeModified: Value(DateTime.now()));
        TransactionsCompanion companionToInsert = transaction.toCompanion(true);
        if (insert) {
          // Use auto incremented ID when inserting
          companionToInsert =
              companionToInsert.copyWith(transactionPk: Value.absent());
        }
        return into(transactions).insert((companionToInsert));
      }
    } else {
      return 0;
    }
  }

  Future<int> deleteFromSharedTransaction(String sharedTransactionKey) async {
    Transaction transactionToDelete = (await (select(transactions)
              ..where((t) => t.sharedKey.equals(sharedTransactionKey)))
            .get())
        .first;
    await createDeleteLog(
        DeleteLogType.Transaction, transactionToDelete.transactionPk);
    int deleted = await (delete(transactions)
          ..where(
              (t) => t.transactionPk.equals(transactionToDelete.transactionPk)))
        .go();
    await clearDanglingLinks();
    return deleted;
  }

  Future<List<Transaction>> get allTransactions => select(transactions).get();

  // create or update a label
  // Future<int> createOrUpdateLabel(TransactionLabel label) {
  //   return into(labels).insertOnConflictUpdate(
  //       label.copyWith(dateTimeModified: Value(DateTime.now())));
  // }

  // create or update a budget

  Budget limitBudgetPeriod(Budget budget) {
    int maxTimePeriodYears = 10;
    int maxTimePeriodMonths = 100;
    int maxTimePeriodWeeks = 500;
    int maxTimePeriodDays = 1000;
    if (budget.reoccurrence == BudgetReoccurence.yearly &&
        budget.periodLength >= maxTimePeriodYears)
      budget = budget.copyWith(periodLength: maxTimePeriodYears);
    else if (budget.reoccurrence == BudgetReoccurence.monthly &&
        budget.periodLength >= maxTimePeriodMonths)
      budget = budget.copyWith(periodLength: maxTimePeriodMonths);
    else if (budget.reoccurrence == BudgetReoccurence.weekly &&
        budget.periodLength >= maxTimePeriodWeeks)
      budget = budget.copyWith(periodLength: maxTimePeriodWeeks);
    else if (budget.reoccurrence == BudgetReoccurence.daily &&
        budget.periodLength >= maxTimePeriodDays)
      budget = budget.copyWith(periodLength: maxTimePeriodDays);

    if (budget.periodLength <= 0) budget = budget.copyWith(periodLength: 1);

    budget = budget.copyWith(
      startDate: budget.startDate.justDay(),
    );
    return budget;
  }

  Future<int> createOrUpdateBudget(Budget budget,
      {bool updateSharedEntry = true, bool insert = false}) async {
    budget = limitBudgetPeriod(budget);

    double maxAmount = 999999999999;
    if (budget.amount >= maxAmount) budget = budget.copyWith(amount: maxAmount);

    if (updateSharedEntry == true && appStateSettings["sharedBudgets"] == false)
      updateSharedEntry = false;

    budget = budget.copyWith(name: budget.name.trim());
    // print(budget);


    budget = budget.copyWith(dateTimeModified: Value(DateTime.now()));
    BudgetsCompanion companionToInsert = budget.toCompanion(true);

    if (insert) {
      // Use auto incremented ID when inserting
      companionToInsert = companionToInsert.copyWith(budgetPk: Value.absent());

      // If homepage section disabled and user added a budget, enable homepage section
      // if (appStateSettings["showPinnedBudgets"] == false &&
      //     budget.pinned == true) {
      //   int amountBudgets = (await getAllBudgets()).length;
      //   if (amountBudgets <= 0) {
      //     await updateSettings("showPinnedBudgets", true,
      //         updateGlobalState: false, pagesNeedingRefresh: [0]);
      //     await updateSettings("showPinnedBudgetsFullScreen", true,
      //         updateGlobalState: false, pagesNeedingRefresh: [0]);
      //   }
      // }
    }

    return into(budgets)
        .insert((companionToInsert), mode: InsertMode.insertOrReplace);
  }

  // get category given key
  Future<TransactionCategory> getCategoryInstance(String categoryPk) {
    return (select(categories)..where((c) => c.categoryPk.equals(categoryPk)))
        .getSingle();
  }

  Future<TransactionCategory?> getCategoryInstanceOrNull(String categoryPk) {
    return (select(categories)..where((c) => c.categoryPk.equals(categoryPk)))
        .getSingleOrNull();
  }

  // get budget given key
  Future<Budget> getBudgetInstance(String budgetPk) {
    return (select(budgets)..where((t) => t.budgetPk.equals(budgetPk)))
        .getSingle();
  }

  Future<Objective> getObjectiveInstance(String objectivePk) {
    return (select(objectives)..where((t) => t.objectivePk.equals(objectivePk)))
        .getSingle();
  }

  Future<Objective?> getObjectiveInstanceOrNull(String objectivePk) {
    return (select(objectives)..where((t) => t.objectivePk.equals(objectivePk)))
        .getSingleOrNull();
  }

  // getIsDifferenceOnlyLoan(objective)
  // This defines what a difference only loan can be
  Expression<bool> getIsDifferenceOnlyLoanFromTable($ObjectivesTable o) {
    if (appStateSettings["longTermLoansDifferenceFeature"] == false)
      return Constant(false);
    return o.amount.equals(-1) & o.type.equals(ObjectiveType.loan.index);
  }

  Future<Objective?> getPersonsLongTermDifferenceLoanInstance(
      String personName) {
    return (select(objectives)
          ..where((o) =>
              (o.name.trim().lower().equals(personName.trim().toLowerCase()) |
                  o.name.equals(personName)) &
              getIsDifferenceOnlyLoanFromTable(o)))
        .getSingleOrNull();
  }

  // get category given name
  // Returns either subcategory or category!
  Future<TransactionCategory> getCategoryInstanceGivenName(String name) async {
    return (await (select(categories)..where((c) => c.name.equals(name))).get())
        .first;
  }

  // Returns either subcategory or category!
  Future<TransactionCategory> getCategoryInstanceGivenNameTrim(
      String name) async {
    return (await (select(categories)
              ..where((c) =>
                  c.name.lower().trim().equals(name.toLowerCase().trim())))
            .get())
        .first;
  }

  Stream<List<TransactionCategory>> watchAllCategories({
    String? searchFor,
    int? limit,
    int? offset,
    List<String>? mainCategoryPks,
    bool? selectedIncome,
    bool hideArchived = false,
  }) {
    return (select(categories)
          ..where((c) => ((hideArchived
                  ? c.archived.equals(false)
                  : Constant(true)) &
              (mainCategoryPks == null
                  ? onlyShowMainCategoryListing(c)
                  : c.mainCategoryPk.isIn(mainCategoryPks)) &
              (selectedIncome == true
                  ? c.income.equals(true) & c.categoryPk.equals("0").not()
                  : selectedIncome == false
                      ? c.income.equals(false) & c.categoryPk.equals("0").not()
                      : Constant(true)) &
              (searchFor == null
                  ? Constant(true)
                  : c.name.matchesSearch(searchFor))))
          ..orderBy([
            (c) => OrderingTerm.asc(c.mainCategoryPk),
            (c) => OrderingTerm.asc(c.order),
          ])
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .watch();
  }

  Stream<List<TransactionActivityLog>> watchAllTransactionActivityLog(
      {int? limit}) {
    final $CategoriesTable subCategories = alias(categories, 'subCategories');
    final $ObjectivesTable objectiveLoans = alias(objectives, 'objectiveLoans');

    final query = select(transactions).join([
      innerJoin(
          categories, categories.categoryPk.equalsExp(transactions.categoryFk)),
      leftOuterJoin(
        budgets,
        budgets.budgetPk.equalsExp(transactions.sharedReferenceBudgetPk),
      ),
      leftOuterJoin(
        objectives,
        objectives.objectivePk.equalsExp(transactions.objectiveFk),
      ),
      leftOuterJoin(
        objectiveLoans,
        objectiveLoans.objectivePk.equalsExp(transactions.objectiveLoanFk),
      ),
      leftOuterJoin(subCategories,
          subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
    ])
      ..limit(limit ?? DEFAULT_LIMIT)
      ..orderBy([OrderingTerm.desc(transactions.dateTimeModified)]);

    return query.watch().map((rows) => rows.map((row) {
          return TransactionActivityLog(
            dateTime:
                row.readTable(transactions).dateTimeModified ?? DateTime.now(),
            transaction: row.readTable(transactions),
            transactionWithCategory: TransactionWithCategory(
              category: row.readTable(categories),
              transaction: row.readTable(transactions),
              budget: row.readTableOrNull(budgets),
              objective: row.readTableOrNull(objectives),
              subCategory: row.readTableOrNull(subCategories),
              objectiveLoan: row.readTableOrNull(objectiveLoans),
            ),
          );
        }).toList());
  }

  Stream<List<TransactionActivityLog>> watchAllTransactionDeleteActivityLog(
      {int? limit}) {
    final query = select(deleteLogs)
      ..where((l) => l.type.equals(DeleteLogType.Transaction.index))
      ..limit(limit ?? DEFAULT_LIMIT)
      ..orderBy([(t) => OrderingTerm.desc(deleteLogs.dateTimeModified)]);

    return query.watch().map((rows) => rows
        .map((DeleteLog row) {
          Transaction? transaction =
              getTransactionFromRecentlyDeleted(row.entryPk);
          return TransactionActivityLog(
            dateTime: row.dateTimeModified,
            deleteLog: row,
            transaction: transaction,
          );
        })
        // Cashcaval: leaves out what the user didn't delete: a transaction that moved off the placeholder
        // key, which leaves a log there, and what the app deleted on its own.
        .where((TransactionActivityLog log) =>
            !hiddenDeletions.contains(log.deleteLog?.entryPk) &&
            (log.transaction != null ||
                log.deleteLog?.entryPk != unsavedTransactionPk))
        .toList());
  }

  Future deleteDeleteLog(String deleteLogPk) async {
    return (delete(deleteLogs)..where((t) => t.deleteLogPk.equals(deleteLogPk)))
        .go();
  }

  Stream<List<CategoryWithDetails>> watchAllMainCategoriesWithDetails({
    String? searchFor,
  }) {
    JoinedSelectStatement<HasResultSet, dynamic> query;
    final totalCount = transactions.transactionPk.count();
    query = (select(categories)
          ..where((c) => (onlyShowMainCategoryListing(c) &
              (searchFor == null
                  ? Constant(true)
                  : c.name.matchesSearch(searchFor))))
          ..orderBy([
            (c) => OrderingTerm.asc(c.order),
          ]))
        .join([
      leftOuterJoin(transactions,
          transactions.categoryFk.equalsExp(categories.categoryPk)),
    ])
      ..groupBy([categories.categoryPk])
      ..addColumns([totalCount]);

    return query.watch().map((rows) => rows.map((row) {
          return CategoryWithDetails(
            category: row.readTable(categories),
            numberTransactions: row.read(totalCount),
          );
        }).toList());
  }

  Stream<Map<String, TransactionCategory>> watchAllCategoriesIndexed() {
    return (select(categories)..orderBy([(w) => OrderingTerm.asc(w.order)]))
        .watch()
        .map((categories) {
      Map<String, TransactionCategory> indexedByPk = {
        for (TransactionCategory category in categories)
          category.categoryPk: category,
      };
      return indexedByPk;
    });
  }

  Stream<Map<String, List<TransactionCategory>>>
      watchAllSubCategoriesIndexedByMainCategoryPk() {
    return (select(categories)..orderBy([(w) => OrderingTerm.asc(w.order)]))
        .watch()
        .map((categories) {
      Map<String, List<TransactionCategory>> indexedByPk = {
        for (TransactionCategory category in categories)
          category.categoryPk: categories
              .where((c) => c.mainCategoryPk == category.categoryPk)
              .toList(),
      };
      return indexedByPk;
    });
  }

  // Stream<Map<String, ListSubCategoriesWithMainCategory>>
  //     watchAllSubCategoriesIndexedByMainCategoryPk() {
  //   final totalCount = transactions.transactionPk.count();

  //   return ((select(categories)..orderBy([(w) => OrderingTerm.asc(w.order)]))
  //           .join([
  //     leftOuterJoin(transactions,
  //         transactions.categoryFk.equalsExp(categories.categoryPk)),
  //   ])
  //         ..groupBy([categories.categoryPk])
  //         ..addColumns([totalCount]))
  //       .watch()
  //       .map((rows) {
  //     Map<String, ListSubCategoriesWithMainCategory> indexedByPk = {};
  //     for (TypedResult row in rows) {
  //       TransactionCategory category = row.readTable(categories);
  //       indexedByPk[category.categoryPk] = ListSubCategoriesWithMainCategory(
  //           mainCategory: CategoryWithDetails(
  //               category: category, numberTransactions: row.read(totalCount)),
  //           subcategories: rows
  //               .where((TypedResult row) =>
  //                   row.readTable(categories).mainCategoryPk ==
  //                   category.categoryPk)
  //               .map((row) => row.readTable(categories))
  //               .toList());
  //     }
  //     return indexedByPk;
  //   });
  // }

  Stream<List<TransactionCategory>> watchAllSubCategoriesOfMainCategory(
      String mainCategoryPk,
      {bool hideArchived = false}) {
    return (select(categories)
          ..where((c) => (c.mainCategoryPk.equals(mainCategoryPk) &
              (hideArchived ? c.archived.equals(false) : Constant(true))))
          ..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .watch();
  }

  Future<List<TransactionCategory>> getAllSubCategoriesOfMainCategory(
      String mainCategoryPk) {
    return (select(categories)
          ..where((c) => (c.mainCategoryPk.equals(mainCategoryPk)))
          ..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .get();
  }

  Stream<List<Objective>> watchAllObjectives({
    String? searchFor,
    int? limit,
    int? offset,
    bool? isIncome,
    bool hideArchived = false,
    bool archivedLast = false,
    required ObjectiveType objectiveType,

    //If null - include both, if true - only difference, if false - no difference
    bool? showDifferenceLoans = null,
  }) {
    return (select(objectives)
          ..where((i) =>
              (hideArchived == true
                  ? i.archived.equals(false)
                  : Constant(true)) &
              (showDifferenceLoans == null
                  ? Constant(true)
                  : getIsDifferenceOnlyLoanFromTable(i)
                      .equals(showDifferenceLoans)) &
              i.type.equals(objectiveType.index) &
              onlyShowBasedOnIncomeObjective(i, isIncome) &
              (searchFor == null
                  ? Constant(true)
                  : i.name.matchesSearch(searchFor)))
          ..orderBy([
            if (archivedLast) (i) => OrderingTerm.asc(i.archived),
            (i) => OrderingTerm.asc(i.order),
          ]))
        .watch();
  }

  Stream<Map<String, TransactionCategory>> watchAllCategoriesMapped(
      {int? limit, int? offset}) {
    return (select(categories)
          ..where((c) => onlyShowMainCategoryListing(c))
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .watch()
        .map((categoryList) => {
              for (TransactionCategory category in categoryList)
                category.categoryPk: category
            });
  }

  Future<List<TransactionCategory>> getAllCategories(
      {int? limit,
      int? offset,
      List<String>? categoryFks,
      bool? allCategories,
      bool includeSubCategories = false}) {
    return (select(categories)
          ..where((c) => ((includeSubCategories == false
                  ? onlyShowMainCategoryListing(c)
                  : Constant(true)) &
              (allCategories != false
                  ? Constant(true)
                  : c.categoryPk.isIn(categoryFks ?? []))))
          ..orderBy([(c) => OrderingTerm.asc(c.order)])
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .get();
  }

  Future<List<String>> getAllCategoryPks(
      {int? limit,
      int? offset,
      List<String>? categoryFks,
      bool? allCategories}) {
    return (select(categories)
          ..where((c) => onlyShowMainCategoryListing(categories))
          ..orderBy([(c) => OrderingTerm.asc(c.order)])
          ..limit(limit ?? DEFAULT_LIMIT, offset: offset ?? DEFAULT_OFFSET))
        .get()
        .then(
            (result) => result.map((category) => category.categoryPk).toList());
  }

  Future<List<Budget>> getAllBudgets({bool? sharedBudgetsOnly}) {
    return (select(budgets)
          ..where((b) => ((sharedBudgetsOnly == null
              ? Constant(true)
              : sharedBudgetsOnly == true
                  ? b.sharedKey.isNotNull()
                  : b.sharedKey.isNull())))
          ..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .get();
  }

  Future<List<CategoryBudgetLimit>> getAllCategorySpendingLimits() {
    return (select(categoryBudgetLimits)).get();
  }

  Future<List<CategoryBudgetLimit>> getAllCategorySpendingLimitsInBudget(
      String budgetPk) {
    return (select(categoryBudgetLimits)
          ..where((l) => l.budgetFk.equals(budgetPk)))
        .get();
  }

  Future<List<Objective>> getAllObjectives(
      {required ObjectiveType objectiveType,
      bool? showDifferenceLoans,
      bool? isArchived}) {
    return (select(objectives)
          ..where((t) =>
              t.type.equals(objectiveType.index) &
              (isArchived == null
                  ? Constant(true)
                  : t.archived.equals(isArchived)) &
              (showDifferenceLoans == null
                  ? Constant(true)
                  : getIsDifferenceOnlyLoanFromTable(objectives)
                      .equals(showDifferenceLoans)))
          ..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .get();
  }

  Future<List<Objective>> getAllObjectivesWithoutType() {
    return (select(objectives)..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .get();
  }

  Stream<List<Budget>> watchAllAddableBudgets({bool archivedLast = true}) {
    return (select(budgets)
          ..where((b) => (b.sharedKey.isNotNull() |
              (b.addedTransactionsOnly.equals(true) & b.sharedKey.isNull())))
          ..orderBy([
            if (archivedLast) (b) => OrderingTerm.asc(b.archived),
            (b) => OrderingTerm.asc(b.order)
          ]))
        .watch();
  }

  Stream<List<Budget>> watchAllNonAddableBudgets() {
    return (select(budgets)
          ..where((b) => (b.addedTransactionsOnly.equals(false)))
          ..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .watch();
  }

  Future<List<String>> getAllMembersOfBudgets() async {
    List<Budget> sharedBudgets = await getAllBudgets(sharedBudgetsOnly: true);
    Set<String> members = {};
    for (Budget budget in sharedBudgets) {
      for (String member in budget.sharedAllMembersEver ?? [])
        members.add(member);
    }
    return members.toList();
  }

  Future<List<Budget>> getAllBudgetsAddedTransactionsOnly() {
    return (select(budgets)
          ..where((b) =>
              (b.addedTransactionsOnly.equals(true) & b.sharedKey.isNull()))
          ..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .get();
  }

  Future<int> getAmountOfCategories() async {
    return (await (select(categories)
              ..where((c) => onlyShowMainCategoryListing(c)))
            .get())
        .length;
  }

  Future<int> getAmountOfSubCategories(String mainCategoryPk) async {
    return (await (select(categories)
              ..where((c) => c.mainCategoryPk.equals(mainCategoryPk)))
            .get())
        .length;
  }

  Future<int> getAmountOfAssociatedTitles() async {
    return (await select(associatedTitles).get()).length;
  }

  Future moveCategory(String categoryPk, int newPosition, int oldPosition,
      {String? mainCategoryPk}) async {
    List<TransactionCategory> categoriesList = await (select(categories)
          ..where((c) => mainCategoryPk == null
              ? onlyShowMainCategoryListing(c)
              : c.mainCategoryPk.equals(mainCategoryPk))
          ..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .get();
    await batch((batch) {
      if (newPosition > oldPosition) {
        for (TransactionCategory category in categoriesList) {
          batch.update(
            categories,
            CategoriesCompanion(
              order: Value(category.order - 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (c) =>
                c.categoryPk.equals(category.categoryPk) &
                c.order.isBiggerOrEqualValue(oldPosition) &
                c.order.isSmallerOrEqualValue(newPosition),
          );
        }
      } else {
        for (TransactionCategory category in categoriesList) {
          batch.update(
            categories,
            CategoriesCompanion(
              order: Value(category.order + 1),
              dateTimeModified: Value(DateTime.now()),
            ),
            where: (c) =>
                c.categoryPk.equals(category.categoryPk) &
                c.order.isBiggerOrEqualValue(newPosition) &
                c.order.isSmallerOrEqualValue(oldPosition),
          );
        }
      }
      batch.update(
        categories,
        CategoriesCompanion(
          order: Value(newPosition),
          dateTimeModified: Value(DateTime.now()),
        ),
        where: (c) => c.categoryPk.equals(categoryPk),
      );
    });
  }

  Future<bool> shiftCategories(int direction, int pastIndexIncluding,
      {String? mainCategoryPk}) async {
    List<TransactionCategory> categoryList = await (select(categories)
          ..where((c) => mainCategoryPk == null
              ? onlyShowMainCategoryListing(c)
              : c.mainCategoryPk.equals(mainCategoryPk))
          ..orderBy([(c) => OrderingTerm.asc(c.order)]))
        .get();
    if (direction == -1 || direction == 1) {
      for (TransactionCategory category in categoryList) {
        await (update(categories)
              ..where(
                (c) =>
                    c.order.isBiggerOrEqualValue(pastIndexIncluding) &
                    c.categoryPk.equals(category.categoryPk),
              ))
            .write(
          CategoriesCompanion(
            order: Value(category.order + direction),
            dateTimeModified: Value(DateTime.now()),
          ),
        );
      }
    } else {
      return false;
    }
    return true;
  }

  // get wallet given name
  Future<TransactionWallet> getWalletInstanceGivenName(String name) async {
    return (await (select(wallets)..where((w) => w.name.equals(name))).get())
        .first;
  }

  // get wallet given name, to lower and trim
  Future<TransactionWallet> getWalletInstanceGivenNameTrim(String name) async {
    return (await (select(wallets)
              ..where((w) =>
                  w.name.lower().trim().equals(name.toLowerCase().trim())))
            .get())
        .first;
  }

  // get wallet given id
  Future<TransactionWallet> getWalletInstance(String walletPk) {
    return (select(wallets)..where((w) => w.walletPk.equals(walletPk)))
        .getSingle();
  }

  Future<TransactionWallet?> getWalletInstanceOrNull(String walletPk) {
    return (select(wallets)..where((w) => w.walletPk.equals(walletPk)))
        .getSingleOrNull();
  }

  Future<ScannerTemplate> getScannerTemplateInstance(String scannerTemplatePk) {
    return (select(scannerTemplates)
          ..where((s) => s.scannerTemplatePk.equals(scannerTemplatePk)))
        .getSingle();
  }

  // delete budget given key
  Future<int> deleteBudget(context, Budget budget) async {
    if (budget.addedTransactionsOnly) {
      // Clear the budget the transactions are added to
      List<Transaction> transactionsAddedToThisBudget =
          await getAllTransactionsBelongingToSharedBudget(budget.budgetPk);
      await moveTransactionsToBudget(transactionsAddedToThisBudget, null);
    }

    List<Transaction> transactionsExcludedFromThisBudget =
        await getAllTransactionsBelongingToExcludedBudget(budget.budgetPk);
    await clearExcludeTransactions(
        transactionsExcludedFromThisBudget, budget.budgetPk);

    if (appStateSettings["lineGraphDisplayType"] ==
            LineGraphDisplay.Budget.index &&
        appStateSettings["lineGraphReferenceBudgetPk"] == budget.budgetPk) {
      updateSettings(
        "lineGraphDisplayType",
        LineGraphDisplay.Default30Days.index,
        pagesNeedingRefresh: [0],
        updateGlobalState: false,
      );
    }

    await shiftBudgets(-1, budget.order);
    await deleteCategoryBudgetLimitsInBudget(budget.budgetPk);
    await deleteSpansOfBudget(this, budget.budgetPk);
    await createDeleteLog(DeleteLogType.Budget, budget.budgetPk);
    return (delete(budgets)..where((b) => b.budgetPk.equals(budget.budgetPk)))
        .go();
  }

  Future<int> deleteObjective(context, Objective objective) async {
    // Clear the objective the transactions are added to
    List<Transaction> transactionsAddedToThisObjective =
        await getAllTransactionsBelongingToObjective(objective.objectivePk);
    await moveTransactionsToObjective(
        transactionsAddedToThisObjective, null, ObjectiveType.goal);
    await moveTransactionsToObjective(
        transactionsAddedToThisObjective, null, ObjectiveType.loan);

    await shiftObjectives(-1, objective.order, objectiveType: objective.type);
    await createDeleteLog(DeleteLogType.Objective, objective.objectivePk);
    return (delete(objectives)
          ..where((b) => b.objectivePk.equals(objective.objectivePk)))
        .go();
  }

  //delete transaction given key
  Future deleteTransaction(String transactionPk,
      {bool updateSharedEntry = true}) async {
    await createDeleteLog(DeleteLogType.Transaction, transactionPk);
    await (delete(transactionToTagLinks)
          ..where((l) => l.transactionPk.equals(transactionPk)))
        .go();
    await (delete(transactionToPersonLinks)
          ..where((l) => l.transactionPk.equals(transactionPk)))
        .go();
    await (delete(transactionDismissedHashtags)
          ..where((d) => d.transactionPk.equals(transactionPk)))
        .go();
    int deleted = await (delete(transactions)
          ..where((t) => t.transactionPk.equals(transactionPk)))
        .go();
    await clearDanglingLinks();
    await clearLostTransferLinks(this);
    return deleted;
  }

  Future deleteTransactions(List<String> transactionPks,
      {bool updateSharedEntry = true}) async {
    await createDeleteLogs(DeleteLogType.Transaction, transactionPks);
    await (delete(transactionToTagLinks)
          ..where((l) => l.transactionPk.isIn(transactionPks)))
        .go();
    await (delete(transactionToPersonLinks)
          ..where((l) => l.transactionPk.isIn(transactionPks)))
        .go();
    await (delete(transactionDismissedHashtags)
          ..where((d) => d.transactionPk.isIn(transactionPks)))
        .go();
    int deleted = await (delete(transactions)
          ..where((t) => t.transactionPk.isIn(transactionPks)))
        .go();
    await clearDanglingLinks();
    await clearLostTransferLinks(this);
    return deleted;
  }

  // Clears the link of each row whose main transaction is gone. Runs after a delete, so a refund whose
  // purchase was deleted stays as plain income.
  Future<void> clearDanglingLinks() async {
    await customUpdate(
      "UPDATE transactions SET linked_transaction_fk = NULL, link_type = NULL, "
      "date_time_modified = ? WHERE linked_transaction_fk IS NOT NULL AND "
      "linked_transaction_fk NOT IN (SELECT transaction_pk FROM transactions)",
      variables: [Variable<DateTime>(DateTime.now())],
      updates: {transactions},
      updateKind: UpdateKind.update,
    );
    await customUpdate(
      "UPDATE transactions SET linked_composite_fk = '$linkTakenOff', link_type = NULL, "
      "date_time_modified = ? WHERE linked_composite_fk <> '$linkTakenOff' AND "
      "linked_composite_fk NOT IN (SELECT composite_pk FROM composite_transactions)",
      variables: [Variable<DateTime>(DateTime.now())],
      updates: {transactions},
      updateKind: UpdateKind.update,
    );
  }

  // Returns a transaction that is about to be deleted as the activity log keeps it: a side of a transfer names the
  // other side, also when that one holds the link. The deletion clears the link of the side that stays, so this lets a
  // restored side find its partner again (freeTransferLink).
  Future<Transaction> namingItsOtherSide(Transaction transaction) async {
    if (transaction.pairedTransactionFk != null) return transaction;
    Transaction? other =
        await getCloselyRelatedBalanceCorrectionTransaction(transaction);
    return other == null || other.compositeFk != null
        ? transaction
        : transaction.copyWith(pairedTransactionFk: Value(other.transactionPk));
  }

  // Returns a transaction that is about to be restored without its link when the row that it names can't be its other
  // side any more: it has a partner, or it is no balance correction now.
  Future<Transaction> freeTransferLink(Transaction transaction) async {
    if (transaction.pairedTransactionFk == null) return transaction;
    Transaction? other =
        await tryGetTransactionFromPk(transaction.pairedTransactionFk!);
    if (other == null || await canTakePartner(other)) return transaction;
    return transaction.copyWith(pairedTransactionFk: Value(null));
  }

  // Whether a row can become the other side of a transfer: a plain balance correction that is in no pair.
  Future<bool> canTakePartner(Transaction transaction) async =>
      transaction.categoryFk == "0" &&
      transaction.compositeFk == null &&
      transaction.pairedTransactionFk == null &&
      await (select(transactions)
                ..where((t) =>
                    t.pairedTransactionFk.equals(transaction.transactionPk))
                ..limit(1))
              .getSingleOrNull() ==
          null;

  // Returns the keys among `transactionPks` that other rows link to.
  Future<Set<String>> linkTargetsAmong(Iterable<String> transactionPks) async {
    List<String> pks = transactionPks.toSet().toList();
    if (pks.isEmpty) return {};
    final query = selectOnly(transactions, distinct: true)
      ..addColumns([transactions.linkedTransactionFk])
      ..where(transactions.linkedTransactionFk.isIn(pks));
    return {
      for (TypedResult row in await query.get())
        row.read(transactions.linkedTransactionFk)!
    };
  }

  Future forceDeleteBudgets(List<String> budgetPks) async {
    return (delete(budgets)..where((t) => t.budgetPk.isIn(budgetPks))).go();
  }

  Future forceDeleteObjectives(List<String> objectivePks) async {
    return (delete(objectives)..where((t) => t.objectivePk.isIn(objectivePks)))
        .go();
  }

  Future deleteCategoryBudgetLimit(String categoryLimitPk) async {
    await createDeleteLog(DeleteLogType.CategoryBudgetLimit, categoryLimitPk);
    return (delete(categoryBudgetLimits)
          ..where((t) => t.categoryLimitPk.equals(categoryLimitPk)))
        .go();
  }

  Future unAssignSubCategoryFromTransactions(String categoryPk) async {
    List<Transaction> transactionsWithSubCategory =
        await getAllTransactionsFromSubCategory(categoryPk);
    List<Transaction> transactionsInserting = [];
    for (Transaction transaction in transactionsWithSubCategory) {
      transactionsInserting.add(transaction.copyWith(
          subCategoryFk: Value(null), dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchTransactionsOnly(transactionsInserting);
  }

  Future changeTransactionsTitle(
      List<Transaction> transactionsToUpdate, String title) async {
    List<Transaction> transactionsInserting = [];
    for (Transaction transaction in transactionsToUpdate) {
      transactionsInserting.add(transaction.copyWith(
          name: title.trim(), dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchTransactionsOnly(transactionsInserting);
  }

  Future changeTransactionsNote(
      List<Transaction> transactionsToUpdate, String note) async {
    await updateBatchTransactionsOnly([
      for (Transaction transaction in transactionsToUpdate)
        transaction.copyWith(
            note: note.trim(), dateTimeModified: Value(DateTime.now()))
    ]);
  }

  // Gives every transaction an amount the size of amount. Each keeps its account and the sign its
  // income flag calls for.
  Future changeTransactionsAmount(
      List<Transaction> transactionsToUpdate, double amount) async {
    await updateBatchTransactionsOnly([
      for (Transaction transaction in transactionsToUpdate)
        withAbsoluteAmount(transaction, amount)
            .copyWith(dateTimeModified: Value(DateTime.now()))
    ]);
  }

  // Marks the transactions as income or expense and returns the number changed. Skips the ones
  // canBulkSetIncome rejects and the ones that already match.
  Future<int> setTransactionsIncome(
      List<Transaction> transactionsToUpdate, bool income) async {
    Set<String> targets = await linkTargetsAmong(
        transactionsToUpdate.map((t) => t.transactionPk));
    List<Transaction> transactionsChanged = [];
    for (Transaction transaction in transactionsToUpdate) {
      if (canBulkSetIncome(transaction,
              isTarget: targets.contains(transaction.transactionPk)) ==
          false) continue;
      Transaction updated = withIncome(transaction, income);
      if (updated.income == transaction.income &&
          updated.amount == transaction.amount) continue;
      transactionsChanged
          .add(updated.copyWith(dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchTransactionsOnly(transactionsChanged);
    return transactionsChanged.length;
  }

  // Includes or excludes the amounts of the transactions and returns the number changed. Skips the
  // ones canBulkSetIncluded rejects and the ones that already match.
  Future<int> setTransactionsIncluded(
      List<Transaction> transactionsToUpdate, bool included) async {
    List<Transaction> transactionsChanged = [
      for (Transaction transaction in transactionsToUpdate)
        if (canBulkSetIncluded(transaction) && transaction.paid != included)
          transaction.copyWith(
              paid: included, dateTimeModified: Value(DateTime.now()))
    ];
    await updateBatchTransactionsOnly(transactionsChanged);
    return transactionsChanged.length;
  }

  // Deletes a category with its transactions, titles, budget limits and subcategories.
  Future deleteCategory(String categoryPk, int order) async {
    await clearCompositeCategory(this, categoryPk);
    await deleteCategoryTitles(categoryPk);
    await deleteCategoryTransactions(categoryPk);
    // The last subcategory goes first, so none of the others moves up.
    for (TransactionCategory subCategory
        in (await getAllSubCategoriesOfMainCategory(categoryPk)).reversed) {
      await deleteCategory(subCategory.categoryPk, subCategory.order);
    }
    await unAssignSubCategoryFromTransactions(categoryPk);
    await deleteCategoryBudgetLimitsInCategory(categoryPk);
    // List<Transaction> sharedTransactionsInCategory =
    //     await getAllTransactionsSharedInCategory(categoryPk);
    // print(sharedTransactionsInCategory);
    // await Future.wait([
    //   for (Transaction transaction in sharedTransactionsInCategory)
    //     // delete shared transactions one by one, need to update the server
    //     deleteTransaction(transaction.transactionPk)
    // ]);
    TransactionCategory category = await getCategoryInstance(categoryPk);
    if (category.mainCategoryPk != null) {
      // a subcategory
      await shiftCategories(-1, order, mainCategoryPk: category.mainCategoryPk);
    } else {
      await shiftCategories(-1, order);
    }
    // print("DELETING");
    // print(categoryPk);
    await createDeleteLog(DeleteLogType.TransactionCategory, categoryPk);
    return (delete(categories)..where((c) => c.categoryPk.equals(categoryPk)))
        .go();
  }

  Future<List<Transaction>> getAllTransactionsSharedInCategory(categoryFk) {
    return (select(transactions)
          ..where((tbl) {
            return tbl.sharedKey.isNotNull() &
                tbl.categoryFk.equals(categoryFk);
          }))
        .get();
  }

  //delete transactions that belong to specific category key
  Future deleteCategoryTransactions(String categoryPk) async {
    List<Transaction> transactionsToDelete = await (select(transactions)
          ..where((t) => t.categoryFk.equals(categoryPk)))
        .get();
    List<String> transactionPks = transactionsToDelete
        .map((transaction) => transaction.transactionPk)
        .toList();
    await createDeleteLogs(DeleteLogType.Transaction, transactionPks);
    int deleted = await (delete(transactions)
          ..where((t) => t.categoryFk.equals(categoryPk)))
        .go();
    await clearDanglingLinks();
    return deleted;
  }

  //delete associatedTitles that belong to specific category key
  Future deleteCategoryTitles(String categoryPk) async {
    List<TransactionAssociatedTitle> titlesToDelete =
        await (select(associatedTitles)
              ..where((t) => t.categoryFk.equals(categoryPk)))
            .get();
    List<String> titlePks =
        titlesToDelete.map((title) => title.associatedTitlePk).toList();
    await createDeleteLogs(DeleteLogType.TransactionAssociatedTitle, titlePks);
    await (delete(associatedTitles)
          ..where((t) => t.categoryFk.equals(categoryPk)))
        .go();
    await fixOrderAssociatedTitles();
    return;
  }

  Future deleteCategoryBudgetLimitsInBudget(String budgetPk) async {
    List<CategoryBudgetLimit> limitsToDelete =
        await (select(categoryBudgetLimits)
              ..where((t) => t.budgetFk.equals(budgetPk)))
            .get();
    List<String> limitPks =
        limitsToDelete.map((limit) => limit.categoryLimitPk).toList();
    await createDeleteLogs(DeleteLogType.CategoryBudgetLimit, limitPks);
    return (delete(categoryBudgetLimits)
          ..where((t) => t.budgetFk.equals(budgetPk)))
        .go();
  }

  Future deleteCategoryBudgetLimitsInCategory(String categoryPk) async {
    List<CategoryBudgetLimit> limitsToDelete =
        await (select(categoryBudgetLimits)
              ..where((t) => t.categoryFk.equals(categoryPk)))
            .get();
    List<String> limitPks =
        limitsToDelete.map((limit) => limit.categoryLimitPk).toList();
    await createDeleteLogs(DeleteLogType.CategoryBudgetLimit, limitPks);
    return (delete(categoryBudgetLimits)
          ..where((t) => t.categoryFk.equals(categoryPk)))
        .go();
  }

  //delete wallet given key
  Future deleteWallet(String walletPk, int order) async {
    TransactionWallet? newPrimaryCandidate;

    if (walletPk == "0") {
      newPrimaryCandidate = (await (select(wallets)
                ..where((w) => w.walletPk.isNotValue("0"))
                ..orderBy([(w) => OrderingTerm.asc(w.order)]))
              .get())
          .firstOrNull;
      if (newPrimaryCandidate == null)
        throw "Can't find another wallet to make default";
    }

    if (appStateSettings["selectedWalletPk"] == walletPk) {
      setPrimaryWallet("0");
    }
    // Cashcaval: the wallet's external account goes first; its Cashcaval transactions go below.
    await externalAccountsDao.unlinkAccountsOfWallet(walletPk);
    await takeAccountOutOfComposites(this, walletPk);
    await database.deleteWalletsTransactions(walletPk);
    await database.shiftWallets(-1, order);
    await createDeleteLog(DeleteLogType.TransactionWallet, walletPk);
    await (delete(wallets)..where((w) => w.walletPk.equals(walletPk))).go();

    if (newPrimaryCandidate != null && walletPk == "0") {
      await convertToPrimaryWallet(newPrimaryCandidate);
    }

    return;
  }

  Future convertToPrimaryWallet(TransactionWallet sourceWallet) async {
    // If the source if the main wallet (we cannot delete it)
    // Move transactions the other way and update parameters if moving to main wallet

    // Update the primary wallet to match old, create an entirely new wallet copy under "0"
    await database
        .createOrUpdateWallet(sourceWallet.copyWith(walletPk: "0")); // "0"
    // Force move transactions over from old to new "0"
    await database.transferTransactionsOnly(sourceWallet.walletPk, "0");
    // Cashcaval: the external account follows the transactions.
    await externalAccountsDao.moveAccountsToWallet(sourceWallet.walletPk, "0");
    // Cashcaval: so do the budgets, goals and settings that name the account.
    await moveAccountReferences(this, sourceWallet.walletPk, "0");
    // Delete the duplicate, the old
    await database.deleteWallet(sourceWallet.walletPk, sourceWallet.order);
    await database.fixOrderWallets();
  }

  Future<bool> moveWalletTransactions(
    AllWallets allWallets,
    String? walletPk,
    String toWalletPk, {
    List<Transaction>? transactionsToMove,
  }) async {
    List<Transaction> transactionsForMove = transactionsToMove ??
        (await (select(transactions)
              ..where((tbl) {
                return tbl.walletFk.equals(walletPk!);
              }))
            .get());
    List<Transaction> allTransactionsToUpdate = [];
    String toCurrency = allWallets.indexedByPk[toWalletPk]?.currency ?? "usd";
    for (Transaction transaction in transactionsForMove) {
      String fromCurrency =
          allWallets.indexedByPk[transaction.walletFk]?.currency ?? "usd";
      // Cashcaval: a payment in another currency keeps what was paid, at the rate of its day.
      Transaction? payment = transaction.originalAmount == null || fromCurrency == toCurrency
          ? null
          : movedToAccountCurrency(transaction,
              accountCurrency: toCurrency,
              decimals: allWallets.indexedByPk[toWalletPk]?.decimals ?? 2);
      if (payment != null) {
        allTransactionsToUpdate.add(payment.copyWith(
          dateTimeModified: Value(DateTime.now()),
          walletFk: toWalletPk,
        ));
        continue;
      }
      Transaction moved = transaction.copyWith(
        amount: (amountRatioFromToCurrency(fromCurrency, toCurrency) ?? 1) *
            transaction.amount,
        dateTimeModified: Value(DateTime.now()),
        walletFk: toWalletPk,
      );
      // Cashcaval: a fixed rate is per unit of the account's currency, so another currency drops it.
      if (fromCurrency != toCurrency) {
        moved = moved.copyWith(
          exchangeRate: Value(null),
          exchangeRateCurrency: Value(null),
          exchangeRateOrigin: Value(null),
          originalAmount: Value(null),
          originalCurrency: Value(null),
          amountSource: Value(null),
        );
      }
      allTransactionsToUpdate.add(moved);
    }
    await updateBatchTransactionsOnly(allTransactionsToUpdate);
    await legsFollowItems(this, transactionsForMove);
    // Cashcaval: the kept total of a composite is in the currency of its account.
    await totalsFollowItems(this, {
      for (Transaction transaction in transactionsForMove)
        if (allWallets.indexedByPk[transaction.walletFk]?.currency != toCurrency)
          ?transaction.compositeFk,
    }, modifiedAt: DateTime.now());
    return true;
  }

  Future<bool> transferTransactionsOnly(
      String walletPk, String toWalletPk) async {
    List<Transaction> transactionsForMove = (await (select(transactions)
          ..where((tbl) {
            return tbl.walletFk.equals(walletPk);
          }))
        .get());
    List<Transaction> allTransactionsToUpdate = [];
    for (Transaction transaction in transactionsForMove) {
      allTransactionsToUpdate.add(transaction.copyWith(
        dateTimeModified: Value(DateTime.now()),
        walletFk: toWalletPk,
      ));
    }
    await updateBatchTransactionsOnly(allTransactionsToUpdate);
    return true;
  }

  // Moves the transactions to the day of dateCreated. With keepTime, each keeps its own time of
  // day. Without it, all get the time of dateCreated.
  Future updateDateTimeCreatedOfTransactions(
      List<Transaction> transactionsToUpdate, DateTime dateCreated,
      {bool keepTime = false}) async {
    List<Transaction> allTransactionsToUpdate = [];
    Map<String, TransactionWallet> accounts = {
      for (TransactionWallet w in await getAllWallets()) w.walletPk: w,
    };
    int secondOffset = 0;
    // Apply second offset so transactions don't switch when they are edited and have exact same date
    for (Transaction transaction in transactionsToUpdate) {
      allTransactionsToUpdate.add(atRateOfItsDay(
        transaction.copyWith(
          dateCreated: keepTime
              ? onDayKeepingTime(transaction.dateCreated, dateCreated)
              : dateCreated.add(Duration(seconds: secondOffset)),
          dateTimeModified: Value(DateTime.now()),
        ),
        account: accounts[transaction.walletFk],
        copied: false,
      ));
      secondOffset++;
    }
    await updateBatchTransactionsOnly(allTransactionsToUpdate);
    // Cashcaval: an estimate has another amount on another day.
    await legsFollowItems(this, transactionsToUpdate);
  }

  // Returns the number of updates transactions
  Future<int> moveTransactionsToBudget(
      List<Transaction> transactionsToMove, String? addedBudgetPk) async {
    List<Transaction> allTransactionsToUpdate = [];
    for (Transaction transaction in transactionsToMove) {
      // if (addedBudgetPk == null ||
      //     canAddToBudget(transaction.income, transaction.type)) {
      allTransactionsToUpdate.add(transaction.copyWith(
        sharedReferenceBudgetPk: Value(addedBudgetPk),
        dateTimeModified: Value(DateTime.now()),
      ));
    }
    await updateBatchTransactionsOnly(allTransactionsToUpdate);
    return allTransactionsToUpdate.length;
  }

  // Returns the number of updates transactions
  Future<int> clearExcludeTransactions(List<Transaction> transactionsToMove,
      String? excludedBudgetPkToClear) async {
    List<Transaction> allTransactionsToUpdate = [];
    for (Transaction transaction in transactionsToMove) {
      List<String> budgetFksExclude = transaction.budgetFksExclude ?? [];
      budgetFksExclude.remove(excludedBudgetPkToClear);
      allTransactionsToUpdate.add(transaction.copyWith(
        budgetFksExclude:
            Value(budgetFksExclude.isEmpty ? null : budgetFksExclude),
        dateTimeModified: Value(DateTime.now()),
      ));
    }
    await updateBatchTransactionsOnly(allTransactionsToUpdate);
    return allTransactionsToUpdate.length;
  }

  Future<int> moveTransactionsToObjective(List<Transaction> transactionsToMove,
      String? objectivePk, ObjectiveType objectiveType) async {
    List<Transaction> allTransactionsToUpdate = [];
    for (Transaction transaction in transactionsToMove) {
      if (objectiveType == ObjectiveType.goal) {
        if (objectivePk == null) {
          transaction = transaction.copyWith(
            objectiveFk: Value(null),
          );
        } else {
          transaction = transaction.copyWith(
            objectiveFk: Value(objectivePk),
            objectiveLoanFk: Value(null),
          );
        }
      } else if (objectiveType == ObjectiveType.loan) {
        if (objectivePk == null) {
          transaction = transaction.copyWith(
            objectiveLoanFk: Value(null),
          );
        } else {
          transaction = transaction.copyWith(
            objectiveFk: Value(null),
            objectiveLoanFk: Value(objectivePk),
          );
        }
      }

      transaction = cleanseTransactionForLongTermLoan(transaction);

      transaction = transaction.copyWith(
        dateTimeModified: Value(DateTime.now()),
      );

      allTransactionsToUpdate.add(transaction);
    }
    await updateBatchTransactionsOnly(allTransactionsToUpdate);
    return allTransactionsToUpdate.length;
  }

  Future moveTransactionsToCategory(List<Transaction> transactionsToMove,
      String categoryPk, String? subCategoryPk, bool clearSubcategory) async {
    List<Transaction> allTransactionsToUpdate = [];
    if (clearSubcategory == false && subCategoryPk == null) {
      List<String> subCategories =
          (await database.getAllSubCategoriesOfMainCategory(categoryPk))
              .map((c) => c.categoryPk)
              .toList();
      for (Transaction transaction in transactionsToMove) {
        bool clearSubCategory = true;
        if (subCategories.contains(transaction.subCategoryFk)) {
          clearSubCategory = false;
        }
        allTransactionsToUpdate.add(transaction.copyWith(
          categoryFk: categoryPk,
          dateTimeModified: Value(DateTime.now()),
          subCategoryFk: Value(
              clearSubCategory == true ? null : transaction.subCategoryFk),
        ));
      }
    } else {
      for (Transaction transaction in transactionsToMove) {
        allTransactionsToUpdate.add(transaction.copyWith(
          categoryFk: categoryPk,
          dateTimeModified: Value(DateTime.now()),
          subCategoryFk: Value(subCategoryPk),
        ));
      }
    }

    await updateBatchTransactionsOnly(allTransactionsToUpdate);
    if (transactionsToMove.any((t) => t.categoryFk == "0")) {
      await clearLostTransferLinks(this);
    }
    return true;
  }

  // Scanner templates are not synced, so their deletion needs no delete log.
  Future deleteScannerTemplate(String scannerTemplatePk) async {
    await createDeleteLog(DeleteLogType.ScannerTemplate, scannerTemplatePk);
    return (delete(scannerTemplates)
          ..where((s) => s.scannerTemplatePk.equals(scannerTemplatePk)))
        .go();
  }

  //delete transactions that belong to specific wallet key
  Future deleteWalletsTransactions(String walletPk) async {
    List<Transaction> transactionPkForDelete = await (select(transactions)
          ..where((tbl) {
            return tbl.walletFk.equals(walletPk);
          }))
        .get();
    List<String> transactionPks =
        transactionPkForDelete.map((t) => t.transactionPk).toList();
    await createDeleteLogs(DeleteLogType.Transaction, transactionPks);
    int deleted = await (delete(transactions)
          ..where((t) => t.walletFk.equals(walletPk)))
        .go();
    await clearDanglingLinks();
    return deleted;
  }

  //delete associated title given key
  Future deleteAssociatedTitle(String associatedTitlePk, int order) async {
    await database.shiftAssociatedTitles(-1, order);
    await createDeleteLog(
        DeleteLogType.TransactionAssociatedTitle, associatedTitlePk);
    return (delete(associatedTitles)
          ..where((t) => t.associatedTitlePk.equals(associatedTitlePk)))
        .go();
  }

  Future mergeAndDeleteSubCategory(TransactionCategory subCategoryFrom,
      TransactionCategory subCategoryTo) async {
    List<Transaction> transactionsToUpdate =
        await getAllTransactionsFromSubCategory(subCategoryFrom.categoryPk);

    List<Transaction> transactionsEdited = [];
    for (Transaction transaction in transactionsToUpdate) {
      transactionsEdited.add(transaction.copyWith(
          subCategoryFk: Value(subCategoryTo.categoryPk),
          dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchTransactionsOnly(transactionsEdited);
    await moveCompositeSubCategory(this, subCategoryFrom.categoryPk,
        subCategoryPk: subCategoryTo.categoryPk);
    await moveCategoryReferences(
        this, subCategoryFrom.categoryPk, subCategoryTo.categoryPk);

    // Delete the old subcategory
    await database.deleteCategory(
      subCategoryFrom.categoryPk,
      subCategoryFrom.order,
    );
  }

  Future makeMainCategoryIntoSubcategory(
      TransactionCategory categoryFrom, TransactionCategory categoryTo) async {
    List<Transaction> transactionsToUpdate =
        await getAllTransactionsFromCategory(categoryFrom.categoryPk);
    List<Transaction> transactionsEdited = [];
    for (Transaction transaction in transactionsToUpdate) {
      transactionsEdited.add(transaction.copyWith(
          categoryFk: categoryTo.categoryPk,
          subCategoryFk: Value(categoryFrom.categoryPk),
          dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchTransactionsOnly(transactionsEdited);
    await moveCompositeCategory(this, categoryFrom.categoryPk,
        categoryPk: categoryTo.categoryPk,
        subCategoryPk: Value(categoryFrom.categoryPk));

    await shiftCategories(-1, categoryFrom.order);

    await database.createOrUpdateCategory(
      categoryFrom.copyWith(
        mainCategoryPk: Value(categoryTo.categoryPk),
        order: await database.getAmountOfSubCategories(categoryTo.categoryPk),
      ),
    );
  }

  Future makeSubcategoryIntoMainCategory(
      TransactionCategory categoryFrom) async {
    List<Transaction> transactionsToUpdate =
        await getAllTransactionsFromSubCategory(categoryFrom.categoryPk);
    List<Transaction> transactionsEdited = [];
    for (Transaction transaction in transactionsToUpdate) {
      transactionsEdited.add(
        transaction.copyWith(
          categoryFk: categoryFrom.categoryPk,
          subCategoryFk: Value(null),
          dateTimeModified: Value(DateTime.now()),
        ),
      );
    }
    await updateBatchTransactionsOnly(transactionsEdited);
    await moveCompositeSubCategory(this, categoryFrom.categoryPk,
        categoryPk: categoryFrom.categoryPk, subCategoryPk: null);

    await shiftCategories(-1, categoryFrom.order,
        mainCategoryPk: categoryFrom.mainCategoryPk);

    await database.createOrUpdateCategory(
      categoryFrom.copyWith(
        mainCategoryPk: Value(null),
        order: await database.getAmountOfCategories(),
      ),
    );
  }

  Future mergeAndDeleteCategory(
      TransactionCategory categoryFrom, TransactionCategory categoryTo) async {
    List<Transaction> transactionsToUpdate =
        await getAllTransactionsFromCategory(categoryFrom.categoryPk);
    // This is good for shared budgets, but shared is discontinued
    // for (Transaction transaction in transactionsToUpdate) {
    //   Transaction transactionEdited =
    //       transaction.copyWith(categoryFk: categoryTo.categoryPk);
    //   await database.createOrUpdateTransaction(transactionEdited);
    // }
    List<Transaction> transactionsEdited = [];
    for (Transaction transaction in transactionsToUpdate) {
      transactionsEdited.add(transaction.copyWith(
          categoryFk: categoryTo.categoryPk,
          subCategoryFk: Value(transaction.subCategoryFk),
          dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchTransactionsOnly(transactionsEdited);
    if (categoryFrom.categoryPk == "0") await clearLostTransferLinks(this);
    // The subcategories move along below, so a composite keeps the one it has.
    await moveCompositeCategory(this, categoryFrom.categoryPk,
        categoryPk: categoryTo.categoryPk);
    await moveCategoryReferences(
        this, categoryFrom.categoryPk, categoryTo.categoryPk);

    List<TransactionAssociatedTitle> associatedTitlesToUpdate =
        await getAllAssociatedTitlesInCategory(categoryFrom.categoryPk);
    List<TransactionAssociatedTitle> associatedTitlesEdited = [];
    for (TransactionAssociatedTitle title in associatedTitlesToUpdate) {
      associatedTitlesEdited.add(title.copyWith(
          categoryFk: categoryTo.categoryPk,
          dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchAssociatedTitlesOnly(associatedTitlesEdited);

    // Move all subcategories into the new category
    List<TransactionCategory> allSubCategories = await database
        .getAllSubCategoriesOfMainCategory(categoryFrom.categoryPk);
    List<TransactionCategory> categoriesEdited = [];
    int order =
        await database.getAmountOfSubCategories(categoryFrom.categoryPk);
    for (TransactionCategory category in allSubCategories) {
      categoriesEdited.add(
        category.copyWith(
          mainCategoryPk: Value(categoryTo.categoryPk),
          dateTimeModified: Value(DateTime.now()),
          order: order,
        ),
      );
      order = order + 1;
    }
    await updateBatchCategoriesOnly(categoriesEdited);

    // Delete the old category
    await database.deleteCategory(categoryFrom.categoryPk, categoryFrom.order);
  }

  // Returns the accounts that a total needs a query for: the ones a filter names, or every account. A
  // query for any other account could only add zero, and with many accounts those queries make up most
  // of the time that an account's page takes to open. A filter that names no known account keeps them all,
  // because a total without any query never answers.
  Iterable<TransactionWallet> accountsToTotal(
      AllWallets allWallets, List<String>? filteredWalletPks) {
    if (filteredWalletPks == null || filteredWalletPks.isEmpty) return allWallets.list;
    List<TransactionWallet> named = [
      for (TransactionWallet wallet in allWallets.list)
        if (filteredWalletPks.contains(wallet.walletPk)) wallet,
    ];
    return named.isEmpty ? allWallets.list : named;
  }

  // Groups the accounts of a total by their currency. The accounts of one currency are converted the same way, so
  // one query covers them all. Building a query takes longer than running it, and a card on Home needs several.
  Map<String?, List<String>> accountsByCurrency(
      Iterable<TransactionWallet> accounts, List<String>? walletPks) {
    Map<String?, List<String>> byCurrency = {};
    for (TransactionWallet wallet in accounts) {
      if (walletPks != null && !walletPks.contains(wallet.walletPk)) continue;
      byCurrency.putIfAbsent(wallet.currency, () => []).add(wallet.walletPk);
    }
    return byCurrency;
  }

  Stream<double?> totalDoubleStream(List<Stream<double?>> mergedStreams) {
    return newestOfEach(mergedStreams)
        .map((list) => list.where((x) => x != null))
        .map((list) => list.reduce((acc, val) => (acc ?? 0) + (val ?? 0)));
  }

  Stream<List<CategoryWithTotal>> totalCategoryTotalStream(
      List<Stream<List<CategoryWithTotal>>> mergedStreams) {
    return newestOfEach(mergedStreams).map((lists) {
      final Map<String, CategoryWithTotal> categoryTotals = {};
      for (final list in lists) {
        for (final item in list) {
          categoryTotals[item.category.categoryPk] = CategoryWithTotal(
            category: item.category,
            total: item.total +
                (categoryTotals[item.category.categoryPk]?.total ?? 0),
            transactionCount: item.transactionCount +
                (categoryTotals[item.category.categoryPk]?.transactionCount ??
                    0),
            categoryBudgetLimit: item.categoryBudgetLimit,
          );
        }
      }
      List<CategoryWithTotal> categoryWithTotalsSorted = categoryTotals.values
          .toList()
        ..sort((a, b) => b.total.abs().compareTo(a.total.abs()));
      return categoryWithTotalsSorted;
    });
  }

  // If a category budget limit is not tied to an existing wallet,
  // make it the primary currency
  // This is because the total banner category limits would be incorrect
  // (Would not default to a factor of one since we loop through the wallets,
  // not the wallets that the limits exist in)
  //
  // Also delete any spending category limit that is not tied to any category
  Future<bool> fixWanderingCategoryLimitsInBudget({
    required AllWallets allWallets,
  }) async {
    List<CategoryBudgetLimit> wanderingLimits =
        await (select(categoryBudgetLimits)
              ..where((t) => t.walletFk.isNotIn(allWallets.indexedByPk.keys)))
            .get();
    for (CategoryBudgetLimit limit in wanderingLimits) {
      await createOrUpdateCategoryLimit(
          limit.copyWith(walletFk: appStateSettings["selectedWalletPk"]));
    }

    //Remove limits not belonging to a category
    List<TransactionCategory> allCategories = await select(categories).get();
    List<String> categoryKeys = allCategories.map((e) => e.categoryPk).toList();
    List<CategoryBudgetLimit> wanderingCategoryLimits =
        await (select(categoryBudgetLimits)
              ..where((t) => t.categoryFk.isNotIn(categoryKeys)))
            .get();
    for (CategoryBudgetLimit limit in wanderingCategoryLimits) {
      await deleteCategoryBudgetLimit(limit.categoryLimitPk);
    }
    if (wanderingCategoryLimits.isNotEmpty)
      print("Deleted wandering spending limits with no category");

    //Remove limits not belonging to a budget
    List<Budget> allBudgets = await select(budgets).get();
    List<String> budgetKeys = allBudgets.map((e) => e.budgetPk).toList();
    List<CategoryBudgetLimit> wanderingBudgetLimits =
        await (select(categoryBudgetLimits)
              ..where((t) => t.budgetFk.isNotIn(budgetKeys)))
            .get();
    for (CategoryBudgetLimit limit in wanderingBudgetLimits) {
      await deleteCategoryBudgetLimit(limit.categoryLimitPk);
    }
    if (wanderingBudgetLimits.isNotEmpty)
      print("Deleted wandering spending limits with no budget");

    List<String> duplicatedCategoryLimits = await customSelect(
      '''
        SELECT * FROM category_budget_limits
        WHERE category_limit_pk NOT IN (
          SELECT MAX(category_limit_pk) FROM category_budget_limits
          GROUP BY budget_fk, category_fk
        )
      ''',
      readsFrom: {categoryBudgetLimits},
    ).map((row) => row.read<String>('category_limit_pk')).get();
    for (String limitPkDuplicate in duplicatedCategoryLimits) {
      await deleteCategoryBudgetLimit(limitPkDuplicate);
    }
    if (duplicatedCategoryLimits.isNotEmpty)
      print(
          "Deleted wandering spending limits that duplicate a budget AND category id");

    return true;
  }

  Stream<double?> watchTotalOfCategoryLimitsInBudgetWithCategories({
    required AllWallets allWallets,
    required String budgetPk,
    required List<String>? categoryPks,
    required List<String>? categoryPksExclude,
    required bool isAbsoluteSpendingLimit,
    // The currency of the total: the budget's own currency, else the primary currency.
    String? toCurrency,
  }) {
    if (isAbsoluteSpendingLimit == false) {
      final totalAmt = categoryBudgetLimits.amount.sum();
      JoinedSelectStatement<$CategoryBudgetLimitsTable, CategoryBudgetLimit>
          query;

      query = selectOnly(categoryBudgetLimits)
        ..join([
          leftOuterJoin(categories,
              categories.categoryPk.equalsExp(categoryBudgetLimits.categoryFk))
        ])
        ..addColumns([totalAmt])
        ..where(categories.mainCategoryPk.isNull() &
            categoryBudgetLimits.budgetFk.equals(budgetPk) &
            isInCategory(
                categoryBudgetLimits, categoryPks, categoryPksExclude));

      return query.map((row) => row.read(totalAmt)).watchSingleOrNull();
    } else {
      List<Stream<double?>> mergedStreams = [];
      for (MapEntry<String?, List<String>> accounts
          in accountsByCurrency(allWallets.list, null).entries) {
        final totalAmt = categoryBudgetLimits.amount.sum();
        JoinedSelectStatement<$CategoryBudgetLimitsTable, CategoryBudgetLimit>
            query;

        query = selectOnly(categoryBudgetLimits)
          ..join([
            leftOuterJoin(
                categories,
                categories.categoryPk
                    .equalsExp(categoryBudgetLimits.categoryFk))
          ])
          ..addColumns([totalAmt])
          ..where(categoryBudgetLimits.walletFk.isIn(accounts.value) &
              categories.mainCategoryPk.isNull() &
              categoryBudgetLimits.budgetFk.equals(budgetPk) &
              isInCategory(
                  categoryBudgetLimits, categoryPks, categoryPksExclude));

        mergedStreams.add(query
            .map(((row) =>
                (row.read(totalAmt) ?? 0) *
                (amountRatioToPrimaryCurrency(allWallets, accounts.key,
                    to: toCurrency))))
            .watchSingle());
      }

      return totalDoubleStream(mergedStreams);
    }
  }

  Stream<double?> watchTotalOfCategoryLimitsInBudgetWithSubCategories(
      {required AllWallets allWallets,
      required String mainCategoryPk,
      required String budgetPk,
      required List<String>? categoryPks,
      required List<String>? categoryPksExclude,
      required bool isAbsoluteSpendingLimit,
      // The currency of the total: the budget's own currency, else the primary currency.
      String? toCurrency}) {
    if (isAbsoluteSpendingLimit == false) {
      final totalAmt = categoryBudgetLimits.amount.sum();
      JoinedSelectStatement<$CategoryBudgetLimitsTable, CategoryBudgetLimit>
          query;

      query = selectOnly(categoryBudgetLimits)
        ..join([
          leftOuterJoin(categories,
              categories.categoryPk.equalsExp(categoryBudgetLimits.categoryFk))
        ])
        ..addColumns([totalAmt])
        ..where(categories.mainCategoryPk.equals(mainCategoryPk) &
            categoryBudgetLimits.budgetFk.equals(budgetPk) &
            isInCategory(
                categoryBudgetLimits, categoryPks, categoryPksExclude));

      return query.map((row) => row.read(totalAmt)).watchSingleOrNull();
    } else {
      List<Stream<double?>> mergedStreams = [];
      for (MapEntry<String?, List<String>> accounts
          in accountsByCurrency(allWallets.list, null).entries) {
        final totalAmt = categoryBudgetLimits.amount.sum();
        JoinedSelectStatement<$CategoryBudgetLimitsTable, CategoryBudgetLimit>
            query;

        query = selectOnly(categoryBudgetLimits)
          ..join([
            leftOuterJoin(
                categories,
                categories.categoryPk
                    .equalsExp(categoryBudgetLimits.categoryFk))
          ])
          ..addColumns([totalAmt])
          ..where(categoryBudgetLimits.walletFk.isIn(accounts.value) &
              categories.mainCategoryPk.equals(mainCategoryPk) &
              categoryBudgetLimits.budgetFk.equals(budgetPk) &
              isInCategory(
                  categoryBudgetLimits, categoryPks, categoryPksExclude));

        mergedStreams.add(query
            .map(((row) =>
                (row.read(totalAmt) ?? 0) *
                (amountRatioToPrimaryCurrency(allWallets, accounts.key,
                    to: toCurrency))))
            .watchSingle());
      }
      return totalDoubleStream(mergedStreams);
    }
  }

  Stream<double?> watchTotalAmountObjectiveLoan(
      AllWallets allWallets, Objective objective) {
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts
        in accountsByCurrency(allWallets.list, null).entries) {
      // Cashcaval: a payment in the currency of the loan counts what was paid.
      final totalAmt = amountTowardObjective(
        transactions,
        objectiveCurrency: allWallets.indexedByPk[objective.walletFk]?.currency,
        accountCurrency: accounts.key,
      ).sum(filter: transactions.paid.equals(true));
      JoinedSelectStatement<$TransactionsTable, Transaction> query;

      query = selectOnly(transactions)
        ..addColumns([totalAmt])
        ..where(transactions.objectiveLoanFk.equals(objective.objectivePk) &
            transactions.walletFk.isIn(accounts.value) &
            transactions.income.equals(!objective.income));

      mergedStreams.add(query
          .map(((row) =>
              (row.read(totalAmt) ?? 0) *
              (amountRatioToPrimaryCurrency(allWallets, accounts.key))))
          .watchSingle());
    }
    return totalDoubleStream(mergedStreams);
  }

  Stream<double?> watchTotalTowardsObjective(
      AllWallets allWallets, Objective objective) {
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts
        in accountsByCurrency(allWallets.list, null).entries) {
      final totalAmt = amountTowardObjective(
        transactions,
        objectiveCurrency: allWallets.indexedByPk[objective.walletFk]?.currency,
        accountCurrency: accounts.key,
      ).sum(filter: transactions.paid.equals(true));
      JoinedSelectStatement<$TransactionsTable, Transaction> query;

      query = selectOnly(transactions)
        ..addColumns([totalAmt])
        ..where((objective.type == ObjectiveType.loan
                ? transactions.objectiveLoanFk.equals(objective.objectivePk)
                : transactions.objectiveFk.equals(objective.objectivePk)) &
            transactions.walletFk.isIn(accounts.value));

      mergedStreams.add(query
          .map(((row) =>
              (row.read(totalAmt) ?? 0) *
              (amountRatioToPrimaryCurrency(allWallets, accounts.key))))
          .watchSingle());
    }
    return totalDoubleStream(mergedStreams);
  }

  // Returns the paid total of a goal or loan in the primary currency. With `income`, only counts the
  // transactions of that direction. Payments in `objectiveCurrency`, the one of its account, count what was paid.
  Future<double> getTotalTowardsObjective(AllWallets allWallets,
      String objectivePk, ObjectiveType objectiveType,
      {bool? income, String? objectiveCurrency}) async {
    double totalAmount = 0;
    for (MapEntry<String?, List<String>> accounts
        in accountsByCurrency(allWallets.list, null).entries) {
      final totalAmt = amountTowardObjective(
        transactions,
        objectiveCurrency: objectiveCurrency,
        accountCurrency: accounts.key,
      ).sum(filter: transactions.paid.equals(true));
      JoinedSelectStatement<$TransactionsTable, Transaction> query;

      query = selectOnly(transactions)
        ..addColumns([totalAmt])
        ..where(
          (objectiveType == ObjectiveType.loan
                  ? transactions.objectiveLoanFk.equals(objectivePk)
                  : transactions.objectiveFk.equals(objectivePk)) &
              (income == null
                  ? const Constant(true)
                  : transactions.income.equals(income)) &
              transactions.walletFk.isIn(accounts.value),
        );

      totalAmount += await query
          .map(((row) =>
              (row.read(totalAmt) ?? 0) *
              (amountRatioToPrimaryCurrency(allWallets, accounts.key))))
          .getSingle();
    }
    return totalAmount;
  }

  Stream<double?> watchTotalSpentGivenList(
    AllWallets allWallets,
    List<String> transactionPks, {
    // The currency of the total: an account's own currency on its page, else the primary currency.
    String? toCurrency,
  }) {
    // The bar for selected transactions asks also while nothing is selected.
    if (transactionPks.isEmpty) return Stream.value(0);
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts
        in accountsByCurrency(allWallets.list, null).entries) {
      final flow = flowAmount(this, transactions,
          accountCurrency: accounts.key,
          to: toCurrency ?? primaryCurrency(allWallets));
      final totalAmt = flow.amount.sum();
      JoinedSelectStatement<$TransactionsTable, Transaction> query;

      query = (selectOnly(transactions)
        ..addColumns([totalAmt])
        ..where(
          transactions.transactionPk.isIn(transactionPks) &
              transactions.walletFk.isIn(accounts.value),
        ));
      mergedStreams.add(query
          .map(((row) =>
              (row.read(totalAmt) ?? 0) *
              flow.factor))
          .watchSingle());
    }

    return totalDoubleStream(mergedStreams);
  }

  // get total amount spent in each day
  Stream<double?> watchTotalSpentInTimeRangeFromCategories(
      {required AllWallets allWallets,
      required DateTime start,
      required DateTime end,
      required List<String>? categoryFks,
      required List<String>? categoryFksExclude,
      required List<BudgetTransactionFilters>? budgetTransactionFilters,
      required List<String>? memberTransactionFilters,
      bool allCashFlow = false,
      String? onlyShowTransactionsBelongingToBudgetPk,
      Budget? budget,
      // The currency of the total: a budget's own currency, else the primary currency.
      String? toCurrency,
      // Counts linked rows on their target's date and side; null follows the setting.
      bool? attributeLinked,
      // Counts unlinked composite items on their category's side, as budgets do.
      bool itemsOnCategorySide = true}) {
    bool attribute = attributeLinked ?? linkedCountsWithOriginal();
    DateTime startDate = start.justDay();
    DateTime endDate = end.justDay();
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts
        in accountsByCurrency(allWallets.list, null).entries) {
      final flow = flowAmount(this, transactions,
          accountCurrency: accounts.key,
          to: toCurrency ?? primaryCurrency(allWallets),
          attributeLinked: attribute);
      final totalAmt =
          flow.amount.sum(filter: transactions.paid.equals(true));

      JoinedSelectStatement<$TransactionsTable, Transaction> query =
          (selectOnly(transactions)
            ..addColumns([totalAmt])
            ..where(
              isInCategory(transactions, categoryFks, categoryFksExclude) &
                  onlyShowBasedOnTimeRange(
                      transactions, startDate, endDate, budget,
                      attributeLinked: attribute) &
                  // (allCashFlow
                  //     ? transactions.income.isIn([true, false])
                  //     : transactions.income.equals(false)) &
                  onlyShowBasedOnWalletFks(transactions, budget?.walletFks) &
                  onlyShowIfNotExcludedFromBudget(
                      transactions, budget?.budgetPk) &
                  onlyShowIfCertainBudget(
                      transactions, onlyShowTransactionsBelongingToBudgetPk) &
                  transactions.walletFk.isIn(accounts.value) &
                  onlyShowIfFollowsFilters(transactions,
                      budget: budget,
                      budgetTransactionFilters: budgetTransactionFilters,
                      memberTransactionFilters: memberTransactionFilters,
                      attributeLinked: attribute,
                      itemsOnCategorySide: itemsOnCategorySide),
            ));

      mergedStreams.add(query
          .map(((row) =>
              (row.read(totalAmt) ?? 0) *
              flow.factor))
          .watchSingle());
    }
    return totalDoubleStream(mergedStreams);
  }

  Expression<bool> onlyShowIfFollowsSearchFilters(
    $TransactionsTable tbl,
    SearchFilters? searchFilters, {
    required $CategoriesTable? joinedWithSubcategoriesTable,
    required $ObjectivesTable? joinedWithObjectiveLoans,
    required bool joinedWithCategories,
    required bool joinedWithBudgets,
    required bool joinedWithObjectives,
    // Takes a linked row's date range and side from its target, as budgets and the Summary count it.
    bool attributeLinked = false,
    // Counts an unlinked composite item on its category's side, as budgets and the Summary do.
    bool itemsOnCategorySide = false,
  }) {
    if (searchFilters == null) return Constant(true);
    Expression<bool> countedIncome = countsAsIncome(tbl,
        attributeLinked: attributeLinked, itemsOnCategorySide: itemsOnCategorySide);

    Expression<bool> isInWalletPks =
        onlyShowBasedOnWalletFks(tbl, searchFilters.walletPks);
    Expression<bool> isInCategoryPks =
        onlyShowBasedOnCategoryFks(tbl, searchFilters.categoryPks, null);
    Expression<bool> isInSubcategoryPks =
        onlyShowBasedOnSubcategoryFks(tbl, searchFilters.subcategoryPks);
    Expression<bool> isInBudgetPks =
        onlyShowBasedOnBudgetFks(tbl, searchFilters.budgetPks);
    Expression<bool> isInExcludedBudgetPks =
        onlyShowBasedOnExcludedBudgetFks(tbl, searchFilters.excludedBudgetPks);
    Expression<bool> isInObjectivePks =
        onlyShowBasedOnObjectiveFks(tbl, searchFilters.objectivePks);
    Expression<bool> isInObjectiveLoanPks =
        onlyShowBasedOnObjectiveLoanFks(tbl, searchFilters.objectiveLoanPks);

    Expression<bool> isBalanceCorrectionAnd =
        searchFilters.categoryPks.contains("0")
            ? Constant(true)
            : tbl.categoryFk.equals("0").not();
    Expression<bool> isNotLoan = tbl.objectiveLoanFk.isNull() &
        tbl.type.isNotInValues(
            [TransactionSpecialType.credit, TransactionSpecialType.debt]);
    Expression<bool> isIncome = searchFilters.expenseIncome.length <= 0
        ? Constant(true)
        : searchFilters.expenseIncome.contains(ExpenseIncome.income)
            ? countedIncome.equals(true) & isBalanceCorrectionAnd & isNotLoan
            : Constant(false);
    Expression<bool> isExpense = searchFilters.expenseIncome.length <= 0
        ? Constant(true)
        : searchFilters.expenseIncome.contains(ExpenseIncome.expense)
            ? countedIncome.equals(false) & isBalanceCorrectionAnd & isNotLoan
            : Constant(false);
    Expression<bool> isPositiveCashFlow =
        searchFilters.positiveCashFlow == true ||
                searchFilters.positiveCashFlow == false
            ? tbl.income.equals(searchFilters.positiveCashFlow == true)
            : Constant(true);

    Expression<bool> isPaid = searchFilters.paidStatus.length <= 0
        ? Constant(true)
        : searchFilters.paidStatus.contains(PaidStatus.paid)
            ? tbl.paid.equals(true) &
                tbl.type.isNotNull() &
                tbl.type.isNotInValues([
                  TransactionSpecialType.debt,
                  TransactionSpecialType.credit
                ])
            : Constant(false);
    Expression<bool> isNotPaid = searchFilters.paidStatus.length <= 0
        ? Constant(true)
        : searchFilters.paidStatus.contains(PaidStatus.notPaid)
            ? tbl.paid.equals(false) &
                tbl.type.isNotNull() &
                tbl.type.isNotInValues([
                  TransactionSpecialType.debt,
                  TransactionSpecialType.credit
                ])
            : Constant(false);
    Expression<bool> isSkippedPaid = searchFilters.paidStatus.length <= 0
        ? Constant(true)
        : searchFilters.paidStatus.contains(PaidStatus.skipped)
            ? tbl.skipPaid.equals(true) & tbl.type.isNotNull()
            : Constant(false);

    Expression<bool> isLongTermLoanBorrowed = Constant(false);
    Expression<bool> isLongTermLoanLent = Constant(false);
    if (searchFilters.transactionTypes
        .contains(TransactionSpecialType.credit)) {
      if (joinedWithObjectiveLoans != null)
        isLongTermLoanLent =
            tbl.objectiveLoanFk.isNotNull() & joinedWithObjectiveLoans.income;
      else
        isLongTermLoanLent = tbl.objectiveLoanFk.isNotNull() & tbl.income.not();
    }
    if (searchFilters.transactionTypes.contains(TransactionSpecialType.debt)) {
      if (joinedWithObjectiveLoans != null)
        isLongTermLoanBorrowed = tbl.objectiveLoanFk.isNotNull() &
            joinedWithObjectiveLoans.income.not();
      else
        isLongTermLoanBorrowed = tbl.objectiveLoanFk.isNotNull() & tbl.income;
    }
    Expression<bool> isTransactionType =
        searchFilters.transactionTypes.length > 0
            ? tbl.type.isInValues(searchFilters.transactionTypes) |
                isLongTermLoanLent |
                isLongTermLoanBorrowed
            : Constant(true);

    Expression<bool> includeShared =
        searchFilters.budgetTransactionFilters.length <= 0
            ? Constant(true)
            : searchFilters.budgetTransactionFilters.contains(
                        BudgetTransactionFilters.sharedToOtherBudget) ==
                    true
                ? tbl.sharedKey.isNotNull()
                : Constant(false);

    Expression<bool> includeAdded = searchFilters
                .budgetTransactionFilters.length <=
            0
        ? Constant(true)
        : searchFilters.budgetTransactionFilters
                    .contains(BudgetTransactionFilters.addedToOtherBudget) ==
                true
            ? tbl.sharedReferenceBudgetPk.isNotNull() & tbl.sharedKey.isNull()
            : Constant(false);

    Expression<bool> isMethodAdded =
        onlyShowBasedOnMethodAdded(tbl, searchFilters.methodAdded);

    Expression<bool> hasTag = searchFilters.tagPks.isEmpty
        ? Constant(true)
        : tbl.transactionPk.isInQuery(selectOnly(transactionToTagLinks)
          ..addColumns([transactionToTagLinks.transactionPk])
          ..where(transactionToTagLinks.tagPk.isIn(searchFilters.tagPks)));

    Expression<bool> hasPerson = searchFilters.personPks.isEmpty
        ? Constant(true)
        : tbl.transactionPk.isInQuery(selectOnly(transactionToPersonLinks)
          ..addColumns([transactionToPersonLinks.transactionPk])
          ..where(transactionToPersonLinks.personPk.isIn(searchFilters.personPks)));

    Expression<bool> isLinkedToBank = switch (searchFilters.linkedToBank) {
      null => Constant(true),
      true => CustomExpression(linkedToBankRowSql(tbl.aliasedName),
          watchedTables: [externalMatches, externalMatchDecisions]),
      false => CustomExpression(
          "(${expectsBankRowSql(tbl.aliasedName)} AND NOT ${linkedToBankRowSql(tbl.aliasedName)})",
          watchedTables: [externalMatches, externalMatchDecisions, externalAccounts, externalBalances]),
    };

    // Cashcaval: what was paid in another currency counts as well as what the account paid.
    Expression<bool> inAmountRange(Expression<double> amount) =>
        amount.isBiggerOrEqualValue(searchFilters.amountRange?.start ?? 0) &
        amount.isSmallerOrEqualValue(searchFilters.amountRange?.end ?? 0);
    Expression<bool> isInAmountRange = searchFilters.amountRange != null
        ? inAmountRange(tbl.amount) |
            (tbl.originalAmount.isNotNull() & inAmountRange(tbl.originalAmount))
        : Constant(true);

    Expression<bool> isInDateTimeRange = onlyShowBasedOnTimeRange(
        tbl,
        searchFilters.dateTimeRange?.start,
        searchFilters.dateTimeRange?.end,
        null,
        attributeLinked: attributeLinked);

    String searchQuery = searchFilters.searchQuery ?? "";
    Expression<bool> isInQuery = onlyShowTransactionBasedOnSearchQuery(
      tbl,
      searchQuery,
      withCategories: joinedWithCategories,
      joinedWithSubcategoriesTable: joinedWithSubcategoriesTable,
      joinedWithObjectiveLoans: joinedWithObjectiveLoans,
      withBudgets: joinedWithBudgets,
      withObjectives: joinedWithObjectives,
    );

    Expression<bool> isInTitleContains =
        searchFilters.titleContains == null || searchFilters.titleContains == ""
            ? Constant(true)
            : Constant(false);

    if (searchFilters.titleContains != null) {
      String stringToSplit = searchFilters.titleContains ?? "";
      if (stringToSplit.endsWith(",")) {
        stringToSplit = stringToSplit.substring(0, stringToSplit.length - 1);
      }
      for (String titleContain in stringToSplit.split(", ")) {
        isInTitleContains |= tbl.name.matchesSearch(titleContain);
      }
    }

    String? noteContains = searchFilters.noteContains;
    Expression<bool> isInNoteContains = noteContains == null
        ? Constant(true)
        : tbl.note.matchesSearch(noteContains);

    return isInWalletPks &
        isInCategoryPks &
        isInSubcategoryPks &
        isInBudgetPks &
        isInExcludedBudgetPks &
        isInObjectivePks &
        isInObjectiveLoanPks &
        isInQuery &
        (isIncome | isExpense) &
        isPositiveCashFlow &
        (isPaid | isNotPaid | isSkippedPaid) &
        isInDateTimeRange &
        isTransactionType &
        (includeShared | includeAdded) &
        isInAmountRange &
        isMethodAdded &
        hasTag &
        hasPerson &
        isLinkedToBank &
        isInTitleContains &
        isInNoteContains;
  }

  Expression<bool> onlyShowTransactionBasedOnSearchQuery(
    $TransactionsTable tbl,
    String? searchQuery, {
    required bool withCategories,
    required $CategoriesTable? joinedWithSubcategoriesTable,
    required $ObjectivesTable? joinedWithObjectiveLoans,
    bool? withBudgets,
    bool? withObjectives,
  }) {
    // If withCategories if true, you will need to use a join with categories!
    return searchQuery == "" || searchQuery == null
        ? Constant(true)
        : (withCategories == true
                ? categories.name.matchesSearch(searchQuery)
                : Constant(false)) |
            (joinedWithSubcategoriesTable != null
                ? joinedWithSubcategoriesTable.name.matchesSearch(searchQuery)
                : Constant(false)) |
            (withBudgets == true
                ? budgets.name.matchesSearch(searchQuery)
                : Constant(false)) |
            (withObjectives == true
                ? objectives.name.matchesSearch(searchQuery)
                : Constant(false)) |
            (joinedWithObjectiveLoans != null
                ? joinedWithObjectiveLoans.name.matchesSearch(searchQuery)
                : Constant(false)) |
            tbl.name.matchesSearch(searchQuery) |
            tbl.note.matchesSearch(searchQuery) |
            onlyShowIfSearchQueryDateIsDate(searchQuery, tbl) |
            onlyShowIfSearchQueryAmount(searchQuery, tbl.amount) |
            onlyShowIfSearchQueryMatchesComposite(searchQuery, tbl);
  }

  // Matches the items of composites whose name contains the query, or whose total falls in the
  // query's amount range: the kept total, or the sum of the items. The other sides of transfer items match by the name
  // too, because their rows show it.
  Expression<bool> onlyShowIfSearchQueryMatchesComposite(
      String searchQuery, $TransactionsTable tbl) {
    $CompositeTransactionsTable c = compositeTransactions;
    $CompositeTransactionsTable named = alias(compositeTransactions, "named_composites");
    $TransactionsTable transferItems = alias(transactions, "transfer_items");
    Expression<bool> header = c.name.matchesSearch(searchQuery);
    bool hasAmount = parseSearchQueryForAmountText(searchQuery) != null;
    if (hasAmount) header = header | onlyShowIfSearchQueryAmount(searchQuery, c.total);
    Expression<bool> matches = tbl.compositeFk.isInQuery(
            selectOnly(c)..addColumns([c.compositePk])..where(header)) |
        tbl.transactionPk.isInQuery(selectOnly(transferItems)
          ..addColumns([transferItems.pairedTransactionFk])
          ..where(transferItems.pairedTransactionFk.isNotNull() &
              transferItems.compositeFk.isInQuery(selectOnly(named)
                ..addColumns([named.compositePk])
                ..where(named.name.matchesSearch(searchQuery)))));
    if (!hasAmount) return matches;
    $TransactionsTable items = alias(transactions, "composite_items");
    Expression<double> sum = items.amount.sum();
    return matches |
        tbl.compositeFk.isInQuery(selectOnly(items)
          ..addColumns([items.compositeFk])
          ..where(items.compositeFk.isNotNull())
          ..groupBy([items.compositeFk],
              having: onlyShowIfSearchQueryAmount(searchQuery, sum)));
  }

  Expression<bool> onlyShowIfSearchQueryAmount(
      String searchQuery, Expression<double> amount) {
    (double, double)? bounds = parseSearchQueryForAmountText(searchQuery);
    if (bounds == null) return Constant(false);
    double lowerBound = bounds.$1;
    double upperBound = bounds.$2;

    final Expression<bool> condition =
        (amount.isBiggerOrEqualValue(lowerBound.abs()) &
                amount.isSmallerThanValue(upperBound.abs())) |
            (amount.isSmallerOrEqualValue(-lowerBound.abs()) &
                amount.isBiggerThanValue(-upperBound.abs()));

    return condition;
  }

  Expression<bool> onlyShowIfSearchQueryDateIsDate(
      String searchQuery, $TransactionsTable tbl) {
    return Expression.or([
      for (DateTimeRange dateTimeRange
          in createDateTimeRanges(parseSearchQueryForDateTimeText(searchQuery)))
        onlyShowBasedOnTimeRange(
            tbl, dateTimeRange.start, dateTimeRange.end, null)
    ]);
  }

  Expression<bool> onlyShowIfFollowsFilters(
    $TransactionsTable tbl, {
    required Budget? budget,
    required List<BudgetTransactionFilters>? budgetTransactionFilters,
    required List<String>? memberTransactionFilters,
    bool attributeLinked = false,
    bool itemsOnCategorySide = false,
  }) {
    Expression<bool> income =
        countsAsIncome(tbl,
        attributeLinked: attributeLinked, itemsOnCategorySide: itemsOnCategorySide);
    Expression<bool> memberIncluded = memberTransactionFilters == null
        ? Constant(true)
        : (tbl.sharedKey.isNotNull() &
                tbl.transactionOwnerEmail.isIn(memberTransactionFilters) |
            tbl.sharedKey.isNull());

    Expression<bool> includeShared = budgetTransactionFilters
                ?.contains(BudgetTransactionFilters.sharedToOtherBudget) ==
            false
        ? Constant(
              isFilterSelectedWithDefaults(budgetTransactionFilters,
                  BudgetTransactionFilters.sharedToOtherBudget),
            ) |
            (tbl.sharedKey.isNull())
        : Constant(true);

    Expression<bool> includeAdded = budgetTransactionFilters
                ?.contains(BudgetTransactionFilters.addedToOtherBudget) ==
            false
        ? Constant(
              isFilterSelectedWithDefaults(budgetTransactionFilters,
                  BudgetTransactionFilters.addedToOtherBudget),
            ) |
            (tbl.sharedReferenceBudgetPk.isNull() | tbl.sharedKey.isNotNull())
        : Constant(true);

    Expression<bool> includeIncome = budgetTransactionFilters
                ?.contains(BudgetTransactionFilters.includeIncome) ==
            false
        ? Constant(
              isFilterSelectedWithDefaults(budgetTransactionFilters,
                  BudgetTransactionFilters.includeIncome),
            ) |
            (budget?.income == true
                ? (income.equals(true))
                : (income.equals(false)))
        : Constant(true);

    Expression<bool> includeDebtAndCredit = budgetTransactionFilters
                ?.contains(BudgetTransactionFilters.includeDebtAndCredit) ==
            false
        ? Constant(
              isFilterSelectedWithDefaults(budgetTransactionFilters,
                  BudgetTransactionFilters.includeDebtAndCredit),
            ) |
            (((tbl.type.isNotIn([
                      TransactionSpecialType.credit.index,
                      TransactionSpecialType.debt.index
                    ]) |
                    tbl.type.isNull()) &
                (tbl.objectiveLoanFk.isNull())))
        : Constant(true);

    Expression<bool> includeAddedToObjective = budgetTransactionFilters
                ?.contains(BudgetTransactionFilters.addedToObjective) ==
            false
        ? Constant(
              isFilterSelectedWithDefaults(budgetTransactionFilters,
                  BudgetTransactionFilters.addedToObjective),
            ) |
            (tbl.objectiveFk.isNull())
        : Constant(true);

    Expression<bool> includeBalanceCorrection = budgetTransactionFilters
                ?.contains(BudgetTransactionFilters.includeBalanceCorrection) ==
            false
        ? Constant(
              isFilterSelectedWithDefaults(budgetTransactionFilters,
                  BudgetTransactionFilters.includeBalanceCorrection),
            ) |
            (tbl.categoryFk.equals("0").not())
        : Constant(true);

    return memberIncluded &
        includeShared &
        includeAdded &
        includeIncome &
        includeDebtAndCredit &
        includeAddedToObjective &
        includeBalanceCorrection;
  }

  Stream<double?> watchTotalSpentByCurrentUserOnly(
    AllWallets allWallets,
    DateTime start,
    DateTime end,
    String budgetPk, {
    // The currency of the total: the budget's own currency, else the primary currency.
    String? toCurrency,
  }) {
    DateTime startDate = start.justDay();
    DateTime endDate = end.justDay();

    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts
        in accountsByCurrency(allWallets.list, null).entries) {
      final flow = flowAmount(this, transactions,
          accountCurrency: accounts.key, to: toCurrency ?? primaryCurrency(allWallets));
      final totalAmt =
          flow.amount.sum(filter: transactions.paid.equals(true));
      JoinedSelectStatement<$TransactionsTable, Transaction> query =
          (selectOnly(transactions)
            ..addColumns([totalAmt])
            ..where(
                //transactions.income.equals(false) &
                transactions.walletFk.isIn(accounts.value) &
                    onlyShowBasedOnTimeRange(
                        transactions, startDate, endDate, null) &
                    onlyShowIfFollowsFilters(
                      transactions,
                      budget: null,
                      budgetTransactionFilters: null,
                      memberTransactionFilters: [
                        appStateSettings["currentUserEmail"] ?? ""
                      ],
                    ) &
                    transactions.sharedReferenceBudgetPk.equals(budgetPk)));
      mergedStreams.add(query
          .map(((row) =>
              (row.read(totalAmt) ?? 0) *
              flow.factor))
          .watchSingleOrNull());
    }

    return totalDoubleStream(mergedStreams);
  }

  Stream<double?> watchTotalSpentByUser(
      AllWallets allWallets,
      DateTime start,
      DateTime end,
      List<String>? categoryFks,
      List<String>? categoryFksExclude,
      String userEmail,
      String onlyShowTransactionsBelongingToBudgetPk,
      {bool allTime = false,
      // The currency of the total: the budget's own currency, else the primary currency.
      String? toCurrency}) {
    DateTime startDate = start.justDay();
    DateTime endDate = end.justDay();
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts
        in accountsByCurrency(allWallets.list, null).entries) {
      final flow = flowAmount(this, transactions,
          accountCurrency: accounts.key, to: toCurrency ?? primaryCurrency(allWallets));
      final totalAmt =
          flow.amount.sum(filter: transactions.paid.equals(true));
      JoinedSelectStatement<$TransactionsTable, Transaction> query;

      query = (selectOnly(transactions)
        ..addColumns([totalAmt])
        ..where((allTime
                ? transactions.dateCreated.isNotNull()
                : transactions.dateCreated
                    .isBetweenValues(startDate, endDate)) &
            //transactions.income.equals(false) &
            transactions.walletFk.isIn(accounts.value) &
            isInCategory(transactions, categoryFks, categoryFksExclude) &
            transactions.transactionOwnerEmail.equals(userEmail) &
            transactions.sharedReferenceBudgetPk
                .equals(onlyShowTransactionsBelongingToBudgetPk)));
      mergedStreams.add(query
          .map(((row) =>
              (row.read(totalAmt) ?? 0) *
              flow.factor))
          .watchSingleOrNull());
    }
    return totalDoubleStream(mergedStreams);
  }

  Stream<List<Transaction>> watchAllTransactionsByUser(
      {int? limit,
      required DateTime start,
      required DateTime end,
      required List<String>? categoryFks,
      required List<String>? categoryFksExclude,
      required String userEmail}) {
    DateTime startDate = start.justDay();
    DateTime endDate = end.justDay();
    return (select(transactions)
          ..where((tbl) {
            return tbl.dateCreated.isBetweenValues(startDate, endDate) &
                tbl.paid.equals(true) &
                tbl.income.equals(false) &
                isInCategory(tbl, categoryFks, categoryFksExclude) &
                tbl.transactionOwnerEmail.equals(userEmail);
          })
          ..orderBy([(b) => OrderingTerm.desc(b.dateCreated)])
          ..limit(limit ?? DEFAULT_LIMIT))
        .watch();
  }

  Expression<bool> isInCategory(
      tbl, List<String>? categoryFks, List<String>? categoryFksExclude) {
    if ((categoryFks ?? []).length <= 0) categoryFks = null;
    if ((categoryFksExclude ?? []).length <= 0) categoryFksExclude = null;
    return categoryFks == null && categoryFksExclude == null
        ? tbl.categoryFk.isNotNull()
        : categoryFks != null && categoryFksExclude == null
            ? tbl.categoryFk.isIn(categoryFks)
            : categoryFks == null && categoryFksExclude != null
                ? tbl.categoryFk.isNotIn(categoryFksExclude)
                : tbl.categoryFk.isIn(categoryFks ?? []) &
                    tbl.categoryFk.isNotIn(categoryFksExclude ?? []);
  }

  bool isInCategoryCheck(String categoryFk, List<String>? categoryFks,
      List<String>? categoryFksExclude) {
    if ((categoryFks ?? []).length <= 0) categoryFks = null;
    if ((categoryFksExclude ?? []).length <= 0) categoryFksExclude = null;
    return categoryFks == null && categoryFksExclude == null
        ? true
        : categoryFks != null && categoryFksExclude == null
            ? categoryFks.contains(categoryFk)
            : categoryFks == null && categoryFksExclude != null
                ? categoryFksExclude.contains(categoryFk) == false
                : (categoryFks ?? []).contains(categoryFk) &&
                    (categoryFksExclude ?? []).contains(categoryFk) == false;
  }

  Expression<bool> onlyShowIfMember($TransactionsTable tbl, String? member) {
    return (member != null
        ? tbl.transactionOwnerEmail.equals(member)
        : Constant(true));
  }

  Expression<bool> onlyShowBasedOnIncome($TransactionsTable tbl, bool? income,
      {bool attributeLinked = false, bool itemsOnCategorySide = false}) {
    return (income != null
        ? countsAsIncome(tbl,
                attributeLinked: attributeLinked,
                itemsOnCategorySide: itemsOnCategorySide)
            .equals(income)
        : Constant(true));
  }

  Expression<bool> onlyShowBasedOnIncomeObjective(
      $ObjectivesTable tbl, bool? income) {
    return (income != null ? tbl.income.equals(income) : Constant(true));
  }

  // Balance correction category has pk "0"
  // We also want to include these transactions if isIncome is null (total net spending)
  Expression<bool> onlyShowIfNotBalanceCorrection(
      $TransactionsTable tbl, bool? isIncome) {
    return ((tbl.categoryFk.equals("0").not()) |
        (isIncome == null ? Constant(true) : Constant(false)));
  }

  // If followCustomPeriodCycle is true, cycleSettingsExtension should always be passed in a value!
  Expression<bool> onlyShowIfFollowCustomPeriodCycle(
    $TransactionsTable tbl,
    bool followCustomPeriodCycle, {
    String cycleSettingsExtension = "",
    DateTimeRange? forcedDateTimeRange,
    bool attributeLinked = false,
  }) {
    if (forcedDateTimeRange != null) {
      return onlyShowBasedOnTimeRange(
          tbl, forcedDateTimeRange.start, forcedDateTimeRange.end, null,
          allTime: false, attributeLinked: attributeLinked);
    }
    CycleType selectedPeriodType = CycleType.values[
        appStateSettings["selectedPeriodCycleType" + cycleSettingsExtension] ??
            0];
    if (followCustomPeriodCycle == false) {
      return Constant(true);
    } else if (selectedPeriodType == CycleType.allTime) {
      return Constant(true);
    } else if (selectedPeriodType == CycleType.cycle) {
      DateTimeRange budgetRange = getCycleDateTimeRange(cycleSettingsExtension);
      DateTime startDate = budgetRange.start.justDay();
      DateTime endDate = budgetRange.end.justDay();
      return onlyShowBasedOnTimeRange(tbl, startDate, endDate, null,
          allTime: false, attributeLinked: attributeLinked);
    } else if (selectedPeriodType == CycleType.pastDays) {
      DateTime startDate =
          getStartDateOfSelectedCustomPeriod(cycleSettingsExtension) ??
              DateTime.now();
      DateTime? endDate =
          getEndDateOfSelectedCustomPeriod(cycleSettingsExtension);
      return onlyShowBasedOnTimeRange(tbl, startDate, endDate, null,
          attributeLinked: attributeLinked);
    } else if (selectedPeriodType == CycleType.dateRange) {
      DateTime startDate =
          getStartDateOfSelectedCustomPeriod(cycleSettingsExtension) ??
              DateTime.now();
      DateTime? endDate =
          getEndDateOfSelectedCustomPeriod(cycleSettingsExtension);
      if (endDate != null) {
        return onlyShowBasedOnTimeRange(tbl, startDate, endDate, null,
            allTime: false, attributeLinked: attributeLinked);
      } else {
        return (attributeLinked ? countsOnDate(tbl) : tbl.dateCreated)
            .isBiggerOrEqualValue(startDate);
      }
    }
    return Constant(true);
  }

  Expression<bool> onlyShowBasedOnCategoryFks($TransactionsTable tbl,
      List<String>? categoryFks, List<String>? categoryFksExclude) {
    return isInCategory(tbl, categoryFks, categoryFksExclude);
  }

  Expression<bool> onlyShowBasedOnExcludedCategoryFks(
      $TransactionsTable tbl, List<String>? categoryFksExclude) {
    return isInCategory(tbl, null, categoryFksExclude);
  }

  Expression<bool> onlyShowBasedOnSubcategoryFks(
      $TransactionsTable tbl, List<String>? subCategoryFks) {
    return subCategoryFks == null
        ? tbl.subCategoryFk.isNull()
        : subCategoryFks.isEmpty
            ? Constant(true)
            : tbl.subCategoryFk.isIn(subCategoryFks);
  }

  Expression<bool> onlyShowBasedOnWalletFks(
      $TransactionsTable tbl, List<String>? walletFks) {
    return (walletFks != null && walletFks.length > 0
        ? tbl.walletFk.isIn(walletFks)
        : Constant(true));
  }

  Expression<bool> onlyShowBasedOnMethodAdded(
      $TransactionsTable tbl, List<MethodAdded?>? methodAdded) {
    return (methodAdded != null && methodAdded.length > 0
        ? tbl.methodAdded.isInValues(methodAdded)
        : Constant(true));
  }

  Expression<bool> onlyShowBasedOnBudgetFks(
      $TransactionsTable tbl, List<String?>? budgetFks) {
    return budgetFks != null && budgetFks.contains(null) && budgetFks.length > 1
        ? tbl.sharedReferenceBudgetPk
                .isIn(budgetFks.map((value) => value ?? "0").toList()) |
            tbl.sharedReferenceBudgetPk.isNull()
        : (budgetFks ?? []).contains(null)
            ? tbl.sharedReferenceBudgetPk.isNull()
            : (budgetFks != null && budgetFks.length > 0
                ? tbl.sharedReferenceBudgetPk
                    .isIn(budgetFks.map((value) => value ?? "0").toList())
                : Constant(true));
  }

  Expression<bool> onlyShowBasedOnExcludedBudgetFks(
      $TransactionsTable tbl, List<String>? excludedBudgetFks) {
    Expression<bool> result = Constant(true);
    for (String excludedBudgetFk in excludedBudgetFks ?? []) {
      result = result & tbl.budgetFksExclude.contains(excludedBudgetFk);
    }
    return result;
  }

  Expression<bool> onlyShowBasedOnObjectiveFks(
      $TransactionsTable tbl, List<String?>? objectiveFks) {
    return objectiveFks != null &&
            objectiveFks.contains(null) &&
            objectiveFks.length > 1
        ? tbl.objectiveFk
                .isIn(objectiveFks.map((value) => value ?? "0").toList()) |
            tbl.objectiveFk.isNull()
        : (objectiveFks ?? []).contains(null)
            ? tbl.objectiveFk.isNull()
            : (objectiveFks != null && objectiveFks.length > 0
                ? tbl.objectiveFk
                    .isIn(objectiveFks.map((value) => value ?? "0").toList())
                : Constant(true));
  }

  Expression<bool> onlyShowBasedOnObjectiveLoanFks(
      $TransactionsTable tbl, List<String?>? objectiveLoanFks) {
    final isNotLoanTransaction = tbl.objectiveLoanFk.isNull() &
        (tbl.type.isNull() |
            (tbl.type
                    .equalsNullable(TransactionSpecialType.credit.index)
                    .not() &
                tbl.type
                    .equalsNullable(TransactionSpecialType.debt.index)
                    .not()));

    return objectiveLoanFks != null &&
            objectiveLoanFks.contains(null) &&
            objectiveLoanFks.length > 1
        ? tbl.objectiveLoanFk
                .isIn(objectiveLoanFks.map((value) => value ?? "0").toList()) |
            isNotLoanTransaction
        : (objectiveLoanFks ?? []).contains(null)
            ? isNotLoanTransaction
            : (objectiveLoanFks != null && objectiveLoanFks.length > 0
                ? tbl.objectiveLoanFk.isIn(
                    objectiveLoanFks.map((value) => value ?? "0").toList())
                : Constant(true));
  }

  // Start date is in the past
  // End date is in the future
  // Start -> End
  // With attributeLinked, a linked row is in the range when the transaction it is linked to is.
  Expression<bool> onlyShowBasedOnTimeRange($TransactionsTable tbl,
      DateTime? startDate, DateTime? endDate, Budget? budget,
      {bool? allTime = false, bool attributeLinked = false}) {
    if (budget != null &&
        // Only if an Added only, Custom budget -> show all transactions belonging to it, even if outside the date range
        (budget.addedTransactionsOnly == true &&
            budget.sharedKey == null &&
            budget.reoccurrence == BudgetReoccurence.custom)) {
      return Constant(true);
    }
    if (allTime == true || (startDate == null && endDate == null)) {
      return Constant(true);
    }
    Expression<bool> inRange(Expression<DateTime> date) => startDate == null
        ? _isOnDay(date, endDate!) | date.isSmallerOrEqualValue(endDate)
        : endDate == null
            ? _isOnDay(date, startDate) | date.isBiggerOrEqualValue(startDate)
            : _isOnDay(date, endDate) |
                _isOnDay(date, startDate) |
                date.isBetweenValues(startDate, endDate);
    if (!attributeLinked) return inRange(transactions.dateCreated);
    // Rows that count on their own date compare it, and the others look for their main transaction among the
    // rows in the range, so each side of the OR can use an index (the dates, transactions_linked and
    // transactions_linked_composite). The items of a composite share their date.
    final $TransactionsTable target = alias(transactions, 'link_target');
    return (countsWithMain(transactions).not() &
            inRange(transactions.dateCreated)) |
        (givesMoneyBack(transactions) &
            (transactions.linkedTransactionFk.isInQuery(selectOnly(target)
                  ..addColumns([target.transactionPk])
                  ..where(_isNoTransfer(target) &
                      inRange(target.dateCreated))) |
                transactions.linkedCompositeFk.isInQuery(selectOnly(target)
                  ..addColumns([target.compositeFk])
                  ..where(target.compositeFk.isNotNull() &
                      _isNoTransfer(target) &
                      inRange(target.dateCreated)))));
  }

  // Whether a row gives money back for a main transaction. A fee doesn't.
  Expression<bool> givesMoneyBack($TransactionsTable tbl) =>
      tbl.linkType.isNotNull() &
      tbl.linkType.equalsValue(TransactionLinkType.fee).not();

  Expression<bool> _isNoTransfer($TransactionsTable tbl) =>
      tbl.categoryFk.equals("0").not();

  // Whether a row counts with its main transaction when "Count with the Purchase" is on: money that came back
  // for an expense or an income. A fee is an expense of its own, and money that came back for a transfer is an
  // income of its own, because a transfer counts nowhere. A whole composite is a transfer when all its items
  // are.
  Expression<bool> countsWithMain($TransactionsTable tbl) {
    final $TransactionsTable main = alias(transactions, 'counted_main');
    return givesMoneyBack(tbl) &
        existsQuery(selectOnly(main)
          ..addColumns([main.transactionPk])
          ..where(_isNoTransfer(main) &
              (main.transactionPk.equalsExp(tbl.linkedTransactionFk) |
                  main.compositeFk.equalsExp(tbl.linkedCompositeFk))));
  }

  Expression<bool> _isOnDay(Expression<DateTime> date, DateTime day) =>
      date.isBetweenValues(day.justDay(),
          day.justDay(dayOffset: 1).subtract(Duration(milliseconds: 1)));

  // Returns the date a transaction counts on in budgets and the Summary: the date of its main transaction for
  // money that comes back, or its own date.
  Expression<DateTime> countsOnDate($TransactionsTable tbl) {
    final $TransactionsTable target = alias(transactions, 'link_target');
    return CaseWhenExpression<DateTime>(
      cases: [CaseWhen(countsWithMain(tbl).not(), then: tbl.dateCreated)],
      orElse: coalesce([
        subqueryExpression<DateTime>(selectOnly(target)
          ..addColumns([target.dateCreated])
          ..where(target.transactionPk.equalsExp(tbl.linkedTransactionFk))),
        subqueryExpression<DateTime>(selectOnly(target)
          ..addColumns([target.dateCreated])
          ..where(target.compositeFk.equalsExp(tbl.linkedCompositeFk))
          ..limit(1)),
        tbl.dateCreated,
      ]),
    );
  }

  // Returns whether a transaction counts as income in totals by side. With attributeLinked, money that comes
  // back counts on the side opposite its own sign: as less spending, or as less income when it was given back. With
  // itemsOnCategorySide, as in budgets and the Summary, an unlinked item of a composite counts on its
  // category's side, so a discount line in an expense category is less spending. So does any
  // unlinked row in the Deposits category: deposit money that comes back lowers deposit spending.
  // Every other row counts on its own side.
  Expression<bool> countsAsIncome($TransactionsTable tbl,
      {required bool attributeLinked, bool itemsOnCategorySide = false}) {
    if (!attributeLinked && !itemsOnCategorySide) return tbl.income;
    final $CategoriesTable itemCategory = alias(categories, 'item_category');
    Expression<bool> categorySide = coalesce([
      subqueryExpression<bool>(selectOnly(itemCategory)
        ..addColumns([itemCategory.income])
        ..where(itemCategory.categoryPk.equalsExp(tbl.categoryFk))),
      tbl.income,
    ]);
    return CaseWhenExpression<bool>(
      cases: [
        if (attributeLinked)
          CaseWhen(countsWithMain(tbl), then: tbl.income.not()),
        if (itemsOnCategorySide)
          CaseWhen(
              (tbl.compositeFk.isNotNull() |
                      tbl.categoryFk.equals(depositsCategoryPk)) &
                  givesMoneyBack(tbl).not() &
                  tbl.categoryFk.equals("0").not(),
              then: categorySide),
      ],
      orElse: tbl.income,
    );
  }

  Expression<bool> onlyShowMainCategoryListing($CategoriesTable tbl) {
    return tbl.mainCategoryPk.isNull();
  }

  Expression<bool> onlyShowIfCertainBudget(
      $TransactionsTable tbl, String? budgetPk) {
    return (budgetPk != null
        ? tbl.sharedReferenceBudgetPk.equals(budgetPk)
        : Constant(true));
  }

  Expression<bool> onlyShowIfNotExcludedFromBudget(
      $TransactionsTable tbl, String? budgetPk) {
    return (budgetPk != null
        ? tbl.budgetFksExclude.isNull() |
            (tbl.budgetFksExclude.isNotNull() &
                tbl.budgetFksExclude.contains(budgetPk).not())
        : Constant(true));
  }

  Expression<bool> onlyShowIfCertainObjective(
      $TransactionsTable tbl, String? objectivePk) {
    return (objectivePk != null
        ? tbl.objectiveFk.equals(objectivePk)
        : Constant(true));
  }

  Stream<double?> watchTotalOfBudget({
    // The currency of the total: a budget's own currency, else the primary currency.
    String? toCurrency,
    required AllWallets allWallets,
    required DateTime start,
    required DateTime end,
    required List<String>? categoryFks,
    required List<String>? categoryFksExclude,
    required List<BudgetTransactionFilters>? budgetTransactionFilters,
    required List<String>? memberTransactionFilters,
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    Budget? budget,
    bool allTime = false,
    List<String>? walletPks,
    bool? isIncome = null,
    bool followCustomPeriodCycle = false,
    String? mainCategoryPkIfSubCategories,
    String cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    bool paidOnly = true,
    // Counts linked rows on their target's date and side; null follows the setting.
    bool? attributeLinked,
    // Sums only linked rows: what came back for the budget's purchases.
    bool linkedOnly = false,
  }) {
    bool attribute = attributeLinked ?? linkedCountsWithOriginal();
    DateTime startDate = start.justDay();
    DateTime endDate = end.justDay();
    // we have to convert currencies to account for all wallets
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts in accountsByCurrency(
            accountsToTotal(
                allWallets, walletPks == null ? searchFilters?.walletPks : null),
            walletPks)
        .entries) {
      final flow = flowAmount(this, transactions,
          accountCurrency: accounts.key,
          to: toCurrency ?? primaryCurrency(allWallets),
          attributeLinked: attribute);
      final totalAmt = flow.amount.sum(
          filter: paidOnly == true
              ? transactions.paid.equals(true)
              : Constant(true));
      final query = selectOnly(transactions)
        ..addColumns([totalAmt])
        // This query should match that of the one below!
        // watchTotalSpentInEachCategoryInTimeRangeFromCategories
        // If you make changes to this, make changes here: watchTotalSpentInEachCategoryInTimeRangeFromCategories
        ..where(onlyShowIfFollowsSearchFilters(
              transactions,
              searchFilters,
              joinedWithSubcategoriesTable: null,
              joinedWithCategories: false,
              joinedWithBudgets: false,
              joinedWithObjectives: false,
              joinedWithObjectiveLoans: null,
              attributeLinked: attribute,
              itemsOnCategorySide: true,
            ) &
            onlyShowBasedOnTimeRange(transactions, startDate, endDate, budget,
                allTime: allTime, attributeLinked: attribute) &
            isInCategory(transactions, categoryFks, categoryFksExclude) &
            onlyShowBasedOnWalletFks(transactions, budget?.walletFks) &
            onlyShowIfNotBalanceCorrection(transactions, isIncome) &
            onlyShowIfFollowCustomPeriodCycle(
              transactions,
              followCustomPeriodCycle,
              cycleSettingsExtension: cycleSettingsExtension,
              forcedDateTimeRange: forcedDateTimeRange,
              attributeLinked: attribute,
            ) &
            // evaluateIfNull(tbl.income.equals(income ?? false), income, true) &
            transactions.walletFk.isIn(accounts.value) &
            onlyShowIfFollowsFilters(transactions,
                budget: budget,
                budgetTransactionFilters: budgetTransactionFilters,
                memberTransactionFilters: memberTransactionFilters,
                attributeLinked: attribute,
                itemsOnCategorySide: true) &
            onlyShowIfMember(transactions, member) &
            onlyShowBasedOnIncome(transactions, isIncome,
                attributeLinked: attribute, itemsOnCategorySide: true) &
            onlyShowIfNotExcludedFromBudget(transactions, budget?.budgetPk) &
            onlyShowIfCertainBudget(
                transactions, onlyShowTransactionsBelongingToBudgetPk) &
            (linkedOnly
                ? countsWithMain(transactions)
                : Constant(true)) &
            (mainCategoryPkIfSubCategories == null
                ? Constant(true)
                : transactions.categoryFk
                    .equals(mainCategoryPkIfSubCategories)));
      mergedStreams.add(query
          .map((row) =>
              (row.read(totalAmt) ?? 0) *
              flow.factor)
          .watchSingle());
    }
    return totalDoubleStream(mergedStreams);
  }

  // The total amount of that category will always be that last column
  // print(snapshot.data![0].rawData.data["transactions.category_fk"]);
  // print(snapshot.data![0].rawData.data["c" + (snapshot.data![0].rawData.data.length).toString()]);
  Stream<List<CategoryWithTotal>>
      watchTotalSpentInEachCategoryInTimeRangeFromCategories({
    // The currency of the total: a budget's own currency, else the primary currency.
    String? toCurrency,
    required AllWallets allWallets,
    required DateTime start,
    required DateTime end,
    required List<String>? categoryFks,
    required List<String>? categoryFksExclude,
    required List<BudgetTransactionFilters>? budgetTransactionFilters,
    required List<String>? memberTransactionFilters,
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    Budget? budget,
    bool allTime = false,
    List<String>? walletPks,
    bool? isIncome = null,
    bool followCustomPeriodCycle = false,
    String? mainCategoryPkIfSubCategories,
    bool includeAllSubCategories = false,
    // if a transaction does not have a subcategory assigned, does it show up in the total?
    bool countUnassignedTransactions = false,
    String cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    bool paidOnly = true,
    // Counts linked rows on their target's date and side; null follows the setting.
    bool? attributeLinked,
  }) {
    bool attribute = attributeLinked ?? linkedCountsWithOriginal();
    DateTime startDate = start.justDay();
    DateTime endDate = end.justDay();
    List<Stream<List<CategoryWithTotal>>> mergedStreams = [];

    for (MapEntry<String?, List<String>> accounts in accountsByCurrency(
            accountsToTotal(
                allWallets, walletPks == null ? searchFilters?.walletPks : null),
            walletPks)
        .entries) {
      final flow = flowAmount(this, transactions,
          accountCurrency: accounts.key,
          to: toCurrency ?? primaryCurrency(allWallets),
          attributeLinked: attribute);
      final totalAmt = flow.amount.sum(
          filter: (paidOnly == true
              ? transactions.paid.equals(true)
              : Constant(true)));
      final totalCount = transactions.transactionPk.count();

      final query = (select(transactions)
        ..where((tbl) {
          // This query should match that of the one above!
          // watchTotalOfBudget
          // If you make changes to this, make changes here: watchTotalOfBudget
          return onlyShowIfFollowsSearchFilters(
                tbl,
                searchFilters,
                joinedWithSubcategoriesTable: null,
                joinedWithCategories: false,
                joinedWithBudgets: false,
                joinedWithObjectives: false,
                joinedWithObjectiveLoans: null,
                attributeLinked: attribute,
                itemsOnCategorySide: true,
              ) &
              onlyShowBasedOnTimeRange(transactions, startDate, endDate, budget,
                  allTime: allTime, attributeLinked: attribute) &
              isInCategory(tbl, categoryFks, categoryFksExclude) &
              onlyShowBasedOnWalletFks(tbl, budget?.walletFks) &
              onlyShowIfNotBalanceCorrection(transactions, isIncome) &
              onlyShowIfFollowCustomPeriodCycle(
                transactions,
                followCustomPeriodCycle,
                cycleSettingsExtension: cycleSettingsExtension,
                forcedDateTimeRange: forcedDateTimeRange,
                attributeLinked: attribute,
              ) &
              // evaluateIfNull(tbl.income.equals(income ?? false), income, true) &
              transactions.walletFk.isIn(accounts.value) &
              onlyShowIfFollowsFilters(tbl,
                  budget: budget,
                  budgetTransactionFilters: budgetTransactionFilters,
                  memberTransactionFilters: memberTransactionFilters,
                  attributeLinked: attribute,
                  itemsOnCategorySide: true) &
              onlyShowIfMember(tbl, member) &
              onlyShowBasedOnIncome(tbl, isIncome,
                  attributeLinked: attribute, itemsOnCategorySide: true) &
              onlyShowIfNotExcludedFromBudget(tbl, budget?.budgetPk) &
              onlyShowIfCertainBudget(
                  tbl, onlyShowTransactionsBelongingToBudgetPk) &
              (mainCategoryPkIfSubCategories == null
                  ? Constant(true)
                  : transactions.categoryFk
                      .equals(mainCategoryPkIfSubCategories));
        })
        ..orderBy([(c) => OrderingTerm.desc(c.dateCreated)]));
      mergedStreams.add((query.join([
        leftOuterJoin(
            categories,
            includeAllSubCategories == true
                ? ((categories.categoryPk
                            .equalsExp(transactions.subCategoryFk) &
                        transactions.subCategoryFk.isNotNull()) |
                    (countUnassignedTransactions == true
                        ? categories.categoryPk
                            .equalsExp(transactions.categoryFk)
                        : (categories.categoryPk
                                .equalsExp(transactions.categoryFk) &
                            transactions.subCategoryFk.isNull())))
                : mainCategoryPkIfSubCategories == null
                    ? categories.categoryPk.equalsExp(transactions.categoryFk)
                    : (categories.categoryPk
                            .equalsExp(transactions.subCategoryFk) |
                        categories.categoryPk
                            .equalsExp(transactions.categoryFk))),
        leftOuterJoin(
            categoryBudgetLimits,
            categoryBudgetLimits.categoryFk.equalsExp(categories.categoryPk) &
                evaluateIfNull(
                    categoryBudgetLimits.budgetFk
                        .equals(budget?.budgetPk ?? "0"),
                    budget,
                    false))
      ])
            ..addColumns([totalAmt, totalCount])
            ..groupBy([categories.categoryPk]))
          // totalCategoryTotalStream takes care of the ordering!
          .map((row) {
        final TransactionCategory category = row.readTable(categories);
        CategoryBudgetLimit? categoryBudgetLimit =
            row.readTableOrNull(categoryBudgetLimits);

        final double? total = (row.read(totalAmt) ?? 0) *
            flow.factor;
        final int? transactionCount = row.read(totalCount);
        return CategoryWithTotal(
            category: category,
            categoryBudgetLimit: categoryBudgetLimit,
            total: total ?? 0,
            transactionCount: transactionCount ?? -1);
      }).watch());
    }

    return totalCategoryTotalStream(mergedStreams);

    // Stream<List<TransactionCategory>> allCategoriesWatched =
    //     watchAllCategories();

    // return StreamZip(mergedStreams).map((values) {
    //   List<CategoryWithTotal> allCategoriesWithTotals = [];
    //   for (List<CategoryWithTotal> categoriesWithTotal in values) {
    //     allCategoriesWithTotals.addAll(categoriesWithTotal);
    //   }
    //   // Add categories with total amount of 0
    //   allCategoriesWatched
    //       .expand((categories) => categories)
    //       .forEach((TransactionCategory category) {
    //     if (!allCategoriesWithTotals
    //         .any((c) => c.category.categoryPk == category.categoryPk)) {
    //       allCategoriesWithTotals.add(CategoryWithTotal(
    //           category: category, total: 0, transactionCount: 0));
    //     }
    //   });
    //   return allCategoriesWithTotals;
    // });
  }

  // Remove balance correction and
  // remove loans transactions here - we don't want loans to contribute to our other totals, only net
  Expression<bool> onlyShowIfOnlyExpenseAndIncome(
      $TransactionsTable tbl, bool enabled) {
    return (enabled == false ? Constant(true) : Constant(false)) |
        ((tbl.objectiveLoanFk.isNull() &
            tbl.type.isNotInValues(
                [TransactionSpecialType.credit, TransactionSpecialType.debt]) &
            tbl.categoryFk.equals("0").not()));
  }

  Stream<TotalWithCount?> watchTotalWithCountOfWallet({
    // Converts balances at today's rate instead of flows at the rate of their day.
    bool asBalance = false,
    bool? isIncome = null,
    DateTime? startDate,
    required AllWallets allWallets,
    bool followCustomPeriodCycle = false,
    String cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    bool includeBalanceCorrection = false,
    bool onlyIncomeAndExpense = false, //Remove loan and balance corrections
    bool useAbsoluteSum = false,
    // Counts linked rows on their target's date and side, as the Summary does.
    bool attributeLinked = false,
    // Counts unlinked composite items on their category's side, as the Summary does.
    bool itemsOnCategorySide = false,
    // The currency of the total: an account's own currency on its page, else the primary currency.
    String? toCurrency,
  }) {
    // we have to convert currencies to account for all wallets
    List<Stream<TotalWithCount?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts in accountsByCurrency(
            accountsToTotal(allWallets, searchFilters?.walletPks), null)
        .entries) {
      final flow = asBalance
          ? (
              amount: transactions.amount,
              factor: amountRatioToPrimaryCurrency(allWallets, accounts.key,
                  to: toCurrency)
            )
          : flowAmount(this, transactions,
              accountCurrency: accounts.key,
              to: toCurrency ?? primaryCurrency(allWallets),
              attributeLinked: attributeLinked);
      final totalAmt = useAbsoluteSum
          ? flow.amount
              .abs()
              .sum(filter: transactions.paid.equals(true))
          : flow.amount.sum(filter: transactions.paid.equals(true));
      final totalCount = transactions.transactionPk.count();
      final query = selectOnly(transactions)
        ..addColumns([totalAmt, totalCount])
        ..where(onlyShowIfFollowsSearchFilters(
              transactions,
              searchFilters,
              joinedWithSubcategoriesTable: null,
              joinedWithCategories: false,
              joinedWithBudgets: false,
              joinedWithObjectives: false,
              joinedWithObjectiveLoans: null,
              attributeLinked: attributeLinked,
              itemsOnCategorySide: itemsOnCategorySide,
            ) &
            transactions.walletFk.isIn(accounts.value) &
            (onlyShowIfNotBalanceCorrection(transactions, isIncome) |
                Constant(includeBalanceCorrection)) &
            onlyShowIfOnlyExpenseAndIncome(transactions, onlyIncomeAndExpense) &
            onlyShowIfFollowCustomPeriodCycle(
              transactions,
              followCustomPeriodCycle,
              cycleSettingsExtension: cycleSettingsExtension,
              forcedDateTimeRange: forcedDateTimeRange,
              attributeLinked: attributeLinked,
            ) &
            onlyShowBasedOnTimeRange(transactions, startDate, null, null,
                attributeLinked: attributeLinked) &
            onlyShowBasedOnIncome(transactions, isIncome,
                attributeLinked: attributeLinked,
                itemsOnCategorySide: itemsOnCategorySide));
      mergedStreams.add(query
          .map((row) => TotalWithCount(
              total: (row.read(totalAmt) ?? 0) *
                  flow.factor,
              count: row.read(totalCount) ?? 0))
          .watchSingle());
    }
    return totalTotalWithCountStream(mergedStreams);
  }

  Stream<double?> watchTotalOfWalletNoConversion(
    String walletPk, {
    bool? isIncome = null,
    DateTime? startDate,
  }) {
    final totalAmt =
        transactions.amount.sum(filter: transactions.paid.equals(true));
    final query = selectOnly(transactions)
      ..addColumns([totalAmt])
      ..where((startDate == null
              ? Constant(true)
              : transactions.dateCreated.isBiggerThanValue(startDate)) &
          (isIncome == null
              ? Constant(true)
              : isIncome == true
                  ? transactions.income.equals(true)
                  : transactions.income.equals(false)) &
          transactions.walletFk.equals(walletPk) &
          onlyShowIfNotBalanceCorrection(transactions, isIncome));
    return query.map((row) => row.read(totalAmt)).watchSingleOrNull();
  }

  Stream<TotalWithCount?> watchTotalWithCountOfUpcomingOverdue({
    required AllWallets allWallets,
    required bool? isOverdueTransactions,
    String? searchString,
    bool followCustomPeriodCycle = false,
    String cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    // The currency of the total: an account's own currency on its page, else the primary currency.
    String? toCurrency,
  }) {
    List<Stream<TotalWithCount?>> mergedStreams = [];
    List<TransactionWallet> accounts =
        accountsToTotal(allWallets, searchFilters?.walletPks).toList();
    // A composite counts as one payment. The row that its transfer item names is part of it when the total has the
    // composite's account too.
    final $TransactionsTable item = alias(transactions, 'item_of_leg');
    final entry = CaseWhenExpression<String>(
      cases: [
        CaseWhen(
          transactions.categoryFk.equals("0") &
              existsQuery(selectOnly(item)
                ..addColumns([item.transactionPk])
                ..where(item.pairedTransactionFk.equalsExp(transactions.transactionPk) &
                    item.compositeFk.isNotNull() &
                    item.walletFk.isIn([for (TransactionWallet w in accounts) w.walletPk]))),
          then: const Constant<String>(null),
        ),
      ],
      orElse: coalesce([transactions.compositeFk, transactions.transactionPk]),
    );
    for (MapEntry<String?, List<String>> group in accountsByCurrency(accounts, null).entries) {
      final flow = flowAmount(this, transactions,
          accountCurrency: group.key,
          to: toCurrency ?? primaryCurrency(allWallets));
      final totalAmt = flow.amount.sum();
      final totalCount = entry.count(distinct: true);
      final $CategoriesTable subCategories = alias(categories, 'subCategories');
      final query = selectOnly(transactions)
        ..addColumns([totalAmt, totalCount])
        ..join([
          innerJoin(categories,
              categories.categoryPk.equalsExp(transactions.categoryFk)),
          leftOuterJoin(subCategories,
              subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
        ])
        ..where(onlyShowIfFollowsSearchFilters(
              transactions,
              searchFilters,
              joinedWithSubcategoriesTable: null,
              joinedWithCategories: false,
              joinedWithBudgets: false,
              joinedWithObjectives: false,
              joinedWithObjectiveLoans: null,
            ) &
            onlyShowIfFollowCustomPeriodCycle(
              transactions,
              followCustomPeriodCycle,
              cycleSettingsExtension: cycleSettingsExtension,
              forcedDateTimeRange: forcedDateTimeRange,
            ) &
            onlyShowTransactionBasedOnSearchQuery(
              transactions,
              searchString,
              withCategories: true,
              joinedWithSubcategoriesTable: subCategories,
              joinedWithObjectiveLoans: null,
            ) &
            // transactions.income.equals(false) &
            transactions.paid.equals(false) &
            transactions.skipPaid.equals(false) &
            transactions.walletFk.isIn(group.value) &
            (isOverdueTransactions == null
                ? Constant(true)
                : isOverdueTransactions == true
                    ? transactions.dateCreated
                        .isSmallerThanValue(DateTime.now())
                    : transactions.dateCreated
                        .isBiggerThanValue(DateTime.now())) &
            (transactions.type
                    .equals(TransactionSpecialType.subscription.index) |
                transactions.type
                    .equals(TransactionSpecialType.repetitive.index) |
                transactions.type
                    .equals(TransactionSpecialType.upcoming.index)));
      mergedStreams.add(query
          .map((row) => TotalWithCount(
              total: (row.read(totalAmt) ?? 0) *
                  flow.factor,
              count: row.read(totalCount) ?? 0))
          .watchSingle());
    }
    return totalTotalWithCountStream(mergedStreams);
  }

  Stream<TotalWithCount?> totalTotalWithCountStream(
      List<Stream<TotalWithCount?>> mergedStreams) {
    return newestOfEach(mergedStreams)
        .map((list) => list.where((x) => x != null))
        .map((list) => list.reduce((acc, val) => TotalWithCount(
            total: (acc?.total ?? 0) + (val?.total ?? 0),
            count: (acc?.count ?? 0) + (val?.count ?? 0))));
  }

  // Related query: watchTotalWithCountOfCreditDebtLongTermLoansOffset
  Stream<TotalWithCount?> watchTotalWithCountOfCreditDebt({
    required AllWallets allWallets,
    required bool? isCredit,
    String? searchString,
    bool followCustomPeriodCycle = false,
    String? cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    // selectedTab == 0 : one-time
    // selectedTab == 1 : long-term
    // Only apply selectedTab when searching
    required int? selectedTab,
    // The currency of the total: an account's own currency on its page, else the primary currency.
    String? toCurrency,
  }) {
    List<Stream<TotalWithCount?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts in accountsByCurrency(
            accountsToTotal(allWallets, searchFilters?.walletPks), null)
        .entries) {
      final totalAmt = transactions.amount.sum();
      final totalCount = transactions.transactionPk.count();
      final $CategoriesTable subCategories = alias(categories, 'subCategories');
      final query = selectOnly(transactions)
        ..addColumns([totalAmt, totalCount])
        ..join([
          innerJoin(categories,
              categories.categoryPk.equalsExp(transactions.categoryFk)),
          leftOuterJoin(subCategories,
              subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
          leftOuterJoin(objectives,
              objectives.objectivePk.equalsExp(transactions.objectiveLoanFk)),
        ])
        ..where(
          onlyShowIfFollowsSearchFilters(
                transactions,
                searchFilters,
                joinedWithSubcategoriesTable: null,
                joinedWithCategories: false,
                joinedWithBudgets: false,
                joinedWithObjectives: false,
                joinedWithObjectiveLoans: null,
              ) &
              (cycleSettingsExtension == null
                  ? Constant(true)
                  : onlyShowIfFollowCustomPeriodCycle(
                      transactions,
                      followCustomPeriodCycle,
                      cycleSettingsExtension: cycleSettingsExtension,
                      forcedDateTimeRange: forcedDateTimeRange,
                    )) &
              (transactions.objectiveLoanFk.isNull() |
                  objectives.archived.equals(false)) &
              (selectedTab == 0 && searchString != null
                  ? transactions.objectiveLoanFk.isNull()
                  : selectedTab == 1 && searchString != null
                      ? transactions.objectiveLoanFk.isNotNull()
                      : Constant(true)) &
              (selectedTab == 0 ||
                      selectedTab == null ||
                      searchString == null ||
                      searchString == ""
                  ? (onlyShowTransactionBasedOnSearchQuery(
                      transactions,
                      searchString,
                      withCategories: true,
                      joinedWithSubcategoriesTable: subCategories,
                      joinedWithObjectiveLoans: null,
                    ))
                  // Only apply this tab specific total when searching
                  : objectives.name.matchesSearch(searchString)) &
              transactions.paid.equals(true) &
              transactions.walletFk.isIn(accounts.value) &
              (isCredit == null
                  ? transactions.type
                          .equals(TransactionSpecialType.credit.index) |
                      transactions.type
                          .equals(TransactionSpecialType.debt.index) |
                      transactions.objectiveLoanFk.isNotNull()
                  : isCredit
                      ? transactions.type
                              .equals(TransactionSpecialType.credit.index) |
                          (transactions.objectiveLoanFk.isNotNull() &
                              objectives.income.equals(true))
                      : transactions.type
                              .equals(TransactionSpecialType.debt.index) |
                          (transactions.objectiveLoanFk.isNotNull() &
                              objectives.income.equals(false))),
        );
      mergedStreams.add(query.map((row) {
        // print(row.rawData.data);
        return TotalWithCount(
            total: (row.read(totalAmt) ?? 0) *
                (amountRatioToPrimaryCurrency(allWallets, accounts.key,
                    to: toCurrency)),
            count: row.read(totalCount) ?? 0);
      }).watchSingle());
    }
    return totalTotalWithCountStream(mergedStreams);
  }

  // Related query: watchTotalWithCountOfCreditDebt
  Stream<TotalWithCount?> watchTotalWithCountOfCreditDebtLongTermLoansOffset({
    required AllWallets allWallets,
    required bool? isCredit,
    String? searchString,
    bool followCustomPeriodCycle = false,
    String? cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    // selectedTab == 0 : one-time
    // selectedTab == 1 : long-term
    // Only apply selectedTab when searching
    required int? selectedTab,
    // The currency of the total: an account's own currency on its page, else the primary currency.
    String? toCurrency,
  }) {
    List<Stream<TotalWithCount?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts
        in accountsByCurrency(allWallets.list, null).entries) {
      // Add the total offsets of objective amounts
      // A lent loan counts against a borrowed one, also when both are in one currency.
      Expression<double> totalAmtObjective = CaseWhenExpression<double>(
        cases: [CaseWhen(objectives.income.equals(true), then: -objectives.amount.abs())],
        orElse: objectives.amount.abs(),
      ).sum();
      final queryTotalObjectiveAmountOffset = selectOnly(objectives)
        ..addColumns([totalAmtObjective])
        ..where(objectives.archived.equals(false) &
            objectives.type.equals(ObjectiveType.loan.index) &
            objectives.walletFk.isIn(accounts.value) &
            getIsDifferenceOnlyLoanFromTable(objectives).equals(false) &
            (selectedTab == 0 && searchString != null
                ? Constant(false)
                : Constant(true)) &
            (selectedTab == 0 ||
                    selectedTab == null ||
                    searchString == null ||
                    searchString == ""
                ? Constant(true)
                // Only apply this tab specific total when searching
                : objectives.name.matchesSearch(searchString)) &
            (isCredit == null
                ? Constant(true)
                : isCredit
                    ? objectives.income.equals(true)
                    : objectives.income.equals(false)));
      mergedStreams.add(queryTotalObjectiveAmountOffset.map((row) {
        // print(row.rawData.data);
        return TotalWithCount(
            total: (row.read(totalAmtObjective) ?? 0) *
                (amountRatioToPrimaryCurrency(allWallets, accounts.key,
                    to: toCurrency)),
            count: 0);
      }).watchSingle());
    }
    return totalTotalWithCountStream(mergedStreams);
  }

  Stream<List<Transaction>> watchAllCreditDebtTransactions(
      bool? isCredit, String? searchString) {
    final $CategoriesTable subCategories = alias(categories, 'subCategories');
    final query = select(transactions).join([
      innerJoin(
          categories, categories.categoryPk.equalsExp(transactions.categoryFk)),
      leftOuterJoin(subCategories,
          subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
    ])
      ..orderBy([
        OrderingTerm.desc(transactions.paid),
        OrderingTerm.desc(transactions.dateCreated),
      ])
      ..where(onlyShowTransactionBasedOnSearchQuery(
            transactions,
            searchString,
            withCategories: true,
            joinedWithSubcategoriesTable: subCategories,
            joinedWithObjectiveLoans: null,
          ) &
          (isCredit == null
              ? transactions.type.equals(TransactionSpecialType.credit.index) |
                  transactions.type.equals(TransactionSpecialType.debt.index)
              : isCredit
                  ? transactions.type
                      .equals(TransactionSpecialType.credit.index)
                  : transactions.type
                      .equals(TransactionSpecialType.debt.index)));
    return query.map((row) => row.readTable(transactions)).watch();
  }

  Stream<TotalWithCount?> watchTotalCountOfTransactionsWithSearchFilters({
    required AllWallets allWallets,
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    bool followCustomPeriodCycle = false,
    String? cycleSettingsExtension = "",
    // The currency of the total: an account's own currency on its page, else the primary currency.
    String? toCurrency,
  }) {
    List<Stream<TotalWithCount?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts in accountsByCurrency(
            accountsToTotal(allWallets, searchFilters?.walletPks), null)
        .entries) {
      final flow = flowAmount(this, transactions,
          accountCurrency: accounts.key,
          to: toCurrency ?? primaryCurrency(allWallets));
      final totalAmt = flow.amount.sum();
      final totalCount = transactions.transactionPk.count();
      final $CategoriesTable subCategories = alias(categories, 'subCategories');
      final query = selectOnly(transactions)
        ..addColumns([totalAmt, totalCount])
        ..join([
          innerJoin(categories,
              categories.categoryPk.equalsExp(transactions.categoryFk)),
          leftOuterJoin(subCategories,
              subCategories.categoryPk.equalsExp(transactions.subCategoryFk)),
          leftOuterJoin(objectives,
              objectives.objectivePk.equalsExp(transactions.objectiveLoanFk)),
        ])
        ..where(onlyShowIfFollowsSearchFilters(
              transactions,
              searchFilters,
              joinedWithSubcategoriesTable: null,
              joinedWithCategories: false,
              joinedWithBudgets: false,
              joinedWithObjectives: false,
              joinedWithObjectiveLoans: null,
            ) &
            (cycleSettingsExtension == null
                ? Constant(true)
                : onlyShowIfFollowCustomPeriodCycle(
                    transactions,
                    followCustomPeriodCycle,
                    cycleSettingsExtension: cycleSettingsExtension,
                    forcedDateTimeRange: forcedDateTimeRange,
                  )) &
            transactions.paid.equals(true) &
            transactions.walletFk.isIn(accounts.value));
      mergedStreams.add(query.map((row) {
        // print(row.rawData.data);
        return TotalWithCount(
            total: (row.read(totalAmt) ?? 0) *
                flow.factor,
            count: row.read(totalCount) ?? 0);
      }).watchSingle());
    }
    return totalTotalWithCountStream(mergedStreams);
  }

  Stream<List<int?>> watchTotalCountOfTransactionsInCategory(
      String categoryPk) {
    final totalCount = transactions.transactionPk.count();
    final query = selectOnly(transactions)
      ..addColumns([totalCount])
      ..where(transactions.categoryFk.equals(categoryPk));
    return query.map((row) => row.read(totalCount)).watch();
  }

  Stream<List<int?>> watchTotalCountOfTransactionsInSubCategory(
      String categoryPk) {
    final totalCount = transactions.transactionPk.count();
    final query = selectOnly(transactions)
      ..addColumns([totalCount])
      ..where(transactions.subCategoryFk.equals(categoryPk));
    return query.map((row) => row.read(totalCount)).watch();
  }

  Future<List<int?>> getTotalCountOfCategories() async {
    final totalCount = categories.categoryPk.count();
    final query = selectOnly(categories)..addColumns([totalCount]);
    return query.map((row) => row.read(totalCount)).get();
  }

  Future<List<int?>> getTotalCountOfWallets() async {
    final totalCount = wallets.walletPk.count();
    final query = selectOnly(wallets)..addColumns([totalCount]);
    return query.map((row) => row.read(totalCount)).get();
  }

  Future<List<int?>> getTotalCountOfObjectives(
      {required ObjectiveType objectiveType}) async {
    final totalCount = objectives.objectivePk.count();
    final query = selectOnly(objectives)
      ..where(objectives.type.equals(objectiveType.index))
      ..addColumns([totalCount]);
    return query.map((row) => row.read(totalCount)).get();
  }

  Future<int?> getTotalCountOfTransactionsInBudget(String budgetPk) async {
    final totalCount = transactions.transactionPk.count();
    final query = selectOnly(transactions)
      ..where(transactions.sharedReferenceBudgetPk.equals(budgetPk))
      ..addColumns([totalCount]);
    final result = await query.map((row) => row.read(totalCount)).getSingle();
    return result;
  }

  (Stream<int?>, Future<int?>) getTotalCountOfTransactionsInObjective(
      String objectivePk) {
    final totalCount = transactions.transactionPk.count();
    final query = selectOnly(transactions)
      ..where(transactions.objectiveFk.equals(objectivePk) |
          transactions.objectiveLoanFk.equals(objectivePk))
      ..addColumns([totalCount]);
    final result = query.map((row) => row.read(totalCount));
    return (result.watchSingle(), FutureOnDemand(result.getSingle));
  }

  // get all transactions that occurred in a given time period that belong to categories
  Stream<List<Transaction>> getTransactionsInTimeRangeFromCategories(
    DateTime start,
    DateTime end,
    List<String>? categoryFks,
    List<String>? categoryFksExclude,
    bool isPaidOnly,
    bool? isIncome,
    List<BudgetTransactionFilters>? budgetTransactionFilters,
    List<String>? memberTransactionFilters, {
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    Budget? budget,
    List<String>? walletPks,
    bool followCustomPeriodCycle = false,
    String cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
  }) {
    DateTime startDate = start.justDay();
    DateTime endDate = end.justDay();
    return (select(transactions)
          ..where((tbl) {
            return onlyShowIfFollowsSearchFilters(
                  transactions,
                  searchFilters,
                  joinedWithSubcategoriesTable: null,
                  joinedWithCategories: false,
                  joinedWithBudgets: false,
                  joinedWithObjectives: false,
                  joinedWithObjectiveLoans: null,
                ) &
                isInCategory(tbl, categoryFks, categoryFksExclude) &
                evaluateIfNull(tbl.paid.equals(true), isPaidOnly, true) &
                onlyShowIfFollowCustomPeriodCycle(
                  transactions,
                  followCustomPeriodCycle,
                  cycleSettingsExtension: cycleSettingsExtension,
                  forcedDateTimeRange: forcedDateTimeRange,
                ) &
                onlyShowIfFollowsFilters(tbl,
                    budget: budget,
                    budgetTransactionFilters: budgetTransactionFilters,
                    memberTransactionFilters: memberTransactionFilters) &
                onlyShowBasedOnTimeRange(tbl, startDate, endDate, budget) &
                onlyShowIfMember(tbl, member) &
                onlyShowIfNotExcludedFromBudget(tbl, budget?.budgetPk) &
                onlyShowIfCertainBudget(
                    tbl, onlyShowTransactionsBelongingToBudgetPk) &
                onlyShowBasedOnWalletFks(tbl, walletPks) &
                onlyShowBasedOnWalletFks(tbl, budget?.walletFks) &
                onlyShowBasedOnIncome(tbl, isIncome);
          })
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
        .watch();
  }

  // Related query: watchTotalNetBeforeStartDateTransactionCategoryWithDay
  Stream<double?> watchTotalNetBeforeStartDate({
    required SearchFilters? searchFilters,
    required AllWallets allWallets,
    required DateTime startDate,
    required bool? isIncome,
  }) {
    // the date, which acts as the end point and everything before this day is inclusive
    // for onlyShowBasedOnTimeRange, but we don't want to include this day
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts in accountsByCurrency(
            accountsToTotal(allWallets, searchFilters?.walletPks), null)
        .entries) {
      final totalAmt =
          transactions.amount.sum(filter: transactions.paid.equals(true));
      final query = selectOnly(transactions)
        ..addColumns([totalAmt])
        ..where(
          transactions.walletFk.isIn(accounts.value) &
              // This needs to be isSmallerThanValue
              // otherwise midnight transactions on start of month
              // will be counted twice in all spending page cumulative total!
              transactions.dateCreated.isSmallerThanValue(startDate) &
              onlyShowIfFollowsSearchFilters(
                transactions,
                searchFilters,
                joinedWithSubcategoriesTable: null,
                joinedWithCategories: false,
                joinedWithBudgets: false,
                joinedWithObjectives: false,
                joinedWithObjectiveLoans: null,
              ) &
              onlyShowBasedOnIncome(transactions, isIncome),
        );
      mergedStreams.add(query
          .map((row) =>
              (row.read(totalAmt) ?? 0) *
              (amountRatioToPrimaryCurrency(allWallets, accounts.key)))
          .watchSingle());
    }
    return totalDoubleStream(mergedStreams);
  }

  // Emits the dates of the first and the last transaction that match, again when one of them moves. The database finds
  // them, because reading every transaction for it holds up the UI for a long time.
  Stream<EarliestLatestDateTime?> watchEarliestLatestTransactionDateTime({
    required SearchFilters? searchFilters,
    bool? paid = true,
  }) {
    final earliest = transactions.dateCreated.min();
    final latest = transactions.dateCreated.max();
    final query = selectOnly(transactions)
      ..addColumns([earliest, latest])
      ..where((paid == null
              ? Constant(true)
              : transactions.paid.equals(paid)) &
          onlyShowIfFollowsSearchFilters(
            transactions,
            searchFilters,
            joinedWithSubcategoriesTable: null,
            joinedWithCategories: false,
            joinedWithBudgets: false,
            joinedWithObjectives: false,
            joinedWithObjectiveLoans: null,
          ));
    return query.map((row) {
      DateTime? first = row.read(earliest);
      DateTime? last = row.read(latest);
      return first == null || last == null
          ? null
          : EarliestLatestDateTime(earliest: first, latest: last);
    }).watchSingle().distinct();
  }

  Stream<double?> getTotalBeforeStartDateInTimeRangeFromCategories(
    DateTime start,
    List<String> categoryFks,
    bool allCategories,
    bool isPaidOnly,
    bool? isIncome,
    List<BudgetTransactionFilters>? budgetTransactionFilters,
    List<String>? memberTransactionFilters, {
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    Budget? budget,
    List<String>? walletPks,
    required AllWallets allWallets,
    bool followCustomPeriodCycle = false,
    String cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    // The currency of the total: an account's own currency on its page, else the primary currency.
    String? toCurrency,
  }) {
    return totalDoubleStream(_sumsBeforeStartDate(
      accountsByCurrency(
          accountsToTotal(
              allWallets, walletPks?.isNotEmpty == true ? walletPks : searchFilters?.walletPks),
          null),
      start,
      categoryFks,
      allCategories,
      isPaidOnly,
      isIncome,
      budgetTransactionFilters,
      memberTransactionFilters,
      member: member,
      onlyShowTransactionsBelongingToBudgetPk:
          onlyShowTransactionsBelongingToBudgetPk,
      budget: budget,
      walletPks: walletPks,
      allWallets: allWallets,
      followCustomPeriodCycle: followCustomPeriodCycle,
      cycleSettingsExtension: cycleSettingsExtension,
      searchFilters: searchFilters,
      forcedDateTimeRange: forcedDateTimeRange,
      flowTo: toCurrency ?? primaryCurrency(allWallets),
    ));
  }

  // Returns the balance of each currency before `start`: the sums of the rows that match the graph's
  // filters, by account currency, unconverted. The net worth graph values them at each point's date.
  Stream<Map<String, double>> watchBalancesBeforeDateByCurrency(
    DateTime start,
    List<String> categoryFks,
    bool allCategories,
    bool isPaidOnly,
    bool? isIncome,
    List<BudgetTransactionFilters>? budgetTransactionFilters,
    List<String>? memberTransactionFilters, {
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    Budget? budget,
    List<String>? walletPks,
    required AllWallets allWallets,
    bool followCustomPeriodCycle = false,
    String cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
  }) {
    Map<String?, List<String>> accounts = accountsByCurrency(
        accountsToTotal(
            allWallets, walletPks?.isNotEmpty == true ? walletPks : searchFilters?.walletPks),
        null);
    List<String?> currencies = accounts.keys.toList();
    List<Stream<double?>> sums = _sumsBeforeStartDate(
      accounts,
      start,
      categoryFks,
      allCategories,
      isPaidOnly,
      isIncome,
      budgetTransactionFilters,
      memberTransactionFilters,
      member: member,
      onlyShowTransactionsBelongingToBudgetPk:
          onlyShowTransactionsBelongingToBudgetPk,
      budget: budget,
      walletPks: walletPks,
      allWallets: allWallets,
      followCustomPeriodCycle: followCustomPeriodCycle,
      cycleSettingsExtension: cycleSettingsExtension,
      searchFilters: searchFilters,
      forcedDateTimeRange: forcedDateTimeRange,
      flowTo: null,
    );
    if (sums.isEmpty) return Stream.value({});
    return newestOfEach(sums).map((totals) {
      Map<String, double> byCurrency = {};
      for (int i = 0; i < currencies.length; i++) {
        String currency = currencies[i] ?? "";
        byCurrency[currency] = (byCurrency[currency] ?? 0) + (totals[i] ?? 0);
      }
      return byCurrency;
    });
  }

  // One stream for each currency of `accountsByCurrency`: the sum of the rows of its accounts before `start` that match
  // the graph's filters. With `flowTo`, rows convert to it as flows; without, the sums stay in the accounts' currency.
  List<Stream<double?>> _sumsBeforeStartDate(
    Map<String?, List<String>> accountsByCurrency,
    DateTime start,
    List<String> categoryFks,
    bool allCategories,
    bool isPaidOnly,
    bool? isIncome,
    List<BudgetTransactionFilters>? budgetTransactionFilters,
    List<String>? memberTransactionFilters, {
    String? member,
    String? onlyShowTransactionsBelongingToBudgetPk,
    Budget? budget,
    List<String>? walletPks,
    required AllWallets allWallets,
    bool followCustomPeriodCycle = false,
    String cycleSettingsExtension = "",
    SearchFilters? searchFilters,
    DateTimeRange? forcedDateTimeRange,
    String? flowTo,
  }) {
    // the date, which acts as the end point and everything before this day is inclusive
    // for onlyShowBasedOnTimeRange, but we don't want to include this day
    DateTime startDate = start.justDay(dayOffset: -1);
    List<Stream<double?>> mergedStreams = [];
    for (MapEntry<String?, List<String>> accounts in accountsByCurrency.entries) {
      final flow = flowTo == null
          ? (amount: transactions.amount, factor: 1.0)
          : flowAmount(this, transactions,
              accountCurrency: accounts.key, to: flowTo);
      final totalAmt = flow.amount.sum(
          filter:
              evaluateIfNull(transactions.paid.equals(true), isPaidOnly, true));
      final query = selectOnly(transactions)
        ..addColumns([totalAmt])
        ..where(onlyShowIfFollowsSearchFilters(
              transactions,
              searchFilters,
              joinedWithSubcategoriesTable: null,
              joinedWithCategories: false,
              joinedWithBudgets: false,
              joinedWithObjectives: false,
              joinedWithObjectiveLoans: null,
            ) &
            transactions.walletFk.isIn(accounts.value) &
            onlyShowIfFollowCustomPeriodCycle(
              transactions,
              followCustomPeriodCycle,
              cycleSettingsExtension: cycleSettingsExtension,
              forcedDateTimeRange: forcedDateTimeRange,
            ) &
            evaluateIfNull(transactions.categoryFk.isIn(categoryFks),
                categoryFks.length <= 0 ? null : true, true) &
            onlyShowIfFollowsFilters(transactions,
                budget: budget,
                budgetTransactionFilters: budgetTransactionFilters,
                memberTransactionFilters: memberTransactionFilters) &
            onlyShowBasedOnTimeRange(transactions, null, startDate, budget) &
            onlyShowIfMember(transactions, member) &
            onlyShowIfNotExcludedFromBudget(transactions, budget?.budgetPk) &
            onlyShowIfCertainBudget(
                transactions, onlyShowTransactionsBelongingToBudgetPk) &
            onlyShowBasedOnWalletFks(transactions, walletPks) &
            onlyShowBasedOnIncome(transactions, isIncome));
      mergedStreams.add(query
          .map((row) => (row.read(totalAmt) ?? 0) * flow.factor)
          .watchSingle());
    }
    return mergedStreams;
  }


  Future<Transaction> getTransactionFromPk(String transactionPk) {
    return (select(transactions)
          ..where((t) => t.transactionPk.equals(transactionPk)))
        .getSingle();
  }

  Future<Transaction?> tryGetTransactionFromPk(String transactionPk) {
    return (select(transactions)
          ..where((t) => t.transactionPk.equals(transactionPk)))
        .getSingleOrNull();
  }

  Future<List<Transaction>> getTransactionsFromPk(List<String> transactionPks) {
    return (select(transactions)
          ..where((t) => t.transactionPk.isIn(transactionPks)))
        .get();
  }

  // Watches the transactions with the given keys, in no particular order.
  Stream<List<Transaction>> watchTransactionsByPks(
      List<String> transactionPks) {
    return (select(transactions)
          ..where((t) => t.transactionPk.isIn(transactionPks)))
        .watch();
  }

  // Watches the latest transactions, newest first. A non-empty search keeps
  // the ones whose title, note or category name matches it.
  Stream<List<Transaction>> watchRecentTransactions(
      {String search = "", int limit = 50}) {
    final query = select(transactions).join([
      leftOuterJoin(categories,
          categories.categoryPk.equalsExp(transactions.categoryFk)),
    ]);
    // Lists past and today's transactions only, newest first.
    DateTime now = DateTime.now();
    query.where(transactions.dateCreated
        .isSmallerThanValue(DateTime(now.year, now.month, now.day + 1)));
    String searchFor = search.trim();
    if (searchFor != "") {
      query.where(
        transactions.name.matchesSearch(searchFor) |
            transactions.note.matchesSearch(searchFor) |
            categories.name.matchesSearch(searchFor),
      );
    }
    query
      ..orderBy([OrderingTerm.desc(transactions.dateCreated)])
      ..limit(limit);
    return query
        .watch()
        .map((rows) => rows.map((row) => row.readTable(transactions)).toList());
  }

  Future<List<Transaction>> getTransactionsSortedFromPk(
      List<String> transactionPks) {
    return (select(transactions)
          ..where((t) => t.transactionPk.isIn(transactionPks))
          ..orderBy([(t) => OrderingTerm.desc(t.dateCreated)]))
        .get();
  }

  // Emits once when it is listened to, for what the start of the app has just written, and again after each write to a
  // table that syncs. syncAfterChange then syncs once the changes have come to an end. The event says only that something
  // changed: watching the rows would read every table again after each write, and turn every transaction into an object on
  // the UI thread.
  Stream<void> watchAllForAutoSync() {
    Set<String> synced = {
      for (SyncedTable table in syncedTables)
        if (!table.isDerived) table.name,
    };
    return StreamGroup.merge([
      Stream.value(null),
      tableUpdates(TableUpdateQuery.onAllTables(allTables.where((table) => synced.contains(table.actualTableName)))),
    ]);
  }

  // Cashcaval: moves the rows whose main category is a subcategory under that category's own main
  // category, as createOrUpdateTransaction does when it saves one. deleteWanderingTransactions would
  // delete them.
  Future<void> _moveRowsOutOfSubcategories() async {
    Map<String, String> mainPks = {
      for (TransactionCategory category
          in await getAllCategories(includeSubCategories: true))
        if (category.mainCategoryPk != null)
          category.categoryPk: category.mainCategoryPk!
    };
    if (mainPks.isEmpty) return;
    List<Transaction> rows = await (select(transactions)
          ..where((t) => t.categoryFk.isIn(mainPks.keys)))
        .get();
    if (rows.isEmpty) return;
    DateTime now = DateTime.now();
    await updateBatchTransactionsOnly([
      for (Transaction row in rows)
        row.copyWith(
          categoryFk: mainPks[row.categoryFk],
          subCategoryFk: Value(row.categoryFk),
          dateTimeModified: Value(now),
        ),
    ]);
  }

  // transactions not belonging to a category should be deleted
  Future<bool> deleteWanderingTransactions() async {
    await _moveRowsOutOfSubcategories();
    List<TransactionCategory> allCategories = await getAllCategories();
    List<String> categoryPks =
        allCategories.map((category) => category.categoryPk).toList();
    List<Transaction> wanderingTransactions = await (select(transactions)
          ..where((t) => t.categoryFk.isNotIn(categoryPks)))
        .get();
    for (Transaction transaction in wanderingTransactions) {
      await deleteTransaction(transaction.transactionPk,
          updateSharedEntry: true);
    }
    if (wanderingTransactions.isNotEmpty) {
      print(
          "Deleted wandering transactions (transactions without an existing category)");
    }
    return true;
  }

  // Cashcaval: puts rows right that hold what only a receipt's item may hold. An item whose receipt is
  // gone can't be opened, so it becomes a plain transaction. A plain transaction loses a leftover
  // quantity, which its page doesn't show and takes for a change. That second fix keeps the
  // modification time, because every device makes it by itself.
  Future<void> releaseLeftoverItems() async {
    const String clearQuantity =
        "quantity = NULL, quantity_unit = NULL, unit_price = NULL";
    await customUpdate(
      "UPDATE transactions SET composite_fk = NULL, composite_order = NULL, "
      "$clearQuantity, date_time_modified = ? WHERE composite_fk IS NOT NULL AND "
      "composite_fk NOT IN (SELECT composite_pk FROM composite_transactions)",
      variables: [Variable<DateTime>(DateTime.now())],
      updates: {transactions},
      updateKind: UpdateKind.update,
    );
    await customUpdate(
      "UPDATE transactions SET $clearQuantity WHERE composite_fk IS NULL AND "
      "(quantity IS NOT NULL OR quantity_unit IS NOT NULL OR unit_price IS NOT NULL)",
      updates: {transactions},
      updateKind: UpdateKind.update,
    );
  }

  // titles not belonging to a category should be deleted
  Future<bool> deleteWanderingTitles() async {
    List<TransactionCategory> allCategories =
        await getAllCategories(includeSubCategories: true);
    List<String> categoryPks =
        allCategories.map((category) => category.categoryPk).toList();

    Set<String> wanderingTitles = (await (select(associatedTitles)
              ..where((t) => t.categoryFk.isNotIn(categoryPks)))
            .get())
        .map((e) => e.associatedTitlePk)
        .toSet();

    if (wanderingTitles.isNotEmpty) {
      await batch((batch) {
        batch.deleteWhere(
            associatedTitles, (t) => t.associatedTitlePk.isIn(wanderingTitles));
      });
      print("Deleted wandering titles (titles without an existing category) " +
          wanderingTitles.length.toString());
      await fixOrderAssociatedTitles();
    }
    return true;
  }

  Future<int> deleteAllDeleteLogs() async {
    await forgetDeletions(this);
    return await delete(deleteLogs).go();
  }

  Stream<List<DeleteLog>> watchAllDeleteLogs() {
    return (select(deleteLogs)).watch();
  }

  // Groups the plain transactions of the last 60 days by category and title,
  // most repeated first, then most recent. Each entry is the latest
  // transaction of its group: with a single MAX() in the select list, SQLite
  // takes the bare columns from the row holding that maximum.
  // Rows listed in excludePks are left out before grouping, so a group with
  // an excluded latest row shows its next latest one.
  Stream<List<TransactionWithCount>> getCommonTransactions({
    int limit = 5,
    List<String> excludePks = const [],
  }) {
    // Database dates stored in seconds since epoch
    final int twoMonthsAgo =
        DateTime.now().subtract(Duration(days: 60)).millisecondsSinceEpoch ~/
            1000;
    String excludeClause = excludePks.isEmpty
        ? ''
        : ' AND transaction_pk NOT IN (' +
            List.filled(excludePks.length, '?').join(', ') +
            ')';

    return customSelect(
      // and name != \'\' (users may use subcategory transactions that are repeated, might not have a title)
      'SELECT *, COUNT(*) AS "count", MAX(date_created) AS "latest_date" FROM transactions WHERE date_created >= ? AND type IS NULL' +
          excludeClause +
          ' GROUP BY category_fk, name ORDER BY "count" DESC, "latest_date" DESC LIMIT ?',
      variables: [
        Variable.withInt(twoMonthsAgo),
        for (String pk in excludePks) Variable.withString(pk),
        Variable.withInt(limit),
      ],
      readsFrom: {transactions},
    ).watch().map((rows) {
      return rows
          .map((row) => TransactionWithCount(
                transaction: transactions.map(row.data),
                count: row.read<int>('count'),
              ))
          .toList();
    });
  }

  // Returns the other side of a transfer, or null for a transaction without one: the balance correction that it names
  // in pairedTransactionFk, or the one that names it. Null too when a third row takes part in the link, so that nothing
  // changes a row that belongs to another transfer. repairTransferLinks settles such a case.
  Future<Transaction?> getCloselyRelatedBalanceCorrectionTransaction(
      Transaction originalBalanceCorrection) async {
    if (originalBalanceCorrection.categoryFk != "0") return null;
    String pk = originalBalanceCorrection.transactionPk;
    String? named = originalBalanceCorrection.pairedTransactionFk;
    List<Transaction> linked = await (select(transactions)
          ..where((t) =>
              t.transactionPk.equals(pk).not() &
              (t.pairedTransactionFk.equals(pk) |
                  (named == null
                      ? const Constant(false)
                      : t.transactionPk.equals(named) |
                          t.pairedTransactionFk.equals(named))))
          ..limit(2))
        .get();
    Transaction? other = linked.length == 1 ? linked.single : null;
    if (other == null || other.categoryFk != "0") return null;
    if (other.pairedTransactionFk == null) return other;
    if (other.pairedTransactionFk != pk) return null;
    // The query above covers the rows that name this one, and not those that name the other side.
    Transaction? third = await (select(transactions)
          ..where((t) =>
              t.pairedTransactionFk.equals(other.transactionPk) &
              t.transactionPk.equals(pk).not())
          ..limit(1))
        .getSingleOrNull();
    return third == null ? other : null;
  }

  // This corresponds to the logic set out when adding a transaction
  // A comparison is made with what fields are replaced
  // Copies the edited leg of a transfer onto its other leg. When the legs use
  // different currencies and [editedLegBefore] holds the edited leg's earlier
  // amount, the other leg scales by the same factor, so the transfer keeps its
  // own exchange rate.
  Future updateCloselyRelatedBalanceTransfer(
    AllWallets allWallets,
    Transaction originalBalanceCorrection,
    Transaction closeBalanceCorrection, {
    Transaction? editedLegBefore,
  }) async {
    String? editedCurrency =
        allWallets.indexedByPk[originalBalanceCorrection.walletFk]?.currency;
    // Cashcaval: across two currencies, the other side keeps its rate or the amount that it was entered with.
    closeBalanceCorrection = followingLeg(
      edited: originalBalanceCorrection,
      before: editedLegBefore,
      other: closeBalanceCorrection,
      editedCurrency: editedCurrency,
      otherAccount: allWallets.indexedByPk[closeBalanceCorrection.walletFk],
      ratio: () => double.parse(
            (closeBalanceCorrection.income
                    ? getAmountRatioWalletTransferTo(
                        allWallets,
                        closeBalanceCorrection.walletFk,
                        enteredAmountWalletPk:
                            originalBalanceCorrection.walletFk,
                      )
                    : getAmountRatioWalletTransferFrom(
                        allWallets,
                        closeBalanceCorrection.walletFk,
                        enteredAmountWalletPk:
                            originalBalanceCorrection.walletFk,
                      ))
                .toString(),
          ),
    );
    return await createOrUpdateTransaction(closeBalanceCorrection,
        insert: false);
  }

  Stream<List<Budget>> watchAllExcludedTransactionsBudgetsInUse() {
    return customSelect(
      "SELECT DISTINCT budgets.* FROM transactions INNER JOIN budgets ON transactions.budget_fks_exclude LIKE '%' || budgets.budget_pk || '%'",
      readsFrom: {transactions, budgets},
    ).watch().map((rows) {
      return rows.map((row) => budgets.map(row.data)).toList();
    });
  }

  Future<int> fixTransactionPolarity() async {
    List<Transaction> allTransactions = await (select(transactions)).get();
    List<Transaction> transactionsToUpdate = [];
    for (Transaction transaction in allTransactions) {
      double newAmount =
          transaction.amount.abs() * (transaction.income ? 1 : -1);
      if (transaction.amount != newAmount)
        transactionsToUpdate.add(withIncome(transaction, transaction.income)
            .copyWith(dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchTransactionsOnly(transactionsToUpdate);
    return transactionsToUpdate.length;
  }

  Future<int> capitalizeFirst() async {
    List<Transaction> allTransactions = await (select(transactions)).get();
    List<Transaction> transactionsToUpdate = [];
    for (Transaction transaction in allTransactions) {
      String newName = transaction.name.capitalizeFirst;
      if (transaction.name != newName)
        transactionsToUpdate.add(transaction.copyWith(
            name: newName, dateTimeModified: Value(DateTime.now())));
    }
    await updateBatchTransactionsOnly(transactionsToUpdate);
    return transactionsToUpdate.length;
  }
}

class TotalWithCount {
  final double total;
  final int count;

  TotalWithCount({required this.total, required this.count});

  @override
  String toString() {
    return 'TotalWithCount(total: $total, count: $count)';
  }
}

class TransactionWithCount {
  final Transaction transaction;
  final int count;

  TransactionWithCount({required this.transaction, required this.count});

  @override
  String toString() {
    return 'TransactionWithCount(transaction: $transaction, count: $count)';
  }
}

class EarliestLatestDateTime {
  final DateTime earliest;
  final DateTime latest;

  EarliestLatestDateTime({required this.earliest, required this.latest});

  @override
  bool operator ==(Object other) =>
      other is EarliestLatestDateTime &&
      other.earliest == earliest &&
      other.latest == latest;

  @override
  int get hashCode => Object.hash(earliest, latest);

  @override
  String toString() {
    return 'EarliestLatestDateTime(earliest: $earliest, latest: $latest)';
  }
}

enum TitleType {
  TitleExists,
  CategoryName,
  SubCategoryName,
  PartialTitleExists,
}

class TransactionAssociatedTitleWithCategory {
  final TransactionAssociatedTitle title;
  final TransactionCategory category;
  final TitleType type;
  final String? partialTitleString;

  TransactionAssociatedTitleWithCategory({
    required this.type,
    required this.title,
    required this.category,
    this.partialTitleString,
  });

  @override
  String toString() {
    return 'TransactionAssociatedTitleWithCategory(type: $type, title: $title, category: $category, partialTitleString: $partialTitleString)';
  }
}
