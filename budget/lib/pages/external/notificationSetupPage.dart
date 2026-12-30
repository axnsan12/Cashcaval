import 'dart:async';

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
import 'package:budget/struct/external/notificationLinks.dart';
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
// settings open; then the app, chosen from the apps whose notifications arrived recently. While the page is open, the
// listener keeps the recent notifications of every app, on the phone only; leaving the page clears them. Next opens a new
// template for the chosen app. An account can take a template that exists already instead, such as a configuration
// imported from Cashew.

// Opens the setup for an account. Returns whether it got a template. Its notification source opens next: it has the
// setting for new transactions, and the earlier notifications that can be added.
Future<bool> openNotificationSetup(BuildContext context, ExternalAccount account) async {
  dynamic saved = await pushRoute(context, NotificationSetupPage(account: account));
  if (saved != true) return false;
  ExternalSource source = await database.externalAccountsDao.sourceOfKind(
    account.externalAccountPk,
    ExternalSourceKind.notification,
    label: "external-source-notifications".tr(),
  );
  if (context.mounted) {
    await pushRoute(context, NotificationSourcePage(externalSourcePk: source.externalSourcePk));
  }
  return true;
}

class NotificationSetupPage extends StatefulWidget {
  const NotificationSetupPage({this.account, super.key});

  // The account that gets the template. Null: a template without accounts.
  final ExternalAccount? account;

  @override
  State<NotificationSetupPage> createState() => _NotificationSetupPageState();
}

class _NotificationSetupPageState extends State<NotificationSetupPage> with WidgetsBindingObserver {
  bool? access;
  bool battery = true;
  List<CapturedApp> apps = [];
  List<LinkedTemplate> templates = [];
  String? chosen;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    notificationBridge.startCapture().then((_) => refresh());
    if (widget.account != null) {
      loadNotificationTemplates(database).then((all) {
        if (!mounted) return;
        setState(() => templates = [
              for (LinkedTemplate t in all)
                if (t.template != null && !t.links.any((l) => l.accountPk == widget.account!.externalAccountPk)) t,
            ]);
      });
    }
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

  // Opens a new template for the chosen app.
  Future<void> next() async {
    CapturedApp? app = chosenApp;
    if (app == null) return;
    bool saved = await openNotificationTemplatePage(
      context,
      package: app.package,
      appLabel: app.label,
      links: [
        if (widget.account != null) NotificationLink(accountPk: widget.account!.externalAccountPk),
      ],
    );
    if (saved && mounted) popRoute(context, true);
  }

  // Links the account to a template that exists. A configuration from Cashew has no app yet and takes the chosen one.
  Future<void> use(LinkedTemplate template) async {
    String? package = template.package ?? chosenApp?.package;
    if (package == null) return openSnackbarChooseApp(context);
    await linkAccountToTemplate(
      widget.account!,
      template,
      package: package,
      appLabel: template.appLabel ?? chosenApp?.label ?? package,
    );
    if (mounted) popRoute(context, true);
  }

  @override
  Widget build(BuildContext context) {
    List<LinkedTemplate> usable = [
      for (LinkedTemplate t in templates)
        if (t.package == null || t.package == chosen || chosen == null) t,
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
          for (LinkedTemplate t in usable)
            SettingsContainer(
              key: ValueKey("notification-setup-template-" + t.pk),
              title: t.name,
              description: [
                if (t.template!.contains.any((c) => c.trim().isNotEmpty))
                  "notification-setup-template-match".tr(args: [t.template!.contains.join(", ")]),
                if (t.row.origin == ExternalTemplateOrigin.cashewImport)
                  "notification-setup-from-cashew".tr(),
              ].join(" · "),
              icon: t.row.origin == ExternalTemplateOrigin.cashewImport
                  ? Icons.download_outlined
                  : Icons.notifications_outlined,
              onTap: () => use(t),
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
