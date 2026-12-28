import 'package:budget/database/tables.dart';

// SQL for the filter "Linked Bank Row" of the transaction lists. `table` is the name or the alias of the
// transactions table in the query.

// Whether a bank row links the transaction, or the composite that it is an item of. The same rule as `effectiveLink`
// (struct/external/links.dart): the user's decision wins, and an automatic match counts until the user rejects its entry.
String linkedToBankRowSql(String table) {
  String linking = "(${ExternalDecisionKind.confirmed.index}, ${ExternalDecisionKind.created.index})";
  return "(CASE WHEN \"$table\".\"composite_fk\" IS NULL THEN 't:' || \"$table\".\"transaction_pk\" "
      "ELSE 'c:' || \"$table\".\"composite_fk\" END) IN ("
      "SELECT d.entry_ref FROM external_match_decisions d WHERE d.kind IN $linking AND d.entry_ref IS NOT NULL "
      "UNION ALL "
      "SELECT m.entry_ref FROM external_matches m "
      "LEFT JOIN external_match_decisions d ON d.external_transaction_fk = m.external_transaction_fk "
      "WHERE m.kind = ${ExternalMatchKind.autoLinked.index} AND m.entry_ref IS NOT NULL "
      "AND (d.kind IS NULL OR (d.kind <> ${ExternalDecisionKind.ignored.index} "
      "AND (d.kind NOT IN $linking OR d.entry_ref IS NULL))) "
      "AND INSTR(COALESCE(d.rejected_entry_refs, ''), '\"' || m.entry_ref || '\"') = 0)";
}

// Whether a bank row could be linked to the transaction, whether or not one is: it is paid, its account has an external
// account, and no clean slate of that holds it. The transaction's page shows "No bank row linked" by the same rule.
String expectsBankRowSql(String table) =>
    "\"$table\".\"paid\" = 1 "
    "AND \"$table\".\"wallet_fk\" IN (SELECT wallet_fk FROM external_accounts) "
    "AND NOT EXISTS (SELECT 1 FROM (SELECT a.wallet_fk AS wallet, MAX($_slateEndSql) AS held_until "
    "FROM external_balances b JOIN external_accounts a ON a.external_account_pk = b.external_account_fk "
    "WHERE b.clean_slate = 1 GROUP BY a.wallet_fk) s "
    "WHERE s.wallet = \"$table\".\"wallet_fk\" AND \"$table\".\"date_created\" < s.held_until)";

// The first second that a clean slate doesn't hold, as `BalanceRowInput.includes` has it.
final String _slateEndSql = () {
  String startOfDay(String shift) =>
      "CAST(strftime('%s', b.reference_date, 'unixepoch', 'localtime', 'start of day'$shift, 'utc') AS INTEGER)";
  String today = startOfDay("");
  String tomorrow = startOfDay(", '+1 day'");
  return "CASE WHEN b.type = ${ExternalBalanceType.other.index} THEN $today "
      "WHEN b.type IN (${ExternalBalanceType.closingBooked.index}, ${ExternalBalanceType.statementClosing.index}) "
      "OR (b.entered_by_user = 0 AND b.reference_date = $today) THEN $tomorrow "
      "WHEN b.reference_date = $today THEN b.reference_date "
      "ELSE b.reference_date + 1 END";
}();
