import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceForm.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationLinkWidgets.dart';
import 'package:budget/pages/external/notificationSetupPage.dart';
import 'package:budget/pages/external/notificationTemplatePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/androidAppOnly.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The list of all notification templates (NT-06), and the sheets that pick a template for an account (NT-05) and an app
// for a template (NT-07).

// Emits the notification templates, now and after each change of a template, a source or an account.
Stream<List<LinkedTemplate>> watchNotificationTemplates(FinanceDatabase db) async* {
  yield await loadNotificationTemplates(db);
  yield* db
      .tableUpdates(TableUpdateQuery.onAllTables([
        db.externalParseTemplates,
        db.externalSources,
        db.externalAccounts,
      ]))
      .asyncMap((_) => loadNotificationTemplates(db));
}

// The name of a template under its app's name, which it usually starts with.
String notificationTemplateShortName(LinkedTemplate t) {
  String start = "${t.appLabel} · ";
  return t.appLabel != null && t.name.startsWith(start) && t.name.length > start.length
      ? t.name.substring(start.length)
      : t.name;
}

// The accounts of a template with the cards that they take: "Current ••4821, Savings".
String notificationTemplateAccounts(BuildContext context, LinkedTemplate t, List<ExternalAccount> accounts) {
  List<String> names = [
    for (NotificationLink link in t.links)
      for (ExternalAccount a in accounts)
        if (a.externalAccountPk == link.accountPk)
          [shadowAccountName(context, a), if (link.card != null) notificationCardText(link.card!)].join(" "),
  ];
  return names.isEmpty ? "notification-templates-no-accounts".tr() : names.join(", ");
}

class NotificationTemplatesPage extends StatefulWidget {
  const NotificationTemplatesPage({super.key});

  @override
  State<NotificationTemplatesPage> createState() => _NotificationTemplatesPageState();
}

class _NotificationTemplatesPageState extends State<NotificationTemplatesPage> {
  late final Stream<List<LinkedTemplate>> templates = watchNotificationTemplates(database);
  late final Stream<List<ExternalAccount>> accounts = database.externalAccountsDao.watchAccounts();
  // The order that the user dragged the templates of an app into, until the database has it.
  final Map<String?, List<String>> dragged = {};

  void reorder(String? package, List<LinkedTemplate> group, int from, int to) {
    List<String> order = [for (LinkedTemplate t in group) t.pk];
    order.insert(to, order.removeAt(from));
    setState(() => dragged[package] = order);
    orderNotificationTemplates(database, order).then((_) {
      if (mounted && dragged[package] == order) setState(() => dragged.remove(package));
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ExternalAccount>>(
      stream: accounts,
      builder: (context, accountsSnapshot) => StreamBuilder<List<LinkedTemplate>>(
        stream: templates,
        builder: (context, snapshot) {
          List<ExternalAccount> accounts = accountsSnapshot.data ?? const [];
          Map<String?, List<LinkedTemplate>> byApp = {};
          for (LinkedTemplate t in snapshot.data ?? const []) {
            byApp.putIfAbsent(t.package, () => []).add(t);
          }
          for (var MapEntry(key: package, value: order) in dragged.entries) {
            byApp[package]?.sort((a, b) => order.indexOf(a.pk).compareTo(order.indexOf(b.pk)));
          }
          // Apps by name, and configurations from Cashew that have none last.
          List<MapEntry<String?, List<LinkedTemplate>>> groups = byApp.entries.toList()
            ..sort((a, b) {
              if ((a.key == null) != (b.key == null)) return a.key == null ? 1 : -1;
              String name(List<LinkedTemplate> g) => (g.first.appLabel ?? g.first.package ?? "").toLowerCase();
              return name(a.value).compareTo(name(b.value));
            });
          bool several = groups.any((g) => g.value.length > 1);
          return PageFramework(
            title: "notification-templates-page".tr(),
            dragDownToDismiss: true,
            horizontalPaddingConstrained: true,
            listWidgets: [
              if (snapshot.hasData && groups.isEmpty)
                _Line("notification-templates-none".tr()),
              for (var MapEntry(key: package, value: group) in groups) ...[
                ExternalSectionHeader(
                  title: package == null
                      ? "notification-setup-from-cashew".tr().capitalizeFirst
                      : group.first.appLabel ?? package,
                ),
                ReorderableLinkRows(
                  count: group.length,
                  keyOf: (i) => ValueKey("notification-template-${group[i].pk}-$package"),
                  onReorder: (from, to) => reorder(package, group, from, to),
                  rowBuilder: (i, handle) => NotificationLinkRow(
                    key: ValueKey("notification-templates-${group[i].pk}"),
                    title: notificationTemplateShortName(group[i]),
                    detail: notificationTemplateAccounts(context, group[i], accounts),
                    icon: Icons.notifications_outlined,
                    handle: package == null ? null : handle,
                    onTap: () => openNotificationTemplatePage(context, template: group[i]),
                  ),
                ),
              ],
              if (several) _Line("notification-templates-first".tr()),
              if (notificationBridge.available)
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 18, 30),
                  child: Button(
                    key: const ValueKey("notification-templates-new"),
                    label: "notification-template-new".tr(),
                    expandedLayout: true,
                    onTap: () => pushRoute(context, const NotificationSetupPage()),
                  ),
                )
              else
                AndroidAppOnlySetting(
                  title: "notification-template-new".tr(),
                  icon: externalIcon(Icons.add_outlined, Icons.add_rounded),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
        child: TextFont(
          text: text,
          fontSize: 14,
          maxLines: 5,
          textColor: externalSecondaryText(context),
        ),
      );
}

// What the user picked in the Add Template sheet: a template that exists, or null for a new one.
class TemplateChoice {
  const TemplateChoice(this.template);
  final LinkedTemplate? template;
}

// Opens the sheet that adds a template to an account (NT-05). Returns null when it was closed.
Future<TemplateChoice?> pickNotificationTemplate(
  BuildContext context, {
  required ExternalAccount account,
  required List<LinkedTemplate> templates,
  required List<ExternalAccount> accounts,
}) async {
  dynamic picked = await openBottomSheet(
    context,
    PopupFramework(
      title: "notification-template-add".tr(),
      customSubtitleWidget: BalanceFormAccount(account: account),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (LinkedTemplate t in templates)
            SettingsContainer(
              key: ValueKey("notification-template-pick-${t.pk}"),
              title: t.name,
              description: notificationTemplateAccounts(context, t, accounts),
              icon: Icons.notifications_outlined,
              horizontalPadding: 0,
              onTap: () => popRoute(context, TemplateChoice(t)),
            ),
          SizedBox(height: 10),
          Button(
            key: const ValueKey("notification-template-pick-new"),
            label: "notification-template-new".tr(),
            expandedLayout: true,
            onTap: () => popRoute(context, const TemplateChoice(null)),
          ),
        ],
      ),
    ),
  );
  return picked is TemplateChoice ? picked : null;
}

// Opens the sheet with the apps that sent notifications recently (NT-07), and how many of each `template` reads. Returns the
// picked app, or null when the sheet was closed.
Future<CapturedApp?> pickNotificationApp(
  BuildContext context, {
  required String subtitle,
  NotificationTemplate? template,
  String? selected,
}) async {
  List<(CapturedApp, int)> apps = [
    for (CapturedApp app in await notificationBridge.capturedApps())
      (
        app,
        template == null
            ? 0
            : (await notificationBridge.samples(app.package)).where((n) => template.parse(n).ok).length,
      ),
  ];
  if (!context.mounted) return null;
  dynamic picked = await openBottomSheet(
    context,
    PopupFramework(
      title: "app".tr(),
      subtitle: subtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(bottom: 4),
            child: TextFont(
              text: apps.isEmpty
                  ? "notification-setup-not-listed".tr()
                  : "notification-setup-apps-since".tr(),
              fontSize: 14,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
          ),
          for (var (CapturedApp app, int read) in apps)
            SettingsContainer(
              key: ValueKey("notification-app-${app.package}"),
              title: app.label,
              description: [
                app.count == 1
                    ? "notification-setup-count-one".tr()
                    : "notification-setup-count".tr(args: [app.count.toString()]),
                if (template != null) "notification-app-read".tr(args: [read.toString()]),
              ].join(" · "),
              icon: externalIcon(Icons.apps_outlined, Icons.apps_rounded),
              horizontalPadding: 0,
              afterWidget: app.package == selected
                  ? Icon(
                      externalIcon(Icons.check_outlined, Icons.check_rounded),
                      color: getColor(context, "incomeAmount"),
                    )
                  : null,
              onTap: () => popRoute(context, app),
            ),
          SizedBox(height: 10),
        ],
      ),
    ),
  );
  return picked is CapturedApp ? picked : null;
}
