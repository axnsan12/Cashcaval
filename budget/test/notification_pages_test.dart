import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationSetupPage.dart';
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/pages/external/notificationSourcePage.dart';
import 'package:budget/pages/external/notificationTemplatePage.dart';
import 'package:budget/pages/external/notificationTemplatesPage.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/external/notificationMarks.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/guidePictures/restrictedSettingsPicture.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes/memory_notification_failures.dart';
import 'helpers/account_text.dart';
import 'helpers/external_pages_harness.dart';
import 'helpers/fake_notification_bridge.dart';
import 'helpers/fake_scan_bridge.dart';
import 'helpers/widget_harness.dart';

// The notification screens of EA7: the setup (EA-15) lists the apps seen since it started, the
// template builder (EA-16) reads every other sample live as words are marked and saves the source,
// and the source page (EA-35) shows the notifications it couldn't read. Every notification is
// invented.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const String app = "com.northbank.app";
  late FakeBridge bridge;

  CapturedNotification note(String text, int minute, {String title = "Northbank"}) => CapturedNotification(
        id: "k$minute@$minute",
        key: "k$minute",
        package: app,
        postTime: DateTime(2026, 12, 3, 18, minute),
        title: title,
        text: text,
      );

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting("en");
  });

  setUp(() async {
    await loadTestSettings({"selectedWalletPk": "card"});
    bridge = FakeBridge();
    notificationBridge = bridge;
    notificationFailures =
        NotificationFailures(file: MemoryNotificationFailuresFile(), clock: () => DateTime(2026, 12, 4));
  });

  Future<ExternalAccount> account(
    WidgetTester tester,
    FinanceDatabase db, {
    String wallet = "card",
    String name = "Northbank card",
    String currency = "ron",
  }) =>
      dbRun(
        tester,
        () => db.externalAccountsDao.createAccount(
          walletPk: wallet,
          currency: currency,
          name: name,
          kind: ExternalAccountKind.card,
          matchFrom: DateTime(2026, 10, 1),
        ),
      );

  // Taps the word `text` of the shown sample. A word that is there twice is the last one.
  Future<void> tapWord(WidgetTester tester, String sample, String text) async {
    int at = notificationTokens(sample).lastIndexWhere((t) => t.text == text);
    await tester.tap(find.byKey(ValueKey("notification-token-$at")));
    await tester.pump();
  }

  Future<void> pickMode(WidgetTester tester, String label) async {
    await tester.tap(find.widgetWithText(ChoiceChip, label).last);
    await settle(tester);
  }

  // The marked words of the shown sample: those in bold.
  List<String> bold(WidgetTester tester, String sample) => [
        for (var (int i, NotificationToken t) in notificationTokens(sample).indexed)
          if (tester
                  .widget<TextFont>(find.descendant(
                      of: find.byKey(ValueKey("notification-token-$i")), matching: find.byType(TextFont)))
                  .fontWeight ==
              FontWeight.bold)
            t.text,
      ];

  Button save(WidgetTester tester) =>
      tester.widget<Button>(find.byKey(const ValueKey("notification-template-save")));
  Finder result = find.byKey(const ValueKey("notification-sample-result"));

  for (double textScale in [1.0, 1.3]) {
    testWidgets('a template of a wallet app: marks, cards, accounts and Save, at text scale $textScale',
        (tester) async {
      phoneScreen(tester, width: 360, height: 4200);
      FinanceDatabase db = await openTestDatabase(tester);
      ExternalAccount current = await account(tester, db, name: "Current");
      ExternalAccount travel = await account(tester, db, wallet: "cash", name: "Travel card", currency: "eur");
      CapturedNotification sample = note("RON 18.45 with Northbank Direct", 45, title: "CITY MARKET");
      await pumpExternalApp(
        tester,
        NotificationTemplatePage(
          package: app,
          appLabel: "Pocket Wallet",
          links: [NotificationLink(accountPk: current.externalAccountPk)],
          accounts: [current, travel],
          samples: [
            note("Your card was added to Pocket Wallet", 50, title: "Welcome"),
            sample,
            note("12,30 RON with Northbank Direct", 42, title: "CAFE LUNA"),
            note("€24.00 with Meridian Visa", 41, title: "HOSTEL LISBOA"),
          ],
        ),
        textScale: textScale,
      );
      // It starts on the newest sample that prints an amount, and with Amount on.
      expect(find.textContaining("Its currency is part of it"), findsOneWidget);
      expect(bold(tester, sample.message), isEmpty);
      expect((result.evaluate().length, save(tester).disabled), (0, true));

      // The amount alone is enough. One tap marks it with its currency.
      await tapWord(tester, sample.message, "RON 18.45");
      expect(bold(tester, sample.message), ["RON 18.45", "with"]);
      expect(find.descendant(of: result, matching: find.text("−18.45 RON")), findsOneWidget);
      expect(save(tester).disabled, isFalse);

      await pickMode(tester, "Merchant");
      expect(find.textContaining("Leave it out when there is none"), findsOneWidget);
      await tapWord(tester, sample.message, "CITY");
      await tapWord(tester, sample.message, "MARKET");
      await pickMode(tester, "Card");
      expect(find.textContaining("It decides which account gets the payment"), findsOneWidget);
      await tapWord(tester, sample.message, "Northbank");
      await tapWord(tester, sample.message, "Direct");
      await settle(tester);
      expect(find.descendant(of: result, matching: find.text("−18.45 RON · CITY MARKET · Northbank Direct")),
          findsOneWidget);
      // The other order of the amount, and another currency, read too. An account for any card takes them all.
      expect(find.text("−12.30 RON · CAFE LUNA · Northbank Direct"), findsOneWidget);
      expect(find.text("−24.00 EUR · HOSTEL LISBOA · Meridian Visa"), findsOneWidget);
      expect(find.text("Not a transaction · ignored"), findsOneWidget);
      expect(findAccountText("→ ● Card"), findsNWidgets(2));
      expect(find.text("Any card · Any currency"), findsOneWidget);

      // Current takes one card only. The other card then waits for an account.
      await tester.tap(find.byKey(const ValueKey("notification-template-account-0")));
      await settle(tester);
      await tester.tap(find.text("Northbank Direct").last);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey("notification-link-save")));
      await settle(tester);
      expect(find.text("Northbank Direct · Any currency"), findsOneWidget);
      expect(findAccountText("→ ● Card"), findsOneWidget);
      expect(find.text("Card Meridian Visa has no account"), findsOneWidget);
      expect(find.text("Card in 1 notification · Choose an account"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey("notification-template-card-Meridian Visa")));
      await settle(tester);
      await tester.tap(find.text("Cash").last);
      await settle(tester);
      expect(find.text("Meridian Visa · Any currency"), findsOneWidget);
      expect(findAccountText("→ ● Cash"), findsOneWidget);
      // Each account has its card, so neither the currency nor the order decides.
      expect(find.textContaining("Drag to reorder"), findsNothing);
      expect(find.text("Pocket Wallet · Payments"), findsOneWidget);
      expect(tester.takeException(), isNull);

      // The chips start where the text does, and keep away from the card above.
      double text = tester.getTopLeft(find.text("Other Samples")).dx;
      Finder chip = find.widgetWithText(ChoiceChip, "Amount").last;
      expect(tester.getTopLeft(chip).dx, moreOrLessEquals(text, epsilon: 1));
      Rect card = tester.getRect(find.ancestor(of: result, matching: find.byType(ExternalCard)));
      expect(tester.getTopLeft(chip).dy - card.bottom, greaterThanOrEqualTo(8));

      await tester.tap(find.byKey(const ValueKey("notification-template-save")));
      await settle(tester);
      LinkedTemplate stored = (await dbRun(tester, () => loadNotificationTemplates(db))).single;
      expect((stored.name, stored.package, stored.appLabel), ("Pocket Wallet · Payments", app, "Pocket Wallet"));
      expect(stored.links, [
        NotificationLink(accountPk: current.externalAccountPk, card: "Northbank Direct"),
        NotificationLink(accountPk: travel.externalAccountPk, card: "Meridian Visa"),
      ]);
      // Both accounts listen on this phone, for this app.
      List<ExternalSource> sources =
          await dbRun(tester, () => db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.notification));
      expect({for (ExternalSource s in sources) (s.externalAccountFk, s.deviceId)},
          {(current.externalAccountPk, "test-device"), (travel.externalAccountPk, "test-device")});
      expect(bridge.allowList, [app]);
      expect(bridge.capturing, isFalse);
    });
  }

  testWidgets('required words can be freed and added, and Save waits until the sample reads as marked',
      (tester) async {
    phoneScreen(tester, width: 360, height: 3000);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount lei = await account(tester, db, name: "Shared costs");
    ExternalAccount euros = await account(tester, db, wallet: "cash", name: "Shared costs EUR", currency: "eur");
    CapturedNotification sample =
        note("Added by Mira\nYou owe RON18.10. See your total balance →", 45, title: "Picnic snacks (RON36.20)");
    await pumpExternalApp(
      tester,
      NotificationTemplatePage(
        package: app,
        appLabel: "Splitter",
        accounts: [lei, euros],
        links: [
          for (ExternalAccount a in [lei, euros]) NotificationLink(accountPk: a.externalAccountPk),
        ],
        samples: [
          sample,
          note("Added by Radu Pop\nYou owe €24.00", 42, title: "Hostel (€96.00)"),
          note("You get back €5.00", 40, title: "Lunch"),
        ],
      ),
    );
    expect(find.text("Matching currency wins, then the first account. Drag to reorder."), findsOneWidget);
    await tapWord(tester, sample.message, "RON18.10");
    await pickMode(tester, "Merchant");
    await tapWord(tester, sample.message, "Picnic");
    await tapWord(tester, sample.message, "snacks");
    expect(bold(tester, sample.message), ["Picnic", "snacks", "(", "RON36.20", "You", "owe", "RON18.10"]);
    expect(find.text("−24.00 EUR · Hostel"), findsOneWidget);
    expect(findAccountText("→ ● Cash"), findsOneWidget);
    expect(find.text("Splitter · You owe"), findsOneWidget);

    await pickMode(tester, "Required");
    expect(find.textContaining("Other words can differ or be missing"), findsOneWidget);
    await tapWord(tester, sample.message, "(");
    await tapWord(tester, sample.message, "RON36.20");
    await settle(tester);
    // The title now ends nowhere, so the sample says what it reads instead.
    expect(find.descendant(of: result, matching: find.textContaining("Reads other words: −18.10 RON · P")), findsOneWidget);
    expect(save(tester).disabled, isTrue);
    await tapWord(tester, sample.message, "(");
    expect(save(tester).disabled, isFalse);

    // A word made required leaves the other sample out.
    await tapWord(tester, sample.message, "Mira");
    expect(find.text("Doesn't match the marked words"), findsOneWidget);

    // A word that is no amount can't be read as one.
    await pickMode(tester, "Amount");
    await tapWord(tester, sample.message, "Added");
    expect(find.descendant(of: result, matching: find.text("No amount found")), findsOneWidget);
    expect(save(tester).disabled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the currency can be tapped apart from the amount', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    CapturedNotification sample = note("spent EUR at CITY MARKET: 25.98", 45);
    await pumpExternalApp(
      tester,
      NotificationTemplatePage(
        package: app,
        appLabel: "Northbank",
        accounts: [current],
        links: [NotificationLink(accountPk: current.externalAccountPk)],
        samples: [sample, note("spent RON at CAFE LUNA: 12.30", 42)],
      ),
    );
    await tapWord(tester, sample.message, "25.98");
    await pickMode(tester, "Merchant");
    await tapWord(tester, sample.message, "CITY");
    await tapWord(tester, sample.message, "MARKET");
    await pickMode(tester, "Amount");
    // Without its currency, the amount is in the account's.
    expect(find.descendant(of: result, matching: find.text("−25.98 RON · CITY MARKET")), findsOneWidget);
    await tapWord(tester, sample.message, "EUR");
    expect(find.descendant(of: result, matching: find.text("−25.98 EUR · CITY MARKET")), findsOneWidget);
    expect(find.text("−12.30 RON · CAFE LUNA"), findsOneWidget);
    await tapWord(tester, sample.message, "EUR");
    expect(find.descendant(of: result, matching: find.text("−25.98 RON · CITY MARKET")), findsOneWidget);
  });

  testWidgets('a stored template opens with its marks and can change its app, its name and its order of accounts',
      (tester) async {
    phoneScreen(tester, width: 360, height: 3400);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    ExternalAccount savings = await account(tester, db, wallet: "cash", name: "Savings");
    const String sample = "Northbank\nCard ••4821: 9.50 RON paid at CAFE LUNA";
    List<NotificationToken> tokens = notificationTokens(sample);
    int at(String t) => tokens.indexWhere((x) => x.text == t);
    String pk = await dbRun(
      tester,
      () => saveLinkedTemplate(
        db,
        name: "Card payments",
        package: app,
        appLabel: "Northbank",
        template: buildMarkedTemplate(
            sample, NotificationMarks(amount: at("9.50 RON"), merchant: (at("CAFE"), at("LUNA")))),
        links: [
          for (ExternalAccount a in [current, savings]) NotificationLink(accountPk: a.externalAccountPk),
        ],
        deviceId: "test-device",
        sourceLabel: "Notifications",
      ),
    );
    bridge.apps = [
      const CapturedApp(package: app, label: "Northbank", count: 1),
      const CapturedApp(package: "com.northbank.business", label: "Northbank Business", count: 2),
    ];
    bridge.kept = [
      CapturedNotification(
          id: "b1",
          package: "com.northbank.business",
          postTime: DateTime(2026, 12, 3),
          title: "Northbank",
          text: "Card ••7730: 5.00 RON paid at BOOKNOOK"),
    ];
    await pumpExternalApp(
        tester, Builder(builder: (context) => TextButton(onPressed: () async {
              LinkedTemplate stored = (await loadNotificationTemplates(db)).firstWhere((t) => t.pk == pk);
              if (context.mounted) await openNotificationTemplatePage(context, template: stored);
            }, child: const Text("open"))));
    await tester.tap(find.text("open"));
    await settle(tester);
    // The sample that the template was made from is no longer kept, but its text is.
    expect(bold(tester, sample), containsAll(["9.50 RON", "at", "CAFE", "LUNA"]));
    expect(find.descendant(of: result, matching: find.text("−9.50 RON · CAFE LUNA")), findsOneWidget);
    expect(find.text("Card payments"), findsOneWidget);
    expect(find.text("First account wins. Drag to reorder."), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey("notification-template-app")));
    await settle(tester);
    expect(find.text("2 notifications · 1 read"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("notification-app-com.northbank.business")));
    await settle(tester);
    expect(find.text("Northbank Business"), findsNWidgets(2));
    expect(find.text("−5.00 RON · BOOKNOOK"), findsOneWidget);
    expect(findAccountText("→ ● Card"), findsOneWidget);

    // Savings goes to the top, and gets the payments from then on. A finger beside the handle's icon drags too.
    Offset handle = tester.getCenter(find.byIcon(Icons.drag_handle_rounded).last) + const Offset(22, 16);
    TestGesture drag = await tester.startGesture(handle);
    await tester.pump(const Duration(milliseconds: 100));
    await drag.moveBy(const Offset(0, -40));
    await tester.pump(const Duration(milliseconds: 100));
    await drag.moveBy(const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 100));
    await drag.up();
    await tester.pumpAndSettle();
    expect(findAccountText("→ ● Cash"), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey("notification-template-save")));
    await settle(tester);
    LinkedTemplate stored = (await dbRun(tester, () => loadNotificationTemplates(db))).single;
    expect((stored.pk, stored.package, stored.name), (pk, "com.northbank.business", "Card payments"));
    expect(stored.links.map((l) => l.accountPk), [savings.externalAccountPk, current.externalAccountPk]);
    expect(bridge.allowList, ["com.northbank.business"]);
  });

  testWidgets('an earlier template without a stored sample opens with its marks on a recent notification',
      (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    await dbRun(
      tester,
      () => saveLinkedTemplate(
        db,
        name: "Northbank · Card payments",
        package: app,
        appLabel: "Northbank",
        template: const MarkedNotificationTemplate(
            pattern: r"Card (?<number>\d+): (?<amount>[\d.]+) (?<currency>[A-Z]+) at (?<merchant>.+)", contains: ["Card"]),
        links: [NotificationLink(accountPk: current.externalAccountPk, card: "4821")],
        deviceId: "test-device",
        sourceLabel: "Notifications",
      ),
    );
    bridge.kept = [
      note("Your code is 448251", 50, title: "Northbank"),
      note("Card 4821: 9.50 RON at BOOKNOOK 41", 42, title: "Payment"),
    ];
    await pumpExternalApp(
        tester, Builder(builder: (context) => TextButton(onPressed: () async {
              LinkedTemplate stored = (await loadNotificationTemplates(db)).single;
              if (context.mounted) await openNotificationTemplatePage(context, template: stored);
            }, child: const Text("open"))));
    await tester.tap(find.text("open"));
    await settle(tester);
    expect(bold(tester, bridge.kept.last.message), containsAll(["4821", "9.50 RON", "BOOKNOOK", "41"]));
    expect(find.descendant(of: result, matching: find.text("−9.50 RON · BOOKNOOK 41 · ••4821")), findsOneWidget);

    // A name that starts with the app follows it.
    bridge.apps = [const CapturedApp(package: "com.northbank.business", label: "Northbank Business", count: 2)];
    expect(find.text("Northbank · Card payments"), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey("notification-template-app")));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("notification-app-com.northbank.business")));
    await settle(tester);
    expect(find.text("Northbank Business · Card payments"), findsOneWidget);
  });

  testWidgets('a tap on another sample takes the marks along, and one that can\'t be read holds Save back',
      (tester) async {
    phoneScreen(tester, width: 360, height: 3000);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    CapturedNotification first = note("Paid 24.50 RON at COOP. Status: approved", 50);
    CapturedNotification second = note("Paid RON 5.00 at KIOSK 24. Status: approved", 45);
    CapturedNotification declined = note("Paid 99.00 RON at COOP. Status: declined", 44);
    await pumpExternalApp(
      tester,
      NotificationTemplatePage(
        package: app,
        appLabel: "Northbank",
        accounts: [current],
        links: [NotificationLink(accountPk: current.externalAccountPk)],
        samples: [first, second, declined],
      ),
    );
    Future<void> show(CapturedNotification n) async {
      await tester.tap(find.textContaining(n.text));
      await settle(tester);
    }

    await tapWord(tester, first.message, "24.50 RON");
    await pickMode(tester, "Merchant");
    await tapWord(tester, first.message, "COOP");
    await pickMode(tester, "Required");
    await tapWord(tester, first.message, "approved");
    List<String> marked = ["Paid", "24.50 RON", "at", "COOP", ".", "Status", "approved"];
    expect(bold(tester, first.message), marked);
    expect(find.text("Doesn't match the marked words"), findsOneWidget);

    await show(second);
    expect(bold(tester, second.message), ["Paid", "RON 5.00", "at", "KIOSK", "24", ".", "Status", "approved"]);
    expect(find.text("Doesn't match the marked words"), findsOneWidget);
    await show(first);
    expect(bold(tester, first.message), marked);

    // The declined one can't be read, so nothing is marked there and nothing can be saved.
    await show(declined);
    expect(bold(tester, declined.message), isEmpty);
    expect(save(tester).disabled, isTrue);
    await show(first);
    expect(bold(tester, first.message), marked);
    await tester.tap(find.byKey(const ValueKey("notification-template-save")));
    await settle(tester);
    NotificationTemplate stored = (await dbRun(tester, () => loadNotificationTemplates(db))).single.template!;
    expect((stored.parse(second).ok, stored.parse(declined).ok), (true, false));
  });

  for (double textScale in [1.0, 1.5]) {
    testWidgets('the original amount and the balance stay marked when a sample lacks them, at text scale $textScale',
        (tester) async {
      phoneScreen(tester, width: 360, height: 5000);
      FinanceDatabase db = await openTestDatabase(tester);
      ExternalAccount pot = await account(tester, db, name: "Spending pot");
      CapturedNotification full = note("💸 RON116.40 (€21.70) paid. Balance: lei1,840.20", 50, title: "Booknook");
      CapturedNotification plain = note("💸 RON9.00 paid", 45, title: "Kiosk 24");
      CapturedNotification euros = note("💸 RON12.00 paid. Balance: €80.00", 44, title: "Cafe Luna");
      await pumpExternalApp(
        tester,
        NotificationTemplatePage(
          package: app,
          appLabel: "Northbank",
          accounts: [pot],
          links: [NotificationLink(accountPk: pot.externalAccountPk)],
          samples: [full, plain, euros],
        ),
        textScale: textScale,
      );
      await tapWord(tester, full.message, "RON116.40");
      await pickMode(tester, "Original amount");
      expect(find.textContaining("Notifications without it are read too"), findsOneWidget);
      await tapWord(tester, full.message, "€21.70");
      await pickMode(tester, "Balance");
      await tapWord(tester, full.message, "lei1,840.20");
      await pickMode(tester, "Merchant");
      await tapWord(tester, full.message, "Booknook");
      expect(bold(tester, full.message), ["Booknook", "RON116.40", "€21.70", "paid", "lei1,840.20"]);
      expect(
        find.descendant(of: result, matching: find.text("−116.40 RON · 21.70 EUR · Booknook · Balance 1,840.20 RON")),
        findsOneWidget,
      );
      expect(find.text("−9.00 RON · Kiosk 24"), findsOneWidget);
      expect(find.text("−12.00 RON · Cafe Luna · Balance 80.00 EUR (not recorded)"), findsOneWidget);

      // The template keeps both marks while the shown sample has neither, also after a tap on one of its words.
      await tester.tap(find.textContaining(plain.text));
      await settle(tester);
      expect(bold(tester, plain.message), ["Kiosk", "24", "RON9.00", "paid"]);
      expect(find.text("−116.40 RON · 21.70 EUR · Booknook · Balance 1,840.20 RON"), findsOneWidget);
      await pickMode(tester, "Required");
      await tapWord(tester, plain.message, "💸");
      expect(bold(tester, plain.message), ["Kiosk", "24", "💸", "RON9.00", "paid"]);
      expect(find.text("−116.40 RON · 21.70 EUR · Booknook · Balance 1,840.20 RON"), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey("notification-template-save")));
      await settle(tester);
      MarkedNotificationTemplate stored =
          (await dbRun(tester, () => loadNotificationTemplates(db))).single.template! as MarkedNotificationTemplate;
      expect(stored.sample, full.message);
      NotificationParse parse = stored.parse(full);
      expect((parse.originalAmount, parse.balance), (21.70, 1840.20));
      expect(stored.parse(plain).ok, isTrue);
    });
  }

  testWidgets('a stored template reads what it read before when only its name or an account changes', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    // Its filter is no whole word of the sample, so no mark could stand for it.
    const MarkedNotificationTemplate earlier = MarkedNotificationTemplate(
        pattern: r"Paid (?<amount>[\d.]+) RON at (?<merchant>\w+)", contains: ["approv"]);
    await dbRun(
      tester,
      () => saveLinkedTemplate(
        db,
        name: "Card payments",
        package: app,
        appLabel: "Northbank",
        template: earlier,
        links: [NotificationLink(accountPk: current.externalAccountPk)],
        deviceId: "test-device",
        sourceLabel: "Notifications",
      ),
    );
    LinkedTemplate stored = (await dbRun(tester, () => loadNotificationTemplates(db))).single;
    await pumpExternalApp(
      tester,
      NotificationTemplatePage(
        template: stored,
        package: app,
        appLabel: "Northbank",
        accounts: [current],
        samples: [note("Paid 24.50 RON at COOP. Status: approved", 50)],
      ),
    );
    await tester.tap(find.byKey(const ValueKey("notification-template-account-0")));
    await settle(tester);
    await tester.tap(find.text("RON only").last);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("notification-link-save")));
    await settle(tester);
    // A mark without an amount is a change that can't be saved. Taken back, it is none.
    await pickMode(tester, "Merchant");
    await tapWord(tester, "Northbank\nPaid 24.50 RON at COOP. Status: approved", "COOP");
    expect(save(tester).disabled, isTrue);
    await tapWord(tester, "Northbank\nPaid 24.50 RON at COOP. Status: approved", "COOP");
    expect(save(tester).disabled, isFalse);
    await tester.tap(find.byKey(const ValueKey("notification-template-save")));
    await settle(tester);
    LinkedTemplate after = (await dbRun(tester, () => loadNotificationTemplates(db))).single;
    expect(after.template!.toDefinition(), earlier.toDefinition());
    expect(after.links.single.ownCurrencyOnly, isTrue);
  });

  testWidgets('leaving a template with unsaved changes asks first', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    await account(tester, db, wallet: "cash", name: "Savings");
    bridge.kept = [note("Paid 24.50 RON at COOP", 50), note("Paid 5.00 RON at KIOSK", 45)];
    String message = bridge.kept.first.message;
    LinkedTemplate? stored;
    await pumpExternalApp(
        tester,
        Builder(
            builder: (context) => TextButton(
                onPressed: () => openNotificationTemplatePage(context,
                    template: stored,
                    package: app,
                    appLabel: "Northbank",
                    links: [NotificationLink(accountPk: current.externalAccountPk)]),
                child: const Text("open"))));
    Finder page = find.byType(NotificationTemplatePage);
    Finder question = find.text("Discard Changes?");
    Future<void> open() async {
      await tester.tap(find.text("open"));
      await settle(tester);
      expect(page, findsOneWidget);
    }

    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await settle(tester);
    }

    // Makes a change, and checks that Cancel keeps the page and that Discard closes it.
    Future<void> asks(String change, Future<void> Function() make) async {
      await open();
      await make();
      await back();
      expect((question.evaluate().length, page.evaluate().length), (1, 1), reason: change);
      await tester.tap(find.text("Cancel"));
      await settle(tester);
      expect((question.evaluate().length, page.evaluate().length), (0, 1), reason: change);
      await back();
      await tester.tap(find.text("Discard"));
      await settle(tester);
      expect(page, findsNothing, reason: change);
    }

    Future<void> showOther() async {
      await tester.tap(find.textContaining("Paid 5.00 RON at KIOSK"));
      await settle(tester);
    }

    // A new template: nothing to lose at first, nor after a mark that was taken back.
    await open();
    await back();
    expect((question.evaluate().length, page.evaluate().length), (0, 0));
    await open();
    await tapWord(tester, message, "24.50 RON");
    await tapWord(tester, message, "24.50 RON");
    await back();
    expect((question.evaluate().length, page.evaluate().length), (0, 0));
    await asks("a mark of a new template", () => tapWord(tester, message, "24.50 RON"));
    expect(await dbRun(tester, () => loadNotificationTemplates(db)), isEmpty);

    // Save closes the page without a question.
    await open();
    await tapWord(tester, message, "24.50 RON");
    await pickMode(tester, "Merchant");
    await tapWord(tester, message, "COOP");
    await tester.tap(find.byKey(const ValueKey("notification-template-save")));
    await settle(tester);
    expect((question.evaluate().length, page.evaluate().length), (0, 0));

    // A stored one: another sample is only a look, and everything else is a change.
    stored = (await dbRun(tester, () => loadNotificationTemplates(db))).single;
    await open();
    await showOther();
    await back();
    expect((question.evaluate().length, page.evaluate().length), (0, 0));
    await asks("a mark", () async {
      await pickMode(tester, "Required");
      await tapWord(tester, message, "Paid");
    });
    await asks("an account", () async {
      await tester.tap(find.byKey(const ValueKey("notification-template-add-account")));
      await settle(tester);
      await tester.tap(find.text("Cash").last);
      await settle(tester);
      expect(find.text("Cash"), findsOneWidget);
    });
    await asks("the name", () async {
      await tester.tap(find.byKey(const ValueKey("notification-template-name")));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, "Shops");
      await tester.tap(find.text("Save").last);
      await settle(tester);
      expect(find.text("Shops"), findsOneWidget);
    });
    LinkedTemplate after = (await dbRun(tester, () => loadNotificationTemplates(db))).single;
    expect((after.name, after.links.length), (stored.name, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('marks without an amount don\'t go to the notifications of another app', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    CapturedNotification long = note("Card payment at the till of CITY MARKET 24.50 RON", 50);
    CapturedNotification short = CapturedNotification(
        id: "m", package: "com.meridian.app", postTime: DateTime(2026, 12, 3, 19), title: "", text: "Paid 5.00 RON");
    bridge.apps = [const CapturedApp(package: "com.meridian.app", label: "Meridian", count: 1)];
    bridge.kept = [short];
    await pumpExternalApp(
      tester,
      NotificationTemplatePage(
        package: app,
        appLabel: "Northbank",
        accounts: [current],
        links: [NotificationLink(accountPk: current.externalAccountPk)],
        samples: [long],
      ),
    );
    await pickMode(tester, "Merchant");
    await tapWord(tester, long.message, "CITY");
    await tapWord(tester, long.message, "MARKET");
    await tester.tap(find.byKey(const ValueKey("notification-template-app")));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("notification-app-com.meridian.app")));
    await settle(tester);
    await pickMode(tester, "Amount");
    await tapWord(tester, short.message, "5.00 RON");
    expect(tester.takeException(), isNull);
    expect(find.descendant(of: result, matching: find.text("−5.00 RON")), findsOneWidget);
    expect(save(tester).disabled, isFalse);
  });

  testWidgets('the page shows amounts as the account reads them', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount maple = await account(tester, db, name: "Maple card", currency: "cad");
    CapturedNotification sample = note(r"You paid $24.50 at COOP", 50);
    CapturedNotification crowns = note("You paid kr 45.00 at KIOSK", 45);
    await pumpExternalApp(
      tester,
      NotificationTemplatePage(
        package: app,
        appLabel: "Northbank",
        accounts: [maple],
        links: [NotificationLink(accountPk: maple.externalAccountPk)],
        samples: [sample, crowns],
      ),
    );
    await tapWord(tester, sample.message, r"$24.50");
    expect(find.descendant(of: result, matching: find.text("−24.50 CAD")), findsOneWidget);
    expect(find.text("Unclear currency: kr"), findsOneWidget);
    // The sample shows as well when the account can't tell.
    await tester.tap(find.textContaining("KIOSK"));
    await settle(tester);
    expect(find.descendant(of: result, matching: find.text("Unclear currency: kr")), findsOneWidget);
    expect(save(tester).disabled, isTrue);
  });

  testWidgets('the source page names the payments that no account takes', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    late ExternalSource source;
    await dbRun(tester, () async {
      String pk = await saveLinkedTemplate(
        db,
        name: "Card payments",
        package: app,
        appLabel: "Northbank",
        template: const MarkedNotificationTemplate(
            pattern: r"Card (?<number>\d+): (?<amount>[\d.]+) RON at (?<merchant>.+)", contains: ["Card"]),
        links: [NotificationLink(accountPk: current.externalAccountPk, card: "4821")],
        deviceId: "test-device",
        sourceLabel: "Notifications",
      );
      source = (await db.externalAccountsDao.getSources(current.externalAccountPk))
          .firstWhere((s) => s.kind == ExternalSourceKind.notification);
      await notificationFailures.add(pk, note("Card 7730: 9.50 RON at BOOKNOOK", 42));
    });
    await pumpExternalApp(tester, NotificationSourcePage(externalSourcePk: source.externalSourcePk), textScale: 1.3);
    await settle(tester);
    expect(find.text("1 payment without an account"), findsOneWidget);
    expect(find.text("“Card 7730: 9.50 RON at BOOKNOOK”"), findsOneWidget);
    expect(find.byKey(const ValueKey("notification-source-failures")), findsNothing);
    expect(tester.takeException(), isNull);
    // It is among the samples of the template, whose page offers the card.
    await tester.tap(find.byKey(const ValueKey("notification-source-place")));
    await settle(tester);
    expect(find.text("Card in 1 notification · Choose an account"), findsOneWidget);
  });

  testWidgets('another template that takes a sample first is named', (tester) async {
    phoneScreen(tester, width: 360, height: 3000);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    await dbRun(
      tester,
      () => saveLinkedTemplate(
        db,
        name: "Card payments",
        package: app,
        appLabel: "Northbank",
        template: const MarkedNotificationTemplate(
            pattern: r"Card payment (?<amount>[\d.]+) RON at (?<merchant>.+)", contains: ["Card payment"]),
        links: [NotificationLink(accountPk: current.externalAccountPk)],
        deviceId: "test-device",
        sourceLabel: "Notifications",
      ),
    );
    CapturedNotification sample = note("Payment 80.00 RON at HARBOUR ENERGY", 45);
    await pumpExternalApp(
      tester,
      NotificationTemplatePage(
        package: app,
        appLabel: "Northbank",
        accounts: [current],
        templates: await dbRun(tester, () => loadNotificationTemplates(db)),
        links: [NotificationLink(accountPk: current.externalAccountPk)],
        samples: [sample, note("Card payment 12.00 RON at CAFE LUNA", 42), note("Payment 9.00 RON at KIOSK", 41)],
      ),
    );
    await tapWord(tester, sample.message, "80.00 RON");
    await settle(tester);
    expect(find.text("Read by Card payments"), findsOneWidget);
    expect(findAccountText("→ ● Card"), findsOneWidget);
  });

  testWidgets('the list has every template by app, and dragging changes which one is asked first', (tester) async {
    phoneScreen(tester, width: 360, height: 1400);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount current = await account(tester, db, name: "Current");
    ExternalAccount savings = await account(tester, db, wallet: "cash", name: "Savings");
    Future<String> store(String name, String package, String label, List<NotificationLink> links) => dbRun(
          tester,
          () => saveLinkedTemplate(
            db,
            name: name,
            package: package,
            appLabel: label,
            template: MarkedNotificationTemplate(pattern: name),
            links: links,
            deviceId: "test-device",
            sourceLabel: "Notifications",
          ),
        );
    await store("Splitter · You owe", "com.splitter", "Splitter", [
      NotificationLink(accountPk: current.externalAccountPk),
      NotificationLink(accountPk: savings.externalAccountPk),
    ]);
    await store("Splitter · You get back", "com.splitter", "Splitter", const []);
    await store("Paid at", app, "Northbank", [
      NotificationLink(accountPk: current.externalAccountPk, card: "4821"),
      NotificationLink(accountPk: savings.externalAccountPk, card: "Meridian Visa"),
    ]);
    await pumpExternalApp(tester, const NotificationTemplatesPage(), textScale: 1.3);
    await settle(tester);
    expect(find.text("Card ••4821, Cash Meridian Visa"), findsOneWidget);
    expect(find.text("Card, Cash"), findsOneWidget);
    expect(find.text("No accounts"), findsOneWidget);
    expect(find.text("First template wins. Drag to reorder."), findsOneWidget);
    // Apps come by name, and a template's own name leaves the app's out.
    List<double> tops = [
      for (String text in ["Northbank", "Paid at", "Splitter", "You owe", "You get back"])
        tester.getTopLeft(find.text(text)).dy,
    ];
    expect(tops, [...tops]..sort());
    // Only the app with two templates has handles.
    expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(2));
    expect(tester.takeException(), isNull);

    TestGesture drag = await tester.startGesture(tester.getCenter(find.byIcon(Icons.drag_handle_rounded).last));
    await tester.pump(const Duration(milliseconds: 100));
    await drag.moveBy(const Offset(0, -50));
    await tester.pump(const Duration(milliseconds: 100));
    await drag.moveBy(const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 100));
    await drag.up();
    await tester.pumpAndSettle();
    await settle(tester);
    List<LinkedTemplate> stored = await dbRun(tester, () => loadNotificationTemplates(db));
    expect([for (LinkedTemplate t in stored) if (t.package == "com.splitter") t.name],
        ["Splitter · You get back", "Splitter · You owe"]);
    expect(tester.getTopLeft(find.text("You get back")).dy, lessThan(tester.getTopLeft(find.text("You owe")).dy));
  });

  testWidgets('the setup lists the apps seen since it started and asks for access first', (tester) async {
    phoneScreen(tester, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(
      tester,
      () => db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      ),
    );
    bridge.access = false;
    bridge.apps = [
      CapturedApp(package: app, label: "Northbank", count: 2, latestText: "Northbank: Card ••4821: 9.50 RON"),
    ];
    await pumpExternalApp(tester, NotificationSetupPage(account: account));
    await settle(tester);
    expect(bridge.capturing, isTrue);
    expect(find.text("Notification access is off"), findsOneWidget);
    expect(find.text("Allow Access"), findsOneWidget);
    expect(find.text("Northbank"), findsOneWidget);
    expect(find.textContaining("2 notifications"), findsOneWidget);
    expect(find.textContaining("Not listed?"), findsOneWidget);

    bridge.access = true;
    await tester.tap(find.byKey(const ValueKey("notification-setup-app-$app")));
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    expect(find.text("✓ Notification access is on"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the setup explains Allow restricted settings for an opened APK until access is on',
      (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    ScanBridge previous = scanBridge;
    addTearDown(() => scanBridge = previous);
    FakeScanBridge scan = FakeScanBridge()
      ..serviceStatus =
          const ScanServiceStatus(supported: true, sdk: 34, installer: "com.google.android.packageinstaller");
    scanBridge = scan;
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount account = await dbRun(
      tester,
      () => db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      ),
    );
    bridge.access = false;
    await pumpExternalApp(tester, NotificationSetupPage(account: account));
    await settle(tester);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsOneWidget);
    expect(find.byType(RestrictedSettingsPicture), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey("restricted-settings-open-app-info")));
    await tester.tap(find.byKey(const ValueKey("restricted-settings-open-app-info")));
    await tester.pump();
    expect(scan.openedDetails, 1);

    bridge.access = true;
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsNothing);
    expect(find.byType(RestrictedSettingsPicture), findsNothing);

    bridge.access = false;
    scan.serviceStatus = const ScanServiceStatus(supported: true, sdk: 34, installer: "com.android.vending");
    await pumpExternalApp(tester, const SizedBox());
    await pumpExternalApp(tester, NotificationSetupPage(account: account));
    await settle(tester);
    expect(find.byKey(const ValueKey("notification-setup-allow")), findsOneWidget);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the source page shows what it couldn\'t read, and the templates of its account', (tester) async {
    phoneScreen(tester, width: 360, height: 3000);
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalAccount card = await account(tester, db);
    Future<String> store(String name, List<NotificationLink> links) => dbRun(
          tester,
          () => saveLinkedTemplate(
            db,
            name: name,
            package: app,
            appLabel: "Northbank",
            template: const MarkedNotificationTemplate(
                pattern: r"••(?<number>\d+): (?<amount>[\d.]+) RON paid at (?<merchant>.+)", contains: ["paid at"]),
            links: links,
            deviceId: "test-device",
            sourceLabel: "Notifications",
          ),
        );
    String first = await store("Card payments", [NotificationLink(accountPk: card.externalAccountPk, card: "4821")]);
    String second = await store("Refunds", const []);
    ExternalSource source = await dbRun(tester, () async {
      ExternalSource source =
          (await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.notification)).single;
      await notificationFailures.add(source.externalSourcePk, note("Card ••4821 paid at PETRO PLUS 112", 10));
      await notificationFailures.add(source.externalSourcePk, note("Card ••4821 paid at BOOKNOOK", 20));
      return source;
    });
    bridge.kept = [note("Card ••7730: 5.00 RON paid at KIOSK", 5)];
    await pumpExternalApp(
      tester,
      NotificationSourcePage(externalSourcePk: source.externalSourcePk),
      textScale: 1.3,
    );
    await settle(tester);
    expect(find.text("2 notifications couldn't be read"), findsOneWidget);
    expect(find.text("“Card ••4821 paid at BOOKNOOK”"), findsOneWidget);
    expect(find.text("Card payments"), findsOneWidget);
    expect(find.text("••4821 · Any currency"), findsOneWidget);
    expect(find.text("This phone"), findsOneWidget);
    expect(find.textContaining("only when it doesn't know the merchant's category"), findsOneWidget);
    expect(tester.takeException(), isNull);

    // What the account takes from a template changes here. The card of a kept notification is offered.
    Future<List<LinkedTemplate>> stored() => dbRun(tester, () => loadNotificationTemplates(db));
    await tester.tap(find.byKey(ValueKey("notification-source-template-$first-4821")));
    await settle(tester);
    expect(find.text("••7730"), findsOneWidget);
    await tester.tap(find.text("Any card").last);
    await tester.tap(find.text("RON only").last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey("notification-link-save")));
    await settle(tester);
    expect(find.text("Any card · RON only"), findsOneWidget);
    expect((await stored()).firstWhere((t) => t.pk == first).links,
        [NotificationLink(accountPk: card.externalAccountPk, ownCurrencyOnly: true)]);

    // The account takes another template and drops the first one. Its source stays.
    await tester.tap(find.byKey(const ValueKey("notification-source-add-template")));
    await settle(tester);
    expect(find.byKey(ValueKey("notification-template-pick-$first")), findsNothing);
    await tester.tap(find.byKey(ValueKey("notification-template-pick-$second")));
    await settle(tester);
    expect(find.text("Refunds"), findsOneWidget);
    await tester.tap(find.byKey(ValueKey("notification-source-template-$first-")));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey("notification-link-remove")));
    await settle(tester);
    expect(find.text("Card payments"), findsNothing);
    expect({for (LinkedTemplate t in await stored()) t.pk: t.links.length}, {first: 0, second: 1});
    expect(await dbRun(tester, () => db.externalAccountsDao.getSource(source.externalSourcePk)), isNotNull);

    await tester.tap(find.text("Review later"));
    await settle(tester);
    expect(find.textContaining("New payments stay in the shadow account"), findsOneWidget);
    expect(
      (await dbRun(tester, () => db.externalAccountsDao.getAccounts())).single.newRowAction,
      ExternalNewRowAction.review,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the source page explains Allow restricted settings when access was turned off', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    ScanBridge previous = scanBridge;
    addTearDown(() => scanBridge = previous);
    scanBridge = FakeScanBridge()
      ..serviceStatus =
          const ScanServiceStatus(supported: true, sdk: 34, installer: "com.google.android.packageinstaller");
    bridge.access = false;
    FinanceDatabase db = await openTestDatabase(tester);
    ExternalSource source = await dbRun(tester, () async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      ExternalSource created = await db.externalAccountsDao.sourceOfKind(
        account.externalAccountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      ExternalSource updated = created.copyWith(
        deviceId: const Value("test-device"),
        config: jsonEncode({"package": app, "templatePk": "t1", "appLabel": "Northbank"}),
      );
      await db.externalAccountsDao.updateSource(updated);
      return updated;
    });
    await pumpExternalApp(
      tester,
      NotificationSourcePage(externalSourcePk: source.externalSourcePk),
      textScale: 1.3,
    );
    await settle(tester);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsOneWidget);
    Rect picture = tester.getRect(find.byType(RestrictedSettingsPicture));
    expect(picture.left, greaterThanOrEqualTo(16));
    expect(picture.right, lessThanOrEqualTo(344));

    bridge.access = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.byKey(const ValueKey("notification-source-access-off")), findsNothing);
    expect(find.byKey(const ValueKey("restricted-settings-title")), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the source page lists earlier notifications its template reads and keeps them', (tester) async {
    phoneScreen(tester, width: 360, height: 2600);
    FinanceDatabase db = await openTestDatabase(tester);
    const String text = "Card ••4821: 9.50 RON paid at CAFE LUNA";
    late ExternalSource source;
    late String accountPk;
    await dbRun(tester, () async {
      ExternalAccount account = await db.externalAccountsDao.createAccount(
        walletPk: "card",
        currency: "ron",
        name: "Northbank card",
        kind: ExternalAccountKind.card,
        matchFrom: DateTime(2026, 10, 1),
      );
      accountPk = account.externalAccountPk;
      List<NotificationToken> tokens = notificationTokens("Northbank\n$text");
      int at(String t) => tokens.indexWhere((x) => x.text == t);
      String templatePk = await db.externalAccountsDao.saveNotificationTemplate(
        name: "Northbank card payments",
        appPackage: app,
        definition: buildMarkedTemplate(
          "Northbank\n$text",
          NotificationMarks(
            amount: at("9.50 RON"),
            merchant: (at("CAFE"), at("LUNA")),
            card: (at("4821"), at("4821")),
          ),
        ).toDefinition(),
      );
      source = await db.externalAccountsDao.sourceOfKind(
        accountPk,
        ExternalSourceKind.notification,
        label: "Notifications",
      );
      await db.externalAccountsDao.updateSource(source.copyWith(
        deviceId: const Value("test-device"),
        config: jsonEncode({"package": app, "templatePk": templatePk, "appLabel": "Northbank"}),
      ));
    });
    bridge.kept = [
      note(text, 5),
      note("Card ••4821: 23.40 RON paid at ZIPRIDE TRIP", 15),
      note("Your login code is 448251", 25),
    ];
    await pumpExternalApp(
      tester,
      NotificationSourcePage(externalSourcePk: source.externalSourcePk),
      textScale: 1.3,
    );
    await settle(tester);
    expect(find.text("Earlier Notifications"), findsOneWidget);
    expect(find.text("CAFE LUNA"), findsOneWidget);
    expect(find.text("ZIPRIDE TRIP"), findsOneWidget);
    expect(find.text("\u22129.50 RON"), findsOneWidget);
    expect(find.text("login"), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey("notification-earlier-add-all")));
    for (int i = 0; i < 20 && find.text("Earlier Notifications").evaluate().isNotEmpty; i++) {
      await settle(tester);
    }
    expect(find.text("Earlier Notifications"), findsNothing);
    List<ExternalTransaction> rows = await dbRun(
      tester,
      () => (db.select(db.externalTransactions)..where((x) => x.externalAccountFk.equals(accountPk))).get(),
    );
    expect(rows.map((x) => x.amount), unorderedEquals([-9.50, -23.40]));
    // The snackbar that confirms it comes and goes.
    expect(find.text("Kept 2 rows under Unmatched"), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });
}
