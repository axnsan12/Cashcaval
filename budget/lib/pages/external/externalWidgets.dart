import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/compositeTransactions.dart' show ResolvedEntry;
import 'package:budget/struct/currencyFunctions.dart' show amountRatioToPrimaryCurrency;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionEntry/transactionEntryTag.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Names, icons and badges shared by the external account screens
// (docs/features/mockups/external-accounts.html).

IconData externalIcon(IconData outlined, IconData rounded) =>
    appStateSettings["outlinedIcons"] == true ? outlined : rounded;

String externalAccountKindName(ExternalAccountKind kind) => switch (kind) {
  ExternalAccountKind.bankAccount => "external-kind-bank-account".tr(),
  ExternalAccountKind.card => "external-kind-card".tr(),
  ExternalAccountKind.other => "external-kind-other".tr(),
};

// The name of a source kind in lists and settings: "Statements", "Bank connection".
String externalSourceKindName(ExternalSourceKind kind) => switch (kind) {
  ExternalSourceKind.statement => "external-source-statements".tr(),
  ExternalSourceKind.psd2 => "external-source-bank".tr(),
  ExternalSourceKind.notification => "external-source-notifications".tr(),
  ExternalSourceKind.scan => "external-source-scan".tr(),
  ExternalSourceKind.api => "external-source-api".tr(),
  ExternalSourceKind.manual => "external-source-manual".tr(),
};

IconData externalSourceKindIcon(ExternalSourceKind kind) => switch (kind) {
  ExternalSourceKind.statement => externalIcon(
    Icons.description_outlined,
    Icons.description_rounded,
  ),
  ExternalSourceKind.psd2 => externalIcon(
    Icons.account_balance_outlined,
    Icons.account_balance_rounded,
  ),
  ExternalSourceKind.notification => externalIcon(
    Icons.notifications_outlined,
    Icons.notifications_rounded,
  ),
  ExternalSourceKind.scan => externalIcon(
    Icons.document_scanner_outlined,
    Icons.document_scanner_rounded,
  ),
  ExternalSourceKind.api => externalIcon(Icons.api_outlined, Icons.api_rounded),
  ExternalSourceKind.manual => externalIcon(Icons.edit_outlined, Icons.edit_rounded),
};

// The short label of a source's badge. A statement source shows the file type of its statements:
// PDF, CSV or XLSX, and "Statement" before its first import.
String externalSourceBadgeLabel(
  ExternalSourceKind kind, {
  String? statementExtension,
}) => switch (kind) {
  ExternalSourceKind.statement => switch (statementExtension) {
    ".csv" => "CSV",
    ".xlsx" => "XLSX",
    ".pdf" => "PDF",
    _ => "external-badge-statement".tr(),
  },
  ExternalSourceKind.psd2 => "external-badge-bank".tr(),
  ExternalSourceKind.notification => "external-badge-notification".tr(),
  ExternalSourceKind.scan => "external-badge-scan".tr(),
  ExternalSourceKind.api => "API",
  ExternalSourceKind.manual => "external-source-manual".tr(),
};

Color externalSourceColor(ExternalSourceKind kind) => switch (kind) {
  ExternalSourceKind.psd2 => const Color(0xFF4F7FD0),
  ExternalSourceKind.notification => const Color(0xFFC9962E),
  ExternalSourceKind.statement => const Color(0xFF4E9A5B),
  ExternalSourceKind.scan => const Color(0xFF8E63C9),
  ExternalSourceKind.api => const Color(0xFF3E9C9C),
  ExternalSourceKind.manual => const Color(0xFF8A8F98),
};

// One source's badge: Bank, Notif, PDF, CSV, XLSX, Scan, API or By hand in the source's colour.
class ExternalSourceBadge extends StatelessWidget {
  const ExternalSourceBadge({
    required this.kind,
    required this.statementExtension,
    super.key,
  });

  final ExternalSourceKind kind;
  // The file type of the account's statements. Null before the first one.
  final String? statementExtension;

  @override
  Widget build(BuildContext context) {
    return TransactionTag(
      color: externalSourceColor(kind),
      name: externalSourceBadgeLabel(kind, statementExtension: statementExtension),
      margin: const EdgeInsetsDirectional.only(end: 3),
    );
  }
}

// The badges of every kind set in `sourceKinds`, a bit per ExternalSourceKind, in the kinds' order.
class ExternalSourceBadges extends StatelessWidget {
  const ExternalSourceBadges({
    required this.sourceKinds,
    required this.statementExtension,
    super.key,
  });

  final int sourceKinds;
  final String? statementExtension;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      runSpacing: 2,
      children: [
        for (ExternalSourceKind kind in externalSourceKindsOf(sourceKinds))
          ExternalSourceBadge(kind: kind, statementExtension: statementExtension),
      ],
    );
  }
}

List<ExternalSourceKind> externalSourceKindsOf(int sourceKinds) => [
  for (ExternalSourceKind kind in ExternalSourceKind.values)
    if (sourceKinds & (1 << kind.index) != 0) kind,
];

// "Oct 6 – Nov 5, 2026": a statement's period. The year shows once, on the end, unless the
// period spans two years.
String formatExternalPeriod(DateTime start, DateTime end) {
  bool sameYear = start.year == end.year;
  return getWordedDateShort(start, includeYear: !sameYear, showTodayTomorrow: false) +
      " – " +
      getWordedDateShort(end, includeYear: true, showTodayTomorrow: false);
}

// The extension of the file an import read, for a statement source's badge.
String? statementExtensionOf(ExternalImport? import) {
  String name = (import?.fileName ?? "").toLowerCase();
  int dot = name.lastIndexOf(".");
  return dot < 0 ? null : name.substring(dot);
}

// Returns the extension of an account's last statement, for the badges of its transactions.
Future<String?> lastStatementExtension(FinanceDatabase db, String accountPk) async =>
    statementExtensionOf(await db.externalAccountsDao
        .watchLastImportOfKind(accountPk, ExternalSourceKind.statement)
        .first);

// Returns the bits of the kinds of `sources`, a bit per ExternalSourceKind, as ExternalSourceBadges
// reads them.
int externalSourceKindBits(Iterable<ExternalSource> sources) =>
    sources.fold(0, (bits, source) => bits | (1 << source.kind.index));

// Returns a count's text: the key's "-one" form for 1, and the key with the count otherwise.
String externalCount(String key, int count) =>
    count == 1 ? (key + "-one").tr() : key.tr(args: [count.toString()]);

// Returns "totals ✓", "totals ✗" or "totals not verified" for an import's totals check, and null
// for a statement that states no totals.
String? externalTotalsLabel(ExternalTotalsCheck check) => switch (check) {
  ExternalTotalsCheck.passed => "external-account-totals-ok".tr(),
  ExternalTotalsCheck.failed => "external-account-totals-failed".tr(),
  ExternalTotalsCheck.acceptedByUser => "external-account-totals-not-verified".tr(),
  ExternalTotalsCheck.notApplicable => null,
};

// Returns an import's period with its totals check: "Oct 6 – Nov 5, 2026 · totals ✓".
String externalImportSummary(ExternalImport import) => [
  formatExternalPeriod(import.periodStart, import.periodEnd),
  externalTotalsLabel(import.totalsCheck),
].whereType<String>().join(" · ");

// Returns the latest import of a source among `imports`, which come with the latest period first.
ExternalImport? latestImportOf(String sourcePk, List<ExternalImport> imports) =>
    imports.where((i) => i.externalSourceFk == sourcePk).firstOrNull;

// Returns the fill of a card without an outline.
Color externalCardFill(BuildContext context) => appStateSettings["materialYou"] == true
    ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.5)
    : getColor(context, "canvasContainer");

// A rounded card on the external account pages. With `borderColor`, an outlined card for a
// warning.
class ExternalCard extends StatelessWidget {
  const ExternalCard({required this.child, this.borderColor, this.onTap, super.key});

  final Widget child;
  final Color? borderColor;
  // Makes the whole card tappable.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Color? fill = borderColor != null ? null : externalCardFill(context);
    Widget content = Container(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 12),
      decoration: BoxDecoration(
        color: onTap == null ? fill : null,
        border: borderColor == null ? null : Border.all(color: borderColor!, width: 1.2),
        borderRadius: BorderRadius.circular(15),
      ),
      child: child,
    );
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      child: onTap == null
          ? content
          : Tappable(
              color: fill ?? Colors.transparent,
              borderRadius: 15,
              onTap: onTap,
              child: content,
            ),
    );
  }
}

// The title of a section whose content starts at the page's edge, such as cards, plain rows and text
// fields. `SettingsHeader` is for sections of settings with icons, and stands above their titles.
class ExternalSectionHeader extends StatelessWidget {
  const ExternalSectionHeader({required this.title, super.key});

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 15, 18, 7),
        child: TextFont(
          text: title,
          fontSize: 15,
          fontWeight: FontWeight.bold,
          maxLines: 2,
          textColor: Theme.of(context).colorScheme.primary,
        ),
      );
}

// The last row of a source's page. It asks before it removes the source.
class RemoveSourceRow extends StatelessWidget {
  const RemoveSourceRow({required this.onTap, this.description, super.key});

  final String? description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 6),
        child: SettingsContainer(
          title: "statement-source-remove".tr(),
          description: description,
          icon: externalIcon(Icons.delete_outline_rounded, Icons.delete_rounded),
          isOutlined: true,
          onTap: onTap,
        ),
      );
}

// Formats an amount of an external account with every decimal of its Cashcaval account: "−84.00",
// "+5,200.00". `plus` adds the sign to amounts above zero, and `symbol` the currency.
String externalAmountText(
  BuildContext context,
  double amount, {
  required ExternalAccount account,
  bool plus = true,
  bool symbol = true,
}) {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  return _accountAmountText(wallets, amount, account, plus: plus, symbol: symbol);
}

String _accountAmountText(
  AllWallets wallets,
  double amount,
  ExternalAccount account, {
  bool plus = true,
  bool symbol = true,
}) =>
    signedMoneyText(
      wallets,
      amount,
      currency: symbol ? account.currency : null,
      decimals: wallets.indexedByPk[account.walletFk]?.decimals ?? 2,
      plus: plus,
    );

// Formats an amount in another currency, as a source stated it: "−€12.00".
String externalOriginalAmountText(BuildContext context, double amount, String currency) => signedMoneyText(
      Provider.of<AllWallets>(context, listen: false),
      amount,
      currency: currency,
      plus: false,
    );

// The amount that a bank row shows, and its currency: in the account's currency, else as its source stated it.
// Null when no source gave one.
(double, String)? externalRowAmount(ExternalTransaction x, ExternalAccount account) =>
    switch ((x.amount, x.originalAmount, x.originalCurrency)) {
      (double amount, _, _) => (amount, account.currency),
      (_, double amount, String currency) => (amount, currency.toLowerCase()),
      _ => null,
    };

// Formats the amount that a bank row shows: "−lei84.00", or "−€12.00" while its amount in the account's
// currency isn't known. A dash stands for no amount at all.
String externalRowAmountText(
  BuildContext context,
  ExternalTransaction x, {
  required ExternalAccount account,
}) =>
    bankRowAmountText(Provider.of<AllWallets>(context, listen: false), x, account);

// Formats the amount of a bank row like externalRowAmountText, for code without a context.
String bankRowAmountText(AllWallets wallets, ExternalTransaction x, ExternalAccount account) =>
    switch (externalRowAmount(x, account)) {
      null => "–",
      (double amount, _) when x.amount != null => _accountAmountText(wallets, amount, account),
      (double amount, String currency) => signedMoneyText(wallets, amount, currency: currency, plus: false),
    };

// Formats what a bank row is worth to a new transaction: "−lei84.00", or "−€12.00 · ≈ −lei59.62" when
// `amount` is an estimate.
String externalWorthText(
  BuildContext context,
  ExternalTransaction x,
  double amount, {
  required ExternalAccount account,
}) =>
    [
      externalRowAmountText(context, x, account: account),
      if (x.amount == null) "≈\u00a0" + externalAmountText(context, amount, account: account),
    ].join(" · ");

// Formats what a Cashcaval entry says its account paid: "−lei61.18", or "≈ −lei59.64" for an estimate.
String entryAmountText(BuildContext context, ResolvedEntry entry, {required ExternalAccount account}) =>
    (entry.estimated ? "≈\u00a0" : "") + externalAmountText(context, entry.total, account: account);

// Formats what an entry in another currency paid, "−€12.00". Null for one in its account's currency.
String? entryOriginalText(BuildContext context, ResolvedEntry entry) =>
    entry.originalAmount == null || entry.originalCurrency == null
        ? null
        : externalOriginalAmountText(context, entry.originalAmount!, entry.originalCurrency!);

// The colour of a bank row's amount: money that went out, or came in.
Color externalRowAmountColor(BuildContext context, ExternalTransaction x) => getColor(
      context,
      (x.amount ?? x.originalAmount ?? 0) < 0 ? "expenseAmount" : "incomeAmount",
    );

// What bank rows add up to, each with the amount that it shows.
class ExternalRowsTotal {
  const ExternalRowsTotal(this.value, this.format);
  final double value;
  // Formats an amount in the currency of the total.
  final String Function(double amount) format;

  String get text => format(value);
}

// Returns the total of bank rows, or null when one of them has no amount at all. One currency stays as it is.
// Several add up in the primary currency, as in a list of transactions.
ExternalRowsTotal? externalRowsTotal(
  BuildContext context,
  List<(ExternalTransaction, ExternalAccount)> rows,
) {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: false);
  List<(double, String)> amounts = [];
  for ((ExternalTransaction, ExternalAccount) row in rows) {
    (double, String)? amount = externalRowAmount(row.$1, row.$2);
    if (amount == null) return null;
    amounts.add(amount);
  }
  Set<String> currencies = {for ((double, String) a in amounts) a.$2};
  if (currencies.length != 1) {
    return ExternalRowsTotal(
      amounts.fold(0, (sum, a) => sum + a.$1 * amountRatioToPrimaryCurrency(wallets, a.$2)),
      (total) => convertToMoney(wallets, total),
    );
  }
  ExternalAccount? account = [
    for ((ExternalTransaction, ExternalAccount) row in rows)
      if (row.$2.currency == currencies.single) row.$2,
  ].firstOrNull;
  return ExternalRowsTotal(
    amounts.fold(0, (sum, a) => sum + a.$1),
    (total) => account == null
        ? externalOriginalAmountText(context, total, currencies.single)
        : externalAmountText(context, total, account: account, plus: false),
  );
}

// A row with `leading` on the left and `trailing`, usually an amount, flush right. The trailing side
// takes at most `trailingShare` of the width and wraps beyond it, so large text never overflows.
class ExternalAmountRow extends StatelessWidget {
  const ExternalAmountRow({
    required this.leading,
    required this.trailing,
    this.trailingShare = 0.45,
    this.crossAxisAlignment = CrossAxisAlignment.start,
    super.key,
  });

  final Widget leading;
  final Widget trailing;
  final double trailingShare;
  final CrossAxisAlignment crossAxisAlignment;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        crossAxisAlignment: crossAxisAlignment,
        children: [
          Expanded(child: leading),
          SizedBox(width: 10),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * trailingShare),
            child: trailing,
          ),
        ],
      ),
    );
  }
}
