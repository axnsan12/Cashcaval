import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show slateBlue;
import 'package:budget/pages/external/cleanSlateSheet.dart' show slateWhenText;
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/external/balanceLines.dart';
import 'package:budget/struct/external/reconcile.dart';
import 'package:budget/struct/external/slateStretch.dart';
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
  AccountColorDot({required TransactionWallet? wallet, this.size = 14, super.key}) : colour = wallet?.colour;

  const AccountColorDot.of({required this.colour, this.size = 14, super.key});

  // Null for the accent color.
  final String? colour;
  final double size;

  @override
  Widget build(BuildContext context) {
    double scaled = MediaQuery.textScalerOf(context).scale(size);
    return Container(
      width: scaled,
      height: scaled,
      decoration: BoxDecoration(
        color: HexColor(
          colour,
          defaultColor: Theme.of(context).colorScheme.primary,
        ),
        shape: BoxShape.circle,
      ),
    );
  }
}

// The name of a Cashcaval account with the circle in the account's color before it, after a word or an
// arrow: "mirrors ● Card", "→ ● Card".
class LinkedAccountName extends StatelessWidget {
  const LinkedAccountName({
    required this.wallet,
    this.arrow = true,
    this.fontWeight = FontWeight.normal,
    this.maxLines = 2,
    super.key,
  });

  final TransactionWallet wallet;
  // Whether an arrow comes before the name.
  final bool arrow;
  final FontWeight fontWeight;
  final int maxLines;

  // The space on both sides of the arrow, when the widget before this one is as far away.
  static const double arrowGap = 8;
  static const double fontSize = 14;

  @override
  Widget build(BuildContext context) {
    Color color = externalSecondaryText(context);
    TextFont text(String text, {FontWeight weight = FontWeight.normal}) => TextFont(
          text: text,
          fontSize: fontSize,
          maxLines: maxLines,
          fontWeight: weight,
          textColor: color,
        );
    // Brings the arrow and the circle level with the capitals of the name.
    Widget level(Widget child) => Transform.translate(
          offset: Offset(0, textFontCapOffset(context, fontSize)),
          child: child,
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (arrow) ...[
          // The drawing fills the middle two thirds of the icon's box. Without the empty margins, the space
          // on its two sides is what the layout gives it.
          level(Align(
            widthFactor: 2 / 3,
            heightFactor: 1,
            child: Icon(
              externalIcon(Icons.arrow_forward_outlined, Icons.arrow_forward_rounded),
              size: MediaQuery.textScalerOf(context).scale(16),
              color: color,
            ),
          )),
          SizedBox(width: arrowGap),
        ],
        level(AccountColorDot(wallet: wallet, size: 9)),
        SizedBox(width: 5),
        Flexible(child: text(wallet.name, weight: fontWeight)),
      ],
    );
  }
}

class BalanceNumbersCard extends StatelessWidget {
  const BalanceNumbersCard({
    required this.data,
    this.stretch,
    this.onRecordBalance,
    this.onTap,
    super.key,
  });

  final BalanceCheckData data;
  // The stretch before a clean slate that `data` is about (EA-65). The clean slate then takes the place of
  // Expected balance, and its correction the place of the difference.
  final SlateStretch? stretch;
  // Opens Record Balance, from the date of an old balance.
  final VoidCallback? onRecordBalance;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    ExternalAccount account = data.account;
    TransactionWallet? wallet = Provider.of<AllWallets>(context).indexedByPk[account.walletFk];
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
    // A label stays on one line and shrinks when large text leaves too little room. It keeps the height of
    // the full size, so it stays level with its amount.
    Widget name(String text) => IntrinsicHeight(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: TextFont(text: text, fontSize: _labelSize, maxLines: 1),
          ),
        );
    TextFont amount(String key, double value, {bool off = false, bool estimated = false}) =>
        TextFont(
          key: ValueKey(key),
          text: (off ? "≠ " : "") +
              (estimated ? "≈ " : "") +
              balanceMoney(context, account, value),
          fontSize: _labelSize,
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

    // What comes from before a start without a balance can't be explained here, so it is no warning.
    bool warn = basis != null &&
        (check.kind == BalanceCheckKind.difference || !check.transactionsMatch) &&
        !(stretch?.explained ?? false);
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
            icon: AccountColorDot(wallet: wallet),
            lines: [
              _NumberLine(
                label: TextFont(
                  key: const ValueKey("balance-card-account-name"),
                  text: wallet?.name ?? "",
                  fontSize: _labelSize,
                  maxLines: 2,
                ),
                value: amount(
                  "balance-card-account",
                  check.cashcaval ?? data.reconciler.cashcavalAt(data.now),
                  off: accountOff,
                ),
              ),
            ],
          ),
          _NumberRow(
            icon: stretch != null
                ? icon(externalIcon(Icons.flag_outlined, Icons.flag_rounded),
                    color: slateBlue(context))
                : icon(externalIcon(
                    Icons.account_balance_outlined, Icons.account_balance_rounded)),
            lines: [
              _NumberLine(
                // The date goes under the label where both don't fit, and the amount stays beside the label.
                align: CrossAxisAlignment.start,
                label: Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    name((stretch != null ? "clean-slate" : "balance-expected").tr()),
                    if (basis != null)
                      BesideLabel(
                        labelSize: _labelSize,
                        textSize: _dateSize,
                        child: _date(context, basis, grey, amber),
                      ),
                  ],
                ),
                value: basis == null
                    ? TextFont(text: "–", fontSize: _labelSize, fontWeight: FontWeight.bold)
                    : amount("balance-card-expected", check.expected!,
                        estimated: lines.expectedEstimated),
              ),
              if (basis != null && shown.mode != ExternalShownBalanceMode.balance)
                _NumberLine(
                  label: small("balance-card-in-app-label", "balance-in-bank-app".tr()),
                  value: small(
                    "balance-card-in-app",
                    balanceMoney(
                      context,
                      account,
                      check.expected! + shown.offsetAt(check.rowsSince > 0 ? data.now : basis.time),
                    ),
                    align: TextAlign.end,
                  ),
                ),
              if (basis != null && check.rowsSince > 0)
                _NumberLine(
                  label: small(
                    "balance-card-since",
                    (check.rowsSince == 1 ? "balance-then-one" : "balance-then").tr(args: [
                      balanceMoney(context, account, check.basisBalance!),
                      if (check.rowsSince != 1) check.rowsSince.toString(),
                    ]),
                  ),
                ),
            ],
          ),
          if (stretch == null && lines.notBooked.isNotEmpty)
            _NumberRow(
              icon: icon(externalIcon(Icons.hourglass_top_outlined, Icons.hourglass_top_rounded)),
              lines: [
                _NumberLine(
                  label: name("balance-not-booked".tr()),
                  value: TextFont(
                    key: const ValueKey("balance-card-not-booked"),
                    text: externalAmountText(context, lines.notBookedSum, account: account),
                    fontSize: _labelSize,
                    maxLines: 2,
                    textAlign: TextAlign.end,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          // Without a source that lists them all, the bank's transactions add up to nothing that says more.
          if (lines.showsTransactions)
            _NumberRow(
              icon: icon(externalIcon(Icons.balance_outlined, Icons.balance_rounded)),
              lines: [
                _NumberLine(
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
                  _NumberLine(label: small("balance-card-no-slate", "slate-from-zero".tr())),
              ],
            ),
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
    bool old = stretch == null && data.now.difference(basis.time) > balanceFreshFor;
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
            text: stretch != null ? slateWhenText(stretch!.slate.row) : balanceWhenText(basis),
            fontSize: _dateSize,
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
          fontSize: _labelSize,
          maxLines: 2,
          fontWeight: FontWeight.bold,
          textColor: color,
        );
    Widget mark(IconData data, Color color) =>
        Icon(data, size: MediaQuery.textScalerOf(context).scale(20), color: color);
    _NumberLine difference(String text, double amount, Color color) => _NumberLine(
          label: label(text, color),
          value: TextFont(
            key: const ValueKey("balance-card-difference"),
            text: balanceDifferenceMoney(context, data.account, amount),
            fontSize: _labelSize,
            maxLines: 2,
            textAlign: TextAlign.end,
            fontWeight: FontWeight.bold,
            textColor: color,
          ),
        );
    if (stretch != null) {
      return check.allMatch
          ? [
              _NumberRow(
                icon: mark(
                    externalIcon(Icons.check_circle_outlined, Icons.check_circle_rounded), green),
                lines: [_NumberLine(label: label("slate-nothing-left".tr(), green))],
              ),
            ]
          : [_correction(context, stretch!, label, small, amber: amber, grey: grey)];
    }
    switch (check.kind) {
      case BalanceCheckKind.cantCheck:
        return [
          _NumberRow(
            icon: mark(
                externalIcon(Icons.remove_circle_outlined, Icons.remove_circle_rounded), grey),
            lines: [_NumberLine(label: label("external-home-no-balance".tr(), grey))],
          ),
        ];
      // The account is right, so the amount says how far Transactions ± is off.
      case BalanceCheckKind.ok when !check.transactionsMatch:
        return [
          _NumberRow(
            lines: [difference("balance-transactions-difference".tr(), check.linesOffBy, amber)],
          ),
        ];
      case BalanceCheckKind.ok:
        return [
          _NumberRow(
            icon: mark(
                externalIcon(Icons.check_circle_outlined, Icons.check_circle_rounded), green),
            lines: [_NumberLine(label: label("balance-card-matches".tr(), green))],
          ),
        ];
      case BalanceCheckKind.timing || BalanceCheckKind.difference:
        Color color = check.kind == BalanceCheckKind.timing ? grey : amber;
        return [
          _NumberRow(
            lines: [
              difference(
                "balance-difference".tr(),
                check.kind == BalanceCheckKind.difference ? check.differenceToExplain : check.difference,
                color,
              ),
              if (check.kind == BalanceCheckKind.timing)
                _NumberLine(label: small("balance-card-waiting", balanceWaitingText(check)))
              // No balance could confirm them yet, so they don't count as wrong.
              else if (check.newerEntries.isNotEmpty)
                _NumberLine(
                  label: small(
                    "balance-card-without-newer",
                    "balance-without".tr(args: [externalCount("balance-newer", check.newerEntries.length)]),
                  ),
                ),
            ],
          ),
        ];
    }
  }

  // The correction of the clean slate, or how far the account is from it, and the part of it from before a start without
  // a balance. Grey when it is 0, or when nothing is left to explain.
  Widget _correction(
    BuildContext context,
    SlateStretch stretch,
    Widget Function(String text, Color color) label,
    TextFont Function(String key, String text) small, {
    required Color amber,
    required Color grey,
  }) {
    String money(double amount) => externalAmountText(context, amount, account: data.account);
    bool none = data.reconciler.minorOf(stretch.correction) == 0;
    bool open = !none &&
        (stretch.corrected || stretch.reported) &&
        data.reconciler.minorOf(stretch.correction - stretch.beforeStart) != 0;
    Color color = open ? amber : grey;
    return _NumberRow(
      lines: [
        _NumberLine(
          label: label((none || stretch.corrected ? "slate-correction-label" : "balance-difference").tr(), color),
          value: TextFont(
            key: const ValueKey("balance-card-difference"),
            text: money(stretch.correction),
            fontSize: _labelSize,
            maxLines: 2,
            textAlign: TextAlign.end,
            fontWeight: FontWeight.bold,
            textColor: color,
          ),
        ),
        if (!none && stretch.beforeStart != 0)
          _NumberLine(
            label: small(
              "balance-card-before-start",
              money(stretch.beforeStart) +
                  " " +
                  "slate-before-start".tr(args: [balanceDayText(stretch.start!.time)]),
            ),
          ),
      ],
    );
  }
}

// Why a difference is only waiting: what is too new for one of the two sides.
String balanceWaitingText(BalanceCheck check) => [
      if (check.newerEntries.isNotEmpty)
        externalCount("balance-newer", check.newerEntries.length),
      if (check.timingRows.isNotEmpty)
        externalCount("balance-timing-rows", check.timingRows.length),
    ].join(" • ");

// The font size of the card's labels and amounts.
const double _labelSize = 15;

// The font size of the date beside Expected balance.
const double _dateSize = 13;

// A line of a row: a label and a value flush right.
class _NumberLine {
  const _NumberLine({
    required this.label,
    this.value,
    this.align = CrossAxisAlignment.center,
  });

  final Widget label;
  final Widget? value;
  final CrossAxisAlignment align;
}

// A row of the card: an icon, centered over all the lines beside it. The icon and value columns keep
// their place in every row.
class _NumberRow extends StatelessWidget {
  const _NumberRow({this.icon, required this.lines});

  final Widget? icon;
  final List<_NumberLine> lines;

  @override
  Widget build(BuildContext context) {
    TextScaler scaler = MediaQuery.textScalerOf(context);
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: scaler.scale(22), child: icon == null ? null : Center(child: icon)),
          SizedBox(width: 9),
          Expanded(
            child: Transform.translate(
              // Brings the middle of the capitals level with the middle of the icon.
              offset: Offset(0, -textFontCapOffset(context, _labelSize)),
              child: LayoutBuilder(
                builder: (context, constraints) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (_NumberLine line in lines)
                      Row(
                        crossAxisAlignment: line.align,
                        children: [
                          Expanded(child: line.label),
                          if (line.value != null) ...[
                            SizedBox(width: 8),
                            ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.55),
                              child: line.value!,
                            ),
                          ],
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
