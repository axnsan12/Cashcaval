import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/compositeTransactions.dart' show CashcavalEntryRef;
import 'package:budget/struct/external/backgroundReads.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/linkState.dart' show existingEntryKeys, typedOnly;
import 'package:budget/struct/external/links.dart';
import 'package:budget/struct/external/merge.dart' show MergeContext;
import 'package:budget/struct/external/recordedReads.dart' show ReadSession;
import 'package:budget/struct/external/statementRates.dart' show linkOf;
import 'package:budget/struct/merchantNames.dart';
import 'package:budget/struct/renameRules.dart';
import 'package:drift/drift.dart';

// The rename rules against the user's data (docs/features/merchant-rename-rules.md §4, §6.7): the
// merchants a rule matches, the past titles it may rename, saving a rule with the display names it
// changes, and renaming past transactions with one Undo. It also learns rules from renames (§6.4)
// and from the user's links (§6.5). The rule engine itself is struct/renameRules.dart.

// One merchant of the user's external transactions.
class RenameMerchant {
  const RenameMerchant({
    required this.key,
    this.counterparty,
    this.displayName,
    required this.rows,
    required this.accountPks,
  });

  final String key;
  // The raw text one of its external transactions holds.
  final String? counterparty;
  // The name its external transactions show now.
  final String? displayName;
  // How many external transactions carry the key.
  final int rows;
  final Set<String> accountPks;

  MerchantText get text =>
      MerchantText(key: key, counterparty: counterparty, displayName: displayName);
}

// What the rule list and the editor check rules against: every rule, the merchants of the external
// transactions, and the titles of Cashcaval transactions.
class RenameRuleData {
  const RenameRuleData({
    required this.rules,
    required this.merchants,
    required this.titles,
    required this.walletOfAccount,
    this.locationTokens = const {},
  });

  final List<RenameRule> rules;
  final List<RenameMerchant> merchants;
  // Every Cashcaval transaction except the items of composites, which hold names the user wrote.
  final List<PastTitle> titles;
  // The Cashcaval account each external account mirrors.
  final Map<String, String> walletOfAccount;
  // The names that the app offers leave these words out. The keys keep them, so the rules see them.
  final Set<String> locationTokens;

  List<String> get merchantKeys => [for (RenameMerchant m in merchants) m.key];

  // The keys conflicts are checked on (§6.6): the merchant keys, and the normalised titles of Cashcaval
  // transactions that look like merchant text.
  List<String> get conflictKeys => {
    ...merchantKeys,
    for (PastTitle t in titles)
      if (looksLikeMerchantText(t.title))
        normalizeMerchant(t.title),
  }.where((key) => key.isNotEmpty).toList();

  // Returns the rules with `rule` in place of the stored rule with its key, or added when it is new.
  List<RenameRule> rulesWith(RenameRule rule) => [
    for (RenameRule r in rules)
      if (r.pk != rule.pk) r,
    rule,
  ];

  // Returns the external transactions a rule renames: those whose key it matches, on its account.
  int rowCount(RenameRule rule) => [
    for (RenameMerchant m in merchantsMatching(rule)) m.rows,
  ].fold(0, (sum, rows) => sum + rows);

  // Returns the merchants whose key the rule's pattern matches, on its account.
  List<RenameMerchant> merchantsMatching(RenameRule rule) => [
    for (RenameMerchant m in merchants)
      if ((rule.externalAccountFk == null ||
              m.accountPks.contains(rule.externalAccountFk)) &&
          patternMatches(rule.pattern, m.key))
        m,
  ];

  // Returns what the rule does to each merchant it matches (RR-06): the name now and the name once
  // the rule is saved as given.
  List<RenameMerchantChange> changes(RenameRule rule) {
    List<RenameRule> all = rulesWith(rule);
    return [
      for (RenameMerchant m in merchantsMatching(rule))
        RenameMerchantChange(
          merchant: m,
          winner: winningRule(
            m.key,
            rule.externalAccountFk ?? (m.accountPks.isEmpty ? null : m.accountPks.first),
            renameRuleAppliesToExternalRows,
            all,
          ),
          rule: rule,
          locationTokens: locationTokens,
        ),
    ];
  }

  // Returns the guards of §4.8 for a pattern.
  PatternCheck check(String pattern) =>
      checkPattern(pattern, merchantKeys: merchantKeys, rules: rules);

  // Returns the conflicts the rule takes part in once saved as given (§6.6).
  List<RenameRuleConflict> conflictsOf(RenameRule rule) => [
    for (RenameRuleConflict c in conflicts(rulesWith(rule), conflictKeys))
      if (c.winner.pk == rule.pk || c.loser.pk == rule.pk) c,
  ];

  // Returns every conflict among the stored rules.
  List<RenameRuleConflict> allConflicts() => conflicts(rules, conflictKeys);

  // Returns the past titles the rule would rename (§6.4 step 7, RR-12).
  List<PastTitle> pastTitles(RenameRule rule) {
    if (!rule.isActive) return [];
    return rawLookingTitles(
      rule,
      titles,
      [for (RenameMerchant m in merchants) m.text],
      walletPk: rule.externalAccountFk == null
          ? null
          : walletOfAccount[rule.externalAccountFk],
      locationTokens: locationTokens,
    );
  }
}

// What a rule does to one merchant.
class RenameMerchantChange {
  RenameMerchantChange({
    required this.merchant,
    required this.winner,
    required this.rule,
    Set<String> locationTokens = const {},
  }) : now =
           merchant.displayName ??
           (merchant.counterparty == null
               ? merchant.key
               : fallbackMerchantName(
                   merchant.counterparty!,
                   locationTokens: locationTokens,
                 ));

  final RenameMerchant merchant;
  // The rule that names the merchant once `rule` is saved. Null when none does, as when `rule` is
  // off.
  final RenameRule? winner;
  final RenameRule rule;
  // The name the merchant shows now.
  final String now;

  // Whether `rule` names the merchant; otherwise another rule wins and the merchant stays.
  bool get renamedByRule => winner?.pk == rule.pk;
  String get willBe => winner?.displayName ?? now;
}

// Loads the rules and the user's merchants and titles, away from the UI thread because it reads every transaction.
Future<RenameRuleData> loadRenameRuleData(FinanceDatabase db) => runReads(db, _renameRuleData);

Future<RenameRuleData> _renameRuleData(ReadSession session) => readRenameRuleData(session.db);

// Reads what `loadRenameRuleData` loads on the thread that calls it, for a job that is away from the UI thread already.
Future<RenameRuleData> readRenameRuleData(FinanceDatabase db) async {
  List<RenameRule> rules = [
    for (MerchantRenameRule r in await db.externalAccountsDao.getRules()) renameRuleOf(r),
  ];
  Map<String, String?> counterparties = {};
  Map<String, String?> displayNames = {};
  Map<String, int> rows = {};
  Map<String, Set<String>> accounts = {};
  for (ExternalTransaction t in await (db.select(db.externalTransactions)
        ..where((t) => t.merchantKey.isNotNull()))
      .get()) {
    String key = t.merchantKey!;
    counterparties.putIfAbsent(key, () => t.counterparty);
    displayNames.putIfAbsent(key, () => t.displayName);
    rows[key] = (rows[key] ?? 0) + 1;
    accounts.putIfAbsent(key, () => {}).add(t.externalAccountFk);
  }
  List<PastTitle> titles = [
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.compositeFk.isNull()))
        .get())
      PastTitle(
        pk: t.transactionPk,
        title: t.name,
        walletPk: t.walletFk,
        date: t.dateCreated,
        categoryFk: t.categoryFk,
        subCategoryFk: t.subCategoryFk,
      ),
  ];
  return RenameRuleData(
    rules: rules,
    merchants: [
      for (String key in rows.keys)
        RenameMerchant(
          key: key,
          counterparty: counterparties[key],
          displayName: displayNames[key],
          rows: rows[key]!,
          accountPks: accounts[key]!,
        ),
    ],
    titles: titles,
    walletOfAccount: {
      for (ExternalAccount a in await db.externalAccountsDao.getAccounts())
        a.externalAccountPk: a.walletFk,
    },
    locationTokens: learnLocationTokens(rows.keys),
  );
}

// Recomputes the display names of the external transactions whose key one of `patterns` matches,
// or that a rule in `rulePks` named, and writes the ones that changed (§6.7). Returns how many it
// wrote.
Future<int> refreshDisplayNames(
  FinanceDatabase db, {
  Iterable<String> patterns = const [],
  Iterable<String> rulePks = const [],
}) async {
  Set<String> named = rulePks.toSet();
  int written = 0;
  for (ExternalAccount account in await db.externalAccountsDao.getAccounts()) {
    ExternalImporter importer = ExternalImporter(db);
    MergeContext? context;
    for (ExternalTransaction t in await (db.select(db.externalTransactions)
          ..where((t) => t.externalAccountFk.equals(account.externalAccountPk)))
        .get()) {
      bool affected =
          named.contains(t.renameRuleFk) ||
          (t.merchantKey != null &&
              patterns.any((pattern) => patternMatches(pattern, t.merchantKey!)));
      if (!affected) continue;
      context ??= await importer.contextFor(account);
      if (await importer.recompute(t.externalTransactionPk, context)) written++;
    }
  }
  return written;
}

// Saves a rule and refreshes the display names its old and new patterns touch. `previous` is the
// stored rule before the edit, if any.
Future<int> saveRenameRule(
  FinanceDatabase db,
  MerchantRenameRulesCompanion rule, {
  MerchantRenameRule? previous,
}) {
  return db.transaction(() async {
    await db.externalAccountsDao.saveRule(rule);
    return refreshDisplayNames(
      db,
      patterns: [rule.pattern.value, ?previous?.pattern],
      rulePks: [?previous?.merchantRenameRulePk],
    );
  });
}

// Deletes a rule with a delete log and refreshes the display names it gave.
Future<int> deleteRenameRule(FinanceDatabase db, MerchantRenameRule rule) {
  return db.transaction(() async {
    await db.externalAccountsDao.deleteRule(rule.merchantRenameRulePk);
    return refreshDisplayNames(
      db,
      patterns: [rule.pattern],
      rulePks: [rule.merchantRenameRulePk],
    );
  });
}

// The transactions a rename changed, as they were, for Undo.
class PastRename {
  const PastRename(this.before);
  final List<Transaction> before;

  int get count => before.length;
}

// Returns a transaction as the rule renames it: the rule's name, and its category when it has one.
Transaction renamedByRule(Transaction transaction, RenameRule rule, DateTime now) =>
    transaction.copyWith(
      name: rule.displayName,
      categoryFk: rule.categoryFk ?? transaction.categoryFk,
      subCategoryFk: rule.categoryFk == null
          ? Value(transaction.subCategoryFk)
          : Value(rule.subCategoryFk),
      dateTimeModified: Value(now),
    );

// Renames past transactions in one step (RR-12). Returns them as they were, for Undo.
Future<PastRename> renamePastTransactions(
  FinanceDatabase db,
  RenameRule rule,
  Iterable<String> transactionPks,
) async {
  List<String> pks = transactionPks.toList();
  if (pks.isEmpty) return const PastRename([]);
  List<Transaction> before = await (db.select(db.transactions)
        ..where((t) => t.transactionPk.isIn(pks)))
      .get();
  DateTime now = DateTime.now();
  await db.updateBatchTransactionsOnly([
    for (Transaction t in before) renamedByRule(t, rule, now),
  ]);
  return PastRename(before);
}

// Restores the titles and categories a rename changed.
Future<void> undoPastRename(FinanceDatabase db, PastRename rename) async {
  if (rename.before.isEmpty) return;
  DateTime now = DateTime.now();
  await db.updateBatchTransactionsOnly([
    for (Transaction t in rename.before) t.copyWith(dateTimeModified: Value(now)),
  ]);
}

// Makes `winner` win a conflict (RR-07): its priority becomes one more than the highest priority of
// the two rules, and the display names where both match are refreshed.
Future<int> pickConflictWinner(
  FinanceDatabase db,
  RenameRuleConflict conflict,
  RenameRule winner,
) async {
  MerchantRenameRule? stored = (await db.externalAccountsDao.getRules())
      .where((r) => r.merchantRenameRulePk == winner.pk)
      .firstOrNull;
  if (stored == null) return 0;
  return saveRenameRule(
    db,
    stored
        .toCompanion(false)
        .copyWith(priority: Value(priorityToWin([conflict.winner, conflict.loser]))),
    previous: stored,
  );
}

// Learning from the user's links (§4.5, §6.4 step 2, §6.5)

// One effective link between an external transaction and a Cashcaval entry, as rename rules read it.
class RenameLink {
  const RenameLink({
    required this.externalTransactionPk,
    required this.entryKey,
    required this.link,
  });

  final String externalTransactionPk;
  // The stored form of the linked entry, "t:<pk>" or "c:<pk>".
  final String entryKey;
  final MerchantLink link;
}

// Splits a list into parts small enough for one SQL "IN" list.
Iterable<List<T>> _chunks<T>(List<T> items, {int size = 500}) sync* {
  for (int i = 0; i < items.length; i += size) {
    yield items.sublist(i, min(i + size, items.length));
  }
}

// Returns the title of each entry by its stored key: a transaction's title or a composite's name.
Future<Map<String, String>> _entryTitles(FinanceDatabase db, Iterable<CashcavalEntryRef> refs) async {
  List<String> transactionPks = {
    for (CashcavalEntryRef ref in refs)
      if (ref.transactionPk != null) ref.transactionPk!,
  }.toList();
  List<String> compositePks = {
    for (CashcavalEntryRef ref in refs)
      if (ref.compositePk != null) ref.compositePk!,
  }.toList();
  Map<String, String> titles = {};
  for (List<String> pks in _chunks(transactionPks)) {
    for (Transaction t in await (db.select(db.transactions)
          ..where((t) => t.transactionPk.isIn(pks)))
        .get()) {
      titles["t:" + t.transactionPk] = t.name;
    }
  }
  for (List<String> pks in _chunks(compositePks)) {
    for (CompositeTransaction c in await (db.select(db.compositeTransactions)
          ..where((c) => c.compositePk.isIn(pks)))
        .get()) {
      titles["c:" + c.compositePk] = c.name;
    }
  }
  return titles;
}

// Returns the kind hint of each source row by its primary key.
Future<Map<String, String?>> _kindHints(FinanceDatabase db, Iterable<String> rowPks) async {
  Map<String, String?> hints = {};
  for (List<String> pks in _chunks(rowPks.toSet().toList())) {
    for (ExternalSourceRow row in await (db.select(db.externalSourceRows)
          ..where((r) => r.externalSourceRowPk.isIn(pks)))
        .get()) {
      hints[row.externalSourceRowPk] = row.kindHint;
    }
  }
  return hints;
}

// Loads the effective links of every external account's transactions that have a merchant key
// (§7.4.4 of the external accounts plan): the user's decision, else an automatic link the user
// didn't reject, to an entry that still exists. Each link carries the entry's title, the external
// transaction's key, counterparty and display name, and the kind hint of its primary source row.
// With `merchantKey`, only that key's links load.
Future<List<RenameLink>> loadRenameLinks(FinanceDatabase db, {String? merchantKey}) async {
  List<(ExternalTransaction, EffectiveLink)> linked = [];
  for (ExternalAccount account in await db.externalAccountsDao.getAccounts()) {
    String accountPk = account.externalAccountPk;
    List<ExternalTransaction> externals = await (db.select(db.externalTransactions)
          ..where(
            (x) =>
                x.externalAccountFk.equals(accountPk) &
                (merchantKey == null
                    ? x.merchantKey.isNotNull()
                    : x.merchantKey.equals(merchantKey)),
          ))
        .get();
    if (externals.isEmpty) continue;
    Map<String, ExternalMatch> matches = {
      for (ExternalMatch m in await (db.select(db.externalMatches)
            ..where((m) => m.externalAccountFk.equals(accountPk)))
          .get())
        m.externalTransactionFk: m,
    };
    Map<String, ExternalMatchDecision> decisions = {
      for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
            ..where((d) => d.externalAccountFk.equals(accountPk)))
          .get())
        d.externalTransactionFk: d,
    };
    Set<String> existing = await existingEntryKeys(db, {
      for (ExternalTransaction x in externals) ...[
        if (matches[x.externalTransactionPk]?.entryRef case CashcavalEntryRef ref) entryKey(ref),
        if (decisions[x.externalTransactionPk]?.entryRef case CashcavalEntryRef ref) entryKey(ref),
      ],
    });
    for (ExternalTransaction x in externals) {
      EffectiveLink? link = effectiveLink(
        decisions[x.externalTransactionPk],
        matches[x.externalTransactionPk],
        (ref) => existing.contains(entryKey(ref)),
      );
      if (link != null) linked.add((x, link));
    }
  }
  if (linked.isEmpty) return [];
  Map<String, String> titles = await _entryTitles(db, [for (var l in linked) l.$2.ref]);
  Map<String, String?> kindHints = await _kindHints(db, [for (var l in linked) l.$1.primaryRowFk]);
  return [
    for (final (ExternalTransaction x, EffectiveLink link) in linked)
      RenameLink(
        externalTransactionPk: x.externalTransactionPk,
        entryKey: link.key,
        link: MerchantLink(
          key: x.merchantKey!,
          title: titles[link.key] ?? "",
          counterparty: x.counterparty,
          displayName: x.displayName,
          kindHint: kindHints[x.primaryRowFk],
        ),
      ),
  ];
}

// Loads the rules that suggestions from history propose (§6.5, RR-08), the most linked first. It reads every linked bank
// row, so it runs away from the UI thread.
Future<List<HistorySuggestion>> loadHistorySuggestions(FinanceDatabase db) => runReads(db, _historySuggestions);

Future<List<HistorySuggestion>> _historySuggestions(ReadSession session) async {
  FinanceDatabase db = session.db;
  List<RenameRule> rules = [
    for (MerchantRenameRule r in await db.externalAccountsDao.getRules()) renameRuleOf(r),
  ];
  return historySuggestions(
    [for (RenameLink l in await loadRenameLinks(db)) l.link],
    rules: rules,
  );
}

// Returns up to five raw merchant texts of a key's external transactions, the newest first, for a
// rule's "Learned from".
Future<List<String>> merchantExamples(FinanceDatabase db, String merchantKey) async {
  List<ExternalTransaction> rows = await (db.select(db.externalTransactions)
        ..where((x) => x.merchantKey.equals(merchantKey))
        ..orderBy([(x) => OrderingTerm.desc(x.eventDate)]))
      .get();
  return {
    for (ExternalTransaction x in rows)
      if ((x.counterparty ?? "").trim().isNotEmpty) x.counterparty!.trim(),
  }.take(5).toList();
}

String _limitName(String text) => text.substring(0, min(text.length, NAME_LIMIT));

// Adds a suggestion from history as a rule for every account, with the key's merchant texts as
// its examples.
Future<void> addHistorySuggestion(FinanceDatabase db, HistorySuggestion suggestion) async {
  await saveRenameRule(
    db,
    MerchantRenameRulesCompanion.insert(
      pattern: _limitName(suggestion.pattern),
      displayName: _limitName(suggestion.displayName),
      origin: RenameRuleOrigin.fromHistory,
      examples: Value(await merchantExamples(db, suggestion.key)),
    ),
  );
}

// Stores a declined rule: turned off, so it renames nothing, and every key its pattern matches gets
// no rule offer or suggestion again (§4.2 "Never for this merchant", §4.5 Dismiss). It applies to
// every account.
Future<void> declineRenamePattern(
  FinanceDatabase db, {
  required String pattern,
  required String name,
  List<String> examples = const [],
}) async {
  await saveRenameRule(
    db,
    MerchantRenameRulesCompanion.insert(
      pattern: _limitName(pattern),
      displayName: _limitName(name),
      origin: RenameRuleOrigin.declined,
      enabled: const Value(false),
      examples: Value(examples.take(5).toList()),
    ),
  );
}

// Dismisses a suggestion from history with a declined rule.
Future<void> dismissHistorySuggestion(FinanceDatabase db, HistorySuggestion suggestion) async =>
    declineRenamePattern(
      db,
      pattern: suggestion.pattern,
      name: suggestion.displayName,
      examples: await merchantExamples(db, suggestion.key),
    );

// Learning from a rename (§4.2, §6.4)

// Where a rename that may teach a rule comes from.
enum RenameOfferSource {
  // The title of a Cashcaval transaction created from the external transaction (EA-26) or linked to it.
  title,
  // "Rename merchant" on the external transaction itself (EA-23).
  merchant,
}

// A rule that Cashcaval offers after a rename, with what the prompt (RR-02) shows.
class RenameRuleOffer {
  const RenameRuleOffer({
    required this.external,
    required this.account,
    required this.key,
    required this.newName,
    required this.proposal,
    required this.data,
    required this.rows,
    required this.source,
    this.category,
    this.subCategory,
  });

  final ExternalTransaction external;
  final ExternalAccount? account;
  final String key;
  final String newName;
  final RenameRuleProposal proposal;
  final RenameRuleData data;
  // The stored rules by primary key.
  final Map<String, MerchantRenameRule> rows;
  final RenameOfferSource source;
  // The category the user chose for the transaction, if any. "Also set category" shows it.
  final TransactionCategory? category;
  final TransactionCategory? subCategory;

  // The raw merchant text the rule learns from.
  String get merchantText => (external.counterparty ?? "").trim();
}

// Returns the active rule with this pattern for the same accounts, which a new rule would repeat.
MerchantRenameRule? activeRuleWithPattern(
  Iterable<MerchantRenameRule> rows,
  String pattern,
  String? externalAccountPk,
) => rows
    .where(
      (r) =>
          r.enabled &&
          r.origin != RenameRuleOrigin.declined &&
          r.pattern == pattern &&
          r.externalAccountFk == externalAccountPk,
    )
    .firstOrNull;

// Returns the rule offer for a rename (§6.4), or null when Cashcaval offers none. With the title source,
// `oldTitle` must have come from the external transaction's merchant text (step 1); "Rename
// merchant" skips that step. The person check (step 2) reads the titles linked to the key, without
// the entry linked to this external transaction when it is the one renamed, and without titles that
// came from merchant text, which the user didn't choose. Steps 3–6 run in
// proposePattern. No offer either when the new name is empty or unchanged, or when an active rule
// already gives the key this name. The offer leaves out Balance Correction, the category of a
// transfer's legs, because it says nothing about the merchant.
Future<RenameRuleOffer?> loadRenameRuleOffer(
  FinanceDatabase db, {
  required String externalTransactionPk,
  required String newTitle,
  String? oldTitle,
  RenameOfferSource source = RenameOfferSource.title,
  String? categoryPk,
  String? subCategoryPk,
}) async {
  String name = newTitle.trim();
  if (name.isEmpty) return null;
  ExternalTransaction? x = await db.externalAccountsDao.getTransaction(externalTransactionPk);
  // What the user typed is no merchant text, so a rule would never apply to it.
  if (x == null || typedOnly(x)) return null;
  String key = x.merchantKey ?? normalizeMerchant((x.counterparty ?? "").trim());
  if (key.isEmpty) return null;
  if (source == RenameOfferSource.title) {
    String old = (oldTitle ?? "").trim();
    if (old == name) return null;
    if (!cameFromMerchantText(old, displayName: x.displayName, counterparty: x.counterparty)) {
      return null;
    }
  } else if (name == (x.displayName ?? "").trim()) {
    return null;
  }
  List<RenameLink> links = await loadRenameLinks(db, merchantKey: key);
  String? renamedEntry = source == RenameOfferSource.title
      ? links.where((l) => l.externalTransactionPk == externalTransactionPk).firstOrNull?.entryKey
      : null;
  // The names the user gave the merchant: titles that came from merchant text don't count.
  Map<String, String> linkedTitles = {
    for (RenameLink l in links)
      if (l.entryKey != renamedEntry &&
          !cameFromMerchantText(
            l.link.title,
            displayName: l.link.displayName,
            counterparty: l.link.counterparty,
          ))
        l.entryKey: l.link.title,
  };
  String? kindHint = (await _kindHints(db, [x.primaryRowFk]))[x.primaryRowFk];
  if (looksLikePerson(
    key,
    counterparty: x.counterparty,
    kindHint: kindHint,
    linkedNames: linkedTitles.values,
  )) {
    return null;
  }
  RenameRuleData data = await loadRenameRuleData(db);
  RenameRule? current = winningRule(
    key,
    x.externalAccountFk,
    renameRuleAppliesToExternalRows,
    data.rules,
  );
  if (current != null && current.displayName == name) return null;
  RenameRuleProposal? proposal = proposePattern(
    key,
    name,
    merchantKeys: data.merchantKeys,
    rules: data.rules,
    linkedNames: linkedTitles.values,
  );
  if (proposal == null) return null;
  Future<TransactionCategory?> category(String? pk) async => pk == null
      ? null
      : await (db.select(db.categories)..where((c) => c.categoryPk.equals(pk)))
            .getSingleOrNull();
  TransactionCategory? main = categoryPk == "0" ? null : await category(categoryPk);
  return RenameRuleOffer(
    external: x,
    account: await db.externalAccountsDao.getAccount(x.externalAccountFk),
    key: key,
    newName: name,
    proposal: proposal,
    data: data,
    rows: {
      for (MerchantRenameRule r in await db.externalAccountsDao.getRules())
        r.merchantRenameRulePk: r,
    },
    source: source,
    category: main,
    subCategory: main == null ? null : await category(subCategoryPk),
  );
}

// Saves the rule that the learning prompt creates (RR-02) and refreshes the display names it
// changes. With `existing`, an active rule of the same pattern and accounts, that rule takes the
// draft's name, its category when the draft has one, and the draft's examples after its own.
// Returns the rule as saved.
Future<RenameRule> saveLearnedRule(
  FinanceDatabase db,
  RenameRule draft, {
  MerchantRenameRule? existing,
}) async {
  MerchantRenameRulesCompanion companion = existing == null
      ? MerchantRenameRulesCompanion.insert(
          merchantRenameRulePk: Value(draft.pk),
          pattern: _limitName(draft.pattern),
          displayName: _limitName(draft.displayName),
          categoryFk: Value(draft.categoryFk),
          subCategoryFk: Value(draft.subCategoryFk),
          externalAccountFk: Value(draft.externalAccountFk),
          appliesTo: Value(draft.appliesTo),
          origin: draft.origin,
          priority: Value(draft.priority),
          examples: Value(draft.examples.take(5).toList()),
          dateCreated: Value(draft.dateCreated),
        )
      : existing.toCompanion(false).copyWith(
          displayName: Value(_limitName(draft.displayName)),
          categoryFk: Value(draft.categoryFk ?? existing.categoryFk),
          subCategoryFk: Value(
            draft.categoryFk == null ? existing.subCategoryFk : draft.subCategoryFk,
          ),
          priority: Value(max(existing.priority, draft.priority)),
          examples: Value(
            {...?existing.examples, ...draft.examples}.take(5).toList(),
          ),
        );
  await saveRenameRule(db, companion, previous: existing);
  String pk = existing?.merchantRenameRulePk ?? draft.pk;
  MerchantRenameRule saved = (await db.externalAccountsDao.getRules())
      .firstWhere((r) => r.merchantRenameRulePk == pk);
  return renameRuleOf(saved);
}

// Returns the external transaction linked to a Cashcaval entry, or null when none is. When several
// are, as with a group, the first one found.
Future<String?> externalTransactionLinkedTo(FinanceDatabase db, CashcavalEntryRef ref) async {
  String key = entryKey(ref);
  Set<String> candidates = {
    for (ExternalMatchDecision d in await (db.select(db.externalMatchDecisions)
          ..where((d) => d.entryRef.equals(key)))
        .get())
      d.externalTransactionFk,
    for (ExternalMatch m in await (db.select(db.externalMatches)
          ..where((m) => m.entryRef.equals(key)))
        .get())
      m.externalTransactionFk,
  };
  for (String pk in candidates) {
    if ((await linkOf(db, pk))?.key == key) return pk;
  }
  return null;
}
