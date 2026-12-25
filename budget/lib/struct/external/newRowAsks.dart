import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/cleanSlates.dart' show rowsBeforeSlate;
import 'package:budget/struct/external/decisions.dart';
import 'package:budget/struct/external/matchRunner.dart' show runMatchingForAccount;
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:shared_preferences/shared_preferences.dart';

// The new bank rows that Cashcaval asks the user about (docs/features/external-accounts.md §5.4,
// EA-17): every row of an account set to "Ask me", and the rows of an account set to "Add directly"
// whose category isn't known or that Cashcaval may have already. Asking posts a system notification
// and keeps the row here until the user answers, so a sheet can ask about it when the app opens
// (newRowPrompt.dart). An answer in either place settles both. A row the user skips waits in the
// review queue, as with "Review later".

// Posts and withdraws the system notification of a row. The app's implementation posts local
// notifications; tests record the calls.
abstract class NewRowNotifier {
  // `candidate` says that Cashcaval may have the payment already.
  Future<void> post(ExternalAccount account, ExternalTransaction row, {required bool candidate});
  Future<void> withdraw(String externalTransactionPk);
}

// A row that waits for an answer, with what adding it starts from.
class NewRowAsk {
  const NewRowAsk({
    required this.account,
    required this.row,
    required this.draft,
    this.category,
    this.subCategory,
  });
  final ExternalAccount account;
  final ExternalTransaction row;
  final ExternalDraft draft;
  // The category and subcategory of the draft, when Cashcaval knows them and they still exist.
  final TransactionCategory? category;
  final TransactionCategory? subCategory;

  String get pk => row.externalTransactionPk;
}

class NewRowAsks {
  const NewRowAsks(this.prefs, this.notifier);

  final SharedPreferences prefs;
  final NewRowNotifier notifier;

  // The waiting rows, on this device only: one entry for each external transaction, with a number that
  // orders them. The background job runs in an isolate with a cache of its own, so a single list would
  // lose the row that the other side has just added.
  static const String _prefix = "externalNewRowAsk:";

  // Returns the keys of the external transactions that wait, oldest first.
  Future<List<String>> waiting() async {
    await prefs.reload();
    List<String> keys = [
      for (String key in prefs.getKeys())
        if (key.startsWith(_prefix)) key,
    ]..sort((a, b) => (prefs.getInt(a) ?? 0).compareTo(prefs.getInt(b) ?? 0));
    return [for (String key in keys) key.substring(_prefix.length)];
  }

  Future<void> ask(
    ExternalAccount account,
    ExternalTransaction row, {
    bool candidate = false,
  }) async {
    await keep(row.externalTransactionPk);
    await notifier.post(account, row, candidate: candidate);
  }

  // Makes a row wait without a notification.
  Future<void> keep(String pk) async {
    List<String> before = await waiting();
    int last = before.isEmpty ? 0 : prefs.getInt(_prefix + before.last) ?? 0;
    await prefs.setInt(_prefix + pk, max(DateTime.now().microsecondsSinceEpoch, last + 1));
  }

  // Records that the user answered, whatever the answer: the row isn't asked about again.
  Future<void> answered(String pk) async {
    await prefs.remove(_prefix + pk);
    await notifier.withdraw(pk);
  }

  // Returns the rows that still need an answer, oldest first. Settles those that need none anymore,
  // because the user linked, added or ignored them elsewhere or unlinked their account. `match` runs
  // the matching engine for them first: it otherwise runs two seconds after a change, so a
  // transaction that the user has just typed isn't linked yet.
  Future<List<NewRowAsk>> open(FinanceDatabase db, {bool match = false}) async {
    List<String> pks = await waiting();
    if (match) {
      Set<String> accountPks = {
        for (String pk in pks) (await db.externalAccountsDao.getTransaction(pk))?.externalAccountFk ?? "",
      };
      for (String accountPk in accountPks.where((a) => a != "")) {
        await runMatchingForAccount(db, accountPk);
      }
    }
    List<NewRowAsk> found = [];
    for (String pk in pks) {
      NewRowAsk? ask = await askFor(db, pk);
      if (ask == null) {
        await answered(pk);
      } else {
        found.add(ask);
      }
    }
    return found;
  }

  // Whether a row still needs an answer.
  Future<bool> isOpen(FinanceDatabase db, String pk) async =>
      (await waiting()).contains(pk) && await askFor(db, pk) != null;

  // Returns the question about a row, or null when the row needs no answer.
  Future<NewRowAsk?> askFor(FinanceDatabase db, String pk) async {
    ExternalTransaction? row = await db.externalAccountsDao.getTransaction(pk);
    if (row == null || row.status == ExternalRowStatus.voided) return null;
    ExternalAccount? account = await db.externalAccountsDao.getAccount(row.externalAccountFk);
    if (account == null) return null;
    if (await db.externalAccountsDao.decisionOf(pk) != null || await linkOf(db, pk) != null) {
      return null;
    }
    // The user left the rows before the clean slate for later.
    if ((await rowsBeforeSlate(db, account)).contains(pk)) return null;
    ExternalDraft? draft = await draftFromExternal(db, pk);
    if (draft == null) return null;
    Future<TransactionCategory?> category(String? pk) async =>
        pk == null ? null : await db.getCategoryInstanceOrNull(pk);
    TransactionCategory? main = await category(draft.categoryPk);
    return NewRowAsk(
      account: account,
      row: row,
      draft: draft,
      category: main,
      subCategory: main == null ? null : await category(draft.subCategoryPk),
    );
  }
}
