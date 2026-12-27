import 'dart:async';
import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/restrictedSettingsHint.dart';
import 'package:budget/pages/external/notificationSourcePage.dart' show NotificationSourcePage;
import 'package:budget/pages/external/notificationTemplatePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The notification setup (EA-15): notification access first, asked about before Android's
// settings open; then the app, chosen from the apps whose notifications arrived since the setup
// started. While the page is open, the listener keeps the recent notifications of every app, on the
// phone only; leaving the page clears them. Next opens the template builder with the chosen app's
// notifications. A template that exists already, such as a configuration imported from Cashew, can
// be used instead of building one.

// Opens the setup for an account. Returns whether it saved a source. When the phone holds earlier
// notifications that the new source reads, the source page opens next, so they can be added.
Future<bool> openNotificationSetup(BuildContext context, ExternalAccount account) async {
  dynamic saved = await pushRoute(context, NotificationSetupPage(account: account));
  if (saved != true) return false;
  ExternalSource source = await database.externalAccountsDao.sourceOfKind(
    account.externalAccountPk,
    ExternalSourceKind.notification,
    label: "external-source-notifications".tr(),
  );
  List<EarlierNotification> earlier = await earlierNotifications(
    database,
    source,
    bridge: notificationBridge,
  );
  if (earlier.isNotEmpty && context.mounted) {
    await pushRoute(context, NotificationSourcePage(externalSourcePk: source.externalSourcePk));
  }
  return true;
}

class NotificationSetupPage extends StatefulWidget {
  const NotificationSetupPage({required this.account, super.key});

  final ExternalAccount account;

  @override
  State<NotificationSetupPage> createState() => _NotificationSetupPageState();
}

class _NotificationSetupPageState extends State<NotificationSetupPage> with WidgetsBindingObserver {
  bool? access;
  bool battery = true;
  List<CapturedApp> apps = [];
  List<ExternalParseTemplate> templates = [];
  String? chosen;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    notificationBridge.startCapture().then((_) => refresh());
    database.externalAccountsDao.notificationTemplates().then((t) {
      if (mounted) setState(() => templates = t);
    });
    timer = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    notificationBridge.stopCapture();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  Future<void> refresh() async {
    bool a = await notificationBridge.hasAccess();
    bool b = await notificationBridge.isIgnoringBatteryOptimizations();
    List<CapturedApp> found = await notificationBridge.capturedApps();
    if (!mounted) return;
    setState(() {
      access = a;
      battery = b;
      apps = found;
    });
  }

  Future<void> askAccess() async {
    dynamic open = await openPopup(
      context,
      title: "notification-access-title".tr(),
      description: "notification-access-description".tr(),
      icon: appStateSettings["outlinedIcons"]
          ? Icons.notifications_active_outlined
          : Icons.notifications_active_rounded,
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "open-settings".tr(),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
    );
    if (open == true) await notificationBridge.openAccessSettings();
  }

  CapturedApp? get chosenApp => apps.where((a) => a.package == chosen).firstOrNull;

  Future<void> next({ExternalParseTemplate? template}) async {
    CapturedApp? app = chosenApp;
    String? package = app?.package ?? template?.appPackage;
    if (package == null) return;
    List<CapturedNotification> samples = await notificationBridge.samples(package);
    if (!mounted) return;
    String label = app?.label ?? package;
    bool saved = await openNotificationTemplatePage(
      context,
      account: widget.account,
      package: package,
      appLabel: label,
      samples: samples,
      template: template,
    );
    if (saved && mounted) popRoute(context, true);
  }

  // A template's one-line summary: its filter and, for Cashew's, the account it added to.
  String templateSummary(ExternalParseTemplate t) {
    try {
      Map<String, Object?> d = Map<String, Object?>.from(jsonDecode(t.definition) as Map);
      Object? contains = d["contains"];
      String text = contains is List ? contains.join(", ") : (contains ?? "").toString();
      return "notification-setup-template-match".tr(args: [text]);
    } catch (_) {
      return "";
    }
  }

  @override
  Widget build(BuildContext context) {
    List<ExternalParseTemplate> usable = [
      for (ExternalParseTemplate t in templates)
        if (t.appPackage == null || t.appPackage == chosen || chosen == null) t,
    ];
    return PageFramework(
      title: "external-source-notifications".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        ExternalCard(
          key: const ValueKey("notification-setup-access"),
          borderColor: access == false ? Theme.of(context).colorScheme.error : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFont(
                text: access == true
                    ? "✓ " + "notification-access-on".tr()
                    : "notification-access-off".tr(),
                fontSize: 16,
                fontWeight: FontWeight.bold,
                maxLines: 2,
                textColor: access == true ? getColor(context, "incomeAmount") : null,
              ),
              SizedBox(height: 4),
              TextFont(
                text: "notification-setup-privacy".tr(),
                fontSize: 13,
                maxLines: 6,
                textColor: externalSecondaryText(context),
              ),
              if (access == false) ...[
                SizedBox(height: 10),
                Button(
                  key: const ValueKey("notification-setup-allow"),
                  label: "notification-setup-allow".tr(),
                  expandedLayout: true,
                  onTap: askAccess,
                ),
                const RestrictedSettingsHint(),
              ],
            ],
          ),
        ),
        ExternalSectionHeader(title: "notification-setup-choose-app".tr()),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 2),
          child: TextFont(
            text: "notification-setup-apps-since".tr(),
            fontSize: 14,
            maxLines: 3,
            textColor: externalSecondaryText(context),
          ),
        ),
        for (CapturedApp app in apps)
          _AppRow(
            app: app,
            selected: app.package == chosen,
            onTap: () => setState(() => chosen = app.package),
          ),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 8),
          child: TextFont(
            key: const ValueKey("notification-setup-not-listed"),
            text: "notification-setup-not-listed".tr(),
            fontSize: 13,
            maxLines: 6,
            textColor: externalSecondaryText(context),
          ),
        ),
        if (usable.isNotEmpty) ...[
          ExternalSectionHeader(title: "notification-setup-existing".tr()),
          for (ExternalParseTemplate t in usable)
            SettingsContainer(
              key: ValueKey("notification-setup-template-" + t.externalParseTemplatePk),
              title: t.name,
              description: templateSummary(t) +
                  (t.origin == ExternalTemplateOrigin.cashewImport
                      ? " · " + "notification-setup-from-cashew".tr()
                      : ""),
              icon: t.origin == ExternalTemplateOrigin.cashewImport
                  ? Icons.download_outlined
                  : Icons.notifications_outlined,
              onTap: chosen == null && t.appPackage == null
                  ? () => openSnackbarChooseApp(context)
                  : () => next(template: t),
            ),
        ],
        if (!battery)
          SettingsContainer(
            key: const ValueKey("notification-setup-battery"),
            title: "notification-battery-title".tr(),
            description: "notification-battery-description".tr(),
            icon: Icons.battery_alert_outlined,
            onTap: () async {
              await notificationBridge.openBatterySettings();
              refresh();
            },
          ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 18, 30),
          child: Button(
            key: const ValueKey("notification-setup-next"),
            label: "next".tr(),
            expandedLayout: true,
            disabled: chosen == null || access != true,
            onTap: () => next(),
          ),
        ),
      ],
    );
  }

  void openSnackbarChooseApp(BuildContext context) => openPopup(
        context,
        title: "notification-setup-choose-app-first".tr(),
        icon: Icons.apps_outlined,
        onSubmit: () => popRoute(context),
        onSubmitLabel: "ok".tr(),
      );
}

class _AppRow extends StatelessWidget {
  const _AppRow({required this.app, required this.selected, required this.onTap});

  final CapturedApp app;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      key: ValueKey("notification-setup-app-" + app.package),
      color: Colors.transparent,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 9),
        child: Row(
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: Theme.of(context).colorScheme.primary,
            ),
            SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: app.label, fontSize: 16, fontWeight: FontWeight.bold, maxLines: 2),
                  TextFont(
                    text: (app.count == 1
                            ? "notification-setup-count-one".tr()
                            : "notification-setup-count".tr(args: [app.count.toString()])) +
                        (app.latestText == null || app.latestText!.isEmpty
                            ? ""
                            : " · " + "notification-setup-latest".tr(args: [app.latestText!])),
                    fontSize: 13,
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
  }
}
