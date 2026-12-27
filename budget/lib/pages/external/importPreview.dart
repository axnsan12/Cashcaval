import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalStatusName;
import 'package:budget/pages/external/externalWidgets.dart'
    show ExternalAmountRow, ExternalSectionHeader;
import 'package:budget/pages/external/scanScreensPage.dart' show scanAmountText;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/struct/merchantNames.dart' show foldDiacritics;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the previews of an app scan (EA-19) and of a statement (EA-08) share: how many external transactions
// the import adds, matches, changes and deletes, and the rows with what the import does to each.

// The rows of a preview that the user left out, and what the import would do to them. The page keeps showing them with
// an empty checkbox.
class ImportPicks {
  final Map<int, ImportedTransaction> _rows = {};
  // By the key of the stored transaction.
  final Map<String, ImportedTransaction> _others = {};

  ImportChoices get choices => ImportChoices(
        leftOut: _rows.keys.toSet(),
        kept: {
          ..._others.keys,
          for (ImportedTransaction t in _rows.values) ?t.before?.externalTransactionPk,
        },
      );

  bool takesRow(int index) => !_rows.containsKey(index);
  int get rowsLeftOut => _rows.length;
  bool takesOther(ImportedTransaction other) =>
      !_others.containsKey(other.before!.externalTransactionPk);

  // What the import does to a row, or would do to one that is left out.
  ImportedTransaction? changeOf(int index, ImportEffect? effect) =>
      _rows[index] ?? effect?.rows.elementAtOrNull(index);

  // The stored transactions that the import changes or deletes without listing them, with the ones left out.
  List<ImportedTransaction> others(ImportEffect? effect) => [
        ..._others.values,
        for (ImportedTransaction t in effect?.others ?? const [])
          if (takesOther(t)) t,
      ]..sort((a, b) => b.before!.eventDate.compareTo(a.before!.eventDate));

  void toggleRow(int index, ImportedTransaction change) {
    if (_rows.remove(index) == null) _rows[index] = change;
  }

  void toggleOther(ImportedTransaction other) {
    String pk = other.before!.externalTransactionPk;
    if (_others.remove(pk) == null) _others[pk] = other;
  }

  void keepRowsOnly() => _others.clear();

  void clear() {
    _rows.clear();
    _others.clear();
  }
}

// Tries an import out, one try at a time. A try that is asked for while one runs starts after it, and only the newest
// one does: leaving ten rows out in a row takes two tries, not ten.
class ImportTries {
  // `onChanged` runs when `slow` changes.
  ImportTries(this.onChanged);

  static const Duration _slowAfter = Duration(milliseconds: 300);

  final VoidCallback onChanged;
  Future<void> Function()? _next;
  Future<void>? _running;
  Timer? _timer;

  // Whether the page should say that it works something out.
  bool get slow => _slow;
  bool _slow = false;

  // Whether a newer try waits, so that the answer of the one that runs is no longer wanted.
  bool get overtaken => _next != null;

  // Ends when no try runs or waits.
  Future<void> get done => _running ?? Future.value();

  Future<void> add(Future<void> Function() attempt) {
    _next = attempt;
    return _running ??= _run();
  }

  Future<void> _run() async {
    _timer = Timer(_slowAfter, () => _setSlow(true));
    try {
      while (_next != null) {
        Future<void> Function() attempt = _next!;
        _next = null;
        await attempt();
      }
    } finally {
      _running = null;
      _timer?.cancel();
      _setSlow(false);
    }
  }

  void _setSlow(bool value) {
    if (_slow == value) return;
    _slow = value;
    onChanged();
  }

  void dispose() => _timer?.cancel();
}

String importChangeName(ImportChange change) => switch (change) {
      ImportChange.added => "scan-count-added".tr(),
      ImportChange.matched => "scan-count-matched".tr(),
      ImportChange.changed => "scan-count-changed".tr(),
      ImportChange.deleted => "scan-count-deleted".tr(),
    };

Color _changeColor(BuildContext context, ImportChange change) => switch (change) {
      ImportChange.added => Theme.of(context).colorScheme.primary,
      ImportChange.matched => externalSecondaryText(context),
      ImportChange.changed => getColor(context, "warningOrange"),
      ImportChange.deleted => Theme.of(context).colorScheme.error,
    };

// How many external transactions the import adds, matches, changes and deletes. Shows dashes until `effect` is
// known.
class ImportChangeCounts extends StatelessWidget {
  const ImportChangeCounts({required this.effect, this.outdated = false, super.key});

  final ImportEffect? effect;
  // Whether newer numbers are on their way.
  final bool outdated;

  @override
  Widget build(BuildContext context) {
    int added = effect?.count(ImportChange.added) ?? 0;
    int inCashcaval = effect?.newInCashcaval ?? 0;
    Widget counts = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _counts(context),
        // New here means new to the external account.
        if (inCashcaval > 0)
          TextFont(
            key: const ValueKey("import-in-cashcaval"),
            text: "import-new-in-cashcaval".tr(args: [inCashcaval.toString(), added.toString()]),
            fontSize: 13,
            maxLines: 3,
            textAlign: TextAlign.center,
            textColor: externalSecondaryText(context),
          ),
      ],
    );
    return AnimatedOpacity(
      opacity: outdated ? 0.4 : 1,
      duration: const Duration(milliseconds: 150),
      child: counts,
    );
  }

  Widget _counts(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 10, bottom: 4),
      child: Row(
        children: [
          for (ImportChange change in ImportChange.values)
            Expanded(
              child: Column(
                key: ValueKey("import-count-" + change.name),
                children: [
                  TextFont(
                    text: effect == null ? "\u2013" : effect!.count(change).toString(),
                    fontSize: 21,
                    fontWeight: FontWeight.bold,
                    textColor: effect == null || effect!.count(change) == 0
                        ? externalSecondaryText(context)
                        : _changeColor(context, change),
                  ),
                  // Four labels share the width, so a long one in large text gets smaller.
                  Padding(
                    padding: const EdgeInsetsDirectional.symmetric(horizontal: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: TextFont(
                        text: importChangeName(change),
                        fontSize: 13,
                        maxLines: 1,
                        textColor: externalSecondaryText(context),
                      ),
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

// Says that the import could not be tried out, so nothing tells what it would do, and offers to try again.
class ImportPreviewFailed extends StatelessWidget {
  const ImportPreviewFailed({required this.onRetry, super.key});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(top: 6, bottom: 8),
          child: TextFont(
            key: const ValueKey("import-preview-failed"),
            text: "scan-preview-failed".tr(),
            fontSize: 14,
            maxLines: 4,
            textColor: Theme.of(context).colorScheme.error,
          ),
        ),
        Button(
          key: const ValueKey("import-preview-try-again"),
          label: "scan-template-repair-button".tr(),
          expandedLayout: true,
          onTap: onRetry,
        ),
      ],
    );
  }
}

// Returns those of `all` that the import changes in the way `change` although it doesn't list them, under a header
// with the reason.
List<Widget> importOthers(
  BuildContext context,
  List<ImportedTransaction> all,
  ImportChange change, {
  required String reason,
  required Widget Function(ImportedTransaction other) row,
}) {
  List<ImportedTransaction> others = [
    for (ImportedTransaction t in all)
      if (t.change == change) t,
  ];
  if (others.isEmpty) return const [];
  return [
    ExternalSectionHeader(title: importChangeName(change)),
    Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 4),
      child: TextFont(
        key: ValueKey("import-others-" + change.name),
        text: reason,
        fontSize: 13,
        maxLines: 3,
        textColor: externalSecondaryText(context),
      ),
    ),
    for (ImportedTransaction other in others) row(other),
  ];
}

// Returns what a changed transaction showed before, for each value that is another now.
String _before(BuildContext context, ExternalTransaction before, ExternalTransaction after) => [
      if (before.displayName != after.displayName) before.displayName ?? before.counterparty ?? "\u2013",
      if (dayGap(before.eventDate, after.eventDate) != 0) getWordedDateShort(before.eventDate, includeYear: false),
      if (before.amount != after.amount && before.amount != null) scanAmountText(context, before.amount!, null),
      if (before.originalAmount != after.originalAmount && before.originalAmount != null)
        scanAmountText(context, before.originalAmount!, before.originalCurrency),
      if (before.status != after.status) externalStatusName(before.status),
    ].join(" · ");

// How visible a row is that the import only matches.
const double _matchedOpacity = 0.55;

// Whether two texts say the same apart from capitals, accents and spaces.
bool _sameText(String a, String b) {
  String plain(String text) => foldDiacritics(text).toLowerCase().replaceAll(RegExp(r"[\s'’.-]+"), "");
  return plain(a) == plain(b);
}

// A row of the preview: a checkbox to leave it out, a transaction's name, its day with what the import does to it, and
// its amount in the income or expense color. A matched one is faded, so the rows that the import does something to
// stand out. It has no checkbox, because the import does nothing to it.
class ImportPreviewRow extends StatelessWidget {
  const ImportPreviewRow({
    required this.name,
    required this.day,
    required this.amount,
    required this.amountText,
    required this.change,
    this.printed = "",
    this.status = ExternalRowStatus.booked,
    this.taken = true,
    this.onToggle,
    super.key,
  });

  final String name;
  // The text that the source printed. Shows when it says something else than the name.
  final String printed;
  final DateTime day;
  // The signed amount, which gives the color.
  final double amount;
  final String amountText;
  final ExternalRowStatus status;
  final ImportedTransaction? change;
  // Whether the import takes the row.
  final bool taken;
  // Leaves the row out, or takes it again. Null when nothing can be chosen, such as after the import.
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    ImportedTransaction? c = change;
    bool matched = c?.change == ImportChange.matched;
    VoidCallback? toggle = c == null || matched ? null : onToggle;
    Color faint = externalSecondaryText(context);
    // Its section says that a transaction is deleted.
    String? state = !taken
        ? "import-left-out".tr()
        : c?.change == ImportChange.added
            ? (c!.inCashcaval ? "import-in-cashcaval" : "scan-preview-new").tr()
            : null;
    Widget row = Padding(
      padding: EdgeInsetsDirectional.only(start: onToggle == null ? 18 : 3, end: 18, top: 5, bottom: 5),
      child: ExternalAmountRow(
        leading: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFont(text: name, fontSize: 15, maxLines: 2),
            if (printed.isNotEmpty && !_sameText(printed, name))
              TextFont(
                text: printed,
                fontSize: 12.5,
                maxLines: 2,
                textColor: externalSecondaryText(context),
              ),
            TextFont(
              text: "",
              richTextSpan: [
                TextSpan(
                  text: getWordedDateShort(day, includeYear: day.year != DateTime.now().year) +
                      (status == ExternalRowStatus.booked ? "" : " · " + externalStatusName(status)) +
                      (state == null ? "" : " · "),
                  style: TextStyle(color: faint),
                ),
                if (state != null)
                  TextSpan(
                    text: state,
                    // A row that Cashcaval has already is no news, so the others stand out.
                    style: TextStyle(color: taken && !c!.inCashcaval ? _changeColor(context, c.change) : faint),
                  ),
              ],
              fontSize: 12.5,
              maxLines: 2,
              textColor: faint,
            ),
            if (taken && c?.change == ImportChange.changed)
              TextFont(
                text: "scan-preview-changed".tr(args: [_before(context, c!.before!, c.after!)]),
                fontSize: 12.5,
                maxLines: 3,
                textColor: _changeColor(context, c.change),
              ),
          ],
        ),
        trailing: TextFont(
          text: amountText,
          fontSize: 15,
          fontWeight: FontWeight.bold,
          textAlign: TextAlign.end,
          maxLines: 2,
          textColor: getColor(context, amount < 0 ? "expenseAmount" : "incomeAmount"),
        ),
      ),
    );
    if (matched || !taken) row = Opacity(opacity: _matchedOpacity, child: row);
    if (onToggle == null) return row;
    return Tappable(
      color: Colors.transparent,
      onTap: toggle,
      child: Row(
        children: [
          // The box stands in line with the section titles.
          SizedBox(width: 18 - (48 - Checkbox.width) / 2),
          SizedBox(
            width: 48,
            child: toggle == null ? null : Checkbox(value: taken, onChanged: (_) => toggle()),
          ),
          Expanded(child: row),
        ],
      ),
    );
  }
}
