// The keys of clean slates and of their balance corrections (docs/features/external-accounts.md §6.8). They
// live apart from the tables and from the clean slates' logic, because both use them.

// The clean slate that an account starts with. The rest of its key is the account's, so every device gives it
// the same one.
const String firstSlatePrefix = "slate-";

// The balance correction of a clean slate in the Cashcaval account. The rest of its key is the clean slate's.
const String correctionPrefix = "correction-";

String firstSlateKey(String externalAccountPk) => firstSlatePrefix + externalAccountPk;

String correctionKey(String slatePk) => correctionPrefix + slatePk;

bool isSlateCorrection(String transactionPk) => transactionPk.startsWith(correctionPrefix);

// Returns the key of the clean slate that a correction belongs to.
String slateOfCorrection(String transactionPk) => transactionPk.substring(correctionPrefix.length);

// The note of a clean slate whose user doesn't want to review what lies before it.
const String ignoresBeforeNote = "ignores-before";
