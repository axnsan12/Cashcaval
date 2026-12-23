import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/editPeoplePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/hashtags.dart';
import 'package:budget/struct/labels.dart';
import 'package:budget/struct/localBackups.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/tagsFromNotes.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/noResults.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The last run of this session, which "Undo last run" removes.
ScanRun? lastTagRun;

// Counts the runs that were undone, so an open preview scans the notes again.
final ValueNotifier<int> tagRunsUndone = ValueNotifier(0);

// Opens the preview of the tags that the notes could add.
Future<void> openTagsFromNotes(BuildContext context) =>
    pushRoute(context, const TagsFromNotesPage());

// Returns "1 transaction" or "12 transactions".
String _transactionsText(int count) => count == 1
    ? "notes-group-count-one".tr()
    : "notes-group-count".tr(args: [count.toString()]);

// Returns "1 tag" or "12 tags".
String _tagsText(int count) => count == 1
    ? "notes-count-tags-one".tr()
    : "notes-count-tags".tr(args: [count.toString()]);

// Returns the count of marks that the scan leaves out, in its singular when it is 1.
String _leftOutText(int count) => count == 1
    ? "notes-left-out-one".tr()
    : "notes-left-out".tr(args: [count.toString()]);

// Returns "Added 4 links to 3 transactions", or its forms for one link and for one transaction.
String _linksAddedText(int links, int transactions) {
  if (transactions == 1) {
    return links == 1
        ? "notes-links-added-one".tr()
        : "notes-links-added-one-transaction".tr(args: [links.toString()]);
  }
  return "notes-links-added".tr(
    args: [links.toString(), transactions.toString()],
  );
}

// The preview (TP-28): what the notes hold, what would be linked and created, and the buttons that apply
// it or open the list. Nothing is written until Apply.
class TagsFromNotesPage extends StatefulWidget {
  const TagsFromNotesPage({super.key});

  @override
  State<TagsFromNotesPage> createState() => _TagsFromNotesPageState();
}

class _TagsFromNotesPageState extends State<TagsFromNotesPage> {
  NoteScan? scan;
  ScanSelection? selection;

  @override
  void initState() {
    super.initState();
    tagRunsUndone.addListener(readNotes);
    readNotes();
  }

  @override
  void dispose() {
    tagRunsUndone.removeListener(readNotes);
    super.dispose();
  }

  // Scans the notes, at the start and again after a run changed the tags and links that the last scan saw.
  // The ticks stay: the selection names the words, not the tags.
  Future<void> readNotes() async {
    if (scan != null) setState(() => scan = null);
    NoteScan result = await scanNotes(database, LabelKind.tag);
    if (!mounted) return;
    setState(() {
      scan = result;
      selection ??= ScanSelection.all(result);
    });
  }

  Future<void> apply() async {
    bool done = false;
    try {
      done = await applyTagsFromNotes(context, scan!, selection!);
    } catch (e) {
      print("Error adding tags from notes: " + e.toString());
      openSnackbar(
        SnackbarMessage(
          title: "an-error-occured".tr(),
          description: e.toString(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.warning_outlined
              : Icons.warning_rounded,
        ),
      );
    }
    if (!mounted) return;
    if (done) {
      popRoute(context);
    } else {
      // The run may have stopped after it created tags and wrote some of the links.
      await readNotes();
    }
  }

  Future<void> review() async {
    await pushRoute(
      context,
      TagsFromNotesReviewPage(scan: scan!, selection: selection!),
    );
    if (mounted) setState(() {});
  }

  Future<void> showLeftOut() async {
    NoteScan current = scan!;
    await openPopup(
      context,
      title: _leftOutText(current.leftOutCount),
      descriptionWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (ScanGroup group in current.leftOut)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 4),
              child: TextFont(
                text: "#${group.name} · ${group.hits.length}",
                fontSize: 15,
                maxLines: 1,
              ),
            ),
        ],
      ),
      onSubmitLabel: "ok".tr(),
      onSubmit: () => popRoute(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    NoteScan? current = scan;
    ScanSelection? chosen = selection;
    int links = 0;
    int changed = 0;
    if (current != null && chosen != null) {
      links = chosen.linksOf(current).length;
      changed = chosen.transactionCount(current);
    }
    bool empty =
        current != null && current.existing.isEmpty && current.offered.isEmpty;
    return PageFramework(
      key: const ValueKey("tags-from-notes-page"),
      title: "tags-from-notes".tr(),
      dragDownToDismiss: true,
      staticOverlay: current == null || empty
          ? null
          : Align(
              alignment: AlignmentDirectional.bottomCenter,
              child: AddGradientOnTop(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SaveBottomButton(
                      key: const ValueKey("tags-from-notes-apply"),
                      label: changed == 1
                          ? "notes-apply-one".tr()
                          : "notes-apply".tr(args: [changed.toString()]),
                      disabled: changed == 0,
                      onTap: apply,
                    ),
                  ],
                ),
              ),
            ),
      slivers: [
        if (current == null)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsetsDirectional.only(top: 80),
              child: Center(child: CircularProgressIndicator()),
            ),
          )
        else if (empty)
          SliverToBoxAdapter(
            child: NoResults(message: "notes-nothing-found".tr()),
          )
        else
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Card(
                    title: current.transactionCount == 1
                        ? "notes-found-in-one".tr(
                            args: [current.rowsWithSigil.toString()],
                          )
                        : "notes-found-in".tr(
                            args: [
                              current.rowsWithSigil.toString(),
                              current.transactionCount.toString(),
                            ],
                          ),
                    subtitle: current.leftOutCount == 1
                        ? "notes-found-subtitle-one".tr()
                        : "notes-found-subtitle".tr(
                            args: [current.leftOutCount.toString()],
                          ),
                  ),
                  if (current.existing.isNotEmpty) ...[
                    _Header("notes-link-to-existing".tr()),
                    Tappable(
                      key: const ValueKey("tags-from-notes-existing"),
                      color: Colors.transparent,
                      borderRadius: 12,
                      onTap: review,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextFont(text: "tags".tr(), fontSize: 16),
                            ),
                            TextFont(
                              text:
                                  "${_transactionsText(current.existingTransactionCount)} · ${_tagsText(current.existing.length)}",
                              fontSize: 14,
                              textColor: getColor(context, "textLight"),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              color: getColor(context, "textLight"),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (current.offered.isNotEmpty) ...[
                    _Header(
                      "notes-create-new".tr(),
                      trailing: "notes-used-twice".tr(),
                    ),
                    for (ScanGroup group in current.offered)
                      _GroupTickRow(
                        key: ValueKey("create-row-${group.key}"),
                        name: "#${group.name}",
                        tag: "notes-label-new".tr(),
                        count: group.hits.length.toString(),
                        ticked: chosen!.createKeys.contains(group.key),
                        onChanged: (value) => setState(() {
                          value
                              ? chosen.createKeys.add(group.key)
                              : chosen.createKeys.remove(group.key);
                        }),
                      ),
                  ],
                  if (current.leftOutCount > 0)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(top: 12),
                      child: Row(
                        children: [
                          Flexible(
                            child: TextFont(
                              text: _leftOutText(current.leftOutCount),
                              fontSize: 13,
                              maxLines: 3,
                              textColor: getColor(context, "textLight"),
                            ),
                          ),
                          if (current.leftOut.isNotEmpty)
                            Tappable(
                              key: const ValueKey("tags-from-notes-show"),
                              color: Colors.transparent,
                              borderRadius: 8,
                              onTap: showLeftOut,
                              child: Padding(
                                padding: const EdgeInsetsDirectional.all(8),
                                child: TextFont(
                                  text: "notes-show".tr(),
                                  fontSize: 13,
                                  textColor: Theme.of(
                                    context,
                                  ).colorScheme.primary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  _Card(
                    title: "notes-effect".tr(
                      args: [links.toString(), changed.toString()],
                    ),
                    subtitle: "notes-never-changed".tr(),
                  ),
                  const SizedBox(height: 10),
                  Center(
                    child: Tappable(
                      key: const ValueKey("tags-from-notes-review"),
                      color: Colors.transparent,
                      borderRadius: 12,
                      onTap: review,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        child: TextFont(
                          text: "notes-review-list".tr(),
                          fontSize: 15,
                          textColor: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 120),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsetsDirectional.only(top: 4),
      // The sides get 20% more than the top and the bottom.
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 16.8, vertical: 14),
      decoration: BoxDecoration(
        color: appStateSettings["materialYou"]
            ? Theme.of(context).colorScheme.secondaryContainer
            : getColor(context, "lightDarkAccent"),
        borderRadius: BorderRadiusDirectional.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFont(text: title, fontSize: 16, fontWeight: FontWeight.bold, maxLines: 2),
          const SizedBox(height: 2),
          TextFont(
            text: subtitle,
            fontSize: 13,
            maxLines: 3,
            textColor: getColor(context, "textLight"),
          ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text, {this.trailing});

  final String text;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 16, bottom: 4),
      child: Row(
        children: [
          TextFont(
            text: text,
            fontSize: 14,
            fontWeight: FontWeight.bold,
            textColor: getColor(context, "textLight"),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: TextFont(
                text: trailing!,
                fontSize: 12,
                maxLines: 2,
                textColor: getColor(context, "textLight"),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// A row with a tick, a name, a "new" or "existing" tag and a count.
class _GroupTickRow extends StatelessWidget {
  const _GroupTickRow({
    required this.name,
    required this.tag,
    required this.count,
    required this.ticked,
    required this.onChanged,
    super.key,
  });

  final String name;
  final String tag;
  final String count;
  final bool? ticked;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: Colors.transparent,
      borderRadius: 10,
      onTap: () => onChanged(ticked != true),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
        child: Row(
          children: [
            Checkbox(
              tristate: ticked == null,
              value: ticked,
              onChanged: (value) => onChanged(value == true),
            ),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: TextFont(text: name, fontSize: 16, maxLines: 1),
                  ),
                  const SizedBox(width: 8),
                  TextFont(
                    text: tag,
                    fontSize: 12,
                    textColor: getColor(context, "textLight"),
                  ),
                ],
              ),
            ),
            TextFont(
              text: count,
              fontSize: 14,
              textColor: getColor(context, "textLight"),
            ),
          ],
        ),
      ),
    );
  }
}

// The review list (TP-29): the transactions of each tag, with a tick on the group and on each
// transaction. It changes the selection the preview holds.
class TagsFromNotesReviewPage extends StatefulWidget {
  const TagsFromNotesReviewPage({
    required this.scan,
    required this.selection,
    super.key,
  });

  final NoteScan scan;
  final ScanSelection selection;

  @override
  State<TagsFromNotesReviewPage> createState() =>
      _TagsFromNotesReviewPageState();
}

class _TagsFromNotesReviewPageState extends State<TagsFromNotesReviewPage> {
  String query = "";
  final Set<String> expanded = {};

  ScanSelection get selection => widget.selection;

  // Whether the group is ticked, partly ticked (null) or not.
  bool? groupState(ScanGroup group) {
    if (group.isNew && !selection.createKeys.contains(group.key)) return false;
    if (selection.skippedGroups.contains(group.key)) return false;
    int skipped = group.hits
        .where((h) => selection.skippedPairs.contains(
              ScanSelection.pairOf(group.key, h.transactionPk),
            ))
        .length;
    if (skipped == 0) return true;
    return skipped == group.hits.length ? false : null;
  }

  void setGroup(ScanGroup group, bool value) {
    setState(() {
      if (group.isNew) {
        value
            ? selection.createKeys.add(group.key)
            : selection.createKeys.remove(group.key);
      } else {
        value
            ? selection.skippedGroups.remove(group.key)
            : selection.skippedGroups.add(group.key);
      }
      for (ScanHit hit in group.hits) {
        selection.skippedPairs.remove(
          ScanSelection.pairOf(group.key, hit.transactionPk),
        );
      }
    });
  }

  void setHit(ScanGroup group, ScanHit hit, bool value) {
    setState(() {
      String pair = ScanSelection.pairOf(group.key, hit.transactionPk);
      value ? selection.skippedPairs.remove(pair) : selection.skippedPairs.add(pair);
      if (value) {
        if (group.isNew) selection.createKeys.add(group.key);
        selection.skippedGroups.remove(group.key);
      }
    });
  }

  bool matches(ScanGroup group) {
    String q = foldKey(query);
    if (q.isEmpty) return true;
    if (group.key.contains(q)) return true;
    return group.hits.any((h) => foldKey(h.title).contains(q));
  }

  Widget noteWithMatch(BuildContext context, ScanHit hit) {
    TextStyle? base = TextStyle(
      color: getColor(context, "textLight"),
      fontSize: 13,
    );
    int start = hit.matchStart.clamp(0, hit.note.length);
    int end = hit.matchEnd.clamp(start, hit.note.length);
    return Text.rich(
      TextSpan(
        style: base,
        children: [
          TextSpan(text: hit.note.substring(0, start)),
          TextSpan(
            text: hit.note.substring(start, end),
            style: TextStyle(
              backgroundColor: Theme.of(context).colorScheme.primary.withOpacity(0.25),
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: hit.note.substring(end)),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  @override
  Widget build(BuildContext context) {
    AllWallets wallets = Provider.of<AllWallets>(context);
    List<ScanGroup> groups = [
      for (ScanGroup group in widget.scan.groups)
        if ((group.isNew ? widget.scan.offered.contains(group) : true) &&
            group.hits.isNotEmpty &&
            matches(group))
          group,
    ];
    int count = selection.transactionCount(widget.scan);
    return PageFramework(
      key: const ValueKey("tags-from-notes-review-page"),
      title: "notes-review-list".tr(),
      dragDownToDismiss: true,
      staticOverlay: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: AddGradientOnTop(
          child: SaveBottomButton(
            key: const ValueKey("tags-from-notes-use-these"),
            label: "notes-use-these".tr(args: [count.toString()]),
            onTap: () => popRoute(context),
          ),
        ),
      ),
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsetsDirectional.only(top: 4, bottom: 4),
            child: TextInput(
              key: const ValueKey("tags-from-notes-search"),
              labelText: "notes-review-search".tr(),
              icon: Icons.search_rounded,
              onChanged: (text) => setState(() => query = text),
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 20),
            ),
          ),
        ),
        SliverList(
          delegate: SliverChildBuilderDelegate((context, index) {
            ScanGroup group = groups[index];
            bool open = expanded.contains(group.key) || query.trim().isNotEmpty;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: _GroupTickRow(
                          key: ValueKey("review-group-${group.key}"),
                          name: "#${group.name}",
                          tag: (group.isNew
                                  ? "notes-label-new"
                                  : "notes-label-existing")
                              .tr(),
                          count: _transactionsText(group.hits.length),
                          ticked: groupState(group),
                          onChanged: (value) => setGroup(group, value),
                        ),
                      ),
                      IconButton(
                        key: ValueKey("review-expand-${group.key}"),
                        icon: Icon(
                          open
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                        ),
                        onPressed: () => setState(() {
                          open
                              ? expanded.remove(group.key)
                              : expanded.add(group.key);
                        }),
                      ),
                    ],
                  ),
                ),
                if (open)
                  for (ScanHit hit in group.hits)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: 28,
                        end: 20,
                        bottom: 6,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Checkbox(
                            key: ValueKey(
                              "review-hit-${group.key}-${hit.transactionPk}",
                            ),
                            value: !selection.skippedPairs.contains(
                              ScanSelection.pairOf(group.key, hit.transactionPk),
                            ),
                            onChanged: (value) =>
                                setHit(group, hit, value == true),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                TextFont(
                                  text: hit.title,
                                  fontSize: 15,
                                  maxLines: 1,
                                ),
                                noteWithMatch(context, hit),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              TextFont(
                                text: convertToMoney(
                                  wallets,
                                  hit.amount,
                                  currencyKey:
                                      wallets.indexedByPk[hit.walletPk]?.currency,
                                ),
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                              ),
                              TextFont(
                                text:
                                    "${getWordedDateShort(hit.date)} · ${wallets.indexedByPk[hit.walletPk]?.name ?? ""}",
                                fontSize: 12,
                                maxLines: 1,
                                textColor: getColor(context, "textLight"),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
              ],
            );
          }, childCount: groups.length),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 120)),
      ],
    );
  }
}

// Applies the ticked tags and links with a progress dialog and a Cancel (TP-30a), then tells the
// user what was added and offers to undo it (TP-30b). A run that changes 20 transactions or more
// takes a safety snapshot first. Returns whether the run finished without Cancel. The dialog closes also
// when the run fails, and the error goes to the caller.
Future<bool> applyTagsFromNotes(
  BuildContext context,
  NoteScan scan,
  ScanSelection selection,
) async {
  int total = selection.transactionCount(scan);
  if (total == 0) return false;
  if (total >= tagRunSnapshotThreshold) {
    await createSafetySnapshot(SafetySnapshotReason.tags);
  }
  bool cancelled = false;
  ValueNotifier<(int, int, int)> progress = ValueNotifier((0, total, 0));
  // The dialog route is on the stack as soon as showDialog returns, even before its first frame, so
  // a run that ends at once still closes it.
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (dialog) {
      return AlertDialog(
        key: const ValueKey("tags-from-notes-progress"),
        title: Text("notes-adding-links".tr()),
        content: ValueListenableBuilder<(int, int, int)>(
          valueListenable: progress,
          builder: (context, value, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "notes-adding-progress".tr(
                  args: [
                    value.$1.toString(),
                    value.$2.toString(),
                    value.$3.toString(),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: value.$2 == 0 ? null : value.$1 / value.$2,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => cancelled = true,
            child: Text("cancel".tr()),
          ),
        ],
      );
    },
  );
  ScanRun run;
  try {
    run = await applyTagScan(
      database,
      scan,
      selection,
      onProgress: (done, all, links) => progress.value = (done, all, links),
      isCancelled: () => cancelled,
    );
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    progress.dispose();
  }
  lastTagRun = run;
  openSnackbar(
    SnackbarMessage(
      title: _linksAddedText(run.links.length, run.transactionCount),
      description: "notes-tap-to-undo".tr(),
      icon: Icons.label_rounded,
      timeout: const Duration(seconds: 8),
      onTap: () => undoLastTagRun(),
    ),
  );
  return !cancelled;
}

// Removes what the last run of this session added.
Future<void> undoLastTagRun() async {
  ScanRun? run = lastTagRun;
  if (run == null) return;
  lastTagRun = null;
  int removed = await undoScanRun(database, run);
  tagRunsUndone.value++;
  openSnackbar(
    SnackbarMessage(
      title: removed == 1
          ? "notes-links-removed-one".tr()
          : "notes-links-removed".tr(args: [removed.toString()]),
      icon: Icons.undo_rounded,
    ),
  );
}

// Returns once the page of `context` has been in front for a second, with no dialog, sheet or page
// over it, or false when it is gone.
Future<bool> untilInFront(BuildContext context) async {
  const Duration step = Duration(milliseconds: 250);
  int inFront = 0;
  while (inFront < 4) {
    await Future.delayed(step);
    if (!context.mounted) return false;
    inFront = ModalRoute.of(context)?.isCurrent == false ? 0 : inFront + 1;
  }
  return true;
}

// Offers the tags that the notes name, after the upgrade that adds people (TP-27). It does nothing
// without the flag, and waits for the other dialogs of a start to close. A button clears the flag;
// closing the offer any other way, or closing the app, leaves it for the next start. It also tells
// the user about the people that the upgrade added (TP-39). Returns whether a dialog was shown.
Future<bool> offerNotesAfterUpgrade(BuildContext context) async {
  if (peopleAddedFromNotes > 0) {
    int added = peopleAddedFromNotes;
    peopleAddedFromNotes = 0;
    openSnackbar(
      SnackbarMessage(
        title: "people-added-from-notes".tr(args: [added.toString()]),
        description: "notes-view".tr(),
        icon: Icons.people_rounded,
        timeout: const Duration(seconds: 6),
        onTap: () => pushRoute(context, const EditPeoplePage()),
      ),
    );
  }
  if (!tagsFromNotesOfferPending || peopleFromNotesPending) return false;
  NoteScan scan = await scanNotes(database, LabelKind.tag);
  if (scan.existing.isEmpty && scan.offered.isEmpty) {
    await sharedPreferences.setBool(tagsFromNotesOfferPendingKey, false);
    return false;
  }
  // Waits last, because a dialog or a page can open while the scan runs. The review reads the notes
  // again.
  if (!context.mounted || !await untilInFront(context)) return false;
  bool review = false;
  bool answered = false;
  await openPopup(
    context,
    title: "notes-offer-title".tr(),
    icon: Icons.label_rounded,
    description: "notes-offer-description".tr(
      args: [
        scan.rowsWithSigil.toString(),
        scan.transactionCount.toString(),
        scan.existing.length.toString(),
        scan.offered.length.toString(),
      ],
    ),
    onSubmitLabel: "notes-offer-review".tr(),
    onSubmit: () {
      review = answered = true;
      popRoute(context);
    },
    onCancelLabel: "not-now".tr(),
    onCancel: () {
      answered = true;
      popRoute(context);
    },
  );
  if (answered) {
    await sharedPreferences.setBool(tagsFromNotesOfferPendingKey, false);
  }
  if (review && context.mounted) await openTagsFromNotes(context);
  return true;
}
