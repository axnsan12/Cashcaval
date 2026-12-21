import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanDiagnosticsBundle.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/diagnosticsSheet.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The scan diagnostics (docs/diagnostics.md): the scans this phone recorded while they ran, with
// why rows were left out, and the ways to hand one to the developers. Nothing is recorded outside a
// scan, sessions are deleted after a few days, and nothing leaves the phone unless the user sends or
// saves a file from here.

// Returns the one-line verdict of a session for the list.
String scanVerdictLine(ScanSessionMeta meta) => switch (meta.verdict) {
      ScanSessionVerdict.ok => meta.rejected == 0
          ? "scan-verdict-ok".tr(args: [meta.rows.toString()])
          : "scan-verdict-ok-some".tr(args: [meta.rows.toString(), meta.rejected.toString()]),
      ScanSessionVerdict.noScreens => "scan-verdict-no-screens".tr(),
      ScanSessionVerdict.noRows => "scan-verdict-no-rows".tr(),
      ScanSessionVerdict.someUnparsed =>
        "scan-verdict-some-unparsed".tr(args: [meta.rejected.toString(), (meta.rows + meta.rejected).toString()]),
      ScanSessionVerdict.hidden => "scan-verdict-hidden".tr(args: [meta.appLabel ?? meta.package]),
      ScanSessionVerdict.templateFailed => "scan-verdict-template-failed".tr(),
    };

String scanRejectReasonText(ScanRejectReason reason) => switch (reason) {
      ScanRejectReason.noAmount => "scan-reason-no-amount".tr(),
      ScanRejectReason.twoAmounts => "scan-reason-two-amounts".tr(),
      ScanRejectReason.noCurrency => "scan-reason-no-currency".tr(),
      ScanRejectReason.unknownCurrency => "scan-reason-unknown-currency".tr(),
      ScanRejectReason.noDate => "scan-reason-no-date".tr(),
      ScanRejectReason.templateMismatch => "scan-reason-template-mismatch".tr(),
    };

String scanScreenVerdictText(String verdict) => switch (verdict) {
      "transactionList" => "scan-screen-transaction-list".tr(),
      "noList" => "scan-screen-no-list".tr(),
      "tooFewRows" => "scan-screen-too-few-rows".tr(),
      "mostRowsUnparsed" => "scan-screen-most-unparsed".tr(),
      "noDates" => "scan-screen-no-dates".tr(),
      "hidden" => "scan-screen-hidden".tr(),
      _ => verdict,
    };

String _when(BuildContext context, DateTime at) =>
    getWordedDateShort(at, includeYear: false) + ", " + getWordedTime(context.locale.toString(), at);

// The warning the confirmation sheet shows before a scan bundle can be sent, and the line to tick.
String scanDiagnosticsWarning() => "scan-diagnostics-warning".tr();
String scanDiagnosticsAcknowledgement() => "scan-diagnostics-understood".tr();

// Opens the confirmation sheet for a session, from the preview or the diagnostics page. Returns
// whether the user sent or saved the encrypted file.
Future<bool> sendScanDiagnostics(
  BuildContext context,
  ScanDiagnosticsStore store,
  String sessionId,
) async {
  Map<String, Object?>? session = await store.read(sessionId);
  if (session == null || !context.mounted) return false;
  DiagnosticsBundle bundle = scanDiagnosticsBundle(session);
  var result = await openSendToDevelopers(
    context,
    bundle: bundle,
    warning: scanDiagnosticsWarning(),
    acknowledgement: scanDiagnosticsAcknowledgement(),
  );
  return result != null && result.ok;
}

class ScanDiagnosticsPage extends StatefulWidget {
  const ScanDiagnosticsPage({required this.store, super.key});

  final ScanDiagnosticsStore store;

  @override
  State<ScanDiagnosticsPage> createState() => _ScanDiagnosticsPageState();
}

class _ScanDiagnosticsPageState extends State<ScanDiagnosticsPage> {
  List<ScanSessionMeta>? sessions;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    List<ScanSessionMeta> found = await widget.store.list();
    if (mounted) setState(() => sessions = found);
  }

  Future<void> open(ScanSessionMeta meta) async {
    await pushRoute(context, ScanSessionPage(store: widget.store, meta: meta));
    await load();
  }

  Future<void> clearAll() async {
    bool confirmed = false;
    await openPopup(
      context,
      icon: Icons.delete_outline,
      title: "scan-diagnostics-clear-title".tr(),
      description: "scan-diagnostics-clear-description".tr(),
      onSubmitLabel: "delete".tr(),
      onSubmit: () {
        confirmed = true;
        popRoute(context);
      },
      onCancelLabel: "cancel".tr(),
      onCancel: () => popRoute(context),
    );
    if (!confirmed) return;
    await widget.store.clear();
    await load();
  }

  @override
  Widget build(BuildContext context) {
    List<ScanSessionMeta> list = sessions ?? const [];
    return PageFramework(
      title: "scan-diagnostics".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
          child: TextFont(
            key: const ValueKey("scan-diagnostics-intro"),
            text: "scan-diagnostics-intro".tr(args: [widget.store.limits.maxAge.inDays.toString()]),
            fontSize: 14,
            maxLines: 8,
            textColor: externalSecondaryText(context),
          ),
        ),
        if (sessions != null && list.isEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 20),
            child: TextFont(
              key: const ValueKey("scan-diagnostics-empty"),
              text: "scan-diagnostics-empty".tr(),
              fontSize: 15,
              maxLines: 4,
              textAlign: TextAlign.center,
              textColor: externalSecondaryText(context),
            ),
          ),
        for (ScanSessionMeta meta in list)
          SettingsContainer(
            key: ValueKey("scan-session-" + meta.id),
            title: (meta.appLabel ?? meta.package) +
                (meta.appVersion == null ? "" : " " + meta.appVersion!) +
                " · " +
                _when(context, meta.startedAt),
            description: scanVerdictLine(meta),
            descriptionColor: meta.verdict == ScanSessionVerdict.ok ? null : Theme.of(context).colorScheme.error,
            icon: meta.flagged ? Icons.flag : Icons.bug_report_outlined,
            onTap: () => open(meta),
          ),
        if (list.isNotEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 18, 30),
            child: Button(
              key: const ValueKey("scan-diagnostics-clear"),
              label: "scan-diagnostics-clear".tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.tertiaryContainer,
              textColor: Theme.of(context).colorScheme.onTertiaryContainer,
              onTap: clearAll,
            ),
          ),
      ],
    );
  }
}

// One recorded scan: why rows were left out, what each screen was taken for and what Gemini's
// template attempts came to, with the actions that hand it to the developers.
class ScanSessionPage extends StatefulWidget {
  const ScanSessionPage({required this.store, required this.meta, super.key});

  final ScanDiagnosticsStore store;
  final ScanSessionMeta meta;

  @override
  State<ScanSessionPage> createState() => _ScanSessionPageState();
}

class _ScanSessionPageState extends State<ScanSessionPage> {
  Map<String, Object?>? session;
  bool flagged = false;

  @override
  void initState() {
    super.initState();
    flagged = widget.meta.flagged;
    load();
  }

  Future<void> load() async {
    Map<String, Object?>? read = await widget.store.read(widget.meta.id);
    if (mounted) setState(() => session = read);
  }

  Future<void> setFlag(bool value) async {
    setState(() => flagged = value);
    await widget.store.flag(widget.meta.id, value);
  }

  Future<void> exportPlain(BuildContext boxContext) async {
    Map<String, Object?>? current = session;
    if (current == null) return;
    await saveFile(
      boxContext: boxContext,
      dataStore: null,
      dataString: scanSessionPlainJson(current),
      fileName: "cashcaval-scan-${widget.meta.id}.json",
      successMessage: "scan-diagnostics-exported",
      errorMessage: "scan-diagnostics-export-failed",
    );
  }

  Future<void> delete() async {
    await widget.store.delete(widget.meta.id);
    if (mounted) popRoute(context);
  }

  List<Widget> reasons(Map<String, Object?> data) {
    List<ScanRejectionGroup> groups = scanRejectionGroups(data);
    if (groups.isEmpty) return const [];
    return [
      SettingsHeader(title: "scan-diagnostics-rejected".tr()),
      for (ScanRejectionGroup group in groups)
        ExternalCard(
          key: ValueKey("scan-reason-" + group.reason.name),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFont(
                text: "${group.count} × ${scanRejectReasonText(group.reason)}",
                fontSize: 15,
                fontWeight: FontWeight.bold,
                maxLines: 4,
              ),
              for (String example in group.examples)
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 4),
                  child: TextFont(
                    text: example,
                    fontSize: 13,
                    maxLines: 3,
                    textColor: externalSecondaryText(context),
                  ),
                ),
            ],
          ),
        ),
    ];
  }

  List<Widget> screens(Map<String, Object?> data) {
    Map<String, int> counts = scanScreenVerdictCounts(data);
    if (counts.isEmpty) return const [];
    return [
      SettingsHeader(title: "scan-diagnostics-screens".tr()),
      for (MapEntry<String, int> entry in counts.entries)
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 3),
          child: TextFont(
            text: "${entry.value} × ${scanScreenVerdictText(entry.key)}",
            fontSize: 14,
            maxLines: 3,
          ),
        ),
    ];
  }

  List<Widget> geminiAttempts(Map<String, Object?> data) {
    List<Map> attempts = [
      for (Object? event in (data["events"] as List?) ?? const [])
        if (event is Map && event["type"] == "gemini") (event["data"] as Map),
    ];
    if (attempts.isEmpty) return const [];
    return [
      SettingsHeader(title: "scan-diagnostics-gemini".tr()),
      for (Map attempt in attempts)
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 3),
          child: TextFont(
            text: attempt["passed"] == true
                ? "scan-diagnostics-gemini-passed".tr(args: ["${attempt["attempt"]}"])
                : "scan-diagnostics-gemini-failed".tr(args: ["${attempt["attempt"]}"]),
            fontSize: 14,
            maxLines: 3,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    ScanSessionMeta meta = widget.meta;
    Map<String, Object?>? data = session;
    return PageFramework(
      title: "scan-diagnostics-session".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: TextFont(
            text: (meta.appLabel ?? meta.package) +
                (meta.appVersion == null ? "" : " " + meta.appVersion!) +
                " · " +
                _when(context, meta.startedAt),
            fontSize: 14,
            maxLines: 3,
            textColor: externalSecondaryText(context),
          ),
        ),
        ExternalCard(
          key: const ValueKey("scan-session-verdict"),
          borderColor: meta.verdict == ScanSessionVerdict.ok ? null : Theme.of(context).colorScheme.error,
          child: TextFont(text: scanVerdictLine(meta), fontSize: 16, fontWeight: FontWeight.bold, maxLines: 4),
        ),
        if (data != null) ...[
          ...reasons(data),
          ...screens(data),
          ...geminiAttempts(data),
        ],
        SettingsHeader(title: "scan-diagnostics-share".tr()),
        SettingsContainerSwitch(
          key: const ValueKey("scan-session-flag"),
          title: "scan-diagnostics-flag".tr(),
          description: "scan-diagnostics-flag-description".tr(),
          icon: Icons.flag_outlined,
          initialValue: flagged,
          syncWithInitialValue: false,
          onSwitched: setFlag,
        ),
        SettingsContainer(
          key: const ValueKey("scan-session-send"),
          title: "diagnostics-send-to-developers".tr(),
          description: "scan-diagnostics-send-description".tr(),
          icon: Icons.send_outlined,
          onTap: () => sendScanDiagnostics(context, widget.store, meta.id),
        ),
        Builder(
          builder: (boxContext) => SettingsContainer(
            key: const ValueKey("scan-session-export"),
            title: "scan-diagnostics-export".tr(),
            description: "scan-diagnostics-export-description".tr(),
            icon: Icons.folder_open_outlined,
            onTap: data == null ? null : () => exportPlain(boxContext),
          ),
        ),
        SettingsContainer(
          key: const ValueKey("scan-session-delete"),
          title: "scan-diagnostics-delete".tr(),
          icon: Icons.delete_outline,
          isOutlined: true,
          onTap: delete,
        ),
        SizedBox(height: 30),
      ],
    );
  }
}
