# Gemini prompts

The page that lets a user edit the system prompt of each kind of Gemini request. Status: built. It has no
mockups: its screens are a settings row, a list of settings rows and a text editor built from the app's
own page, settings-row and popup widgets.

- Gemini background: the Ask AI sheet and Prompt Preview are in the composite plan's receipt scan
  (screens 12 and 13) and the external-accounts plan (§7.8, §11.2).
- Storage background: [../storage-format.md](../storage-format.md) §3 (settings JSON), §4 (backups)
  and §5.3 (sync).

---

## 1. User stories

1. A user finds that Gemini reads their supermarket's receipts badly, for example by splitting a
   product's name from its amount. The user opens AI settings › Prompts, opens Receipt Scan, adds
   a sentence about that receipt layout and saves. The next scan sends the changed prompt.
2. A user who changed a prompt wants Cashcaval's own prompt back, for example after an update that
   improved it. Reset to Built-in deletes the user's prompt after asking, and the next request sends
   the built-in prompt again.
3. A user restores a backup on a new phone, or signs in to sync on a second device. The changed
   prompts come along with the other settings.

## 2. Which requests have a prompt

Every request to a text model has one system prompt (`AiRequest.instructions`). The page lists each kind
of request that Cashcaval sends, in the order of `builtInAiPrompts`:

| Kind (`AiPurpose`) | Name on the page | Built-in prompt |
|---|---|---|
| `receipt` | Receipt Scan | `receiptInstructions` |
| `statementTemplate` | Statement Template | `statementTemplateInstructions` |
| `scanTemplate` | Scan template | `scanTemplateInstructions` |

A kind joins `builtInAiPrompts` in `struct/ai/aiPrompts.dart` when its feature starts
sending requests. The page then lists it with no further change. Each entry carries the built-in text,
a name and a one-sentence description (translation keys).

Reconciliation (`reconcileRows`) has no prompt on the page. It is a conversation, whose prompt, functions and checks depend
on each other ([external-accounts.md](external-accounts.md) §7.8). A prompt that a user saved for reconciliation in an
earlier version is ignored.

The receipt scan can add a message of its own after the first answer, when the lines don't add up to the total
([composite-transactions.md](composite-transactions.md), "The sum check"). That message isn't on the page. The system
prompt, built-in or the user's, goes along unchanged.

Only the system prompt is editable. The data parts (today's date, category names, sample rows), the
attachments, the response schema and the temperature stay Cashcaval's. The model is a choice of its own
(§3.1). The schema still constrains the answer, and Cashcaval still validates every answer before it uses
it, so a prompt that confuses Gemini yields an error or a poor read, never data in the wrong shape.

## 3. Screens

**GP-1 AI settings › Prompts.** A row under Model, with an edit-note icon and a chevron. Its
description is "What Cashcaval tells the model for each kind of request", or "Your own: Receipt Scan"
when the user changed one or more prompts.

**GP-2 Prompts page.** An intro: each request sends the model a system prompt, the instructions that say
what to read and how to answer; editing one changes how the model answers; the prompts are backed up
and synced with the other settings. Then one settings row per kind of request: its name, its
description, and on a second line "Built-in prompt" or "Your own prompt". A row opens GP-3.

**GP-3 Prompt editor.** The page title is the kind's name.

- A line with the description and which prompt requests send: "Requests send Cashcaval's built-in
  prompt." or "Requests send your own prompt."
- A multi-line field with the prompt that requests send now. It has a fixed height of about 14
  lines and scrolls inside, so the note and Reset stay close below even for a long prompt. The field
  turns off autocorrect and sentence capitals, since prompts hold field names and quoted values.
- A note: Cashcaval reads the answer by the field names the prompt mentions, so keep them; an
  empty prompt sends the built-in one.
- **Reset to Built-in**, a button. Enabled when the user has a prompt of their own or the field
  differs from the built-in prompt. It asks first (GP-4).
- **Save**, the bottom button. Enabled when saving would change the prompt that requests send. Save
  stores the prompt and closes the page.
- Leaving with an unsaved change asks "Discard Changes?", as the app's other editors do.

**GP-4 Reset popup.** "Reset this prompt?" with "Your own prompt is deleted, and requests send
Cashcaval's built-in prompt again." Buttons Cancel and Reset. Reset deletes the stored prompt, fills
the field with the built-in prompt and stays on the page.

**Ask AI sheet (composite screen 12).** The instructions row reads "Cashcaval's instructions" with
the feature's summary while the built-in prompt applies. With the user's own prompt it reads "Your
instructions" with the prompt's length, because the summary describes the built-in prompt. Prompt
Preview (screen 13) shows the text that is sent, whichever it is.

### 3.1 The model

This section is about Gemini's models. A model can also come from OpenRouter, and which one answers when is in
[ai-providers.md](ai-providers.md) §5.1. The prompts are the same for every provider.

The Model row of AI settings holds the default model, `gemini-flash-lite-latest` until the user
picks another. The Model row of the Ask AI sheet starts from it and picks a model for that request
only. The pick holds while the sheet comes back after an error, for a rescan, and for the second try of
a template. For a statement, the second try keeps it after Back too. It never changes the default, so
trying a stronger model on one hard receipt doesn't move every later request to it. With the sheet
turned off, requests use the default.

Both rows open the same model sheet:

- Before a list is loaded it offers `gemini-flash-lite-latest` and `gemini-flash-latest`, with "Load
  Models for This Key". The list then stays on the device (`geminiModelList`,
  [storage-format.md](../storage-format.md) §1), with the date it was loaded and Refresh. A refresh that
  fails keeps the list. Another key drops it.
- The order: `gemini-flash-lite-latest`, then `gemini-<number>` from the highest number down, then
  every other model. Models with the same number, and the others, go by ID. Gemini's model list has
  no release dates and no documented order.
- The model in use has a tick. When the list lacks it, it comes first.
- "Other model ID" takes any ID.

**The decision model.** It answers yes/no questions, which no text model does, and judges the unmatched rows that fit
by their numbers ([external-accounts.md](external-accounts.md) §7.8). The Decision Model row under Model holds it,
`gemini-decision-2` until the user picks another, and opens the model sheet, which then lists only decision models.
The Ask AI sheet has the same row with the number of questions, and picks a model for that request only. Before a list
is loaded, the sheet offers `gemini-decision-2` and `gemini-decision-1`, also when the kept list has none because an
earlier version loaded it.

The defaults are ordinary settings, `geminiModel` and `geminiDecisionModel`, but they go with the key, which
never leaves the device. A restore and the first sync after signing in therefore keep a model that was picked on this
device, and bring one only to a device where none was picked.

## 4. Storage

One setting, `geminiPrompts`: a map from the kind's name to the user's prompt, `{"receipt": "…"}`.
The default is `{}`.

- A missing kind, or a blank value, means the built-in prompt.
- Saving trims the text. An empty text, or one equal to the built-in prompt apart from the whitespace
  at its ends, removes the kind from the map. Reset removes it too. So the map holds only real
  changes, and a later update to a built-in prompt reaches every user who didn't change it.
- It is an ordinary setting, not a device setting: it goes into backups with the settings JSON, a
  restore brings it back, and sync carries it on a device's first sync after sign-in. A prompt holds no
  secret. Export to Cashew leaves it in the settings row, where Cashew ignores it.

Lookup, in `struct/ai/aiPrompts.dart`:

- `aiPrompt(purpose)` returns the user's prompt when there is one, otherwise the built-in
  prompt. Every request builder takes its `instructions` from it.
- `setAiPrompt(purpose, text)` and `resetAiPrompt(purpose)` write the setting.
- `isAiPromptCustom(purpose)` tells the page and the Ask AI sheet which prompt applies.

## 5. Code and tests

- `struct/ai/aiPrompts.dart`: the built-in prompts and the lookup.
- `pages/aiPromptsPage.dart`: GP-2, GP-3 and GP-4. GP-1 is a row of `pages/aiSettingsPage.dart`.
- `widgets/askAiSheet.dart`: the instructions row and the Model row of the Ask AI sheet.
- `struct/ai/aiModels.dart`: the order of the models and the list kept on the device. The model
  sheet is `AiModelSheet` in `pages/aiSettingsPage.dart`.
- Tests: `test/ai_prompts_test.dart`; the model in `test/ai_ui_test.dart`.

## 6. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| A changed prompt drops a field name or asks for another shape | Gemini answers in a shape Cashcaval can't read, or reads worse | The response schema stays Cashcaval's; answers are validated as before; the note on GP-3 asks to keep the field names; Reset to Built-in is one tap away |
| A user keeps an old changed prompt after Cashcaval improves the built-in one | The improvement doesn't reach them | Only real changes are stored; the Prompts page shows which prompts are the user's own; Reset brings the new built-in prompt |
| A prompt from a restored backup or another device surprises the user | Requests send a prompt the user doesn't remember writing | The Ask AI sheet names it "Your instructions", and Prompt Preview shows it in full |

## 7. Decisions

- **One page for all prompts.** Each kind of request lists its prompt on GP-2, so later features add
  an entry rather than a page of their own.
- **Prompts sync and are backed up.** They describe how the user wants Gemini to read their data, not
  this device, unlike consent, which stays per device.
- **Only the system prompt is editable.** The schema and the data parts stay as they are, so every
  answer still goes through the same validation.
- **A model picked on the Ask AI sheet is for that request.** AI settings hold the default.
