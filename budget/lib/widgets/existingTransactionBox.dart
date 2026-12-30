import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/categoryIcon.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/transactionLinksSection.dart' show CardOfLinks;
import 'package:budget/widgets/unusualDatePopup.dart' show dateWithOtherYear;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Names a saved transaction that a scanned receipt fits. Its button adds the items to that transaction, and then goes
// back to a new one.
class ExistingTransactionBox extends StatelessWidget {
  const ExistingTransactionBox({
    required this.transaction,
    required this.category,
    required this.taken,
    required this.onTake,
    required this.onLeave,
    super.key,
  });

  final Transaction transaction;
  final TransactionCategory? category;
  // Whether the items go to the transaction.
  final bool taken;
  final VoidCallback onTake;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    TransactionWallet? account = wallets.indexedByPk[transaction.walletFk];
    ColorScheme colors = Theme.of(context).colorScheme;
    return CardOfLinks(
      key: const ValueKey("receipt-existing"),
      title: (taken ? "adding-to-existing" : "add-to-existing").tr(),
      rows: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 6),
          child: Row(
            children: [
              CategoryIcon(
                category: category,
                size: 20,
                sizePadding: 11,
                margin: EdgeInsetsDirectional.zero,
                borderRadius: 100,
                canEditByLongPress: false,
              ),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(
                      text: transaction.name.trim().isEmpty ? category?.name ?? "" : transaction.name,
                      fontSize: 15,
                      maxLines: 2,
                    ),
                    TextFont(
                      text: [
                        dateWithOtherYear(transaction.dateCreated),
                        if (account != null) account.name,
                      ].join(" · "),
                      fontSize: 12,
                      maxLines: 2,
                      textColor: externalSecondaryText(context),
                    ),
                  ],
                ),
              ),
              SizedBox(width: 8),
              TextFont(
                text: signOf(transaction.amount) +
                    convertToMoney(
                      wallets,
                      transaction.amount.abs(),
                      currencyKey: account?.currency,
                      decimals: account?.decimals,
                    ),
                fontSize: 15,
                fontWeight: FontWeight.bold,
                textColor: getColor(context, "expenseAmount"),
              ),
            ],
          ),
        ),
      ],
      below: Button(
        key: ValueKey(taken ? "receipt-existing-leave" : "receipt-existing-take"),
        label: (taken ? "create-new-instead" : "add-items-to-it").tr(),
        expandedLayout: true,
        color: colors.secondaryContainer,
        textColor: colors.onSecondaryContainer,
        onTap: taken ? onLeave : onTake,
      ),
    );
  }
}
