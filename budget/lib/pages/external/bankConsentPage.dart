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
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

// Connecting a bank (EA-13, docs/features/external-accounts.md §5.4): a searchable list of the banks
// Enable Banking reaches, by country; then the login at the chosen bank in a browser tab. The bank
// sends the user back through the App Link `https://cashcaval.cvjd.me/eb/callback`, which
// `openBankCallback` handles.

// Opens the bank connection for an account: the setup first when this phone has no application,
// then the bank list.
Future<void> openBankConnection(BuildContext context, ExternalAccount account) async {
  if (await loadEbApp() == null) {
    if (!await openEnableBankingSetup(context)) return;
  }
  if (!context.mounted) return;
  await pushRoute(context, BankListPage(account: account));
}

// The login at the bank of `aspsp` for a source being renewed: the same bank, without the list.
Future<void> renewBankAccess(BuildContext context, ExternalAccount account, EbAspsp aspsp) async {
  if (await loadEbApp() == null) {
    if (!await openEnableBankingSetup(context)) return;
  }
  if (!context.mounted) return;
  await _confirmAndOpenLogin(context, account, aspsp);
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
      if (mounted) setState(() => problem = e.message);
    } catch (e) {
      if (mounted) setState(() => problem = "eb-setup-test-network".tr());
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    List<String> countries = [
      ...{for (EbAspsp b in banks ?? const []) b.country},
    ]..sort();
    String query = search.text.trim().toLowerCase();
    List<EbAspsp> shown = [
      for (EbAspsp b in banks ?? const [])
        if ((query.isNotEmpty || b.country == country) &&
            (query.isEmpty || b.name.toLowerCase().contains(query)))
          b,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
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
          if (query.isEmpty && countries.length > 1)
            SelectChips<String>(
              items: countries,
              allowMultipleSelected: false,
              extraHorizontalPadding: 13,
              getSelected: (c) => c == country,
              onSelected: (c) => setState(() => country = c),
              getLabel: (c) => c,
            ),
          for (EbAspsp b in shown)
            SettingsContainer(
              key: ValueKey("eb-bank-${b.country}-${b.name}"),
              title: b.name,
              description: [
                if (query.isNotEmpty) b.country,
                if (b.beta) "eb-banks-beta".tr(),
              ].join(" · ").nullIfEmpty,
              icon: Icons.account_balance_outlined,
              onTap: () => _confirmAndOpenLogin(context, widget.account, b),
            ),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.all(18),
              child: TextFont(
                text: "eb-banks-none".tr(),
                fontSize: 14,
                textColor: externalSecondaryText(context),
              ),
            ),
        ],
        SizedBox(height: 30),
      ],
    );
  }
}

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

// Says where the login happens and for how long Cashcaval asks, then opens the login in a browser tab.
Future<void> _confirmAndOpenLogin(
  BuildContext context,
  ExternalAccount account,
  EbAspsp aspsp,
) async {
  int days = consentValidUntil(aspsp, DateTime.now()).difference(DateTime.now()).inDays + 1;
  dynamic go = await openBottomSheet(
    context,
    PopupFramework(
      title: aspsp.name,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: "eb-consent-explain".tr(args: [aspsp.name, days.toString()]),
            fontSize: 15,
            maxLines: 8,
          ),
          SizedBox(height: 16),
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
      accountPk: account.externalAccountPk,
      language: context.locale.languageCode,
    );
    await launchUrl(link, mode: LaunchMode.inAppBrowserView);
  } on EbException catch (e) {
    openSnackbar(SnackbarMessage(
      title: "eb-consent-failed".tr(),
      description: e.redirectNotAllowed ? "eb-consent-redirect-not-allowed".tr() : e.message,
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
      description: e.message,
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
  await pushRoute(context, BankAccountsMappingPage(result: result));
}
