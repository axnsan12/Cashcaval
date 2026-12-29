# Private mode

Status: built. It has no mockup gallery; its screens are described below.

Paths are relative to `budget/lib/` unless they start with `docs/` or `test/`. The feature adds no tables and no schema
version.

## 1. Goal

A user shows the app to somebody beside them, or takes a screenshot of it. The categories, the charts and the way a page
works may be seen, the amounts may not. Private mode hides them until the user turns it off again.

It protects against a glance, not against a person who holds the unlocked phone. Someone with the phone in their hands can
still open an attachment, export a file or search for an amount.

### User stories

1. A user wants to show a friend how they plan their budgets. They turn on private mode on Home and pick Hide All
   Amounts. Each amount on each page is a patch of fog.
2. A user pays for lunch with a colleague beside them. The small amounts are no secret, the salary and the savings are.
   They pick Hide Large Amounts, and amounts above €100 are in the fog.
3. A user adds a payment while the mode is on. They type the amount and see it, save, and it is hidden in the list.
4. A user finds a mistake in a hidden amount. They tap it, confirm the phone's screen lock, and correct it. The other pages
   stay hidden.
5. A user turns the mode off. The phone asks for its screen lock first.
6. A user takes a screenshot of the web app for a bug report. They turn the mode on, take it, and turn the mode off
   without a question.

### Without the feature

Biometric Lock keeps others out of the whole app, but an unlocked app shows everything. Compact numbers ("€1.2K") still
tell the size.

## 2. Screens

### PM-1: The button on Home

An eye stands left of the ⋮ in the header of Home. It is crossed out and in the accent colour while the mode is on. A tap
opens PM-2, with the mode off or on.

Settings has a Private Mode row under Biometric Lock, with the current choice as its chip. It opens PM-2 too.

### PM-2: The Private Mode sheet

Three choices: Off, Hide All Amounts, Hide Large Amounts. The third one has its limit under it, "Above €100", and a pencil
at its end that opens the number pad to change it. A choice applies at once and closes the sheet.

The line under the title says what the mode leaves alone: "Amounts in titles, notes and attachments stay visible."

Off asks for the screen lock (§3.5). So does each change that shows more: from all amounts to large ones, and a higher
limit. A change that hides more asks for nothing.

### PM-3: A page with hidden amounts

A hidden amount shows fog in place of its digits: made-up digits, blurred until nobody can read them, that fade out through
uneven puffs. The fog has no outline, neither a box nor a pill. It has the colour and the size of the text. The digits are
the same for every amount, so neither their shapes nor their width tells anything. The currency stays where Number Format
puts it. So do the sign or arrow, the colour, and "≈" before an estimate. Dates, names, categories and the number of
transactions stay as they are.

A screen reader says "hidden amount", not the made-up digits.

### PM-4: Charts

Lines, bars, pie charts and the heat map keep their shapes and colours. The amounts beside the axis are left out, and
their space stays, so the chart has the same size. The bubble on a touched point shows the date and fog.

While large amounts are hidden, an axis shows its amounts only when none of them is above the limit. Otherwise the lower
labels would give the distance between two lines, and with it the hidden ones.

### PM-5: A transaction with a hidden amount

The sum is in the fog. A tap on it opens the number pad, which asks for the screen lock before it shows the amount or takes
a key. When the user doesn't confirm, it closes again. From then on the page shows its amounts, those of its items and
other sheets included, until it closes. The mode stays on, and other pages stay hidden.

### PM-6: Home screen widgets

The widgets for net worth, accounts, income and expenses, and budgets show the same fog, and change with the mode. Android
draws no blurred text in a widget, so the app hands it a picture of the amount.

## 3. Rules

### 3.1 Which amounts are hidden

- **Hide All Amounts** hides every amount, 0 included.
- **Hide Large Amounts** hides an amount that is above the limit, whatever its sign. An amount equal to the limit shows.
- An amount in another currency is converted to the limit's currency at the current rate, also when the payment has a
  rate of its own.
- An amount whose currency has no rate, or isn't known, is hidden.
- Each number is judged by itself, a total and a difference too. A day's total can be hidden while its payments show, and
  whoever adds them up knows it. That is accepted: the mode guards against a glance.

With a limit of €100, €1 = lei5 and no rate for the custom currency PTS:

| Amount | Shown as | Why |
|---|---|---|
| −€62.40 | −€62.40 | below the limit |
| €100 | €100 | equal to it |
| −€780 | fog | above it |
| lei450 | lei450 | €90 |
| −lei600 | fog | €120 |
| 3 PTS | fog | no rate |
| Total of €62.40 + €45 | fog | €107.40, though both parts show |

### 3.2 The limit

It starts at the equivalent of 100 USD in the primary currency, rounded to the nearest 1, 2 or 5 followed by zeros: €100,
£100, lei500, ¥20,000. It starts at 100 when the primary currency has no rate.

The start value follows the primary currency until the user sets a limit. A limit that the user has set keeps its own
currency when the primary one changes, and is compared in it.

### 3.3 Numbers beside the amounts

| Number | In both modes |
|---|---|
| Percentages, budget and goal bars | stay |
| "Same amount", "Amount differs by €0.50" | the text stays, the difference is an amount like any other |
| Exchange rates | stay. The other currency's amount is hidden by the same rule |
| Quantities ("2 ×") | stay, the unit price is an amount |
| Balances and gaps of external accounts | amounts |
| Installments, "€5/day for 3 more days" | the count stays, the amount is hidden |

### 3.4 Text that stays visible

Amounts that are part of a text: titles, notes, attachments, a bank's notification text, the raw data of a bank row, the
prompts and answers of AI requests. PM-2 says so for the common ones.

### 3.5 The screen lock

- `checkBiometrics(checkAlways: true)` asks for it: a fingerprint, a face, the PIN or the pattern. The Biometric Lock
  setting has no part in it.
- Refused or cancelled: nothing changes. A number pad doesn't open.
- The web app, and a phone without a screen lock: nothing is asked. An error of a phone that has a lock counts as refused.

### 3.6 Number pads and amount fields

- A pad that opens with a hidden amount asks for the screen lock first. This covers transactions, items, transfers and
  fees, budgets and their category limits, goals and loans, "Enter Amount" when a payment is marked as paid, and the ends
  of the amount filter. The sheets with a text field for a stored amount ask before they open: a recorded balance, a clean
  slate, a credit limit, a typed bank row, and the exchange rate of a payment.
- A pad that opens empty, or with an amount that shows, asks for nothing.
- The pad and its calculator always show what is typed.
- An amount that the user typed on a page shows in its field until the page closes, whether the page adds something or
  changes it. Other amounts on the page stay hidden: balances, totals, other transactions.
- An empty field shows its 0.
- Copying a hidden amount copies the real one, without a question. The message about it shows fog.

### 3.7 Outside the app's pages

| Where | In private mode |
|---|---|
| Home screen widgets | fog |
| Notifications of Cashcaval, such as a new bank payment | real amounts |
| Shared or copied lists, notes that the bill splitter writes, exports, backups, sync, AI requests | real amounts |
| App shortcuts, automation links | name no amounts |

## 4. Stored state

The choice, the limit and its currency are one JSON value under `privateMode` in SharedPreferences, beside the settings
and not in them. So it never reaches the `app_settings` row, a backup, the sync file or Export to Cashew, and restoring a
backup leaves it alone.

The mode is still on after a restart. It is read before the first frame, so no amount flashes up. Background jobs don't need
it: they post notifications, which show real amounts, and don't write home screen widgets.

## 5. In the code

- **Hidden unless asked otherwise.** `convertToMoney` returns the text for the screen, so it hides. A new page that calls it
  can't leak an amount. Text that is compared, stored, copied or sent passes `allWallets.unhidden`, which shows in a review
  that the real amount is meant. `copyAmount` copies the real text and shows the hidden one.
- **The formatter marks the digits** of a hidden amount with invisible characters, so symbol, code and sign stand where they
  do for a number. `TextFont` draws what is between the marks as fog, also in its rich text. The few places that draw text
  without it use `FogRichText`, or `blurredSpans` in the bubble of a chart. Where one is missed, dots show, never digits.
- **The fog is a picture**, drawn once for each size and weight of text and tinted by each text that shows it. A blur for
  every row would cost frames while a long list scrolls.
- **Each page that opens has an unlock of its own** (`AmountUnlockScope` in `pushRoute` and `OpenContainerNavigation`),
  which its sheets share. Unlocking gives the page accounts that show everything, and rebuilds it.
- **Animated numbers** jump to their end value while the mode is on. Counting up from 0 would show digits on the way to
  the limit.
- **Changing the mode** rebuilds all open pages once.

## 6. Risks

- **A page that formats an amount by itself** would leak it. The tests that open each screen with large data
  (`test/large_data_*_test.dart`) also turn on Hide All Amounts, and fail on any amount that still shows.
- **The made-up digits are wider or narrower than the real ones.** Rows have to hold them at 360 dp and at text scale 1.5, as
  they hold any amount.
- **A comparison of formatted texts** breaks when both are hidden, such as "same as 0" in the budget editor and the colour of
  the bill splitter's totals. These compare exact texts or numbers.
- **Hide Large Amounts looks normal** on a page that has only small ones. The eye on Home tells that the mode is on.

## 7. Decisions

- Hidden amounts are fog over digits, not dots: dots look awkward, and fog looks like a number that can't be read. Its edge is
  uneven, because a patch with clean, round ends looks like a button.
- The eye always opens the sheet. The mode takes two taps, and the sheet says each time what stays visible.
- The screen lock on a sum shows the amounts of its page until that closes, instead of ending the mode.
- Percentages and bars stay in both modes. With large amounts hidden, "78%" beside "€30/day" can tell a budget's size. The
  user sees what is on the screen and decides whether to show it.
- Notifications have no private mode.
- The screen lock is asked for the number pad of a hidden amount and for turning the mode off, not for opening a transaction.
- The mode is for showing the app to somebody beside the user. It doesn't have to stand up to a person who has the phone.

## 8. Out of scope

- Hiding names, categories or whole accounts.
- Turning the mode on by itself, for example when the screen is shared or cast.
- Blocking screenshots, or the picture in Android's list of recent apps.
- A button for the mode in the home screen widgets or the quick settings.

## 9. Code and tests

| Part | Files | Tests |
|---|---|---|
| State, limit, what is hidden | `struct/privateMode.dart`, `convertToMoney` in `functions.dart`, `AllWallets` in `database/tables.dart` | `test/private_mode_test.dart` |
| Fog | `widgets/fogText.dart`, `TextFont` in `widgets/textWidgets.dart` | `test/private_mode_widgets_test.dart` |
| Unlocking a page | `widgets/amountUnlock.dart`, `confirmScreenLock` in `struct/initializeBiometrics.dart`, `widgets/selectAmount.dart` | `test/private_mode_widgets_test.dart` |
| Eye, sheet, settings row | `widgets/privateModeSheet.dart` | `test/private_mode_widgets_test.dart` |
| Home screen widgets | `WidgetFog.kt` and the widget layouts in `android/` | the marks in `test/private_mode_test.dart` |
| All screens | | `test/large_data_*_test.dart` |
