# Payments that a refund cancels out

Status: CP2 is built (§8). Not built: CP3. Mockups: [mockups/cancelled-pairs.html](mockups/cancelled-pairs.html),
screens CP-01 to CP-06. "EA §n" is a section of [external-accounts.md](external-accounts.md). Merchants, banks and amounts are invented.

## 1. Goal

ZipRide charges 14.12, changes the route, gives the 14.12 back and charges 14.99. The bank lists −14.12, +14.12 and
−14.99 on one evening, and only the last one is worth a transaction. The user links the first two **to each other**. The
pair leaves the review, needs no transaction in Cashcaval, and still counts in the bank's balance.

### Without the feature

What 7.2.0 does with these three rows:

| In Cashcaval | What the review shows |
|---|---|
| Nothing | Three rows under Unmatched |
| −14.12 and −14.99, added directly from the notifications | +14.12 "looks like a refund" **of the −14.99**: the newest purchase wins, not the one of the same amount |
| −14.99, typed | It links by itself. The other two stay under Unmatched |
| −14.12, typed | It links, and +14.12 is offered as its refund |
| −14.12 for the next evening's ride, typed before its bank row | It links **by itself to the cancelled payment**, and stays there |
| "Bakery" −14.12, two days earlier | Suggested for the cancelled payment, "names differ" |

- **Ignore on both rows** does most of the job. They leave the review, count in the bank's balance, and stay ignored when
  a statement brings them again. But the user has to find both, and nothing shows that they belong together. When
  Cashcaval has added the 14.12, its balance stays off by 14.12.
- **The balance check** is right while neither is in Cashcaval. A statement that closes between the two shows a
  difference of 14.12, though, and an ignored row is still offered as an explanation of other differences.
- **A statement with only the 14.99** raises "Not on the statements" twice.

## 2. Screens

- **The card** (CP-01), under Suggested: both rows, and **Link Both** or **Not a Pair**.
- **The payment is in Cashcaval already** (CP-02): the transaction is the third line, and the buttons are **Link Both**
  and **Add as Refund**, which works as today. The card says what Link Both does to the transaction:
  - Cashcaval made it from this payment: "Removes ZipRide from Cashcaval". It asks first, like every deletion.
  - The user typed it: "ZipRide stays, without its bank row". It is then free for the right row, such as the −14.99 or the
    next evening's ride.
- **Add directly** asks about the refund with this card, as about any payment with a suggestion.
- **The account's list** (CP-03): both rows stay on their days, faded, and say "Cancelled out". They look like the rows
  before a clean slate.
- **The external transaction** (CP-04): a section "Cancelled Out By" with the other row and Unlink.
- **By hand** (CP-05, CP-06): "Link to Its Refund…", or "Link to Its Payment…" on money that came in, lists the account's
  rows of exactly the opposite amount within 90 days.
- **Undo** in the snackbar and Unlink on the page put both rows back into the review. Undo also restores a removed
  transaction. After Unlink or Not a Pair, the pair isn't suggested again.

## 3. Rules

**Cashcaval suggests a pair** when all of these hold. It never links one by itself.

1. Both rows are in one external account, after the clean slate, and exactly opposite in the account's currency.
2. The refund is on the payment's day or up to 3 days later, and after the payment when both times are known.
3. The merchants agree as in a merge (EA §7.2.1, rule 5), and both have one.
4. Neither is from a person, a transfer, a cash withdrawal, an exchange, interest or tax.
5. Nothing settles the refund, and Cashcaval has no transaction of its exact amount within 4 days, or in another currency
   with an estimate within 5 % of it. Someone who types both keeps today's automatic links.
6. The payment is open, or linked to one plain transaction of its own. A receipt, a transfer, a repeating payment or a
   purchase with a refund keeps the refund card.

The step runs before pass 1 of EA §7.4.2, so a cancelled payment no longer takes another ride's transaction. Each refund
takes an open payment before a linked one, then the nearest.

| Case | What happens |
|---|---|
| Two payments and one refund | One pair. The other payment stays in the review or keeps its transaction |
| A refund weeks later | Not suggested, because the purchase was probably real. The refund card covers 90 days, and CP-05 is there |
| Money sent to oneself and back | Rule 4. Between two linked accounts it is a transfer, because a pair is within one account |
| Both have their transactions | Nothing changes. The refund feature counts them as 0 in the category and the budget |

**A pair holds** while both rows exist, name each other, aren't voided, are exactly opposite and lie on the same side of
the clean slate. This is worked out on read. When the bank books another amount, both rows are back in the review. The
matching then only suggests for them, and links nothing by itself.

**Balances and totals.**

- Both rows count in the balance lines and in Expected balance. Budgets and totals see nothing, because there is no
  transaction.
- Neither row explains a difference.
- A balance between the two holds only the payment, so the check adds it to Cashcaval's side: a statement closes at 985.88
  on Dec 5, the refund comes on Dec 6, and 1,000.00 − 14.12 = 985.88.
- "Not on the statements" shows only when the statements list one of the two.

## 4. What is stored

- `external_match_decisions` gets one nullable column, `paired_external_fk`. A pair is two decisions of the kind `ignored`
  that name each other. `ignored` already means "it happened, and needs no transaction".
- `external_matches` gets the kind `pairSuggested`, at the end of the enum. A pair that was turned down is kept in
  `rejected_entry_refs`, as `x:<external transaction>`.
- No new table. The column and the kind came with schema version 1014.
- **Other sources and second imports** keep the pair, because it belongs to the external transactions, not to their rows.
  When one of them merges into another, the pair moves along. When both halves of the pair and a transaction would end
  up on one external transaction, the one that is there stays.
- **Sync**: each decision merges on its own, and the later one wins. A pair counts only when both halves name each other,
  so after a merge it is mutual or gone on every device. Nothing needs a repair. When a device deletes one half, the
  other half is open again everywhere, also when another device made the pair without knowing of the deletion.
- **An older version of the app** writes null into the column, also when it writes a decision again without the user, as
  when two external transactions merge. This version writes "" in a decision without another half. A `SyncChoice` therefore
  keeps the pair when the newer decision has null, unless the user linked the row there.
- **Backups** hold the column. **Export to Cashew** drops it with the other external tables.

## 5. Beside the currency design

A pair **feels the same** as the link of a payment in another currency to its bank row
([transaction-currency.md §5.4](transaction-currency.md#54-matching)): a card under Suggested with Link, Undo, Unlink on
the external transaction, and only exact amounts. It **differs** in three ways:

- A currency link joins a transaction and a bank row. A pair joins two bank rows, which stay two, because the bank booked
  two.
- The bank's amount crosses a currency link. Nothing crosses a pair.
- An estimate waits for the bank's amount, so it settles without asking. A wrong pair hides a real payment, so it asks.

## 6. What it doesn't cover

- **A hold that disappears without a refund row**: covered today. The bank connection drops it, or it shows as "Not on the
  statements", where Delete removes it, with its transaction if the user wants.
- **A partial refund** stays with the refund feature.
- **A refund that the bank converts at another rate** comes later. −61.18 and +60.31 RON for the same 12.00 EUR leave 0.87
  that has to count somewhere. Added as a refund of its purchase, it does
  ([transaction-currency.md §6](transaction-currency.md#6-worked-examples), example 10).

**Risk:** a real purchase and its return within 3 days look like a cancelled payment. The totals are the same either way,
and Add as Refund keeps the history.

## 7. Decisions

1. **Cashcaval doesn't link a pair by itself.** It suggests, because a wrong pair hides a real payment.
2. **Link Both removes a transaction that Cashcaval had made from the payment**, after asking. One that the user typed
   stays.
3. **Both rows stay in the account's list, faded**, because the bank's balance moved twice.

## 8. Parts

| Part | Contents |
|---|---|
| CP1 The right purchase | A bug fix of its own, without a schema change: the refund card takes the payment of exactly its amount, and the newest one only when there is none |
| CP2 Pairs, the small version | Everything above |
| CP3 The larger version | Same-day pairs without asking, with Undo under Matched. Link Both for two selected rows. Refunds that the bank converts at another rate. A payment that comes back in several parts |

### Code and tests

| What | Where |
|---|---|
| When a pair holds, and the rows that can be paired by hand | `struct/external/cancelledPairs.dart` |
| The suggestion | `struct/external/matching.dart` (`pairs`), loaded by `matchRunner.dart` |
| Link Both, Undo, Unlink, Not a Pair | `struct/external/decisions.dart` |
| The state of an account, the queue, the balance check | `struct/external/linkState.dart` (`pairs`), `reviewQueue.dart`, `reconcile.dart` (`halfPairs`) |
| The picker and the row of the other half | `pages/external/pairActions.dart` |
| The card, the page, the list | `widgets/externalMatchCard.dart`, `pages/external/externalTransactionPage.dart`, `externalTransactionsPage.dart` |
| Tests | `cancelled_pairs_matching_test.dart`, `cancelled_pairs_test.dart`, `cancelled_pairs_sync_test.dart`, `cancelled_pairs_pages_test.dart` |
