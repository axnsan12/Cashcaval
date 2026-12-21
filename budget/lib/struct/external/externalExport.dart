import 'package:budget/struct/cashewExport.dart';
import 'package:sqlite3/common.dart';

// External accounts in Export to Cashew (docs/features/external-accounts.md §6.7). Cashew has no
// such tables, so prepareCashewExport drops external_* and merchant_rename_rules with Cashcaval's other
// tables. scanner_templates keeps the rows a Cashew import brought, since Cashcaval never writes to it.
// Transactions created from external rows are plain transactions and stay.
const CashewExportStep externalAccountsExportStep = CashewExportStep(
  apply: _foldNothing,
  lostKey: "export-to-cashew-lost-external-accounts",
);

void _foldNothing(CommonDatabase snapshot) {}
