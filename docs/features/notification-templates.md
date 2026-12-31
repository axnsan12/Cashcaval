# Notification templates

**Status:** built. How notifications arrive, and what happens to the bank rows that they make, is in
[external-accounts.md](external-accounts.md) §5.4 and §8.3.

## 1. Goal

One app can report payments of several cards, in several currencies and in several wordings. A user should be
able to teach Cashcaval each wording once and say which account gets what, and change either later without
losing anything.

User stories:

- A user marks "RON 18.45" as the amount with one tap. The template also reads "18,45 RON" and "€24.00".
- A user pays with two cards through a wallet app, which writes "RON 18.45 with Northbank Direct". Each card's
  payments go to its own account.
- A user shares costs in lei and in euros. "You owe €24.00" goes to the account in euros, "You owe RON18.10" to
  the one in lei.
- One app writes "You owe" and "You get back". One account reads both, with two templates.
- A user moves an account to another template, or a template to another app, and keeps every bank row.
- A user sees all templates in one list, and which accounts each one fills.
- A user pays €21.70 abroad with a card in lei. The app writes "RON116.40 (€21.70) paid", and the transaction has both
  amounts.
- A bank's notifications end with the balance of the account. The user marks it once, and the balance is checked on every
  day with a payment, without typing it.

**Without it:** an account would have one app, one template and one card number, and changing the app would mean
removing the source, with the bank rows that only notifications reported.

## 2. Marking a sample

- **Amount** is the number with its currency and sign: "RON 18.45", "RON18.45", "18,45 RON", "-€24.00". The
  sample shows it as one word, with or without a space, so one tap marks it. The template reads every known
  currency on either side of the number. It is the only mark that a template needs.
  - **The currency stands elsewhere**, as in "spent EUR at CITY MARKET: 25.98". While Amount is on, a tap on
    the number marks it, and a tap on the currency adds it. Both take the amount's colour. The template then
    reads any known currency in that place.
  - **There is no currency**, as in "paid 15.78 with **9234". The amount is in the account's currency. If another
    notification prints one beside the number, the template reads it.
  - **Several currencies share the sign**, such as "$", "¥", "£" or "lei". It is the account's own currency when that
    uses the sign: "$24.50" is in Canadian dollars for an account in CAD. For any other account it is the US dollar, the
    yen, the pound sterling or the Romanian leu. "kr" and "Rs" say nothing to an account in none of their currencies, so
    such a payment is listed under "couldn't be read".
  - **Digits** can be grouped by stops, commas, spaces or apostrophes: "1'234.50". One or two digits after the last
    separator are decimals, and three are thousands. After a lone zero, and in currencies such as KWD, three are decimals.
    Where that leaves two readings, as in "KWD 4,500", the amount counts as unread.
  - **A currency between two numbers** belongs to the one that it is joined to, and never to the last digits of a card,
    as in "••4821 RON 24.50". In "Card 4821 RON 24.50", the words can't tell, so the currency is a word of its own, and
    a tap on either number takes it along.
- **Original amount** is a second amount: the one in the currency of the payment, as in "RON116.40 (€21.70)". The bank row
  and a transaction made from it then have both, as when a statement or the bank connection reports both. Only a number
  with a currency can be marked.
  - It counts when its currency isn't the account's. A shared sign is then another currency: beside an amount in Canadian
    dollars, "$" is the US dollar.
  - When Amount is in another currency than the account and the original amount is in the account's, the two trade places.
  - The printed currency that picks an account (§3) is that of Amount.
- **Balance** is the account's balance after the payment, as in "Spending pot RON balance: lei1,840.20". The account that
  takes the payment gets it as a balance (external-accounts.md §7.1.4). One without a currency is in the account's. One in
  another currency isn't recorded, and the result says so: "Balance €80.00 (not recorded)".
- **Optional parts.** Many payments print neither, so a notification without an original amount or a balance is read as if
  the sample had none. This is why each has a pattern of its own (`notificationOptionalParts.dart`):
  - The template's pattern finds the amount, the merchant and the card first. The two others then look at a text in which
    these are covered, so they never take a number that has a mark already. When one finds nothing, only its part is
    missing.
  - The original amount is found by the amount or the name right beside it with the punctuation between them, else by the
    words before or after it. The balance is found by the words before it on its line, else after it. One word is enough
    when it has four letters or a colon or a stop follows it: "bal. 500". A number alone on its line needs no word.
  - The words that come and go with a part aren't required from the start: the brackets of "(€21.70)", and the statement
    that holds the balance, "Your new balance is RON 500.00." Where that runs into a marked word, only the words up to the
    nearest one belong to it. What stands on the other side of such a part counts as beside the mark.
  - A merchant that such a part follows never takes in an amount. When the app changes the words of the balance, the
    payment is listed under "couldn't be read" and gets no wrong name.
- **Merchant** is one or more words. A sample without one is fine: the bank row then has no name, and takes the
  bank's when the bank books the payment. "Add directly" asks about such a payment, unless the template has a
  default category.
- **Card** is one or more words: the last digits ("4821") or a name ("Northbank Direct"). It takes the place of Card
  Number.
- **Required** words have to be in every notification, in the sample's order. All other words are free: they can
  differ, be missing, or have more words between them. So "Added by Mira" also reads "Added by Radu Pop", and a
  last sentence can go.
  - Some words are required from the start, and the sample shows them (`defaultRequired`). They tell which amount
    is meant and where a name ends. A tap while Required is on adds a word or frees it.
    - Up to two words before the amount on its line, with the punctuation and any amount between them and it. When
      there is none, the word, date or time after the amount, with the punctuation up to it.
    - The word before a card's digits, else the punctuation before them.
    - What stands right beside the merchant, a card's name and a currency that stands apart. After punctuation, the
      next word or amount too, because a name can hold a stop or a bracket of its own.
  - The required words beside the amount tell a payment from anything else: without them, a notification is
    ignored. When they are there and the rest can't be read, it is listed under "couldn't be read" (EA-35), so a
    change of the app's wording shows. A text without any digit, such as "You owe nothing this week", is ignored all
    the same. One word alone, such as "at", is weak, so the text has to print an amount too.
  - When no word on the amount's line is required, as in "RON 24.50" under a title, the amount has its line to itself in
    every notification. "10 EUR cashback, this week only" isn't read then.
  - When a freed word leaves a name without an end, or another amount comes first, the sample's result says so.
- **Income word** stays as it is.

The chip that is on explains itself below the chips, each with one short text:

| Chip | Text |
|---|---|
| Amount | Tap the amount. Its currency is part of it. When the currency stands elsewhere, tap it too. Without one, the account's currency counts. |
| Original amount | Tap the amount in the currency of the payment. Notifications without it are read too. |
| Balance | Tap the account's balance after the payment. Notifications without it are read too. |
| Merchant | Tap the name of the shop or person, word by word. Leave it out when there is none. |
| Card | Tap the card's number or name. It decides which account gets the payment. |
| Required | These words have to be in every notification. Other words can differ or be missing. Tap a word to change it. |
| Income word | Tap a word that shows only when money comes in, such as "received". Notifications with it count as income; the others count as expenses. |

What else the words of a sample do:

- A required amount, such as a total before the owed one, matches any amount, and a required date any date.
- A merchant or a card that ends its line, such as a title, ends it in every notification. A number in its name is then
  never taken for the amount.
- A currency counts with the number beside it on the same line. Apart from a number, a code counts only in capitals:
  "RON 12.50" is an amount, "Ron 12.50" a person and a number. Names such as "H&M24" and "ALL4YOU" stay whole.
- When the sample prints a currency, a number without one is no amount. This keeps shop numbers and codes out.

- A pattern gets the first 1,000 characters of a text. A name that goes on there counts as unread.

The sample's box shows what the template reads from it, or why it can't, and Save waits until every marked word comes out
as marked. When others come out, it says which: "Reads other words: −lei18.10 · P".

**Why required words and not ignored ones.** A payment's text holds more words that change than words that matter, and
a user sees the changing ones only with the second notification. With every unmarked word fixed, a template fails on
the first difference. The price is that a looser template can read a notification that it shouldn't, such as
"RON 18.45 at CITY MARKET was declined" by a template made from "RON 18.45 at CITY MARKET". The samples on the page
show such a case, and one more required word stops it when the payments have one that the others lack.

A template opens again with its marks, so an edit starts from what the user marked. Until a mark changes, the stored
template stays exactly as it is, so a new name or another account never changes what it reads. A template saved before
the marks were stored opens with the words that its pattern finds in its sample, or else in a recent notification. Its
own filter, such as "approved", becomes required words, and keeps leaving out notifications without them. When the
pattern can't read its own sample, or its filter is part of a word, it opens unmarked.

A tap on another sample takes all marks along to the same words there. A sample that the template can't read has no
marks, and Save waits until its amount is marked or the user goes back.

A sample without the original amount or the balance shows the other marks. The template stays made from the sample that has
them, also when the user changes a required or an income word on the one that is shown. A tap that moves the amount, the
merchant or the card there makes the template from the shown sample, which has no words for the missing part.

## 3. Links

A **link** connects one template with one shadow account. A template can have many links, and so can an account.
A link says what it takes:

- **Card:** any, or one card as the template reads it.
- **Currency:** any, or the account's only.

One account can link to a template twice, for two cards.

**One notification, one template, one account.** The templates of the app are asked in the order of their list
(NT-06). The first one that reads the notification and has a link for it takes it. A link counts when its card
and currency allow the payment. Of the template's links, one takes it:

1. A link that names the card goes before one for any card.
2. Then a link whose account is in the printed currency goes before the others.
3. Then the account that is higher in the template's list (NT-01).

The user changes both lists by dragging. A new template and a new account go to the end of theirs.

**A paused account** still gets its payments in this sense: they go to no other account and no later template, and
aren't stored. The same holds on a phone for an account that another device listens for. So a payment never lands in the
wrong account, and two phones never add it twice. The account has to be meant, though: by its card, or by a currency that
no account here has. By its place in a list alone, it takes nothing from an account that the phone listens for.

Each sample on a template's page names the account it goes to. When another template takes it, the sample says so:
"Read by Splitter · You get back". A notification that one template read is no failure of another.

The page says "→ Travel card · Paused" for a sample of a paused account.

**Payments that make no row** stay on the phone for 30 days (`NotificationFailures`):

- Those that no template can read are listed on the page of each account that a template of the app links (EA-35).
- Those that a template reads and no account takes, such as "CAFE LUNA · 12,30 RON with Harbour Card", are listed there
  as "1 payment without an account", with a button to the template. Its page lists the card.

A change of a template or a link drops only those that are no payments any more. Those that can be read and placed now
come under Earlier Notifications of their account, where the user adds them.

**The same card.** Digits match when one ends with the other: "4821" and "••4821". A name matches without regard to
case, spaces and punctuation: "northbank direct" and "Northbank Direct". A name never matches a part of another:
"Northbank" isn't "Northbank Direct". Printed digits also match a name that ends in them, such as "Visa 4821".

### 3.1 Worked examples

Links of a wallet app's template: Current (RON) takes "Northbank Direct", Travel card (EUR) takes "Meridian Visa".

| Notification | Goes to |
|---|---|
| CITY MARKET · RON 18.45 with Northbank Direct | Current, −18.45 |
| HOSTEL LISBOA · €24.00 with Northbank Direct | Current, with €24.00 as the original amount (rule 1) |
| HOSTEL LISBOA · €24.00 with Meridian Visa | Travel card, −24.00 |
| CAFE LUNA · 12,30 RON with Harbour Card | nobody: it is listed as a payment without an account, and the template's page lists the card |
| HOSTEL LISBOA · €24.00 with Meridian Visa, while Travel card is paused | nobody |

Links of a cost-sharing app's template, both for any card and any currency: Shared costs (RON), Shared costs EUR.

| Notification | Goes to |
|---|---|
| You owe RON18.10 | Shared costs (rule 2) |
| You owe €24.00 | Shared costs EUR (rule 2) |
| You owe £7.00 | Shared costs, the first of the two (rule 3), with £7.00 as the original amount |

Links of a bank's template, both for one card: Current (RON) takes "9234", Euro card (EUR) takes "7730".

| Notification | Goes to |
|---|---|
| paid 15.78 with **9234 | Current, −15.78 lei, without a merchant |
| paid 15.78 with **7730 | Euro card, −€15.78 |

Without a card and without a currency, the first account takes the payment.

Two templates of one app, both linked to Current for any card: "Card payment" above "Any payment", whose words also fit
card payments.

| Notification | Read by |
|---|---|
| Card payment 12.00 RON at CAFE LUNA | Card payment, the first one, once |
| Payment 80.00 RON to HARBOUR ENERGY | Any payment |

Two accounts can also have a template each for one app. The first template then takes every payment that it reads, also
one in the other account's currency, unless its link is for its own currency only. One template with both accounts needs
no such setting.

## 4. Screens

| ID | Screen |
|---|---|
| NT-01 | **Read Notifications**, a template's page: the sample with its marks, the other samples with the account each goes to, the accounts, and the template's name, app and Delete |
| NT-02 | The same page for an app without cards: the currency decides |
| NT-03 | **Link Account**: the account, its card and its currency. The cards come from the samples. An existing link can be removed here |
| NT-04 | **Notifications**, the source page of an account: its templates, the setting for new transactions, the listening device and Pause |
| NT-05 | **Add Template**: the templates of other accounts, or a new one. Without another template, a new one starts at once |
| NT-06 | **Templates**: every template, by app, with its accounts. Settings › Tools & Extras › Notification Templates |
| NT-07 | **App**: the apps that sent notifications recently, with how many of each the template reads |

- A card that a sample names and no link takes is listed under the accounts as "Card in 1 notification · Choose an
  account". A tap opens NT-03 with that card.
- Chips start where the text around them does, also in NT-03 and under New Transactions, and the row of marks keeps 10
  dp from the sample's card.
- The setup of an account (EA-15) ends on NT-01, with that account linked already. Its Notifications page (NT-04)
  opens after it, with the setting for new transactions and the notifications that came before.
- Rows of shadow accounts start with the bank icon. A dot in a color marks a Cashcaval account, which often has the same
  name.
- "Add Account" and a card without an account open the picker of accounts at once. A tap on the new row opens NT-03.
- A new template is named after its app and the words that tell its payments, "Splitter · You owe", or "Pocket Wallet ·
  Payments" when they are a single word. The app in the name changes with the template's app. In NT-06, the app's name
  stands above the group and not in each row.
- The accounts of a template and the templates of an app have a drag handle when there is more than one, with a line
  under them: "First template wins. Drag to reorder." and "First account wins. Drag to reorder." When the accounts
  differ in currency, the second one is "Matching currency wins, then the first account. Drag to reorder." When each
  account has a card of its own, that line is left out, because the card alone decides.
- Leaving NT-01 with an unsaved change of a mark, an account, the app or the name asks whether to discard it. Looking at
  another sample is no change.
- Deleting a template asks first and names the accounts that lose it. Their bank rows stay.
- Where notifications can't be read, such as on the web, the list shows the templates and says "Android app only".

## 5. Data

No new table and no new column. The balances of notifications have a type of their own, which came with schema 1020
([storage-format.md §2.5](../storage-format.md#25-cashcavals-schema-versions)).

- **Links** are in the template's definition, in the order of its accounts, so they go with the template:

  ```json
  {"type": "marked", "order": 2, "links": [
    {"account": "x1", "card": "Northbank Direct"},
    {"account": "x2", "ownCurrencyOnly": true}]}
  ```

  `card` and `ownCurrencyOnly` are optional. `order` is the template's place among those of its app.
- **The source** stays one per account. It holds the account's rows, the listening device and Pause. Adding a link to
  an account without a notification source adds one. Removing the last link keeps the source and its rows.
- **The listening device** changes only on NT-04. A link that is added on another phone or on the web leaves it, and
  Pause, alone. An account that no device listens for yet gets the phone on which it is linked.
- A template without `links` takes them from the sources that name it in `templatePk`, with their `number` as the card.
  Unlinking an account removes its links, and a link to an account that is gone counts for nothing.
- **The app** belongs to the template: `appPackage`, which exists, and its label in the definition.
- **The definition** of a marked template also holds its `sample` and the `marks`, as positions in the sample, beside
  the patterns that they make:

  ```json
  {"sample": "CITY MARKET\nRON 18.45 with Northbank Direct",
   "marks": {"merchant": [0, 11], "amount": [12, 21], "card": [27, 43], "required": [[22, 26]]}}
  ```

  `wording` is the pattern that they make. `pattern` is one for versions up to 7.4.0, with the groups that they know. It
  reads an amount and its currency in the sample's order only. These versions need a merchant and list a payment that
  they can't read. It is offered under Earlier Notifications after the update.
- A template with an original amount or a balance has a pattern for each, `original` and `balance`, and their places in
  `marks` under the same names. A template without them stores nothing new. Versions up to 7.6.1 don't know the two, and
  would drop them when they save the template. They don't read data of schema 1020, so none of them gets such a template.
- **Older versions** (up to 7.4.0) know only `package`, `templatePk` and `number` of a source. Cashcaval keeps writing the
  account's first link there, so a phone that isn't updated yet goes on with that one. `named` repeats these values. When
  they differ from it, an older version has changed the account's card or template, and that change takes the place of
  the account's first link. When such a phone saves a template, its links go, and the ones that the sources name come
  back.
- Templates from before the marks keep their patterns. The groups `number` and `currency` read as the card and the
  currency. Their links are written into them on the start of the Android app, and on the first change elsewhere
  (`keepNotificationLinks`). One that is used for two apps becomes two templates then. Every device does this by itself,
  so the rows keep their times and lose against a real change ([storage.md](storage.md) §5.1), and the second template
  has the same key everywhere. The places in `order` and the values for older versions are written in the same way.
- The listener's allow-list follows every change of a template, a source or an account, also one that a sync brings.
- Configurations from Cashew have no marks. They keep reading as they do until the user marks a sample, and take their
  app when they are linked. One that the user deleted stays deleted.
- The template that read a row is in the row's parser version, so "Add directly" takes the default category from it
  when an account has several templates.

## 6. Out of scope

- An amount in a currency that Cashcaval doesn't know. The number alone can be marked, and it counts in the account's
  currency.
- Sending payments of one card to two accounts, such as by merchant.
- Templates written by AI.
- Notifications that only tell a balance, without a payment. A template needs an amount, and the balance of a day is worked
  out from the bank rows of its payments.

## 7. Code and tests

Code paths are relative to `budget/lib/`, tests to `budget/test/`.

| Part | Code | Tests |
|---|---|---|
| The words of a text: amounts, currencies, dates | `struct/external/notificationText.dart` | `notification_template_test.dart` |
| Marks and the pattern that they make | `struct/external/notificationMarks.dart` | `notification_template_test.dart`; `notification_wordings_test.dart` holds the wordings that are easy to read wrong |
| Reading a notification | `struct/external/notificationTemplate.dart` | `notification_template_test.dart` |
| The original amount and the balance in a text | `struct/external/notificationOptionalParts.dart` | `notification_wordings_test.dart`, `notification_template_test.dart` |
| The balance of a day | `struct/external/notificationBalances.dart` | `notification_balances_test.dart` |
| Links, the order and which account takes a payment | `struct/external/notificationLinks.dart` | `notification_source_test.dart` |
| Several devices and versions, Pause, payments without a row | `struct/external/notificationLinks.dart`, `notificationSource.dart`, `notificationFailures.dart` | `notification_devices_test.dart` |
| NT-01, NT-02 | `pages/external/notificationTemplatePage.dart` | `notification_pages_test.dart` |
| NT-03 | `pages/external/notificationLinkWidgets.dart` | `notification_pages_test.dart` |
| NT-04 | `pages/external/notificationSourcePage.dart` | `notification_pages_test.dart` |
| NT-05 to NT-07 | `pages/external/notificationTemplatesPage.dart` | `notification_pages_test.dart` |

A wording that a template reads wrong gets a case in `notification_wordings_test.dart`, with invented names.
