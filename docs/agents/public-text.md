# Text for the site, stores and guides

This guide is for the text people read about Cashcaval: the home page, the FAQ, guides, store
descriptions, presentations, posts and changelog cards. Labels and messages on the app's screens have
their own rules in [AGENTS.md §2](../../AGENTS.md#text-in-the-app). The documents in `docs/` keep their
neutral third person, but the lists of habits and words to avoid are worth a look there too.

The text should sound like someone who uses the app explaining it to a person who asked. Most of the rules
are Wikipedia's [Signs of AI writing](https://en.wikipedia.org/wiki/Wikipedia:Signs_of_AI_writing) turned
around: that page lists the habits that give chatbot text away, and this one says what to write instead.

## Writing it

1. Get the facts first. Open the screen, go through the steps, and note the names, numbers and limits. Text
   turns vague when the writer had nothing to say, and no amount of rewording fixes that.
2. Think of the question the reader has, such as "Can it read my bank's statements?" Answer it the way you
   would in a message to a friend: the answer first, then whatever they need to know about it.
3. Cut. The first and last sentences of a draft are often the ones that say nothing.
4. Read it out loud. If you wouldn't say a sentence to someone's face, rewrite it.
5. Go through the habits below. When a sentence has one, rewrite the whole sentence. Swapping "crucial" for
   "essential" leaves it as empty as it was.

## Sounding like a person

- Talk to the reader as "you", and use contractions: "you don't need an account", "it's free".
  Call the app "Cashcaval" or "the app". The site has no "we" and no "our team".
- Say "is" and "has". "There's a web version" beats anything that "serves as" or "offers" one.
- Pick the everyday word: use, help, start, about, buy, let. Leave utilize, facilitate, commence, regarding,
  purchase and enable to contracts. (A purchase in the app is still a purchase.)
- Be specific. "Backups are kept daily for a week, weekly for 8 weeks and monthly for a year" tells the
  reader something, and "reliable backups" doesn't.
- Let sentences vary. Some are short. Others run on a bit, because they carry a condition or a reason, and
  that's how people talk. A page of clipped eight-word sentences sounds as artificial as a page of long
  ones. Colons, parentheses, questions and a sentence that starts with "But" or "So" are all fine.
- Commit when something is certain ("this is the only way to do it") and say "usually" or "probably" when it
  isn't.
- Mention the catch where the reader will run into it. The bank connection works only on Android and needs
  an Enable Banking application of your own, so say that next to the feature, before they install the app
  for it.
- Keep calling a thing by the same name, the one on the screen. An account doesn't become a "wallet" or a
  "money hub" in the next sentence for the sake of variety.

Sounding human doesn't mean pretending. Don't invent anecdotes, users, reviews or numbers, and don't add
slang or typos for effect.

## Habits to avoid

| Habit | Instead of | Write |
|---|---|---|
| Telling the reader how important it is | Budgeting plays a crucial role in your financial journey. | You can set a budget for any period or category. |
| An "-ing" ending that explains the benefit | Totals convert at each transaction's own rate, ensuring accurate insights. | Totals convert at the rate of each transaction's date, so past months keep their values. |
| "Not just X, but Y", "X rather than Y", "No X. No Y. Just Z." | Cashcaval isn't just a budget app, it's a complete picture of your finances. | Cashcaval tracks your spending, budgets, savings goals and loans. |
| Three adjectives, or three of anything, for the rhythm | Simple, powerful and intuitive. | Nothing, or the one thing that makes it simple. |
| Advertising words | Seamlessly import statements with our robust import engine. | Import your bank's statements as CSV, Excel or PDF files. |
| Dressing up "is" and "has" | The app boasts a web version that serves as a companion to your phone. | There's a web version too, and it syncs with your phone through your Google Drive. |
| Vague links between things | Features associated with bank connectivity. | On Android, the app can fetch transactions from your bank. |
| Unnamed authorities | Experts agree that tracking expenses helps. | Name the source and link it, or leave the claim out. |
| Announcing the text | Here's everything you need to know about backups. Let's dive in! | Your backups are in your own Google Drive. |
| Padding before a fact | It's important to note that updates keep your data. | Updates keep your data. |
| A hopeful ending | Despite these limitations, Cashcaval continues to evolve. | State the limitation and stop. |
| Summing up | Overall, Cashcaval gives you the tools you need. | Stop after the last fact. |

Three items are fine when there really are three. "CSV, Excel or PDF" is a list of what works. The same goes
for "not": use it when readers do believe the wrong thing, such as that signing in is required.

These words nearly always sit in a sentence that says nothing: additionally (to open a sentence), align with,
boast, comprehensive, crucial, delve, effortless, elevate, empower, enhance, ensure, foster, game-changer,
highlight (as a verb), insights, journey, landscape, leverage, meticulous, pivotal, powerful, robust, seamless,
showcase, streamline, testament, underscore, unlock, vibrant. A literal meaning is fine: a highlighted row is
highlighted. So is one of them that really is the best word, because people use these words too. Several on
one page mean the page needs rewriting.

## Formatting

- Write paragraphs. Use a list for steps and for things a reader looks up, and a table when they compare.
- Skip the list where every item is a bold label, a colon and a sentence that repeats the label.
- Headings use sentence case: "Moving from Cashew". A heading needs text of its own under it, more than one
  sentence of it, before the next one.
- Keep bold for the rare warning that a reader mustn't miss.
- No emoji in headings or as bullets.
- Go easy on em dashes. A comma, a colon, parentheses or a new sentence nearly always reads better. Use
  straight quotes and apostrophes.

## Kinds of text

The rules above hold for all of these. This is what each kind adds.

### Home page and store descriptions

The first sentence says what the app is and where it runs. After it come the reasons someone would pick it,
each with a detail they can check. Google Play allows 80 characters for the short description and 4,000 for
the full one, and you don't have to fill either. Don't stack up search keywords. "The best" and "the only"
need to be facts.

### FAQ

The heading is the question in the reader's own words, and the first sentence answers it: "Yes, at
cashcaval.cvjd.me/app." Conditions and steps come after. Leave out questions nobody would ask, such as "Why
is Cashcaval so easy to use?"

### Guides

Open with what the reader will have at the end and what they need before they start. Write the steps while
doing them in the current version, with the names exactly as they are on the screen, and say what appears
after a step when it isn't obvious. Put a warning before the step it's about.

### Presentations

A slide holds a few words or a screenshot. The sentences go in the speaker notes, written the way they'll be
said. Screenshots show only test data ([AGENTS.md §6](../../AGENTS.md#6-screenshot-sets)).

### Changelog cards

Say what the user can do now, in one line. Titles are capitalized like the ones already there: "Receipts
with Items". How cards are added is in [AGENTS.md §2](../../AGENTS.md#changelog).

### Privacy policy and terms

Write these just as plainly, but exactness comes first. Never drop an "only when" or a condition to make a
sentence flow, and don't change what a sentence promises while fixing its tone.

### Romanian

Write it from the meaning, the way someone would say it in Romanian, and address the reader as "tu", as the
app does. A sentence that follows the English word for word gives itself away.

## An example

A store description that could be about any budget app:

> Take control of your financial journey with Cashcaval, a powerful and intuitive budgeting solution.
> Seamlessly track expenses, manage budgets and gain valuable insights, all while keeping your data secure.
> Cashcaval isn't just an expense tracker — it's your trusted companion on the road to financial freedom.

The same space, used to tell the reader something:

> Cashcaval is a budget and expense tracker for Android and the web. You can type in what you spend, or
> import your bank's statements and let the app match them against what you've already entered. It's free,
> it has no ads, and you don't need an account: your data stays on your device, and in your own Google Drive
> if you sign in to back it up.

## Before it goes out

- Could a sentence be about any other app? Make it specific or delete it.
- Would you say it out loud to someone?
- Is every fact true in the current version, including the names of buttons and pages?
- Does the text stop once it has said everything?
