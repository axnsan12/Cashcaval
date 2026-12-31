import 'dart:async';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/colors.dart';
import 'package:budget/pages/external/addFromExternal.dart' show openAddFromExternal;
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationLinkWidgets.dart';
import 'package:budget/pages/external/notificationSetupPage.dart';
import 'package:budget/pages/external/notificationTemplatePage.dart';
import 'package:budget/pages/external/notificationTemplatesPage.dart';
import 'package:budget/pages/external/restrictedSettingsHint.dart';
import 'package:budget/pages/external/unlinkSheets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/notificationDiagnostics.dart';
import 'package:budget/struct/external/notificationDiagnosticsBundle.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/widgets/accountText.dart';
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
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The page of an account's notification source (NT-04, EA-35): payments that couldn't be read,
// with Edit Template; payments that no account takes, with Choose an Account; earlier notifications that a template
// reads, to add one by one or all at once; notification access when Android turned it off; the account's templates with
// what it takes from each; its setting for new rows; the battery hint; the listening device, Pause, Send to the
// Developers and Remove Source.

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
          padding: chipsBesideText,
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
  if (source.deviceId == null) return "notification-source-no-device".tr();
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

class _NotificationSourceDetails extends StatefulWidget {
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

  @override
  State<_NotificationSourceDetails> createState() => _NotificationSourceDetailsState();
}

class _NotificationSourceDetailsState extends State<_NotificationSourceDetails> {
  late final Stream<ExternalAccount?> account =
      database.externalAccountsDao.watchAccount(widget.source.externalAccountFk);
  late final Stream<List<LinkedTemplate>> templates = watchNotificationTemplates(database);

  ExternalSource get source => widget.source;
  bool? get access => widget.access;
  bool? get battery => widget.battery;
  void onChanged() => widget.onChanged();

  bool get here => source.deviceId == clientID;

  // Opens a template of the account. Its samples start with `failed`, the payments that couldn't be read.
  Future<void> editTemplate(
    BuildContext context,
    LinkedTemplate template, [
    List<CapturedNotification> failed = const [],
  ]) async {
    if (await openNotificationTemplatePage(context, template: template, samples: failed)) onChanged();
  }

  // Opens what the account takes from a template: the card, the currency, or nothing any more.
  Future<void> editLink(
    BuildContext context,
    ExternalAccount account,
    LinkedTemplate template,
    NotificationLink link,
  ) async {
    List<String> cards = [];
    for (CapturedNotification n in template.package == null
        ? const <CapturedNotification>[]
        : await notificationBridge.samples(template.package!)) {
      String? card = template.template?.parse(n).card;
      if (card != null && !cards.any((c) => sameNotificationCard(c, card))) cards.add(card);
    }
    if (!context.mounted) return;
    NotificationLinkChoice? choice = await openNotificationLinkSheet(
      context,
      link: link,
      account: account,
      templateName: template.name,
      cards: cards,
      readsCards: template.template?.readsCards ?? false,
      onEditTemplate: () => editTemplate(context, template),
    );
    if (choice == null || choice.link == link) return;
    await setTemplateLink(
      database,
      template.pk,
      replaced: link,
      link: choice.link,
      deviceId: notificationBridge.available ? clientID : null,
      sourceLabel: "external-source-notifications".tr(),
    );
    await syncNotificationAllowList(database);
    onChanged();
  }

  Future<void> addTemplate(
    BuildContext context,
    ExternalAccount account,
    List<LinkedTemplate> templates,
  ) async {
    List<LinkedTemplate> others = [
      for (LinkedTemplate t in templates)
        if (t.package != null && !t.links.any((l) => l.accountPk == account.externalAccountPk)) t,
    ];
    // Without another template, the only choice is a new one.
    TemplateChoice? choice = others.isEmpty
        ? const TemplateChoice(null)
        : await pickNotificationTemplate(
            context,
            account: account,
            templates: others,
            accounts: await database.externalAccountsDao.getAccounts(),
          );
    if (choice == null || !context.mounted) return;
    if (choice.template case LinkedTemplate template) {
      await linkAccountToTemplate(
        account,
        template,
        package: template.package!,
        appLabel: template.appLabel ?? template.package!,
      );
    } else {
      await pushRoute(context, NotificationSetupPage(account: account));
    }
    onChanged();
  }

  Future<void> listenHere() async {
    await database.externalAccountsDao.updateSource(source.copyWith(deviceId: Value(clientID)));
    await syncNotificationAllowList(database);
  }

  Future<void> setPaused(bool paused) async {
    await database.externalAccountsDao.updateSource(source.copyWith(paused: paused));
    await syncNotificationAllowList(database);
  }

  // Opens the confirmation sheet that encrypts the report to the developers.
  Future<void> sendDiagnostics(BuildContext context) async {
    Map<String, Object?> report = await notificationDiagnosticsReport(
      database,
      deviceId: clientID,
      listenerLog: await readListenerLog(),
      drainLog: await FileNotificationDiagnostics.read(),
    );
    if (!context.mounted) return;
    await openSendToDevelopers(
      context,
      bundle: notificationDiagnosticsBundle(report),
      warning: "diagnostics-warning-notifications".tr(),
      acknowledgement: "diagnostics-understood-notifications".tr(),
      neverIncluded: "diagnostics-never-included-notifications".tr(),
    );
  }

  Future<void> remove(BuildContext context) async {
    bool removed = await openRemoveSourceSheet(context, source);
    if (!removed) return;
    // The links stay while the account has another notification source.
    if (!(await database.externalAccountsDao.getSources(source.externalAccountFk))
        .any((s) => s.kind == ExternalSourceKind.notification)) {
      await removeAccountLinks(database, source.externalAccountFk);
    }
    await syncNotificationAllowList(database);
    if (context.mounted) popRoute(context);
  }

  // The payments that no template of the account could read, or nothing when they read them all.
  Widget failuresCard(BuildContext context, List<LinkedTemplate> templates, List<CapturedNotification> failed) {
    if (failed.isEmpty) return const SizedBox.shrink();
    // The first template that takes the latest one for a payment is the one to look at.
    LinkedTemplate? template = templates
            .where((t) =>
                t.package == failed.first.package && (t.template?.parse(failed.first).isTransaction ?? false))
            .firstOrNull ??
        templates.where((t) => t.package == failed.first.package).firstOrNull;
    return _LeftCard(
      key: const ValueKey("notification-source-failures"),
      title: failed.length == 1
          ? "notification-failures-one".tr()
          : "notification-failures".tr(args: [failed.length.toString()]),
      description: "notification-failures-description".tr(),
      notifications: failed,
      buttonKey: const ValueKey("notification-source-edit-template"),
      buttonLabel: "notification-edit-template".tr(),
      onTap: template == null ? null : () => editTemplate(context, template, failed),
    );
  }

  // The payments that a template of the account read and no account takes, such as those of a card without a link.
  Widget unplacedCard(BuildContext context, List<(CapturedNotification, LinkedTemplate)> left) {
    if (left.isEmpty) return const SizedBox.shrink();
    return _LeftCard(
      key: const ValueKey("notification-source-unplaced"),
      title: left.length == 1
          ? "notification-unplaced-one".tr()
          : "notification-unplaced".tr(args: [left.length.toString()]),
      notifications: [for (var (CapturedNotification n, _) in left) n],
      buttonKey: const ValueKey("notification-source-place"),
      buttonLabel: "notification-unplaced-choose".tr(),
      onTap: () => editTemplate(context, left.first.$2),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalAccount?>(
      stream: account,
      builder: (context, snapshot) => StreamBuilder<List<LinkedTemplate>>(
        stream: templates,
        builder: (context, templates) => snapshot.data == null || !templates.hasData
            ? SizedBox.shrink()
            : details(context, snapshot.data!, templates.data!),
      ),
    );
  }

  Widget details(BuildContext context, ExternalAccount account, List<LinkedTemplate> all) {
    // The account's links, in the order in which their templates are asked.
    List<(LinkedTemplate, NotificationLink)> links = [
      for (LinkedTemplate t in all)
        for (NotificationLink link in t.links)
          if (link.accountPk == account.externalAccountPk) (t, link),
    ];
    List<LinkedTemplate> templates = {for (var (LinkedTemplate t, _) in links) t}.toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
              child: AccountText(
                text: shadowAccountText(context, account),
                fontSize: 14,
                maxLines: 3,
                textColor: externalSecondaryText(context),
              ),
            ),
            if (here)
              FutureBuilder<LeftNotifications>(
                future: leftNotifications(database, source, failures: notificationFailures),
                builder: (context, snapshot) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    failuresCard(context, templates, snapshot.data?.unread ?? const []),
                    unplacedCard(context, snapshot.data?.unplaced ?? const []),
                  ],
                ),
              ),
            if (here && !source.paused) EarlierNotificationsSection(source: source, templates: all),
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
            ExternalSectionHeader(title: "notification-source-templates".tr()),
            for (var (LinkedTemplate t, NotificationLink link) in links)
              NotificationLinkRow(
                key: ValueKey("notification-source-template-${t.pk}-${link.card ?? ""}"),
                title: t.name,
                detail: notificationLinkText(link, account, readsCards: t.template?.readsCards ?? false),
                icon: Icons.notifications_outlined,
                onTap: () => editLink(context, account, t, link),
              ),
            NotificationLinkRow(
              key: const ValueKey("notification-source-add-template"),
              title: "notification-template-add".tr(),
              icon: externalIcon(Icons.add_outlined, Icons.add_rounded),
              bold: false,
              chevron: false,
              onTap: () => addTemplate(context, account, all),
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
            SettingsContainer(
              key: const ValueKey("notification-source-device"),
              title: "notification-source-listening".tr(),
              description: here
                  ? "notification-source-this-phone".tr()
                  : source.deviceId == null
                      ? "notification-source-no-device".tr()
                      : "notification-source-another-device".tr(),
              icon: Icons.phone_android_outlined,
              onTap: here || !notificationBridge.available ? null : listenHere,
            ),
            SettingsContainerSwitch(
              key: const ValueKey("notification-source-pause"),
              title: "notification-source-pause".tr(),
              description: "notification-source-pause-description".tr(),
              icon: Icons.pause_circle_outline,
              initialValue: source.paused,
              onSwitched: (value) => setPaused(value),
            ),
            if (here)
              SettingsContainer(
                key: const ValueKey("notification-source-send"),
                title: "diagnostics-send-to-developers".tr(),
                description: "notification-diagnostics-send-description".tr(),
                icon: Icons.bug_report_outlined,
                onTap: () => sendDiagnostics(context),
              ),
            RemoveSourceRow(
              key: const ValueKey("notification-source-remove"),
              onTap: () => remove(context),
            ),
            SizedBox(height: 30),
          ],
        );
  }
}

// Payments that made no row, with the latest texts and what can be done about them.
class _LeftCard extends StatelessWidget {
  const _LeftCard({
    required this.title,
    this.description,
    required this.notifications,
    required this.buttonKey,
    required this.buttonLabel,
    required this.onTap,
    super.key,
  });

  final String title;
  final String? description;
  final List<CapturedNotification> notifications;
  final Key buttonKey;
  final String buttonLabel;
  // Null leaves the button out.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ExternalCard(
        borderColor: Theme.of(context).colorScheme.error,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFont(text: title, fontSize: 16, fontWeight: FontWeight.bold, maxLines: 3),
            if (description != null)
              TextFont(
                text: description!,
                fontSize: 13,
                maxLines: 4,
                textColor: externalSecondaryText(context),
              ),
            SizedBox(height: 6),
            for (CapturedNotification n in notifications.take(3))
              TextFont(text: "“${n.text}”", fontSize: 13, maxLines: 3),
            if (onTap != null) ...[
              SizedBox(height: 10),
              Button(key: buttonKey, label: buttonLabel, expandedLayout: true, onTap: onTap!),
            ],
          ],
        ),
      );
}

// The earlier notifications of a source: notifications the phone still holds from before the
// template read them. A tap adds the notification's row and opens the add page on it; Add All
// keeps every one as a row under Unmatched. Shows nothing when there are none.
class EarlierNotificationsSection extends StatefulWidget {
  const EarlierNotificationsSection({required this.source, required this.templates, super.key});

  final ExternalSource source;
  // All templates. Others can read others.
  final List<LinkedTemplate> templates;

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
    if (old.source != widget.source || !identical(old.templates, widget.templates)) load();
  }

  Future<void> load() async {
    List<EarlierNotification> found = await earlierNotifications(
      database,
      widget.source,
      bridge: notificationBridge,
      failures: notificationFailures,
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
                    TextFont(
                      text: parse.merchant ?? "external-transaction-unnamed".tr(),
                      fontSize: 16,
                      maxLines: 2,
                    ),
                    TextFont(
                      text: when + (parse.card == null ? "" : " · " + notificationCardText(parse.card!)),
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
