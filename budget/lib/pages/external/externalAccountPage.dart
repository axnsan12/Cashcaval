import 'dart:math';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/addSourceSheet.dart';
import 'package:budget/pages/external/balanceHistoryPage.dart';
import 'package:budget/pages/external/bankSourcePage.dart';
import 'package:budget/pages/external/cleanSlateSheet.dart';
import 'package:budget/pages/external/checkReminders.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionsPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/aiSuggestionsEntry.dart';
import 'package:budget/pages/external/recordBalanceSheet.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/pages/external/scanSourcePage.dart';
import 'package:budget/pages/external/notificationSourcePage.dart';
import 'package:budget/pages/external/statementSourcePage.dart';
import 'package:budget/pages/external/typedTransactionSheet.dart' show openExternalAddMenu;
import 'package:budget/pages/external/unlinkSheets.dart';
import 'package:budget/pages/renameRules/renameRulesPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/struct/logging.dart' show logService;
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/balanceNumbersCard.dart' show LinkedAccountName;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/fab.dart';
import 'package:budget/widgets/fadeIn.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalLoadingProgress.dart' show IndeterminateProgressBar;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/whenPageOpened.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The page of one external account (EA-05): what it mirrors, its external transactions, its sources
// and its settings. It follows the database, so imports and edits on other screens show at once. While the account is kept
// by hand, the sections about sources and bank transactions are left out (docs/features/balance-checks.md, BC-01).
class ExternalAccountPage extends StatefulWidget {
  const ExternalAccountPage({
    required this.externalAccountPk,
    this.initialAccount,
    this.addSource = false,
    this.recordBalance = false,
    super.key,
  });

  final String externalAccountPk;
  // Whether the page opens Add Source by itself once it is open.
  final bool addSource;
  // The same for Record Balance.
  final bool recordBalance;
  // The account when the caller has it. The page then opens with its title and sections in place, instead of
  // empty until the database answers.
  final ExternalAccount? initialAccount;

  @override
  State<ExternalAccountPage> createState() => _ExternalAccountPageState();
}

class _ExternalAccountPageState extends State<ExternalAccountPage> {
  late final Stream<ExternalAccount?> account = database.externalAccountsDao
      .watchAccount(widget.externalAccountPk);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalAccount?>(
      stream: account,
      initialData: widget.initialAccount,
      builder: (context, snapshot) {
        ExternalAccount? current = snapshot.data;
        return PageFramework(
          title: current?.name ?? "external-account".tr(),
          dragDownToDismiss: true,
          horizontalPaddingConstrained: true,
          floatingActionButton: current == null
              ? null
              : AnimateFABDelayed(
                  fab: AddFAB(
                    key: const ValueKey("external-account-add"),
                    tooltip: "add".tr(),
                    onTap: () => openExternalAddMenu(context, current),
                  ),
                ),
          listWidgets: [
            if (current != null)
              ExternalAccountDetails(
                account: current,
                addSource: widget.addSource,
                recordBalance: widget.recordBalance,
              ),
            // Keeps the last row clear of the Add button.
            SizedBox(height: 75),
          ],
        );
      },
    );
  }
}

// The sections of the external account page. They show together, once everything that decides their height is known. A part
// that came later would move the rows below it under the user's finger.
class ExternalAccountDetails extends StatefulWidget {
  const ExternalAccountDetails({
    required this.account,
    this.addSource = false,
    this.recordBalance = false,
    super.key,
  });

  final ExternalAccount account;
  final bool addSource;
  final bool recordBalance;

  @override
  State<ExternalAccountDetails> createState() => _ExternalAccountDetailsState();
}

class _ExternalAccountDetailsState extends State<ExternalAccountDetails> {
  ExternalAccount get account => widget.account;

  // The states of the bank connections as the page showed them last, by source.
  static final Map<String, ExternalSourceState?> _bankStates = {};

  bool ready = false;
  // The account's last result, with its sources and imports. Null when loading it failed.
  ReviewAccountQueue? known;

  static Iterable<ExternalSource> _banksOf(ReviewAccountQueue known) =>
      known.sources.where((s) => s.kind == ExternalSourceKind.psd2);

  @override
  void initState() {
    super.initState();
    known = ReviewStore.of(database).lastForPage(account.externalAccountPk);
    ready = known != null && _banksOf(known!).every((s) => _bankStates.containsKey(s.externalSourcePk));
    if (ready) {
      openFirstSheet();
    } else {
      load();
    }
  }

  // Opens Add Source or Record Balance when the page was opened for it. Add Source starts with the sources that the page
  // shows.
  void openFirstSheet() {
    if (!widget.addSource && !widget.recordBalance) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      whenPageOpened(
        context,
        () => widget.addSource
            ? openAddSourceSheet(context, account, sources: known?.sources, imports: known?.imports)
            : openRecordBalanceSheet(context, account),
      );
    });
  }

  Future<void> load() async {
    try {
      known = await ReviewStore.of(database).loadForPage(account.externalAccountPk);
      for (ExternalSource bank in known == null ? const <ExternalSource>[] : _banksOf(known!)) {
        _bankStates[bank.externalSourcePk] =
            await database.externalAccountsDao.getSourceState(bank.externalSourcePk);
      }
    } catch (error, stackTrace) {
      // Each section still loads by itself.
      logService.logError(error, stackTrace);
    }
    if (!mounted) return;
    setState(() => ready = true);
    openFirstSheet();
  }

  @override
  Widget build(BuildContext context) {
    if (!ready) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [_HeaderLine(account: account), SizedBox(height: 6), IndeterminateProgressBar()],
      );
    }
    return ExternalAccountWatch(
      accountPk: account.externalAccountPk,
      initialSources: known?.sources,
      initialImports: known?.imports,
      builder: (context, sources, imports) {
        // Each section shows while it has something to show, so a transaction that the user inserts adds only its own
        // rows.
        bool byHand = sources.isEmpty;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _HeaderLine(account: account),
            SizedBox(height: 6),
            BankAccessBanner(account: account, initialSources: known?.sources, initialStates: _bankStates),
            BalanceCheckCard(account: account, byHand: byHand),
            ExternalReviewSummaryRow(account: account, onlyWhileWaiting: byHand),
            if (!byHand) AccountAiSuggestions(account: account),
            _TransactionsRow(account: account, onlyWithTransactions: byHand),
            if (byHand)
              LastBalances(account: account)
            else ...[
              SettingsHeader(title: "external-account-sources".tr()),
              _SourcesSection(account: account, sources: sources, imports: imports),
            ],
            SettingsHeader(title: "settings".tr()),
            _AccountSettings(account: account, byHand: byHand),
            SizedBox(height: 20),
          ],
        );
      },
    );
  }
}

// The newest balances of an account that is kept by hand, as lines, with the way to the others.
class LastBalances extends StatelessWidget {
  const LastBalances({required this.account, super.key});

  final ExternalAccount account;

  static const int shown = 3;

  @override
  Widget build(BuildContext context) => BalanceCheckWatch(
        accountPk: account.externalAccountPk,
        builder: (context, data) {
          List<BalanceLine> lines = data?.reconciler.lines.lines.reversed.toList() ?? const [];
          if (lines.every((line) => line.row.startOnly)) return SizedBox.shrink();
          return Column(
            key: const ValueKey("external-account-balances"),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: SettingsHeader(title: "balance-history".tr())),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6, top: 8),
                    child: Tappable(
                      key: const ValueKey("external-account-balances-all"),
                      color: Colors.transparent,
                      borderRadius: 10,
                      onTap: () => openBalanceHistoryPage(context, account),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 7),
                        child: TextFont(
                          text: "all".tr(),
                          fontSize: 15,
                          textColor: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              for (BalanceLine line in lines.take(shown)) BalanceHistoryLine(data: data!, line: line),
            ],
          );
        },
      );
}

// "Card · Northbank · •• 4821 · compared with Card": the kind, the institution, the masked number and the
// Cashcaval account, with the circle in its color before its name.
class _HeaderLine extends StatelessWidget {
  const _HeaderLine({required this.account});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    TransactionWallet? wallet =
        Provider.of<AllWallets>(context).indexedByPk[account.walletFk];
    String line = [
      externalAccountKindName(account.kind),
      if ((account.institution ?? "").trim() != "") account.institution!.trim(),
      if ((account.maskedNumber ?? "").trim() != "")
        account.maskedNumber!.trim(),
      if (wallet != null) "external-account-mirrors".tr(),
    ].join(" · ");
    return Padding(
      key: const ValueKey("external-account-header"),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 5,
        children: [
          TextFont(
            text: line,
            fontSize: 14,
            maxLines: 4,
            textColor: externalSecondaryText(context),
          ),
          if (wallet != null)
            LinkedAccountName(
              arrow: false,
              wallet: wallet,
              fontWeight: FontWeight.bold,
              maxLines: 4,
            ),
        ],
      ),
    );
  }
}

// The row that opens the external transactions, with their count.
class _TransactionsRow extends StatefulWidget {
  const _TransactionsRow({required this.account, required this.onlyWithTransactions});

  final ExternalAccount account;
  // Whether the row goes while there are none.
  final bool onlyWithTransactions;

  @override
  State<_TransactionsRow> createState() => _TransactionsRowState();
}

class _TransactionsRowState extends State<_TransactionsRow> {
  late final Stream<int> count = database.externalAccountsDao
      .watchTransactionCount(widget.account.externalAccountPk);
  // The count of the last review queue, for the first frame.
  late final int? lastCount = ReviewStore.of(database)
      .last(accountPk: widget.account.externalAccountPk)
      ?.queues
      .firstOrNull
      ?.queue
      .state
      .transactions
      .length;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: count,
      initialData: lastCount,
      builder: (context, snapshot) {
        int? total = snapshot.data;
        if (widget.onlyWithTransactions && (total ?? 0) == 0) return SizedBox.shrink();
        return SettingsContainer(
          key: const ValueKey("external-account-transactions"),
          title: "external-account-transactions".tr(),
          description: total == null
              ? ""
              : total == 0
              ? "external-account-no-transactions".tr()
              : externalCount("external-account-transaction-count", total),
          icon: externalIcon(
            Icons.receipt_long_outlined,
            Icons.receipt_long_rounded,
          ),
          onTap: () => pushRoute(
            context,
            ExternalTransactionsPage(account: widget.account),
          ),
        );
      },
    );
  }
}

// One row per source with its status line, then Add Source and Upload Statement.
class _SourcesSection extends StatelessWidget {
  const _SourcesSection({required this.account, required this.sources, required this.imports});

  final ExternalAccount account;
  final List<ExternalSource> sources;
  final List<ExternalImport> imports;

  @override
  Widget build(BuildContext context) {
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (ExternalSource source in sources)
            ExternalSourceRow(
              source: source,
              lastImport: latestImportOf(source.externalSourcePk, imports),
            ),
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 18,
              vertical: 8,
            ),
            child: ExternalButtonRow(
              children: [
                Button(
                  key: const ValueKey("external-account-add-source"),
                  label: "external-account-add-source".tr(),
                  expandedLayout: true,
                  onTap: () => openAddSourceSheet(
                    context,
                    account,
                    sources: sources,
                    imports: imports,
                  ),
                ),
                Button(
                  key: const ValueKey("external-account-upload-statement"),
                  label: "external-account-upload-statement".tr(),
                  expandedLayout: true,
                  onTap: () => uploadStatementTo(context, account),
                ),
              ],
            ),
          ),
        ],
    );
  }
}

// Returns a source's status line. A statement source shows its last import's period and totals.
String externalSourceStatusLine(
  ExternalSource source,
  ExternalImport? lastImport,
) {
  if (source.kind == ExternalSourceKind.notification) {
    return notificationSourceStatusLine(source, lastImport);
  }
  if (source.kind == ExternalSourceKind.psd2) return bankSourceStatusLine(source, lastImport);
  if (source.kind == ExternalSourceKind.scan) return scanSourceStatusLine(source, lastImport);
  if (source.kind != ExternalSourceKind.statement) {
    return "external-account-source-unknown".tr();
  }
  if (lastImport == null) return "external-account-no-statements".tr();
  return externalImportSummary(lastImport);
}

// A source of the external account page. A tap opens the source's page.
class ExternalSourceRow extends StatelessWidget {
  const ExternalSourceRow({
    required this.source,
    required this.lastImport,
    super.key,
  });

  final ExternalSource source;
  final ExternalImport? lastImport;

  @override
  Widget build(BuildContext context) {
    bool statements = source.kind == ExternalSourceKind.statement;
    bool opens = statements ||
        source.kind == ExternalSourceKind.notification ||
        source.kind == ExternalSourceKind.scan ||
        source.kind == ExternalSourceKind.psd2;
    if (source.kind != ExternalSourceKind.notification || source.deviceId != clientID) {
      return _row(context, opens, statements, externalSourceStatusLine(source, lastImport));
    }
    // Android or the user can take the access back while the app is closed.
    return NotificationAccessWatch(
      builder: (context, access) => _row(
        context,
        opens,
        statements,
        access == false && !source.paused
            ? "notification-access-off".tr()
            : externalSourceStatusLine(source, lastImport),
        warns: access == false && !source.paused,
      ),
    );
  }

  Widget _row(BuildContext context, bool opens, bool statements, String status, {bool warns = false}) {
    return SettingsContainer(
      key: ValueKey("external-source-row-" + source.kind.name),
      title: externalSourceKindName(source.kind),
      description: status,
      descriptionColor: warns ? getColor(context, "warningOrange") : null,
      icon: externalSourceKindIcon(source.kind),
      afterWidget: opens
          ? Icon(
              externalIcon(
                Icons.chevron_right_outlined,
                Icons.chevron_right_rounded,
              ),
              color: Theme.of(context).colorScheme.secondary,
            )
          : null,
      onTap: !opens
          ? null
          : source.kind == ExternalSourceKind.scan
          ? () => openScanSource(context, source)
          : () => pushRoute(
              context,
              statements
                  ? StatementSourcePage(externalSourcePk: source.externalSourcePk)
                  : source.kind == ExternalSourceKind.psd2
                  ? BankSourcePage(externalSourcePk: source.externalSourcePk)
                  : NotificationSourcePage(externalSourcePk: source.externalSourcePk),
            ),
    );
  }
}

// Name, institution, clean slate, posting delay, rename rules and Unlink. Without a source, Add Source takes the place of
// the settings that only bank transactions follow.
class _AccountSettings extends StatelessWidget {
  const _AccountSettings({required this.account, required this.byHand});

  final ExternalAccount account;
  final bool byHand;

  ExternalAccountsDao get dao => database.externalAccountsDao;

  Future<void> editName(BuildContext context) async {
    String? name = await openTextSettingSheet(
      context,
      title: "name-placeholder".tr(),
      initialValue: account.name,
      required: true,
    );
    if (name == null) return;
    await dao.updateAccount(account.copyWith(name: name));
  }

  Future<void> editInstitution(BuildContext context) async {
    String? institution = await openTextSettingSheet(
      context,
      title: "external-account-institution".tr(),
      initialValue: account.institution ?? "",
    );
    if (institution == null) return;
    await dao.updateAccount(
      account.copyWith(
        institution: Value(institution == "" ? null : institution),
      ),
    );
  }

  Future<void> unlink(BuildContext context) async {
    bool unlinked = await openUnlinkAccountSheet(context, account);
    if (unlinked && context.mounted) popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsContainer(
          key: const ValueKey("external-account-name"),
          title: "name-placeholder".tr(),
          description: account.name,
          icon: externalIcon(Icons.edit_outlined, Icons.edit_rounded),
          onTap: () => editName(context),
        ),
        SettingsContainer(
          key: const ValueKey("external-account-institution"),
          title: "external-account-institution".tr(),
          description: account.institution ?? "external-account-not-set".tr(),
          icon: externalIcon(
            Icons.account_balance_outlined,
            Icons.account_balance_rounded,
          ),
          onTap: () => editInstitution(context),
        ),
        CleanSlateSetting(account: account),
        CheckReminderSetting(account: account),
        if (!byHand) PostingDelaySetting(account: account),
        BalanceSettingsRows(account: account, history: !byHand),
        if (byHand)
          SettingsContainer(
            key: const ValueKey("external-account-add-source-row"),
            title: "external-account-add-source".tr(),
            description: "external-account-add-source-kinds".tr(),
            icon: externalIcon(Icons.add_outlined, Icons.add_rounded),
            onTap: () => openAddSourceSheet(context, account),
          )
        else
          RenameRulesAccountRow(externalAccountPk: account.externalAccountPk),
        SettingsContainer(
          key: const ValueKey("external-account-unlink"),
          title: "external-account-unlink".tr(),
          description: "external-account-unlink-description".tr(),
          icon: externalIcon(Icons.link_off_outlined, Icons.link_off_rounded),
          onTap: () => unlink(context),
        ),
      ],
    );
  }
}

// The clean slate that applies: its day and balance. A tap opens it to change or delete it, or sets one while
// the account has none.
class CleanSlateSetting extends StatelessWidget {
  const CleanSlateSetting({required this.account, super.key});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    return BalanceCheckWatch(
      accountPk: account.externalAccountPk,
      builder: (context, data) {
        BalanceLine? slate = data?.reconciler.lines.slate;
        return SettingsContainer(
          key: const ValueKey("external-account-clean-slate"),
          title: "clean-slate".tr(),
          description: data == null
              ? ""
              : slate == null
                  ? "external-account-not-set".tr()
                  : [
                      slateWhenText(slate.row),
                      slate.row.startOnly
                          ? "slate-no-balance".tr()
                          : balanceMoney(context, account, slate.balance),
                    ].join(" • "),
          icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
          onTap: () => openCleanSlateSheet(
            context,
            account,
            editing: slate?.row.key,
          ),
        );
      },
    );
  }
}

// The posting delay: the user's number of days, or Automatic with the value learned from the
// account's rows.
class PostingDelaySetting extends StatefulWidget {
  const PostingDelaySetting({required this.account, super.key});

  final ExternalAccount account;

  @override
  State<PostingDelaySetting> createState() => _PostingDelaySettingState();
}

class _PostingDelaySettingState extends State<PostingDelaySetting> {
  int? learned;

  @override
  void initState() {
    super.initState();
    loadLearned();
  }

  @override
  void didUpdateWidget(PostingDelaySetting oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) loadLearned();
  }

  // Reads the delay the merge uses while the user set none.
  Future<void> loadLearned() async {
    if (widget.account.postingDelayDays != null) return;
    int days = (await ExternalImporter(database).contextFor(widget.account))
        .postingDelayDays;
    if (mounted) setState(() => learned = days);
  }

  Future<void> choose() async {
    dynamic choice = await openBottomSheet(
      context,
      PostingDelaySheet(current: widget.account.postingDelayDays),
    );
    if (choice is! (int?,)) return;
    await database.externalAccountsDao.updateAccount(
      widget.account.copyWith(postingDelayDays: Value(choice.$1)),
    );
  }

  @override
  Widget build(BuildContext context) {
    int? days = widget.account.postingDelayDays;
    return SettingsContainer(
      key: const ValueKey("external-account-posting-delay"),
      title: "external-account-posting-delay".tr(),
      description: days != null
          ? externalCount("external-account-days", days)
          : learned == null
          ? "external-account-automatic".tr()
          : "external-account-posting-delay-automatic".tr(
              args: [learned.toString()],
            ),
      icon: externalIcon(Icons.schedule_outlined, Icons.schedule_rounded),
      onTap: choose,
    );
  }
}

// The day counts the posting delay offers besides Automatic.
const List<int> postingDelayChoices = [0, 1, 2, 3, 4, 5, 6, 7, 10, 14];

// Picks the posting delay. Pops a one-value record: the days, or null for Automatic.
class PostingDelaySheet extends StatelessWidget {
  const PostingDelaySheet({required this.current, super.key});

  final int? current;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "external-account-posting-delay".tr(),
      subtitle: "external-account-posting-delay-help".tr(),
      child: SelectChips<int?>(
        items: [null, ...postingDelayChoices],
        getLabel: (days) => days == null
            ? "external-account-automatic".tr()
            : externalCount("external-account-days", days),
        getSelected: (days) => days == current,
        onSelected: (days) => popRoute(context, (days,)),
        allowMultipleSelected: false,
        wrapped: true,
        padding: EdgeInsetsDirectional.zero,
      ),
    );
  }
}

// Asks for one line of text and returns it trimmed, or null when the user closed the sheet. With
// `required`, an empty value can't be saved.
Future<String?> openTextSettingSheet(
  BuildContext context, {
  required String title,
  required String initialValue,
  bool required = false,
}) async {
  dynamic value = await openBottomSheet(
    context,
    popupWithKeyboard: true,
    _TextSettingSheet(
      title: title,
      initialValue: initialValue,
      required: required,
    ),
  );
  return value is String ? value : null;
}

class _TextSettingSheet extends StatefulWidget {
  const _TextSettingSheet({
    required this.title,
    required this.initialValue,
    required this.required,
  });

  final String title;
  final String initialValue;
  final bool required;

  @override
  State<_TextSettingSheet> createState() => _TextSettingSheetState();
}

class _TextSettingSheetState extends State<_TextSettingSheet> {
  late final TextEditingController controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  bool get canSave => !widget.required || controller.text.trim() != "";

  void save() {
    if (!canSave) return;
    String text = controller.text.trim();
    popRoute(context, text.substring(0, min(text.length, NAME_LIMIT)));
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: widget.title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextInput(
            key: const ValueKey("external-text-setting"),
            labelText: widget.title,
            controller: controller,
            autoFocus: true,
            padding: EdgeInsetsDirectional.zero,
            onSubmitted: (_) => save(),
            onChanged: (_) => setState(() {}),
          ),
          SizedBox(height: 12),
          Button(label: "save".tr(), disabled: !canSave, onTap: save),
        ],
      ),
    );
  }
}
