# AI providers

Lets a user answer Cashcaval's AI requests with models from Gemini, from OpenRouter, or from the user's own
server with Ollama or vLLM. Status: Gemini and OpenRouter are built (AP1 to AP3 of §10). Ollama and vLLM (AP4)
are designed and not built.

- Mockups: [mockups/ai-providers.html](mockups/ai-providers.html). Screens are cited as **AP-nn**, parts as
  APn.
- What the requests are and how their answers are used: [external-accounts.md](external-accounts.md) §7.8
  and §11.2, the receipt scan in [composite-transactions.md](composite-transactions.md), and
  [gemini-prompts.md](gemini-prompts.md).
- Storage background: [../storage-format.md](../storage-format.md) §1 (secrets), §3 (settings JSON), §4
  (backups) and §5.3 (sync).

---

## 1. Goal

Every AI request goes to Gemini today, with the user's own Gemini key. A user who has no Google account,
whose free Gemini quota is used up, or who prefers another company's model can't scan a receipt or ask for a
template.

OpenRouter is one service in front of several hundred models from many companies, with one key and one
request format. It has text models that read images and follow a JSON schema, decision models, and free
models of both kinds. It alone covers most of what users could ask for. A user who has
an OpenAI or Claude key can add it to their OpenRouter account, and OpenRouter then uses it for those
models. Cashcaval needs nothing for that.

Ollama and vLLM are open-source programs that run models on one's own computer. Ollama is the most used, and vLLM
is made for servers with strong graphics cards. With either, a user's receipts and statement rows go to a
machine at home and to no company.

A user can link any of these, and pick each model from any that is linked. Gemini stays the default where
its key is saved, so a user who changes nothing sees the same models as before.

## 2. User stories

1. A user without a Google account adds an OpenRouter key and scans receipts with it.
2. A user with both keys scans a hard receipt. Gemini misreads it, so on the Ask AI sheet the user picks an
   OpenRouter model for that one request.
3. A user's OpenRouter model is busy. Cashcaval tries again by itself, says so, and lets the user cancel.
4. A user reads on the sheet that the request goes to OpenRouter and on to the company that runs the model,
   and agrees to that separately from Gemini.
5. A user doesn't want their receipts used for training. Models whose provider may train on them don't get
   any, unless the user allows it.
6. A user with only an OpenRouter key and no credit reads in the AI settings, before the first scan, that the
   free text model needs their permission to train on the data, and what the other choice is.
7. A user links both providers, reads receipts with Gemini and compares unmatched rows with an OpenRouter
   model.
8. A user runs Qwen on a computer in the garage. They type its address in Cashcaval, pick the model, and scan
   receipts at home without an account anywhere.
9. A user runs vLLM, which serves one model per server. They add two servers, one with Qwen for receipts and one
   with a decision model.
10. A user restores a backup on a phone that has only a Gemini key. Requests go to Gemini, although the
    backup names an OpenRouter model.

## 3. Screens

**AP-01 AI settings.** The Gemini page of Settings becomes "AI". **Providers** has a row for Gemini and one
for OpenRouter, with the masked key or "Not set", one for each server the user added, with its address, and
"Add Ollama or vLLM Server". All of them can be linked at once. **Models** has the rows Text Model, Decision
Model and Prompts. Each of the two models can come from any linked provider, whatever the other one is.
Between them, **Features** has a switch for each thing that AI does (§5.8), and below the switches the rows Sent Requests
and Errors (AP-16). Receipt Scan and Consent follow as today.

**AP-02 OpenRouter page.** Opened from its row on AP-01. Gemini's row opens the same page for Gemini,
without the switch.

- The key with Replace, Test Key and Clear, as on today's Gemini page.
- Test Key also shows what OpenRouter reports about the key: the free requests used today and the money
  spent. Cashcaval asks OpenRouter for this only when the user taps Test Key.
- "Allow Training on Your Data", a switch, off by default (§5.4). Turning it on asks first (AP-12).

**AP-03 Key sheet.** The sheet that takes the Gemini key today, with the provider's name and a link to the
page that makes a key.

**AP-04 Model sheet.** One sheet lists the models of every linked provider, under the provider's name. For
OpenRouter it starts with the models tested with Cashcaval (§5.6). Each row has the model's name, its ID, and
"Free" or its price at the end. A model that needs training allowed says "May train on your data". The Ask AI
sheet opens the same sheet for one request ([gemini-prompts.md](gemini-prompts.md) §3.1).

**AP-05 All OpenRouter models.** "All OpenRouter Models" on AP-04 loads OpenRouter's list and shows it with a
search field. It holds only models that can answer: for text, those that read images and follow a JSON
schema and call functions; for decisions, those of the decision list. Batch variants, which answer later, and routers
that pick a model themselves at an unknown price are left out. On
2026-12-26 that left 247 text and 57 decision models. "Other model ID" takes any ID.

**AP-06 Ask AI sheet.** The Model row names the model and its provider, and the privacy line is the provider's (§5.4).
When a decision model answers questions first, a Decision Model row below it does the same with the number of
questions, and a tap picks another one for this request. The first request of a kind to a provider asks for consent,
so a user who agreed to send receipts to Gemini is asked again for OpenRouter.

**AP-07 Busy.** While the sheet waits for the next try, it says that the model is busy and counts down: "Trying again in
1:48 · try 4 of 4", and "48 s" once less than a minute is left.
Cancel works as during a request.

**AP-08 A request that failed.** The sheet is back as it was, with the error in a card and one button at
most (§5.5).

**AP-09 Consent.** The Consent section of AP-01 lists each kind of use with its provider, and Withdraw.

**AP-10 AI settings with only an OpenRouter key.** The default text model is then the free Particle-1, which
doesn't answer while training is denied. A card under Models says so from the moment the key is saved: "Text
requests don't work yet", why, and the two ways out, Allow Training and Pick Model. The Text Model row says
"Off until you allow training". The card goes when either is done. The Decision Model works at once.

**AP-11 Ask AI sheet with a blocked model.** The same is said on the sheet, before anything is sent: a card with
Allow Training, the Model row to pick another one, and Send greyed out. The privacy line comes back once the
model can answer.

**AP-12 Allow training.** A popup that asks before the switch goes on, from AP-02, AP-10 and AP-11: "Allow
training on your data?" with "Companies that run OpenRouter models may keep what you send, such as receipts and
statement rows, and train on it. This applies to all your OpenRouter requests." Buttons Cancel and Allow.

**AP-13 Server page.** Opened from a server's row on AP-01, with "Ollama" or "vLLM" as its title. It shows the
address, the version, and the models with what each can do: "Text and images", "Decisions" or "Text only".
Refresh loads them again. Change Address opens AP-14, and Remove forgets the address and the key.

**AP-14 Connect to a server.** A sheet with the address and an optional key. Connect asks for Android's
permission first when it is needed (§5.7), and then finds out by itself whether Ollama or vLLM answers. An error
stays on the sheet. A line below says that the server must accept connections from other devices, with links to
the pages of Ollama and vLLM on it.

**AP-15 Ask AI sheet with a server.** As AP-06, with the server's address in the privacy line.

**AP-16 Errors.** The requests of all AI features that failed on this device, newest first, by day: what went wrong in a
word or two, the use, the HTTP status, the number of tries, the model, and the provider's own message. The menu has Clear
List. Its row on AP-01 names the last error, such as "Gemini · Busy · Today 14:05", or says "None". There is no mockup.

The wording changes with these screens. Titles, buttons and messages say "AI" where any provider can answer,
and name the provider where only one can: "OpenRouter didn't answer."

## 4. Data model

No table changes and no migration. The stored names keep "gemini", because released versions, backups and
synced devices use them.

| What | Where | Value |
|---|---|---|
| OpenRouter key | Secure storage, `openRouter.apiKey` | As the Gemini key: never in the settings JSON, the database, backups, exports, sync or the log |
| Text and decision model | Settings `geminiModel`, `geminiDecisionModel` | A Gemini ID as today, or `openrouter:` and an OpenRouter ID, such as `openrouter:particle-ai/particle-1`, or `server:`, the server's ID and the model's name, such as `server:k3f9:qwen3.5:9b` |
| Consent | Setting `geminiConsent` (this device only) | Today's keys (`receipt`) are for Gemini. The others start with the provider: `openrouter.receipt`, `server.k3f9.receipt` |
| Sheets turned off | Setting `geminiSheetSkipped` (this device only) | The same names as in `geminiConsent` |
| Training allowed | Setting `openRouterAllowTraining` (this device only) | `false` by default. Joins `restoreKeepsDeviceKeys` and `deviceSettingsKeys` |
| Features | Setting `aiFeatures` (this device only) | `{}` by default, else `{"reconcile": true}` for each switch that the user moved. Joins `restoreKeepsDeviceKeys` and `deviceSettingsKeys`, because the keys stay on the device too |
| OpenRouter's model list | SharedPreferences `openRouterModelList` | As `geminiModelList`: kept until the key changes, never in backups or sync |
| The user's servers | Setting `aiServers` (this device only) | `[]` by default, else `{"id": "k3f9", "kind": "ollama", "address": "http://192.168.1.20:11434"}` per server. Joins `restoreKeepsDeviceKeys` and `deviceSettingsKeys`, because a home address means nothing on a device elsewhere |
| A server's optional key | Secure storage, `aiServer.<id>.apiKey` | As the other keys. Goes with its server |
| The servers' model lists | SharedPreferences `aiServerModels` | By server. Kept until its address changes |

- **Prompts** stay in `geminiPrompts` and apply to every provider.
- **An older version** that meets an `openrouter:` or `server:` model in a restored or synced setting asks
  Gemini for it. Gemini answers that it has no such model, and the sheet offers to pick another. Nothing is
  lost.
- **Export to Cashew** is unchanged. Cashew ignores these settings.

## 5. Rules

### 5.1 Which model answers

A provider is linked when this device has its key, or for a server its address. A picked model answers when its
provider is linked. Otherwise the default of the first linked provider answers, Gemini before OpenRouter. The
saved pick stays, so it applies again once its provider is linked. A server has no default, because Cashcaval
can't know which of its models is good at what: with only servers linked, the model rows say "Not picked" until
the user picks.

| Linked on the device | Saved text model | Model that answers |
|---|---|---|
| Gemini | none | `gemini-flash-lite-latest` |
| OpenRouter | none | `particle-ai/particle-1:free`, once training is allowed (§5.4) |
| Gemini and OpenRouter | none | `gemini-flash-lite-latest` |
| Gemini and OpenRouter | `openrouter:particle-ai/particle-1` | Particle-1, through OpenRouter |
| Gemini | `openrouter:particle-ai/particle-1` | `gemini-flash-lite-latest` |
| Gemini and a server | `server:k3f9:qwen3.8` | Qwen 3.8, on the user's server |
| A server | none | None. The sheet offers Pick Model |
| None | any | None. The sheet offers to open the AI settings |

The decision model follows the same rule by itself, with `gemini-decision-2` and `respan/span-01-lite:free` as
the defaults. So the text model can come from one provider and the decision model from the other.

Unmatched rows are compared by both ([external-accounts.md](external-accounts.md) §7.8): the decision model judges the rows
that fit by their numbers, and the text model holds a conversation about the rest, with either provider. For that, the
decision model always is of the text model's provider, so that the data goes to one provider. A picked one of another
provider gives way to the default. The Decision Model row of the Ask AI sheet therefore offers only the models of that
provider. OpenRouter's list therefore holds only models that also call functions (`tools` and `tool_choice`).

Cashcaval never moves a request to another provider by itself. When one fails, the user picks another model.

### 5.2 Requests

The request object stays the only source of what is sent and what Prompt Preview shows. Each provider has a
client that turns it into an HTTP body and reads the answer.

The rest of this section is about OpenRouter; the user's own servers are in §5.7.

**Text** goes to `POST https://openrouter.ai/api/v1/chat/completions`:

- The instructions are the `system` message. The data parts and then the attachments are the parts of one
  `user` message. An image is an `image_url` part with a `data:` URL.
- `response_format` is `json_schema` with `strict: true`, and `provider.require_parameters` is `true`, so
  OpenRouter uses only providers that take the schema.
- `temperature` goes along only when the kept model list says that the model takes it. With
  `require_parameters`, a parameter that a model lacks would refuse the request.
- A PDF is a `file` part, with the `file-parser` plugin set to `native`. A model that can't read a PDF then
  fails. Without the setting, OpenRouter would give the file to another company to read, Mistral, for a fee.
- No limit on the answer's length is sent. Some models think first, and a limit can use up the answer.

**Follow-ups** (`AiRequest.followUps`) are for a second look at an answer, as in the receipt scan's sum check. Each one
adds the answer as an `assistant` message and Cashcaval's message as a `user` message. Gemini gets the same as turns of
`model` and `user`. The schema stays.

**Conversations** use the same address. The functions are `tools`, with their parameters in standard JSON Schema where
what is optional stays optional. `tool_choice` is `auto`, or names the one function that the model has to call. Each turn
of the model goes back as it came, with its `tool_calls` and `reasoning_details`, followed by one `tool` message for each
call. A turn may take 8 minutes, because the free text model needed almost four for one.

**Decisions** go to `POST https://openrouter.ai/api/v1/decisions`. The instructions are `state` (Gemini:
`input`), and a question's `criteria` are `true` and `false` (Gemini: `true_description` and
`false_description`). The answers have the shape that Cashcaval already reads: `answers.<id>.noul`.

**The schema.** Response schemas are written in Gemini's form. For OpenRouter they become standard JSON
Schema: types in lower case, `nullable` as a second type `null` (and `null` among the values of an `enum`),
every property in `required`, `additionalProperties: false`, and no `propertyOrdering`. `maxItems` becomes a
sentence in the list's description, because some providers refuse it in a strict schema. For example:

```
{"type": "OBJECT",
 "properties": {"total": {"type": "NUMBER", "nullable": true},
                "unit": {"type": "STRING", "enum": ["kg", "l"], "nullable": true}}}

{"type": "object",
 "properties": {"total": {"type": ["number", "null"]},
                "unit": {"type": ["string", "null"], "enum": ["kg", "l", null]}},
 "required": ["total", "unit"], "additionalProperties": false}
```

How strictly a model follows the schema varies by provider, so `validateAgainstSchema` checks every answer
against the original schema, as today.

**A free charge.** Some models return free shipping as a fee of 0. The receipt scan drops a line of kind
`fee` whose amount is 0, whichever model read it.

### 5.3 Trying again

Cashcaval repeats a request that a busy model refused before any answer. How often depends on the provider, because a
refusal costs something at one and nothing at the other:

- **Gemini counts every refused request against the quota**, as its [billing page](https://ai.google.dev/gemini-api/docs/billing)
  says of all 4xx and 5xx errors. The free key has 500 text requests a day, so Cashcaval tries a few times only and spreads
  the tries over a longer time.
- **OpenRouter counts only answered requests** (§6). Its free text model refuses most tries, so more of them cost
  nothing and help.

| | Gemini | OpenRouter |
|---|---|---|
| Waits before the next try | 10, 30 and 90 s | 4, 8, 16, 30 and 30 s |
| Tries at most | 4, the last about 2 minutes after the first | 6, the last about 90 seconds after the first |
| The next request of the same tap | Goes on where the waits stopped | Starts over |

- **Which:** from OpenRouter, HTTP 429 of a busy provider or of its own limit per minute, 502, 503, 504 and 529. From Gemini, 503,
  which it sends when its servers are overloaded. From a server of the user's, 503, which Ollama sends when its
  queue is full. Never a used-up quota, a refused key, missing credit, a timeout or a lost connection. After the
  last two, the provider may have answered and charged for it.
- **When:** each wait is up to 20 % more or less. A longer `Retry-After` wins. When it asks for more than 2 minutes,
  Cashcaval doesn't wait and shows the error. A server of the user's has no quota and gets OpenRouter's waits.
- **How long an answer may take:** a model on OpenRouter has three minutes to answer each try. The free text model can
  need almost two for a long receipt, and a request that is given up can still count for the day. Gemini has two
  minutes. Cancel works at any time, also during a wait.
- **What:** the same request, byte for byte. The user's tap on Send covers its repeats, and always sends at once.
- **Conversations** (§5.2) send several requests for one tap. When Gemini refused one of them, a refusal of the next one
  leads to the next longer wait, not to the shortest one again. The longest wait stays, with one more try. An answer at
  the first try brings the shortest wait back. Each model counts for itself, so a busy decision model doesn't slow the
  text model down.
- **The second look at a receipt** ([composite-transactions.md](composite-transactions.md), "The sum check") has 30
  seconds, so its waits may take 15 of them at most. That is one more try at Gemini, or none when the scan itself was
  refused, and two at OpenRouter. When these are refused too, the first answer stands and the review opens at once.

| Tries | Waits | Result |
|---|---|---|
| Gemini: 503, answer | 10 s | The answer |
| Gemini: four times 503 | 10, 30, 90 s | "Gemini didn't answer. Try again later." |
| Gemini, a conversation: 503, 503, answer; 503, answer | 10, 30 s; 90 s | The answer |
| The same, but the second request is refused twice | 10, 30 s; 90 s | The error. Send goes on where the conversation stopped |
| OpenRouter: 429, 429, 429, 429, answer | 4, 8, 16, 30 s | The answer, after about a minute of waiting |
| OpenRouter: six times 429 | 4, 8, 16, 30, 30 s | "Particle-1 is busy." with Pick Model |
| OpenRouter: 429, then 401 | 4 s | "OpenRouter refused the key.", at once |

The most requests that one tap can send, when the model refuses as often as it can:

| Feature | Gemini | OpenRouter |
|---|---|---|
| A receipt | 4, and 2 for the second look | 6, and 3 for the second look |
| A statement format or a scan template | 4. Asking again after a failed check takes another tap | 6 |
| Unmatched rows: up to 6 turns of the text model, and 2 requests to the decision model | 16 and 6 | 36 and 12 |
| Test Key, and loading the list of models | 1 | 1 |

A category suggestion sends one request for a title and never repeats it ([ai-categories.md](ai-categories.md) §5.9).

This replaces the rule of the receipt scan that a failed request is not repeated
([composite-transactions.md](composite-transactions.md)). The rule that nothing runs without the user's tap
stays, except for the category suggestions, which never try again ([ai-categories.md](ai-categories.md) §5.3).

### 5.4 Privacy and consent

A request to OpenRouter reaches two companies: OpenRouter, and the one that runs the model. What Cashcaval
sends is the same as for Gemini, with the same masking, hidden names and leak check.

- **Consent is per kind of use and provider.** Agreeing to Gemini says nothing about OpenRouter.
- **Training is off by default.** Every request carries `provider.data_collection: "deny"`, and OpenRouter
  then leaves out providers that store what they get or may train on it. With the switch on AP-02 on, the
  field is left out. OpenRouter calls its knowledge of these policies "not a definitive source", so
  Cashcaval's wording promises no more than that.
- **The switch decides which free models work.** With training denied, `respan/span-01-lite:free` answers,
  and OpenRouter refuses `particle-ai/particle-1:free` ("Free model training").
- **A user with only an OpenRouter key therefore starts with a text model that doesn't work.** The app must
  say so before the user finds out from an error. The list of tested models (§5.6) marks a model that needs
  training allowed. While such a model is the one that would answer and the switch is off, AP-10 and AP-11 show
  their card, and no request is sent. For a model that isn't on the list, OpenRouter's refusal is the first
  sign, and the error says the same.
- **The OpenRouter account has the same choice**, in its privacy settings, once for free and once for paid
  models. Cashcaval can only be stricter than the account: with the switch on, a model whose provider trains
  still doesn't answer when the account denies training. The error then links to the account's privacy
  settings instead.
- **The privacy line** on AP-06:
  - Training off: "OpenRouter passes this to a company that runs the model, and leaves out those it knows to
    train on it."
  - Training on: "OpenRouter passes this to a company that runs the model, which may keep it and train on it."
- The key goes in the `Authorization` header, never in a URL. Cashcaval doesn't send OpenRouter's optional
  headers that name the app.

### 5.5 Errors

"Seen" means that OpenRouter gave this answer on 2026-12-26. The others are from its documentation, and AP2
confirms them where it can.

| OpenRouter's answer | Message | Button |
|---|---|---|
| 401 "User not found." (seen) | "OpenRouter refused the key." | Open AI Settings |
| 402 | "The OpenRouter account has no credit left." | Pick Model |
| 402 "… in balance for files" (seen) | "OpenRouter takes PDF files only from accounts with credit. Use a photo or a screenshot." | — |
| 403 for the key's own limit or a filter, and any other 4xx | "OpenRouter refused the request: …", with its message | — |
| 404, `failed_routing_step` "Filter by Data Policy" (seen) | "This model's provider may train on what you send, and your settings don't allow that." | OpenRouter Settings |
| The same, with the switch on AP-02 already on | "This model's provider may train on what you send, and your OpenRouter account doesn't allow that." | Open OpenRouter, at `openrouter.ai/settings/privacy` |
| 404, `failed_routing_step` "Filter by Image Support" (seen) | "This model doesn't read images." | Pick Model |
| 400 "… is not a valid model ID" (seen) | "OpenRouter doesn't offer the model {}." | Pick Model |
| 429 of the provider (seen), after the last try | "{model} is busy." | Pick Model |
| 429 of the free requests per minute, after the last try | "OpenRouter's limit per minute is used up. Wait a minute, then send again." | — |
| 429 of the free requests per day (seen) | "Today's free OpenRouter requests are used up. Try again after 02:00." | Pick Model |
| 502, 503, 504, 529 (seen), after the last try | "OpenRouter didn't answer. Try again later." | Pick Model |
| 408, or no answer in time (seen) | "{model} took too long to answer. Try again later." | Pick Model |
| 200 with an `error`, an empty answer, or one that breaks the schema | "The answer couldn't be read, so Cashcaval didn't use it." | — |
| A refusal, in a text answer or as a decision of type `refusal` | "The model declined to answer." | — |

Send stays below the card in each case, and sends the request again.

The kinds of 429 must be told apart, because a used-up day is not worth a retry. A limit of OpenRouter's own has an
`X-RateLimit-Reset` header with the time it ends, which a web page may read too: within a minute it is the limit
per minute, and the next try waits for it; later it is the one per day. A busy provider has no such header. When a
refusal of a free model has none, `GET /api/v1/key` tells: at the limit per day, its
`free_model_daily_requests` has none left.

Gemini's 429 names the limits in its `QuotaFailure` details, such as
`GenerateRequestsPerDayPerProjectPerModel-FreeTier`, or the period in its message. An error for a used-up day says when
the next one starts: at midnight in California for Gemini, taken as 08:00 UTC all year, and at midnight UTC for
OpenRouter.

**The list of errors** (AP-16) has every request that ended with an error, from all features. Some fail without a word
where they were made: a category suggestion, the decision model in front of a conversation, for which the text model steps
in, and the second look at a receipt. A request that is answered after some tries isn't in it, and neither is one that the
user cancelled or that needed a key first. The list keeps the last 100 errors for 30 days, in the app-private file
`aiErrors.json`, or in the browser's local storage. It holds the provider's message, up to 300 characters, but not the
request or its answer. Sync, backups, exports and Android's own backup leave it out.

### 5.6 Tested models

Cashcaval names the models it was tested with, so a user doesn't have to choose among hundreds. The list is in
the code, one entry per model with its kind, its certainty limit and whether it needs training allowed:

| Model | Kind | Tested for | Certainty limit |
|---|---|---|---|
| `google/gemini-3.5-flash-lite` | Text | All uses, through Gemini directly | — |
| `particle-ai/particle-1:free`, the default; needs training allowed | Text | Receipts, statement and scan templates, unmatched rows | — |
| `particle-ai/particle-1` | Text | The same, with the free variant | — |
| `respan/span-01-lite:free`, the default | Decision | Yes/no questions about unmatched rows | 50 % |
| `google/gemini-decision-2` | Decision | The same, through Gemini directly | 50 % |

- The certainty limit is how sure a decision model must be for a yes. An untested one gets 50 % too. AP-05 marks the tested models. An untested one can be less sure of itself than the
  tested ones, and then it suggests less. The category suggestions have limits of their own
  ([ai-categories.md](ai-categories.md) §5.5).
- Span takes no questions with a choice of answers, only yes/no questions. The list says so.
- The list says nothing about uses that a model wasn't tested for. The user's confirmation and the local checks are
  the same for every model.
- A model that OpenRouter no longer lists leaves the sheet once the list is loaded. A pick of it fails with
  "doesn't offer the model" and Pick Model.

### 5.7 The user's own servers: Ollama and vLLM

Taken from the documentation of both in December 2026. Cashcaval hasn't been run against either yet; AP4 does that
first.

| | Ollama | vLLM |
|---|---|---|
| Models per server | Many, loaded when asked | One. Text and decisions need a server each |
| Usual port | 11434 | 8000 |
| Recognised by | `GET /api/version` | `GET /v1/models`, whose models are `owned_by` "vllm" |
| Text | `POST /api/chat`, its own format | `POST /v1/chat/completions`, the format of §5.2 without `provider` |
| Decisions | `POST /v1/systemone`, from version 0.35 | `POST /v1/systemone`, for the models it supports |
| Size of the context | Cashcaval sets it per request | Set by the owner with `--max-model-len`; the model list tells it |
| What a model can do | Listed by `POST /api/show` | Not listed |
| Lets other devices in with | `OLLAMA_HOST=0.0.0.0` | `--host 0.0.0.0` |
| Lets the web build in with | `OLLAMA_ORIGINS` | `--allowed-origins` |
| Key | None, unless a proxy asks for one | `--api-key`, optional |

Decisions are the same request on both, with the body that OpenRouter gets (§5.2), without `provider`. The answers
have the same shape.

**Several servers.** A user adds as many as they like, and each has its own row, address, key, models and consent.
Two of one kind are told apart by their address.

**The address.** The user types it as `192.168.1.20`, `garage.local:8000` or a full URL. Without a scheme it is
`http`. Without a port Cashcaval tries 11434 and then 8000. Plain `http` is accepted for private addresses and local
names. For any other address Cashcaval asks first, because receipts would cross the internet unencrypted.

**What a model can do.**

- Ollama lists it, so the Text Model sheet offers the models that read images and the Decision Model sheet the
  decision models. Models that only run in Ollama's cloud have a `remote_host`, and Cashcaval leaves them out: they
  would send the data to Ollama, and they don't follow a schema.
- For vLLM, Cashcaval sends one fixed yes/no question to `/v1/systemone` when the user taps Connect or Refresh. It
  holds nothing of the user's. An answer makes the model a decision model, an error a text model. Whether a text
  model reads images shows only with the first receipt: "This model doesn't read images."

**The context.** A short receipt takes about 3,000 tokens and a statement several times that. When the context is
too small, the end or the start of the request is lost, or the server refuses it.

- Ollama uses 4,096 tokens by default on a graphics card with less than 24 GB. Cashcaval sends `options.num_ctx`
  with 16,384. Ollama's OpenAI format can't carry this, so text goes to its own format: the schema in `format`, the
  images in the message's `images`, and `stream: false`.
- For vLLM, AP-13 warns when the model list gives less than 16,384: "Long statements may not fit."
- An answer that was cut off for its length is not used: "The model ran out of room for this request."

**Time.** A home computer may first have to load the model, so a request to a server may take ten minutes instead
of two. The sheet counts the seconds and can be cancelled, as always.

**Android.** Apps for Android 17 need the `ACCESS_LOCAL_NETWORK` permission to reach a home network, and
without it a connection only times out. Cashcaval declares it and asks on AP-14, when the user taps Connect and
the address is local. A user who refuses sees "Cashcaval needs access to your local network to reach this
server." with Open Settings. AP4 checks on a release build that Android lets the app use plain `http`, and
whether an address of a VPN needs the permission.

**The web build.** Chrome asks the user before a page may reach the local network, and then allows plain `http` to a
private address. AP4 checks other browsers. Where a browser refuses, AP-14 says so.

**Consent and privacy.** Consent is asked per kind of use and server, and is dropped when the server's address
changes. The privacy line is "This goes to your Ollama server at 192.168.1.20.", or "your vLLM server". The masking,
hidden names and leak check stay as they are.

| The server's answer | Message | Button |
|---|---|---|
| No connection | "Couldn't reach Ollama at 192.168.1.20." | Server Settings |
| 404 | "Ollama doesn't have the model {}." | Pick Model |
| 401 or 403 | "The server refused the key." | Server Settings |
| 503, after the last try | "Ollama is busy." | — |
| Any other 4xx or 5xx | "Ollama refused the request: …", with its message | — |

With vLLM, the messages say "vLLM".

**Tested models.** None yet. AP4 runs the measurements of §6 on both servers, with a Qwen model that reads
images and with an open decision model such as `pplx-decider-flash`, and adds what does well to the list of
§5.6. Until then every model on a server is untested.

### 5.8 Features

A user picks what AI does in Cashcaval. Each feature has a switch in the AI settings, and all of them are off at first:

| Feature | Setting | Its buttons |
|---|---|---|
| Receipt Scanning | `receiptScan` | Scan Receipt on the add and edit pages, in the "+" sheet, on the sheet "Enter Title", on attachments, and for shared photos and PDFs |
| Bank Statement Scanning | `statementScan` | "Ask AI" for a PDF statement that nothing reads, and "Ask AI for a New Format" |
| Bank App Scanning | `appScan` | "Ask AI for a template" on the scan preview |
| Balance Reconciliation | `reconcile` | "Ask AI" in the review queue, on a bank row and in the balance check, and the card with the suggestions |
| Category Suggestions | `categorySuggestions` | None. It runs by itself, and its switch asks for consent ([ai-categories.md](ai-categories.md)) |

- **Not decided yet:** the buttons are there, so that a user finds out what AI can do. A tap opens a dialog that says what
  the feature does and that it is off, with "Open AI Settings" and "Don't show again". When the user comes back from the
  settings with the feature on, the button goes on with what it was tapped for.
- **Off**, by its switch or by "Don't show again": its buttons are gone, and texts don't offer AI. Suggestions, formats and
  templates from before stay, and the formats and templates keep reading.
- **On:** the button works. The Ask AI sheet, the consent and the privacy line are the same as ever.
- **Without a key** on the device, every feature is off, whatever its switch says. The switches are greyed out until a key
  is added, and then show what the user had picked. The dialog says that a key is needed.

The Scan Receipt sheet says "Scans with AI" above the camera and the gallery, before the user picks a photo.

## 6. Measurements

Taken on 2026-12-26 on invented data, at night in Europe, with a free OpenRouter account.

**Reconciliation:** four invented accounts with 84 cases, the same requests for each model, right answers at
a limit of 50 %.

| Model | Names shown | Names hidden |
|---|---|---|
| `respan/span-01-lite:free` | 83 | 78 |
| Gemini Decision 2 | 80 | 77 |
| `perplexity/pplx-decider-flash-v1.3:free` | 72 | 75 |

At a limit of 70 %, Span falls to 74 and 74, and Gemini has 81 and 77.

**Receipts:** 12 invented photos and screenshots, with the app's prompt and schema.

| | Particle-1, free | Gemini Flash-Lite |
|---|---|---|
| Right date | 12 | 11 |
| Right sum | 12 | 11 |
| Median time, with retries | 40 s (8 to 75 s, nine receipts) | 2.4 s |
| Tokens per receipt | 1,900 in, 1,150 out | 2,400 in, 330 out |

**Templates:** 11 invented cases, seven statements and four app screens, with digits masked, through the app's own
sessions and checks. "Next month" is a later statement or scan of the same layout, read with the same template.

| | Particle-1, free | Gemini Flash-Lite |
|---|---|---|
| Reads everything right | 10 | 11 |
| Next month right | 10 | 11 |
| Time per case | 16 to 147 s | 1 to 7 s |

Particle's miss was a US statement whose dates all fall in the first twelve days. It took them as day first, and the
statement's totals can't show that. One request was still refused after six tries.

**Prices** on OpenRouter on that day come to about $0.0007 a receipt for the paid Particle-1, $0.0015 for
Gemini 3.5 Flash Lite, and less than $0.001 to reconcile an account with Gemini Decision 2. A free account has
50 free requests a day for all models together. Only answered requests counted. On 2026-12-30, after two answers and two
refusals of a busy provider, `free_model_daily_requests` had gone up by two.

**Refusals.** Of 26 tries for nine receipts, OpenRouter's free text model refused 17, and every receipt was read by the
fifth try. If each try is refused just as likely, 8 of 100 requests end without an answer after six tries, and 18 after
four. Gemini's text model refused 25 of 86 requests in one session of development and 15 of 163 in another. A try soon
after a refusal was refused no more often than one two minutes later. At the higher rate, fewer than 1 of 100 requests end without an
answer after four tries, so the two tries less change little there. When every try is refused, they save a third of the
requests.

## 7. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| A free model disappears or changes its terms | OpenRouter's defaults are free models, so requests of users with only that key fail until an update brings another default | The errors offer Pick Model; the paid variant of Particle-1 and Google's models are on the tested list |
| A user allows training only to get the free model working, without thinking about it | Receipts and statement rows are used for training | AP-12 says what is kept and names the data; AP-10 offers Pick Model beside Allow Training; the switch can be turned off again |
| OpenRouter chooses the company that runs a model | The user doesn't know in advance who gets the data | The privacy line says so, and training is denied by default |
| A model follows the schema badly | A wrong or unreadable answer | The same checks as for Gemini: schema, totals, self-check, and the user's confirmation |
| A slow model | A scan takes a minute or more | The sheet counts the seconds and can be cancelled; the sheet can pick a faster model |
| A lost OpenRouter key spends the user's credit | Money | Secure storage; AP-03 suggests a key with a credit limit, which OpenRouter supports |
| A home server without a password | Anyone on the same network can use it, and `http` can be read there | AP-14 takes a key for a server behind a proxy; plain `http` to an address outside the home asks first |
| A small model reads a receipt badly | Wrong lines or a wrong total | The same checks as for the others; the sheet can pick another model for one request |
| The web build keeps the key in the browser | Code that runs on the page's origin could read it | Encrypted browser storage, as for the Gemini key; the same advice about a limit |

## 8. Out of scope

- **Direct support for OpenAI, Claude or another provider.** OpenRouter reaches their models. OpenAI would be
  the easier one to add: its chat format is the one of §5.2, but its decision format differs. Claude needs a
  client of its own and has no decision model on OpenRouter.
- **Signing in to OpenRouter** instead of pasting a key. OpenRouter offers it (OAuth with PKCE), and it can
  come later without changing anything here.
- **Other servers for one's own computer**, such as llama.cpp and LM Studio. One that answers `GET /v1/models`
  without being vLLM is used as vLLM is and shown as "Server". It may work, but Cashcaval isn't tested with it.
- **Ollama's cloud models.**
- **Moving a failed request to another provider automatically.** It would send data to a company the user
  didn't pick.

## 9. Decisions

1. **The defaults for a user who has only an OpenRouter key.** **Decided:** the free models,
   `particle-ai/particle-1:free` and `respan/span-01-lite:free`. A key without credit is enough to use them.
   The text model needs training allowed and is slow (§6), and the app says the first clearly before any
   request (AP-10, AP-11). Google's paid models through OpenRouter were the other choice.
2. **Training.** **Decided:** denied by default, although the default free text model then doesn't answer. The
   data is about the user's money, so allowing training is a step the user takes knowingly.
3. **Providers side by side.** **Decided:** all can be linked at once, and each model is picked from any of them.
   There is no switch between providers.
4. **"AI" as the name in the app.** **Decided:** "AI" for the settings page and "Ask AI" for the sheet, in
   Romanian "AI" and "Întreabă AI".
5. **A server of the user's own.** **Decided:** Ollama and vLLM, each under its own name in the app. A user can add
   several servers, because one vLLM server has one model.

6. **What AI does.** **Decided:** a switch per feature, all of them off until the user turns them on. The buttons show
   from the start and explain themselves, because a hidden feature would never be found.

## 10. Parts

| Part | What | Ready to release because |
|---|---|---|
| AP1 | Neutral names in the code: `struct/gemini/` becomes `struct/ai/`, `GeminiRequest` becomes `AiRequest`, and so on. Stored names stay | Nothing changes for the user |
| AP2 | The client interface, the OpenRouter client, the schema conversion, the error kinds and the retries (§5.2, §5.3, §5.5), with AP-07 for Gemini | Only the retries show, and they help Gemini too |
| AP3 | Tests of statement and scan templates with Particle-1, then the settings, model sheet, consent and wording (AP-01 to AP-06, AP-08 to AP-12, §5.1, §5.4, §5.6) | The feature is complete. This part updates the other documents and adds the changelog card |
| AP4 | Measurements with a real Ollama and a real vLLM server, then their clients, the servers' addresses, the permission and AP-13 to AP-15 (§5.7) | It adds providers and changes nothing for the other two |

Tests that each part needs:

- **AP2:** the body of each kind of request for each provider, and that Prompt Preview shows all of it; the
  schema conversion of every response schema in the app; every row of §5.5; the table of §5.3 on fake time;
  that Cancel during a wait sends nothing more.
- **AP3:** the table of §5.1, and a text and a decision model from different providers; that a blocked
  model sends nothing, and that AP-10 and AP-11 show and clear their card; consent per provider, with
  today's stored consent still valid for Gemini only; restore and first sync with an `openrouter:` model on
  a device without its key; the layouts at 360 dp and text scale 1.3.
- **AP4:** the forms of the address, with and without scheme and port; that each kind of server is recognised; that
  cloud models are left out; the body of both kinds of request for both servers, with `num_ctx` for Ollama; every
  row of the error table in §5.7; that a changed address drops the consent; two servers side by side; AP-14 with the
  permission refused; restore on a device without the servers.

## 11. Code and tests

| Part | Files | Tests |
|---|---|---|
| Clients, errors, retries, schema | `struct/ai/aiClient.dart`, `aiProvider.dart`, `aiProviders.dart`, `aiRetry.dart`, `aiErrorLog.dart`, `geminiClient.dart`, `openRouterClient.dart`, `jsonSchema.dart` | `test/gemini_client_test.dart`, `test/openrouter_client_test.dart`, `test/ai_retry_test.dart`, `test/ai_error_log_test.dart` |
| Which model answers, keys, consent, training | `struct/ai/aiSettings.dart`, `aiTestedModels.dart`, `aiModels.dart`, `openRouterModels.dart` | `test/ai_providers_test.dart`, `test/ai_ui_test.dart` |
| AP-01, AP-03, AP-04, AP-09, AP-10 | `pages/aiSettingsPage.dart` | `test/ai_providers_test.dart`, `test/ai_ui_test.dart` |
| AP-02, AP-12 | `pages/aiProviderPage.dart` | `test/ai_providers_test.dart` |
| AP-05 | `pages/openRouterModelsPage.dart` | `test/ai_providers_test.dart` |
| AP-06 to AP-08, AP-11 | `widgets/askAiSheet.dart` | `test/ai_providers_test.dart`, `test/ai_ui_test.dart` |
