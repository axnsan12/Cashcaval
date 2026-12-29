import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/scanScreensPage.dart';
import 'package:budget/pages/external/scanTemplateEditing.dart';
import 'package:budget/struct/ai/aiSettings.dart' show AiFeature;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/diagnostics/diagnosticsBundle.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanDiagnosticsBundle.dart';
import 'package:budget/struct/external/scan/scanRows.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scan/scanTemplateSession.dart' show scanTemplateAttempts, scanTemplateOfAttempt;
import 'package:budget/struct/external/scan/templateInterpreter.dart';
import 'package:budget/widgets/aiFeatureGate.dart';
import 'package:budget/widgets/diagnosticsSheet.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The scan diagnostics (docs/diagnostics.md): the scans this phone recorded while they ran, with
// why rows were left out, and the ways to hand one to the developers. Nothing is recorded outside a
// scan, sessions are deleted after a few days unless the user marks them, and nothing leaves the phone
// unless the user sends or saves a file from here.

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
      ScanRejectReason.dateLanguage => "scan-reason-date-language".tr(),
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

// Returns when a scan ran: "Dec 14, 10:02".
String scanSessionTime(BuildContext context, DateTime at) =>
    getWordedDateShort(at, includeYear: false) + ", " + getWordedTime(context.locale.toString(), at);

// Returns the app of a session, its version and when the scan ran.
String _sessionName(BuildContext context, ScanSessionMeta meta) =>
    (meta.appLabel ?? meta.package) +
    (meta.appVersion == null ? "" : " " + meta.appVersion!) +
    " · " +
    scanSessionTime(context, meta.startedAt);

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
            maxLines: 14,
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
            title: _sessionName(context, meta),
            description: scanVerdictLine(meta),
            descriptionColor: meta.verdict == ScanSessionVerdict.ok ? null : Theme.of(context).colorScheme.error,
            icon: meta.flagged ? Icons.flag : Icons.bug_report_outlined,
            onTap: () => open(meta),
          ),
      ],
    );
  }
}

// One recorded scan: its screens, the template editor on it, why rows were left out, what each screen was
// taken for and what Gemini's template attempts came to, with the actions that hand it to the developers.
class ScanSessionPage extends StatefulWidget {
  const ScanSessionPage({required this.store, required this.meta, super.key});

  final ScanDiagnosticsStore store;
  final ScanSessionMeta meta;

  @override
  State<ScanSessionPage> createState() => _ScanSessionPageState();
}

class _ScanSessionPageState extends State<ScanSessionPage> {
  Map<String, Object?>? session;
  // The recording was read, or turned out to be gone or cut off.
  bool loaded = false;
  // The source that the scan was started for, whose template can be tried on it. Null when the recording names
  // none, or when the source is gone or reads another app now.
  (ExternalSource, ExternalAccount)? scanned;
  bool flagged = false;
  // What the list knows of the recording. Asking AI for a template can change its verdict.
  late ScanSessionMeta meta = widget.meta;
  // AI is being asked for a template.
  bool asking = false;

  @override
  void initState() {
    super.initState();
    flagged = widget.meta.flagged;
    load();
  }

  Future<void> load() async {
    Map<String, Object?>? read = await widget.store.read(widget.meta.id);
    String? sourcePk = widget.meta.sourcePk;
    (ExternalSource, ExternalAccount)? found =
        sourcePk == null ? null : await scanSourceOfApp(database, sourcePk, widget.meta.package);
    if (!mounted) return;
    setState(() {
      session = read;
      scanned = found;
      loaded = true;
    });
  }

  Future<void> openScreens(Map<String, Object?> data) => openScanScreens(
        context,
        snapshots: scanSnapshotsOfSession(data),
        readings: scanReadingsOfSession(data),
        source: _sessionName(context, widget.meta),
        dropped: scanScreenCounts(data).dropped,
      );

  Future<void> editTemplate(ExternalSource source, ExternalAccount account) => editScanTemplateOfSource(
        context,
        account: account,
        source: source,
        store: widget.store,
        sessionId: widget.meta.id,
      );

  // Asks AI for a template for this recording, then reads the recording again, which holds the attempts.
  Future<void> askAi(ExternalSource source, ExternalAccount account) async {
    if (asking) return;
    setState(() => asking = true);
    try {
      await askAiForTemplateOfSource(
        context,
        account: account,
        source: source,
        store: widget.store,
        sessionId: meta.id,
      );
      ScanSessionMeta? found = (await widget.store.list()).where((s) => s.id == meta.id).firstOrNull;
      if (!mounted) return;
      if (found != null) setState(() => meta = found);
      await load();
    } finally {
      if (mounted) setState(() => asking = false);
    }
  }

  // The screens of the recording, and for the source of the scan the way to ask AI for a template and the
  // template editor.
  List<Widget> tools(Map<String, Object?> data) {
    int screens = scanScreenCounts(data).kept;
    return [
      SettingsContainer(
        key: const ValueKey("scan-session-screens"),
        title: "scan-screens".tr(),
        description: screens == 0 ? "scan-screens-none".tr() : externalCount("scan-screens-count", screens),
        icon: externalIcon(Icons.account_tree_outlined, Icons.account_tree_rounded),
        onTap: screens == 0 ? null : () => openScreens(data),
      ),
      if (screens > 0)
        if (scanned case (ExternalSource source, ExternalAccount account)) ...[
          AiFeatureBuilder(
            feature: AiFeature.appScan,
            builder: (context, shown) => !shown
                ? SizedBox.shrink()
                : SettingsContainer(
                    key: const ValueKey("scan-session-ask-ai"),
                    title: "scan-template-ask".tr(),
                    description: account.name,
                    icon: externalIcon(Icons.auto_awesome_outlined, Icons.auto_awesome_rounded),
                    onTap: asking ? null : () => askAi(source, account),
                  ),
          ),
          SettingsContainer(
            key: const ValueKey("scan-session-template"),
            title: "scan-diagnostics-template".tr(),
            description: account.name,
            icon: externalIcon(Icons.rule_outlined, Icons.rule_rounded),
            onTap: () => editTemplate(source, account),
          ),
        ],
    ];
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
      ExternalSectionHeader(title: "scan-diagnostics-rejected".tr()),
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
      ExternalSectionHeader(title: "scan-diagnostics-screens".tr()),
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

  // The attempts at a template. One that holds a template opens it in the editor.
  List<Widget> aiAttempts(Map<String, Object?> data) {
    List<Map> attempts = scanTemplateAttempts(data);
    if (attempts.isEmpty) return const [];
    return [
      ExternalSectionHeader(title: "scan-diagnostics-gemini".tr()),
      for (int i = 0; i < attempts.length; i++) aiAttempt(i, attempts[i]),
    ];
  }

  Widget aiAttempt(int index, Map attempt) {
    bool passed = attempt["passed"] == true;
    String text = (passed ? "scan-diagnostics-gemini-passed" : "scan-diagnostics-gemini-failed")
        .tr(args: ["${attempt["attempt"]}"]);
    ScanTemplate? template = scanTemplateOfAttempt(attempt);
    if (template != null) {
      if (scanned case (ExternalSource source, ExternalAccount account)) {
        return SettingsContainer(
          key: ValueKey("scan-session-attempt-$index"),
          title: text,
          icon: externalIcon(Icons.rule_outlined, Icons.rule_rounded),
          onTap: () => editAiTemplateOfSource(
            context,
            account: account,
            source: source,
            store: widget.store,
            sessionId: meta.id,
            template: template,
            passed: passed,
          ),
        );
      }
    }
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 3),
      child: TextFont(text: text, fontSize: 14, maxLines: 3),
    );
  }

  @override
  Widget build(BuildContext context) {
    Map<String, Object?>? data = session;
    return PageFramework(
      title: "scan-diagnostics-session".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: TextFont(
            text: _sessionName(context, meta),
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
        if (loaded && data == null)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
            child: TextFont(
              key: const ValueKey("scan-session-unreadable"),
              text: "scan-diagnostics-unreadable".tr(),
              fontSize: 14,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
          ),
        if (data != null) ...[
          ...tools(data),
          ...reasons(data),
          ...screens(data),
          ...aiAttempts(data),
        ],
        // A recording that can't be read can only be deleted.
        if (!loaded || data != null) ...[
          ExternalSectionHeader(title: "scan-diagnostics-share".tr()),
          SettingsContainerSwitch(
            key: const ValueKey("scan-session-flag"),
            title: "scan-diagnostics-flag".tr(),
            description: "scan-diagnostics-flag-description".tr(args: [
              widget.store.limits.maxAge.inDays.toString(),
              (widget.store.limits.maxTotalBytes >> 20).toString(),
            ]),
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
            onTap: data == null ? null : () => sendScanDiagnostics(context, widget.store, meta.id),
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
        ],
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 6),
          child: SettingsContainer(
            key: const ValueKey("scan-session-delete"),
            title: "scan-diagnostics-delete".tr(),
            icon: Icons.delete_outline,
            isOutlined: true,
            onTap: delete,
          ),
        ),
        SizedBox(height: 30),
      ],
    );
  }
}
