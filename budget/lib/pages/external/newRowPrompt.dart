import 'dart:async';

import 'package:budget/functions.dart';
import 'package:budget/pages/addTransactionPage.dart'
    show MainAndSubcategory, selectCategorySequence;
import 'package:budget/pages/external/addFromExternal.dart';
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalTransactionsPage.dart' show externalTransactionName;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/reviewActions.dart';
import 'package:budget/pages/external/reviewQueuePage.dart';
import 'package:budget/struct/ai/categoryQuestion.dart';
import 'package:budget/struct/ai/categorySuggester.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/newRowAsks.dart';
import 'package:budget/struct/external/notificationRuntime.dart' show newRowAsks;
import 'package:budget/struct/external/reviewQueue.dart' show ReviewSegment;
import 'package:budget/struct/external/reviewStore.dart';
import 'package:budget/pages/sharedFiles/sharedFilesFlow.dart' show sharedFilesInbox;
import 'package:budget/struct/initializeBiometrics.dart' show appIsLocked;
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/navigationFramework.dart' show navigatorKey;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/pickWithSuggestion.dart';
import 'package:budget/widgets/tableEntry.dart';
import 'package:budget/widgets/util/onAppResume.dart' show appLifecycleState;
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The sheet that asks about a new bank row when the app opens (EA-47): the category picker with the
// payment above it, as Cashew asks for the category of a transaction it was told to add. Picking a
// category adds the payment, Edit opens the add page on it, and closing the sheet leaves the row
// in the review queue. A payment that Cashcaval has a candidate for shows the suggestion of the review
// queue first, so the user doesn't add it twice. When many rows wait, one popup offers the review
// queue instead of a sheet for each. newRowAsks.dart says which rows it asks about.

enum NewRowAnswer { added, editing, linked, skipped, unanswered }

String _askSubtitle(BuildContext context, NewRowAsk ask, int position, int count) => [
  "external-ask-title".tr(args: [shadowAccountName(context, ask.account, listen: false)]),
  if (count > 1) "external-ask-position".tr(args: [position.toString(), count.toString()]),
].join(" · ");

// What the user did in the sheet of one row: the button they tapped, or the category they picked.
// Both are empty when they closed the sheet.
class NewRowChoice {
  const NewRowChoice({required this.tapped, required this.category});
  final NewRowAnswer? tapped;
  final MainAndSubcategory category;
}

// What the category suggestions ask about a bank row.
CategoryAsk categoryAskOfRow(NewRowAsk ask) => CategoryAsk(
  title: ask.draft.title,
  amount: ask.draft.payment?.originalAmount ?? ask.draft.amount,
  currency: ask.draft.payment?.originalCurrency ?? ask.account.currency,
  income: ask.draft.amount > 0,
);

// Opens the sheet for one row and returns what the user chose. `position` and `count` number the
// rows that wait. The review queue opens it too, for the rows without a known category that the
// user adds together (EA-25), and gives each its `suggester`.
Future<NewRowChoice> openNewRowSheet(
  BuildContext context,
  NewRowAsk ask, {
  int position = 1,
  int count = 1,
  CategorySuggester? suggester,
}) async {
  NewRowAnswer? tapped;
  Future<MainAndSubcategory> pick(CategorySuggester? suggester) => selectCategorySequence(
    context,
    suggester: suggester,
    selectedCategory: ask.category,
    setSelectedCategory: (_) {},
    selectedSubCategory: ask.subCategory,
    setSelectedSubCategory: (_) {},
    selectedIncomeInitial: ask.draft.amount > 0,
    allowReorder: false,
    subtitle: _askSubtitle(context, ask, position, count),
    extraWidgetBefore: _NewRowDetails(
      ask: ask,
      onAnswer: (sheetContext, answer) {
        tapped = answer;
        popRoute(sheetContext);
      },
    ),
  );
  MainAndSubcategory category = suggester != null
      ? await pickFrom(suggester, pick)
      // A row with a known category offers it as a button of its own.
      : ask.category != null
      ? await pick(null)
      : await pickWithSuggestion(categoryAskOfRow(ask), pick);
  return NewRowChoice(tapped: tapped, category: category);
}

bool _suggests(ReviewQueues queues, NewRowAsk ask) => queues.queues.any(
  (q) => q.queue.suggested.any((card) => card.rows.any((r) => r.pk == ask.pk)),
);

// Returns the review queue of the row's account when it suggests an entry for the row, or null.
Future<ReviewQueues?> candidateOf(NewRowAsk ask) async {
  ReviewQueues queues =
      await ReviewStore.of(database).load(accountPk: ask.account.externalAccountPk);
  return _suggests(queues, ask) ? queues : null;
}

// Asks about one row and acts on the answer. With a `candidate`, it shows the suggestion first.
// Returns `unanswered` when the sheet closed for another reason, such as opening Edit Categories
// from its menu.
Future<NewRowAnswer> askAboutNewRow(
  BuildContext context,
  NewRowAsk ask, {
  ReviewQueues? candidate,
  int position = 1,
  int count = 1,
}) async {
  if (candidate != null) {
    dynamic addAsNew = await openBottomSheet(
      context,
      _CandidateSheet(
        ask: ask,
        candidate: candidate,
        subtitle: _askSubtitle(context, ask, position, count),
      ),
    );
    if (!await newRowAsks.isOpen(database, ask.pk)) return NewRowAnswer.linked;
    if (addAsNew != true) return _skip(ask, ReviewSegment.suggested);
    if (!context.mounted) return NewRowAnswer.unanswered;
  }
  NewRowChoice chosen = await openNewRowSheet(context, ask, position: position, count: count);
  NewRowAnswer? tapped = chosen.tapped;
  MainAndSubcategory choice = chosen.category;
  // The user may have added the row from its notification while the sheet was open.
  if (!await newRowAsks.isOpen(database, ask.pk)) return NewRowAnswer.unanswered;
  if (tapped == NewRowAnswer.editing) {
    await newRowAsks.answered(ask.pk);
    if (context.mounted) await openAddFromExternal(context, ask.pk);
    return NewRowAnswer.editing;
  }
  if (choice.main != null || tapped == NewRowAnswer.added) {
    await newRowAsks.answered(ask.pk);
    await addRowInCategory(
      ask.row,
      ask.draft,
      categoryPk: choice.main?.categoryPk ?? ask.category!.categoryPk,
      subCategoryPk: (choice.main == null ? ask.subCategory : choice.sub)?.categoryPk,
      picked: choice.main,
    );
    return NewRowAnswer.added;
  }
  if (tapped == null && navigatorKey.currentState?.canPop() == true) return NewRowAnswer.unanswered;
  return _skip(ask, candidate == null ? ReviewSegment.unmatched : ReviewSegment.suggested);
}

// Leaves a row in the review queue and names the segment that lists it.
Future<NewRowAnswer> _skip(NewRowAsk ask, ReviewSegment segment) async {
  await newRowAsks.answered(ask.pk);
  reviewSnackbar(
    "external-ask-skipped".tr(),
    description: "external-ask-skipped-description".tr(
      args: [externalTransactionName(ask.row), "review-${segment.name}".tr()],
    ),
    icon: externalIcon(Icons.schedule_outlined, Icons.schedule_rounded),
  );
  return NewRowAnswer.skipped;
}

// The most rows that get a sheet each.
const int newRowSheetLimit = 3;

// Tells the user that many rows wait and offers the review queue, where "Add" takes several rows at
// once. The queue opens on Suggested when it suggests an entry for one of the rows. Every row is
// answered, whichever button closes the popup.
Future<void> askAboutManyNewRows(BuildContext context, List<NewRowAsk> asks) async {
  bool review = false;
  await openPopup(
    context,
    icon: externalIcon(Icons.notifications_active_outlined, Icons.notifications_active_rounded),
    title: "external-ask-many".tr(args: [asks.length.toString()]),
    description: "external-ask-many-description".tr(),
    onSubmitLabel: "external-ask-many-review".tr(),
    onSubmit: () {
      review = true;
      popRoute(context);
    },
    onCancelLabel: "external-ask-later".tr(),
    onCancel: () => popRoute(context),
  );
  for (NewRowAsk ask in asks) {
    await newRowAsks.answered(ask.pk);
  }
  if (!review) return;
  ReviewQueues queues = await ReviewStore.of(database).load();
  ReviewSegment segment = asks.any((ask) => _suggests(queues, ask))
      ? ReviewSegment.suggested
      : ReviewSegment.unmatched;
  if (context.mounted) await pushRoute(context, ReviewQueuePage(initialSegment: segment));
}

// Asks whether a payment is one that Cashcaval has already: the card of the review queue with its
// actions, then Add as New and Review Later. Closes once the row is settled, by the card or elsewhere.
class _CandidateSheet extends StatefulWidget {
  const _CandidateSheet({required this.ask, required this.candidate, required this.subtitle});

  final NewRowAsk ask;
  final ReviewQueues candidate;
  final String subtitle;

  @override
  State<_CandidateSheet> createState() => _CandidateSheetState();
}

class _CandidateSheetState extends State<_CandidateSheet> {
  late final StreamSubscription<ReviewQueues> watch;

  Future<void> closeOnceSettled() async {
    if (await newRowAsks.isOpen(database, widget.ask.pk) || !mounted) return;
    ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    // Another page can be in front, such as the add page that the card's menu opens.
    route.isCurrent ? popRoute(context) : Navigator.of(context).removeRoute(route);
  }

  @override
  void initState() {
    super.initState();
    watch = ReviewStore.of(database)
        .watch(accountPk: widget.ask.account.externalAccountPk)
        .listen((_) => closeOnceSettled());
  }

  @override
  void dispose() {
    watch.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "external-ask-candidate".tr(),
      subtitle: widget.subtitle,
      hasPadding: false,
      child: Column(
        key: ValueKey("external-ask-candidate-" + widget.ask.pk),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExternalRowSuggestion(
            account: widget.ask.account,
            externalTransactionPk: widget.ask.pk,
            initial: widget.candidate,
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 18, end: 18, top: 12, bottom: 14),
            child: Row(
              children: [
                Expanded(
                  child: _secondaryButton(
                    context,
                    key: "external-ask-add-as-new",
                    label: "external-ask-add-as-new".tr(),
                    onTap: () => popRoute(context, true),
                  ),
                ),
                SizedBox(width: 8),
                Expanded(
                  child: _secondaryButton(
                    context,
                    key: "external-ask-later",
                    label: "external-ask-later".tr(),
                    onTap: () => popRoute(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Widget _secondaryButton(
  BuildContext context, {
  required String key,
  required String label,
  required VoidCallback onTap,
}) => Button(
  key: ValueKey(key),
  label: label,
  expandedLayout: true,
  color: Theme.of(context).colorScheme.tertiaryContainer,
  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
  onTap: onTap,
);

// The payment above the category picker: its amount, time, merchant and account, then a button that
// adds it to the category Cashcaval knows, Edit and Review Later.
class _NewRowDetails extends StatelessWidget {
  const _NewRowDetails({required this.ask, required this.onAnswer});

  final NewRowAsk ask;
  final void Function(BuildContext context, NewRowAnswer answer) onAnswer;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: ValueKey("external-ask-" + ask.pk),
      padding: const EdgeInsetsDirectional.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TableEntry(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
            headers: ["amount".tr(), "title".tr(), "date".tr()],
            firstEntry: [
              externalWorthText(context, ask.row, ask.draft.amount, account: ask.account),
              externalTransactionName(ask.row),
              externalDateText(ask.row.eventDate, timeKnown: ask.row.eventTimeKnown),
            ],
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 18, end: 18, top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (ask.category != null) ...[
                  Button(
                    key: const ValueKey("external-ask-add"),
                    label: "external-ask-add-to".tr(args: [ask.category!.name]),
                    expandedLayout: true,
                    onTap: () => onAnswer(context, NewRowAnswer.added),
                  ),
                  SizedBox(height: 8),
                ],
                Row(
                  children: [
                    Expanded(
                      child: _secondaryButton(
                        context,
                        key: "external-ask-edit",
                        label: "edit".tr(),
                        onTap: () => onAnswer(context, NewRowAnswer.editing),
                      ),
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: _secondaryButton(
                        context,
                        key: "external-ask-later",
                        label: "external-ask-later".tr(),
                        onTap: () => onAnswer(context, NewRowAnswer.skipped),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// How long the home screen stays in front before a sheet opens on it. A page that closes may open
// another prompt right after it, and a tapped notification opens its own page. `untilInFront` waits
// while `busy`, so the dialogs that use it come after the last sheet.
const Duration newRowPromptDelay = Duration(milliseconds: 700);

// Asks about the waiting rows one after another, while nothing else is open over the app's main
// pages and the app isn't locked. Runs after each drain of the notification queue, once the start has
// opened its first dialogs, after an unlock, and when the last page or sheet over the main pages
// closes. The dialogs of a start that come later, the backup reminder and the offer of tags, wait with
// `untilInFront`: a payment that just happened comes before a reminder that can come at any time.
class NewRowPrompts {
  bool _homeReady = false;
  bool _asking = false;
  Timer? _timer;
  // The row whose sheet is open.
  String? _sheetFor;
  // Whether askAboutCandidate is asking. The home screen's sheets wait for it.
  bool _askingOne = false;

  // Whether it is about to ask, or checks whether it has to.
  bool get busy => _asking || _askingOne || (_timer?.isActive ?? false);

  void homeIsReady() {
    _homeReady = true;
    schedule();
  }

  void schedule() {
    if (!_homeReady || _asking) return;
    _timer?.cancel();
    _timer = Timer(newRowPromptDelay, _askAll);
  }

  // Closes the sheet of a row that the user answered from its notification.
  void closeFor(String externalTransactionPk) {
    if (_sheetFor == externalTransactionPk) {
      navigatorKey.currentState?.popUntil((route) => route.isFirst);
    }
  }

  // Asks about one row whose notification the user tapped, when Cashcaval has a candidate for it.
  // Returns whether it asked.
  Future<bool> askAboutCandidate(String externalTransactionPk) async {
    // The sheet that closeFor closed finishes first.
    while (_sheetFor == externalTransactionPk) {
      await Future.delayed(const Duration(milliseconds: 20));
    }
    NewRowAsk? ask = await newRowAsks.askFor(database, externalTransactionPk);
    ReviewQueues? candidate = ask == null ? null : await candidateOf(ask);
    if (ask == null || candidate == null) return false;
    _askingOne = true;
    try {
      await newRowAsks.keep(externalTransactionPk);
      BuildContext? context = navigatorKey.currentContext;
      if (context == null || !context.mounted) return false;
      await askAboutNewRow(context, ask, candidate: candidate);
    } finally {
      _askingOne = false;
      schedule();
    }
    return true;
  }

  bool get _atHome =>
      !appDataClosed &&
      !_askingOne &&
      !sharedFilesInbox.busy &&
      appStateSettings["hasOnboarded"] == true &&
      !appIsLocked &&
      appLifecycleState == AppLifecycleState.resumed &&
      navigatorKey.currentState?.canPop() == false;

  Future<void> _askAll() async {
    if (_asking) return;
    _asking = true;
    try {
      int answered = 0;
      while (_atHome) {
        List<NewRowAsk> open = await newRowAsks.open(database, match: true);
        ReviewQueues? candidate = open.isEmpty || open.length > newRowSheetLimit
            ? null
            : await candidateOf(open.first);
        BuildContext? context = navigatorKey.currentContext;
        // Nothing is awaited from this check until the sheet opens, so nothing opens in between.
        if (open.isEmpty || !_atHome || context == null || !context.mounted) break;
        if (open.length > newRowSheetLimit) {
          await askAboutManyNewRows(context, open);
          break;
        }
        _sheetFor = open.first.pk;
        NewRowAnswer answer = await askAboutNewRow(
          context,
          open.first,
          candidate: candidate,
          position: answered + 1,
          count: answered + open.length,
        );
        _sheetFor = null;
        if (answer != NewRowAnswer.unanswered) answered++;
        await Future.delayed(newRowPromptDelay);
      }
    } catch (e) {
      print("Asking about new bank rows failed: ${errorForLog(e)}");
    } finally {
      _sheetFor = null;
      _asking = false;
    }
  }
}

NewRowPrompts newRowPrompts = NewRowPrompts();

// Tells newRowPrompts and the shared files' inbox when a page or sheet of the app's navigator closes.
class NewRowPromptObserver extends NavigatorObserver {
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _closed();

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _closed();

  void _closed() {
    // Files that were shared while a loading popup was open wait until it closes.
    sharedFilesInbox.schedule();
    newRowPrompts.schedule();
  }
}
