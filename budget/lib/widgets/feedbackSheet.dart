import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/diagnostics/diagnosticsKey.dart' show diagnosticsEmail;
import 'package:budget/struct/feedback.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/iconButtonScaled.dart';
import 'package:budget/widgets/moreIcons.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/outlinedButtonStacked.dart' show OutlinedContainer;
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The ways to reach the developers: an email, or a public issue on GitHub. Each opens a draft that the user writes and
// sends there. The address shows with a button that copies it, for a phone without an email app and for a browser that
// doesn't open one.
class FeedbackSheet extends StatelessWidget {
  const FeedbackSheet({this.title, this.mailSubject = feedbackMailSubject, super.key});

  // Replaces the title "Feedback".
  final String? title;
  final String mailSubject;

  IconData icon(IconData outlined, IconData rounded) => appStateSettings["outlinedIcons"] == true ? outlined : rounded;

  double get cornerRadius => getPlatform() == PlatformOS.isIOS ? 10 : 15;

  // As large as the copy button, so that the icons at the end of the rows are in one column.
  Widget get externalLinkIcon => Padding(
        padding: const EdgeInsetsDirectional.all(10),
        child: Icon(icon(Icons.open_in_new_outlined, Icons.open_in_new_rounded)),
      );

  Future<void> sendMail(BuildContext context) async {
    bool opened = await openFeedbackMail(subject: mailSubject);
    if (!opened) {
      openSnackbar(
        SnackbarMessage(
          title: "feedback-no-email-app".tr(),
          icon: icon(Icons.email_outlined, Icons.email_rounded),
        ),
      );
      return;
    }
    // A browser doesn't tell whether an email app opened, so the address stays on the screen there.
    if (getPlatform() != PlatformOS.web && context.mounted) popRoute(context);
  }

  Future<void> openIssue(BuildContext context) async {
    bool opened = await openFeedbackIssue();
    if (opened && context.mounted) popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: title ?? "feedback".tr(),
      child: Column(
        children: [
          way(
            context,
            key: const ValueKey("feedback-email"),
            label: "diagnostics-send-by-mail".tr(),
            iconData: icon(Icons.email_outlined, Icons.email_rounded),
            detail: diagnosticsEmail,
            trailing: IconButtonScaled(
              key: const ValueKey("feedback-copy-address"),
              tooltip: "copy".tr(),
              iconData: icon(Icons.copy_outlined, Icons.copy_rounded),
              iconSize: 24,
              scale: 1,
              padding: const EdgeInsetsDirectional.all(10),
              onTap: () => copyToClipboard(diagnosticsEmail),
            ),
            onTap: () => sendMail(context),
          ),
          const SizedBox(height: 13),
          way(
            context,
            key: const ValueKey("feedback-github"),
            label: "feedback-github".tr(),
            iconData: MoreIcons.github,
            detail: "feedback-github-description".tr(),
            trailing: externalLinkIcon,
            onTap: () => openIssue(context),
          ),
          if (appStateSettings["showFAQAndHelpLink"] == true) ...[
            const SizedBox(height: 13),
            faqRow(context),
          ],
        ],
      ),
    );
  }

  Widget faqRow(BuildContext context) => Tappable(
        key: const ValueKey("feedback-faq"),
        color: appStateSettings["materialYou"]
            ? Theme.of(context).colorScheme.secondaryContainer
            : getColor(context, "canvasContainer"),
        borderRadius: cornerRadius,
        onTap: () => openUrl("https://cashcaval.cvjd.me/faq.html"),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 18, end: 6, top: 4, bottom: 4),
          child: Row(
            children: [
              Icon(icon(Icons.live_help_outlined, Icons.live_help_rounded)),
              const SizedBox(width: 15),
              Expanded(child: TextFont(text: "guide-and-faq".tr(), fontSize: 16, maxLines: 3)),
              externalLinkIcon,
            ],
          ),
        ),
      );

  // A card with an icon, what it does, and one detail. `trailing` is centered at its end.
  Widget way(
    BuildContext context, {
    required Key key,
    required String label,
    required IconData iconData,
    required String detail,
    required Widget trailing,
    required VoidCallback onTap,
  }) {
    return Tappable(
      key: key,
      color: Colors.transparent,
      borderRadius: cornerRadius,
      onTap: onTap,
      child: OutlinedContainer(
        borderRadius: cornerRadius,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 14, end: 4, top: 14, bottom: 14),
          child: Row(
            children: [
              Icon(iconData, size: 28, color: Theme.of(context).colorScheme.secondary),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: label, fontSize: 18, fontWeight: FontWeight.bold, maxLines: 3),
                    TextFont(
                      text: detail,
                      fontSize: 15,
                      maxLines: 3,
                      textColor: getColor(context, "black").withValues(alpha: 0.7),
                    ),
                  ],
                ),
              ),
              trailing,
            ],
          ),
        ),
      ),
    );
  }
}
