import 'dart:convert';

import 'package:budget/database/cashewSchemaV49.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart'
    show getWordedDateShort, withSpaceAfterLastLink;
import 'package:budget/struct/compositeExport.dart';
import 'package:budget/struct/defaultPreferences.dart' show labelLineLayoutType;
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/external/externalExport.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/fonts.dart';
import 'package:budget/struct/settingsTables.dart';
import 'package:budget/struct/transactionLinks.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:sqlite3/common.dart';

// One Cashcaval feature's part of Export to Cashew. `apply` runs on the snapshot before Cashcaval's tables and
// columns go, and folds what it can into Cashew's own tables. `lostKey` names, as a translation key,
// what Cashew's format cannot hold; the export popup lists it.
class CashewExportStep {
  const CashewExportStep({required this.apply, this.lostKey});
  final void Function(CommonDatabase snapshot) apply;
  final String? lostKey;
}

// The steps of every Cashcaval feature, in the order they run.
final List<CashewExportStep> cashewExportSteps = [
  tableBackedSettingsExportStep,
  fontSettingExportStep,
  listLayoutExportStep,
  linksExportStep(
    line: (type, target, date) => "linked-export-note-${type.name}".tr(args: [
      target,
      getWordedDateShort(date, includeYear: true, showTodayTomorrow: false),
    ]),
  ),
  compositesExportStep,
  fixedRatesExportStep(
    line: (origin, label) => (origin == FixedRateOrigin.statement
            ? "statement-rate-note"
            : "fixed-rate-note")
        .tr(args: [label.toString()]),
    originalLine: (amount, currency, label, estimate) =>
        (estimate ? "original-amount-note-estimate" : "original-amount-note").tr(args: [
      amount.abs().toStringAsFixed(2) + " " + currency.toUpperCase(),
      label.toString(),
    ]),
  ),
  externalAccountsExportStep,
  labelsExportStep,
  repeatDayExportStep,
  budgetHistoryExportStep,
  // Come after the steps that add lines to notes.
  fileLinksExportStep,
  noteLinksExportStep,
];

// Changes the settings row of an Export to Cashew snapshot. `change` returns whether it changed the
// settings.
void _changeSettings(
  CommonDatabase snapshot,
  bool Function(Map<String, dynamic> settings) change,
) {
  List<Row> settingsRows = snapshot.select(
    'SELECT settings_pk, settings_j_s_o_n FROM app_settings ORDER BY settings_pk LIMIT 1',
  );
  if (settingsRows.isEmpty) return;
  Map<String, dynamic> settings = Map<String, dynamic>.from(
    json.decode(settingsRows.first['settings_j_s_o_n'] as String) as Map,
  );
  if (!change(settings)) return;
  snapshot.execute(
    'UPDATE app_settings SET settings_j_s_o_n = ? WHERE settings_pk = ?',
    [json.encode(settings), settingsRows.first['settings_pk']],
  );
}

// Writes a font that Cashew has in place of a font that only Cashcaval bundles.
void writeFontSettingForCashew(CommonDatabase snapshot) =>
    _changeSettings(snapshot, (settings) {
      Object? font = settings["font"];
      if (font is! String || cashewFontSetting(font) == font) return false;
      settings["font"] = cashewFontSetting(font);
      return true;
    });

const CashewExportStep fontSettingExportStep = CashewExportStep(
  apply: writeFontSettingForCashew,
);

// Writes the compact list layout in place of the one that only Cashcaval has.
void writeListLayoutForCashew(CommonDatabase snapshot) =>
    _changeSettings(snapshot, (settings) {
      if (settings["transactionEntryLayoutType"] != labelLineLayoutType) {
        return false;
      }
      settings["transactionEntryLayoutType"] = 0;
      return true;
    });

const CashewExportStep listLayoutExportStep = CashewExportStep(
  apply: writeListLayoutForCashew,
);

// People and hidden hashtags have no place in Cashew's format. Their tables go with the other tables Cashew lacks,
// and their delete logs go with the types above Tag. Tags and tag links export as they are, and the notes keep
// their `#` and `@` text.
const CashewExportStep labelsExportStep = CashewExportStep(
  apply: _keepRowsAsTheyAre,
  lostKey: "export-to-cashew-lost-people",
);

// The day of the month that a repeat falls on goes with the columns Cashew lacks. Cashew takes the day
// from the date of the next occurrence.
const CashewExportStep repeatDayExportStep = CashewExportStep(
  apply: _keepRowsAsTheyAre,
  lostKey: "export-to-cashew-lost-repeat-day",
);

// The values of past periods go with the tables Cashew lacks. Cashew reads the budget's row and its category
// limits, which hold the values of the last periods, and shows them in every period.
const CashewExportStep budgetHistoryExportStep = CashewExportStep(
  apply: _keepRowsAsTheyAre,
  lostKey: "export-to-cashew-lost-budget-history",
);

void _keepRowsAsTheyAre(CommonDatabase snapshot) {}

// Returns the ids of the files in Google Drive by the key of their row.
Map<String, String> driveFileIdsIn(CommonDatabase snapshot) => {
  for (Row row in snapshot.select(
    "SELECT file_pk, drive_file_id FROM named_files WHERE drive_file_id IS NOT NULL",
  ))
    row['file_pk'] as String: row['drive_file_id'] as String,
};

// Writes the link to Google Drive in the place of the link of a file that is there. Cashew opens no other files. A Drive
// link is longer, so the note can go over Cashew's limit, which Cashew checks only when the user edits the note.
void writeFileLinksForCashew(CommonDatabase snapshot) {
  Map<String, String> driveFileIds = driveFileIdsIn(snapshot);
  if (driveFileIds.isEmpty) return;
  for (Row row in snapshot.select(
    "SELECT transaction_pk, note FROM transactions WHERE note LIKE '%/file#%'",
  )) {
    String note = row['note'] as String;
    String changed = withDriveLinks(note, driveFileIds);
    if (changed == note) continue;
    snapshot.execute(
      'UPDATE transactions SET note = ? WHERE transaction_pk = ?',
      [changed, row['transaction_pk']],
    );
  }
}

const CashewExportStep fileLinksExportStep = CashewExportStep(
  apply: writeFileLinksForCashew,
  lostKey: "export-to-cashew-lost-files",
);

// Puts a space after the link that a note ends in. Cashew lists a link of a note, such as an attachment, only when
// whitespace follows it, and Cashcaval stores notes without whitespace at their end. A note of Cashew's full
// length stays as it is.
void writeNoteLinksForCashew(CommonDatabase snapshot) {
  for (Row row in snapshot.select(
    "SELECT transaction_pk, note FROM transactions "
    "WHERE note LIKE '%http%' AND length(note) < ?",
    [NOTE_LIMIT],
  )) {
    String note = row['note'] as String;
    String spaced = withSpaceAfterLastLink(note);
    if (spaced == note) continue;
    snapshot.execute(
      'UPDATE transactions SET note = ? WHERE transaction_pk = ?',
      [spaced, row['transaction_pk']],
    );
  }
}

const CashewExportStep noteLinksExportStep = CashewExportStep(
  apply: writeNoteLinksForCashew,
);

// The newest delete log type Cashew 6.x knows (Tag). Cashcaval's own types come after it.
final int newestCashewDeleteLogType = DeleteLogType.Tag.index;

List<String> _columnsOf(CommonDatabase db, String table) => [
  for (Row row in db.select('PRAGMA table_info("$table")'))
    row['name'] as String,
];

// Rebuilds a Cashew table from its v49 statement when Cashcaval added columns to it, keeping its rows.
void _rebuildAsCashewTable(CommonDatabase snapshot, String table) {
  String temporary = '__cashew_$table';
  snapshot.execute('DROP TABLE IF EXISTS "$temporary"');
  snapshot.execute(
    cashewV49Tables[table]!.replaceFirst('"$table"', '"$temporary"'),
  );
  List<String> cashewColumns = _columnsOf(snapshot, temporary);
  List<String> columns = _columnsOf(snapshot, table);
  if (columns.toSet().containsAll(cashewColumns) &&
      columns.length == cashewColumns.length) {
    snapshot.execute('DROP TABLE "$temporary"');
    return;
  }
  String shared = cashewColumns
      .where(columns.contains)
      .map((column) => '"$column"')
      .join(', ');
  snapshot.execute(
    'INSERT INTO "$temporary" ($shared) SELECT $shared FROM "$table"',
  );
  snapshot.execute('DROP TABLE "$table"');
  snapshot.execute('ALTER TABLE "$temporary" RENAME TO "$table"');
}

// Turns a snapshot of Cashcaval's database into a file Cashew 6.x can import: runs each feature's step,
// drops the tables Cashew lacks, rebuilds the Cashew tables that gained columns, removes delete logs
// of Cashcaval's own types, and marks the file as Cashew's schema 49.
void prepareCashewExport(
  CommonDatabase snapshot, {
  List<CashewExportStep>? steps,
}) {
  for (CashewExportStep step in steps ?? cashewExportSteps) {
    step.apply(snapshot);
  }
  for (Row row in snapshot.select(
    "SELECT name FROM sqlite_master "
    "WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
  )) {
    String table = row['name'] as String;
    if (!cashewV49Tables.containsKey(table)) {
      snapshot.execute('DROP TABLE "$table"');
    }
  }
  // Cashew's own exports carry no indexes, so none of Cashcaval's stay on the tables it shares.
  for (Row row in snapshot.select(
    "SELECT name FROM sqlite_master WHERE type = 'index' AND sql IS NOT NULL",
  )) {
    snapshot.execute('DROP INDEX "${row['name']}"');
  }
  for (String table in cashewV49Tables.keys) {
    _rebuildAsCashewTable(snapshot, table);
  }
  snapshot.execute('DELETE FROM delete_logs WHERE type > ?', [
    newestCashewDeleteLogType,
  ]);
  snapshot.execute('PRAGMA user_version = $newestCashewSchemaVersion');
  snapshot.execute('PRAGMA application_id = 0');
}
