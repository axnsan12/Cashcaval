// The enums of the external account tables (docs/features/external-accounts.md §6.2) and the rename
// rules (docs/features/merchant-rename-rules.md §5). Every one is stored by index, so new values go at
// the end. They live apart from the tables so that the pure-Dart parsers and the merge engine can use
// them without drift or Flutter.

enum ExternalAccountKind { bankAccount, card, other }

// The source of kind `manual` holds the rows that the user inserted. The sources that a user sets up are
// the other kinds.
enum ExternalSourceKind { psd2, notification, statement, scan, api, manual }

// What the bank's app shows as the balance.
enum ExternalShownBalanceMode { balance, availableCredit, balancePlusAmount }

// Which copy of a statement the import kept in the user's Drive.
enum ExternalKeptCopy { none, original, decrypted }

enum ExternalSourceStatus { active, paused, needsSetup, needsAttention, expired }

// Neither a notification nor the user says whether the bank booked the payment, so their rows are stored
// as pending until a row of another source joins them. `pendingAtBank` in linkState.dart tells them apart
// from a payment that the bank itself lists as pending.
enum ExternalRowStatus { booked, pending, voided }

enum ExternalImportStatus { applied, removed }

enum ExternalTotalsCheck { notApplicable, passed, failed, acceptedByUser }

// What happens to a new notification row that matches no Cashcaval transaction.
enum ExternalNewRowAction { review, ask, addAtOnce }

enum ExternalMatchKind {
  none,
  autoLinked,
  suggested,
  groupSuggested,
  otherAccountSuggested,
  transferSuggested,
  markPaidSuggested,
  splitSuggested,
  refundSuggested,
  // A payment and the refund that cancels it out, two external transactions of one account.
  pairSuggested;

  // Whether the engine found entries that only the user can confirm.
  bool get isSuggestion => this != none && this != autoLinked;
}

enum ExternalDecisionKind { confirmed, created, ignored, rejected }

enum ExternalBalanceType {
  closingBooked, // CLBD
  interimAvailable, // ITAV
  expected, // XPCD
  statementClosing,
  appScreen, // the account header that a scan read
  apiBalance, // what an API source reports: Splitwise's net balance, a broker's free cash
  reading, // what the user read in the bank's app and typed in
  other, // a clean slate without a balance of its own (§7.9.5)
  cashcaval, // a clean slate that takes what the Cashcaval account held
  notification, // the balance after a payment, as a notification printed it
}

// statementTable: a column mapping for CSV and XLSX files. statementText: a PDF layout.
enum ExternalTemplateKind { notification, scan, statementTable, statementText }

enum ExternalTemplateOrigin { user, gemini, builtIn, cashewImport }

enum RenameRuleOrigin { manual, learned, fromHistory, declined }

// What a rename rule can apply to. MerchantRenameRules.appliesTo stores them as bits, the one for receipts the other way
// round: it is set when the rule leaves receipts out. A rule whose version of Cashcaval knows only the first two
// therefore applies to receipts, and a rule for receipts alone is 0.
const int renameRuleAppliesToExternalRows = 1;
const int renameRuleAppliesToCsvImport = 2;
const int renameRuleAppliesToReceipts = 4;

// Turns the stored bits into a set of the three targets, and such a set into the stored bits.
int renameRuleTargets(int bits) => bits ^ renameRuleAppliesToReceipts;

// The bit of MerchantRenameRules.appliesTo that makes a row an item rename rule (struct/itemRenameRules.dart), whose
// pattern is the printed name of a receipt line. It names no merchant, so an item rule leaves out every target above and
// is stored turned off: a version of Cashcaval that doesn't know the bit applies and compares only rules that are on.
const int renameRuleIsForItems = 8;
const int itemRenameRuleBits = renameRuleIsForItems | renameRuleAppliesToReceipts;
