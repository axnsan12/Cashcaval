import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/widgets/balanceCheckCard.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The balance card of an external account (docs/features/external-accounts.md §5.11, EA-48): what the
// Cashcaval account holds, what the bank should show, and what the external transactions add up to.
// The external account page and the Balance Check page both open with it.

// The color of a number that is off. The app's warningOrange is close to the red of expenses.
Color balanceAmber(BuildContext context) => Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFFE0B44C)
    : const Color(0xFF8A6200);

// How old the last balance may be before its date asks for a new one.
const Duration balanceFreshFor = Duration(days: 1);

// The circle in the color of a Cashcaval account.
class AccountColorDot extends StatelessWidget {
  const AccountColorDot({required this.wallet, this.size = 14, super.key});

  final TransactionWallet? wallet;
  final double size;

  @override
  Widget build(BuildContext context) {
    double scaled = MediaQuery.textScalerOf(context).scale(size);
    return Container(
      width: scaled,
      height: scaled,
      decoration: BoxDecoration(
        color: HexColor(
          wallet?.colour,
          defaultColor: Theme.of(context).colorScheme.primary,
        ),
        shape: BoxShape.circle,
      ),
    );
  }
}

class BalanceNumbersCard extends StatelessWidget {
  const BalanceNumbersCard({
    required this.data,
    required this.onRecordBalance,
    this.onTap,
    super.key,
  });

  final BalanceCheckData data;
  // Opens Record Balance, from the date of an old balance.
  final VoidCallback onRecordBalance;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    BalanceCheck check = data.check;
    BalanceLines lines = check.lines!;
    ShownBalance shown = data.input.shown;
    BalanceRowInput? basis = check.basis;
    bool accountOff = basis != null && check.kind != BalanceCheckKind.ok;
    Color amber = balanceAmber(context);
    Color green = getColor(context, "incomeAmount");
    Color grey = externalSecondaryText(context);
    Color faint = grey.withValues(alpha: 0.7);

    Widget icon(IconData data, {Color? color}) => Icon(
          data,
          size: MediaQuery.textScalerOf(context).scale(20),
          color: color ?? grey,
        );
    // A label stays on one line and shrinks when large text leaves too little room.
    Widget name(String text) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: TextFont(text: text, fontSize: 15, maxLines: 1),
        );
    TextFont amount(String key, double value, {bool off = false, bool estimated = false}) =>
        TextFont(
          key: ValueKey(key),
          text: (off ? "≠ " : "") +
              (estimated ? "≈ " : "") +
              balanceMoney(context, account, value),
          fontSize: 15,
          maxLines: 2,
          textAlign: TextAlign.end,
          fontWeight: FontWeight.bold,
          textColor: off ? amber : null,
        );
    TextFont small(String key, String text, {TextAlign align = TextAlign.start}) => TextFont(
          key: ValueKey(key),
          text: text,
          fontSize: 13,
          maxLines: 3,
          textAlign: align,
          textColor: faint,
        );

    bool warn = basis != null &&
        (check.kind == BalanceCheckKind.difference || !check.transactionsMatch);
    Color border = check.allMatch
        ? green
        : warn
            ? amber
            : grey.withValues(alpha: 0.4);
    Widget content = Container(
      key: const ValueKey("balance-card-outline"),
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        border: Border.all(color: border, width: 1.4),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _NumberRow(
            icon: AccountColorDot(
              wallet: Provider.of<AllWallets>(context).indexedByPk[account.walletFk],
            ),
            label: Wrap(
              spacing: 5,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                name("balance-account".tr()),
                Image(
                  image: AssetImage("assets/icon/icon-small.png"),
                  height: MediaQuery.textScalerOf(context).scale(17),
                  semanticLabel: "Cashcaval",
                ),
              ],
            ),
            value: amount(
              "balance-card-account",
              check.cashcaval ?? data.reconciler.cashcavalAt(data.now),
              off: accountOff,
            ),
          ),
          _NumberRow(
            icon: icon(externalIcon(
                Icons.account_balance_outlined, Icons.account_balance_rounded)),
            label: Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                name("balance-expected".tr()),
                if (basis != null) _date(context, basis, grey, amber),
              ],
            ),
            value: basis == null
                ? TextFont(text: "–", fontSize: 15, fontWeight: FontWeight.bold)
                : amount("balance-card-expected", check.bank!,
                    estimated: lines.expectedEstimated),
          ),
          if (basis != null) ...[
            if (shown.mode != ExternalShownBalanceMode.balance)
              _NumberRow(
                label: small("balance-card-in-app-label", "balance-in-bank-app".tr()),
                value: small(
                  "balance-card-in-app",
                  balanceMoney(
                    context,
                    account,
                    check.bank! + shown.offsetAt(check.rowsSince > 0 ? data.now : basis.time),
                  ),
                  align: TextAlign.end,
                ),
              ),
            if (check.rowsSince > 0)
              _NumberRow(
                label: small(
                  "balance-card-since",
                  (check.rowsSince == 1 ? "balance-then-one" : "balance-then").tr(args: [
                    balanceMoney(context, account, check.basisBalance!),
                    if (check.rowsSince != 1) check.rowsSince.toString(),
                  ]),
                ),
              ),
          ],
          _NumberRow(
            icon: icon(externalIcon(Icons.balance_outlined, Icons.balance_rounded)),
            label: name("balance-transactions".tr()),
            value: amount(
              "balance-card-transactions",
              lines.transactions,
              off: basis != null && !check.transactionsMatch,
              estimated: lines.transactionsEstimated,
            ),
          ),
          // From 0, the sum lacks what the account held before the first transaction.
          if (lines.slate == null)
            _NumberRow(label: small("balance-card-no-slate", "slate-from-zero".tr())),
          Divider(height: 16),
          ..._result(context, check, amber: amber, green: green, grey: grey, small: small),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 4),
      child: Tappable(
        key: const ValueKey("balance-check-card"),
        color: Colors.transparent,
        borderRadius: 15,
        onTap: onTap,
        child: content,
      ),
    );
  }

  // When the last balance was true. An old one is amber, and a tap on it records a new one.
  Widget _date(BuildContext context, BalanceRowInput basis, Color grey, Color amber) {
    bool old = data.now.difference(basis.time) > balanceFreshFor;
    Widget date = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (old) ...[
          Icon(
            externalIcon(Icons.schedule_outlined, Icons.schedule_rounded),
            size: MediaQuery.textScalerOf(context).scale(14),
            color: amber,
          ),
          SizedBox(width: 3),
        ],
        Flexible(
          child: TextFont(
            key: const ValueKey("balance-card-date"),
            text: balanceWhenText(basis),
            fontSize: 13,
            maxLines: 2,
            textColor: old ? amber : grey,
          ),
        ),
      ],
    );
    if (!old) return date;
    return Tappable(
      color: Colors.transparent,
      borderRadius: 6,
      onTap: onRecordBalance,
      child: date,
    );
  }

  List<Widget> _result(
    BuildContext context,
    BalanceCheck check, {
    required Color amber,
    required Color green,
    required Color grey,
    required TextFont Function(String key, String text) small,
  }) {
    Widget label(String text, Color color) => TextFont(
          key: const ValueKey("balance-card-result"),
          text: text,
          fontSize: 15,
          maxLines: 2,
          fontWeight: FontWeight.bold,
          textColor: color,
        );
    Widget mark(IconData data, Color color) =>
        Icon(data, size: MediaQuery.textScalerOf(context).scale(20), color: color);
    switch (check.kind) {
      case BalanceCheckKind.cantCheck:
        return [
          _NumberRow(
            icon: mark(
                externalIcon(Icons.remove_circle_outlined, Icons.remove_circle_rounded), grey),
            label: label("external-home-no-balance".tr(), grey),
          ),
        ];
      case BalanceCheckKind.ok:
        return [
          _NumberRow(
            icon: mark(
                externalIcon(Icons.check_circle_outlined, Icons.check_circle_rounded), green),
            label: label("balance-card-matches".tr(), green),
          ),
        ];
      case BalanceCheckKind.timing || BalanceCheckKind.difference:
        Color color = check.kind == BalanceCheckKind.timing ? grey : amber;
        return [
          _NumberRow(
            label: label("balance-difference".tr(), color),
            value: TextFont(
              key: const ValueKey("balance-card-difference"),
              text: balanceDifferenceMoney(context, data.account, check.difference),
              fontSize: 15,
              maxLines: 2,
              textAlign: TextAlign.end,
              fontWeight: FontWeight.bold,
              textColor: color,
            ),
          ),
          if (check.kind == BalanceCheckKind.timing)
            _NumberRow(label: small("balance-card-waiting", balanceWaitingText(check))),
        ];
    }
  }
}

// Why a difference is only waiting: what is too new for one of the two sides.
String balanceWaitingText(BalanceCheck check) => [
      if (check.newerEntries.isNotEmpty)
        externalCount("balance-newer", check.newerEntries.length),
      if (check.timingRows.isNotEmpty)
        externalCount("balance-timing-rows", check.timingRows.length),
    ].join(" • ");

// A row of the card: an icon, a label and a value flush right. The icon and value columns keep their
// place in every row.
class _NumberRow extends StatelessWidget {
  const _NumberRow({this.icon, required this.label, this.value});

  final Widget? icon;
  final Widget label;
  final Widget? value;

  @override
  Widget build(BuildContext context) {
    double iconWidth = MediaQuery.textScalerOf(context).scale(22);
    Widget leading = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(width: iconWidth, child: icon == null ? null : Center(child: icon)),
        SizedBox(width: 9),
        Expanded(child: label),
      ],
    );
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 3),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            Expanded(child: leading),
            if (value != null) ...[
              SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.5),
                child: value!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
