import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:drift/drift.dart';

export 'package:budget/database/externalEnums.dart';

// Cashcaval: the tables of external accounts, read-only mirrors of real accounts that statements and
// other sources fill (docs/features/external-accounts.md §6.2), and the merchant rename rules
// (docs/features/merchant-rename-rules.md §5). Machine code writes source rows, external
// transactions, matches, source states and reported balances; user actions write the rest, so a
// sync never drops a user's choice in favour of an engine's output.

// Stores a Cashcaval entry as "t:<transactionPk>" for a transaction and "c:<compositePk>" for a
// composite.
class CashcavalEntryRefConverter extends TypeConverter<CashcavalEntryRef, String> {
  const CashcavalEntryRefConverter();

  @override
  CashcavalEntryRef fromSql(String fromDb) => fromDb.startsWith("c:")
      ? CashcavalEntryRef(compositePk: fromDb.substring(2))
      : CashcavalEntryRef(transactionPk: fromDb.substring(2));

  @override
  String toSql(CashcavalEntryRef value) => storedEntryRef(value);
}

// Returns the stored form of an entry, as CashcavalEntryRefConverter writes it.
String storedEntryRef(CashcavalEntryRef ref) =>
    ref.compositePk != null ? "c:" + ref.compositePk! : "t:" + ref.transactionPk!;

@DataClassName('ExternalAccount')
class ExternalAccounts extends Table {
  TextColumn get externalAccountPk => text().clientDefault(() => uuid.v4())();
  // The name of the Cashcaval account when this account was made, or a name that the user gave it in a version up to
  // 7.6.1. Screens show the name that the Cashcaval account has now (shadowAccountName). This one goes to those older
  // versions, and stands in when a sync leaves the account without its Cashcaval account.
  TextColumn get storedName => text().named("name").withLength(max: NAME_LIMIT)();
  IntColumn get kind => intEnum<ExternalAccountKind>()();
  TextColumn get institution => text().withLength(max: NAME_LIMIT).nullable()();
  // The linked wallet's currency code, lower case as in wallets.currency.
  TextColumn get currency => text()();
  // The Cashcaval account this external account mirrors. The app allows one external account per wallet. When two devices
  // each add one before they sync, both stay, and accountOfWallet returns the one created first.
  TextColumn get walletFk => text().references(Wallets, #walletPk)();
  // Bank connections only: Enable Banking's identification_hash, stable across sessions.
  TextColumn get identificationHash => text().nullable()();
  // The account's IBAN, used to recognise transfers between the user's own accounts.
  TextColumn get iban => text().nullable()();
  // For display only, such as "•• 4821". Never a full card number.
  TextColumn get maskedNumber => text().nullable()();
  // The day of the clean slate that the account started with. The checks and the review read the clean slates
  // themselves (ExternalBalances.cleanSlate).
  DateTimeColumn get matchFrom => dateTime()();
  BoolColumn get autoLink => boolean().withDefault(const Constant(true))();
  // What happens to new notification rows. createAccount sets "Add directly" on a new account. The
  // column's default is "Review later", for accounts that a file or a device without a value brings.
  IntColumn get newRowAction =>
      intEnum<ExternalNewRowAction>().withDefault(const Constant(0))();
  // What the bank's app shows. The amounts it adds are in external_balance_offsets.
  IntColumn get shownBalanceMode =>
      intEnum<ExternalShownBalanceMode>().withDefault(const Constant(0))();
  // Bit i is set when values of ExternalBalanceType.values[i] are shown values, so the offset
  // applies to them. ShownBalance.isShown has the rules for the bank connection's balances.
  IntColumn get offsetAppliesTo => integer().withDefault(const Constant(0))();
  // Whether shown values already subtract payments that aren't booked yet.
  BoolColumn get shownIncludesPending =>
      boolean().withDefault(const Constant(true))();
  // The user's posting delay in days. Null: learned from the account's rows.
  IntColumn get postingDelayDays => integer().nullable()();
  // Every how many days a balance is due to be checked, and 0 for never. Null counts as defaultCheckDays: the user hasn't
  // picked another value, or a version without the column wrote the row.
  IntColumn get checkEveryDays => integer().nullable()();
  IntColumn get order => integer()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalAccountPk};
}

@DataClassName('ExternalSource')
class ExternalSources extends Table {
  TextColumn get externalSourcePk => text().clientDefault(() => uuid.v4())();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  IntColumn get kind => intEnum<ExternalSourceKind>()();
  TextColumn get label => text().withLength(max: NAME_LIMIT)();
  BoolColumn get paused => boolean().withDefault(const Constant(false))();
  // Settings without secrets, as JSON, such as {"templatePks": ["…"], "keepFiles": "original"} for
  // statements.
  TextColumn get config => text().withDefault(const Constant("{}"))();
  // The clientID of the device that holds this source's secrets or listener. Null for statements.
  TextColumn get deviceId => text().nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalSourcePk};
}

// The machine-written state of a source, one row per source. Only the fetching device writes it, so
// it never races with a user's edit of the source row.
@DataClassName('ExternalSourceState')
class ExternalSourceStates extends Table {
  TextColumn get externalSourceFk =>
      text().references(ExternalSources, #externalSourcePk)();
  IntColumn get status => intEnum<ExternalSourceStatus>()();
  // Bank connections: when the consent ends. Not a secret; every device shows the renewal banner
  // from it.
  DateTimeColumn get consentValidUntil => dateTime().nullable()();
  DateTimeColumn get lastAttempt => dateTime().nullable()();
  DateTimeColumn get lastSuccess => dateTime().nullable()();
  TextColumn get lastErrorCode => text().nullable()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalSourceFk};
}

@DataClassName('ExternalImport')
class ExternalImports extends Table {
  TextColumn get externalImportPk => text().clientDefault(() => uuid.v4())();
  TextColumn get externalSourceFk =>
      text().references(ExternalSources, #externalSourcePk)();
  // The account of the source, so a whole account's imports go with its delete log.
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  // First and last covered day, inclusive, as local dates at midnight.
  DateTimeColumn get periodStart => dateTime()();
  DateTimeColumn get periodEnd => dateTime()();
  // Whether every transaction of the period is present: statements, bank connections, and APIs that
  // return the full ledger.
  BoolColumn get complete => boolean()();
  IntColumn get status => intEnum<ExternalImportStatus>()();
  RealColumn get openingBalance => real().nullable()();
  RealColumn get closingBalance => real().nullable()();
  RealColumn get totalDebits => real().nullable()();
  RealColumn get totalCredits => real().nullable()();
  IntColumn get totalsCheck => intEnum<ExternalTotalsCheck>()();
  TextColumn get fileName => text().nullable()();
  TextColumn get fileSha256 => text().nullable()();
  // The parser that read the import, such as "template:<pk>".
  TextColumn get parserId => text().nullable()();
  IntColumn get rowCount => integer()();
  // The statement file that a version before 1017 kept in the user's Drive.
  TextColumn get driveFileId => text().nullable()();
  // The key of the statement file in named_files.
  TextColumn get namedFileFk => text().nullable()();
  IntColumn get keptCopy =>
      intEnum<ExternalKeptCopy>().withDefault(const Constant(0))();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalImportPk};
}

@TableIndex(
    name: 'external_rows_source_ref', columns: {#externalSourceFk, #sourceRef})
@TableIndex(
    name: 'external_rows_account_date', columns: {#externalAccountFk, #eventDate})
@TableIndex(
    name: 'external_rows_transaction', columns: {#externalTransactionFk})
@DataClassName('ExternalSourceRow')
class ExternalSourceRows extends Table {
  TextColumn get externalSourceRowPk => text().clientDefault(() => uuid.v4())();
  TextColumn get externalSourceFk =>
      text().references(ExternalSources, #externalSourcePk)();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  TextColumn get externalImportFk =>
      text().references(ExternalImports, #externalImportPk).nullable()();
  // Identifies the row within its source. An import updates the row with the same reference instead
  // of adding another.
  TextColumn get sourceRef => text()();
  IntColumn get status => intEnum<ExternalRowStatus>()();
  // The day the payment happened, with the time when the source has it.
  DateTimeColumn get eventDate => dateTime()();
  BoolColumn get eventTimeKnown =>
      boolean().withDefault(const Constant(false))();
  // True when the source gave only a booking date, so eventDate may lag the purchase.
  BoolColumn get eventDateFromBooking =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get bookingDate => dateTime().nullable()();
  // Signed, in the account's currency (expense < 0). Null when only the original amount is known.
  RealColumn get amount => real().nullable()();
  RealColumn get originalAmount => real().nullable()();
  TextColumn get originalCurrency => text().nullable()();
  RealColumn get exchangeRate => real().nullable()();
  TextColumn get counterparty =>
      text().withLength(max: NAME_LIMIT).nullable()();
  // The counterparty after normalizeMerchant.
  TextColumn get merchantKey => text().withLength(max: NAME_LIMIT).nullable()();
  TextColumn get note => text().withLength(max: NOTE_LIMIT).nullable()();
  IntColumn get mcc => integer().nullable()();
  RealColumn get balanceAfter => real().nullable()();
  // What the parser recognised: card, transfer, atm, fee, interest, tax, exchange, topup, refund,
  // cashback, instalment, settleUp.
  TextColumn get kindHint => text().nullable()();
  // A reference that the source shares between the legs of one operation.
  TextColumn get groupRef => text().nullable()();
  // The row as the source gave it, as JSON, for re-parsing and for the detail screen. Kept for as
  // long as the row exists.
  TextColumn get rawPayload => text().nullable()();
  TextColumn get parserVersion => text().nullable()();
  TextColumn get externalTransactionFk => text()
      .references(ExternalTransactions, #externalTransactionPk)
      .nullable()();
  DateTimeColumn get firstSeen =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalSourceRowPk};
}

@TableIndex(
    name: 'external_transactions_account_date',
    columns: {#externalAccountFk, #eventDate})
@DataClassName('ExternalTransaction')
class ExternalTransactions extends Table {
  // "e-" followed by the primary key of the row that founded it. One that the user split off another one has that one's
  // key in its own (splitTransactionKey).
  TextColumn get externalTransactionPk => text()();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  IntColumn get status => intEnum<ExternalRowStatus>()();
  DateTimeColumn get eventDate => dateTime()();
  BoolColumn get eventTimeKnown =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get bookingDate => dateTime().nullable()();
  RealColumn get amount => real().nullable()();
  RealColumn get originalAmount => real().nullable()();
  TextColumn get originalCurrency => text().nullable()();
  TextColumn get counterparty =>
      text().withLength(max: NAME_LIMIT).nullable()();
  TextColumn get merchantKey => text().withLength(max: NAME_LIMIT).nullable()();
  // The merchant after the rename rules, or a cleaned form of counterparty.
  TextColumn get displayName => text().withLength(max: NAME_LIMIT).nullable()();
  TextColumn get renameRuleFk => text().nullable()();
  TextColumn get note => text().withLength(max: NOTE_LIMIT).nullable()();
  IntColumn get mcc => integer().nullable()();
  // Bit i is set when a row of ExternalSourceKind.values[i] belongs to it.
  IntColumn get sourceKinds => integer()();
  TextColumn get primaryRowFk => text()();
  BoolColumn get sourcesDisagree =>
      boolean().withDefault(const Constant(false))();
  // Set when the user split it by hand. Consolidation leaves it alone, and it takes new rows only while its other half
  // is there. Cashcaval up to 7.3.0 also set it on one that the user merged by hand.
  BoolColumn get mergeLocked => boolean().withDefault(const Constant(false))();
  // The founding row's firstSeen, so that every device derives the same value.
  DateTimeColumn get dateCreated => dateTime()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalTransactionPk};
}

// The engine's output, one row per external transaction. Kind none when it found nothing.
@TableIndex(name: 'external_matches_entry', columns: {#entryRef})
@DataClassName('ExternalMatch')
class ExternalMatches extends Table {
  TextColumn get externalTransactionFk =>
      text().references(ExternalTransactions, #externalTransactionPk)();
  // The external transaction's account, so that unlinking the account on another device removes
  // this row too.
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  IntColumn get kind => intEnum<ExternalMatchKind>()();
  // The proposed Cashcaval entry for the one-to-one, group, other-account and mark-paid kinds.
  TextColumn get entryRef =>
      text().map(const CashcavalEntryRefConverter()).nullable()();
  // Several Cashcaval entries: the parts of a split suggestion, or both legs of a transfer.
  TextColumn get entryRefs =>
      text().map(const StringListInColumnConverter()).nullable()();
  // Shared by the external transactions of one group suggestion.
  TextColumn get groupId => text().nullable()();
  IntColumn get pass => integer().nullable()();
  RealColumn get cost => real().nullable()();
  // Reason codes for the card text, such as "exact;gap=1;sim=0.80".
  TextColumn get reason => text().nullable()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalTransactionFk};
}

// The user's decision, one row per external transaction that has one.
@TableIndex(name: 'external_decisions_entry', columns: {#entryRef})
@DataClassName('ExternalMatchDecision')
class ExternalMatchDecisions extends Table {
  TextColumn get externalTransactionFk =>
      text().references(ExternalTransactions, #externalTransactionPk)();
  // The external transaction's account, so that unlinking the account on another device removes
  // this row too.
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  IntColumn get kind => intEnum<ExternalDecisionKind>()();
  // The Cashcaval entry it is linked to: a transaction or a composite.
  TextColumn get entryRef =>
      text().map(const CashcavalEntryRefConverter()).nullable()();
  // The other half of a pair: a payment and the refund that cancels it out name each other here, and
  // both decisions are `ignored` (cancelledPairs.dart). "" in a decision without one, and null in one
  // that a version without the column wrote.
  TextColumn get pairedExternalFk => text().nullable()();
  // Entries the user turned down, as stored refs, and "x:<key>" for an external transaction that is not
  // the other half of a pair. The engine never proposes them again for this external transaction. The list also
  // holds the title and the note that the user picked in a merge by hand, as "title:<text>" and "note:<text>"
  // (pickedTexts.dart), and the values that they edited, as "edit-amount:<amount>" and so on (editedValues.dart).
  TextColumn get rejectedEntryRefs =>
      text().map(const StringListInColumnConverter()).nullable()();
  // The user keeps a linked pair whose amounts differ.
  BoolColumn get acceptedDifference =>
      boolean().withDefault(const Constant(false))();
  // Bits of the conflict kinds the user dismissed.
  IntColumn get dismissedConflicts =>
      integer().withDefault(const Constant(0))();
  TextColumn get note => text().withLength(max: NOTE_LIMIT).nullable()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalTransactionFk};
}

@DataClassName('ExternalBalance')
class ExternalBalances extends Table {
  TextColumn get externalBalancePk => text().clientDefault(() => uuid.v4())();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  // Null for a reading the user typed in.
  TextColumn get externalSourceFk =>
      text().references(ExternalSources, #externalSourcePk).nullable()();
  IntColumn get type => intEnum<ExternalBalanceType>()();
  // The value as the source reported it or the user read it. For a type in the account's
  // offsetAppliesTo this is the shown value; the balance is computed on read. Signed: a balance
  // below zero on a card means money owed.
  RealColumn get amount => real()();
  // When the value was true, as the source states it, else the fetch time. For a reading, the time
  // the user read it.
  DateTimeColumn get referenceDate => dateTime()();
  // Set on readings. Only the user edits or deletes such a row; machine code never writes it.
  BoolColumn get enteredByUser => boolean().withDefault(const Constant(false))();
  // Whether the checks and the review start from this balance (§7.9.5). Only set on rows that the user
  // entered. The type says how the amount reads: `other` for a clean slate without a balance, whose amount
  // is not used, and `cashcaval` for one that takes Cashcaval's own balance.
  BoolColumn get cleanSlate => boolean().withDefault(const Constant(false))();
  TextColumn get note => text().withLength(max: NOTE_LIMIT).nullable()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalBalancePk};
}

// The amount that the bank's app adds to the balance, from a day on: the credit limit, or another
// fixed amount. Written by the user.
@DataClassName('ExternalBalanceOffset')
class ExternalBalanceOffsets extends Table {
  TextColumn get externalBalanceOffsetPk =>
      text().clientDefault(() => uuid.v4())();
  TextColumn get externalAccountFk =>
      text().references(ExternalAccounts, #externalAccountPk)();
  // The first day the amount applies, as a local date at midnight.
  DateTimeColumn get effectiveFrom => dateTime()();
  RealColumn get amount => real()();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalBalanceOffsetPk};
}

@DataClassName('ExternalParseTemplate')
class ExternalParseTemplates extends Table {
  TextColumn get externalParseTemplatePk =>
      text().clientDefault(() => uuid.v4())();
  IntColumn get kind => intEnum<ExternalTemplateKind>()();
  TextColumn get name => text().withLength(max: NAME_LIMIT)();
  TextColumn get appPackage => text().nullable()();
  TextColumn get appVersion => text().nullable()();
  // The statement's issuer, for statement templates.
  TextColumn get issuer => text().nullable()();
  // The template as JSON.
  TextColumn get definition => text()();
  // The sample texts the template was built and checked on, as a JSON list.
  TextColumn get samples => text().nullable()();
  IntColumn get origin => intEnum<ExternalTemplateOrigin>()();
  // Set on templates converted from Cashew's scanner_templates.
  TextColumn get scannerTemplateFk => text().nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {externalParseTemplatePk};
}

@DataClassName('MerchantRenameRule')
class MerchantRenameRules extends Table {
  TextColumn get merchantRenameRulePk => text().clientDefault(() => uuid.v4())();
  // A normalised glob pattern, such as "ZIPRIDE*".
  TextColumn get pattern => text().withLength(max: NAME_LIMIT)();
  TextColumn get displayName => text().withLength(max: NAME_LIMIT)();
  // Optional. When set, it wins over associated titles.
  TextColumn get categoryFk =>
      text().references(Categories, #categoryPk).nullable()();
  TextColumn get subCategoryFk =>
      text().references(Categories, #categoryPk).nullable()();
  // Null: every account. Otherwise the rule applies only to this external account's rows.
  TextColumn get externalAccountFk => text().nullable()();
  IntColumn get appliesTo => integer().withDefault(const Constant(3))();
  IntColumn get origin => intEnum<RenameRuleOrigin>()();
  // Declined rules are stored turned off.
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  // Conflict resolution raises it. A higher priority wins.
  IntColumn get priority => integer().withDefault(const Constant(0))();
  // Up to five raw merchant texts the rule was learned from.
  TextColumn get examples =>
      text().map(const StringListInColumnConverter()).nullable()();
  DateTimeColumn get dateCreated =>
      dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get dateTimeModified => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {merchantRenameRulePk};
}
