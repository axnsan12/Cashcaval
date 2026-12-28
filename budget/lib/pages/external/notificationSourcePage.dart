import 'dart:async';
import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/colors.dart';
import 'package:budget/pages/external/addFromExternal.dart' show openAddFromExternal;
import 'package:budget/pages/external/externalAccountPage.dart' show openTextSettingSheet;
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/restrictedSettingsHint.dart';
import 'package:budget/pages/external/notificationTemplatePage.dart';
import 'package:budget/pages/external/unlinkSheets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/notificationDiagnosticsBundle.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/diagnosticsSheet.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/onAppResume.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The page of an account's notification source (EA-35): notifications that couldn't be read,
// with Edit Template; notification access when Android turned it off; earlier notifications that
// the template reads, to add one by one or all at once; the app, the template and the
// card number; the listening device; the account's setting for new rows; the battery hint; Pause,
// Send to the Developers, Share Plain JSON and Remove Source.

// The three settings for new rows that matched nothing (EA-17), the default of new accounts first.
class NewRowActionChips extends StatelessWidget {
  const NewRowActionChips({required this.selected, required this.onSelected, super.key});

  final ExternalNewRowAction selected;
  final void Function(ExternalNewRowAction) onSelected;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SelectChips<ExternalNewRowAction>(
          key: const ValueKey("notification-new-rows"),
          items: const [
            ExternalNewRowAction.addAtOnce,
            ExternalNewRowAction.ask,
            ExternalNewRowAction.review,
          ],
          allowMultipleSelected: false,
          wrapped: true,
          extraHorizontalPadding: 13,
          getSelected: (a) => a == selected,
          onSelected: onSelected,
          getLabel: newRowActionName,
        ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 4),
          child: TextFont(
            text: newRowActionDescription(selected),
            fontSize: 13,
            maxLines: 4,
            textColor: externalSecondaryText(context),
          ),
        ),
      ],
    );
  }
}

String newRowActionName(ExternalNewRowAction action) => switch (action) {
      ExternalNewRowAction.review => "notification-new-rows-review".tr(),
      ExternalNewRowAction.ask => "notification-new-rows-ask".tr(),
      ExternalNewRowAction.addAtOnce => "notification-new-rows-add".tr(),
    };

String newRowActionDescription(ExternalNewRowAction action) => switch (action) {
      ExternalNewRowAction.review => "notification-new-rows-review-description".tr(),
      ExternalNewRowAction.ask => "notification-new-rows-ask-description".tr(),
      ExternalNewRowAction.addAtOnce => "notification-new-rows-add-description".tr(),
    };

// The status line of a notification source on the account page.
String notificationSourceStatusLine(ExternalSource source, ExternalImport? lastImport) {
  if (source.paused) return "notification-source-paused".tr();
  if (source.deviceId != clientID) return "notification-source-other-device".tr();
  if (lastImport == null) return "notification-source-waiting".tr();
  return "notification-source-last".tr(args: [getWordedDateShort(lastImport.dateTimeModified ?? lastImport.periodEnd, includeYear: false)]);
}

// Builds with whether Android lets Cashcaval read notifications: null until that is known. It asks again when the
// user comes back to the app.
class NotificationAccessWatch extends StatefulWidget {
  const NotificationAccessWatch({required this.builder, super.key});

  final Widget Function(BuildContext context, bool? access) builder;

  @override
  State<NotificationAccessWatch> createState() => _NotificationAccessWatchState();
}

class _NotificationAccessWatchState extends State<NotificationAccessWatch> {
  bool? access;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    if (!notificationBridge.available) return;
    bool now = await notificationBridge.hasAccess();
    if (mounted && now != access) setState(() => access = now);
  }

  @override
  Widget build(BuildContext context) =>
      OnAppResume(onAppResume: refresh, child: widget.builder(context, access));
}

class NotificationSourcePage extends StatefulWidget {
  const NotificationSourcePage({required this.externalSourcePk, super.key});

  final String externalSourcePk;

  @override
  State<NotificationSourcePage> createState() => _NotificationSourcePageState();
}

class _NotificationSourcePageState extends State<NotificationSourcePage>
    with WidgetsBindingObserver {
  late final Stream<ExternalSource?> source =
      database.externalAccountsDao.watchSource(widget.externalSourcePk);
  bool? access;
  bool? battery;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  Future<void> refresh() async {
    bool a = await notificationBridge.hasAccess();
    bool b = await notificationBridge.isIgnoringBatteryOptimizations();
    if (mounted) {
      setState(() {
        access = a;
        battery = b;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalSource?>(
      stream: source,
      builder: (context, snapshot) {
        ExternalSource? current = snapshot.data;
        return PageFramework(
          title: "external-source-notifications".tr(),
          dragDownToDismiss: true,
          horizontalPaddingConstrained: true,
          listWidgets: [
            if (current != null)
              _NotificationSourceDetails(
                source: current,
                access: access,
                battery: battery,
                onChanged: refresh,
              ),
          ],
        );
      },
    );
  }
}

class _NotificationSourceDetails extends StatelessWidget {
  const _NotificationSourceDetails({
    required this.source,
    required this.access,
    required this.battery,
    required this.onChanged,
  });

  final ExternalSource source;
  final bool? access;
  final bool? battery;
  final VoidCallback onChanged;

  NotificationSourceConfig get config =>
      NotificationSourceConfig.of(database.externalAccountsDao.configOf(source));
  String get appLabel =>
      (database.externalAccountsDao.configOf(source)["appLabel"] ?? config.package).toString();
  bool get here => source.deviceId == clientID;

  Future<void> editTemplate(
    BuildContext context,
    ExternalAccount account,
    List<CapturedNotification> extra,
  ) async {
    List<CapturedNotification> samples = [
      ...extra,
      ...await notificationBridge.samples(config.package),
    ];
    ExternalParseTemplate? template = config.templatePk == null
        ? null
        : await database.externalAccountsDao.getTemplate(config.templatePk!);
    if (!context.mounted) return;
    bool saved = await openNotificationTemplatePage(
      context,
      account: account,
      package: config.package,
      appLabel: appLabel,
      samples: samples,
      template: template,
      initialNumber: config.number,
    );
    if (!saved) return;
    await notificationFailures.clear(source.externalSourcePk);
    onChanged();
  }

  Future<void> editNumber(BuildContext context) async {
    String? number = await openTextSettingSheet(
      context,
      title: "notification-template-number".tr(),
      initialValue: config.number ?? "",
    );
    if (number == null) return;
    await database.externalAccountsDao.setSourceConfig(
      source.externalSourcePk,
      "number",
      number.trim().isEmpty ? null : number.trim(),
    );
  }

  Future<void> listenHere() async {
    await database.externalAccountsDao.updateSource(source.copyWith(deviceId: Value(clientID)));
    await syncNotificationAllowList(database);
  }

  Future<void> setPaused(bool paused) async {
    await database.externalAccountsDao.updateSource(source.copyWith(paused: paused));
    await syncNotificationAllowList(database);
  }

  // Returns the diagnostics report of this phone's notification sources.
  Future<Map<String, Object?>> diagnosticsReport() async => notificationDiagnosticsReport(
        database,
        deviceId: clientID,
        listenerLog: await readListenerLog(),
        drainLog: await FileNotificationDiagnostics.read(),
      );

  // Opens the confirmation sheet that encrypts the report to the developers.
  Future<void> sendDiagnostics(BuildContext context) async {
    Map<String, Object?> report = await diagnosticsReport();
    if (!context.mounted) return;
    await openSendToDevelopers(
      context,
      bundle: notificationDiagnosticsBundle(report),
      warning: "diagnostics-warning-notifications".tr(),
      acknowledgement: "diagnostics-understood-notifications".tr(),
      neverIncluded: "diagnostics-never-included-notifications".tr(),
    );
  }

  // Shares the report as a plain JSON file, for the user's own inspection.
  Future<void> shareDiagnostics(BuildContext boxContext) async {
    Map<String, Object?> report = await diagnosticsReport();
    String stamp = DateFormat("yyyyMMdd-HHmm").format(DateTime.now());
    if (!boxContext.mounted) return;
    await saveFile(
      boxContext: boxContext,
      dataStore: null,
      dataString: jsonEncode(report),
      fileName: "cashcaval-notifications-$stamp.json",
      successMessage: "notification-diagnostics-ready",
      errorMessage: "notification-diagnostics-failed",
      shareFile: true,
    );
  }

  Future<void> remove(BuildContext context) async {
    bool removed = await openRemoveSourceSheet(context, source);
    if (!removed) return;
    await syncNotificationAllowList(database);
    if (context.mounted) popRoute(context);
  }

  // The notifications that the template couldn't read, or nothing when it reads them all.
  Widget failuresCard(BuildContext context, ExternalAccount account, List<CapturedNotification> failed) {
    if (failed.isEmpty) return const SizedBox.shrink();
    return ExternalCard(
      key: const ValueKey("notification-source-failures"),
      borderColor: Theme.of(context).colorScheme.error,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: failed.length == 1
                ? "notification-failures-one".tr()
                : "notification-failures".tr(args: [failed.length.toString()]),
            fontSize: 16,
            fontWeight: FontWeight.bold,
            maxLines: 3,
          ),
          TextFont(
            text: "notification-failures-description".tr(),
            fontSize: 13,
            maxLines: 4,
            textColor: externalSecondaryText(context),
          ),
          SizedBox(height: 6),
          for (CapturedNotification n in failed.take(3))
            TextFont(text: "“${n.text}”", fontSize: 13, maxLines: 3),
          SizedBox(height: 10),
          Button(
            key: const ValueKey("notification-source-edit-template"),
            label: "notification-edit-template".tr(),
            expandedLayout: true,
            onTap: () => editTemplate(context, account, failed),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalAccount?>(
      stream: database.externalAccountsDao.watchAccount(source.externalAccountFk),
      builder: (context, snapshot) {
        ExternalAccount? account = snapshot.data;
        if (account == null) return SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              child: TextFont(
                text: account.name + " · " + appLabel,
                fontSize: 14,
                maxLines: 3,
                textColor: externalSecondaryText(context),
              ),
            ),
            if (here)
              FutureBuilder<List<CapturedNotification>>(
                future: notificationFailures.of(source.externalSourcePk),
                builder: (context, snapshot) => failuresCard(context, account, snapshot.data ?? const []),
              ),
            if (here && !source.paused) EarlierNotificationsSection(source: source),
            if (access == false && here)
              ExternalCard(
                key: const ValueKey("notification-source-access-off"),
                borderColor: Theme.of(context).colorScheme.error,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFont(
                      text: "notification-access-off".tr(),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      maxLines: 2,
                    ),
                    TextFont(
                      text: "notification-access-turned-off".tr(),
                      fontSize: 13,
                      maxLines: 4,
                      textColor: externalSecondaryText(context),
                    ),
                    SizedBox(height: 10),
                    Button(
                      label: "open-settings".tr(),
                      expandedLayout: true,
                      onTap: notificationBridge.openAccessSettings,
                    ),
                    const RestrictedSettingsHint(),
                  ],
                ),
              ),
            ExternalSectionHeader(title: "notification-source-reading".tr()),
            SettingsContainer(
              key: const ValueKey("notification-source-template"),
              title: "notification-source-template".tr(),
              description: "notification-source-template-description".tr(args: [appLabel]),
              icon: Icons.notifications_active_outlined,
              onTap: here ? () => editTemplate(context, account, const []) : null,
            ),
            SettingsContainer(
              key: const ValueKey("notification-source-number"),
              title: "notification-template-number".tr(),
              description: config.number == null
                  ? "notification-source-every-number".tr()
                  : "••" + config.number!,
              icon: Icons.credit_card_outlined,
              onTap: () => editNumber(context),
            ),
            SettingsContainer(
              key: const ValueKey("notification-source-device"),
              title: "notification-source-listening".tr(),
              description: here
                  ? "notification-source-this-phone".tr()
                  : "notification-source-another-device".tr(),
              icon: Icons.phone_android_outlined,
              onTap: here || !notificationBridge.available ? null : listenHere,
            ),
            ExternalSectionHeader(title: "notification-new-rows".tr()),
            NewRowActionChips(
              selected: account.newRowAction,
              onSelected: (a) => database.externalAccountsDao.updateAccount(
                account.copyWith(newRowAction: a),
              ),
            ),
            if (battery == false && here) ...[
              ExternalSectionHeader(title: "notification-battery".tr()),
              SettingsContainer(
                key: const ValueKey("notification-source-battery"),
                title: "notification-battery-title".tr(),
                description: "notification-battery-description".tr(),
                icon: Icons.battery_alert_outlined,
                onTap: () async {
                  await notificationBridge.openBatterySettings();
                  onChanged();
                },
              ),
            ],
            ExternalSectionHeader(title: "notification-source-manage".tr()),
            SettingsContainerSwitch(
              key: const ValueKey("notification-source-pause"),
              title: "notification-source-pause".tr(),
              description: "notification-source-pause-description".tr(),
              icon: Icons.pause_circle_outline,
              initialValue: source.paused,
              onSwitched: (value) => setPaused(value),
            ),
            if (here) ...[
              SettingsContainer(
                key: const ValueKey("notification-source-send"),
                title: "diagnostics-send-to-developers".tr(),
                description: "notification-diagnostics-send-description".tr(),
                icon: Icons.send_outlined,
                onTap: () => sendDiagnostics(context),
              ),
              Builder(
                builder: (boxContext) => SettingsContainer(
                  key: const ValueKey("notification-source-diagnostics"),
                  title: "notification-diagnostics".tr(),
                  description: "notification-diagnostics-description".tr(),
                  icon: Icons.data_object_rounded,
                  onTap: () => shareDiagnostics(boxContext),
                ),
              ),
            ],
            RemoveSourceRow(
              key: const ValueKey("notification-source-remove"),
              onTap: () => remove(context),
            ),
            SizedBox(height: 30),
          ],
        );
      },
    );
  }
}

// The earlier notifications of a source: notifications the phone still holds from before the
// template read them. A tap adds the notification's row and opens the add page on it; Add All
// keeps every one as a row under Unmatched. Shows nothing when there are none.
class EarlierNotificationsSection extends StatefulWidget {
  const EarlierNotificationsSection({required this.source, super.key});

  final ExternalSource source;

  @override
  State<EarlierNotificationsSection> createState() => _EarlierNotificationsSectionState();
}

class _EarlierNotificationsSectionState extends State<EarlierNotificationsSection> {
  List<EarlierNotification> earlier = const [];
  bool busy = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(EarlierNotificationsSection old) {
    super.didUpdateWidget(old);
    if (old.source != widget.source) load();
  }

  Future<void> load() async {
    List<EarlierNotification> found = await earlierNotifications(
      database,
      widget.source,
      bridge: notificationBridge,
    );
    if (mounted) setState(() => earlier = found);
  }

  Future<Map<String, String>> import(List<CapturedNotification> notifications) =>
      importEarlierNotifications(
        database,
        widget.source,
        notifications,
        deviceId: clientID,
        failures: notificationFailures,
        diagnostics: FileNotificationDiagnostics(),
      );

  Future<void> add(EarlierNotification e) async {
    if (busy) return;
    setState(() => busy = true);
    Map<String, String> externals = await import([e.notification]);
    await load();
    if (mounted) setState(() => busy = false);
    String? pk = externals[e.notification.id];
    if (pk != null && mounted) await openAddFromExternal(context, pk);
  }

  Future<void> addAll() async {
    if (busy) return;
    setState(() => busy = true);
    int count = earlier.length;
    await import([for (EarlierNotification e in earlier) e.notification]);
    await load();
    if (mounted) setState(() => busy = false);
    openSnackbar(SnackbarMessage(
      title: count == 1
          ? "notification-earlier-added-one".tr()
          : "notification-earlier-added".tr(args: [count.toString()]),
      icon: Icons.inbox_outlined,
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (earlier.isEmpty) return SizedBox.shrink();
    return Column(
      key: const ValueKey("notification-source-earlier"),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExternalSectionHeader(title: "notification-earlier".tr()),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 8),
          child: TextFont(
            text: "notification-earlier-description".tr(),
            fontSize: 13,
            maxLines: 4,
            textColor: externalSecondaryText(context),
          ),
        ),
        for (EarlierNotification e in earlier)
          _EarlierTile(earlier: e, onTap: busy ? null : () => add(e)),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 8, 18, 4),
          child: Button(
            key: const ValueKey("notification-earlier-add-all"),
            label: earlier.length == 1
                ? "notification-earlier-add-all-one".tr()
                : "notification-earlier-add-all".tr(args: [earlier.length.toString()]),
            expandedLayout: true,
            disabled: busy,
            onTap: addAll,
          ),
        ),
      ],
    );
  }
}

// An earlier notification drawn like a transaction that isn't in Cashcaval yet: a tinted, outlined
// row with the merchant, the time and card number, and the amount in its income or expense color.
class _EarlierTile extends StatelessWidget {
  const _EarlierTile({required this.earlier, required this.onTap});

  final EarlierNotification earlier;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    NotificationParse parse = earlier.parse;
    double amount = parse.signedAmount ?? 0;
    DateTime at = earlier.notification.postTime;
    String when = getWordedDateShort(at, includeYear: false) +
        ", " +
        getWordedTime(context.locale.toString(), at);
    Color tint = Theme.of(context).colorScheme.secondaryContainer;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 13, vertical: 3),
      child: Tappable(
        color: tint.withValues(alpha: 0.35),
        borderRadius: 14,
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tint, width: 1.5),
          ),
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.notifications_outlined, size: 22, color: externalSecondaryText(context)),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextFont(text: parse.merchant ?? "", fontSize: 16, maxLines: 2),
                    TextFont(
                      text: when + (parse.number == null ? "" : " · ••${parse.number}"),
                      fontSize: 13,
                      maxLines: 2,
                      textColor: externalSecondaryText(context),
                    ),
                  ],
                ),
              ),
              SizedBox(width: 8),
              TextFont(
                text: signedMoneyText(
                  Provider.of<AllWallets>(context, listen: false),
                  amount,
                  currency: parse.currency,
                ),
                fontSize: 16,
                fontWeight: FontWeight.bold,
                textColor: getColor(context, amount < 0 ? "expenseAmount" : "incomeAmount"),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
