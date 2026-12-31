import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalAccountPage.dart' show openTextSettingSheet;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationLinkWidgets.dart';
import 'package:budget/pages/external/notificationTemplatesPage.dart' show pickNotificationApp;
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/notificationFailures.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/external/notificationMarks.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/struct/external/notificationText.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// A notification template's page (NT-01, NT-02; docs/features/notification-templates.md §4). The user taps words in a
// sample to mark the amount, the merchant, the card, the words that have to be there and the words for money in. The
// chip that is on explains itself. Cashcaval writes the pattern and reads the sample and every other one with it, live: ✓
// with what it read and the account that gets it, ✗ with the reason, or – for a notification that is no payment. Below are
// the accounts of the template, and its name, its app and Delete.
//
// Save waits until the template reads the sample as it is marked. A stored template stays exactly as it is until the user
// changes a mark, so a new name or account never changes what it reads. It can open without marks, such as a
// configuration from Cashew. A tap on another sample takes the marks along to the same words there. Leaving the page with
// unsaved changes asks first.

// Opens a template's page: that of `template`, or of a new one for the app `package`, which starts with `links`. `samples`
// come first, then the payments that it read and no account takes, then those that the listener kept. Returns whether the
// template was saved or deleted.
Future<bool> openNotificationTemplatePage(
  BuildContext context, {
  LinkedTemplate? template,
  String? package,
  String? appLabel,
  List<CapturedNotification> samples = const [],
  List<NotificationLink> links = const [],
}) async {
  String? app = package ?? template?.package;
  List<LinkedTemplate> templates = await loadNotificationTemplates(database);
  List<ExternalAccount> accounts = await database.externalAccountsDao.getAccounts();
  Set<String> paused = {
    for (ExternalSource s in await database.externalAccountsDao.sourcesOfKind(ExternalSourceKind.notification))
      if (s.paused) s.externalAccountFk,
  };
  List<CapturedNotification> kept = [
    if (template != null) ...await notificationFailures.of(template.pk),
    if (app != null) ...await notificationBridge.samples(app),
  ];
  if (!context.mounted) return false;
  dynamic saved = await pushRoute(
    context,
    NotificationTemplatePage(
      template: template,
      package: app,
      appLabel: appLabel ?? template?.appLabel ?? app,
      samples: [...samples, ...kept],
      links: links,
      templates: templates,
      accounts: accounts,
      paused: paused,
    ),
  );
  return saved == true;
}

class NotificationTemplatePage extends StatefulWidget {
  const NotificationTemplatePage({
    this.template,
    required this.package,
    required this.appLabel,
    required this.samples,
    this.links = const [],
    this.templates = const [],
    required this.accounts,
    this.paused = const {},
    super.key,
  });

  final LinkedTemplate? template;
  final String? package;
  final String? appLabel;
  final List<CapturedNotification> samples;
  // The links of a new template.
  final List<NotificationLink> links;
  // Every stored template, in their order. The ones of the same app can take a notification first.
  final List<LinkedTemplate> templates;
  final List<ExternalAccount> accounts;
  // The accounts whose notification source is paused.
  final Set<String> paused;

  @override
  State<NotificationTemplatePage> createState() => _NotificationTemplatePageState();
}

// The id of the sample that a template was made from. Only its text is stored.
const String _storedSample = "stored";

class _NotificationTemplatePageState extends State<NotificationTemplatePage> {
  late List<CapturedNotification> samples;
  int sampleIndex = 0;
  NotificationMark mode = NotificationMark.amount;
  NotificationMarks marks = const NotificationMarks();
  // The sample and the marks that the stored template opened with. Null when it opened without marks.
  ({String sample, NotificationMarks marks})? made;
  // The sample with an original amount or a balance that the shown one doesn't print, and its marks. The template stays
  // made from it, so that looking at another sample loses no mark. Null when the shown one has every mark.
  ({String sample, NotificationMarks marks})? fuller;
  // Whether the user tapped a word.
  bool edited = false;
  // The marks of the samples that the user left, by their text.
  final Map<String, NotificationMarks> left = {};
  late List<NotificationLink> links = [...widget.template?.links ?? widget.links];
  late String? package = widget.package;
  late String? appLabel = widget.appLabel;
  // The name that the user gave. Null: the app and the words that tell its payments.
  late String? name = widget.template?.name;
  bool busy = false;

  NotificationTemplate? get stored => widget.template?.template;

  @override
  void initState() {
    super.initState();
    made = stored == null
        ? null
        : marksOfTemplate(stored!, [
            for (Object? sample in _storedSamples(widget.template!.row)) sample.toString(),
            for (CapturedNotification n in widget.samples) n.message,
          ]);
    samples = _distinct([if (made != null) _sampleOf(made!.sample), ...widget.samples]);
    if (made != null) {
      marks = made!.marks;
    } else {
      sampleIndex = _bestSample(samples);
    }
  }

  // The newest sample that prints an amount with a currency or decimals, else the newest.
  static int _bestSample(List<CapturedNotification> samples) {
    int found = samples.indexWhere((n) =>
        notificationTokens(n.message).any((t) => t.isAmount && (t.currency != null || !t.isDigits)));
    return found == -1 ? 0 : found;
  }

  // Leaves out samples with a text that an earlier one has.
  static List<CapturedNotification> _distinct(List<CapturedNotification> all) {
    Set<String> seen = {};
    return [for (CapturedNotification n in all) if (seen.add(n.message)) n];
  }

  CapturedNotification _sampleOf(String message) {
    CapturedNotification? kept = widget.samples.where((n) => n.message == message).firstOrNull;
    if (kept != null) return kept;
    int cut = message.indexOf("\n");
    return CapturedNotification(
      id: _storedSample,
      package: widget.package ?? "",
      postTime: DateTime.fromMillisecondsSinceEpoch(0),
      title: cut == -1 ? "" : message.substring(0, cut),
      text: message.substring(cut + 1),
    );
  }

  CapturedNotification? get sample => samples.isEmpty ? null : samples[sampleIndex];
  List<NotificationToken> get tokens => sample == null ? const [] : notificationTokens(sample!.message);
  bool get marked => sample != null && marks.amount != null;

  // The sample and the marks that the template is made from.
  ({String sample, NotificationMarks marks}) get base => fuller ?? (sample: sample!.message, marks: marks);

  // Whether the stored template is as it was opened: no word was tapped, or every tap was taken back.
  bool get untouched =>
      stored != null &&
      (!edited ||
          (made == null
              ? marks.isEmpty && left.isEmpty
              : sample != null && base.sample == made!.sample && base.marks.sameAs(made!.marks)));

  // Whether leaving the page would lose something: a mark, an account, the app or the name.
  bool get unsaved =>
      !busy &&
      ((stored == null ? edited && !(marks.isEmpty && left.isEmpty) : !untouched) ||
          !listEquals(links, widget.template?.links ?? widget.links) ||
          package != widget.package ||
          name != widget.template?.name);

  // The template that Save stores: the stored one as long as it is untouched, else the one made of the marks. Null while
  // the shown sample has no amount marked.
  NotificationTemplate? get current => untouched
      ? stored
      : marked
          ? buildMarkedTemplate(base.sample, base.marks, defaultCategoryFk: stored?.defaultCategoryFk)
          : null;

  bool get canSave =>
      !busy &&
      package != null &&
      current != null &&
      (untouched || readMarkedSample(current!, sample!, marks).asMarked && readBy(current!, sample!).ok);

  // Returns what a template reads from a notification, as the account that gets it sees it.
  NotificationParse readBy(NotificationTemplate template, CapturedNotification n) {
    NotificationParse parse = template.parse(n);
    if (!parse.ok) return parse;
    return linkFor(parse, open(links)) == null ? parse : parse.inAccount(linkFor(parse, open(links))!.$1.account.currency);
  }

  String get shownName {
    if (name != null) return name!;
    // One word, such as "with", says nothing about the payments.
    String words = current?.contains.where((c) => c.trim().contains(" ")).firstOrNull ??
        "notification-template-payments".tr();
    return [?appLabel, words.capitalizeFirst].join(" · ");
  }

  ExternalAccount? accountOf(NotificationLink link) =>
      widget.accounts.where((a) => a.externalAccountPk == link.accountPk).firstOrNull;

  List<OpenLink> open(List<NotificationLink> links) => [
        for (NotificationLink link in links)
          if (accountOf(link) case ExternalAccount account)
            (link: link, account: account, source: null, listens: !widget.paused.contains(link.accountPk)),
      ];

  // Every template of the app as it would be asked, with this one as it is on the page.
  List<OpenTemplate> asked(NotificationTemplate? current) {
    OpenTemplate own = (
      linked: LinkedTemplate(
        row: widget.template?.row ?? _newRow,
        template: current,
        package: package,
        appLabel: appLabel,
        links: links,
      ),
      links: open(links),
    );
    bool stays = widget.template != null && widget.template!.package == package;
    return [
      for (LinkedTemplate t in widget.templates)
        if (stays && t.pk == widget.template!.pk && t.package == package)
          own
        else if (t.package == package && t.pk != widget.template?.pk && t.links.isNotEmpty)
          (linked: t, links: open(t.links)),
      if (!stays) own,
    ];
  }

  static final ExternalParseTemplate _newRow = ExternalParseTemplate(
    externalParseTemplatePk: "",
    kind: ExternalTemplateKind.notification,
    name: "",
    definition: "{}",
    origin: ExternalTemplateOrigin.user,
    dateCreated: DateTime(0),
  );

  // Shows another sample with the marks on the same words. A sample that the template can't read has the marks that the
  // user gave it before, or none.
  void pickSample(int index) {
    String next = samples[index].message;
    setState(() {
      var from = base;
      if (!marks.isEmpty) left[sample!.message] = marks;
      NotificationMarks? moved = marksMovedTo(next, sample: from.sample, marks: from.marks);
      fuller = moved != null && from.marks.hasMoreThan(moved) ? from : null;
      if (left[next] case NotificationMarks before when fuller == null) moved = moved?.withOptionalOf(before);
      marks = moved ?? left[next] ?? const NotificationMarks();
      sampleIndex = index;
    });
  }

  void tapWord(int i) => setState(() {
        NotificationMarks tapped = marks.tapped(mode, i, tokens);
        if (fuller case var from?) {
          fuller = tappedInFuller(from, i, tapped);
          if (fuller == null) left[from.sample] = from.marks;
        }
        marks = tapped;
        edited = true;
      });

  // Returns the sample with more marks after the same tap on its word, or null when that doesn't lead to `tapped` on the
  // shown one.
  ({String sample, NotificationMarks marks})? tappedInFuller(
    ({String sample, NotificationMarks marks}) from,
    int i,
    NotificationMarks tapped,
  ) {
    if (mode != NotificationMark.required && mode != NotificationMark.income) return null;
    List<NotificationToken> there = notificationTokens(from.sample);
    String word = tokens[i].text.toLowerCase();
    for (int j = 0; j < there.length; j++) {
      if (there[j].text.toLowerCase() != word) continue;
      NotificationMarks marks = from.marks.tapped(mode, j, there);
      if (marksMovedTo(sample!.message, sample: from.sample, marks: marks)?.sameAs(tapped) ?? false) {
        return (sample: from.sample, marks: marks);
      }
    }
    return null;
  }

  Future<void> changeApp() async {
    CapturedApp? app = await pickNotificationApp(
      context,
      subtitle: shownName,
      template: current,
      selected: package,
    );
    if (app == null || app.package == package) return;
    List<CapturedNotification> found = await notificationBridge.samples(app.package);
    if (!mounted) return;
    setState(() {
      // A name that starts with the app takes the new one.
      if (name != null && appLabel != null && name!.startsWith("$appLabel · ")) {
        name = "${app.label}${name!.substring(appLabel!.length)}";
      }
      package = app.package;
      appLabel = app.label;
      CapturedNotification? shown = marked ? sample : null;
      // The marks are on the words of a sample, and go with it.
      if (shown == null) marks = const NotificationMarks();
      if (shown == null) fuller = null;
      left.clear();
      samples = _distinct([?shown, ...found]);
      sampleIndex = shown == null ? _bestSample(samples) : 0;
    });
  }

  Future<void> rename() async {
    String? typed = await openTextSettingSheet(context, title: "name".tr(), initialValue: shownName);
    if (typed == null || !mounted) return;
    setState(() => name = typed.trim().isEmpty ? null : typed.trim());
  }

  Future<void> addAccount({String? card}) async {
    ExternalAccount? account = await pickShadowAccount(
      context,
      accounts: widget.accounts,
      subtitle: card == null ? shownName : notificationCardText(card),
    );
    if (account == null || !mounted) return;
    NotificationLink link = NotificationLink(accountPk: account.externalAccountPk, card: card);
    if (!links.contains(link)) setState(() => links.add(link));
  }

  Future<void> editLink(int index, List<String> cards) async {
    ExternalAccount? account = accountOf(links[index]);
    if (account == null) return;
    NotificationLinkChoice? choice = await openNotificationLinkSheet(
      context,
      link: links[index],
      account: account,
      templateName: shownName,
      cards: cards,
      readsCards: current?.readsCards ?? false,
      accounts: widget.accounts,
    );
    if (choice == null || !mounted) return;
    setState(() => links.replaceRange(index, index + 1, [?choice.link]));
  }

  Future<void> save() async {
    NotificationTemplate? template = current;
    if (template == null || !canSave) return;
    setState(() => busy = true);
    await saveLinkedTemplate(
      database,
      templatePk: widget.template?.pk,
      name: shownName,
      package: package!,
      appLabel: appLabel ?? package!,
      template: template,
      links: links,
      deviceId: _listeningDevice,
      sourceLabel: "external-source-notifications".tr(),
      samples: [if (!untouched) base.sample],
    );
    await _templatesChanged();
    if (mounted) popRoute(context, true);
  }

  Future<void> delete() async {
    List<String> names = {
      for (NotificationLink link in links)
        if (accountOf(link) case ExternalAccount account) shadowAccountName(context, account, listen: false),
    }.toList();
    dynamic confirmed = await openPopup(
      context,
      icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
      title: "notification-template-delete-title".tr(),
      subtitle: shownName,
      description: names.isEmpty
          ? "notification-template-delete-description".tr()
          : "notification-template-delete-accounts".tr(args: [names.join(", ")]),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "delete".tr(),
    );
    if (confirmed != true || !mounted) return;
    setState(() => busy = true);
    await deleteNotificationTemplate(database, widget.template!.pk);
    await _templatesChanged();
    if (mounted) popRoute(context, true);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !unsaved,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) discardChangesPopup(context, forceShow: true);
        },
        child: page(context),
      );

  Widget page(BuildContext context) {
    NotificationTemplate? template = current;
    List<OpenTemplate> templates = asked(template);
    List<NotificationToken> tokens = this.tokens;
    MarkedSampleParse? own =
        template != null && marked && !untouched ? readMarkedSample(template, sample!, marks) : null;
    // The cards that the samples name, with how many samples name each.
    Map<String, int> cards = {};
    if (template != null) {
      for (CapturedNotification n in samples) {
        String? card = template.parse(n).card;
        if (card == null) continue;
        String known = cards.keys.firstWhere((c) => sameNotificationCard(c, card), orElse: () => card);
        cards[known] = (cards[known] ?? 0) + 1;
      }
    }
    bool readsCards = template?.readsCards ?? false;
    return PageFramework(
      title: "notification-template-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        _Hint(
          text: samples.isEmpty
              ? "notification-template-no-samples".tr()
              : "notification-template-hint".tr(),
        ),
        if (sample != null) ...[
          _SampleCard(
            sample: sample!,
            appLabel: appLabel ?? "",
            tokens: tokens,
            marks: marks,
            required: marked ? marks.requiredIn(tokens) : const {},
            result: template == null
                ? null
                : _Result.of(
                    context,
                    own != null && !own.parse.ok ? own.parse : readBy(template, sample!),
                    currencyFor(sample!, templates),
                    otherWords: own != null && own.parse.ok && !own.asMarked,
                  ),
            onTap: tapWord,
          ),
          SizedBox(height: 10),
          SelectChips<NotificationMark>(
            items: NotificationMark.values,
            allowMultipleSelected: false,
            wrapped: true,
            padding: chipsBesideText,
            getSelected: (m) => m == mode,
            onSelected: (m) => setState(() => mode = m),
            getLabel: (m) => "notification-mark-${m.name}".tr(),
            getCustomSelectedColor: (m) => _markColor(context, m),
          ),
          _Hint(text: "notification-mark-${mode.name}-hint".tr()),
        ],
        if (samples.length > 1) ...[
          ExternalSectionHeader(title: "notification-template-other-samples".tr()),
          for (int i = 0; i < samples.length; i++)
            if (i != sampleIndex)
              _SampleResult(
                notification: samples[i],
                result: template == null
                    ? null
                    : _Result.of(context, readBy(template, samples[i]), currencyFor(samples[i], templates)),
                destination: template == null ? null : destinationOf(samples[i], template, templates),
                onTap: () => pickSample(i),
              ),
        ],
        ExternalSectionHeader(title: "accounts".tr()),
        ReorderableLinkRows(
          count: links.length,
          keyOf: (i) => ValueKey("notification-template-link-$i-${links[i].hashCode}"),
          onReorder: (from, to) => setState(() => links.insert(to, links.removeAt(from))),
          rowBuilder: (i, handle) {
            ExternalAccount? account = accountOf(links[i]);
            return NotificationLinkRow(
              key: ValueKey("notification-template-account-$i"),
              title: account == null ? "" : shadowAccountName(context, account),
              detail: account == null ? null : notificationLinkText(links[i], account, readsCards: readsCards),
              icon: shadowAccountIcon(),
              handle: handle,
              onTap: () => editLink(i, cards.keys.toList()),
            );
          },
        ),
        // When each account has a card of its own, the card alone decides.
        if (links.length > 1 && !(readsCards && _eachHasItsCard(links)))
          _Hint(
            text: {for (NotificationLink link in links) ?accountOf(link)?.currency.toLowerCase()}.length > 1
                ? "notification-accounts-by-currency".tr()
                : "notification-accounts-first".tr(),
          ),
        // Cards that no account takes.
        for (var MapEntry(key: card, value: count) in cards.entries)
          if (!links.any((l) => l.card == null || sameNotificationCard(card, l.card!)))
            NotificationLinkRow(
              key: ValueKey("notification-template-card-$card"),
              title: notificationCardText(card),
              detail: count == 1
                  ? "notification-card-found-one".tr()
                  : "notification-card-found".tr(args: [count.toString()]),
              icon: externalIcon(Icons.credit_card_outlined, Icons.credit_card_rounded),
              bold: false,
              onTap: () => addAccount(card: card),
            ),
        if (widget.accounts.isNotEmpty)
          NotificationLinkRow(
            key: const ValueKey("notification-template-add-account"),
            title: "add-account".tr(),
            icon: externalIcon(Icons.add_outlined, Icons.add_rounded),
            bold: false,
            chevron: false,
            onTap: addAccount,
          ),
        ExternalSectionHeader(title: "notification-source-manage".tr()),
        SettingsContainer(
          key: const ValueKey("notification-template-name"),
          title: "name".tr(),
          description: shownName,
          icon: externalIcon(Icons.edit_outlined, Icons.edit_rounded),
          onTap: rename,
        ),
        SettingsContainer(
          key: const ValueKey("notification-template-app"),
          title: "app".tr(),
          description: appLabel ?? "notification-setup-choose-app-first".tr(),
          icon: externalIcon(Icons.apps_outlined, Icons.apps_rounded),
          onTap: notificationBridge.available ? changeApp : null,
        ),
        if (widget.template != null)
          SettingsContainer(
            key: const ValueKey("notification-template-delete"),
            title: "notification-template-delete".tr(),
            description: "notification-template-delete-description".tr(),
            icon: externalIcon(Icons.delete_outlined, Icons.delete_rounded),
            onTap: busy ? null : delete,
          ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 18, 18, 30),
          child: Button(
            key: const ValueKey("notification-template-save"),
            label: "save".tr(),
            expandedLayout: true,
            disabled: !canSave,
            onTap: save,
          ),
        ),
      ],
    );
  }

  // Returns the currency of an amount that names none: that of the account that gets it, else of the first one.
  String? currencyFor(CapturedNotification n, List<OpenTemplate> templates) =>
      (readNotification(n, templates).route?.link.account ?? links.map(accountOf).nonNulls.firstOrNull)?.currency;

  // Returns where a sample goes, and whether that is a place at all. Null for one that this template doesn't read.
  (String, bool)? destinationOf(
    CapturedNotification n,
    NotificationTemplate template,
    List<OpenTemplate> templates,
  ) {
    NotificationParse parse = readBy(template, n);
    if (!parse.ok) return null;
    NotificationRoute? route = readNotification(n, templates).route;
    if (route != null) {
      return identical(route.template.linked.template, template)
          ? (
              [
                "→ ${shadowAccountText(context, route.link.account)}",
                if (!route.link.listens) "notification-source-paused".tr(),
              ].join(" · "),
              route.link.listens,
            )
          : ("notification-result-read-by".tr(args: [route.template.linked.name]), true);
    }
    return (
      parse.card == null || links.isEmpty
          ? "notification-result-no-account".tr()
          : "notification-result-card-no-account".tr(args: [notificationCardText(parse.card!)]),
      false,
    );
  }
}

// The texts that a template was made from, as they are stored with it.
List<Object?> _storedSamples(ExternalParseTemplate row) {
  try {
    Object? samples = jsonDecode(row.samples ?? "[]");
    return samples is List ? samples : const [];
  } catch (_) {
    return const [];
  }
}

// Adds an account to a template that exists, for the app `package`.
Future<void> linkAccountToTemplate(
  ExternalAccount account,
  LinkedTemplate template, {
  required String package,
  required String appLabel,
}) async {
  List<NotificationLink> links = [
    ...template.links,
    NotificationLink(accountPk: account.externalAccountPk),
  ];
  await saveLinkedTemplate(
    database,
    templatePk: template.pk,
    name: template.name,
    package: package,
    appLabel: appLabel,
    template: template.template!,
    links: links,
    deviceId: _listeningDevice,
    sourceLabel: "external-source-notifications".tr(),
  );
  await _templatesChanged();
}

// This device, when it can read notifications.
String? get _listeningDevice => notificationBridge.available ? clientID : null;

// Tells the listener which apps to keep notifications of, reads what waits in its queue, and drops the stored payments
// that are none any more. Those that the templates can read now are among the account's earlier notifications.
Future<void> _templatesChanged() async {
  await settleNotificationFailures(database, notificationFailures);
  await syncNotificationAllowList(database);
  await notificationBridge.stopCapture();
  drainNotificationsNow();
}

Color _markColor(BuildContext context, NotificationMark mark) => switch (mark) {
      NotificationMark.amount => getColor(context, "expenseAmount").withValues(alpha: 0.35),
      NotificationMark.original => const Color(0xFFE620C8).withValues(alpha: 0.3),
      NotificationMark.balance => Colors.lightGreen.withValues(alpha: 0.45),
      NotificationMark.merchant => Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
      NotificationMark.card => Colors.amber.withValues(alpha: 0.35),
      NotificationMark.required => Colors.teal.withValues(alpha: 0.35),
      NotificationMark.income => Colors.purple.withValues(alpha: 0.3),
    };

// Returns whether every link names a card, and no two of them the same one.
bool _eachHasItsCard(List<NotificationLink> links) => links.every((link) =>
    link.card != null && !links.any((other) => other != link && sameNotificationCard(link.card!, other.card ?? "")));

class _Hint extends StatelessWidget {
  const _Hint({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
        child: TextFont(
          text: text,
          fontSize: 14,
          maxLines: 8,
          textColor: externalSecondaryText(context),
        ),
      );
}

// The sample to mark: its app and time, each word as a chip in the color of its mark, and what the template reads from it.
class _SampleCard extends StatelessWidget {
  const _SampleCard({
    required this.sample,
    required this.appLabel,
    required this.tokens,
    required this.marks,
    required this.required,
    required this.result,
    required this.onTap,
  });

  final CapturedNotification sample;
  final String appLabel;
  final List<NotificationToken> tokens;
  final NotificationMarks marks;
  final Set<int> required;
  // Null while there is no template to read the sample with.
  final _Result? result;
  final void Function(int) onTap;

  @override
  Widget build(BuildContext context) {
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: [
              if (appLabel.isNotEmpty) appLabel,
              if (sample.id != _storedSample) getWordedTime(null, sample.postTime),
            ].join(" · "),
            fontSize: 13,
            textColor: externalSecondaryText(context),
          ),
          SizedBox(height: 8),
          Wrap(
            spacing: 4,
            runSpacing: 6,
            children: [
              for (int i = 0; i < tokens.length; i++)
                () {
                  NotificationMark? mark = marks.markOf(i) ??
                      (marks.income.contains(tokens[i].text.toLowerCase())
                          ? NotificationMark.income
                          : required.contains(i)
                              ? NotificationMark.required
                              : null);
                  return Tappable(
                    key: ValueKey("notification-token-$i"),
                    borderRadius: 8,
                    color: mark == null
                        ? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.4)
                        : _markColor(context, mark),
                    onTap: () => onTap(i),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.symmetric(horizontal: 7, vertical: 5),
                      child: TextFont(
                        text: tokens[i].text,
                        fontSize: 15,
                        fontWeight: mark == null ? FontWeight.normal : FontWeight.bold,
                      ),
                    ),
                  );
                }(),
            ],
          ),
          if (result?.detail != null)
            Padding(
              key: const ValueKey("notification-sample-result"),
              padding: const EdgeInsetsDirectional.only(top: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ResultMark(result: result!),
                  Expanded(child: TextFont(text: result!.detail!, fontSize: 15, maxLines: 5)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// How the page shows what a template made of a notification: ✓ with what it read, ✗ with the reason, or – when it takes
// it for no payment.
class _Result {
  const _Result(this.mark, {this.color, this.detail});

  // `currency` is that of an amount that names none. `otherWords` marks a sample that reads other words than the marked
  // ones.
  factory _Result.of(
    BuildContext context,
    NotificationParse parse,
    String? currency, {
    bool otherWords = false,
  }) {
    if (!parse.isTransaction) return _Result("–", detail: "notification-result-ignored".tr());
    if (!parse.ok) {
      return _Result(
        "✗",
        color: getColor(context, "expenseAmount"),
        detail: switch (parse.problem!) {
          NotificationParseProblem.noAmount => "notification-result-no-amount".tr(),
          NotificationParseProblem.noMerchant => "notification-result-no-merchant".tr(),
          NotificationParseProblem.unclearCurrency =>
            "notification-result-unclear-currency".tr(args: [parse.printedCurrency ?? ""]),
          _ => "notification-result-no-match".tr(),
        },
      );
    }
    AllWallets allWallets = Provider.of<AllWallets>(context, listen: false);
    bool balanceCounts = currency == null || parse.balanceIn(currency) != null;
    String read = [
      signedMoneyText(allWallets, parse.signedAmount!, currency: parse.currency ?? currency),
      if (parse.originalAmount != null)
        signedMoneyText(allWallets, parse.originalAmount!, currency: parse.originalCurrency, plus: false),
      if (parse.merchant != null) parse.merchant!,
      if (parse.card != null) notificationCardText(parse.card!),
      if (parse.balance != null)
        (balanceCounts ? "notification-result-balance" : "notification-result-balance-other-currency").tr(args: [
          signedMoneyText(allWallets, parse.balance!, currency: parse.balanceCurrency ?? currency, plus: false),
        ]),
    ].join(" · ");
    return otherWords
        ? _Result(
            "✗",
            color: getColor(context, "expenseAmount"),
            detail: "notification-result-other-words".tr(args: [read]),
          )
        : _Result("✓", color: getColor(context, "incomeAmount"), detail: read);
  }

  final String mark;
  final Color? color;
  final String? detail;
}

class _ResultMark extends StatelessWidget {
  const _ResultMark({required this.result});
  final _Result? result;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 24,
        child: TextFont(
          text: result?.mark ?? "·",
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: result?.color,
        ),
      );
}

// Another sample, what the template reads from it and where it goes. A tap makes it the sample to mark.
class _SampleResult extends StatelessWidget {
  const _SampleResult({
    required this.notification,
    required this.result,
    required this.destination,
    required this.onTap,
  });

  final CapturedNotification notification;
  // Null while there is no template.
  final _Result? result;
  final (String, bool)? destination;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      color: Colors.transparent,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _ResultMark(result: result),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: notification.message.replaceAll("\n", " · "), fontSize: 14, maxLines: 3),
                  if (result?.detail != null)
                    TextFont(
                      text: result!.detail!,
                      fontSize: 13,
                      maxLines: 4,
                      textColor: externalSecondaryText(context),
                    ),
                  if (destination case (String text, bool known))
                    AccountText(
                      text: text,
                      fontSize: 13,
                      maxLines: 2,
                      textColor: known
                          ? Theme.of(context).colorScheme.primary
                          : getColor(context, "warningOrange"),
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
