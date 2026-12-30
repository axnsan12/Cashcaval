# AI category suggestions

Suggests a category for a title that Cashcaval doesn't know, with the decision model of the AI settings. Status: built.

- Mockups: [mockups/ai-categories.html](mockups/ai-categories.html). Screens are cited as **CS-nn**.
- Keys, models, consent per provider and the feature switches: [ai-providers.md](ai-providers.md).
- Where bank rows get their category: [external-accounts.md](external-accounts.md) §5.4 and §5.6, and
  [merchant-rename-rules.md](merchant-rename-rules.md) §4.3.

---

## 1. Goal

Cashcaval knows a category when the user entered the same title before, or when a rename rule sets one. For any other
title the user picks from a grid. This feature fills that gap: it asks a decision model which of the user's own
categories fits, and offers the answer where the category is picked. The user decides by saving, or by picking another
one.

It differs from the other AI features in one way. It runs while the user types, without a tap for each request. So it
has a consent of its own, which says that in plain words, and a list of everything that was sent.

Without the feature, everything stays as it is. It has no part in what Cashcaval already knows.

## 2. User stories

1. A user types "New tyres", then 640, and goes on to the category. After the last category, Car › Service glows. One
   tap takes it.
2. A user fills in the form without the steps. When they leave the title, Car › Service appears in the header with a
   rainbow ring. The amount is in, so they tap Save.
3. A user doesn't agree with the suggestion. They tap it, pick another category, and save. The next time they type that
   title, Cashcaval knows the category by itself and sends nothing.
4. A user is on a trip. "Bakery" is suggested for Trips and not for Going Out, because the last transactions are in
   Trips.
5. A user adds four new bank rows at once. Each sheet that asks for a category has a suggestion at the end of the grid.
6. A user scans a receipt. The scan couldn't place three of its lines, and the review shows them in Biscuit, Clothes and
   Gifts with a small ring.
7. A user wants to know what left the phone. AI settings › Sent Requests lists each request with its time, its text and
   the answer.
8. A user is on a train without a connection. Nothing glows, nothing waits, and nothing is said about it.

## 3. Screens

**CS-01 AI settings.** Features has a fifth switch, "Category Suggestions", with "Asks by itself about transactions,
receipts and rename rules". Below it, "Sent Requests" opens CS-09. Without a key, the switch is greyed out like the
others. While the suggestions pause, a card under the switch says until when and why, with Resume (§5.9).

**CS-02 Turning it on.** The switch opens this sheet, and stays off until the user taps Agree and Turn On. The sheet
says when requests go out, to whom, what is in them and what never is. "See an example" opens Prompt Preview with a
request made from the user's own categories and one of their past titles. Nothing is sent for it. For a user who has the
steps of the app, it also says that the amount will be asked for before the category (§5.3). The text is in §5.7.

**CS-03 The category step.** The grid as it is today. The suggestion stands after the last category, where the "+" is
otherwise, and the "+" moves on by one place. Its tile has the icon of the subcategory on the colour of the main
category, the rainbow ring, a small ✦ on its corner, and both names on two lines. A category that Cashcaval knows from
the past (§5.1) stands there without the colours, with a small clock in place of the ✦. A tap picks both, and the sheet
of subcategories doesn't open. The sheet opens as high as its content, so that the suggestion and the "+" are visible.

**CS-04 The same sheet while it waits.** The place is kept from the moment the sheet opens, with a faint tile, and the
sheet has its full height, so nothing moves when the suggestion arrives. When none comes within 5 seconds, the "+" goes
back to its place. The categories and the sheet stay where they are. When nothing is asked, the sheet is as it is today.

**CS-05 The form with a suggestion.** The header shows the suggested category as it shows a picked one: its icon, its
colour and its name, here with the ring around the icon and a small ✦ on its corner. The ✦ is part of the icon and not a
button of its own. The subcategory follows the name. The row of subcategories, which makes the header 48 dp higher,
doesn't appear, because the page would move under the user's finger. The bottom button is Add Transaction, or Enter
Amount while the amount is missing. Saving accepts the suggestion. A tap on the icon opens the grid.

**CS-06 After the shimmer.** The ring turns for about two seconds and then stands still, in the same colours. It stays
until the user saves or picks a category, so a suggestion can always be told from a choice. This is also how it looks
from the start when the system asks for less motion, or with the battery saver.

**CS-07 Several bank rows.** "Add" for several rows opens one sheet for each row without a category, as today, with the
suggestion of CS-03. The sheet for new rows (EA-47) and the grid of an app link have it too. There is no mockup of its
own.

**CS-08 A rename rule.** The rule's category stays empty. The suggestion is a chip at the end of its row, and a tap
fills it in.

**CS-09 Sent requests.** The requests of the last 30 days, newest first, at most 200: the title as it was sent, the
answer with its certainty, the time, and what the user picked when it was something else. A tap opens Prompt Preview
with the request as it was sent. The menu has Clear List.

**CS-10 More categories than fit.** The sheet fills the screen and opens at the end of the list, so that the suggestion
is visible. The first categories are one swipe away. At 360 × 760 dp this starts with 27 main categories.

**CS-11 The lines of a receipt.** The review of a scan (composite-transactions, C8) shows a suggested category with a
ring around the line's icon and a small ✦. A line that is only a guess keeps its "?" and the orange dot, also with a
suggestion that isn't sure. There is no mockup.

## 4. Data model

No table and no migration.

| What | Where | Value |
|---|---|---|
| The switch | Setting `aiFeatures` (this device only) | `categorySuggestions` joins the names |
| Consent | Setting `geminiConsent` (this device only) | `categorySuggestion`, and `openrouter.categorySuggestion` |
| Sent requests | App-private file `aiCategoryRequests.json`; the browser's local storage on the web | The newest 200 of the last 30 days. Each text is stored once, because the names of the categories are in every request |
| Whether the switch moved the steps of the add page | SharedPreferences `aiCategoryStepsMoved` | Turning the switch off then moves them back |
| When to ask again after an error, and the requests of the day | SharedPreferences `aiCategoryPause`, outside `userSettings` | The end of the pause, its reason, and a count per provider and day |

- **Sync, backups, exports:** none of it takes part. Android's backup rules leave the file out, as they do
  `externalGeminiSuggestions.json`. The file says what was sent from this device, so another device has no use for it.
- **Transactions** don't record that a category was suggested. A saved suggestion is the user's category like any other.
- **An older version** ignores the new names in the two settings.

## 5. Rules

### 5.1 What Cashcaval knows comes first

Nothing is sent when one of these gives a category, in this order:

1. The rename rule of a bank row.
2. The category that transactions with exactly this title have most often, ignoring case, spaces and diacritics. This
   includes the subcategory.
3. The associated title that is exactly this title.
4. The deposit word, which picks Deposits.

While the feature is on, a category found by 2 or 3 fills the same places as a suggestion (CS-03, CS-05), without the
colours, because the user chose it before. Without the feature it is only offered as a row to tap while the user types,
and a user who taps Next instead loses it.

### 5.2 Where it steps in

| Place | Suggestion | Notes |
|---|---|---|
| Add page, category step | At the end of the grid | CS-03 |
| Add page, form | In the header | CS-05. Only while the user has picked no category and no sheet of categories is open |
| Add page from a bank row, or from a link that opens the page | As the two above | The title is known when the page opens, so the request goes out then. "Add" and "Add Instead" in the review queue open it |
| Several bank rows; the sheet for new rows; an app link without a category | At the end of the grid | Requests of up to 10 rows, for at most 50 rows of one action. A row that waits for an answer from the user is asked about when its sheet opens, never in the background |
| Rename rule | A chip in the row of the category | Asked when the page of a new rule opens with a name, and for any rule without a category when the user leaves its name or opens the grid. Opening a stored rule sends nothing. A suggestion never fills the field by itself, because a rule acts on every later payment. The request holds the rule's name |
| Lines of a scanned receipt | On the line's icon | CS-11. All lines that the scan gave only a guess, or that were hard to read, when the review opens. A suggestion replaces the guess, which is the category of the whole receipt, from 30 % on. It replaces a category that the scan picked itself only when it is sure. A category that the user sets by hand wins, and only that is learned, as an associated title and in the item rename rule of a line that has one. The request holds the name that the line shows: the printed one, or the user's own from an item rename rule. A line whose rule has a category isn't asked about |
| Item of a new or a saved transaction, line of a receipt, category of a receipt | At the end of the grid | When the user opens the grid. An item starts with the category of the whole, so there is no gap to fill. A line that was asked about already isn't asked about again |

It doesn't step in when a category is already set: duplicates, templates, refunds, fees, recurring payments, and the page
of a saved transaction, where only the items ask. Transfers, balance corrections and loans have no title to judge. A CSV
import takes the category from its file, and a thousand rows are too many to ask about. Rows that Cashcaval adds by
itself, with "Add directly" or from a notification's button, never take a suggestion: nobody would see it. When the
category isn't known, Cashcaval asks, as today.

### 5.3 When it asks

- **The title is finished** when the user leaves the title step, leaves the title field, or opens the grid. Never at a
  letter, and never on a pause while typing.
- **The title says something:** at least 3 letters, and not only a name in People.
- **The amount comes first when it can.** Turning the feature on changes the steps title, category, amount to title,
  amount, category, for a user who has exactly these three in this order. Turning it off changes them back, unless the
  user moved them. While the amount's step is still to come, the request waits for it.
- **Once for each title,** and once more when the amount becomes known afterwards, while the header is still empty. The
  page keeps the answer. The same title in the list of sent requests, with the same categories, gives the old answer
  again.
- **It ends** when the user changes the title, picks a category or closes the page, and after 5 seconds. The connection
  is closed, and a late answer is dropped.
- **It never retries.** A refused request is over. The other AI features wait and try again (ai-providers §5.3); here
  the user would be done before that.
- **Save never waits,** and neither does a step.
- **A pick is final.** An answer never replaces a category that the user picked. While a grid is open, an answer only
  goes to its place in the grid. When the grid closes without a pick, the header takes it.
- **A suggestion never saves by itself.** Steps that end with saving stop at the form when the category is only
  suggested.
- **The button that saves waits.** A suggestion turns the bottom button from Select Category into Add Transaction. For
  0.6 seconds after that, a tap on it does nothing, because it was meant for Select Category.

| What happens | Result |
|---|---|
| "New tyres", 640, Select Category; the grid opens; the answer comes after 0.4 s | At the end of the grid |
| The form: "New tyres"; the answer is 50 % sure; then the user enters 640 | A second request, with the amount |
| The same, but the user picks House after 0.2 s | House. The request is cancelled |
| The user closes the grid without a pick | The form opens with the suggestion in its header |
| "New tyres", then the user goes back and types "New trousers" | The first request is cancelled or its suggestion goes. A new one is sent |
| "FreshMart", which the user entered before | Groceries, without a ring. Nothing is sent |
| The user saves within 0.3 s with a category of their own | Saved. The request is cancelled |
| The user taps Select Category at the moment when the suggestion arrives | Nothing. The form stays, and the next tap on Add Transaction saves |
| The user switches the grid to Income while Car › Service is suggested | The suggestion goes, and is back with Expense |

### 5.4 The question

One choice question, with the categories as the choices. The decision model answers with one of them and a probability
for each.

- **The choices** are the names of the categories that aren't archived, without Balance Correction, as "Car › Service".
  A main category is a choice too. When the direction is known, only categories of that direction are listed. One more
  choice says that the title doesn't tell, or that no category fits.
- **The new title** as the user typed it. The bank's text is never sent when Cashcaval shows a shorter name for it.
- **The amount, rounded to one digit** ("about 600 RON"), when it is known.
- **Up to 13 past titles, each with its category.** They show how the user means their categories:
  - 3 with the amounts nearest to the new one, in the same currency. These amounts go out too, rounded to one digit.
    Twice as much counts as far as half as much. They find a rent that is paid under a name, and tell a coffee at a
    petrol station from a tank of fuel.
  - 5 with similar words. A word that few titles have counts more than a common one, and five equal first letters count
    as a similar word.
  - The titles of the last 5 transactions, without what is planned for a later day. They show a trip or a renovation
    that is going on.
- **Left out of the past titles:** a title with a name of People in it, or of somebody that the bank rows show as a
  person; transfers and loans; a category that isn't a choice.
- **Numbers of 5 digits or more** are replaced in all titles, as in the reconciliation (external-accounts §7.8).
- **More than 200 choices:** only the main categories are listed. A choice question takes 255 at most.

With "New tyres" of 640 RON, the request is:

```
A person keeps track of their own spending and income. They named the categories themselves, and use each one in their
own way.

Which category does this person put the transaction "New tyres" of about 600 RON in?
Past transactions with the nearest amounts: "Rent" of about 700 RON in House; "Oil change" of about 500 RON in Car › Service;
"Winter coat" of about 400 RON in Clothes.
Past transactions with similar words: "Tyre shop" in Car › Service.
The last transactions before it: "FreshMart" in Groceries; "Harbor Fuel" in Car › Fuel; "Cat litter" in Biscuit; …

  c000  Groceries
  c001  Going Out
  c002  Car
  c003  Car › Fuel
  c004  Car › Service
  …
  other  The title doesn't say what it was for, or no category fits
```

The database finds the past titles, so the UI's thread doesn't read them all.

**Several rows or lines** share a request with a question for each, up to 10. Gemini refuses nearly equal requests that
arrive together. A model that takes only yes/no questions gets as many titles in a request as make about 100 questions.

**Models that only answer yes or no.** OpenRouter's free default, Span, takes no choice questions. It gets one question
for each category, "Does this person put … in the category …?", and the most likely yes counts. The list of tested
models (ai-providers §5.6) says which form a model takes. For an untested one, Cashcaval sends the choice first, and
yes/no questions from then on when the provider refuses it for that.

### 5.5 How sure it must be

| Certainty | Add page, form | Grid and rule |
|---|---|---|
| 70 % and more | Takes the place in the header | Offered |
| 30 to 70 % | Nothing | Offered |
| Below 30 %, or "other" | Nothing | Nothing |

The header needs more, because the user may save without a second look. In the grid a suggestion is one more thing to
tap, and between 30 and 50 % it is right about as often as above (§6). For Span the limits are 80 and 60 %, because it
is more often wrong. The certainty isn't shown while adding, only in CS-09.

### 5.6 The look

- **A ring** around the category's icon, in the colours of the rainbow, with a soft glow, and a small ✦ on the icon's
  corner. The tile of CS-03 has the same. The chip of CS-08 has the ring as its outline.
- **It turns** twice in about two seconds when it appears, and then stands still. It turns again only for another
  suggestion.
- **Cheap on a slow phone:** one painter for the ring in a layer of its own, with a gradient that turns. The glow is
  three wide, faint lines. No blur, no mask and no picture. Only the ring paints again while it turns, and nothing does
  once it stands still. On the slow test phone, with 9,287 transactions, the ring turned with about 55 frames a second.
  A frame took 3 ms on the UI's thread and 17 ms to draw, against 15.5 ms for a frame of the same sheet without it.
- **Less motion:** when the system asks for it (`MediaQuery.disableAnimations`), or with the app's battery saver or
  without its animations, the ring stands still from the start.
- **Without colours:** the ✦ alone says that it is a suggestion.
- **Screen readers** say "Suggested by AI: Car, Service". The grid announces the suggestion when it arrives, without
  moving the focus. In the form it isn't announced until the user reaches it.

### 5.7 Consent

The switch opens CS-02. It says:

> **Category Suggestions**
>
> While you add or edit a transaction, review a receipt or edit a rename rule, Cashcaval asks Gemini which of your
> categories fits. **It does this by itself, without asking each time.**
>
> **Sent Each Time**
> The title, and the amount, rounded
> The names of your categories
> Up to 13 past titles with their categories: similar ones, the last ones, and some with a similar amount, rounded
>
> **Never Sent**
> Dates, notes, accounts, balances and exact amounts
> Past titles with a name from People
>
> The amount will then be asked for before the category.
>
> With a free-tier key, Google may use what you send to improve its products, and Google's human reviewers may read it.
>
> [See an Example] [Not Now] [Agree and Turn On]

- **For OpenRouter,** the last paragraph is its privacy line (ai-providers §5.4).
- **Consent is per provider,** as for the other uses. It is for the provider of the decision model. When the user picks
  a decision model of the other provider, nothing is sent until they agree again. The switch then says "Agree to use
  OpenRouter", and a tap opens CS-02 for it.
- **Withdrawing** it in the AI settings turns the switch off, and turning the switch off withdraws it.
- **"Hide Names and Numbers"** of the reconciliation has no switch here. Hiding is always on, for what the app can
  recognise. A name that the user types as a title and that isn't in People goes out, and CS-02 doesn't promise
  otherwise.
- **The first sentence names every place of §5.2.** A new place that asks needs its name there and in the texts of §7.
  For bank rows and links, it is adding a transaction.
- **"Ask AI" sheets** aren't shown. CS-02, its example and CS-09 take their place.

### 5.8 The list of sent requests

CS-09 is written before the request goes out, so a request without an answer is in it too. An entry holds the whole
request, the title as it was sent, the answer with its certainty, or that none came, and the category that the user
saved instead. The list shows no amounts; Prompt Preview shows the request with the rounded ones. Entries go after 30
days, past 200, with Clear List, and when the data of the app is deleted.

### 5.9 Errors and limits

Nothing is shown while adding a transaction, whatever goes wrong. The AI settings list every error (ai-providers AP-16),
and a card under the switch on CS-01 shows a pause.

| What happened | What Cashcaval does | The card |
|---|---|---|
| Offline | Nothing. No request arrived, so none was used up, and the next title is asked about again | — |
| HTTP 5xx, a busy model | Pauses for 2 minutes. When the next request is refused too, for 10, and then for 30 each time | "Paused until 14:35", "Gemini is busy or down." |
| No answer in 5 s, an answer it can't read | Nothing. The next title is asked about again | — |
| Three of these in a row | Pauses for 10 minutes | "Three errors in a row." |
| The limit per minute | Pauses for a minute | "Gemini's limit per minute is used up." |
| The limit per day, the provider's or the one below | Pauses until the next day | "Paused until tomorrow 10:00", "Today's requests are used up." |
| A refused key, no credit, a model that is gone or that needs training allowed | Pauses until the user changes that or taps Resume | "Paused", "Gemini refused your key." |

- **Resume ends any pause.** The next title is asked about at once. The refusals before it no longer count, so another one
  pauses for 2 minutes. After a used-up day, the requests count from zero.
- **Another key, another decision model, or training allowed** ends the pause that waited for it. Opening the AI settings
  ends none, so that the card shows what goes on.
- **A pause holds after a restart of the app,** until its time is over.

**A busy model gets few titles**, because Gemini counts every refused request against the quota (ai-providers §5.3), and
Cashcaval's own limit per day below counts it too. The next refusal pauses for 2 minutes again after an answer, after
Resume, or when it comes more than an hour after the last pause. A longer `Retry-After` wins.

| Refused at | Pauses until |
|---|---|
| 12:00 | 12:02 |
| 12:05 | 12:15 |
| 12:15 | 12:45 |
| 12:50 | 13:20 |
| 13:30, after an answer at 13:25 | 13:32 |

**The other AI features come first.** Suggestions stop at a part of what the provider allows, so that a receipt scan or
a reconciliation always goes through:

| Provider | Allows | Suggestions take at most |
|---|---|---|
| Gemini, free key | 50,000 tokens a minute, 10,000 requests a day for the decision model alone | 10 requests a minute, 300 a day |
| OpenRouter, a free model | 50 requests a day for all free models together | 20 requests a day |
| OpenRouter, a paid model | What the credit pays for: about $0.0001 a request | 10 requests a minute, 300 a day |

### 5.10 Learning

There is nothing new to learn with. A saved transaction teaches Cashcaval its title, as today: the associated title gets
the category, unless the user turned that off, and the transaction counts among the past titles. So the second "New
tyres" needs no request (§5.1), and a corrected suggestion isn't made again. The model itself learns nothing.

### 5.11 Who sees what

| The user has | Switch | Suggestions |
|---|---|---|
| No key | Greyed out, "Off until you add a key." | None |
| A Gemini key | Off until they agree | From Gemini Decision 2 |
| Only an OpenRouter key, without credit | Off until they agree | From Span, which needs no training allowed. Fewer and less sure |
| Only a server of their own with a text model (AP4) | Greyed out, "Needs a decision model" | None. A text model never steps in |

Nobody is asked to turn it on while they add a transaction. The changelog card and the AI settings tell about it.

## 6. Measurements

Taken on 2026-12-29 with `gemini-decision-2`, in two rounds.

**Invented titles.** Five users in Romanian and English, with 9 to 43 categories, and 206 titles. The names of the
categories alone gave 132 of 134 right in categories with telling names and 47 of 54 in categories such as "Karma" or
"Max", a dog. This is much better than real use, so the content of the request comes from the second round. What the
first round still shows: the amount, rounded to one digit, changes answers that depend on it; 18 titles that say nothing
("transfer", "stuff") got no sure answer; Span got 43 of the 54 right with yes/no questions, and 2 of its answers were
wrong at 80 %; `perplexity/pplx-decider-flash-v1.3:free` got 32.

**A real history,** used with its owner's consent and only as totals here: a year, about 1,750 transactions, 63
categories and subcategories. Each title was asked about at the moment it was first entered, with only what was entered
before it. Right means the category and the subcategory that the user picked. Titles that were used before give the
user's later choice in about 95 % of the cases, and 23 to 60 new titles come up in a month.

| Sent with the title, its rounded amount and the names of the categories | Right, of 107 | Sure (80 %): shown | Of these wrong |
|---|---|---|---|
| Without a model: the category of the most similar title | 29 | — | — |
| Nothing else | 57 | 20 | 6 |
| The 3 most used titles of each category | 55 | 20 | 4 |
| The same, and the 3 nearest amounts | 59 | 29 | 6 |
| Similar titles | 56 | 30 | 6 |
| Similar titles and the last 5 transactions | 62 | 32 | 4 |
| Similar titles and the 3 nearest amounts | 66 | 32 | 5 |
| **Similar titles, the 3 nearest amounts and the last 5 transactions** | **73** | **32** | **4** |
| For each category, its most used title, the one with the nearest amount and the most similar one, with their amounts | 70 | 30 | 5 |
| The same, and the last 5 transactions | 70 | 32 | 3 |
| The same, and the 13 titles of the bold row | 74 | 34 | 4 |

- **The amounts and the last transactions each help,** and together they help most. The most used titles of a category
  don't.
- **Titles for every category** cost about 1,900 tokens instead of 930, send up to 189 past titles instead of 13, and
  gain nothing that 107 titles could show.
- **Checked once on titles that played no part in the choice,** the 104 before those: 76 right, 37 sure, of which 4
  wrong.
- **Both periods together, by limit:**

| Certainty at least | Shown, of 211 | Right |
|---|---|---|
| 30 % | 200 | 74 % |
| 50 % | 158 | 75 % |
| 70 % | 110 | 82 % |
| 80 % | 69 | 88 % |
| 90 % | 22 | 100 % |

- **What stays wrong** is mostly a matter of habit that no title tells, such as a category or one of its own
  subcategories.

**Cost:** about 930 tokens a title with 63 categories. An answer took about 0.4 s for one title on a computer, 0.7 s at
most.

**What this doesn't show.** One user's history says little about another's. Span and the other models weren't asked with
this content.

## 7. Texts that change

The promise that AI runs only on request is made in many places. All of them change in the pull request that adds the
feature:

| Where | Now | Then |
|---|---|---|
| Privacy policy, In short | "run only when you turn them on or ask for them" | Stays. It is still right |
| Privacy policy, "AI: Gemini and OpenRouter" | "run only when you ask. Before a request Cashcaval shows what it will send" | "run only when you ask, with one exception that you turn on yourself: Category Suggestions" and a paragraph of its own: when it sends, what, what never, that nothing shows each request before it goes, and where the list is |
| FAQ, "What gets sent" | "Nothing, until you ask for it." | "Nothing, until you ask for it or turn on Category Suggestions." and what that sends |
| FAQ, "Add an AI key" | "All four start off." | Five features |
| FAQ, receipts | "Cashcaval does it only when you ask" | Stays. It is about receipts |
| Store description | "The app shows you what it will send before the first request of each kind." | Stays. CS-02 does. "except Category Suggestions, which …" isn't needed |
| AI settings, `ai-settings-intro` | "Cashcaval sends requests only when you ask, with your own API key." | "Cashcaval sends requests with your own API key, when you ask or for features that say so." |
| [README.md](README.md), UI quality bar and Decisions | "Every Gemini request goes through an 'Ask AI' sheet", "only on request, never in the background" | With this feature as the exception, and never in the background stays |
| [external-accounts.md](external-accounts.md) §7.8, §11.1, §11.2, §13 question 9 | "Cashcaval never calls Gemini in the background or on its own" | The same, with a link here; a row in the table of §11.1 |
| [ai-providers.md](ai-providers.md) §5.3, §5.8 | "The rule that nothing runs without the user's tap stays"; four features | The exception; five features |
| [composite-transactions.md](composite-transactions.md), [merchant-rename-rules.md](merchant-rename-rules.md) §6 | "Gemini, which Cashcaval calls only when the user asks, plays no part in them" | A rule's editor can offer a suggested category |
| [../architecture.md](../architecture.md), comments in `aiClient.dart` and `geminiClient.dart` | "used only on request", "each call comes from a button the user pressed" | With the exception |

New texts in the app, in English and Romanian: the switch and its states, CS-02, CS-09, the screen reader's sentence,
and a changelog card.

## 8. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| A wrong suggestion is saved unseen | A wrong category in budgets | 70 % for the header, where 20 of 110 were wrong; the ring and ✦ stay until Save; nothing is saved by itself with a suggestion (§5.3) |
| Users forget that it is on | Titles go out that they wouldn't send | CS-02 says it in bold; the ring reminds at each suggestion; CS-09 |
| A title names a person or something private | It reaches Google or OpenRouter | Titles that are only a name in People aren't sent; the user's choice is in CS-02. A title typed by the user can't be checked further |
| A title holds an instruction to the model | A wrong suggestion at worst | The model can only answer with one of the user's categories |
| It eats the quota | A receipt scan fails | §5.9 |
| A default model disappears | No suggestions, silently | The line under the switch; the tested models |
| The ring costs frames on slow phones | The form stutters | It turns for two seconds only (§5.6) |

## 9. Decisions

1. **What is sent:** the names of the categories, the rounded amount, and up to 13 past titles with their categories:
   similar ones, the last ones, and those with the nearest amounts (§5.4). On a real history this gave 73 of 107 right,
   against 57 with the names alone.
2. **The steps of the add page** become title, amount, category with the feature, because the amount helps (§6). One tap
   takes the suggestion in the grid. Skipping the category step when the model is sure would take as many taps, and the
   steps would change from one transaction to the next. "Save After the Last Step" is off by default, with and without
   the feature. A user who has the app already keeps their setting.
3. **The suggestion stands at the end of the grid,** in the place of the "+", which moves on by one. The sheet opens
   high enough to show it (CS-03, CS-10).
4. **Only the changelog and the AI settings tell users about it.** The other AI features show a button that explains
   them until the user decides. Here that would be an extra line in the sheet that every user opens daily.

## 10. Out of scope

- **Suggesting a new category**, or a title. A decision model writes nothing.
- **Going over past transactions** to find wrong categories.
- **Rows that are added without a look**, and a CSV import (§5.2).
- **A better search among known titles**, such as finding "FreshMart" in "FRESHMART 0432 LISBON". It would save some
  requests, and is a change of its own for everyone, without AI.
- **Showing the certainty** while adding.

## 11. Parts

One pull request, because no part is useful alone. Its tests:

- the request for each case of §5.4, and that Prompt Preview and CS-09 show all of it; what is left out: names, long
  numbers, exact amounts, archived categories;
- the table of §5.3 on fake time, with a fake client; that a pick and a save never wait and never change;
- that nothing is sent without consent, for the other provider, while paused, for a known title, or by rows that are
  added without a look;
- the table of §5.9, and the limits over a day;
- choice and yes/no questions for both providers;
- the layouts of CS-01 to CS-09, light and dark, at text scale 1.0 and 1.5 on 360 dp; that nothing in the grid moves
  when the suggestion arrives; the ring at rest with less motion; the sentence for screen readers.
