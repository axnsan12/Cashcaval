import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/modified/reorderable_list.dart';
import 'package:budget/pages/external/externalAccountPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/linkExternalAccountSheet.dart';
import 'package:budget/struct/external/statementFiles.dart' show statementExtensionOf;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/tabStreamBuilder.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart' hide ReorderableDragStartListener;

// The external account's cards and rows outside its own pages: the list of EA-04, the status card
// of the account page (EA-01) and the row of the account editor (EA-02). Each shows the balance
// check's state in one line, or the last statement while the balance can't be checked.

// Returns the colour of secondary text on the external account pages.
Color externalSecondaryText(BuildContext context) => getColor(context, "textLight");

IconData externalLinkIcon() =>
    externalIcon(Icons.link_outlined, Icons.link_rounded);

// Returns the account's status line: its last statement's period, or that it has none yet.
String externalAccountStatusLine(
  List<ExternalSource> sources,
  List<ExternalImport> imports,
) {
  ExternalSource? statements = sources
      .where((s) => s.kind == ExternalSourceKind.statement)
      .firstOrNull;
  ExternalImport? last = statements == null
      ? null
      : latestImportOf(statements.externalSourcePk, imports);
  if (last == null) return "external-account-no-statements".tr();
  return "external-account-last-statement".tr(
    args: [formatExternalPeriod(last.periodStart, last.periodEnd)],
  );
}

// Returns what an account's card says while no balance is known. An account that is filled by hand waits for a balance and
// not for a statement.
String _statusWithoutBalance(
  List<ExternalSource> sources,
  List<ExternalImport> imports,
) =>
    sources.isEmpty
        ? "external-home-no-balance".tr()
        : externalAccountStatusLine(sources, imports);

// Returns the extension of the account's last statement, for its badge.
String? externalStatementExtension(
  List<ExternalSource> sources,
  List<ExternalImport> imports,
) {
  for (ExternalSource source in sources) {
    if (source.kind != ExternalSourceKind.statement) continue;
    return statementExtensionOf(
      latestImportOf(source.externalSourcePk, imports),
    );
  }
  return null;
}

// Returns the bank or service of an account, or null when the user gave none.
String? institutionOf(ExternalAccount? account) {
  String name = (account?.institution ?? "").trim();
  return name == "" ? null : name;
}

// The bank or service of an account, as the second line of a row. Null when the user gave none.
Widget? institutionLine(BuildContext context, ExternalAccount account) => switch (institutionOf(account)) {
      null => null,
      String name => TextFont(text: name, fontSize: 13, maxLines: 2, textColor: externalSecondaryText(context)),
    };

// "● Card  Northbank": the name of a shadow account on a card, with its bank beside it. `after` stands behind them.
class ShadowAccountTitle extends StatelessWidget {
  const ShadowAccountTitle({required this.account, this.after = const [], super.key});

  final ExternalAccount account;
  final List<Widget> after;

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          AccountText(
            text: shadowAccountText(context, account),
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
          if (institutionOf(account) case String institution)
            BesideLabel(
              labelSize: 16,
              textSize: 14,
              child: TextFont(
                text: institution,
                fontSize: 14,
                maxLines: 2,
                textColor: externalSecondaryText(context),
              ),
            ),
          ...after,
        ],
      );
}

Stream<ExternalAccount?> watchLinkedAccount(String walletPk) =>
    database.externalAccountsDao.watchAccountOfWallet(walletPk);

// Builds with the keys of the Cashcaval accounts that an external account is linked to, and with null until they are
// loaded.
class LinkedWalletsWatch extends StatefulWidget {
  const LinkedWalletsWatch({required this.builder, super.key});

  final Widget Function(BuildContext context, Set<String>? walletPks) builder;

  @override
  State<LinkedWalletsWatch> createState() => _LinkedWalletsWatchState();
}

class _LinkedWalletsWatchState extends State<LinkedWalletsWatch> {
  late final Stream<List<ExternalAccount>> accounts = database.externalAccountsDao.watchAccounts();

  @override
  Widget build(BuildContext context) => TabStreamBuilder<List<ExternalAccount>>(
        stream: accounts,
        builder: (context, snapshot) => widget.builder(
          context,
          snapshot.hasData ? {for (ExternalAccount a in snapshot.data!) a.walletFk} : null,
        ),
      );
}

// Builds with the sources that the user set up for an account and their applied imports, the latest period
// first, and builds again when either changes.
class ExternalAccountWatch extends StatefulWidget {
  const ExternalAccountWatch({
    required this.accountPk,
    required this.builder,
    this.initialSources,
    this.initialImports,
    super.key,
  });

  final String accountPk;
  // The lists the caller already has. The first frame shows them instead of empty lists.
  final List<ExternalSource>? initialSources;
  final List<ExternalImport>? initialImports;
  final Widget Function(
    BuildContext context,
    List<ExternalSource> sources,
    List<ExternalImport> imports,
  )
  builder;

  @override
  State<ExternalAccountWatch> createState() => _ExternalAccountWatchState();
}

class _ExternalAccountWatchState extends State<ExternalAccountWatch> {
  late Stream<List<ExternalSource>> sources;
  late Stream<List<ExternalImport>> imports;

  @override
  void initState() {
    super.initState();
    watch();
  }

  @override
  void didUpdateWidget(ExternalAccountWatch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accountPk != widget.accountPk) watch();
  }

  void watch() {
    sources = database.externalAccountsDao.watchSources(widget.accountPk);
    imports = database.externalAccountsDao.watchAccountImports(
      widget.accountPk,
    );
  }

  @override
  Widget build(BuildContext context) {
    return TabStreamBuilder<List<ExternalSource>>(
      stream: sources,
      initialData: widget.initialSources,
      builder: (context, sourcesSnapshot) =>
          TabStreamBuilder<List<ExternalImport>>(
            stream: imports,
            initialData: widget.initialImports,
            builder: (context, importsSnapshot) => widget.builder(
              context,
              [
                for (ExternalSource s in sourcesSnapshot.data ?? const <ExternalSource>[])
                  if (s.kind != ExternalSourceKind.manual) s,
              ],
              importsSnapshot.data ?? const [],
            ),
          ),
    );
  }
}

// The badges of an account's sources.
class ExternalAccountBadges extends StatelessWidget {
  const ExternalAccountBadges({
    required this.sources,
    required this.imports,
    super.key,
  });

  final List<ExternalSource> sources;
  final List<ExternalImport> imports;

  @override
  Widget build(BuildContext context) {
    return ExternalSourceBadges(
      sourceKinds: externalSourceKindBits(sources),
      statementExtension: externalStatementExtension(sources, imports),
    );
  }
}

// One thing that a sheet says will happen: an icon and a few words.
class ExternalFact extends StatelessWidget {
  const ExternalFact({required this.icon, required this.color, required this.text, super.key});

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 5, top: 5),
      child: Row(
        children: [
          Icon(icon, size: MediaQuery.textScalerOf(context).scale(20), color: color),
          SizedBox(width: 10),
          Expanded(child: AccountText(text: text, fontSize: 15, maxLines: 6)),
        ],
      ),
    );
  }
}

// Lays buttons out in one row of equal widths, or in a column once large text would squeeze their
// labels.
class ExternalButtonRow extends StatelessWidget {
  const ExternalButtonRow({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.textScalerOf(context).scale(14) / 14 > 1.3) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(height: 8),
            children[i],
          ],
        ],
      );
    }
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(width: 8),
            Expanded(child: children[i]),
          ],
        ],
      ),
    );
  }
}

// A card of the external account list (EA-04): the name, the bank, the source badges and the status line. A tap opens the
// account's page.
class ExternalAccountCard extends StatelessWidget {
  const ExternalAccountCard({required this.account, this.reorderIndex, super.key});

  final ExternalAccount account;
  // The card's place in a list that the user can reorder. Adds the drag handle at the end of the card.
  final int? reorderIndex;

  @override
  Widget build(BuildContext context) {
    return ExternalAccountWatch(
      accountPk: account.externalAccountPk,
      builder: (context, sources, imports) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 13,
          vertical: 5,
        ),
        child: Tappable(
          key: ValueKey("external-account-card-" + account.externalAccountPk),
          color: getColor(context, "lightDarkAccentHeavyLight"),
          borderRadius: 15,
          onTap: () => pushRoute(
            context,
            ExternalAccountPage(
              externalAccountPk: account.externalAccountPk,
              initialAccount: account,
            ),
          ),
          child: _withHandle(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ShadowAccountTitle(
                  account: account,
                  after: [ExternalAccountBadges(sources: sources, imports: imports)],
                ),
                SizedBox(height: 5),
                BalanceCheckLine(
                  account: account,
                  fallback: _statusWithoutBalance(sources, imports),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // The handle takes the full height of the card, as in Edit Accounts. Its bars end as far from the edge as the text
  // starts from the other one.
  Widget _withHandle(Widget content) {
    if (reorderIndex == null) {
      return Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 16, vertical: 13),
        child: content,
      );
    }
    return Stack(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: 16,
            end: _handleWidth + _handleMargin,
            top: 13,
            bottom: 13,
          ),
          child: content,
        ),
        PositionedDirectional(
          top: 0,
          bottom: 0,
          end: _handleMargin,
          child: ReorderableDragStartListener(
            index: reorderIndex!,
            child: Tappable(
              key: ValueKey("external-account-handle-" + account.externalAccountPk),
              color: Colors.transparent,
              borderRadius: 15,
              onTap: () {},
              child: SizedBox(
                width: _handleWidth,
                child: Center(
                  child: Icon(
                    externalIcon(Icons.drag_handle_outlined, Icons.drag_handle_rounded),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  static const double _handleWidth = 40;
  static const double _handleMargin = 4;
}

// The status card under the totals of a linked account's page (EA-01): the external account, its
// source badges and its last statement. A tap opens the external account's page. While no external account is
// linked, it offers to link one.
class ExternalAccountStatusCard extends StatefulWidget {
  const ExternalAccountStatusCard({required this.wallet, super.key});

  final TransactionWallet wallet;

  @override
  State<ExternalAccountStatusCard> createState() =>
      _ExternalAccountStatusCardState();
}

class _ExternalAccountStatusCardState extends State<ExternalAccountStatusCard> {
  late Stream<ExternalAccount?> account = watchLinkedAccount(widget.wallet.walletPk);

  @override
  void didUpdateWidget(ExternalAccountStatusCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wallet.walletPk != widget.wallet.walletPk) {
      account = watchLinkedAccount(widget.wallet.walletPk);
    }
  }

  @override
  Widget build(BuildContext context) {
    // The last review knows already which accounts are linked, so the page of the Cashcaval account opens with the
    // card or the offer.
    ReviewQueues? known = ReviewStore.of(database).last(walletPk: widget.wallet.walletPk);
    return TabStreamBuilder<ExternalAccount?>(
      stream: account,
      initialData: known?.queues.firstOrNull?.account,
      builder: (context, snapshot) {
        ExternalAccount? linked = snapshot.data;
        if (linked == null && known == null && snapshot.connectionState == ConnectionState.waiting) {
          return SizedBox.shrink();
        }
        return Padding(
          padding: EdgeInsetsDirectional.only(
            start: 13 + getHorizontalPaddingConstrained(context),
            end: 13 + getHorizontalPaddingConstrained(context),
            top: 10,
          ),
          child: linked == null
              ? ExternalLinkOffer(
                  key: const ValueKey("external-account-link-offer"),
                  onLink: () => openLinkExternalAccountSheet(context, widget.wallet),
                )
              : _StatusCardBody(account: linked),
        );
      },
    );
  }
}

// "Shadow Account · Northbank", where the page belongs to the Cashcaval account and shows the name already.
String _titleOnOwnPage(ExternalAccount account) =>
    ["external-account".tr(), ?institutionOf(account)].join(" · ");

class _StatusCardBody extends StatelessWidget {
  const _StatusCardBody({required this.account});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    return ExternalAccountWatch(
      accountPk: account.externalAccountPk,
      builder: (context, sources, imports) => Tappable(
        key: const ValueKey("external-account-status-card"),
        color: Theme.of(context).colorScheme.secondaryContainer
            .withValues(alpha: 0.6),
        borderRadius: 15,
        onTap: () => pushRoute(
          context,
          ExternalAccountPage(
            externalAccountPk: account.externalAccountPk,
            initialAccount: account,
          ),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 15,
            vertical: 12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(
                    externalLinkIcon(),
                    size: 20,
                    color: Theme.of(context).colorScheme.secondary,
                  ),
                  TextFont(
                    text: _titleOnOwnPage(account),
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    maxLines: 3,
                  ),
                  ExternalAccountBadges(sources: sources, imports: imports),
                ],
              ),
              SizedBox(height: 4),
              BalanceCheckLine(
                account: account,
                fallback: _statusWithoutBalance(sources, imports),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// An outlined row, drawn like the account editor's Merge Account row, with room for badges under the
// title.
class ExternalOutlinedRow extends StatelessWidget {
  const ExternalOutlinedRow({
    required this.icon,
    required this.title,
    required this.onTap,
    this.description,
    this.trailing,
    this.endPadding = 8,
    super.key,
  });

  final IconData icon;
  final String title;
  final Widget? description;
  final Widget? trailing;
  // The room after `trailing`. An icon brings some of its own.
  final double endPadding;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      onTap: onTap,
      color: Colors.transparent,
      borderRadius: 10,
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(
            color: appStateSettings["materialYou"] == true
                ? Theme.of(context).colorScheme.secondary.withValues(alpha: 0.5)
                : getColor(context, "lightDarkAccentHeavy"),
            width: 2,
          ),
          borderRadius: BorderRadiusDirectional.circular(10),
        ),
        padding: EdgeInsetsDirectional.only(
          start: 13,
          end: endPadding,
          top: 12,
          bottom: 12,
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 25,
              color: Theme.of(context).colorScheme.secondary,
            ),
            SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AccountText(text: title, fontSize: 16, maxLines: 3),
                  if (description != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(top: 3),
                      child: description!,
                    ),
                ],
              ),
            ),
            if (trailing != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 8),
                child: trailing!,
              ),
          ],
        ),
      ),
    );
  }
}

// Says that an account has no external account, and offers to link one: on the account's page (EA-01) and in its
// editor (EA-02).
class ExternalLinkOffer extends StatelessWidget {
  const ExternalLinkOffer({required this.onLink, super.key});

  final VoidCallback onLink;

  @override
  Widget build(BuildContext context) {
    return ExternalOutlinedRow(
      icon: externalLinkIcon(),
      title: "external-account".tr(),
      description: TextFont(
        text: "external-account-not-linked".tr(),
        fontSize: 13,
        maxLines: 5,
        textColor: externalSecondaryText(context),
      ),
      trailing: Button(
        label: "add".tr(),
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 14,
          vertical: 9,
        ),
        onTap: onLink,
      ),
      endPadding: 13,
      onTap: onLink,
    );
  }
}

// The External Account row of the account editor (EA-02). Not linked, it explains the feature and
// offers Link. Linked, it shows the external account's bank and sources and opens its page.
// `saveWallet` saves the editor's changes and returns the account as saved, before the link sheet
// reads its name and currency.
class ExternalAccountWalletRow extends StatefulWidget {
  const ExternalAccountWalletRow({
    required this.walletPk,
    required this.saveWallet,
    super.key,
  });

  final String walletPk;
  final Future<TransactionWallet> Function() saveWallet;

  @override
  State<ExternalAccountWalletRow> createState() =>
      _ExternalAccountWalletRowState();
}

class _ExternalAccountWalletRowState extends State<ExternalAccountWalletRow> {
  late Stream<ExternalAccount?> account = watchLinkedAccount(widget.walletPk);

  @override
  void didUpdateWidget(ExternalAccountWalletRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.walletPk != widget.walletPk) {
      account = watchLinkedAccount(widget.walletPk);
    }
  }

  Future<void> link() async {
    TransactionWallet wallet = await widget.saveWallet();
    if (!mounted) return;
    await openLinkExternalAccountSheet(context, wallet);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const ValueKey("external-account-wallet-row"),
      padding: const EdgeInsetsDirectional.only(start: 24, end: 24, bottom: 10),
      child: TabStreamBuilder<ExternalAccount?>(
        stream: account,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return SizedBox.shrink();
          }
          ExternalAccount? linked = snapshot.data;
          return linked == null ? ExternalLinkOffer(onLink: link) : _LinkedWalletRow(account: linked);
        },
      ),
    );
  }
}

class _LinkedWalletRow extends StatelessWidget {
  const _LinkedWalletRow({required this.account});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    return ExternalAccountWatch(
      accountPk: account.externalAccountPk,
      builder: (context, sources, imports) => ExternalOutlinedRow(
        icon: externalLinkIcon(),
        title: _titleOnOwnPage(account),
        description: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExternalAccountBadges(sources: sources, imports: imports),
            SizedBox(height: 3),
            BalanceCheckLine(
              account: account,
              fallback: _statusWithoutBalance(sources, imports),
              fontSize: 13,
            ),
          ],
        ),
        trailing: Icon(
          externalIcon(
            Icons.chevron_right_outlined,
            Icons.chevron_right_rounded,
          ),
          color: Theme.of(context).colorScheme.secondary,
        ),
        onTap: () => pushRoute(
          context,
          ExternalAccountPage(
            externalAccountPk: account.externalAccountPk,
            initialAccount: account,
          ),
        ),
      ),
    );
  }
}
