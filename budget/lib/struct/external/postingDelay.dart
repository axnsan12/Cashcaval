import 'dart:math';

import 'package:budget/database/externalEnums.dart';
import 'package:budget/struct/external/merge.dart' show dayGap;

// The posting delay of an account (docs/features/external-accounts.md §7.7): how many days a payment
// usually takes to post. Computed on read from synced rows, so every device gets the same value.

// The delay used while too few rows have both dates.
const int defaultPostingDelay = 5;
// The longest delay that is learned from the account's rows.
const int longestPostingDelay = 14;

// How many days after it was made a payment between accounts may arrive, such as the repayment of a card. It covers a few
// working days with a weekend and holidays in between (docs/features/balance-checks.md §5.6).
const int longestBooking = 10;

// How many rows with both dates the learned delay needs.
const int postingDelaySampleSize = 20;

// Returns the account's posting delay: the user's value when set; else the smallest whole number
// of days that covers 95 % of (booking − event) over `pairs`, clamped to 2–14; else the default while
// fewer than 20 pairs exist. `pairs` holds the event and booking dates of the account's statement
// and bank rows of the last 12 months that have both.
int postingDelay({int? userDays, required Iterable<(DateTime event, DateTime booking)> pairs}) {
  if (userDays != null) return userDays;
  List<int> gaps = [for ((DateTime, DateTime) p in pairs) max(0, dayGap(p.$1, p.$2))]..sort();
  if (gaps.length < postingDelaySampleSize) return defaultPostingDelay;
  int covering = gaps[(gaps.length * 0.95).ceil() - 1];
  return covering.clamp(2, longestPostingDelay);
}

// A complete import's period, for the posting states.
class CompletePeriod {
  const CompletePeriod(this.start, this.end, this.kind);
  // First and last covered day, inclusive.
  final DateTime start;
  final DateTime end;
  final ExternalSourceKind kind;
}

enum PostingState { none, awaiting, notConfirmed }

class PostingStatus {
  const PostingStatus(this.state, {this.expectedBy, this.coveredBy});
  final PostingState state;
  // Awaiting: the expected end of the next statement.
  final DateTime? expectedBy;
  // Not confirmed: psd2 when bank imports alone cover the posting window, else statement.
  final ExternalSourceKind? coveredBy;

  static const PostingStatus none = PostingStatus(PostingState.none);
}

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

// Returns whether the periods, one after another without a gap, cover every day from `from` to
// `to`.
bool periodsCover(Iterable<CompletePeriod> periods, DateTime from, DateTime to) {
  List<CompletePeriod> sorted = periods.toList()..sort((a, b) => a.start.compareTo(b.start));
  DateTime next = _day(from);
  DateTime last = _day(to);
  for (CompletePeriod p in sorted) {
    if (dayGap(next, _day(p.start)) > 0) break;
    if (dayGap(next, _day(p.end)) >= 0) next = _day(p.end).add(const Duration(days: 1));
    if (dayGap(last, next) > 0) return true;
  }
  return dayGap(last, next) > 0;
}

// Returns the posting state of an external transaction (§7.7). `confirmed` is true when it has a
// statement row or a booked bank row, which settles it. Otherwise it is not confirmed once complete
// imports cover every day from the event day to the event day plus the delay, and awaiting while a
// complete statement includes the event day but ends before the payment could have posted.
PostingStatus postingStatus({
  required DateTime eventDate,
  required int delay,
  required bool confirmed,
  required List<CompletePeriod> periods,
}) {
  if (confirmed || periods.isEmpty) return PostingStatus.none;
  DateTime e = _day(eventDate);
  DateTime windowEnd = e.add(Duration(days: delay));
  if (periodsCover(periods, e, windowEnd)) {
    bool bankAlone = periodsCover(
        periods.where((p) => p.kind == ExternalSourceKind.psd2), e, windowEnd);
    return PostingStatus(PostingState.notConfirmed,
        coveredBy: bankAlone ? ExternalSourceKind.psd2 : ExternalSourceKind.statement);
  }
  List<CompletePeriod> statements =
      periods.where((p) => p.kind == ExternalSourceKind.statement).toList();
  bool awaiting = statements.any((p) =>
      dayGap(_day(p.start), e) >= 0 && dayGap(e, _day(p.end)) >= 0 && dayGap(_day(p.end), windowEnd) > 0);
  if (!awaiting) return PostingStatus.none;
  DateTime lastEnd = statements.map((p) => _day(p.end)).reduce((a, b) => a.isAfter(b) ? a : b);
  return PostingStatus(PostingState.awaiting,
      expectedBy: DateTime(lastEnd.year, lastEnd.month + 1, lastEnd.day));
}
