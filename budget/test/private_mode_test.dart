import 'dart:convert';
import 'dart:io';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart' as global;
import 'package:budget/struct/homeScreenWidgets.dart';
import 'package:budget/struct/initializeBiometrics.dart';
import 'package:budget/struct/privateMode.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/privateModeSheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/widget_harness.dart';

TransactionWallet _wallet(String pk, String currency) => TransactionWallet(
      walletPk: pk,
      name: pk,
      dateCreated: DateTime(2026),
      order: 0,
      currency: currency,
      decimals: 2,
      archived: false,
    );

final AllWallets wallets = () {
  List<TransactionWallet> list = [_wallet("main", "eur"), _wallet("lei", "ron"), _wallet("points", "pts")];
  return AllWallets(list: list, indexedByPk: {for (TransactionWallet w in list) w.walletPk: w});
}();

const PrivateMode all = PrivateMode(hides: HiddenAmounts.all);
const PrivateMode large = PrivateMode(hides: HiddenAmounts.large, limit: 100, limitCurrency: "eur");

String money(double amount, [String? currency]) => convertToMoney(wallets, amount, currencyKey: currency, decimals: 2);

void main() {
  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    global.sharedPreferences = await SharedPreferences.getInstance();
    await loadCurrencyJSON();
    await loadTestSettings({
      "selectedWalletPk": "main",
      // One euro is five lei. The points have no rate.
      "cachedCurrencyExchange": {"usd": 1.0, "eur": 0.8, "ron": 4.0},
    });
    privateMode.value = const PrivateMode();
  });
  tearDown(() => privateMode.value = const PrivateMode());

  group("what is hidden", () {
    test("nothing while the mode is off", () {
      expect(money(-780), "-€780");
      expect(hasHiddenAmount(money(1234.56)), isFalse);
    });

    test("every amount, 0 included, with its sign and currency", () {
      privateMode.value = all;
      expect(money(1234.56), "€$hiddenAmount");
      expect(money(-0.5), "-€$hiddenAmount");
      expect(money(0), "€$hiddenAmount");
      expect(money(12, "ron"), "lei$hiddenAmount");
      expect(convertToMoney(wallets, 5, addCurrencyName: true, currencyKey: "eur"), "€$hiddenAmount EUR");
      expect(signedMoneyText(wallets, -12, currency: "eur"), "−€$hiddenAmount");
      expect(signedMoneyText(wallets, 12, currency: "eur", showCurrency: false), "+$hiddenAmount");
    });

    test("the text is the same for every amount", () {
      privateMode.value = all;
      expect({for (double amount in [1, 45.9, 1e9, double.infinity]) money(amount)}, hasLength(1));
    });

    test("the currency's code stands where Number Format puts it", () {
      appStateSettings["numberFormatCurrencyCode"] = true;
      privateMode.value = all;
      expect(money(780, "ron"), "RON\u00A0$hiddenAmount");
    });

    test("only amounts above the limit, each in its own currency", () {
      privateMode.value = large;
      expect(money(-62.40), "-€62.40");
      expect(money(100), "€100", reason: "equal to the limit");
      expect(money(-780), "-€$hiddenAmount");
      expect(money(450, "ron"), "lei450", reason: "€90");
      expect(money(500, "ron"), "lei500", reason: "€100");
      expect(money(-600, "ron"), "-lei$hiddenAmount", reason: "€120");
      expect(money(62.40 + 45), "€$hiddenAmount", reason: "a total is judged by itself");
    });

    test("an amount whose rate or currency isn't known", () {
      privateMode.value = large;
      expect(hidesAmount(wallets, 3, currency: "pts"), isTrue);
      expect(hasHiddenAmount(signedMoneyText(wallets, 3, currency: null)), isTrue);
      expect(hidesAmount(AllWallets(list: const [], indexedByPk: const {}), 3), isTrue, reason: "before accounts load");
    });

    test("a number that counts up goes by its end", () {
      privateMode.value = large;
      expect(hasHiddenAmount(convertToMoney(wallets, 40, finalNumber: 780)), isTrue);
      expect(convertToMoney(wallets, 40, finalNumber: 90), "€40");
    });

    test("not with the unhidden accounts, and rates never", () {
      privateMode.value = all;
      expect(convertToMoney(wallets.unhidden, 780), "€780");
      expect(formatRate(wallets, 4.97), "4.9700");
    });

    test("no label of an axis that reaches a hidden amount", () {
      privateMode.value = large;
      expect(hidesAmount(wallets, 400), isTrue);
      expect(hidesAmount(wallets, 80), isFalse);
    });
  });

  group("the limit", () {
    test("is a simple number", () {
      expect(
        [for (double v in [86, 74.8, 435, 15600, 950, 0.68]) roundToSimpleAmount(v)],
        [100, 100, 500, 20000, 1000, 0.5].map((v) => closeTo(v, 1e-9)),
      );
      expect(roundToSimpleAmount(100), 100);
      expect(roundToSimpleAmount(1000), 1000);
    });

    test("starts at about 100 USD in the primary currency, and follows it", () {
      privateMode.value = const PrivateMode(hides: HiddenAmounts.large);
      expect(privateModeLimit(wallets), (100, "eur"));
      appStateSettings["selectedWalletPk"] = "lei";
      expect(privateModeLimit(wallets), (500, "ron"));
      appStateSettings["selectedWalletPk"] = "points";
      expect(privateModeLimit(wallets), (100, "pts"), reason: "no rate");
    });

    test("keeps its currency once the user has set it", () {
      privateMode.value = large;
      appStateSettings["selectedWalletPk"] = "lei";
      expect(privateModeLimit(wallets), (100, "eur"));
      expect(money(450), "lei450");
      expect(hasHiddenAmount(money(600)), isTrue);
    });
  });

  test("only a change that shows more needs the screen lock", () {
    bool more(PrivateMode from, PrivateMode to) {
      privateMode.value = from;
      return showsMoreAmounts(from, to, wallets);
    }

    const PrivateMode off = PrivateMode(limit: 100, limitCurrency: "eur");
    expect(more(off, all), isFalse);
    expect(more(off, large), isFalse);
    expect(more(all, off), isTrue);
    expect(more(all, large), isTrue);
    expect(more(large, all), isFalse);
    expect(more(large, off), isTrue);
    expect(more(large, large.copyWith(limit: 50)), isFalse);
    expect(more(large, large.copyWith(limit: 200)), isTrue);
    expect(more(large, large.copyWith(limit: 400, limitCurrency: "ron")), isFalse, reason: "€80");
    expect(more(large, large.copyWith(limit: 600, limitCurrency: "ron")), isTrue, reason: "€120");
  });

  group("what is stored", () {
    test("the mode is still on after a restart", () async {
      await setPrivateMode(large);
      privateMode.value = const PrivateMode();
      loadPrivateMode();
      expect(privateMode.value, large);
    });

    test("beside the settings, so that no backup or sync file has it", () async {
      await updateSettings("theme", "dark", updateGlobalState: false);
      await setPrivateMode(large);
      expect(jsonEncode(settingsForDatabase(appStateSettings)), isNot(contains("rivateMode")));
      expect(global.sharedPreferences.getString("userSettings"), isNot(contains("rivateMode")));
    });

    test("a value that can't be read counts as off", () {
      for (String? stored in [null, "", "[]", "{\"hides\": \"some\"}", "{\"hides\": 3}"]) {
        expect(PrivateMode.fromJson(stored).isOn, isFalse, reason: "$stored");
      }
      expect(PrivateMode.fromJson('{"hides":"large","limit":5}').limit, isNull, reason: "a limit without a currency");
    });
  });

  test("home screen widgets get hidden amounts, and change with the mode", () {
    TotalWithCount total = TotalWithCount(total: 780, count: 3);
    String before = homeScreenWidgetSettingsSignature();
    expect(netTotalWidgetData(wallets, total, periodLabel: "")["netWorthAmount"], "€780");
    privateMode.value = all;
    expect(homeScreenWidgetSettingsSignature(), isNot(before));
    expect(netTotalWidgetData(wallets, total, periodLabel: "")["netWorthAmount"], "€$hiddenAmount");
  });

  test("the widgets on Android read the same marks", () {
    String kotlin = File("android/app/src/main/kotlin/me/cvjd/cashcaval/WidgetFog.kt").readAsStringSync();
    expect(kotlin, contains(r'const val MARK = "\u2063"'));
    expect(hiddenAmount, "\u2063•••\u2063");
  });

  test("every amount in the layouts of the widgets has a place for its fog", () {
    RegExp amount = RegExp(r'@\+id/((?:net_worth|expense|income|account_\d|budget)_amount|budget_suffix|budget_per_day)"');
    int found = 0;
    for (File f in Directory("android/app/src/main/res/layout").listSync().whereType<File>()) {
      String layout = f.readAsStringSync();
      for (Match m in amount.allMatches(layout)) {
        found++;
        expect(layout, contains('@+id/${m[1]}_fog"'), reason: f.path);
        expect(layout, contains('@+id/${m[1]}_fog_image"'), reason: f.path);
      }
    }
    expect(found, 20);
  });

  group("the screen lock of the device", () {
    const MethodChannel channel = MethodChannel("plugins.flutter.io/local_auth");
    List<String> calls = [];

    void device({required bool hasLock, bool confirms = false}) {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          "isDeviceSupported" => hasLock,
          // A phone with a fingerprint sensor, whether or not it has a lock.
          "deviceSupportsBiometrics" => true,
          "getAvailableBiometrics" => <String>[],
          "authenticate" => confirms,
          _ => true,
        };
      });
    }

    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    test("isn't asked for when there is none, also with a fingerprint sensor", () async {
      device(hasLock: false);
      expect(await confirmScreenLock(), isTrue);
      expect(calls, isNot(contains("authenticate")));
    });

    for (bool confirms in [true, false]) {
      test(confirms ? "counts when the user confirms it" : "doesn't count when the user cancels it", () async {
        device(hasLock: true, confirms: confirms);
        expect(await confirmScreenLock(), confirms);
        expect(calls, contains("authenticate"));
      });
    }
  });

  group("the code", () {
    Iterable<File> sources() => Directory("lib")
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith(".dart"));
    String name(File f) => f.path.replaceAll("\\", "/");

    // A text that is compared, stored, copied or sent needs the real amount. So do samples and what the user types. A new
    // place goes on this list once somebody has checked that its text doesn't show a hidden amount.
    test("asks for real amounts only where it was decided", () {
      Map<String, int> found = {
        for (File f in sources())
          if (RegExp(r"\.unhidden\b").allMatches(f.readAsStringSync()).length case int n when n > 0) name(f): n,
      };
      expect(found.keys.toSet(), {
        "lib/functions.dart",
        "lib/pages/addBudgetPage.dart",
        "lib/pages/addObjectivePage.dart",
        "lib/pages/addTransactionPage.dart",
        "lib/pages/addWalletPage.dart",
        "lib/pages/billSplitter.dart",
        "lib/pages/settingsPage.dart",
        "lib/struct/external/notificationRuntime.dart",
        "lib/widgets/amountUnlock.dart",
        "lib/widgets/categoryLimits.dart",
        "lib/widgets/paymentRateSheet.dart",
        "lib/widgets/privateModeSheet.dart",
        "lib/widgets/selectAmount.dart",
        "lib/widgets/selectedTransactionsAppBar.dart",
        "lib/widgets/themeStyleSettings.dart",
        "lib/widgets/transactionExchangeRate.dart",
        "lib/widgets/util/appLinks.dart",
      });
    });

    test("never copies or shares a text that can have a hidden amount", () {
      for (File f in sources()) {
        String source = f.readAsStringSync();
        for (Match call in RegExp(r"(?:copyToClipboard|shareToClipboard)\(").allMatches(source)) {
          String argument = source.substring(call.end, (call.end + 160).clamp(0, source.length));
          expect(
            argument.trimLeft(),
            isNot(matches(RegExp(r"^(?:convertToMoney|signedMoneyText|externalAmountText|balanceMoney)\("))),
            reason: "${name(f)}: use copyAmount",
          );
        }
      }
    });

    test("doesn't format amounts for exports, prompts or sync with the text for the screen", () {
      for (File f in sources()) {
        if (!RegExp(r"^lib/struct/.*(?:[eE]xport|[pP]rompt|sync|reconcileConversation|receiptScan)").hasMatch(name(f))) continue;
        expect(f.readAsStringSync(), isNot(contains("convertToMoney(")), reason: name(f));
      }
    });
  });
}
