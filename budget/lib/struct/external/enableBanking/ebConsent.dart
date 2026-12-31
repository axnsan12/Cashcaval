import 'dart:convert';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebApp.dart';
import 'package:budget/struct/external/enableBanking/ebFetch.dart';
import 'package:budget/struct/external/enableBanking/ebSources.dart';
import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The bank login and the accounts it returns (docs/features/external-accounts.md §5.4, EA-13 and
// EA-14). Cashcaval asks Enable Banking for an authorization link with a random state, opens it in a
// browser tab, and keeps the state on the device. The bank returns the user through the App Link
// with a code and that state; Cashcaval then creates the session and links its accounts to external
// accounts, each through a bank source that this device fetches.

const String ebPendingConsentKey = "ebPendingConsent";

// The longest access Cashcaval asks for, and the margin it leaves below the bank's own limit.
const Duration ebMaximumConsent = Duration(days: 180);

// How long a renewal waits for the bank list before it goes on without the bank's limit.
const Duration ebBankLookupTimeout = Duration(seconds: 15);

// A login in progress, kept until the bank sends the user back.
class EbPendingConsent {
  const EbPendingConsent({
    required this.state,
    required this.aspsp,
    required this.validUntil,
    required this.startedAt,
    this.accountPk,
  });

  final String state;
  final EbAspsp aspsp;
  final DateTime validUntil;
  final DateTime startedAt;
  // The external account the user started from.
  final String? accountPk;

  Map<String, Object?> toJson() => {
        "state": state,
        "aspspName": aspsp.name,
        "aspspCountry": aspsp.country,
        "requiredPsuHeaders": aspsp.requiredPsuHeaders,
        if (aspsp.maximumConsentValidity != null)
          "maximumConsentSeconds": aspsp.maximumConsentValidity!.inSeconds,
        "validUntil": validUntil.toUtc().toIso8601String(),
        "startedAt": startedAt.toUtc().toIso8601String(),
        if (accountPk != null) "accountPk": accountPk,
      };

  static EbPendingConsent? fromJson(Object? json) {
    if (json is! Map) return null;
    DateTime? validUntil = DateTime.tryParse(json["validUntil"]?.toString() ?? "");
    DateTime? startedAt = DateTime.tryParse(json["startedAt"]?.toString() ?? "");
    if (json["state"] == null || validUntil == null || startedAt == null) return null;
    Object? maximum = json["maximumConsentSeconds"];
    return EbPendingConsent(
      state: json["state"].toString(),
      aspsp: EbAspsp(
        name: json["aspspName"]?.toString() ?? "",
        country: json["aspspCountry"]?.toString() ?? "",
        requiredPsuHeaders: [
          for (Object? h in (json["requiredPsuHeaders"] as List? ?? const [])) h.toString(),
        ],
        maximumConsentValidity: maximum is num ? Duration(seconds: maximum.toInt()) : null,
      ),
      validUntil: validUntil.toLocal(),
      startedAt: startedAt.toLocal(),
      accountPk: json["accountPk"]?.toString(),
    );
  }
}

EbPendingConsent? loadPendingConsent(SharedPreferences prefs) {
  try {
    return EbPendingConsent.fromJson(jsonDecode(prefs.getString(ebPendingConsentKey) ?? "null"));
  } catch (_) {
    return null;
  }
}

Future<void> clearPendingConsent(SharedPreferences prefs) => prefs.remove(ebPendingConsentKey);

String _randomState() {
  Random random = Random.secure();
  return [for (int i = 0; i < 24; i++) random.nextInt(256).toRadixString(16).padLeft(2, "0")].join();
}

// Returns the end of the access Cashcaval asks `aspsp` for: the bank's limit, at most 180 days, less a
// day so a clock that runs ahead doesn't pass it.
DateTime consentValidUntil(EbAspsp aspsp, DateTime now) {
  Duration limit = aspsp.maximumConsentValidity ?? ebMaximumConsent;
  if (limit > ebMaximumConsent) limit = ebMaximumConsent;
  return now.add(limit).subtract(const Duration(days: 1));
}

// Returns `aspsp` as Enable Banking lists it now. A source's config holds the bank's name and country, but
// not the longest access that it allows. Returns `aspsp` itself when the list lacks the bank or doesn't
// load.
Future<EbAspsp> listedAspsp(EnableBankingClient client, EbAspsp aspsp) async {
  try {
    List<EbAspsp> banks = await client.aspsps(country: aspsp.country).timeout(ebBankLookupTimeout);
    return banks
            .where((b) => b.name == aspsp.name && b.country == aspsp.country)
            .firstOrNull ??
        aspsp;
  } catch (_) {
    return aspsp;
  }
}

// Starts a login at `aspsp` and returns the link to open. The state stays in `prefs` until the bank
// sends the user back.
Future<Uri> startBankConsent(
  EnableBankingClient client,
  EbAspsp aspsp, {
  required SharedPreferences prefs,
  String? accountPk,
  String language = "en",
  DateTime? now,
}) async {
  DateTime at = now ?? DateTime.now();
  String state = _randomState();
  DateTime validUntil = consentValidUntil(aspsp, at);
  EbAuthStart auth = await client.startAuth(
    aspspName: aspsp.name,
    aspspCountry: aspsp.country,
    validUntil: validUntil,
    redirectUrl: ebRedirectUrl,
    state: state,
    language: language,
  );
  await prefs.setString(
    ebPendingConsentKey,
    jsonEncode(EbPendingConsent(
      state: state,
      aspsp: aspsp,
      validUntil: validUntil,
      startedAt: at,
      accountPk: accountPk,
    ).toJson()),
  );
  return Uri.parse(auth.url);
}

class EbConsentException implements Exception {
  const EbConsentException(this.reason, [this.description]);
  // unknownState: no login waits for this state; bankError: the bank ended the login.
  final String reason;
  final String? description;

  @override
  String toString() => "EbConsentException($reason)";
}

// A finished login: the session and the login it belongs to.
class EbConsentResult {
  const EbConsentResult(this.session, this.pending);
  final EbSession session;
  final EbPendingConsent pending;
}

// Finishes a login from the callback's query. Throws EbConsentException when the state is unknown
// or the bank returned an error, and EbException when Enable Banking refuses the code.
Future<EbConsentResult> completeBankConsent(
  EnableBankingClient client,
  Map<String, String> query, {
  required SharedPreferences prefs,
}) async {
  EbPendingConsent? pending = loadPendingConsent(prefs);
  if (pending == null || pending.state != query["state"]) {
    throw const EbConsentException("unknownState");
  }
  if (query["error"] != null || query["code"] == null) {
    await clearPendingConsent(prefs);
    throw EbConsentException("bankError", query["error_description"] ?? query["error"]);
  }
  EbSession session = await client.createSession(query["code"]!);
  await clearPendingConsent(prefs);
  return EbConsentResult(session, pending);
}

// Where one account of a session goes: an external account, a Cashcaval account that gets a new
// external account, or nowhere.
class EbAccountChoice {
  const EbAccountChoice.link(this.externalAccountPk) : walletPk = null;
  const EbAccountChoice.newOn(this.walletPk) : externalAccountPk = null;
  const EbAccountChoice.skip()
      : externalAccountPk = null,
        walletPk = null;

  final String? externalAccountPk;
  final String? walletPk;

  bool get skips => externalAccountPk == null && walletPk == null;

  @override
  bool operator ==(Object other) =>
      other is EbAccountChoice &&
      other.externalAccountPk == externalAccountPk &&
      other.walletPk == walletPk;

  @override
  int get hashCode => Object.hash(externalAccountPk, walletPk);
}

// Proposes a choice for each account of `session`: the external account that already reads it, by
// identification hash; else, for the first account in the currency of the account the user started
// from, that account; else Don't link.
Future<Map<String, EbAccountChoice>> proposeAccountChoices(
  FinanceDatabase db,
  EbConsentResult result,
) async {
  List<ExternalAccount> accounts = await db.externalAccountsDao.getAccounts();
  ExternalAccount? started = result.pending.accountPk == null
      ? null
      : await db.externalAccountsDao.getAccount(result.pending.accountPk!);
  Map<String, EbAccountChoice> choices = {};
  Set<String> taken = {};
  for (EbAccount a in result.session.accounts) {
    ExternalAccount? known = a.identificationHash == null
        ? null
        : accounts.where((x) => x.identificationHash == a.identificationHash).firstOrNull;
    if (known != null) {
      choices[a.uid] = EbAccountChoice.link(known.externalAccountPk);
      taken.add(known.externalAccountPk);
    }
  }
  for (EbAccount a in result.session.accounts) {
    if (choices.containsKey(a.uid)) continue;
    if (started != null &&
        !taken.contains(started.externalAccountPk) &&
        (a.currency == null || a.currency!.toLowerCase() == started.currency.toLowerCase())) {
      choices[a.uid] = EbAccountChoice.link(started.externalAccountPk);
      taken.add(started.externalAccountPk);
    } else {
      choices[a.uid] = const EbAccountChoice.skip();
    }
  }
  return choices;
}

// Links the accounts of a finished login as `choices` say. Each linked account gets a bank source
// that this device fetches, with the session in its secret store. Of two bank accounts that go to one Cashcaval
// account, only the first is linked. Returns the linked sources.
Future<List<ExternalSource>> linkBankAccounts(
  FinanceDatabase db,
  EbConsentResult result,
  Map<String, EbAccountChoice> choices, {
  required String deviceId,
}) async {
  EbSession session = result.session;
  DateTime validUntil = session.validUntil ?? result.pending.validUntil;
  List<ExternalSource> linked = [];
  Set<String> takenWallets = {};
  for (EbAccount a in session.accounts) {
    EbAccountChoice choice = choices[a.uid] ?? const EbAccountChoice.skip();
    if (choice.skips) continue;
    // A sync can have brought the account's external account since the choice was made.
    ExternalAccount? account = choice.externalAccountPk != null
        ? await db.externalAccountsDao.getAccount(choice.externalAccountPk!)
        : await db.externalAccountsDao.accountOfWallet(choice.walletPk!);
    // One external account per Cashcaval account, and one bank connection for each.
    if (!takenWallets.add(account?.walletFk ?? choice.walletPk ?? "")) continue;
    if (account == null && choice.walletPk != null) {
      TransactionWallet wallet = await db.getWalletInstance(choice.walletPk!);
      account = await db.externalAccountsDao.createAccount(
        walletPk: wallet.walletPk,
        currency: a.currency ?? wallet.currency ?? "eur",
        name: wallet.name,
        kind: (a.cashAccountType ?? "").toUpperCase() == "CARD"
            ? ExternalAccountKind.card
            : ExternalAccountKind.bankAccount,
        institution: session.aspspName,
      );
    }
    if (account == null) continue;
    await db.externalAccountsDao.updateAccount(account.copyWith(
      identificationHash: Value(a.identificationHash ?? account.identificationHash),
      iban: Value(a.iban ?? account.iban),
      institution: Value(account.institution ?? session.aspspName),
    ));
    ExternalSource source = await db.externalAccountsDao.sourceOfKind(
      account.externalAccountPk,
      ExternalSourceKind.psd2,
      label: session.aspspName,
    );
    EbSourceConfig config = EbSourceConfig(
      aspspName: session.aspspName,
      aspspCountry: session.aspspCountry,
      identificationHash: a.identificationHash,
      accountName: a.displayName,
      maskedIban: maskIban(a.iban),
      requiredPsuHeaders: result.pending.aspsp.requiredPsuHeaders,
    );
    await db.externalAccountsDao.updateSource(source.copyWith(
      config: jsonEncode(config.toJson()),
      deviceId: Value(deviceId),
      paused: false,
    ));
    await saveEbSession(
      source.externalSourcePk,
      EbSourceSession(sessionId: session.sessionId, accountUid: a.uid, validUntil: validUntil),
    );
    await db.externalAccountsDao.setConsentValidUntil(source.externalSourcePk, validUntil);
    linked.add((await db.externalAccountsDao.getSource(source.externalSourcePk))!);
  }
  await scheduleBankFetches(db, deviceId: deviceId);
  return linked;
}
