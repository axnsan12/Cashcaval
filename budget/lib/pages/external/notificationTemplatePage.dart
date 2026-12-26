import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationSourcePage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/notificationRuntime.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/notificationTemplate.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:drift/drift.dart' show Value;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// The template builder (EA-16): the user taps words in a sample to mark the amount, the merchant,
// and optionally the currency, the card number and direction words. Cashcaval writes the pattern and
// reads every other sample with it, live, showing ✓, ✗ with the reason, or – for a notification that
// isn't a transaction. Below: the filter, the card number that routes rows to this account, and the
// account's setting for new rows. Save writes the template and the account's notification source,
// which listens on this phone. A template that exists already (one converted from Cashew, or the
// source's own) can be kept as it is.

enum _MarkMode { amount, merchant, currency, number, direction }

// Opens the template builder for an account. Returns whether it saved.
Future<bool> openNotificationTemplatePage(
  BuildContext context, {
  required ExternalAccount account,
  required String package,
  required String appLabel,
  required List<CapturedNotification> samples,
  ExternalParseTemplate? template,
  String? initialNumber,
}) async {
  dynamic saved = await pushRoute(
    context,
    NotificationTemplatePage(
      account: account,
      package: package,
      appLabel: appLabel,
      samples: samples,
      template: template,
      initialNumber: initialNumber,
    ),
  );
  return saved == true;
}

class NotificationTemplatePage extends StatefulWidget {
  const NotificationTemplatePage({
    required this.account,
    required this.package,
    required this.appLabel,
    required this.samples,
    this.template,
    this.initialNumber,
    super.key,
  });

  final ExternalAccount account;
  final String package;
  final String appLabel;
  final List<CapturedNotification> samples;
  // A template to keep as it is, unless the user marks a sample.
  final ExternalParseTemplate? template;
  final String? initialNumber;

  @override
  State<NotificationTemplatePage> createState() => _NotificationTemplatePageState();
}

class _NotificationTemplatePageState extends State<NotificationTemplatePage> {
  // The newest sample that prints an amount, else the newest.
  late int sampleIndex = () {
    int found = widget.samples.indexWhere(
      (n) => RegExp(r'\d[.,]\d{2}(\D|$)').hasMatch(n.message),
    );
    return found == -1 ? 0 : found;
  }();
  _MarkMode mode = _MarkMode.amount;
  Map<NotificationField, (int, int)> marks = {};
  List<String> creditWords = [];
  late final TextEditingController contains = TextEditingController(
    text: existing?.contains.join(", ") ?? "",
  );
  late final TextEditingController number = TextEditingController(
    text: widget.initialNumber ?? "",
  );
  bool containsEdited = false;
  bool numberEdited = false;
  late ExternalNewRowAction newRowAction = widget.account.newRowAction;
  bool saving = false;

  NotificationTemplate? get existing {
    ExternalParseTemplate? t = widget.template;
    if (t == null) return null;
    try {
      return NotificationTemplate.fromDefinition(
        Map<String, Object?>.from(jsonDecode(t.definition) as Map),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    contains.dispose();
    number.dispose();
    super.dispose();
  }

  CapturedNotification? get sample =>
      widget.samples.isEmpty ? null : widget.samples[sampleIndex];

  List<NotificationToken> get tokens =>
      sample == null ? const [] : notificationTokens(sample!.message);

  bool get marked =>
      marks.containsKey(NotificationField.amount) && marks.containsKey(NotificationField.merchant);

  // The template the page would save: the one built from the marks, else the existing one.
  NotificationTemplate? get current {
    if (marked && sample != null) {
      return buildMarkedTemplate(
        sample!.message,
        marks,
        creditWords: creditWords,
        contains: containsEdited
            ? [for (String c in contains.text.split(",")) if (c.trim().isNotEmpty) c.trim()]
            : null,
        defaultCategoryFk: existing?.defaultCategoryFk,
      );
    }
    return existing;
  }

  NotificationField? _fieldOf(_MarkMode m) => switch (m) {
        _MarkMode.amount => NotificationField.amount,
        _MarkMode.merchant => NotificationField.merchant,
        _MarkMode.currency => NotificationField.currency,
        _MarkMode.number => NotificationField.number,
        _MarkMode.direction => null,
      };

  NotificationField? _markOf(int i) {
    for (MapEntry<NotificationField, (int, int)> e in marks.entries) {
      if (i >= e.value.$1 && i <= e.value.$2) return e.key;
    }
    return null;
  }

  void tapToken(int i) {
    NotificationField? field = _fieldOf(mode);
    setState(() {
      if (field == null) {
        String word = tokens[i].text.toLowerCase();
        creditWords.contains(word) ? creditWords.remove(word) : creditWords.add(word);
        return;
      }
      (int, int)? range = marks[field];
      if (field == NotificationField.merchant && range != null) {
        var (start, end) = range;
        if (i == end + 1) {
          marks[field] = (start, i);
        } else if (i == start - 1) {
          marks[field] = (i, end);
        } else if (i == end && end > start) {
          marks[field] = (start, end - 1);
        } else if (i == start && end > start) {
          marks[field] = (start + 1, end);
        } else if (i == start && i == end) {
          marks.remove(field);
        } else {
          marks[field] = (i, i);
        }
      } else if (range != null && range.$1 == i && range.$2 == i) {
        marks.remove(field);
      } else {
        marks.removeWhere((f, r) => f != field && i >= r.$1 && i <= r.$2);
        marks[field] = (i, i);
      }
      if (!containsEdited) {
        NotificationTemplate? t = current;
        contains.text = t?.contains.join(", ") ?? "";
      }
      if (!numberEdited && field == NotificationField.number && marks[field] != null) {
        number.text = tokens[i].text;
      }
    });
  }

  void pickSample(int index) {
    setState(() {
      sampleIndex = index;
      marks = {};
      creditWords = [];
      if (!containsEdited) contains.text = existing?.contains.join(", ") ?? "";
    });
  }

  Future<void> save() async {
    NotificationTemplate? template = current;
    if (template == null || saving) return;
    setState(() => saving = true);
    String templatePk;
    if (marked || widget.template == null) {
      templatePk = await database.externalAccountsDao.saveNotificationTemplate(
        templatePk: widget.template?.origin == ExternalTemplateOrigin.user
            ? widget.template?.externalParseTemplatePk
            : null,
        name: "notification-template-name".tr(args: [widget.appLabel]),
        appPackage: widget.package,
        definition: template.toDefinition(),
        samples: [if (sample != null) sample!.message],
      );
    } else {
      templatePk = widget.template!.externalParseTemplatePk;
    }
    await saveNotificationSource(
      account: widget.account,
      config: NotificationSourceConfig(
        package: widget.package,
        templatePk: templatePk,
        number: number.text.trim().isEmpty ? null : number.text.trim(),
      ),
      appLabel: widget.appLabel,
      newRowAction: newRowAction,
    );
    if (mounted) popRoute(context, true);
  }

  @override
  Widget build(BuildContext context) {
    NotificationTemplate? template = current;
    return PageFramework(
      title: "notification-template-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        _Hint(
          text: widget.samples.isEmpty
              ? "notification-template-no-samples".tr()
              : "notification-template-hint".tr(),
        ),
        if (sample != null) ...[
          _SampleCard(
            sample: sample!,
            appLabel: widget.appLabel,
            tokens: tokens,
            markOf: _markOf,
            creditWords: creditWords,
            onTap: tapToken,
          ),
          SelectChips<_MarkMode>(
            items: _MarkMode.values,
            allowMultipleSelected: false,
            wrapped: true,
            extraHorizontalPadding: 13,
            getSelected: (m) => m == mode,
            onSelected: (m) => setState(() => mode = m),
            getLabel: (m) => switch (m) {
              _MarkMode.amount => "notification-mark-amount".tr(),
              _MarkMode.merchant => "notification-mark-merchant".tr(),
              _MarkMode.currency => "notification-mark-currency".tr(),
              _MarkMode.number => "notification-mark-number".tr(),
              _MarkMode.direction => "notification-mark-direction".tr(),
            },
            getCustomSelectedColor: (m) => _markColor(context, _fieldOf(m)),
          ),
          if (mode == _MarkMode.direction)
            _Hint(text: "notification-mark-direction-hint".tr()),
        ],
        if (widget.samples.length > 1) ...[
          SettingsHeader(title: "notification-template-other-samples".tr()),
          for (int i = 0; i < widget.samples.length; i++)
            if (i != sampleIndex)
              _SampleResult(
                notification: widget.samples[i],
                template: template,
                onTap: () => pickSample(i),
              ),
        ],
        SettingsHeader(title: "notification-template-filter".tr()),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: TextInput(
            key: const ValueKey("notification-template-contains"),
            labelText: "notification-template-filter-hint".tr(),
            controller: contains,
            padding: EdgeInsetsDirectional.zero,
            onChanged: (_) => setState(() => containsEdited = true),
          ),
        ),
        SettingsHeader(title: "notification-template-route".tr()),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: Row(
            children: [
              Expanded(
                child: TextInput(
                  key: const ValueKey("notification-template-number"),
                  labelText: "notification-template-number".tr(),
                  controller: number,
                  padding: EdgeInsetsDirectional.zero,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() => numberEdited = true),
                ),
              ),
              SizedBox(width: 12),
              Flexible(
                child: TextFont(
                  text: "→ " + widget.account.name,
                  fontSize: 15,
                  maxLines: 2,
                ),
              ),
            ],
          ),
        ),
        _Hint(text: "notification-template-number-hint".tr()),
        SettingsHeader(title: "notification-new-rows".tr()),
        NewRowActionChips(
          selected: newRowAction,
          onSelected: (a) => setState(() => newRowAction = a),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 18, 18, 30),
          child: Button(
            key: const ValueKey("notification-template-save"),
            label: "save".tr(),
            expandedLayout: true,
            disabled: template == null || saving,
            onTap: save,
          ),
        ),
      ],
    );
  }
}

// Saves an account's notification source: its config, this phone as the listening device, and the
// account's setting for new rows. Then the listener's allow-list follows, and the queue drains.
Future<void> saveNotificationSource({
  required ExternalAccount account,
  required NotificationSourceConfig config,
  required String appLabel,
  ExternalNewRowAction? newRowAction,
}) async {
  ExternalSource source = await database.externalAccountsDao.sourceOfKind(
    account.externalAccountPk,
    ExternalSourceKind.notification,
    label: "external-source-notifications".tr(),
  );
  await database.externalAccountsDao.updateSource(source.copyWith(
    config: jsonEncode({...config.toJson(), "appLabel": appLabel}),
    deviceId: Value(clientID),
    paused: false,
  ));
  if (newRowAction != null && newRowAction != account.newRowAction) {
    ExternalAccount? fresh = await database.externalAccountsDao.getAccount(account.externalAccountPk);
    if (fresh != null) {
      await database.externalAccountsDao.updateAccount(fresh.copyWith(newRowAction: newRowAction));
    }
  }
  await syncNotificationAllowList(database);
  await notificationBridge.stopCapture();
  drainNotificationsNow();
}

Color _markColor(BuildContext context, NotificationField? field) => switch (field) {
      NotificationField.amount => getColor(context, "expenseAmount").withValues(alpha: 0.35),
      NotificationField.merchant => Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
      NotificationField.currency => Colors.teal.withValues(alpha: 0.35),
      NotificationField.number => Colors.amber.withValues(alpha: 0.35),
      null => Colors.purple.withValues(alpha: 0.3),
    };

class _Hint extends StatelessWidget {
  const _Hint({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 6),
        child: TextFont(
          text: text,
          fontSize: 14,
          maxLines: 6,
          textColor: externalSecondaryText(context),
        ),
      );
}

// The sample to mark: its app and time, then each token as a chip in the color of its mark.
class _SampleCard extends StatelessWidget {
  const _SampleCard({
    required this.sample,
    required this.appLabel,
    required this.tokens,
    required this.markOf,
    required this.creditWords,
    required this.onTap,
  });

  final CapturedNotification sample;
  final String appLabel;
  final List<NotificationToken> tokens;
  final NotificationField? Function(int) markOf;
  final List<String> creditWords;
  final void Function(int) onTap;

  @override
  Widget build(BuildContext context) {
    return ExternalCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            text: appLabel + " · " + getWordedTime(null, sample.postTime),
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
                  NotificationField? field = markOf(i);
                  bool direction = creditWords.contains(tokens[i].text.toLowerCase());
                  Color? fill = field != null
                      ? _markColor(context, field)
                      : direction
                          ? _markColor(context, null)
                          : null;
                  return Tappable(
                    key: ValueKey("notification-token-$i"),
                    borderRadius: 8,
                    color: fill ?? Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.4),
                    onTap: () => onTap(i),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.symmetric(horizontal: 7, vertical: 5),
                      child: TextFont(
                        text: tokens[i].text,
                        fontSize: 15,
                        fontWeight: field != null ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                  );
                }(),
            ],
          ),
        ],
      ),
    );
  }
}

// Another sample, read with the template: ✓ with what it read, ✗ with the reason, or – when the
// filter leaves it out. A tap makes it the sample to mark.
class _SampleResult extends StatelessWidget {
  const _SampleResult({required this.notification, required this.template, required this.onTap});

  final CapturedNotification notification;
  final NotificationTemplate? template;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    NotificationParse? parse = template?.parse(notification);
    String mark;
    String? detail;
    Color? color;
    if (parse == null) {
      mark = "·";
    } else if (!parse.isTransaction) {
      mark = "–";
      detail = "notification-result-ignored".tr();
    } else if (parse.ok) {
      mark = "✓";
      color = getColor(context, "incomeAmount");
      detail = signedMoneyText(
            Provider.of<AllWallets>(context, listen: false),
            parse.signedAmount!,
            currency: parse.currency,
          ) +
          " · ${parse.merchant}" +
          (parse.number == null ? "" : " · ••${parse.number}");
    } else {
      mark = "✗";
      color = getColor(context, "expenseAmount");
      detail = switch (parse.problem!) {
        NotificationParseProblem.noMatch => "notification-result-no-match".tr(),
        NotificationParseProblem.noAmount => "notification-result-no-amount".tr(),
        NotificationParseProblem.noMerchant => "notification-result-no-merchant".tr(),
        NotificationParseProblem.filtered => "notification-result-ignored".tr(),
      };
    }
    return Tappable(
      color: Colors.transparent,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(horizontal: 18, vertical: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 24,
              child: TextFont(text: mark, fontSize: 16, fontWeight: FontWeight.bold, textColor: color),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(text: notification.message.replaceAll("\n", " · "), fontSize: 14, maxLines: 3),
                  if (detail != null)
                    TextFont(
                      text: detail,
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
