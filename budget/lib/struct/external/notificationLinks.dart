import 'dart:convert';

import 'package:budget/database/tables.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:drift/drift.dart' show Value;

// Which account gets the payments that a notification template reads (docs/features/notification-templates.md §3, §5).
//
// A link connects a template with a shadow account, and says which card and currency it takes. The links are in the
// template's definition, in the order of its accounts, next to the template's app and its place in the list of
// templates. One notification goes to one account through one template (`readNotification`).
//
// The account's notification source holds its rows, the device that listens and the pause. Its config still names the
// account's first link, as {"package": "<app>", "templatePk": "<template>", "number": "4821"}, for devices with a version
// up to 7.4.0, which knows no links. A template without links of its own, such as one that these versions saved, takes
// them from there. "named" repeats what Cashcaval wrote there itself. When the rest differs from it, such a version
// changed the account's template or card, and the change goes into the links.

class NotificationLink {
  const NotificationLink({required this.accountPk, this.card, this.ownCurrencyOnly = false});

  // Returns null for a link that names no account.
  static NotificationLink? fromJson(Object? json) {
    if (json is! Map || json["account"] is! String) return null;
    String card = (json["card"] ?? "").toString().trim();
    return NotificationLink(
      accountPk: json["account"] as String,
      card: card.isEmpty ? null : card,
      ownCurrencyOnly: json["ownCurrencyOnly"] == true,
    );
  }

  final String accountPk;
  // The only card that the link takes, as digits or as a name. Null: any card.
  final String? card;
  // Whether amounts in another currency than the account's stay out.
  final bool ownCurrencyOnly;

  Map<String, Object?> toJson() => {
        "account": accountPk,
        if (card != null) "card": card,
        if (ownCurrencyOnly) "ownCurrencyOnly": true,
      };

  @override
  bool operator ==(Object other) =>
      other is NotificationLink &&
      other.accountPk == accountPk &&
      other.card == card &&
      other.ownCurrencyOnly == ownCurrencyOnly;

  @override
  int get hashCode => Object.hash(accountPk, card, ownCurrencyOnly);
}

// Returns whether a printed card is the one that a link names. Digits match when one ends with the other, so "4821" is
// "••4821" and "5704821". A name matches as a whole, without regard to case, spaces and punctuation. Printed digits also
// match a name that ends in them, such as "Visa 4821".
bool sameNotificationCard(String printed, String named) {
  String digits(String text) => text.replaceAll(RegExp(r'\D'), "");
  String plain(String text) => text.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), "");
  String p = plain(printed), n = plain(named);
  if (p.isEmpty || n.isEmpty) return false;
  if (p == n) return true;
  if (p != digits(printed)) return n == digits(named) && _endInSame(digits(printed), n);
  if (n == digits(named)) return _endInSame(p, n);
  String last = RegExp(r'\d{3,}$').stringMatch(n) ?? "";
  return p.length >= 3 && _endInSame(p, last);
}

bool _endInSame(String a, String b) => a.isNotEmpty && b.isNotEmpty && (a.endsWith(b) || b.endsWith(a));

// Returns a card as the app shows it: digits behind two dots, a name as it is.
String notificationCardText(String card) => RegExp(r'^\d+$').hasMatch(card) ? "••$card" : card;

// A stored notification template with its app and its links.
class LinkedTemplate {
  const LinkedTemplate({
    required this.row,
    required this.template,
    required this.package,
    required this.appLabel,
    required this.links,
    this.order,
    this.stored = true,
  });

  final ExternalParseTemplate row;
  // Null when the definition can't be read.
  final NotificationTemplate? template;
  // Null for a configuration from Cashew that has no app yet.
  final String? package;
  final String? appLabel;
  final List<NotificationLink> links;
  // The place among the templates of its app. Null: after those that have one.
  final int? order;
  // Whether the definition holds these links. It doesn't when they come from the sources.
  final bool stored;

  String get pk => row.externalParseTemplatePk;
  String get name => row.name;

  LinkedTemplate withPlace(int order) => _with(links: links, order: order, stored: stored);
  LinkedTemplate withLinks(List<NotificationLink> links) => _with(links: links, order: order, stored: false);

  LinkedTemplate _with({required List<NotificationLink> links, required int? order, required bool stored}) =>
      LinkedTemplate(
        row: row,
        template: template,
        package: package,
        appLabel: appLabel,
        links: links,
        order: order,
        stored: stored,
      );
}

Map<String, Object?> notificationDefinitionOf(ExternalParseTemplate row) {
  try {
    Object? definition = jsonDecode(row.definition);
    if (definition is Map<String, Object?>) return definition;
  } catch (_) {}
  return const {};
}

// A notification source's config, as versions without links read it. `changed` says that one of these wrote it last.
typedef _SourceConfig = ({String package, String? templatePk, String? number, String? appLabel, bool changed});

// What Cashcaval repeats of a config that it wrote, to know a change by a version without links.
const String _namedKey = "named";
List<Object?> _named(Map<String, Object?> config) => [config["package"], config["templatePk"], config["number"]];

_SourceConfig _configOf(FinanceDatabase db, ExternalSource source) {
  Map<String, dynamic> config = db.externalAccountsDao.configOf(source);
  String? text(String key) {
    String value = (config[key] ?? "").toString().trim();
    return value.isEmpty ? null : value;
  }

  return (
    package: text("package") ?? "",
    templatePk: text("templatePk"),
    number: text("number"),
    appLabel: text("appLabel"),
    changed: jsonEncode(config[_namedKey]) != jsonEncode(_named(config)),
  );
}

// Returns every notification template, in the order in which the templates of an app are asked. A template without links
// of its own takes those that the sources name. When these name several apps, the template is there once for each.
Future<List<LinkedTemplate>> loadNotificationTemplates(FinanceDatabase db) async {
  Set<String> accounts = {
    for (ExternalAccount a in await db.externalAccountsDao.getAccounts()) a.externalAccountPk,
  };
  List<(ExternalSource, _SourceConfig)> sources = [
    for (ExternalSource s in await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.notification))
      (s, _configOf(db, s)),
  ];
  List<LinkedTemplate> found = [];
  for (ExternalParseTemplate row in await db.externalAccountsDao.notificationTemplates()) {
    Map<String, Object?> definition = notificationDefinitionOf(row);
    NotificationTemplate? template = NotificationTemplate.fromDefinition(definition);
    int? order = definition["order"] is int ? definition["order"] as int : null;
    void add(String? package, String? appLabel, List<NotificationLink> links, {bool stored = true}) =>
        found.add(LinkedTemplate(
          row: row,
          template: template,
          package: package,
          appLabel: appLabel,
          order: order,
          stored: stored,
          links: [
            for (NotificationLink link in links)
              if (accounts.contains(link.accountPk)) link,
          ],
        ));
    if (definition["links"] case List links) {
      add(
        row.appPackage,
        definition["appLabel"]?.toString(),
        [for (Object? link in links) ?NotificationLink.fromJson(link)],
      );
      continue;
    }
    Map<String, List<(ExternalSource, _SourceConfig)>> byApp = {};
    for (var (ExternalSource source, _SourceConfig config) in sources) {
      if (config.templatePk != row.externalParseTemplatePk) continue;
      byApp.putIfAbsent(config.package, () => []).add((source, config));
    }
    if (byApp.isEmpty) add(row.appPackage, definition["appLabel"]?.toString(), const []);
    for (var MapEntry(key: package, value: users) in byApp.entries) {
      add(package, users.first.$2.appLabel, [
        for (var (ExternalSource source, _SourceConfig config) in users)
          NotificationLink(accountPk: source.externalAccountFk, card: config.number),
      ], stored: false);
    }
  }
  const int last = 1 << 40;
  found.sort((a, b) {
    int byOrder = (a.order ?? last).compareTo(b.order ?? last);
    if (byOrder != 0) return byOrder;
    int byDate = a.row.dateCreated.compareTo(b.row.dateCreated);
    return byDate != 0 ? byDate : a.pk.compareTo(b.pk);
  });
  for (var (ExternalSource source, _SourceConfig config) in sources) {
    if (config.changed && accounts.contains(source.externalAccountFk)) {
      _takeOver(found, source.externalAccountFk, config);
    }
  }
  return found;
}

// Puts what a version without links wrote into an account's source into the account's links. That version knew the
// account's first link only, so its choice takes the place of that one.
void _takeOver(List<LinkedTemplate> templates, String accountPk, _SourceConfig config) {
  int to = templates.indexWhere((t) => t.pk == config.templatePk && t.package == config.package);
  if (to == -1 || !templates[to].stored) return;
  bool ofAccount(NotificationLink l) => l.accountPk == accountPk;
  int from = templates.indexWhere((t) => t.links.any(ofAccount));
  NotificationLink? first = from == -1 ? null : templates[from].links.firstWhere(ofAccount);
  if (from == to && first!.card == config.number) return;
  NotificationLink link = NotificationLink(
    accountPk: accountPk,
    card: config.number,
    ownCurrencyOnly: from == to && first!.ownCurrencyOnly,
  );
  if (from == to) {
    templates[to] = templates[to].withLinks([
      for (NotificationLink l in templates[to].links)
        if (l == first) link else if (l != link) l,
    ]);
    return;
  }
  if (from != -1) {
    templates[from] = templates[from].withLinks([
      for (NotificationLink l in templates[from].links)
        if (l != first) l,
    ]);
  }
  if (!templates[to].links.any((l) => ofAccount(l) && l.card == config.number)) {
    templates[to] = templates[to].withLinks([...templates[to].links, link]);
  }
}

// A link with its account, and with the source that takes its rows. The source is missing while a template is edited.
// `listens` says whether this device reads for the account: the source is its own and isn't paused.
typedef OpenLink = ({NotificationLink link, ExternalAccount account, ExternalSource? source, bool listens});

// A template with its links to accounts that have a notification source.
typedef OpenTemplate = ({LinkedTemplate linked, List<OpenLink> links});

// Why a link takes a notification.
enum NotificationRouteReason {
  // It names the printed card.
  card,
  // Its account is in the printed currency, and another one that could take it is not.
  currency,
  // It is the first of the template's links that can take it.
  first,
}

typedef NotificationRoute = ({OpenTemplate template, OpenLink link, NotificationParse parse, NotificationRouteReason reason});

// What the templates of an app make of one notification.
class NotificationReading {
  const NotificationReading({required this.parses, this.route});
  // What each template that was asked read, in their order.
  final List<(OpenTemplate, NotificationParse)> parses;
  // The only template and account that take it, or null.
  final NotificationRoute? route;

  bool get isPayment => parses.any((p) => p.$2.isTransaction);

  // The template that read it although none of its accounts takes it, or null.
  OpenTemplate? get unplaced => route != null ? null : parses.where((p) => p.$2.ok).firstOrNull?.$1;

  // The templates that take it for a payment and can't read it. None when another one read it.
  Iterable<OpenTemplate> get unreadBy => route != null || unplaced != null
      ? const []
      : [for (var (OpenTemplate t, NotificationParse parse) in parses) if (parse.isTransaction) t];
}

// Reads a notification with the templates of its app, in their order. The first one that reads it and has a link for it
// takes it, and no other template is asked. An account that can't tell the amount or the currency doesn't take it.
//
// The account can be one that this device doesn't listen for, because it is paused or another device does. The payment
// goes nowhere then, and never to another account. Such an account has to be meant, though: by its card, or by a currency
// that no other account here has. By its place in a list alone, it takes nothing from an account that is listened for.
NotificationReading readNotification(CapturedNotification n, List<OpenTemplate> templates) {
  List<(OpenTemplate, NotificationParse)> parses = [];
  // The first account that takes it by its place and isn't listened for.
  NotificationRoute? closed;
  for (OpenTemplate template in templates) {
    NotificationParse? parse = template.linked.template?.parse(n);
    if (parse == null) continue;
    parses.add((template, parse));
    if (!parse.ok) continue;
    if (linkFor(parse, template.links) case (OpenLink link, NotificationRouteReason reason)) {
      NotificationParse own = parse.inAccount(link.account.currency);
      parses.last = (template, own);
      if (!own.ok) continue;
      NotificationRoute route = (template: template, link: link, parse: own, reason: reason);
      if (!link.listens && reason == NotificationRouteReason.first) {
        closed ??= route;
        continue;
      }
      // An account in the printed currency is meant more than one that is only next in the list.
      bool inCurrency(OpenLink l) => own.namesCurrency && parse.isIn(l.account.currency);
      return NotificationReading(
        parses: parses,
        route: closed != null && reason == NotificationRouteReason.first && inCurrency(closed.link) && !inCurrency(link)
            ? closed
            : route,
      );
    }
  }
  return NotificationReading(parses: parses, route: closed);
}

// Returns the link of a template that takes what it read, or null when none does. A link that names the card goes first,
// then one whose account is in the printed currency, then the order of the links. Among those that nothing but the order
// tells apart, the ones that this device listens for go first. When the template reads no card, a link for one card takes
// the notification only when it is the only link.
(OpenLink, NotificationRouteReason)? linkFor(NotificationParse parse, List<OpenLink> links) {
  bool named(OpenLink l) =>
      parse.card != null && l.link.card != null && sameNotificationCard(parse.card!, l.link.card!);
  bool inCurrency(OpenLink l) => parse.namesCurrency && parse.isIn(l.account.currency);
  List<OpenLink> open = [
    for (OpenLink l in links)
      if ((l.link.card == null || named(l) || parse.card == null && links.length == 1) &&
          (!l.link.ownCurrencyOnly || !parse.namesCurrency || inCurrency(l)))
        l,
  ];
  if (open.isEmpty) return null;
  List<OpenLink> byCard = open.where(named).toList();
  if (byCard.length == 1) return (byCard.single, NotificationRouteReason.card);
  List<OpenLink> left = byCard.isEmpty ? open : byCard;
  OpenLink first(List<OpenLink> links) => links.where((l) => l.listens).firstOrNull ?? links.first;
  List<OpenLink> byCurrency = left.where(inCurrency).toList();
  if (byCurrency.isNotEmpty && byCurrency.length < left.length) {
    return (first(byCurrency), NotificationRouteReason.currency);
  }
  return (first(left), byCard.isEmpty ? NotificationRouteReason.first : NotificationRouteReason.card);
}

// Returns the templates that link an account with a notification source, with these links. `listens` picks the sources
// that this device reads for.
Future<List<OpenTemplate>> openTemplates(
  FinanceDatabase db,
  bool Function(ExternalSource) listens,
) async {
  Map<String, ExternalAccount> accounts = {
    for (ExternalAccount a in await db.externalAccountsDao.getAccounts()) a.externalAccountPk: a,
  };
  // The one that listens counts when an account has two.
  Map<String, ExternalSource> sources = {};
  for (ExternalSource s in await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.notification)) {
    if (!sources.containsKey(s.externalAccountFk) || listens(s)) sources[s.externalAccountFk] = s;
  }
  return [
    for (LinkedTemplate t in await loadNotificationTemplates(db))
      if ([
        for (NotificationLink link in t.links)
          if ((accounts[link.accountPk], sources[link.accountPk]) case (ExternalAccount account, ExternalSource source))
            (link: link, account: account, source: source, listens: listens(source)),
      ] case List<OpenLink> links when links.isNotEmpty)
        (linked: t, links: links),
  ];
}

// Writes the links that the sources name into their templates, so that a change of one template or source leaves the
// other links as they are. A template that is used for several apps becomes one template for each.
//
// Every device does this by itself, before it knows what the others changed. So the rows keep their times
// (storage.md §5.1), and a template that is added gets the same key everywhere. The sources then name the links as they
// are, so that the next change by a version without links shows.
Future<void> keepNotificationLinks(FinanceDatabase db) async {
  Set<String> kept = {};
  for (LinkedTemplate t in await loadNotificationTemplates(db)) {
    if (t.stored || (t.links.isEmpty && notificationDefinitionOf(t.row)["links"] is! List)) continue;
    if (notificationDefinitionOf(t.row).isEmpty) continue;
    if (kept.add(t.pk)) {
      await _write(db, t, templatePk: t.pk, keepTime: true);
      continue;
    }
    String pk = "${t.pk}@${t.package}";
    await _write(db, t, templatePk: pk, keepTime: true);
    for (NotificationLink link in t.links) {
      ExternalSource? source = await _sourceOf(db, link.accountPk);
      if (source == null) continue;
      Map<String, dynamic> config = {...db.externalAccountsDao.configOf(source), "templatePk": pk};
      await db.externalAccountsDao.updateSource(source.copyWith(config: jsonEncode(config)), keepTime: true);
    }
  }
  await _nameFirstLinks(db);
}

Future<ExternalSource?> _sourceOf(FinanceDatabase db, String accountPk) async =>
    (await db.externalAccountsDao.getSources(accountPk))
        .where((s) => s.kind == ExternalSourceKind.notification)
        .firstOrNull;

// Stores a template with its links under a key. With `keepTime`, the row keeps its time, so that any change by the user on
// another device wins over it.
Future<void> _write(
  FinanceDatabase db,
  LinkedTemplate t, {
  required String templatePk,
  bool keepTime = false,
}) =>
    db.externalAccountsDao.saveNotificationTemplate(
      templatePk: templatePk,
      name: t.name,
      appPackage: t.package,
      definition: {
        ...notificationDefinitionOf(t.row),
        if (t.appLabel != null) "appLabel": t.appLabel,
        if (t.order != null) "order": t.order,
        "links": [for (NotificationLink link in t.links) link.toJson()],
      },
      timeOf: keepTime ? t.row : null,
    );

// Names each account's first link in the config of its source, for versions that know no links. It follows from the links,
// so the source keeps its time.
Future<void> _nameFirstLinks(FinanceDatabase db) async {
  List<LinkedTemplate> templates = await loadNotificationTemplates(db);
  for (ExternalSource source
      in await db.externalAccountsDao.sourcesOfKind(ExternalSourceKind.notification)) {
    Map<String, dynamic> config = db.externalAccountsDao.configOf(source);
    // A template that isn't here yet can come with the next sync.
    if (config["templatePk"] is String &&
        _configOf(db, source).changed &&
        !templates.any((t) => t.pk == config["templatePk"])) {
      continue;
    }
    Map<String, Object?> next = {...config}
      ..removeWhere((key, _) => const {"package", "templatePk", "number", "appLabel", _namedKey}.contains(key));
    for (LinkedTemplate t in templates) {
      NotificationLink? link =
          t.links.where((l) => l.accountPk == source.externalAccountFk).firstOrNull;
      if (link == null || t.package == null) continue;
      next.addAll({
        "package": t.package,
        "templatePk": t.pk,
        if (link.card != null) "number": link.card,
        if (t.appLabel != null) "appLabel": t.appLabel,
      });
      break;
    }
    if (next["templatePk"] != null) next[_namedKey] = _named(next);
    if (jsonEncode(next) != jsonEncode(config)) {
      await db.externalAccountsDao.updateSource(source.copyWith(config: jsonEncode(next)), keepTime: true);
    }
  }
}

// Gives every template of an app its place, in the order in which they are asked. Returns the place after the last.
Future<int> _givePlaces(FinanceDatabase db, String package) async {
  int next = 0;
  for (LinkedTemplate t in await loadNotificationTemplates(db)) {
    if (t.package != package) continue;
    if (t.order == null || t.order! < next) {
      await _write(db, t.withPlace(next), templatePk: t.pk, keepTime: true);
      next++;
    } else {
      next = t.order! + 1;
    }
  }
  return next;
}

// Makes this device listen for an account that no device listens for, with a notification source that is added when the
// account has none. A device that listens already goes on, and a paused source stays paused. `deviceId` is null where
// notifications can't be read, such as on the web: a phone can take the account over on its page then.
Future<void> _listenFor(FinanceDatabase db, String accountPk, String? deviceId, String label) async {
  ExternalSource source = await db.externalAccountsDao.sourceOfKind(
    accountPk,
    ExternalSourceKind.notification,
    label: label,
  );
  if (source.deviceId != null || deviceId == null) return;
  await db.externalAccountsDao.updateSource(source.copyWith(deviceId: Value(deviceId)));
}

// Saves a notification template: a new one when `templatePk` is null. An account that it links for the first time gets a
// notification source when it has none, and this device listens for it when no other does. A template keeps its place
// among those of its app, and a new one goes last. Returns the template's key.
Future<String> saveLinkedTemplate(
  FinanceDatabase db, {
  String? templatePk,
  required String name,
  required String package,
  required String appLabel,
  required NotificationTemplate template,
  required List<NotificationLink> links,
  required String? deviceId,
  required String sourceLabel,
  List<String> samples = const [],
}) =>
    db.transaction(() async {
      await keepNotificationLinks(db);
      int last = await _givePlaces(db, package);
      LinkedTemplate? old = templatePk == null
          ? null
          : (await loadNotificationTemplates(db)).where((t) => t.pk == templatePk).firstOrNull;
      Set<String> linkedBefore = {for (NotificationLink link in old?.links ?? const []) link.accountPk};
      String pk = await db.externalAccountsDao.saveNotificationTemplate(
        templatePk: templatePk,
        name: name,
        appPackage: package,
        definition: {
          ...template.toDefinition(),
          "appLabel": appLabel,
          "order": old?.package == package ? old?.order ?? last : last,
          "links": [for (NotificationLink link in links) link.toJson()],
        },
        samples: samples,
      );
      for (String accountPk in {for (NotificationLink link in links) link.accountPk}) {
        if (!linkedBefore.contains(accountPk)) await _listenFor(db, accountPk, deviceId, sourceLabel);
      }
      await _nameFirstLinks(db);
      return pk;
    });

// Adds a link to a template, replaces `replaced` with it, or removes `replaced` when `link` is null. This device listens
// for an account that the template didn't have before, when no other does.
Future<void> setTemplateLink(
  FinanceDatabase db,
  String templatePk, {
  required NotificationLink? replaced,
  required NotificationLink? link,
  required String? deviceId,
  required String sourceLabel,
}) =>
    db.transaction(() async {
      await keepNotificationLinks(db);
      LinkedTemplate? t =
          (await loadNotificationTemplates(db)).where((t) => t.pk == templatePk).firstOrNull;
      if (t == null) return;
      List<NotificationLink> links = [...t.links];
      int at = replaced == null ? -1 : links.indexOf(replaced);
      if (at == -1) {
        if (link != null) links.add(link);
      } else {
        links.replaceRange(at, at + 1, [?link]);
      }
      await _write(db, t.withLinks(links), templatePk: t.pk);
      if (link != null && !t.links.any((l) => l.accountPk == link.accountPk)) {
        await _listenFor(db, link.accountPk, deviceId, sourceLabel);
      }
      await _nameFirstLinks(db);
    });

// Puts the templates of one app in the given order.
Future<void> orderNotificationTemplates(FinanceDatabase db, List<String> templatePks) =>
    db.transaction(() async {
      await keepNotificationLinks(db);
      Map<String, LinkedTemplate> templates = {
        for (LinkedTemplate t in await loadNotificationTemplates(db)) t.pk: t,
      };
      for (int i = 0; i < templatePks.length; i++) {
        LinkedTemplate? t = templates[templatePks[i]];
        if (t == null || t.order == i) continue;
        await _write(db, t.withPlace(i), templatePk: t.pk);
      }
      await _nameFirstLinks(db);
    });

// Deletes a template with its links. The rows that it read stay.
Future<void> deleteNotificationTemplate(FinanceDatabase db, String templatePk) => db.transaction(() async {
      await keepNotificationLinks(db);
      await db.externalAccountsDao.deleteTemplate(templatePk);
      await _nameFirstLinks(db);
    });

// Takes an account out of every template, when its notification source is removed.
Future<void> removeAccountLinks(FinanceDatabase db, String accountPk) => db.transaction(() async {
      await keepNotificationLinks(db);
      for (LinkedTemplate t in await loadNotificationTemplates(db)) {
        if (!t.links.any((l) => l.accountPk == accountPk)) continue;
        await _write(
          db,
          t.withLinks([for (NotificationLink l in t.links) if (l.accountPk != accountPk) l]),
          templatePk: t.pk,
        );
      }
      await _nameFirstLinks(db);
    });
