import 'package:budget/database/rowVersions.dart' show raiseRowVersion;
import 'package:budget/struct/external/slateKeys.dart' show isSlateCorrection;
import 'package:drift/drift.dart';

// The two sides of a transfer are Balance Corrections (category "0") in two accounts, and one of them names the
// other in `paired_transaction_fk`. Only that link makes a pair, and a row is in one pair at most. The functions here
// keep the stored links that way.
//
// They leave `date_time_modified` alone. Every device makes these changes by itself, so none of them may win over a
// change that the user made on another device. They name the columns in SQL, so that an upgrade step can run them on
// the tables of its own schema version.

// Amounts of one currency that differ by less than this are the same amount.
const double _sameAmount = 0.005;

bool _areOpposite(double a, double b) => (a + b).abs() < _sameAmount;

// Whether two accounts are known to have different currencies, so that their amounts can't be compared.
bool _differInCurrency(String? a, String? b) => a != null && b != null && a != b;

// Links the two sides of the transfers that have no link, and returns how many pairs it made. Cashew saved transfers
// without a link in its early versions and pairs them by their time. A CSV file holds no links either.
//
// Two rows can become a pair when they are at most one second apart, in different accounts, and in opposite
// directions, with the same type and payment state. Something also has to say that they belong together: opposite
// amounts in one currency, or the same note. A transfer writes one note on both sides, and a correction names its own
// account there. Each row must be the only one that fits the other, or both stay without a link. The outgoing row
// names the incoming one, as `saveBalanceTransfer` does.
//
// The result depends on the rows alone, so every device comes to the same links, and a second run changes nothing.
// `among` limits the search to the rows with these keys. `upgrading` is for an upgrade step (`_setLinks`).
Future<int> linkTransfersByTime(
  DatabaseConnectionUser db, {
  Set<String>? among,
  bool upgrading = false,
}) async {
  List<Map<String, dynamic>> sides = [
    for (QueryRow row in await db
        .customSelect(
          "SELECT t.transaction_pk AS pk, t.wallet_fk AS wallet, t.amount, t.note, t.income, "
          "t.date_created AS date, t.type, t.paid, t.skip_paid AS skipped, w.currency "
          "FROM transactions t LEFT JOIN wallets w ON w.wallet_pk = t.wallet_fk "
          "WHERE t.category_fk = '0' AND t.composite_fk IS NULL AND t.paired_transaction_fk IS NULL "
          "AND t.transaction_pk NOT IN "
          "(SELECT paired_transaction_fk FROM transactions WHERE paired_transaction_fk IS NOT NULL) "
          "ORDER BY t.date_created, t.transaction_pk",
        )
        .get())
      if (!isSlateCorrection(row.data["pk"] as String) &&
          (among == null || among.contains(row.data["pk"])))
        row.data,
  ];

  // Returns how many of the two signs, the amounts and the notes, say that the rows belong together.
  int signs(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a["income"] == b["income"] ||
        a["wallet"] == b["wallet"] ||
        a["type"] != b["type"] ||
        a["paid"] != b["paid"] ||
        // A paid row can have either value here.
        (a["paid"] == 0 && a["skipped"] != b["skipped"])) return 0;
    bool opposite = !_differInCurrency(a["currency"] as String?, b["currency"] as String?) &&
        _areOpposite((a["amount"] as num).toDouble(), (b["amount"] as num).toDouble());
    String note = (a["note"] as String).trim();
    bool sameNote = note != "" && note == (b["note"] as String).trim();
    return (opposite ? 1 : 0) + (sameNote ? 1 : 0);
  }

  Map<String, String> links = {};
  Set<String> linked = {};
  // The transfers of one minute between the same accounts share their note. The first round tells them apart by their
  // amounts, so the second one sees only what is left.
  for (int needed in [2, 1]) {
    List<Map<String, dynamic>> open = [
      for (Map<String, dynamic> side in sides)
        if (!linked.contains(side["pk"])) side,
    ];
    Map<String, List<String>> candidates = {};
    for (int i = 0; i < open.length; i++) {
      for (int j = i + 1; j < open.length; j++) {
        if ((open[j]["date"] as int) - (open[i]["date"] as int) > 1) break;
        if (signs(open[i], open[j]) < needed) continue;
        String a = open[i]["pk"] as String;
        String b = open[j]["pk"] as String;
        candidates.putIfAbsent(a, () => []).add(b);
        candidates.putIfAbsent(b, () => []).add(a);
      }
    }
    for (Map<String, dynamic> side in open) {
      String pk = side["pk"] as String;
      if (side["income"] != 0 || candidates[pk]?.length != 1) continue;
      String other = candidates[pk]!.single;
      if (candidates[other]!.length != 1) continue;
      links[pk] = other;
      linked.addAll([pk, other]);
    }
  }
  await _setLinks(db, links, upgrading: upgrading);
  return links.length;
}

// Restores the rules after a sync, an import or an upgrade, and returns whether it changed anything. It clears a link
// of a row that isn't a Balance Correction, or that names a missing row or one that isn't a Balance Correction. When
// links share a row, it keeps the one of a receipt's item first, then one whose amounts fit, then the one of the older
// row by date and by key.
//
// An item of a receipt keeps the key of a missing side, because the receipt offers to replace that side.
Future<bool> repairTransferLinks(
  DatabaseConnectionUser db, {
  bool upgrading = false,
}) async {
  List<Map<String, dynamic>> links = [
    for (QueryRow row in await db
        .customSelect(
          "SELECT a.transaction_pk AS pk, a.composite_fk IS NOT NULL AS item, a.category_fk AS category, "
          "a.amount, a.income, a.date_created AS date, wa.currency, "
          "a.paired_transaction_fk AS other, b.category_fk AS other_category, b.amount AS other_amount, "
          "b.income AS other_income, wb.currency AS other_currency "
          "FROM transactions a LEFT JOIN transactions b ON b.transaction_pk = a.paired_transaction_fk "
          "LEFT JOIN wallets wa ON wa.wallet_pk = a.wallet_fk LEFT JOIN wallets wb ON wb.wallet_pk = b.wallet_fk "
          "WHERE a.paired_transaction_fk IS NOT NULL ORDER BY a.date_created, a.transaction_pk",
        )
        .get())
      row.data,
  ];

  // The lower, the earlier a link takes its two rows.
  int rank(Map<String, dynamic> link) {
    if (link["item"] == 1) return 0;
    bool fits = link["other_amount"] != null &&
        link["income"] != link["other_income"] &&
        (_differInCurrency(link["currency"] as String?, link["other_currency"] as String?) ||
            _areOpposite((link["amount"] as num).toDouble(), (link["other_amount"] as num).toDouble()));
    return fits ? 1 : 2;
  }

  Set<String> paired = {};
  Map<String, String?> cleared = {};
  for (int turn = 0; turn <= 2; turn++) {
    for (Map<String, dynamic> link in links.where((link) => rank(link) == turn)) {
      String pk = link["pk"] as String;
      String other = link["other"] as String;
      bool missing = link["other_category"] == null;
      if (missing && link["item"] == 1 && link["category"] == "0") continue;
      if (link["category"] == "0" &&
          link["other_category"] == "0" &&
          pk != other &&
          !paired.contains(pk) &&
          !paired.contains(other)) {
        paired.addAll([pk, other]);
      } else {
        cleared[pk] = null;
      }
    }
  }
  await _setLinks(db, cleared, upgrading: upgrading);
  return cleared.isNotEmpty;
}

// Clears the link of each row that is no side of a transfer any more, because its category changed or its other side
// is gone. Runs after a deletion and after a change of category.
Future<void> clearLostTransferLinks(DatabaseConnectionUser db) async {
  int cleared = await db.customUpdate(
    "UPDATE transactions SET paired_transaction_fk = NULL "
    "WHERE paired_transaction_fk IS NOT NULL AND composite_fk IS NULL AND (category_fk <> '0' "
    "OR paired_transaction_fk NOT IN (SELECT transaction_pk FROM transactions WHERE category_fk = '0'))",
    updateKind: UpdateKind.update,
  );
  if (cleared > 0) db.notifyUpdates({_transactionsChanged});
}

// Returns the keys of all rows that are a side of a transfer.
Future<Set<String>> transferSideKeys(DatabaseConnectionUser db) async => {
      for (QueryRow row in await db
          .customSelect(
            "SELECT a.transaction_pk AS pk, b.transaction_pk AS other FROM transactions a "
            "JOIN transactions b ON b.transaction_pk = a.paired_transaction_fk "
            "WHERE a.category_fk = '0' AND b.category_fk = '0'",
          )
          .get()) ...[row.read<String>("pk"), row.read<String>("other")],
    };

const TableUpdate _transactionsChanged = TableUpdate("transactions", kind: UpdateKind.update);

// Stores the link of each row, or null for none. An upgrade step sets `upgrading`, because it has to raise the
// versions of the rows itself.
Future<void> _setLinks(
  DatabaseConnectionUser db,
  Map<String, String?> links, {
  required bool upgrading,
}) async {
  if (links.isEmpty) return;
  await db.batch((batch) {
    links.forEach((pk, other) {
      batch.customStatement(
        "UPDATE transactions SET paired_transaction_fk = ? WHERE transaction_pk = ?",
        [other, pk],
        [_transactionsChanged],
      );
      if (upgrading) raiseRowVersion(batch, "transactions", pk);
    });
  });
}
