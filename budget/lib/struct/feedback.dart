import 'package:budget/functions.dart' show openUrl;
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart' show DiagnosticsEnvironment;
import 'package:budget/struct/diagnostics/diagnosticsDelivery.dart' show diagnosticsMailtoUri;
import 'package:budget/struct/external/statementDiagnostics.dart' show currentDiagnosticsEnvironment;
import 'package:url_launcher/url_launcher.dart';

// Feedback goes to the developers by email, or to Cashcaval's public issues on GitHub. The app only opens a draft:
// the user writes the text there, sees everything the draft holds, and sends it.

const String feedbackMailSubject = "Cashcaval feedback";
const String iconSuggestionMailSubject = "Cashcaval icon suggestion";

// Returns what both drafts hold: the app version and the platform, in English for the developers. Some apps put the
// cursor at the start of a draft and others at its end, so there are empty lines for the user's text at both.
String feedbackDraft({DiagnosticsEnvironment? environment, String lineBreak = "\n"}) {
  DiagnosticsEnvironment env = environment ?? currentDiagnosticsEnvironment();
  return ["", "", "App version: ${env.versionLabel}", "Platform: ${env.platform}", "", ""].join(lineBreak);
}

// A mailto: link writes a line break as CR LF (RFC 6068).
Uri feedbackMailUri({String subject = feedbackMailSubject, DiagnosticsEnvironment? environment}) =>
    diagnosticsMailtoUri(
      subject: subject,
      body: feedbackDraft(environment: environment, lineBreak: "\r\n"),
    );

Uri feedbackIssueUri({DiagnosticsEnvironment? environment}) => Uri.https(
      "github.com",
      "/axnsan12/Cashcaval/issues/new",
      {"body": feedbackDraft(environment: environment)},
    );

// Opens a draft in the user's email app. Only email apps handle a mailto: link. Returns false when there is none. A
// browser doesn't tell, so on the web the answer is true even when nothing opened.
Future<bool> openFeedbackMail({String subject = feedbackMailSubject}) async {
  try {
    return await launchUrl(feedbackMailUri(subject: subject));
  } catch (_) {
    return false;
  }
}

Future<bool> openFeedbackIssue() => openUrl(feedbackIssueUri().toString());
