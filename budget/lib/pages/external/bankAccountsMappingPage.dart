import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/bankAccountPicker.dart';
import 'package:budget/pages/external/bankConsentPage.dart' show retryBankLogin;
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebConsent.dart';
import 'package:budget/struct/external/enableBanking/ebFetch.dart';
import 'package:budget/struct/external/enableBanking/ebReminders.dart';
import 'package:budget/struct/external/enableBanking/ebRuntime.dart';
import 'package:budget/struct/external/enableBanking/ebSources.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The accounts a bank login returned (EA-14, docs/features/external-accounts.md §5.4). Each row
// shows the bank's name for the account, its full IBAN, currency and type, and the Cashcaval account
// it goes to, picked in Cashew's account picker, or Don't Link. Accounts that an external account
// already reads are preselected by identification hash. "Link and Fetch History"
// links them and fetches each one's history at once, inside the hour Enable Banking allows for it.
// A login at a bank whose accounts aren't linked to the application returns no accounts. The page then
// offers the login sheet again, which starts with the linking.

class BankAccountsMappingPage extends StatefulWidget {
  const BankAccountsMappingPage({required this.result, super.key});

  final EbConsentResult result;

  @override
  State<BankAccountsMappingPage> createState() => _BankAccountsMappingPageState();
}

class _BankAccountsMappingPageState extends State<BankAccountsMappingPage> {
  Map<String, EbAccountChoice> choices = {};
  List<ExternalAccount> externals = [];
  bool linking = false;
  bool done = false;
  // Each linked account's fetch, by the account's uid: null until it ends. The fetches run one at a
  // time, and `fetchingUid` names the one that runs.
  Map<String, EbFetchOutcome?> fetches = {};
  String? fetchingUid;

  EbSession get session => widget.result.session;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    Map<String, EbAccountChoice> proposed = await proposeAccountChoices(database, widget.result);
    List<ExternalAccount> accounts = await database.externalAccountsDao.getAccounts();
    if (!mounted) return;
    setState(() {
      choices = proposed;
      externals = accounts;
    });
  }

  Future<void> link() async {
    setState(() => linking = true);
    List<ExternalSource> sources = await linkBankAccounts(
      database,
      widget.result,
      choices,
      deviceId: clientID,
    );
    scheduleBankRenewalReminders(database, deviceId: clientID);
    Map<String, String> uidOf = {};
    for (ExternalSource s in sources) {
      EbSourceSession? stored = await loadEbSession(s.externalSourcePk);
      if (stored != null) uidOf[s.externalSourcePk] = stored.accountUid;
    }
    setState(() {
      for (String uid in uidOf.values) {
        fetches[uid] = null;
      }
    });
    for (ExternalSource s in sources) {
      String? uid = uidOf[s.externalSourcePk];
      setState(() => fetchingUid = uid);
      List<EbFetchOutcome> outcomes = await fetchBanksNow(sourcePk: s.externalSourcePk);
      if (!mounted) return;
      setState(() {
        if (uid != null) {
          fetches[uid] = outcomes.firstOrNull ?? EbFetchOutcome(sourcePk: s.externalSourcePk);
        }
      });
    }
    if (mounted) {
      setState(() {
        fetchingUid = null;
        done = true;
      });
    }
  }

  // The button's label while linking: "Linking…", then "Fetching History (2 of 3)…".
  String get linkingLabel {
    if (fetches.isEmpty) return "eb-accounts-linking".tr();
    int finished = fetches.values.where((o) => o != null).length;
    int current = finished < fetches.length ? finished + 1 : fetches.length;
    return "eb-accounts-fetching-progress".tr(args: [
      current.toString(),
      fetches.length.toString(),
    ]);
  }

  String? _fetchLine(EbAccount a) {
    if (!fetches.containsKey(a.uid)) return null;
    EbFetchOutcome? outcome = fetches[a.uid];
    if (outcome == null) {
      return a.uid == fetchingUid ? "eb-accounts-fetching".tr() : "eb-accounts-waiting".tr();
    }
    if (outcome.errorCode != null) return "eb-accounts-fetch-failed".tr(args: [outcome.errorCode!]);
    if (outcome.skipped) return "eb-accounts-fetch-later".tr();
    if (outcome.newRows == 0) return "eb-accounts-fetched-none".tr();
    return outcome.newRows == 1
        ? "eb-accounts-fetched-one".tr()
        : "eb-accounts-fetched".tr(args: [outcome.newRows.toString()]);
  }

  List<Widget> _noAccounts(BuildContext context) {
    EbAspsp bank = widget.result.pending.aspsp;
    return [
      ExternalCard(
        key: const ValueKey("eb-accounts-none"),
        child: TextFont(text: "eb-accounts-none".tr(args: [bank.name]), fontSize: 15, maxLines: 8),
      ),
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 12, 18, 30),
        child: Button(
          key: const ValueKey("eb-accounts-retry"),
          label: "eb-accounts-retry".tr(),
          expandedLayout: true,
          onTap: () => retryBankLogin(context, widget.result.pending),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (session.accounts.isEmpty) {
      return PageFramework(
        title: "eb-accounts-title".tr(),
        dragDownToDismiss: true,
        horizontalPaddingConstrained: true,
        listWidgets: _noAccounts(context),
      );
    }
    DateTime? until = session.validUntil ?? widget.result.pending.validUntil;
    return PageFramework(
      title: "eb-accounts-title".tr(),
      dragDownToDismiss: !linking || done,
      horizontalPaddingConstrained: true,
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 8),
          child: TextFont(
            text: "eb-accounts-intro".tr(args: [
              session.aspspName,
              getWordedDateShort(until, includeYear: true),
            ]),
            fontSize: 14,
            maxLines: 5,
            textColor: externalSecondaryText(context),
          ),
        ),
        for (EbAccount a in session.accounts) _accountCard(context, a),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 12, 18, 30),
          child: done
              ? Button(
                  key: const ValueKey("eb-accounts-done"),
                  label: "done".tr(),
                  expandedLayout: true,
                  onTap: () => popRoute(context),
                )
              : Button(
                  key: const ValueKey("eb-accounts-link"),
                  label: linking ? linkingLabel : "eb-accounts-link".tr(),
                  expandedLayout: true,
                  loading: linking,
                  disabled: linking || choices.values.every((c) => c.skips),
                  onTap: link,
                ),
        ),
      ],
    );
  }

  Widget _accountCard(BuildContext context, EbAccount a) {
    String? fetchLine = _fetchLine(a);
    List<String> facts = [
      if (a.name != null && a.name != a.displayName) a.name!,
      if (a.currency != null) a.currency!.toUpperCase(),
      if (a.cashAccountType != null) a.cashAccountType!,
    ];
    return ExternalCard(
      key: ValueKey("eb-account-${a.uid}"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: a.displayName ?? session.aspspName,
            fontSize: 16,
            fontWeight: FontWeight.bold,
            maxLines: 2,
          ),
          if (a.iban != null)
            BankIban(iban: a.iban!, fontSize: 13, textColor: externalSecondaryText(context)),
          if (facts.isNotEmpty)
            TextFont(
              text: facts.join(" · "),
              fontSize: 13,
              maxLines: 2,
              textColor: externalSecondaryText(context),
            ),
          SizedBox(height: 8),
          BankAccountChoiceRow(
            key: ValueKey("eb-account-choice-${a.uid}"),
            choice: choices[a.uid] ?? const EbAccountChoice.skip(),
            externals: externals,
            onTap: linking
                ? null
                : () async {
                    EbAccountChoice? picked = await openBankAccountPicker(
                      context,
                      bankAccount: a,
                      bankName: session.aspspName,
                      current: choices[a.uid] ?? const EbAccountChoice.skip(),
                      externals: externals,
                      others: [
                        for (EbAccount other in session.accounts)
                          if (other.uid != a.uid) ?choices[other.uid],
                      ],
                    );
                    if (picked != null) setState(() => choices[a.uid] = picked);
                  },
          ),
          if (fetchLine != null) ...[
            SizedBox(height: 6),
            Row(
              children: [
                if (a.uid == fetchingUid) ...[
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      key: ValueKey("eb-account-fetching-${a.uid}"),
                      strokeWidth: 2,
                      color: getColor(context, "textLight"),
                    ),
                  ),
                  SizedBox(width: 8),
                ],
                Expanded(
                  child: TextFont(
                    text: fetchLine,
                    fontSize: 14,
                    maxLines: 3,
                    textColor: fetches[a.uid]?.errorCode != null
                        ? Theme.of(context).colorScheme.error
                        : getColor(context, "textLight"),
                  ),
                ),
              ],
            ),
            if (a.uid == fetchingUid)
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 6),
                child: LinearProgressIndicator(
                  minHeight: 3,
                  borderRadius: BorderRadius.circular(2),
                  color: Theme.of(context).colorScheme.primary,
                  backgroundColor: getColor(context, "lightDarkAccentHeavy"),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
