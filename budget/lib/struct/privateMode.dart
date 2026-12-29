import 'dart:convert';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:flutter/foundation.dart';

// Private mode hides the amounts on the screen (docs/features/private-mode.md). `convertToMoney` asks
// `hidesAmount` for each amount and returns `hiddenAmount` in place of its digits, which TextFont draws as fog.

/// Which amounts private mode hides. Stored by name.
enum HiddenAmounts { none, all, large }

/// The private mode of this device.
@immutable
class PrivateMode {
  const PrivateMode({this.hides = HiddenAmounts.none, this.limit, this.limitCurrency});

  final HiddenAmounts hides;

  /// The largest amount that shows while large ones are hidden, and its currency. Null until the user sets a limit:
  /// `privateModeLimit` then gives the limit to start with.
  final double? limit;
  final String? limitCurrency;

  bool get isOn => hides != HiddenAmounts.none;

  PrivateMode copyWith({HiddenAmounts? hides, double? limit, String? limitCurrency}) => PrivateMode(
        hides: hides ?? this.hides,
        limit: limit ?? this.limit,
        limitCurrency: limitCurrency ?? this.limitCurrency,
      );

  Map<String, Object?> toJson() => {"hides": hides.name, "limit": limit, "limitCurrency": limitCurrency};

  /// Reads a stored value. Anything that it can't read counts as off.
  static PrivateMode fromJson(String? stored) {
    try {
      Map<String, dynamic> json = jsonDecode(stored ?? "{}");
      double? limit = (json["limit"] as num?)?.toDouble();
      String? currency = json["limitCurrency"] as String?;
      bool hasLimit = limit != null && currency != null;
      return PrivateMode(
        hides: HiddenAmounts.values.asNameMap()[json["hides"]] ?? HiddenAmounts.none,
        limit: hasLimit ? limit : null,
        limitCurrency: hasLimit ? currency : null,
      );
    } catch (e) {
      print("The stored private mode can't be read: $e");
      return const PrivateMode();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is PrivateMode && other.hides == hides && other.limit == limit && other.limitCurrency == limitCurrency;

  @override
  int get hashCode => Object.hash(hides, limit, limitCurrency);
}

/// The key of private mode in SharedPreferences. It stands beside the settings, so it never reaches a backup or the
/// sync file, and restoring a backup leaves it alone.
const String privateModePreference = "privateMode";

/// The private mode in effect. Only `setPrivateMode` and `loadPrivateMode` change it.
final ValueNotifier<PrivateMode> privateMode = ValueNotifier(const PrivateMode());

/// Reads the stored private mode. Runs before the first frame.
void loadPrivateMode() {
  privateMode.value = PrivateMode.fromJson(sharedPreferences.getString(privateModePreference));
}

/// Turns private mode on or off, or changes its limit, and stores that on this device.
Future<void> setPrivateMode(PrivateMode mode) async {
  privateMode.value = mode;
  await sharedPreferences.setString(privateModePreference, jsonEncode(mode.toJson()));
}

/// The amount in US dollars that the first limit is worth.
const double privateModeStartLimitUsd = 100;

/// Rounds to the nearest 1, 2 or 5 followed by zeros: 86 to 100, 435 to 500 and 15,600 to 20,000.
double roundToSimpleAmount(double value) {
  if (value <= 0 || !value.isFinite) return value;
  double power = pow(10, (log(value) / ln10 + 1e-9).floor()).toDouble();
  double lead = value / power;
  return power *
      (lead < sqrt(2)
          ? 1
          : lead < sqrt(10)
              ? 2
              : lead < sqrt(50)
                  ? 5
                  : 10);
}

/// Returns today's rate from one currency to another, or null when either has none.
double? _knownRatio(String from, String to) {
  if (from == to) return 1;
  return hasCurrencyExchangeRate(from) && hasCurrencyExchangeRate(to) ? todaysRatio(from, to) : null;
}

/// Returns the limit and its currency. Until the user sets one, it is about 100 USD in the primary currency. The
/// currency is null while the accounts aren't loaded.
(double, String?) privateModeLimit(AllWallets wallets) {
  PrivateMode mode = privateMode.value;
  if (mode.limit != null) return (mode.limit!, mode.limitCurrency);
  String? primary = primaryCurrency(wallets);
  double? ratio = primary == null ? null : _knownRatio("usd", primary);
  return (roundToSimpleAmount(privateModeStartLimitUsd * (ratio ?? 1)), primary);
}

/// Returns whether private mode hides an amount in `currency`, the primary one when that is null. While large amounts
/// are hidden, it compares the amount at today's rate, and hides one whose currency or rate isn't known.
bool hidesAmount(AllWallets wallets, double amount, {String? currency, bool currencyKnown = true}) {
  if (wallets.showsHidden) return false;
  switch (privateMode.value.hides) {
    case HiddenAmounts.none:
      return false;
    case HiddenAmounts.all:
      return true;
    case HiddenAmounts.large:
      var (double limit, String? limitCurrency) = privateModeLimit(wallets);
      String? own = currency?.toLowerCase() ?? primaryCurrency(wallets);
      if (!currencyKnown || own == null || limitCurrency == null) return true;
      double? ratio = _knownRatio(own, limitCurrency);
      // The margin keeps an amount that is equal to the limit after its conversion.
      return ratio == null || amount.abs() * ratio > limit * (1 + 1e-9);
  }
}

/// Marks both ends of a hidden amount in a text. It is an invisible character.
const String hiddenAmountMark = "\u2063";

/// Stands for the digits of a hidden amount. Text that isn't drawn as fog shows the dots.
const String hiddenAmount = "$hiddenAmountMark•••$hiddenAmountMark";

/// Whether a text has a hidden amount in it.
bool hasHiddenAmount(String text) => text.contains(hiddenAmountMark);
