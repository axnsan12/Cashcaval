import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/transactionEntry/transactionEntry.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTypeButton.dart';
import 'package:budget/widgets/transactionEntry/transferPairHeader.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull, Column;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

const String listID = "transfer-layout-test";

TransactionWallet checking = TransactionWallet(
  walletPk: "0",
  name: "Checking",
  dateCreated: DateTime(2026),
  order: 0,
  currency: "usd",
  decimals: 2,
  archived: false,
);

TransactionWallet savings = TransactionWallet(
  walletPk: "1",
  name: "Long-Term Savings Account",
  dateCreated: DateTime(2026),
  order: 1,
  currency: "usd",
  decimals: 2,
  archived: false,
);

TransactionWallet euros = TransactionWallet(
  walletPk: "2",
  name: "Euro Account",
  dateCreated: DateTime(2026),
  order: 2,
  currency: "eur",
  decimals: 2,
  archived: false,
);

TransactionCategory category = TransactionCategory(
  categoryPk: "1",
  name: "Food",
  dateCreated: DateTime(2026),
  order: 0,
  income: false,
  archived: false,
);

Transaction transaction(
  String pk, {
  String walletFk = "0",
  bool income = false,
  String? pairedTransactionFk,
}) {
  return Transaction(
    transactionPk: pk,
    name: "Row " + pk,
    amount: income ? 15 : -15,
    note: "",
    categoryFk: "1",
    walletFk: walletFk,
    dateCreated: DateTime(2026, 12, 14, 9),
    income: income,
    paid: false,
    skipPaid: false,
    type: TransactionSpecialType.upcoming,
    pairedTransactionFk: pairedTransactionFk,
  );
}

final Transaction regular = transaction("regular");
final Transaction foreign = transaction("foreign", walletFk: "2");
final Transaction outgoing = transaction("out", pairedTransactionFk: "in");
final Transaction incoming = transaction(
  "in",
  walletFk: "1",
  income: true,
  pairedTransactionFk: "out",
);
final Transaction foreignOutgoing = transaction(
  "fout",
  walletFk: "2",
  pairedTransactionFk: "fin",
);
final Transaction foreignIncoming = transaction(
  "fin",
  income: true,
  pairedTransactionFk: "fout",
);

Widget entry(Transaction t, {Transaction? partner, Widget? aboveWidget}) {
  return TransactionEntry(
    key: ValueKey(t.transactionPk),
    listID: listID,
    openPage: Container(),
    transaction: t,
    category: category,
    transferPartner: partner,
    transferLegRow: partner != null,
    aboveWidget: aboveWidget,
  );
}

// A regular row followed by a transfer pair: the header rides above the
// outgoing leg, as the transaction lists draw it.
Widget app(double textScale) {
  return MultiProvider(
    providers: [
      Provider<AllWallets>.value(
        value: AllWallets(
          list: [checking, savings, euros],
          indexedByPk: {"0": checking, "1": savings, "2": euros},
        ),
      ),
      Provider<AllTags>.value(
        value: AllTags(list: [], byTransactionPk: {}),
      ),
    ],
    child: MaterialApp(
      navigatorKey: navigatorKey,
      theme: getLightTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Column(
            children: [
              entry(regular),
              entry(
                outgoing,
                partner: incoming,
                aboveWidget: TransferPairHeader(
                  outgoing: outgoing,
                  incoming: incoming,
                  category: category,
                ),
              ),
              entry(incoming, partner: outgoing),
              entry(foreign),
              entry(
                foreignOutgoing,
                partner: foreignIncoming,
                aboveWidget: TransferPairHeader(
                  outgoing: foreignOutgoing,
                  incoming: foreignIncoming,
                  category: category,
                ),
              ),
              entry(foreignIncoming, partner: foreignOutgoing),
            ],
          ),
        ),
      ),
    ),
  );
}

Finder inRow(String pk, Finder finder) =>
    find.descendant(of: find.byKey(ValueKey(pk)), matching: finder);

// The pill of a row's type button ("Pay?", "Deposit?").
Finder typeButtonPill(String pk) => find.descendant(
  of: inRow(pk, find.byType(TransactionEntryTypeButton)),
  matching: find.byWidgetPredicate(
    (widget) => widget is Container && widget.decoration != null,
  ),
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FinanceDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() {
    db = FinanceDatabase(NativeDatabase.memory());
    global.database = db;
    globalSelectedID.value = {};
    globalExpandedTransactionID.value = {};
  });

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(Container());
    await tester.pump(const Duration(seconds: 1));
    db.close();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> pumpLayout(
    WidgetTester tester, {
    required Size size,
    required double textScale,
    bool iOS = false,
  }) async {
    await loadTestSettings({
      "showAccountLabelTagInTransactionEntry": true,
      "iOSEmulate": iOS,
      "transactionEntryShowTime": false,
      "selectedWalletPk": "0",
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(textScale));
    await tester.pump(const Duration(seconds: 2));
  }

  for (double textScale in [1.0, 1.5]) {
    testWidgets("a transfer leg is a compact row with a small action circle "
        "(text scale $textScale)", (tester) async {
      await pumpLayout(
        tester,
        size: const Size(360, 900),
        textScale: textScale,
      );
      double regularHeight = tester
          .getSize(find.byKey(ValueKey("regular")))
          .height;
      // The second leg has no header above it, so its row is the leg alone.
      for (String pk in ["in", "fin"]) {
        expect(
          tester.getSize(find.byKey(ValueKey(pk))).height,
          lessThan(regularHeight * 0.6),
          reason: pk,
        );
      }
      Size regularCircle = tester.getSize(
        find.descendant(
          of: find.byKey(ValueKey("regular")),
          matching: find.byType(ActionButton),
        ),
      );
      Size legCircle = tester.getSize(
        find.descendant(
          of: find.byKey(ValueKey("in")),
          matching: find.byType(ActionButton),
        ),
      );
      expect(legCircle.height, lessThan(regularCircle.height - 8));
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets("a transfer leg leaves out the converted amount "
        "(text scale $textScale)", (tester) async {
      await pumpLayout(
        tester,
        size: const Size(360, 900),
        textScale: textScale,
      );
      // The primary currency is USD. A regular euro row converts its amount to
      // it on a second line, and the legs of a euro transfer do not.
      Finder converted(String pk) => inRow(pk, find.text("15 USD"));
      expect(converted("foreign"), findsOneWidget);
      expect(inRow("foreign", find.text("15 EUR")), findsOneWidget);
      expect(converted("fout"), findsNothing);
      expect(inRow("fout", find.text("15 EUR")), findsOneWidget);
      await finish(tester);
    });

    for (bool iOS in [false, true]) {
      String variant = "text scale $textScale" + (iOS ? ", iOS" : "");

      testWidgets("the header icon lines up with category icons ($variant)", (
        tester,
      ) async {
        await pumpLayout(
          tester,
          size: const Size(420, 900),
          textScale: textScale,
          iOS: iOS,
        );
        double regularIcon = tester
            .getTopLeft(inRow("regular", find.byType(CategoryIcon)).first)
            .dx;
        double headerIcon = tester
            .getTopLeft(
              find
                  .descendant(
                    of: find.byType(TransferPairHeader),
                    matching: find.byType(CategoryIcon),
                  )
                  .first,
            )
            .dx;
        expect(headerIcon, moreOrLessEquals(regularIcon, epsilon: 0.5));
        await finish(tester);
      });
    }

    testWidgets("each leg's line starts 10 pixels after its account "
        "(text scale $textScale)", (tester) async {
      await pumpLayout(
        tester,
        size: const Size(420, 900),
        textScale: textScale,
      );
      for (String pk in ["out", "in"]) {
        Rect chip = tester.getRect(
          inRow(pk, find.byType(TransactionTag)).first,
        );
        Rect line = tester.getRect(
          inRow(pk, find.byKey(ValueKey("transfer-leg-line"))),
        );
        expect(line.left - chip.right, moreOrLessEquals(10, epsilon: 0.5));
        expect(line.width, greaterThanOrEqualTo(24 - 0.5));
      }
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets("on a wide screen each leg's line ends 10 pixels before its "
        "type button (text scale $textScale)", (tester) async {
      await pumpLayout(
        tester,
        size: const Size(1400, 900),
        textScale: textScale,
      );
      for (String pk in ["out", "in"]) {
        Rect chip = tester.getRect(
          inRow(pk, find.byType(TransactionTag)).first,
        );
        Rect line = tester.getRect(
          inRow(pk, find.byKey(ValueKey("transfer-leg-line"))),
        );
        Rect pill = tester.getRect(typeButtonPill(pk).first);
        expect(line.left - chip.right, moreOrLessEquals(10, epsilon: 0.5));
        expect(pill.left - line.right, moreOrLessEquals(10, epsilon: 0.5));
      }
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }
}
