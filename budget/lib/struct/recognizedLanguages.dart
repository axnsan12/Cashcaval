import 'package:budget/database/tables.dart' show AllWallets, TransactionWallet;
import 'package:budget/struct/dateWords.dart';
import 'package:budget/struct/external/scan/scanFields.dart' show scanKnownCurrencies;
import 'package:budget/struct/settings.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

// The languages that app scans and statements read dates in (docs/features/external-accounts.md §5.4). It is one
// setting for the whole app. It is null until the user picks languages, and Cashcaval then guesses them.

const String recognizedLanguagesKey = "recognizedLanguages";

// Changes with the setting, so that every row that shows it reads it again.
final ValueNotifier<int> recognizedLanguagesChanges = ValueNotifier(0);

// Returns the languages that the user picked, or the guessed ones.
List<String> recognizedLanguages(BuildContext context) {
  Object? chosen = appStateSettings[recognizedLanguagesKey];
  List<String> known = chosen is List ? DateWords.of(chosen.whereType<String>()).languages : const [];
  return known.isEmpty ? _guessedLanguages(context) : known;
}

// Guesses the languages from those of the app and the phone, the phone's countries, and the currencies of the
// accounts. A phone set to "English (United Kingdom)" says nothing about a bank in Romania, but an account in
// lei does.
List<String> _guessedLanguages(BuildContext context) => defaultDateLanguages(
      EasyLocalization.of(context)?.locale.toString(),
      phoneLocales: [for (Locale l in WidgetsBinding.instance.platformDispatcher.locales) l.toString()],
      currencies: [
        for (TransactionWallet account in Provider.of<AllWallets?>(context, listen: false)?.list ?? const [])
          if (scanKnownCurrencies.contains(account.currency?.toLowerCase())) account.currency!.toLowerCase(),
      ],
    );

// Stores the languages. No languages and the guessed ones are stored as null, which goes on guessing.
Future<void> saveRecognizedLanguages(BuildContext context, List<String> languages) async {
  bool isGuess = languages.isEmpty || setEquals(languages.toSet(), _guessedLanguages(context).toSet());
  await updateSettings(recognizedLanguagesKey, isGuess ? null : languages, updateGlobalState: false);
  recognizedLanguagesChanges.value++;
}
