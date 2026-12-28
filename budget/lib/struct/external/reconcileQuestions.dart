import 'package:budget/struct/ai/aiRequest.dart';
import 'package:budget/struct/external/reconcileFits.dart';
import 'package:budget/struct/external/reconcileLookup.dart';

// The yes/no questions about rows whose numbers fit, for a decision model (docs/features/external-accounts.md §7.8,
// "Who judges what"). The model gets each fit with its rows and says how likely they belong together. It answers every
// question, and the same one alike each time, which a text model that reports a whole list doesn't.

// What all the questions are about. `owner` is the user's own name as the texts show it, or null when no bank row has it.
String reconcileQuestionsAbout(String? owner) => """
A user keeps a budgeting app next to their bank accounts. They type each payment themselves, with a short title: what was bought, the shop, or a person's name. Titles can be in any language, often Romanian or English. The app has found rows whose amounts fit, which is often chance, so the texts decide.

Each question shows such rows with their account, date, amount and text. IDs that start with b are the bank's rows, those with a and o are the user's transactions in the app, and those with i are items of a receipt.

${owner == null ? "" : "The bank prints the user's own name when the user moves money between their own accounts: $owner. "}The app shows such a move as a transfer, with both accounts in brackets: "Card Transfer Out [Card → Savings]". Names of other people and long numbers can be replaced, the same way in every text.""";

// A longer way between two rows than this is a month that the user mistyped, or chance.
const int _wrongMonthDays = 12;

// Returns the question whether the rows of `fit` belong together. `line` and `rows` are what the texts show of them.
AiQuestion reconcileQuestion(String id, ReconcileFit fit, {required String line, required List<String> rows}) {
  bool ofBank = fit.evidence.any((row) => row.source == LookupSource.bank);
  var (String ask, String yes, String no) = switch (fit.kind) {
    FindingKind.samePayment when fit.entries.any((row) => row.route != null) => (
        "Is the bank's side of this transfer in these rows?",
        "The bank's text names the user, one of the accounts in the brackets, or cash or an exchange. The user can have "
            "typed a day or a month that is off",
        "The bank's text names a shop, another person, interest, or a term deposit that the bank opened or closed",
      ),
    FindingKind.samePayment when fit.entries.length > 1 => (
        "The amounts add up exactly. Did the user type one receipt of this shop as these transactions?",
        "At least one title names the shop or something that it sells, and the others can have been bought on the same "
            "receipt",
        "None of the titles has anything to do with this shop",
      ),
    FindingKind.samePayment when fit.daysApart > _wrongMonthDays => (
        "The user can have typed the wrong month, so leave the days aside. Do the title and the bank's text fit each "
            "other?",
        "The title names the shop, the person or the kind of the bank's row, or something that this shop or service "
            "sells. It can be in another language",
        "The title names something that has nothing to do with the bank's text",
      ),
    FindingKind.samePayment => (
        "Are the bank's rows and the app's transactions the same payment?",
        "The title names the shop, the person or the kind of the bank's row, such as interest or a fee, or it names "
            "something that this shop or service sells. It can be in another language, and the user can have typed the "
            "wrong month",
        "The title names something that has nothing to do with the bank's text",
      ),
    FindingKind.duplicate => (
        "Did the user type one payment twice?",
        "Both titles can be the same purchase, and the bank has fewer rows of this amount than the app has transactions",
        "The titles name two different purchases, or the bank has a row for each",
      ),
    FindingKind.otherAccount => (
        "Did the user type this payment of the bank under another account?",
        "The title names the shop, the person or something that is sold there",
        "The title names something else, or it is a transfer between two other accounts",
      ),
    FindingKind.refund => (
        "Did this money come back for this purchase?",
        "The bank's text names the shop of the purchase or a payment service, or says that something was returned",
        "The money came from a person, from the user, or from another shop",
      ),
    FindingKind.passThrough when fit.evidence.isEmpty => (
        "Was this payment cancelled or given back?",
        "The rows name the same shop or person, once with money out and once with money in",
        "The rows name different shops or people",
      ),
    FindingKind.passThrough => (
        ofBank
            ? "The last row is the other side of one of these rows, in another account of the user. Did the money only pass "
                "through the account of the other rows?"
            : "The last row is a transfer that the user typed from one account to another. Did its money go through the "
                "bank account of the other rows on the way?",
        "The bank names the user on one row. The others are how the money left or came: a cash withdrawal, which banks "
            "print as a street, a mall or an office with the card's number, or another transfer",
        "The bank names no row with the user, or the rows are a purchase and its refund",
      ),
    FindingKind.transfer => (
        "Are these two rows one transfer between two accounts of the user?",
        "Both texts name the user or the other account",
        "One of the texts names a term deposit, interest, a shop or another person",
      ),
  };
  return AiQuestion(id: id, text: "$line\n${rows.join("\n")}\n$ask", yes: yes, no: no);
}
