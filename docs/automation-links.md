# Automation links

Cashcaval answers links on `https://cashcaval.cvjd.me`. A link opens a page in Cashcaval, adds a transaction or
corrects an account's balance. The routes and parameters follow Cashew's app links, so links
written for Cashew work once `cashewapp.web.app` becomes `cashcaval.cvjd.me`.

There are two ways to send a link:

- **Open it** (any platform): tap it, open it from a browser or another app, or have an automation
  app open the URL. Cashcaval comes to the front.
- **Broadcast it** (Android only): automation apps such as Tasker or MacroDroid send it to Cashcaval's
  receiver. Cashcaval stays in the background. Only `addTransaction` and `correctTotalBalance` links are
  accepted this way, and only while **Settings → Transactions → Automation Apps** is on.

## Writing a link

```
https://cashcaval.cvjd.me/<route>?<parameter>=<value>&<parameter>=<value>
```

- Encode values for a URL: a space is `%20`, `&` is `%26`, `#` is `%23`.
- Parameter names can be written in any case (`walletPk`, `walletpk`). Route names cannot.
- Names (categories, accounts, budgets, goals) match exactly first, then ignoring case. Category and
  account names also match as part of a name ("Food" finds "Fast Food" when there is no "Food"),
  except in balance corrections.
- Dates: `2026-12-14`, `2026-12-14T08:30`, or a common format such as `14/12/2026`, `12/14/2026`
  or `14.12.2026`. Without a date, the current time is used.
- Amounts use a dot for decimals: `-12.50`. A negative amount is an expense, a positive one income.

## Routes

### Add a transaction now: `/addTransaction`

Adds the transaction at once and shows "Added Transaction". When no parameter decides the category,
Cashcaval asks for it.

| Parameter | Meaning |
|---|---|
| `amount` | Signed amount: negative for an expense, positive for income |
| `currency` | The currency that `amount` was paid in, such as `EUR`, when it isn't the account's. A code that Cashcaval doesn't have is an error |
| `accountAmount` | What the account was charged for a payment in another currency. Without it, the account's amount is an estimate at the rate of the day |
| `title` or `name` | Title |
| `note` or `notes` | Note. Its `#words` and `@words` are the transaction's tags and people, and make new ones. `#` is `%23` in a link |
| `date` or `dateCreated` | Date and time |
| `category` or `categoryPk` | Main category, by name or key |
| `subcategory` or `subcategoryPk` | Subcategory; alone, it also picks its main category. `none` or `-` means no subcategory |
| `FallbackCategory` | Main category to use when no other parameter decides the category |
| `account`, `wallet` or `walletPk` | Account; the primary account when missing or not found |
| `budget` or `budgetPk` | A manual budget to add the transaction to |
| `goal` or `goalPk` | A goal to add the transaction to |
| `categoryPolarity` | `true`: the category decides income or expense, whatever the amount's sign |
| `JSON` | Several transactions at once: `{"transactions":[{"amount":"-5","title":"Coffee"},{...}]}`, each with the parameters above. No other parameter goes with it |

The category comes from, in order: `category` with `subcategory`, `subcategory` alone, `category`,
a category Cashcaval remembers for the title, then `FallbackCategory`.

```
https://cashcaval.cvjd.me/addTransaction?amount=-4.50&title=Coffee&category=Dining
https://cashcaval.cvjd.me/addTransaction?amount=-60&title=Groceries&FallbackCategory=Shopping&account=Card
https://cashcaval.cvjd.me/addTransaction?amount=2500&category=Salary&date=2026-12-01
https://cashcaval.cvjd.me/addTransaction?amount=-12&currency=EUR&title=BookNook&category=Dining
```

### Open the add page filled in: `/addTransactionRoute` or `/addTransactionPage`

Same parameters as `/addTransaction`, plus:

| Parameter | Meaning |
|---|---|
| `prompt` | `false` skips the input prompts set in Settings → Transactions → Add Transaction Steps |

Saving the page asks about a `date` that is more than a month in the past or in the future, unless the
user sets the date on the page.

```
https://cashcaval.cvjd.me/addTransactionRoute?amount=-987&title=Shopping&category=Shopping&prompt=false
```

### Transfer: `/addTransferRoute` or `/addTransferPage`

Opens the Transfer Balance page filled in.

| Parameter | Meaning |
|---|---|
| `accountFrom` or `walletFrom`, `walletFromPk` | Source account (the primary account when missing) |
| `accountTo` or `walletTo`, `walletToPk` | Destination account |
| `amountFrom` or `amount` | Amount leaving the source, in its currency |
| `amountTo` | Amount reaching the destination; with `amountFrom` and two currencies, it sets the rate |
| `title` or `name` | Title |
| `date` or `dateCreated` | Date and time |
| `fee` | A fee that the source pays on top, in its currency |
| `feeCategory` | The name or key of the fee's category (the one of the last fee when missing) |

```
https://cashcaval.cvjd.me/addTransferRoute?accountFrom=Cash&accountTo=Savings&amountFrom=50
```

### Correct an account's balance: `/correctTotalBalance` and `/correctTotalBalanceRoute`

`/correctTotalBalance` sets the account's total to `amount` at once, with one Balance Correction
transaction for the difference (none when the total already matches). Without `amount` it opens the
Correct Balance page. `/correctTotalBalanceRoute` always opens the page, filled in.

| Parameter | Meaning |
|---|---|
| `amount` | The account's correct total (may be negative) |
| `account`, `wallet` or `walletPk` | Account; the primary account when missing. A name must match exactly or ignoring case; an unknown account is an error, never another account |
| `title` or `name` | Title |
| `date` or `dateCreated` | Date and time |

```
https://cashcaval.cvjd.me/correctTotalBalance?amount=1250.40&account=Cash
```

### Pages

| Route | Parameters | Opens |
|---|---|---|
| `/addBudgetPage` | | Add Budget |
| `/searchTransactionsPage` | `query` | Search, with the text typed in |
| `/notificationSettingsPage` | | Notification settings |
| `/allSpendingPage` | `showWidgetConfig=true` also opens the Income & Expenses settings | All Spending |
| `/allSpendingPageNetWorthFiltered` | | All Spending for the Net Worth section's accounts and period |
| `/budgetPage` | `budgetPk` or `budget` (name) | The budget; the budget list when it is not found |
| `/transactionPage` | `transactionPk` | The transaction's edit page |
| `/upcomingOverdueTransactionsPage` | `transactionPk` (optional) | Scheduled transactions, on the transaction's tab, with it highlighted |
| `/walletPage` | `walletPk`, `account` or `wallet` | The account's page |

## Automation apps (Android)

1. In Cashcaval, turn on **Settings → Transactions → Automation Apps** and confirm.
2. In the automation app, send a broadcast intent:
   - Package: `me.cvjd.cashcaval`
   - Class: `me.cvjd.cashcaval.UriReceiver`
   - Extra: `uri` = the link (or put the link in the intent's data)
   - Target: Broadcast Receiver

Over adb:

```
adb shell "am broadcast -n me.cvjd.cashcaval/.UriReceiver --es uri 'https://cashcaval.cvjd.me/addTransaction?amount=-4.50&title=Coffee&category=Dining'"
```

- The receiver answers `queued`, or the reason it refused the link: Automation Apps is off, the
  link is not a `cashcaval.cvjd.me` link, the route is not `addTransaction` or `correctTotalBalance`,
  or 100 links are already waiting.
- Cashcaval runs queued links right away when it is running, even in the background, and otherwise the
  next time it opens. After **Force stop** in Android's app info, Android delivers no broadcasts to
  Cashcaval until the user opens it again. A transaction whose category no parameter decides waits until
  Cashcaval is in front, then asks for the category; `category` or `FallbackCategory` avoids that.
- Broadcast links must carry a valid `amount`, may use only the parameters listed for their route
  (`prompt` and `messageToParse` are not accepted), and a `JSON` list holds at most 50
  transactions. Links that break these rules are dropped.

### Security

Android lets any app on the device call Cashcaval's receiver; it cannot check who sent a link. While
Automation Apps is on, any installed app could add transactions or balance corrections the user did
not make. It cannot read, change or delete existing data, and the receiver never answers with data.
Automation Apps should stay off unless an automation app uses it. The setting belongs to the device: a
restored backup or synced settings never turn it on.

Opened links (not broadcasts) work without the setting, as in Cashew: a link that adds a transaction
or corrects a balance does so as soon as Cashcaval opens it, and Cashcaval shows what it did.
