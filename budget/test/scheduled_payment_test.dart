import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/struct/upcomingTransactionsFunctions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/widget_harness.dart';

void main() {
  group('shouldConfirmPaidAmount', () {
    test('never asks with setting 0', () {
      expect(shouldConfirmPaidAmount(0, 0), isFalse);
      expect(shouldConfirmPaidAmount(0, -12.5), isFalse);
    });
    test('asks only for a zero amount with setting 1', () {
      expect(shouldConfirmPaidAmount(1, 0), isTrue);
      expect(shouldConfirmPaidAmount(1, -12.5), isFalse);
    });
    test('always asks with setting 2', () {
      expect(shouldConfirmPaidAmount(2, 0), isTrue);
      expect(shouldConfirmPaidAmount(2, 40), isTrue);
    });
  });

  group('pairedLegPaidAmount', () {
    test('keeps the exchange rate of the pair', () {
      expect(
        pairedLegPaidAmount(
          scheduledAmount: -100,
          pairedScheduledAmount: 20,
          paidAmount: -150,
        ),
        closeTo(30, 1e-9),
      );
    });
    test('mirrors the paid amount when the scheduled amount is 0', () {
      expect(
        pairedLegPaidAmount(
          scheduledAmount: 0,
          pairedScheduledAmount: 0,
          paidAmount: -42,
        ),
        42,
      );
    });
    test('mirrors the paid amount when only the other leg is scheduled at 0', () {
      expect(
        pairedLegPaidAmount(
          scheduledAmount: -100,
          pairedScheduledAmount: 0,
          paidAmount: -42,
        ),
        42,
      );
    });
    test('converts at the current rate when a leg is scheduled at 0', () {
      expect(
        pairedLegPaidAmount(
          scheduledAmount: 0,
          pairedScheduledAmount: 0,
          paidAmount: -42,
          currentRate: 5,
        ),
        210,
      );
    });
  });

  group('TransactionNotesTextInput', () {
    Future<void> pumpNotes(WidgetTester tester) async {
      await tester.pumpWidget(cashcavalTestApp(TransactionNotesTextInput(
        noteInputController: TextEditingController(),
        setNotesInputFocused: (_) {},
        setSelectedNoteController: (_, {bool setInput = true}) {},
      )));
    }

    testWidgets('shows the attachment row by default', (tester) async {
      await loadTestSettings();
      await pumpNotes(tester);
      expect(find.text('add-attachment'), findsOneWidget);
    });

    testWidgets('hides the attachment row when the setting is on',
        (tester) async {
      await loadTestSettings({'hideAddAttachmentButton': true});
      await pumpNotes(tester);
      expect(find.text('add-attachment'), findsNothing);
    });
  });
}
