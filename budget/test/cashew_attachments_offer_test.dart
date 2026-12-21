import 'dart:typed_data';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/struct/cashewAttachments.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/cashewAttachmentsAccess.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

// The first 100 bytes of a SQLite file whose user_version is `version`.
Uint8List sqliteHeader(int version) {
  Uint8List bytes = Uint8List(100);
  bytes.setAll(0, "SQLite format 3\u0000".codeUnits);
  ByteData.sublistView(bytes, 60, 64).setUint32(0, version);
  return bytes;
}

// Notes in the form Cashew writes, with the link of an attachment it uploaded to Drive.
String attachmentNote(String id) =>
    "Lunch\nhttps://drive.google.com/file/d/$id/view?usp=drivesdk";

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('import files', () {
    test('a Cashew file is recognized by its schema version', () {
      expect(isCashewDatabaseFile(sqliteHeader(49)), isTrue);
      expect(isCashewDatabaseFile(sqliteHeader(1)), isTrue);
      expect(isCashewDatabaseFile(sqliteHeader(schemaVersionGlobal)), isFalse);
      expect(isCashewDatabaseFile(sqliteHeader(1000)), isFalse);
      expect(isCashewDatabaseFile(Uint8List(10)), isFalse);
    });

    test('a restored backup keeps this device\'s pending offer', () {
      Map<String, dynamic> restored = settingsAfterRestore(
        {cashewAttachmentsOfferSetting: true},
        {cashewAttachmentsOfferSetting: false, "theme": "dark"},
      );
      expect(restored[cashewAttachmentsOfferSetting], isTrue);
      expect(restored["theme"], "dark");
      expect(deviceSettingsKeys, contains(cashewAttachmentsOfferSetting));
    });
  });

  group('the offer', () {
    late FinanceDatabase db;

    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      global.sharedPreferences = await SharedPreferences.getInstance();
      await EasyLocalization.ensureInitialized();
      await loadAppFonts();
    });

    setUp(() async {
      await loadTestSettings({cashewAttachmentsOfferSetting: true});
      db = FinanceDatabase(NativeDatabase.memory());
      global.database = db;
    });

    tearDown(() async {
      await db.close();
    });

    Future<void> insertNote(String pk, String note) async {
      await db.into(db.transactions).insert(TransactionsCompanion.insert(
            transactionPk: Value(pk),
            name: pk,
            amount: -10,
            note: note,
            categoryFk: "1",
            dateCreated: Value(DateTime(2026, 12, 1)),
          ));
    }

    Future<void> settle(WidgetTester tester) async {
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // Shows an empty page with Cashcaval's English strings on a 360 dp wide phone, and returns its
    // context.
    Future<BuildContext> pumpPage(WidgetTester tester,
        {double textScale = 1}) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late BuildContext pageContext;
      await tester.pumpWidget(EasyLocalization(
        supportedLocales: [Locale("en")],
        startLocale: Locale("en"),
        fallbackLocale: Locale("en"),
        saveLocale: false,
        path: "unused",
        assetLoader: const EnglishTranslations(),
        child: Builder(
          builder: (context) => MaterialApp(
            theme: getLightTheme(),
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: Builder(builder: (context) {
              pageContext = context;
              return Scaffold();
            }),
          ),
        ),
      ));
      await settle(tester);
      return pageContext;
    }

    // Runs the startup check with Google's file picker available, and returns whether it showed the
    // offer. Give Access adds to `granted`.
    Future<bool> runCheck(WidgetTester tester, BuildContext context,
        {bool canPick = true, List<String>? granted}) async {
      Future<bool> shown = openCashewAttachmentsOfferCheck(
        context,
        canPick: canPick,
        grantAccess: (context) async => granted?.add("granted"),
      );
      await settle(tester);
      return await shown;
    }

    String offerText(int files) => "cashew-attachments-offer-description"
        .tr(args: [files.toString()]);

    testWidgets('shows after a Cashew import and Give Access runs the flow',
        (tester) async {
      await tester.runAsync(() async {
        await insertNote("a", attachmentNote("1AbCdEfGhIjKlMnOp"));
        await insertNote("b", attachmentNote("2AbCdEfGhIjKlMnOp"));
        await insertNote("c", attachmentNote("1AbCdEfGhIjKlMnOp"));
        await insertNote("d", "No attachment");
      });
      BuildContext context = await pumpPage(tester);
      List<String> granted = [];
      expect(await runCheck(tester, context, granted: granted), isTrue);
      expect(find.text("Cashew attachments"), findsOneWidget);
      expect(find.text(offerText(2)), findsOneWidget);
      expect(appStateSettings[cashewAttachmentsOfferSetting], isFalse);
      await tester.tap(find.text("Give Access"));
      await settle(tester);
      expect(find.text(offerText(2)), findsNothing);
      expect(granted, ["granted"]);
    });

    testWidgets('Not Now closes the offer without the flow', (tester) async {
      await tester.runAsync(
          () => insertNote("a", attachmentNote("1AbCdEfGhIjKlMnOp")));
      BuildContext context = await pumpPage(tester);
      List<String> granted = [];
      expect(await runCheck(tester, context, granted: granted), isTrue);
      await tester.tap(find.text("Not Now"));
      await settle(tester);
      expect(find.text(offerText(1)), findsNothing);
      expect(granted, isEmpty);
      expect(appStateSettings[cashewAttachmentsOfferSetting], isFalse);
    });

    testWidgets('shows nothing without a Cashew import', (tester) async {
      await tester.runAsync(
          () => insertNote("a", attachmentNote("1AbCdEfGhIjKlMnOp")));
      appStateSettings[cashewAttachmentsOfferSetting] = false;
      BuildContext context = await pumpPage(tester);
      expect(await runCheck(tester, context), isFalse);
      expect(find.text("Cashew attachments"), findsNothing);
    });

    testWidgets('clears the offer when no note links Drive', (tester) async {
      await tester.runAsync(() => insertNote("a", "No attachment"));
      BuildContext context = await pumpPage(tester);
      expect(await runCheck(tester, context), isFalse);
      expect(find.text("Cashew attachments"), findsNothing);
      expect(appStateSettings[cashewAttachmentsOfferSetting], isFalse);
    });

    testWidgets('clears the offer where Google\'s file picker does not run',
        (tester) async {
      await tester.runAsync(
          () => insertNote("a", attachmentNote("1AbCdEfGhIjKlMnOp")));
      BuildContext context = await pumpPage(tester);
      expect(await runCheck(tester, context, canPick: false), isFalse);
      expect(find.text("Cashew attachments"), findsNothing);
      expect(appStateSettings[cashewAttachmentsOfferSetting], isFalse);
    });

    for (double textScale in [1.0, 1.3]) {
      testWidgets('fits a 360 dp screen at text scale $textScale',
          (tester) async {
        await tester.runAsync(() async {
          for (int i = 0; i < 12; i++) {
            await insertNote("t$i", attachmentNote("${i}AbCdEfGhIjKlMnOp"));
          }
        });
        BuildContext context = await pumpPage(tester, textScale: textScale);
        expect(await runCheck(tester, context), isTrue);
        expect(tester.takeException(), isNull);
        for (String text in [offerText(12), "Give Access", "Not Now"]) {
          Rect rect = tester.getRect(find.text(text));
          expect(rect.left, greaterThanOrEqualTo(0), reason: text);
          expect(rect.right, lessThanOrEqualTo(360), reason: text);
          expect(rect.bottom, lessThanOrEqualTo(800), reason: text);
        }
      });
    }
  });
}
