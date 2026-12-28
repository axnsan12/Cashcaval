import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/bankAccountsMappingPage.dart';
import 'package:budget/pages/external/enableBankingSetupPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebApp.dart';
import 'package:budget/struct/external/enableBanking/ebConsent.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

// Connecting a bank (EA-13, docs/features/external-accounts.md §5.4): a searchable list of the banks
// Enable Banking reaches, by country, with their logos; then a sheet with two steps: linking the
// accounts to the application in the Control Panel, and the login at the chosen bank in a browser
// tab. The bank sends the user back through the App Link `https://cashcaval.cvjd.me/eb/callback`,
// which `openBankCallback` handles. The callback closes the page that started the login, so the
// accounts page returns to the page before it.

// The page that started the last login at a new bank: the bank list, or the accounts page of a login
// that returned no accounts. Null after a renewal, whose page stays open.
Route<dynamic>? _loginPage;

// Returns the flag emoji of an ISO 3166 two-letter code, or an empty string for any other text.
String countryFlag(String code) {
  String upper = code.toUpperCase();
  if (upper.length != 2 || !RegExp(r"^[A-Z]{2}$").hasMatch(upper)) return "";
  return String.fromCharCodes([for (int c in upper.codeUnits) 0x1F1E6 + c - 0x41]);
}

// Returns "🇷🇴 RO": a country's flag and code.
String countryLabel(String code) {
  String flag = countryFlag(code);
  return flag.isEmpty ? code : "$flag $code";
}

// Splits the banks for the list: the selected country's banks that match `query`, by name, and when
// a query is typed, the other countries' matches, by name. Case and diacritics don't count.
({List<EbAspsp> local, List<EbAspsp> elsewhere}) bankListSections(
  List<EbAspsp> banks, {
  required String? country,
  required String query,
}) {
  SearchQuery search = SearchQuery(query);
  bool matches(EbAspsp b) => search.matches(b.name);
  int byName(EbAspsp a, EbAspsp b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  return (
    local: [for (EbAspsp b in banks) if (b.country == country && matches(b)) b]..sort(byName),
    elsewhere: search.isEmpty
        ? <EbAspsp>[]
        : ([for (EbAspsp b in banks) if (b.country != country && matches(b)) b]..sort(byName)),
  );
}

// Opens the bank connection for an account: the setup first when this phone has no application,
// then the bank list.
Future<void> openBankConnection(BuildContext context, ExternalAccount account) async {
  if (await loadEbApp() == null) {
    if (!await openEnableBankingSetup(context)) return;
  }
  if (!context.mounted) return;
  await pushRoute(context, BankListPage(account: account));
}

// The login at the bank of `aspsp` for a source being renewed: the same bank, without the list. Looks
// the bank up first, because `aspsp` comes from the source's config, without the bank's limit.
Future<void> renewBankAccess(BuildContext context, ExternalAccount account, EbAspsp aspsp) async {
  if (await loadEbApp() == null) {
    if (!await openEnableBankingSetup(context)) return;
  }
  if (!context.mounted) return;
  EbAspsp bank = aspsp;
  await openLoadingPopupTryCatch(() async {
    EnableBankingClient? client = await enableBankingClient();
    if (client == null) return;
    try {
      bank = await listedAspsp(client, aspsp);
    } finally {
      client.close();
    }
  }, context: context);
  if (!context.mounted) return;
  await _confirmAndOpenLogin(context, account.externalAccountPk, bank, newBank: false);
}

// Another login at the bank of `pending`, after one that returned no accounts.
Future<void> retryBankLogin(BuildContext context, EbPendingConsent pending) =>
    _confirmAndOpenLogin(context, pending.accountPk, pending.aspsp, newBank: true);

// Says what to do about a refusal of Enable Banking, or gives its own message.
String _problemText(EbException e) {
  if (e.redirectNotAllowed) return "eb-consent-redirect-not-allowed".tr();
  if (e.inactiveApplication || e.noAccountsLinked) return "eb-setup-test-inactive".tr();
  return e.message;
}

class BankListPage extends StatefulWidget {
  const BankListPage({required this.account, super.key});

  final ExternalAccount account;

  @override
  State<BankListPage> createState() => _BankListPageState();
}

class _BankListPageState extends State<BankListPage> {
  List<EbAspsp>? banks;
  String? problem;
  String? country;
  final TextEditingController search = TextEditingController();

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> load() async {
    EnableBankingClient? client = await enableBankingClient();
    if (client == null) {
      setState(() => problem = "eb-setup-test-no-key".tr());
      return;
    }
    try {
      List<EbAspsp> all = await client.aspsps();
      if (!mounted) return;
      Set<String> countries = {for (EbAspsp b in all) b.country};
      String local = (context.locale.countryCode ?? "").toUpperCase();
      setState(() {
        banks = all;
        country = countries.contains(local)
            ? local
            : countries.contains("RO")
            ? "RO"
            : (countries.toList()..sort()).firstOrNull;
      });
    } on EbException catch (e) {
      if (mounted) setState(() => problem = _problemText(e));
    } catch (e) {
      if (mounted) setState(() => problem = "eb-setup-test-network".tr());
    } finally {
      client.close();
    }
  }

  void pick(EbAspsp bank) =>
      _confirmAndOpenLogin(context, widget.account.externalAccountPk, bank, newBank: true);

  @override
  Widget build(BuildContext context) {
    List<String> countries = [
      ...{for (EbAspsp b in banks ?? const []) b.country},
    ]..sort();
    String query = search.text.trim();
    ({List<EbAspsp> local, List<EbAspsp> elsewhere}) sections = bankListSections(
      banks ?? const [],
      country: country,
      query: query,
    );
    return PageFramework(
      title: "eb-banks-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        if (problem != null)
          ExternalCard(
            borderColor: Theme.of(context).colorScheme.error,
            child: TextFont(text: problem!, fontSize: 15, maxLines: 6),
          ),
        if (banks == null && problem == null)
          Padding(
            padding: const EdgeInsetsDirectional.all(30),
            child: Center(child: CircularProgressIndicator()),
          ),
        if (banks != null) ...[
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 8),
            child: TextInput(
              key: const ValueKey("eb-banks-search"),
              labelText: "eb-banks-search".tr(),
              controller: search,
              padding: EdgeInsetsDirectional.zero,
              onChanged: (_) => setState(() {}),
            ),
          ),
          if (countries.length > 1)
            SelectChips<String>(
              items: countries,
              allowMultipleSelected: false,
              extraHorizontalPadding: 13,
              getSelected: (c) => c == country,
              onSelected: (c) => setState(() => country = c),
              getLabel: countryLabel,
            ),
          for (EbAspsp b in sections.local)
            _BankTile(
              bank: b,
              showCountry: false,
              onTap: () => pick(b),
            ),
          if (sections.local.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.all(18),
              child: TextFont(
                text: "eb-banks-none".tr(),
                fontSize: 14,
                textColor: externalSecondaryText(context),
              ),
            ),
          if (sections.elsewhere.isNotEmpty) ...[
            SettingsHeader(title: "eb-banks-other-countries".tr()),
            for (EbAspsp b in sections.elsewhere)
              _BankTile(
                bank: b,
                showCountry: true,
                onTap: () => pick(b),
              ),
          ],
        ],
        SizedBox(height: 30),
      ],
    );
  }
}

// A bank of the list: its logo, name, and the country and beta marks.
class _BankTile extends StatelessWidget {
  const _BankTile({required this.bank, required this.showCountry, required this.onTap});

  final EbAspsp bank;
  final bool showCountry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    String? description = [
      if (showCountry) countryLabel(bank.country),
      if (bank.beta) "eb-banks-beta".tr(),
    ].join(" · ").nullIfEmpty;
    return Tappable(
      key: ValueKey("eb-bank-${bank.country}-${bank.name}"),
      color: Colors.transparent,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 9),
        child: Row(
          children: [
            BankLogo(url: bank.logo),
            SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: bank.name,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    maxLines: 3,
                  ),
                  if (description != null)
                    TextFont(
                      text: description,
                      fontSize: 14,
                      maxLines: 2,
                      textColor: externalSecondaryText(context),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// A bank's logo from Enable Banking, on a white tile so dark logos show in the dark theme. Shows the
// bank icon while the logo loads and when it can't load.
class BankLogo extends StatelessWidget {
  const BankLogo({required this.url, this.size = 40, super.key});

  final String? url;
  final double size;

  @override
  Widget build(BuildContext context) {
    Widget fallback = Icon(
      Icons.account_balance_outlined,
      size: size * 0.7,
      color: Theme.of(context).colorScheme.secondary,
    );
    if (url == null || url!.isEmpty) {
      return SizedBox(width: size, height: size, child: Center(child: fallback));
    }
    int pixels = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return SizedBox(
      width: size,
      height: size,
      child: Image.network(
        url!,
        cacheWidth: pixels,
        fit: BoxFit.contain,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) => frame == null
            ? Center(child: fallback)
            : ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: ColoredBox(
                  color: Colors.white,
                  child: Padding(padding: const EdgeInsetsDirectional.all(3), child: child),
                ),
              ),
        errorBuilder: (context, error, stackTrace) => Center(child: fallback),
      ),
    );
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

// The title of a numbered step in the login sheet.
class _SheetStep extends StatelessWidget {
  const _SheetStep({required this.number, required this.title});

  final int number;
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(bottom: 6),
        child: TextFont(
          text: "$number. $title",
          fontSize: 15,
          fontWeight: FontWeight.bold,
          maxLines: 2,
          textColor: Theme.of(context).colorScheme.primary,
        ),
      );
}

// Says where the login happens and for how long Cashcaval asks, then opens the login in a browser tab.
// An application that Enable Banking hasn't fully activated reads only the accounts linked to it in
// the Control Panel, and a login at any other bank succeeds without accounts. The API doesn't tell
// which banks are linked, so for a `newBank` the sheet always starts with the linking. The sheet stays
// open behind the browser, and the login is its second step. The return from a new bank also closes
// the page of `context`.
Future<void> _confirmAndOpenLogin(
  BuildContext context,
  String? accountPk,
  EbAspsp aspsp, {
  required bool newBank,
}) async {
  Route<dynamic>? page = ModalRoute.of(context);
  DateTime now = DateTime.now();
  // consentValidUntil stays a day below the limit.
  int days = consentValidUntil(aspsp, now).difference(now).inDays + 1;
  dynamic go = await openBottomSheet(
    context,
    fullSnap: true,
    PopupFramework(
      title: aspsp.name,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (newBank) ...[
            _SheetStep(number: 1, title: "eb-setup-step-link".tr()),
            TextFont(
              text: "eb-consent-link-explain".tr(args: [aspsp.name]),
              fontSize: 15,
              maxLines: 8,
            ),
            SizedBox(height: 10),
            Button(
              key: const ValueKey("eb-consent-control-panel"),
              label: "eb-setup-open-control-panel".tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () => openUrl(ebControlPanelUrl),
            ),
            SizedBox(height: 20),
            _SheetStep(number: 2, title: "eb-consent-step-login".tr()),
          ],
          TextFont(
            text: "eb-consent-explain".tr(args: [aspsp.name, days.toString()]),
            fontSize: 15,
            maxLines: 8,
          ),
          SizedBox(height: newBank ? 10 : 16),
          Button(
            key: const ValueKey("eb-consent-continue"),
            label: "eb-consent-continue".tr(),
            expandedLayout: true,
            onTap: () => popRoute(context, true),
          ),
        ],
      ),
    ),
  );
  if (go != true || !context.mounted) return;
  EnableBankingClient? client = await enableBankingClient();
  if (client == null) return;
  try {
    Uri link = await startBankConsent(
      client,
      aspsp,
      prefs: sharedPreferences,
      accountPk: accountPk,
      language: context.locale.languageCode,
    );
    _loginPage = newBank ? page : null;
    await launchUrl(link, mode: LaunchMode.inAppBrowserView);
  } on EbException catch (e) {
    openSnackbar(SnackbarMessage(
      title: "eb-consent-failed".tr(),
      description: _problemText(e),
      icon: Icons.warning_amber_outlined,
    ));
  } catch (e) {
    openSnackbar(SnackbarMessage(
      title: "eb-consent-failed".tr(),
      description: "eb-setup-test-network".tr(),
      icon: Icons.warning_amber_outlined,
    ));
  } finally {
    client.close();
  }
}

// Handles the bank's return through the App Link: creates the session, then opens the accounts.
Future<void> openBankCallback(BuildContext context, Map<String, String> query) async {
  EnableBankingClient? client = await enableBankingClient();
  if (client == null) {
    openSnackbar(SnackbarMessage(
      title: "eb-consent-failed".tr(),
      description: "eb-setup-test-no-key".tr(),
      icon: Icons.warning_amber_outlined,
    ));
    return;
  }
  EbConsentResult result;
  try {
    result = await completeBankConsent(client, query, prefs: sharedPreferences);
  } on EbConsentException catch (e) {
    openSnackbar(SnackbarMessage(
      title: e.reason == "unknownState"
          ? "eb-consent-unknown".tr()
          : "eb-consent-not-finished".tr(),
      description: e.reason == "unknownState" ? null : e.description,
      icon: Icons.warning_amber_outlined,
    ));
    return;
  } on EbException catch (e) {
    openSnackbar(SnackbarMessage(
      title: "eb-consent-not-finished".tr(),
      description: _problemText(e),
      icon: Icons.warning_amber_outlined,
    ));
    return;
  } catch (e) {
    openSnackbar(SnackbarMessage(
      title: "eb-consent-not-finished".tr(),
      description: "eb-setup-test-network".tr(),
      icon: Icons.warning_amber_outlined,
    ));
    return;
  } finally {
    client.close();
  }
  if (!context.mounted) return;
  _closeLoginPage();
  await pushRoute(context, BankAccountsMappingPage(result: result));
}

// Closes the page that waits for the login, with any page above it.
void _closeLoginPage() {
  Route<dynamic>? page = _loginPage;
  _loginPage = null;
  NavigatorState? navigator = page?.navigator;
  if (page == null || navigator == null || !page.isActive) return;
  navigator.popUntil((r) => r == page);
  navigator.pop();
}
