import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalStatusName;
import 'package:budget/pages/external/externalWidgets.dart' show ExternalAmountRow;
import 'package:budget/pages/external/scanScreensPage.dart' show scanAmountText;
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// What the previews of an app scan (EA-19) and of a statement (EA-08) share: how many external transactions
// the import adds, matches, changes and deletes, and the rows with what the import does to each.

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
  const ImportChangeCounts({required this.effect, super.key});

  final ImportEffect? effect;

  @override
  Widget build(BuildContext context) {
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

// The title of a list of rows in a preview, in line with the rows.
class ImportPreviewHeader extends StatelessWidget {
  const ImportPreviewHeader({required this.title, super.key});

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 15, 18, 7),
        child: TextFont(
          text: title,
          fontSize: 15,
          fontWeight: FontWeight.bold,
          maxLines: 2,
          textColor: Theme.of(context).colorScheme.primary,
        ),
      );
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

// Returns the stored transactions that the import changes in the way `change` although it doesn't list them,
// under a header with the reason.
List<Widget> importOthers(
  BuildContext context,
  ImportEffect? effect,
  ImportChange change, {
  required String reason,
  required Widget Function(ImportedTransaction other) row,
  int? limit,
}) {
  List<ImportedTransaction> others = [
    for (ImportedTransaction t in effect?.others ?? const [])
      if (t.change == change) t,
  ];
  if (others.isEmpty) return const [];
  return [
    ImportPreviewHeader(title: importChangeName(change)),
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
    for (ImportedTransaction other in others.take(limit ?? others.length)) row(other),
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

// A row of the preview: a transaction's name, its day and what the import does to it, and its amount in the
// income or expense color. A matched one is faded, so the rows that the import does something to stand out.
class ImportPreviewRow extends StatelessWidget {
  const ImportPreviewRow({
    required this.name,
    required this.day,
    required this.amount,
    required this.amountText,
    required this.change,
    this.printed = "",
    this.status = ExternalRowStatus.booked,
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

  @override
  Widget build(BuildContext context) {
    ImportedTransaction? c = change;
    String? label = switch (c?.change) {
      ImportChange.added => "scan-preview-new".tr(),
      ImportChange.changed => "scan-preview-changed".tr(args: [_before(context, c!.before!, c.after!)]),
      // Its section says that it is deleted.
      ImportChange.deleted || ImportChange.matched || null => null,
    };
    Widget row = Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 5),
      child: ExternalAmountRow(
        leading: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFont(text: name, fontSize: 15, maxLines: 2),
            if (printed.isNotEmpty && printed != name)
              TextFont(
                text: printed,
                fontSize: 12.5,
                maxLines: 2,
                textColor: externalSecondaryText(context),
              ),
            TextFont(
              text: getWordedDateShort(day, includeYear: day.year != DateTime.now().year) +
                  (status == ExternalRowStatus.booked ? "" : " · " + externalStatusName(status)),
              fontSize: 12.5,
              maxLines: 2,
              textColor: externalSecondaryText(context),
            ),
            if (label != null)
              TextFont(
                text: label,
                fontSize: 12.5,
                maxLines: 3,
                textColor: _changeColor(context, c!.change),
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
    return c?.change == ImportChange.matched ? Opacity(opacity: _matchedOpacity, child: row) : row;
  }
}
