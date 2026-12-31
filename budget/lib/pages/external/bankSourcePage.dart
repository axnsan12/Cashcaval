import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/bankConsentPage.dart';
import 'package:budget/pages/external/enableBankingSetupPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/unlinkSheets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/enableBanking/ebFetch.dart';
import 'package:budget/struct/external/enableBanking/ebReminders.dart';
import 'package:budget/struct/external/enableBanking/ebRuntime.dart';
import 'package:budget/struct/external/enableBanking/ebSources.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceCheckCard.dart' show balanceTypeName;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The page of an account's bank source (EA-21, docs/features/external-accounts.md §5.4): a banner
// when access ended, ends soon or the bank refused (EA-33, EA-34); the status, when access ends,
// the last update and the next background one, the fetching device, the balance types the bank
// reports and the update history; and Update Now, Renew Access, Pause and Remove Source.

// Returns how many whole days are left until `until`.
int daysLeft(DateTime until, DateTime now) =>
    DateTime(until.year, until.month, until.day)
        .difference(DateTime(now.year, now.month, now.day))
        .inDays;

// Returns the bank source's line on the external account page.
String bankSourceStatusLine(ExternalSource source, ExternalImport? lastImport) {
  if (source.paused) return "notification-source-paused".tr();
  if (source.deviceId != clientID) return "eb-source-other-device".tr();
  if (lastImport == null) return "eb-source-not-updated".tr();
  return "eb-source-updated".tr(args: [
    getWordedDateShort(lastImport.dateCreated, includeYear: false),
  ]);
}

class BankSourcePage extends StatelessWidget {
  const BankSourcePage({required this.externalSourcePk, super.key});

  final String externalSourcePk;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalSource?>(
      stream: database.externalAccountsDao.watchSource(externalSourcePk),
      builder: (context, snapshot) {
        ExternalSource? source = snapshot.data;
        return PageFramework(
          title: source == null
              ? "external-source-bank".tr()
              : EbSourceConfig.of(database.externalAccountsDao.configOf(source))?.aspspName ??
                  "external-source-bank".tr(),
          dragDownToDismiss: true,
          horizontalPaddingConstrained: true,
          listWidgets: [if (source != null) _BankSourceDetails(source: source)],
        );
      },
    );
  }
}

class _BankSourceDetails extends StatefulWidget {
  const _BankSourceDetails({required this.source});

  final ExternalSource source;

  @override
  State<_BankSourceDetails> createState() => _BankSourceDetailsState();
}

class _BankSourceDetailsState extends State<_BankSourceDetails> {
  bool updating = false;
  List<ExternalBalanceType> balanceTypes = [];

  ExternalSource get source => widget.source;
  EbSourceConfig? get config => EbSourceConfig.of(database.externalAccountsDao.configOf(source));
  bool get here => source.deviceId == clientID;
  String get bank => config?.aspspName ?? "";

  @override
  void initState() {
    super.initState();
    loadBalanceTypes();
  }

  Future<void> loadBalanceTypes() async {
    List<ExternalBalance> balances = await (database.select(database.externalBalances)
          ..where((b) => b.externalSourceFk.equals(source.externalSourcePk)))
        .get();
    if (!mounted) return;
    setState(() => balanceTypes = {for (ExternalBalance b in balances) b.type}.toList());
  }

  Future<void> updateNow() async {
    setState(() => updating = true);
    List<EbFetchOutcome> outcomes = await fetchBanksNow(sourcePk: source.externalSourcePk);
    if (!mounted) return;
    setState(() => updating = false);
    loadBalanceTypes();
    EbFetchOutcome? outcome = outcomes.firstOrNull;
    if (outcome == null) return;
    openSnackbar(SnackbarMessage(
      title: outcome.skipped
          ? "eb-source-update-later".tr()
          : outcome.errorCode != null
          ? "eb-source-update-failed".tr()
          : outcome.newRows == 1
          ? "eb-accounts-fetched-one".tr()
          : "eb-accounts-fetched".tr(args: [outcome.newRows.toString()]),
      description: outcome.withoutPsuHeaders ? "eb-source-counted-unattended".tr() : null,
      icon: outcome.ok ? Icons.check_outlined : Icons.warning_amber_outlined,
    ));
  }

  Future<void> renew(ExternalAccount account) async {
    EbSourceConfig? c = config;
    if (c == null) return;
    await renewBankAccess(context, account, c.aspsp);
  }

  Future<void> setPaused(bool paused) async {
    await database.externalAccountsDao.updateSource(source.copyWith(paused: paused));
    await scheduleBankFetches(database, deviceId: clientID);
    await scheduleBankRenewalReminders(database, deviceId: clientID);
  }

  Future<void> remove() async {
    bool removed = await openRemoveSourceSheet(context, source);
    if (!removed) return;
    await saveEbSession(source.externalSourcePk, null);
    await scheduleBankFetches(database, deviceId: clientID);
    await scheduleBankRenewalReminders(database, deviceId: clientID);
    if (mounted) popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalAccount?>(
      stream: database.externalAccountsDao.watchAccount(source.externalAccountFk),
      builder: (context, accountSnapshot) {
        ExternalAccount? account = accountSnapshot.data;
        if (account == null) return SizedBox.shrink();
        return StreamBuilder<ExternalSourceState?>(
          stream: database.externalAccountsDao.watchSourceState(source.externalSourcePk),
          builder: (context, stateSnapshot) {
            ExternalSourceState? state = stateSnapshot.data;
            return StreamBuilder<List<ExternalImport>>(
              stream: database.externalAccountsDao.watchImports(source.externalSourcePk),
              builder: (context, importsSnapshot) => _details(
                context,
                account,
                state,
                [...importsSnapshot.data ?? const <ExternalImport>[]]
                  ..sort((a, b) => b.dateCreated.compareTo(a.dateCreated)),
              ),
            );
          },
        );
      },
    );
  }

  Widget _details(
    BuildContext context,
    ExternalAccount account,
    ExternalSourceState? state,
    List<ExternalImport> imports,
  ) {
    DateTime now = DateTime.now();
    DateTime? until = state?.consentValidUntil;
    EbBankBudget budget = EbFetchState(sharedPreferences).of(config?.bankKey ?? "");
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: AccountText(
            text: [
              shadowAccountText(context, account),
              if (config?.accountName != null) config!.accountName!,
              if (config?.maskedIban != null) config!.maskedIban!,
            ].join(" · "),
            fontSize: 14,
            maxLines: 3,
            textColor: externalSecondaryText(context),
          ),
        ),
        ..._banners(context, account, state, budget, now),
        ExternalSectionHeader(title: "eb-source-status".tr()),
        SettingsContainer(
          key: const ValueKey("eb-source-valid-until"),
          title: "eb-source-access".tr(),
          description: until == null
              ? "eb-source-access-unknown".tr()
              : daysLeft(until, now) < 0
              ? "eb-source-access-ended".tr(args: [getWordedDateShort(until, includeYear: true)])
              : "eb-source-access-until".tr(args: [
                  getWordedDateShort(until, includeYear: true),
                  daysLeft(until, now).toString(),
                ]),
          icon: Icons.verified_user_outlined,
        ),
        SettingsContainer(
          key: const ValueKey("eb-source-last-update"),
          title: "eb-source-last-update".tr(),
          description: state?.lastSuccess == null
              ? "eb-source-not-updated".tr()
              : getWordedDateShort(state!.lastSuccess!, includeYear: false) +
                  ", " +
                  getWordedTime(context.locale.toString(), state.lastSuccess!),
          icon: Icons.update_outlined,
        ),
        if (here && !source.paused)
          SettingsContainer(
            key: const ValueKey("eb-source-next-update"),
            title: "eb-source-next-update".tr(),
            description: () {
              DateTime next = budget.nextBackgroundRun(now);
              DateTime regular = (budget.lastFetch ?? now).add(const Duration(hours: 8));
              DateTime shown = regular.isAfter(next) ? regular : next;
              return "eb-source-next-update-about".tr(args: [
                getWordedDateShort(shown, includeYear: false) +
                    ", " +
                    getWordedTime(context.locale.toString(), shown),
              ]);
            }(),
            icon: Icons.schedule_outlined,
          ),
        SettingsContainer(
          key: const ValueKey("eb-source-device"),
          title: "eb-source-device".tr(),
          description: here
              ? "notification-source-this-phone".tr()
              : "notification-source-another-device".tr(),
          icon: Icons.phone_android_outlined,
        ),
        if (balanceTypes.isNotEmpty)
          SettingsContainer(
            title: "eb-source-balances".tr(),
            description: balanceTypes.map(balanceTypeName).join(" · "),
            icon: Icons.account_balance_wallet_outlined,
          ),
        if (here)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(18, 8, 18, 4),
            child: Button(
              key: const ValueKey("eb-source-update-now"),
              label: updating ? "eb-source-updating".tr() : "eb-source-update-now".tr(),
              expandedLayout: true,
              disabled: updating || source.paused,
              onTap: updateNow,
            ),
          ),
        if (imports.isNotEmpty) ...[
          ExternalSectionHeader(title: "eb-source-history".tr()),
          for (ExternalImport i in imports.take(10))
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
              child: TextFont(
                text: getWordedDateShort(i.dateCreated, includeYear: false) +
                    ", " +
                    getWordedTime(context.locale.toString(), i.dateCreated) +
                    " · " +
                    (i.rowCount == 1
                        ? "eb-source-history-one".tr()
                        : "eb-source-history-rows".tr(args: [i.rowCount.toString()])),
                fontSize: 14,
                maxLines: 2,
              ),
            ),
        ],
        ExternalSectionHeader(title: "notification-source-manage".tr()),
        SettingsContainer(
          key: const ValueKey("eb-source-renew"),
          title: here ? "eb-source-renew".tr() : "eb-source-move-here".tr(),
          description: here
              ? "eb-source-renew-description".tr(args: [bank])
              : "eb-source-move-here-description".tr(),
          icon: Icons.autorenew_outlined,
          onTap: () => renew(account),
        ),
        if (here)
          SettingsContainer(
            key: const ValueKey("eb-source-application"),
            title: "eb-source-application".tr(),
            description: "eb-source-application-description".tr(),
            icon: Icons.key_outlined,
            onTap: () => openEnableBankingSetup(context),
          ),
        SettingsContainerSwitch(
          key: const ValueKey("eb-source-pause"),
          title: "notification-source-pause".tr(),
          description: "eb-source-pause-description".tr(),
          icon: Icons.pause_circle_outline,
          initialValue: source.paused,
          onSwitched: (value) => setPaused(value),
        ),
        RemoveSourceRow(key: const ValueKey("eb-source-remove"), onTap: remove),
        SizedBox(height: 30),
      ],
    );
  }

  List<Widget> _banners(
    BuildContext context,
    ExternalAccount account,
    ExternalSourceState? state,
    EbBankBudget budget,
    DateTime now,
  ) {
    String? code = state?.lastErrorCode;
    DateTime? until = state?.consentValidUntil;
    Widget banner(String key, String title, String? body, String? action, VoidCallback? onTap,
            {bool warning = true}) =>
        ExternalCard(
          key: ValueKey(key),
          borderColor: warning ? Theme.of(context).colorScheme.error : getColor(context, "textInactive"),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFont(text: title, fontSize: 16, fontWeight: FontWeight.bold, maxLines: 4),
              if (body != null)
                TextFont(
                  text: body,
                  fontSize: 13,
                  maxLines: 6,
                  textColor: externalSecondaryText(context),
                ),
              if (action != null) ...[
                SizedBox(height: 10),
                Button(label: action, expandedLayout: true, onTap: onTap ?? () {}),
              ],
            ],
          ),
        );
    bool ended = state?.status == ExternalSourceStatus.expired ||
        (until != null && daysLeft(until, now) < 0);
    if (ended) {
      bool early = until != null && daysLeft(until, now) >= 0;
      return [
        banner(
          "eb-source-banner-expired",
          "eb-source-banner-expired".tr(args: [bank]),
          early ? "eb-source-banner-expired-early".tr(args: [bank]) : null,
          "eb-source-reconnect".tr(),
          () => renew(account),
        ),
      ];
    }
    if (here && (code == ebErrorNoApp || (code ?? "").startsWith("KEY_"))) {
      return [
        banner(
          "eb-source-banner-setup",
          "eb-source-banner-setup".tr(),
          null,
          "eb-source-set-up".tr(),
          () => openEnableBankingSetup(context),
        ),
      ];
    }
    if (here && code == ebErrorNoSession) {
      return [
        banner(
          "eb-source-banner-session",
          "eb-source-banner-setup".tr(),
          null,
          "eb-source-reconnect".tr(),
          () => renew(account),
        ),
      ];
    }
    List<Widget> shown = [];
    if (code == "ASPSP_RATE_LIMIT_EXCEEDED" && budget.backingOff(now)) {
      shown.add(banner(
        "eb-source-banner-rate",
        "eb-source-banner-rate".tr(args: [
          bank,
          getWordedTime(context.locale.toString(), budget.backoffUntil!),
        ]),
        null,
        null,
        null,
      ));
    } else if (code == "WRONG_TRANSACTIONS_PERIOD") {
      shown.add(banner("eb-source-banner-period", "eb-source-banner-period".tr(args: [bank]), null,
          null, null));
    } else if (code != null && code != ebErrorNetwork && code != ebErrorBudget) {
      shown.add(banner(
        "eb-source-banner-error",
        "eb-source-banner-error".tr(args: [bank]),
        code,
        null,
        null,
      ));
    }
    if (until != null && daysLeft(until, now) <= 14) {
      shown.add(banner(
        "eb-source-banner-renew",
        "eb-source-banner-renew".tr(args: [
          getWordedDateShort(until, includeYear: false),
          daysLeft(until, now).toString(),
        ]),
        null,
        "eb-source-renew".tr(),
        () => renew(account),
        warning: false,
      ));
    }
    return shown;
  }
}

// The renewal banner of an external account's page (EA-33): its bank sources whose access ended or
// ends within 14 days, with Renew. Shows nothing otherwise.
class BankAccessBanner extends StatelessWidget {
  const BankAccessBanner({
    required this.account,
    this.initialSources,
    this.initialStates = const {},
    super.key,
  });

  final ExternalAccount account;
  // The account's sources and the states of its bank connections, for the first frame.
  final List<ExternalSource>? initialSources;
  final Map<String, ExternalSourceState?> initialStates;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ExternalSource>>(
      stream: database.externalAccountsDao.watchSources(account.externalAccountPk),
      initialData: initialSources,
      builder: (context, snapshot) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (ExternalSource s in snapshot.data ?? const <ExternalSource>[])
            if (s.kind == ExternalSourceKind.psd2 && !s.paused)
              _BankAccessNotice(account, s, initialStates[s.externalSourcePk]),
        ],
      ),
    );
  }
}

class _BankAccessNotice extends StatelessWidget {
  const _BankAccessNotice(this.account, this.source, this.initialState);

  final ExternalAccount account;
  final ExternalSource source;
  final ExternalSourceState? initialState;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalSourceState?>(
      stream: database.externalAccountsDao.watchSourceState(source.externalSourcePk),
      initialData: initialState,
      builder: (context, snapshot) {
        ExternalSourceState? state = snapshot.data;
        DateTime? until = state?.consentValidUntil;
        DateTime now = DateTime.now();
        bool ended = state?.status == ExternalSourceStatus.expired ||
            (until != null && daysLeft(until, now) < 0);
        if (!ended && (until == null || daysLeft(until, now) > 14)) return SizedBox.shrink();
        EbSourceConfig? config = EbSourceConfig.of(database.externalAccountsDao.configOf(source));
        String bank = config?.aspspName ?? source.label;
        return ExternalCard(
          key: ValueKey("eb-access-banner-${source.externalSourcePk}"),
          borderColor: ended ? Theme.of(context).colorScheme.error : getColor(context, "textInactive"),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFont(
                text: ended
                    ? "eb-source-banner-expired".tr(args: [bank])
                    : "eb-source-banner-renew".tr(args: [
                        getWordedDateShort(until!, includeYear: false),
                        daysLeft(until, now).toString(),
                      ]),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                maxLines: 4,
              ),
              SizedBox(height: 10),
              Button(
                label: ended ? "eb-source-reconnect".tr() : "eb-source-renew".tr(),
                expandedLayout: true,
                onTap: config == null
                    ? () {}
                    : () => renewBankAccess(context, account, config.aspsp),
              ),
            ],
          ),
        );
      },
    );
  }
}
