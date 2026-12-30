import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/compositeCategory.dart';
import 'package:budget/struct/compositeTransactions.dart';
import 'package:budget/struct/databaseGlobal.dart' show uuid;
import 'package:drift/drift.dart';
import 'package:sqlite3/common.dart' as sqlite;

// Cashcaval's CSV columns for composites, after the other columns. A leg row carries its item's
// composite id and item order, so the import can pair them again, and the composite's title for the reader.
const String csvCompositeId = "composite id";
const String csvCompositeTitle = "composite title";
const String csvCompositeNote = "composite note";
const String csvCompositeTotal = "composite total";
const String csvCompositeRole = "composite role";
const String csvItemOrder = "item order";
const String csvQuantity = "quantity";
const String csvUnit = "unit";
const String csvUnitPrice = "unit price";
// The category chosen for the whole composite, by name. Empty when it follows its items.
const String csvCompositeCategory = "composite category";
const String csvCompositeSubcategory = "composite subcategory";

// Returns a row's composite columns for Cashcaval's CSV export, empty for a plain transaction.
// `categoryNames` holds the names of all categories by key.
Map<String, String> compositeCsvValues(
    Transaction transaction, AllComposites composites,
    {Map<String, String> categoryNames = const {}}) {
  Transaction? item = transaction.compositeFk != null
      ? transaction
      : composites.itemByLegPk[transaction.transactionPk];
  CompositeTransaction? header = composites.byPk[item?.compositeFk];
  bool isItem = item != null && identical(item, transaction);
  if (item == null || header == null) {
    return {
      for (String column in [
        csvCompositeId,
        csvCompositeTitle,
        csvCompositeNote,
        csvCompositeTotal,
        csvCompositeRole,
        csvItemOrder,
        csvQuantity,
        csvUnit,
        csvUnitPrice,
        csvCompositeCategory,
        csvCompositeSubcategory,
      ])
        column: "",
    };
  }
  return {
    csvCompositeId: header.compositePk,
    csvCompositeTitle: header.name,
    csvCompositeNote: isItem ? header.note : "",
    csvCompositeTotal: isItem ? header.total?.toString() ?? "" : "",
    csvCompositeRole: isItem ? "item" : "leg",
    csvItemOrder: (item.compositeOrder ?? 0).toString(),
    csvQuantity: isItem ? transaction.quantity?.toString() ?? "" : "",
    csvUnit: isItem ? transaction.quantityUnit ?? "" : "",
    csvUnitPrice: isItem ? transaction.unitPrice?.toString() ?? "" : "",
    csvCompositeCategory: isItem ? categoryNames[header.categoryFk] ?? "" : "",
    csvCompositeSubcategory:
        isItem ? categoryNames[header.subCategoryFk] ?? "" : "",
  };
}

// A CSV row's composite columns.
class CompositeCsvCells {
  const CompositeCsvCells({
    required this.compositeId,
    required this.isLeg,
    required this.order,
    this.title = "",
    this.note = "",
    this.total,
    this.quantity,
    this.unit,
    this.unitPrice,
    this.category,
    this.subcategory,
  });
  final String compositeId;
  final bool isLeg;
  final int order;
  final String title;
  final String note;
  final double? total;
  final double? quantity;
  final String? unit;
  final double? unitPrice;
  final String? category;
  final String? subcategory;
}

// Reads a row's composite columns, found by their header names, or null for a plain row or a file
// without them, such as Cashew's.
CompositeCsvCells? compositeFromCsv(List<String> headers, List<String> row) {
  String? cell(String name) {
    int index = headers.indexWhere((h) => h.trim().toLowerCase() == name);
    if (index < 0 || index >= row.length) return null;
    String value = row[index].trim();
    return value == "" ? null : value;
  }

  String? id = cell(csvCompositeId);
  String? role = cell(csvCompositeRole);
  if (id == null || (role != "item" && role != "leg")) return null;
  return CompositeCsvCells(
    compositeId: id,
    isLeg: role == "leg",
    order: int.tryParse(cell(csvItemOrder) ?? "") ?? 0,
    title: cell(csvCompositeTitle) ?? "",
    note: cell(csvCompositeNote) ?? "",
    total: double.tryParse(cell(csvCompositeTotal) ?? ""),
    quantity: double.tryParse(cell(csvQuantity) ?? ""),
    unit: cell(csvUnit),
    unitPrice: double.tryParse(cell(csvUnitPrice) ?? ""),
    category: cell(csvCompositeCategory),
    subcategory: cell(csvCompositeSubcategory),
  );
}

// Returns the category that a CSV row names for its whole composite. A main category that is missing
// is created, as the import does for the categories of its rows. A subcategory has to exist.
Future<CategoryChoice?> _categoryFromCsv(
    FinanceDatabase db, CompositeCsvCells cells, bool income) async {
  if (cells.category == null) return null;
  List<TransactionCategory> all = await db.select(db.categories).get();
  TransactionCategory? named(String? name, String? mainPk) => name == null
      ? null
      : all
          .where((c) =>
              c.mainCategoryPk == mainPk &&
              c.name.trim().toLowerCase() == name.toLowerCase())
          .firstOrNull;
  TransactionCategory? main = named(cells.category, null);
  if (main == null) {
    String pk = uuid.v4();
    await db.into(db.categories).insert(CategoriesCompanion.insert(
          categoryPk: Value(pk),
          name: cells.category!,
          order: all.where((c) => c.mainCategoryPk == null).length,
          income: Value(income),
          iconName: Value("image.png"),
          methodAdded: Value(MethodAdded.csv),
          dateTimeModified: Value(DateTime.now()),
        ));
    return (categoryPk: pk, subCategoryPk: null);
  }
  return (
    categoryPk: main.categoryPk,
    subCategoryPk: named(cells.subcategory, main.categoryPk)?.categoryPk,
  );
}

// Rebuilds composites from imported rows, given each row's key and its composite columns: a new
// header for each composite id with at least two items, the items in their order with their
// quantities, and each transfer item paired with the leg of the same order. A transfer item without
// its leg stays a plain row. Ends with repairComposites, so the items share their date and account.
Future<void> rebuildCompositesFromCsv(
    FinanceDatabase db, List<(String, CompositeCsvCells)> rows) async {
  Map<String, List<(String, CompositeCsvCells)>> items = {};
  Map<String, Map<int, String>> legs = {};
  for ((String, CompositeCsvCells) row in rows) {
    if (row.$2.isLeg) {
      legs.putIfAbsent(row.$2.compositeId, () => {})[row.$2.order] = row.$1;
    } else {
      items.putIfAbsent(row.$2.compositeId, () => []).add(row);
    }
  }
  DateTime now = DateTime.now();
  await db.transaction(() async {
    for (MapEntry<String, List<(String, CompositeCsvCells)>> entry in items.entries) {
      List<(String, CompositeCsvCells)> members = [...entry.value]
        ..sort((a, b) => a.$2.order.compareTo(b.$2.order));
      List<(Transaction, CompositeCsvCells)> kept = [];
      for ((String, CompositeCsvCells) member in members) {
        Transaction? row = await db.tryGetTransactionFromPk(member.$1);
        if (row == null) continue;
        if (row.categoryFk == balanceCorrectionCategoryPk &&
            legs[entry.key]?[member.$2.order] == null) {
          continue;
        }
        kept.add((row, member.$2));
      }
      if (kept.length < 2) continue;
      CompositeCsvCells first = kept.first.$2;
      String compositePk = uuid.v4();
      CategoryChoice? category = await _categoryFromCsv(
          db, first, sumOf(kept.map((member) => member.$1.amount)) > 0);
      await db.into(db.compositeTransactions).insert(
            CompositeTransactionsCompanion.insert(
              compositePk: Value(compositePk),
              name: first.title,
              note: Value(first.note),
              total: Value(first.total),
              source: Value(CompositeSource.external),
              dateCreated: Value(now),
              dateTimeModified: Value(now),
              categoryFk: Value(category?.categoryPk),
              subCategoryFk: Value(category?.subCategoryPk),
            ),
          );
      for (int i = 0; i < kept.length; i++) {
        (Transaction, CompositeCsvCells) member = kept[i];
        String? legPk = member.$1.categoryFk == balanceCorrectionCategoryPk
            ? legs[entry.key]![member.$2.order]
            : null;
        await (db.update(db.transactions)
              ..where((t) => t.transactionPk.equals(member.$1.transactionPk)))
            .write(TransactionsCompanion(
          compositeFk: Value(compositePk),
          compositeOrder: Value(i),
          quantity: Value(member.$2.quantity),
          quantityUnit: Value(member.$2.unit),
          unitPrice: Value(member.$2.unitPrice),
          pairedTransactionFk:
              legPk == null ? const Value.absent() : Value(legPk),
          dateTimeModified: Value(now),
        ));
      }
    }
  });
  await repairComposites(db);
}

// Returns the key of each composite that rebuildCompositesFromCsv made, by its id in the file.
Future<Map<String, String>> importedComposites(
    FinanceDatabase db, List<(String, CompositeCsvCells)> rows) async {
  Map<String, String> keys = {};
  for ((String, CompositeCsvCells) row in rows) {
    if (row.$2.isLeg || keys.containsKey(row.$2.compositeId)) continue;
    String? key = (await db.tryGetTransactionFromPk(row.$1))?.compositeFk;
    if (key != null) keys[row.$2.compositeId] = key;
  }
  return keys;
}

// Formats a quantity for an item's exported title, as "2" or "0.512".
String _quantity(double value) {
  if (value == value.roundToDouble()) return value.toInt().toString();
  return value
      .toStringAsFixed(3)
      .replaceAll(RegExp(r"0+$"), "")
      .replaceAll(RegExp(r"\.$"), "");
}

// Export to Cashew's step for composites: each item's name becomes "<composite>: <item>", or the
// composite's name for an unnamed item, with its quantity ("Supermarket: Milk 2 × 3.20"); the
// composite's note goes into the note of its first item. Transfer items stay paired with their
// legs, so Cashew shows them as transfers, and each leg has the name of its item.
void foldCompositesIntoNames(sqlite.CommonDatabase snapshot) {
  for (sqlite.Row row in snapshot.select(
    "SELECT t.transaction_pk, t.name, t.note, t.quantity, t.quantity_unit, t.unit_price, "
    "t.composite_order, t.paired_transaction_fk, c.name AS composite_name, c.note AS composite_note, "
    "COALESCE(w.decimals, 2) AS decimals "
    "FROM transactions t JOIN composite_transactions c ON c.composite_pk = t.composite_fk "
    "LEFT JOIN wallets w ON w.wallet_pk = t.wallet_fk",
  )) {
    String composite = (row["composite_name"] as String?) ?? "";
    String item = ((row["name"] as String?) ?? "").trim();
    String name = item == ""
        ? composite
        : composite.trim() == ""
            ? item
            : "$composite: $item";
    num? quantity = row["quantity"] as num?;
    num? unitPrice = row["unit_price"] as num?;
    if (quantity != null && unitPrice != null) {
      String unit = (row["quantity_unit"] as String?) ?? "";
      name += " ${_quantity(quantity.toDouble())}${unit == "" ? "" : " $unit"} × "
          "${unitPrice.toDouble().toStringAsFixed((row["decimals"] as int?) ?? 2)}";
    }
    if (name.length > NAME_LIMIT) name = name.substring(0, NAME_LIMIT);
    String note = (row["note"] as String?) ?? "";
    String compositeNote = ((row["composite_note"] as String?) ?? "").trim();
    if ((row["composite_order"] as int?) == 0 && compositeNote != "") {
      note = (note.trim() == "" ? "" : note + "\n") + compositeNote;
      if (note.length > NOTE_LIMIT) note = note.substring(0, NOTE_LIMIT);
    }
    snapshot.execute(
        "UPDATE transactions SET name = ?, note = ? WHERE transaction_pk = ?",
        [name, note, row["transaction_pk"]]);
    if (row["paired_transaction_fk"] case String leg) {
      snapshot.execute("UPDATE transactions SET name = ? WHERE transaction_pk = ?", [name, leg]);
    }
  }
}

// Export to Cashew's step for composites. The popup says that receipts become one transaction per
// item.
const CashewExportStep compositesExportStep = CashewExportStep(
  apply: foldCompositesIntoNames,
  lostKey: "export-to-cashew-lost-composites",
);
