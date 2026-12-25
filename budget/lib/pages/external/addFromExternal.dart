import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart';
import 'package:budget/pages/compositeTransactionPage.dart'
    show openCompositeEditor, openStoredTransaction;
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalTransactionPage.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/widgets/renameRulePrompt.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Add (EA-26): the add page opened on a bank row, prefilled from it, with the row's banner
// and the account locked to the linked one. Saving records the decision `created`.

// What the add page needs to add a bank row: the row, its external account, and the draft that
// draftFromExternal makes from it.
class ExternalAddSource {
  const ExternalAddSource({
    required this.transaction,
    required this.account,
    required this.draft,
  });

  final ExternalTransaction transaction;
  final ExternalAccount account;
  final ExternalDraft draft;

  // The draft as a new transaction, which the add page fills its fields from. A category of "-1"
  // leaves the page's category empty.
  Transaction get template => Transaction(
    transactionPk: "-1",
    name: draft.title,
    amount: draft.amount,
    note: "",
    categoryFk: draft.categoryPk ?? "-1",
    subCategoryFk: draft.subCategoryPk,
    walletFk: draft.walletPk,
    dateCreated: draft.date,
    income: draft.amount > 0,
    paid: true,
    skipPaid: false,
  );

  // The text the source printed.
  String get rawText => (transaction.counterparty ?? "").trim();
}

// Loads what the add page needs for a bank row. Returns null when the row, its account or its
// amount is missing.
Future<ExternalAddSource?> loadExternalAddSource(
  FinanceDatabase db,
  String externalTransactionPk,
) async {
  ExternalTransaction? x = await db.externalAccountsDao.getTransaction(
    externalTransactionPk,
  );
  if (x == null) return null;
  ExternalAccount? account = await db.externalAccountsDao.getAccount(
    x.externalAccountFk,
  );
  ExternalDraft? draft = await draftFromExternal(db, externalTransactionPk);
  if (account == null || draft == null) return null;
  return ExternalAddSource(transaction: x, account: account, draft: draft);
}

// Opens the add page on a bank row.
Future<void> openAddFromExternal(
  BuildContext context,
  String externalTransactionPk,
) async {
  ExternalAddSource? source = await loadExternalAddSource(
    database,
    externalTransactionPk,
  );
  if (source == null || !context.mounted) return;
  await pushRoute(context, AddTransactionPage.fromExternal(source));
}

// Opens what became of a bank row that needs no answer anymore: the transaction it is linked to, or
// the row's own page when it is ignored or voided.
Future<void> openSettledRow(
  BuildContext context,
  String externalTransactionPk,
  SettledRow settled,
) async {
  if (settled.entry?.compositePk != null) {
    await openCompositeEditor(context, settled.entry!.compositePk!);
    return;
  }
  String? transactionPk = settled.entry?.transactionPk;
  Transaction? transaction = transactionPk == null
      ? null
      : await database.tryGetTransactionFromPk(transactionPk);
  bool rowExists =
      await database.externalAccountsDao.getTransaction(externalTransactionPk) != null;
  if (!context.mounted) return;
  if (transaction != null) {
    await openStoredTransaction(context, transaction);
  } else if (rowExists) {
    await pushRoute(
      context,
      ExternalTransactionPage(externalTransactionPk: externalTransactionPk),
    );
  }
}

// Runs after the add page saved a new transaction from a bank row: records the decision `created`
// with it, then calls the rename prompt hook when the user changed the title.
Future<void> afterAddFromExternal(
  BuildContext context,
  ExternalAddSource source,
  Transaction saved,
) async {
  await recordCreated(
    database,
    source.transaction.externalTransactionPk,
    CashcavalEntryRef(transactionPk: saved.transactionPk),
  );
  String title = saved.name.trim();
  if (title != source.draft.title.trim()) {
    // The prompt opens once the add page has closed, over the page the user came from.
    offerRenameForExternalTitle(context, source, saved);
  }
}

// Offers a rename rule (rename plan R4, RR-02) after the add page saved a transaction whose title
// differs from the bank row's display name. It waits for the add page's route to close first.
Future<void> offerRenameForExternalTitle(
  BuildContext context,
  ExternalAddSource source,
  Transaction saved,
) async {
  await Future<void>.delayed(const Duration(milliseconds: 450));
  // A context that closed falls back to the app's navigator inside offerRenameRule.
  await offerRenameRule(
    context,
    externalTransactionPk: source.transaction.externalTransactionPk,
    oldTitle: source.draft.title,
    newTitle: saved.name.trim(),
    categoryPk: saved.categoryFk,
    subCategoryPk: saved.subCategoryFk,
  );
}

// The banner above the add page's form: "From Northbank card · Dec 1 · −12.50", the text the source
// printed, and the account the transaction goes to, which can't change.
class ExternalAddBanner extends StatelessWidget {
  const ExternalAddBanner({required this.source, super.key});

  final ExternalAddSource source;

  @override
  Widget build(BuildContext context) {
    ExternalTransaction x = source.transaction;
    Color secondary = externalSecondaryText(context);
    String? walletName = Provider.of<AllWallets>(
      context,
    ).indexedByPk[source.account.walletFk]?.name;
    String line = [
      externalDateText(x.eventDate, timeKnown: x.eventTimeKnown),
      externalWorthText(context, x, source.draft.amount, account: source.account),
    ].join(" · ");
    return Padding(
      key: const ValueKey("external-add-banner"),
      padding: const EdgeInsetsDirectional.only(
        start: 13,
        end: 13,
        top: 8,
        bottom: 4,
      ),
      child: Container(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 15,
          vertical: 11,
        ),
        decoration: BoxDecoration(
          color: Theme.of(
            context,
          ).colorScheme.secondaryContainer.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 1, end: 10),
              child: Icon(
                externalLinkIcon(),
                size: 20,
                color: Theme.of(context).colorScheme.secondary,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: "",
                    fontSize: 14,
                    maxLines: 4,
                    richTextSpan: [
                      TextSpan(
                        style: TextStyle(
                          color: getColor(context, "black"),
                          fontFamily: textFontFamily(),
                          fontFamilyFallback: ['Inter'],
                        ),
                        children: [
                          TextSpan(
                            text: "external-add-from".tr(
                              args: [source.account.name],
                            ),
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          TextSpan(text: " · " + line),
                        ],
                      ),
                    ],
                  ),
                  if (source.rawText.isNotEmpty)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(top: 3),
                      child: TextFont(
                        key: const ValueKey("external-add-banner-raw"),
                        text: source.rawText,
                        fontSize: 12,
                        maxLines: 3,
                        textColor: secondary,
                      ),
                    ),
                  if (walletName != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(top: 5),
                      child: Row(
                        children: [
                          Icon(
                            externalIcon(
                              Icons.lock_outline,
                              Icons.lock_rounded,
                            ),
                            size: 15,
                            color: secondary,
                          ),
                          SizedBox(width: 5),
                          Expanded(
                            child: TextFont(
                              key: const ValueKey("external-add-banner-account"),
                              text: walletName,
                              fontSize: 13,
                              maxLines: 2,
                              textColor: secondary,
                            ),
                          ),
                        ],
                      ),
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
