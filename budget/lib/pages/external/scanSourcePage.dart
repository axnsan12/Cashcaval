import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceLineRow.dart' show slateBlue;
import 'package:budget/pages/external/externalAccountCards.dart' show ExternalFact, externalSecondaryText;
import 'package:budget/pages/external/externalTransactionPage.dart' show externalDateText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/restrictedSettingsHint.dart';
import 'package:budget/pages/external/scanAppIcon.dart';
import 'package:budget/pages/external/scanDiagnosticsPage.dart';
import 'package:budget/pages/external/scanPreviewPage.dart';
import 'package:budget/pages/external/scanTemplateEditing.dart';
import 'package:budget/pages/external/unlinkSheets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/cleanSlates.dart' show dayToScanBackTo;
import 'package:budget/struct/external/scan/classifier.dart';
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/struct/external/scan/scanDiagnostics.dart';
import 'package:budget/struct/external/scan/scanRun.dart';
import 'package:budget/struct/external/scan/scanSource.dart';
import 'package:budget/struct/external/scannedDays.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/textSearch.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/recognizedLanguagesSetting.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;

// The scan source of an account (EA-18, EA-19): the disclosure that comes before Android's
// settings open, turning the service on, choosing the app and running a scan. The page is both the
// setup and the source's page. A source is added when the user chooses an app.

// The device setting that records the user read the disclosure.
const String scanConsentSetting = "scanDisclosureAccepted";

bool hasScanConsent() => sharedPreferences.getBool(scanConsentSetting) == true;

// The status line of a scan source on the account page.
String scanSourceStatusLine(ExternalSource source, ExternalImport? lastImport) {
  ScanSourceConfig config = ScanSourceConfig.of(database.externalAccountsDao.configOf(source));
  if (!config.hasApp) return "scan-source-no-app".tr();
  if (source.paused) return "notification-source-paused".tr();
  String app = config.appLabel ?? config.package!;
  if (lastImport == null) return "scan-source-never".tr(args: [app]);
  return "scan-source-last".tr(args: [app, getWordedDateShort(lastImport.dateTimeModified ?? lastImport.periodEnd, includeYear: false)]);
}

// Opens the scan setup of an account. Returns whether a scan was imported.
Future<bool> openScanSetup(BuildContext context, ExternalAccount account) async {
  dynamic imported = await pushRoute(context, ScanSourcePage(account: account));
  return imported == true;
}

// Opens the page of an existing scan source. Returns whether a scan was imported.
Future<bool> openScanSource(BuildContext context, ExternalSource source) async {
  ExternalAccount? account = await database.externalAccountsDao.getAccount(source.externalAccountFk);
  if (account == null || !context.mounted) return false;
  return openScanSetup(context, account);
}

class ScanSourcePage extends StatefulWidget {
  const ScanSourcePage({required this.account, super.key});

  final ExternalAccount account;

  @override
  State<ScanSourcePage> createState() => _ScanSourcePageState();
}

class _ScanSourcePageState extends State<ScanSourcePage> with WidgetsBindingObserver {
  ScanBridge get bridge => scanBridge;
  ScanServiceStatus? status;
  // The day that the scan has to scroll back to, for the clean slate. Null when nothing is missing.
  DateTime? scanBackTo;
  ExternalSource? source;
  ScanDiagnosticsStore? store;
  bool consent = hasScanConsent();
  ScanRun? run;
  // A start waits for the service's process.
  bool starting = false;
  bool finishing = false;
  bool imported = false;
  StoredScanTemplate? template;
  // The apps to choose from. Only this page keeps them, and it reads them again after the user returns to
  // Cashcaval, because apps can be installed or removed meanwhile.
  Future<List<ScanApp>>? apps;

  ExternalAccountsDao get dao => database.externalAccountsDao;
  ScanSourceConfig get config =>
      source == null ? const ScanSourceConfig() : ScanSourceConfig.of(dao.configOf(source!));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    run?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    apps = null;
    refreshStatus();
    run?.collect();
  }

  Future<void> load() async {
    ScanDiagnosticsStore opened = await openScanDiagnosticsStore();
    ExternalSource? found = (await dao.getSources(widget.account.externalAccountPk))
        .where((s) => s.kind == ExternalSourceKind.scan)
        .firstOrNull;
    StoredScanTemplate? stored = found == null ? null : await scanTemplateOfSource(database, found);
    ScanServiceStatus current = await bridge.status();
    DateTime? day = await dayToScanBackTo(database, widget.account.externalAccountPk);
    if (!mounted) return;
    setState(() {
      scanBackTo = day;
      store = opened;
      source = found;
      template = stored;
      status = current;
    });
    prepareApps();
  }

  Future<void> refreshStatus() async {
    ScanServiceStatus current = await bridge.status();
    if (!mounted) return;
    setState(() => status = current);
    prepareApps();
  }

  Future<List<ScanApp>> loadApps() {
    Future<List<ScanApp>>? kept = apps;
    if (kept != null) return kept;
    Future<List<ScanApp>> loading = bridge.launchableApps();
    apps = loading;
    // After a failure, the next request asks Android again.
    loading.then<void>((_) {}, onError: (_) {
      if (identical(apps, loading)) apps = null;
    });
    return loading;
  }

  // Loads the apps ahead of the tap while no app is chosen, because choosing one is then the next step.
  void prepareApps() {
    if (consent && status?.enabled == true && !config.hasApp) loadApps();
  }

  Future<void> turnOn() async {
    await sharedPreferences.setBool(scanConsentSetting, true);
    setState(() => consent = true);
    await bridge.openAccessibilitySettings();
  }

  Future<ExternalSource> ensureSource() async {
    ExternalSource? current = source;
    if (current != null) return current;
    ExternalSource created = await dao.sourceOfKind(
      widget.account.externalAccountPk,
      ExternalSourceKind.scan,
      label: "external-source-scan".tr(),
    );
    setState(() => source = created);
    return created;
  }

  Future<void> chooseApp() async {
    dynamic picked = await openBottomSheet(context, ScanAppPickerSheet(apps: loadApps()));
    if (picked is! ScanApp) return;
    ExternalSource current = await ensureSource();
    if (config.package != picked.package) {
      await dao.setSourceConfig(current.externalSourcePk, "templatePk", null);
      await dao.setSourceConfig(current.externalSourcePk, scannedDaysKey, null);
    }
    await dao.setSourceConfig(current.externalSourcePk, "package", picked.package);
    await dao.setSourceConfig(current.externalSourcePk, "appLabel", picked.label);
    ExternalSource? updated = await dao.getSource(current.externalSourcePk);
    StoredScanTemplate? stored = updated == null ? null : await scanTemplateOfSource(database, updated);
    if (mounted) {
      setState(() {
        source = updated;
        template = stored;
      });
    }
  }

  ScanContext scanContext() => scanContextOfAccount(context, widget.account);

  Future<void> startScan() async {
    ExternalSource? current = source;
    if (current == null || !config.hasApp || run != null || starting) return;
    starting = true;
    ScanRun started = ScanRun(
      package: config.package!,
      sourcePk: current.externalSourcePk,
      appLabel: config.appLabel,
      context: scanContext(),
      labels: ScanOverlayLabels(
        reading: "scan-overlay-reading".tr(),
        rows: "scan-overlay-rows".tr(),
        done: "scan-overlay-done".tr(),
      ),
      template: template?.template,
      templateId: template?.pk,
      cashcavalVersion: packageInfoGlobal?.version,
      bridge: bridge,
    );
    try {
      await started.start();
    } on PlatformException catch (e) {
      openSnackbar(SnackbarMessage(
        title: e.code == "not_enabled" ? "scan-service-off".tr() : "an-error-occured".tr(),
        icon: Icons.warning_outlined,
      ));
      refreshStatus();
      return;
    } finally {
      starting = false;
    }
    if (!mounted) {
      await started.cancel();
      return;
    }
    setState(() => run = started);
    started.done.then((_) => finishScan());
  }

  Future<void> finishScan() async {
    ScanRun? current = run;
    if (current == null || finishing || current.finished) return;
    setState(() => finishing = true);
    ScanRunResult result;
    ScanDiagnosticsStore diagnostics;
    try {
      result = await current.finish();
      diagnostics = store ?? await openScanDiagnosticsStore();
      await diagnostics.save(result.recorder, result.outcome);
    } catch (_) {
      // A run that has not finished stays, so Finish can be tapped again.
      if (mounted) {
        setState(() {
          if (current.finished) run = null;
          finishing = false;
        });
        openSnackbar(SnackbarMessage(title: "an-error-occured".tr(), icon: Icons.warning_outlined));
      }
      return;
    }
    if (!mounted) return;
    ExternalSource? scanSource = source;
    setState(() {
      run = null;
      finishing = false;
    });
    if (scanSource == null) return;
    dynamic done = await pushRoute(
      context,
      ScanPreviewPage(
        account: widget.account,
        source: scanSource,
        result: result,
        scanContext: scanContext(),
        store: diagnostics,
        template: template,
        appVersion: current.appVersion,
        scanBackTo: scanBackTo,
      ),
    );
    if (done == true) imported = true;
    await load();
  }

  Future<void> cancelScan() async {
    await run?.cancel();
    if (mounted) setState(() => run = null);
  }

  Future<void> setPaused(bool paused) async {
    ExternalSource? current = source;
    if (current == null) return;
    ExternalSource updated = current.copyWith(paused: paused);
    await dao.updateSource(updated);
    if (mounted) setState(() => source = updated);
  }

  // Opens the template editor on the latest recorded scan of this source's app.
  Future<void> editTemplate() async {
    ExternalSource? current = source;
    if (current == null) return;
    ScanDiagnosticsStore diagnostics = store ?? await openScanDiagnosticsStore();
    if (!mounted) return;
    await editScanTemplateOfSource(context, account: widget.account, source: current, store: diagnostics);
    await load();
  }

  // Opens the recorded scans. The template can change there.
  Future<void> openDiagnostics() async {
    await pushRoute(context, ScanDiagnosticsPage(store: store!));
    await load();
  }

  Future<void> remove() async {
    ExternalSource? current = source;
    if (current == null) return;
    bool removed = await openRemoveSourceSheet(context, current);
    if (removed && mounted) popRoute(context, imported);
  }

  // The disclosure (EA-18): what the scan reads, what it does not read and where the data goes. It
  // comes before Android's settings open.
  Widget disclosure(BuildContext context) {
    return ExternalCard(
      key: const ValueKey("scan-disclosure"),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(text: "scan-disclosure-title".tr(), fontSize: 17, fontWeight: FontWeight.bold, maxLines: 3),
          SizedBox(height: 8),
          const _DisclosureText(),
          SizedBox(height: 12),
          Button(
            key: const ValueKey("scan-disclosure-turn-on"),
            label: "scan-disclosure-turn-on".tr(),
            expandedLayout: true,
            onTap: turnOn,
          ),
          SizedBox(height: 8),
          Button(
            key: const ValueKey("scan-disclosure-not-now"),
            label: "scan-disclosure-not-now".tr(),
            expandedLayout: true,
            color: Theme.of(context).colorScheme.tertiaryContainer,
            textColor: Theme.of(context).colorScheme.onTertiaryContainer,
            onTap: () => popRoute(context, false),
          ),
        ],
      ),
    );
  }

  // Shows the text of the disclosure again, to a user who agreed to it. It asks for nothing.
  Future<void> readDisclosure() => openBottomSheet(
        context,
        PopupFramework(title: "scan-disclosure-title".tr(), child: const _DisclosureText()),
      );

  // Shown once the user accepted the disclosure and the service is still off: where to switch it on,
  // and on Android 13 and later where "Allow restricted settings" is.
  Widget serviceOff(BuildContext context) {
    return ExternalCard(
      key: const ValueKey("scan-service-off"),
      borderColor: Theme.of(context).colorScheme.error,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(text: "scan-service-off".tr(), fontSize: 16, fontWeight: FontWeight.bold, maxLines: 3),
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4, bottom: 8),
            child: TextFont(
              text: "scan-service-off-description".tr(),
              fontSize: 13,
              maxLines: 6,
              textColor: externalSecondaryText(context),
            ),
          ),
          Button(
            key: const ValueKey("scan-open-accessibility"),
            label: "scan-open-accessibility".tr(),
            expandedLayout: true,
            onTap: bridge.openAccessibilitySettings,
          ),
          const RestrictedSettingsHint(),
        ],
      ),
    );
  }

  Widget scanning(BuildContext context) {
    ScanRun active = run!;
    return ExternalCard(
      key: const ValueKey("scan-running"),
      borderColor: Theme.of(context).colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ValueListenableBuilder<int>(
            valueListenable: active.rows,
            builder: (context, rows, _) => TextFont(
              text: "scan-running".tr(args: [config.appLabel ?? "", rows.toString()]),
              fontSize: 16,
              fontWeight: FontWeight.bold,
              maxLines: 3,
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 4, bottom: 10),
            child: TextFont(
              text: "scan-running-description".tr(),
              fontSize: 13,
              maxLines: 6,
              textColor: externalSecondaryText(context),
            ),
          ),
          Button(
            key: const ValueKey("scan-finish"),
            label: "scan-finish".tr(),
            expandedLayout: true,
            disabled: finishing,
            onTap: finishScan,
          ),
          SizedBox(height: 8),
          Button(
            key: const ValueKey("scan-cancel"),
            label: "cancel".tr(),
            expandedLayout: true,
            color: Theme.of(context).colorScheme.tertiaryContainer,
            textColor: Theme.of(context).colorScheme.onTertiaryContainer,
            disabled: finishing,
            onTap: cancelScan,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ScanServiceStatus? current = status;
    bool ready = current != null && current.supported && current.enabled;
    List<Widget> body;
    if (current == null) {
      body = const [];
    } else if (!current.supported) {
      body = [
        ExternalCard(
          key: const ValueKey("scan-unsupported"),
          child: TextFont(text: "scan-android-only".tr(), fontSize: 15, maxLines: 4),
        ),
      ];
    } else if (!consent) {
      body = [disclosure(context)];
    } else {
      body = [
        if (run != null) scanning(context),
        if (!ready) serviceOff(context),
        ExternalSectionHeader(title: "scan-app".tr()),
        SettingsContainer(
          key: const ValueKey("scan-choose-app"),
          title: config.hasApp ? (config.appLabel ?? config.package!) : "scan-choose-app".tr(),
          description: config.hasApp ? config.package : "scan-choose-app-description".tr(),
          icon: Icons.apps_outlined,
          onTap: ready && run == null ? chooseApp : null,
        ),
        if (config.hasApp)
          SettingsContainer(
            key: const ValueKey("scan-template"),
            title: "scan-template".tr(),
            description: template == null
                ? "scan-template-none".tr()
                : (template!.origin == ExternalTemplateOrigin.gemini ? "scan-template-gemini" : "scan-template-user")
                    .tr(args: [template!.appVersion ?? "?"]),
            icon: Icons.rule_outlined,
            onTap: editTemplate,
            afterWidget: Icon(Icons.edit_outlined, size: 20, color: externalSecondaryText(context)),
          ),
        if (config.hasApp) const RecognizedLanguagesSetting(key: ValueKey("scan-recognized-languages")),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 18, 6),
          child: Button(
            key: const ValueKey("scan-start"),
            label: "scan-start".tr(),
            expandedLayout: true,
            disabled: !ready || !config.hasApp || run != null,
            onTap: startScan,
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
          child: TextFont(
            text: "scan-start-description".tr(),
            fontSize: 13,
            maxLines: 4,
            textColor: externalSecondaryText(context),
          ),
        ),
        if (scanBackTo != null)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
            child: ExternalFact(
              key: const ValueKey("scan-back-to"),
              icon: externalIcon(Icons.flag_outlined, Icons.flag_rounded),
              color: slateBlue(context),
              text: "scan-back-to".tr(args: [externalDateText(scanBackTo!)]),
            ),
          ),
        ExternalSectionHeader(title: "notification-source-manage".tr()),
        SettingsContainer(
          key: const ValueKey("scan-disclosure-again"),
          title: "scan-disclosure-title".tr(),
          description: "scan-disclosure-again-description".tr(),
          icon: Icons.privacy_tip_outlined,
          onTap: readDisclosure,
        ),
        SettingsContainer(
          key: const ValueKey("scan-diagnostics-link"),
          title: "scan-diagnostics".tr(),
          description: "scan-diagnostics-description".tr(),
          icon: Icons.bug_report_outlined,
          onTap: store == null ? null : openDiagnostics,
        ),
        if (source != null) ...[
          SettingsContainerSwitch(
            key: const ValueKey("scan-pause"),
            title: "notification-source-pause".tr(),
            description: "scan-pause-description".tr(),
            icon: Icons.pause_circle_outline,
            initialValue: source!.paused,
            onSwitched: setPaused,
          ),
          RemoveSourceRow(key: const ValueKey("scan-remove"), onTap: remove),
        ],
        SizedBox(height: 30),
      ];
    }
    return PageFramework(
      title: "external-source-scan".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      onBackButton: () => popRoute(context, imported),
      onDragDownToDismiss: () => popRoute(context, imported),
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: AccountText(
            text: shadowAccountText(context, widget.account),
            fontSize: 14,
            maxLines: 3,
            textColor: externalSecondaryText(context),
          ),
        ),
        ...body,
      ],
    );
  }
}

// What the scan reads, what it does not read and where the data goes.
class _DisclosureText extends StatelessWidget {
  const _DisclosureText();

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DisclosureLine(
            icon: Icons.visibility_outlined,
            title: "scan-disclosure-reads".tr(),
            text: "scan-disclosure-reads-description".tr(),
          ),
          _DisclosureLine(
            icon: Icons.visibility_off_outlined,
            title: "scan-disclosure-not-reads".tr(),
            text: "scan-disclosure-not-reads-description".tr(),
          ),
          _DisclosureLine(
            icon: Icons.phone_android_outlined,
            title: "scan-disclosure-goes".tr(),
            text: "scan-disclosure-goes-description".tr(),
          ),
        ],
      );
}

class _DisclosureLine extends StatelessWidget {
  const _DisclosureLine({required this.icon, required this.title, required this.text});

  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: Theme.of(context).colorScheme.secondary),
          SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFont(text: title, fontSize: 14.5, fontWeight: FontWeight.bold, maxLines: 3),
                TextFont(text: text, fontSize: 13.5, maxLines: 10, textColor: externalSecondaryText(context)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// Lists the apps the phone can launch, with a search field. Shows a loading indicator until `apps`
// arrive. Pops the chosen app.
class ScanAppPickerSheet extends StatefulWidget {
  const ScanAppPickerSheet({required this.apps, super.key});

  final Future<List<ScanApp>> apps;

  @override
  State<ScanAppPickerSheet> createState() => _ScanAppPickerSheetState();
}

class _ScanAppPickerSheetState extends State<ScanAppPickerSheet> {
  String query = "";

  Widget message(BuildContext context, String text) => Padding(
        padding: const EdgeInsetsDirectional.all(18),
        child: TextFont(
          text: text,
          fontSize: 14,
          maxLines: 3,
          textAlign: TextAlign.center,
          textColor: externalSecondaryText(context),
        ),
      );

  Widget appRow(BuildContext context, ScanApp app) => Tappable(
        key: ValueKey("scan-app-" + app.package),
        color: Colors.transparent,
        onTap: () => popRoute(context, app),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 6, vertical: 9),
          child: Row(
            children: [
              ScanAppIcon(package: app.package),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: app.label, fontSize: 16, fontWeight: FontWeight.bold, maxLines: 2),
                    TextFont(
                      text: app.package,
                      fontSize: 12.5,
                      maxLines: 2,
                      textColor: externalSecondaryText(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  Widget appList(BuildContext context, List<ScanApp> apps) {
    SearchQuery search = SearchQuery(query);
    List<ScanApp> shown = [
      for (ScanApp app in apps)
        if (search.matchesAny([app.label, app.package])) app,
    ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    if (shown.isEmpty) return message(context, "scan-no-apps".tr());
    return ListView.builder(
      // A list inside a sheet would otherwise add the status bar's height above its first row.
      padding: EdgeInsets.zero,
      // A short list sizes itself. A long one fills the box and builds only the rows in
      // view, so the icons of the other apps are not loaded.
      shrinkWrap: shown.length <= 8,
      itemCount: shown.length,
      itemBuilder: (context, index) => appRow(context, shown[index]),
    );
  }

  @override
  Widget build(BuildContext context) {
    double listHeight = MediaQuery.sizeOf(context).height * 0.45;
    return PopupFramework(
      title: "scan-choose-app".tr(),
      subtitle: "scan-choose-app-description".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextInput(
            labelText: "search-apps".tr(),
            icon: Icons.search,
            onChanged: (value) => setState(() => query = value),
          ),
          SizedBox(height: 4),
          FutureBuilder<List<ScanApp>>(
            future: widget.apps,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                // As high as a long list, so the sheet keeps its height when the apps arrive.
                return SizedBox(
                  key: const ValueKey("scan-apps-loading"),
                  height: listHeight,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              return ConstrainedBox(
                constraints: BoxConstraints(maxHeight: listHeight),
                child: snapshot.hasError
                    ? message(context, "an-error-occured".tr())
                    : appList(context, snapshot.data ?? const []),
              );
            },
          ),
        ],
      ),
    );
  }
}
