import 'package:budget/database/tables.dart';
import 'package:budget/struct/defaultPreferences.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

Tag tag({String? emoji}) => Tag(
      tagPk: "t",
      name: "Trip",
      colour: null,
      iconName: null,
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

  group('UserTagChip', () {
    testWidgets('leads with the emoji when tag icons are on', (tester) async {
      await loadTestSettings({"transactionEntryShowTagIcon": true});
      await tester.pumpWidget(cashcavalTestApp(UserTagChip(tag: tag(emoji: "✈"))));
      expect(find.text("✈ Trip"), findsOneWidget);
    });
    testWidgets('shows a hash and the name when tag icons are off',
        (tester) async {
      await loadTestSettings({"transactionEntryShowTagIcon": false});
      await tester.pumpWidget(cashcavalTestApp(UserTagChip(tag: tag(emoji: "✈"))));
      expect(find.text("#Trip"), findsOneWidget);
    });
  });
}
