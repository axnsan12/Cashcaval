import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText, institutionOf;
import 'package:budget/pages/external/externalAccountPage.dart' show openTextSettingSheet;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/external/notificationLinks.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

// The rows and the sheet of the links between notification templates and shadow accounts (NT-01 to NT-04): which card
// and which currency an account takes.

// Chips start where the text around them does. Each chip has a margin of its own, which this takes off.
const EdgeInsetsDirectional chipsBesideText =
    EdgeInsetsDirectional.symmetric(horizontal: 18 - selectChipMargin);

// A card with an icon, a title and a line below it. It ends in a chevron, or in `handle`.
class NotificationLinkRow extends StatelessWidget {
  const NotificationLinkRow({
    required this.title,
    this.detail,
    this.icon,
    this.bold = true,
    this.chevron = true,
    this.handle,
    required this.onTap,
    super.key,
  });

  final String title;
  final String? detail;
  final IconData? icon;
  final bool bold;
  final bool chevron;
  final Widget? handle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ExternalCard(
        onTap: onTap,
        padding: EdgeInsetsDirectional.zero,
        child: Stack(
          children: [
            Padding(
              padding: ExternalCard.defaultPadding,
              child: Row(
                children: [
                  SizedBox(
                    width: 24,
                    child: Center(
                      child: Icon(icon, size: 22, color: Theme.of(context).colorScheme.secondary),
                    ),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextFont(
                          text: title,
                          fontSize: 16,
                          maxLines: 2,
                          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                        ),
                        if (detail != null)
                          TextFont(
                            text: detail!,
                            fontSize: 13,
                            maxLines: 3,
                            textColor: externalSecondaryText(context),
                          ),
                      ],
                    ),
                  ),
                  if (handle != null)
                    const SizedBox(width: 34)
                  else if (chevron && onTap != null)
                    Icon(
                      externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                      color: Theme.of(context).colorScheme.secondary,
                    ),
                ],
              ),
            ),
            // The handle reaches the edges of the card, so that a finger beside its icon drags too.
            if (handle != null) PositionedDirectional(top: 0, bottom: 0, end: 0, child: handle!),
          ],
        ),
      );
}

// Rows that the user can drag into another order. One row alone has no handle.
class ReorderableLinkRows extends StatelessWidget {
  const ReorderableLinkRows({
    required this.count,
    required this.rowBuilder,
    required this.keyOf,
    required this.onReorder,
    super.key,
  });

  final int count;
  final Widget Function(int index, Widget? handle) rowBuilder;
  final Key Function(int index) keyOf;
  // Called with the old place of a row and its new one.
  final void Function(int from, int to) onReorder;

  @override
  Widget build(BuildContext context) => ReorderableListView.builder(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        proxyDecorator: (child, _, __) => Material(type: MaterialType.transparency, child: child),
        itemCount: count,
        onReorderStart: (_) => HapticFeedback.heavyImpact(),
        onReorder: (from, to) => onReorder(from, to > from ? to - 1 : to),
        itemBuilder: (context, i) => KeyedSubtree(
          key: keyOf(i),
          child: rowBuilder(
            i,
            count == 1
                ? null
                : ReorderableDragStartListener(
                    index: i,
                    child: Container(
                      width: 58,
                      color: Colors.transparent,
                      alignment: AlignmentDirectional.centerEnd,
                      padding: const EdgeInsetsDirectional.only(end: 15),
                      child: Icon(
                        appStateSettings["outlinedIcons"] == true
                            ? Icons.drag_handle_outlined
                            : Icons.drag_handle_rounded,
                        color: externalSecondaryText(context),
                      ),
                    ),
                  ),
          ),
        ),
      );
}

// What a link takes, on one line: "Northbank Direct · Any currency". Without a card of its own, it says "Any card" when the
// template reads cards, and names the account's currency when it doesn't.
String notificationLinkText(NotificationLink link, ExternalAccount account, {required bool readsCards}) {
  String currency = account.currency.toUpperCase();
  return [
    if (link.card != null)
      notificationCardText(link.card!)
    else if (readsCards)
      "notification-link-any-card".tr()
    else if (!link.ownCurrencyOnly)
      currency,
    link.ownCurrencyOnly
        ? "notification-link-own-currency".tr(args: [currency])
        : "notification-link-any-currency".tr(),
  ].join(" · ");
}

// The icon before the name of a shadow account. A colored dot marks its Cashcaval account, which has the same name.
IconData shadowAccountIcon() => externalIcon(Icons.account_balance_outlined, Icons.account_balance_rounded);

// Lets the user pick one of `accounts`. Returns null when the sheet was closed.
Future<ExternalAccount?> pickShadowAccount(
  BuildContext context, {
  required List<ExternalAccount> accounts,
  ExternalAccount? selected,
  String? subtitle,
}) async {
  Map<String, ExternalAccount> byWallet = {for (ExternalAccount a in accounts) a.walletFk: a};
  ExternalAccount? picked;
  await openAccountPicker(
    context,
    () => AccountPicker(
      subtitle: subtitle,
      accounts: (all) => [
        for (TransactionWallet w in all)
          if (byWallet.containsKey(w.walletPk)) w,
      ],
      getDescription: (wallet) => institutionOf(byWallet[wallet.walletPk]),
      getSelected: (wallet) => wallet != null && wallet.walletPk == selected?.walletFk,
      onSelect: (wallet) => picked = byWallet[wallet?.walletPk],
    ),
  );
  return picked;
}

// What the user chose in the link sheet: the link as it is now, null for one that was removed.
class NotificationLinkChoice {
  const NotificationLinkChoice(this.link);
  final NotificationLink? link;
}

// Opens the sheet that says which card and currency an account takes from a template. `accounts` lets the user change the
// account too. `onEditTemplate` adds a button that opens the template instead. Returns null when nothing was chosen.
Future<NotificationLinkChoice?> openNotificationLinkSheet(
  BuildContext context, {
  required NotificationLink link,
  required ExternalAccount account,
  required String templateName,
  required List<String> cards,
  required bool readsCards,
  List<ExternalAccount> accounts = const [],
  VoidCallback? onEditTemplate,
}) async {
  dynamic chosen = await openBottomSheet(
    context,
    fullSnap: true,
    NotificationLinkSheet(
      link: link,
      account: account,
      templateName: templateName,
      cards: cards,
      readsCards: readsCards,
      accounts: accounts,
      onEditTemplate: onEditTemplate,
    ),
  );
  return chosen is NotificationLinkChoice ? chosen : null;
}

class NotificationLinkSheet extends StatefulWidget {
  const NotificationLinkSheet({
    required this.link,
    required this.account,
    required this.templateName,
    required this.cards,
    required this.readsCards,
    this.accounts = const [],
    this.onEditTemplate,
    super.key,
  });

  final NotificationLink link;
  final ExternalAccount account;
  final String templateName;
  // The cards that the samples of the template name.
  final List<String> cards;
  final bool readsCards;
  final List<ExternalAccount> accounts;
  final VoidCallback? onEditTemplate;

  @override
  State<NotificationLinkSheet> createState() => _NotificationLinkSheetState();
}

// The last chip of the cards, which lets the user type one.
const String _otherCard = "\u0000";

class _NotificationLinkSheetState extends State<NotificationLinkSheet> {
  late ExternalAccount account = widget.account;
  late String? card = widget.link.card;
  late bool ownCurrencyOnly = widget.link.ownCurrencyOnly;

  Future<void> pickAccount() async {
    ExternalAccount? picked = await pickShadowAccount(
      context,
      accounts: widget.accounts,
      selected: account,
      subtitle: widget.templateName,
    );
    if (picked != null && mounted) setState(() => account = picked);
  }

  Future<void> pickCard(String? chosen) async {
    if (chosen != _otherCard) return setState(() => card = chosen);
    String? typed = await openTextSettingSheet(
      context,
      title: "notification-mark-card".tr(),
      initialValue: card ?? "",
    );
    if (typed == null || !mounted) return;
    setState(() => card = typed.trim().isEmpty ? null : typed.trim());
  }

  Widget header(String title) => Padding(
        padding: const EdgeInsetsDirectional.only(top: 16, bottom: 6),
        child: TextFont(
          text: title,
          fontSize: 15,
          fontWeight: FontWeight.bold,
          textColor: Theme.of(context).colorScheme.primary,
        ),
      );

  // The sheet's text starts 18 from its edge, and so do the chips.
  Widget chips(Widget child) =>
      Transform.translate(offset: const Offset(-selectChipMargin, 0), child: child);

  @override
  Widget build(BuildContext context) {
    bool listed(String? c) => c != null && widget.cards.any((x) => sameNotificationCard(x, c));
    List<String?> cards = [
      null,
      ...widget.cards,
      if (card != null && !listed(card)) card,
      _otherCard,
    ];
    return PopupFramework(
      title: "notification-link-title".tr(),
      subtitle: widget.templateName,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Tappable(
            key: const ValueKey("notification-link-account"),
            borderRadius: 15,
            color: externalCardFill(context),
            onTap: widget.accounts.length > 1 ? pickAccount : null,
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(horizontal: 15, vertical: 13),
              child: Row(
                children: [
                  Icon(shadowAccountIcon(), size: 22, color: Theme.of(context).colorScheme.secondary),
                  SizedBox(width: 12),
                  Expanded(
                    child: TextFont(
                      text: shadowAccountName(context, account),
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      maxLines: 2,
                    ),
                  ),
                  SizedBox(width: 8),
                  TextFont(
                    text: account.currency.toUpperCase(),
                    fontSize: 14,
                    textColor: externalSecondaryText(context),
                  ),
                  if (widget.accounts.length > 1)
                    Icon(
                      externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
                      color: Theme.of(context).colorScheme.secondary,
                    ),
                ],
              ),
            ),
          ),
          if (widget.readsCards || card != null) ...[
            header("notification-mark-card".tr()),
            chips(SelectChips<String?>(
              key: const ValueKey("notification-link-cards"),
              items: cards,
              allowMultipleSelected: false,
              wrapped: true,
              padding: EdgeInsetsDirectional.zero,
              getSelected: (c) => c == null ? card == null : card != null && sameNotificationCard(c, card!),
              onSelected: pickCard,
              getLabel: (c) => switch (c) {
                null => "notification-link-any-card".tr(),
                _otherCard => "notification-link-other-card".tr(),
                String c => notificationCardText(c),
              },
            )),
          ],
          header("currency".tr()),
          chips(SelectChips<bool>(
            key: const ValueKey("notification-link-currency"),
            items: const [false, true],
            allowMultipleSelected: false,
            wrapped: true,
            padding: EdgeInsetsDirectional.zero,
            getSelected: (value) => value == ownCurrencyOnly,
            onSelected: (value) => setState(() => ownCurrencyOnly = value),
            getLabel: (value) => value
                ? "notification-link-own-currency".tr(args: [account.currency.toUpperCase()])
                : "notification-link-any-currency".tr(),
          )),
          SizedBox(height: 18),
          if (widget.onEditTemplate != null) ...[
            Button(
              key: const ValueKey("notification-link-edit-template"),
              label: "notification-edit-template".tr(),
              expandedLayout: true,
              color: Theme.of(context).colorScheme.secondaryContainer,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
              onTap: () {
                popRoute(context);
                widget.onEditTemplate!();
              },
            ),
            SizedBox(height: 10),
          ],
          Row(
            children: [
              Expanded(
                child: Button(
                  key: const ValueKey("notification-link-remove"),
                  label: "remove".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                  onTap: () => popRoute(context, const NotificationLinkChoice(null)),
                ),
              ),
              SizedBox(width: 13),
              Expanded(
                child: Button(
                  key: const ValueKey("notification-link-save"),
                  label: "save".tr(),
                  expandedLayout: true,
                  onTap: () => popRoute(
                    context,
                    NotificationLinkChoice(NotificationLink(
                      accountPk: account.externalAccountPk,
                      card: card,
                      ownCurrencyOnly: ownCurrencyOnly,
                    )),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
