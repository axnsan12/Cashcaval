import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewExport.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers/widget_harness.dart';

Tag tag({String? emoji, String? iconName}) => Tag(
      tagPk: "t",
      name: "Trip",
      colour: null,
      iconName: iconName,
      emojiIconName: emoji,
      order: 0,
      archived: false,
      dateCreated: DateTime(2026),
    );

void main() {
  group('migrateTransactionLayout', () {
    test('takes the note-line layout from the older switch', () {
      expect(
          migrateTransactionLayout({"nonCompactTransactions": true})[
              "transactionEntryLayoutType"],
          1);
    });
    test('keeps a value that is already set', () {
      expect(
          migrateTransactionLayout({
            "nonCompactTransactions": true,
            "transactionEntryLayoutType": 0
          })["transactionEntryLayoutType"],
          0);
    });
    test('leaves the compact layout alone', () {
      expect(
          migrateTransactionLayout({"nonCompactTransactions": false})[
              "transactionEntryLayoutType"],
          isNull);
    });
  });

  group('Export to Cashew', () {
    Object? exportedLayout(int layout) {
      Database snapshot = sqlite3.openInMemory();
      addTearDown(snapshot.close);
      snapshot.execute('CREATE TABLE app_settings (settings_pk INTEGER PRIMARY KEY, '
          'settings_j_s_o_n TEXT NOT NULL)');
      snapshot.execute('INSERT INTO app_settings VALUES (0, ?)',
          [jsonEncode({"transactionEntryLayoutType": layout, "theme": "dark"})]);
      listLayoutExportStep.apply(snapshot);
      Map<String, dynamic> settings = jsonDecode(snapshot
          .select('SELECT settings_j_s_o_n FROM app_settings')
          .first['settings_j_s_o_n'] as String);
      expect(settings["theme"], "dark");
      return settings["transactionEntryLayoutType"];
    }

    test('writes the compact layout in place of the one with a label line', () {
      expect(exportedLayout(labelLineLayoutType), 0);
      expect(cashewExportSteps, contains(listLayoutExportStep));
    });
    test('keeps the layouts Cashew has', () {
      expect(exportedLayout(0), 0);
      expect(exportedLayout(1), 1);
    });
  });

  group('UserTagChip', () {
    testWidgets('leads with the emoji when tag icons are on', (tester) async {
      await loadTestSettings({"transactionEntryShowTagIcon": true});
      await tester.pumpWidget(cashcavalTestApp(UserTagChip(tag: tag(emoji: "✈"))));
      expect(find.text("✈ Trip"), findsOneWidget);
    });
    testWidgets('shows a hash and the name when the tag has no icon', (tester) async {
      await loadTestSettings({"transactionEntryShowTagIcon": true});
      await tester.pumpWidget(cashcavalTestApp(UserTagChip(tag: tag())));
      expect(find.text("#Trip"), findsOneWidget);
    });
    testWidgets('shows the icon in place of the hash', (tester) async {
      await loadTestSettings({"transactionEntryShowTagIcon": true});
      await tester
          .pumpWidget(cashcavalTestApp(UserTagChip(tag: tag(iconName: "plane.png"))));
      expect(find.text("Trip"), findsOneWidget);
      expect(find.byType(CategoryIcon), findsOneWidget);
    });
    testWidgets('shows a hash and the name when tag icons are off',
        (tester) async {
      await loadTestSettings({"transactionEntryShowTagIcon": false});
      await tester.pumpWidget(cashcavalTestApp(UserTagChip(tag: tag(emoji: "✈"))));
      expect(find.text("#Trip"), findsOneWidget);
    });
  });
}
