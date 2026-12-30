import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/balanceForm.dart' show BalanceFormAccount;
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/balanceDue.dart';
import 'package:budget/struct/external/balanceReminders.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/balanceDueMark.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/notificationsSettings.dart' show initializeNotificationsPlatform;
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/timeDigits.dart';
import 'package:budget/widgets/util/showTimePicker.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// How often the balance of a shadow account is due to be checked, and the reminders of that (docs/features/
// balance-checks.md, BC-10 and BC-11).

// "Every 2 weeks"
String checkIntervalText(int days) => switch (days) {
      <= 0 => "check-reminder-off".tr(),
      1 => "check-reminder-day".tr(),
      7 => "check-reminder-week".tr(),
      14 => "check-reminder-two-weeks".tr(),
      30 => "check-reminder-month".tr(),
      90 => "check-reminder-three-months".tr(),
      _ => "check-reminder-days".tr(args: [days.toString()]),
    };

// "Every 2 weeks · next Jan 10", or "· last Dec 3" once the check is due.
String checkReminderText(BalanceDue due) => [
      checkIntervalText(checkDaysOf(due.account)),
      if (!due.isDue(DateTime.now()))
        if (due.due case DateTime next) "check-reminder-next".tr(args: [balanceDueDayText(next)]),
      if (due.isDue(DateTime.now()))
        due.lastBalance == null
            ? "check-reminder-no-balance".tr()
            : "check-reminder-last".tr(args: [balanceDueDayText(due.lastBalance!)]),
    ].join(" · ");

// Asks how often the account's balance is due to be checked. Each choice counts at once.
Future<void> openCheckReminderSheet(BuildContext context, ExternalAccount account) => openBottomSheet(
      context,
      CheckReminderSheet(account: account),
    );

class CheckReminderSheet extends StatelessWidget {
  const CheckReminderSheet({required this.account, super.key});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) => PopupFramework(
        title: "check-reminder".tr(),
        customSubtitleWidget: BalanceFormAccount(account: account),
        child: BalanceDuesWatch(
          builder: (context, dues) {
            BalanceDue? due = dues?[account.externalAccountPk];
            if (due == null) return SizedBox.shrink();
            int days = checkDaysOf(due.account);
            DateTime? next = due.due;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // The chips have a margin, and the first one lines up with the title.
                Transform.translate(
                  offset: Offset(-selectChipMargin * directionalityReverse(context), 0),
                  child: SelectChips<int>(
                    key: const ValueKey("check-reminder-choices"),
                    wrapped: true,
                    allowMultipleSelected: false,
                    padding: EdgeInsetsDirectional.zero,
                    items: [...checkDayChoices, if (!checkDayChoices.contains(days)) days],
                    getLabel: checkIntervalText,
                    getSelected: (choice) => choice == days,
                    onSelected: (choice) =>
                        database.externalAccountsDao.setCheckDays(account.externalAccountPk, choice),
                  ),
                ),
                SizedBox(height: 14),
                TextFont(
                  key: const ValueKey("check-reminder-next"),
                  // An empty line keeps the sheet's height.
                  text: next == null
                      ? ""
                      : due.isDue(DateTime.now())
                          ? balanceLastCheckedText(due)
                          : "check-reminder-next-check".tr(args: [balanceDueDayText(next)]),
                  fontSize: 14,
                  maxLines: 2,
                  textColor: externalSecondaryText(context),
                ),
              ],
            );
          },
        ),
      );
}

// The row of the account's settings that opens the sheet.
class CheckReminderSetting extends StatelessWidget {
  const CheckReminderSetting({required this.account, super.key});

  final ExternalAccount account;

  @override
  Widget build(BuildContext context) => BalanceDuesWatch(
        builder: (context, dues) => SettingsContainer(
          key: const ValueKey("external-account-check-reminder"),
          title: "check-reminder".tr(),
          description: switch (dues?[account.externalAccountPk]) {
            BalanceDue due => checkReminderText(due),
            null => checkIntervalText(checkDaysOf(account)),
          },
          icon: balanceDueIcon(),
          onTap: () => openCheckReminderSheet(context, account),
        ),
      );
}

// The block of the Notifications page: the switch, the time of day, and a row per shadow account.
class BalanceChecksNotificationsSettings extends StatefulWidget {
  const BalanceChecksNotificationsSettings({super.key});

  @override
  State<BalanceChecksNotificationsSettings> createState() => _BalanceChecksNotificationsSettingsState();
}

class _BalanceChecksNotificationsSettingsState extends State<BalanceChecksNotificationsSettings> {
  bool enabled = appStateSettings["notificationsBalanceChecks"] == true;
  // What an account had before the user turned it off here. Turning it on again brings it back.
  final Map<String, int> before = {};

  TimeOfDay get time => TimeOfDay(
        hour: appStateSettings["balanceChecksNotificationHour"],
        minute: appStateSettings["balanceChecksNotificationMinute"],
      );

  Future<void> pickTime() async {
    TimeOfDay? picked = await showCustomTimePicker(context, time);
    if (picked == null) return;
    await updateSettings("balanceChecksNotificationHour", picked.hour,
        pagesNeedingRefresh: [], updateGlobalState: false);
    await updateSettings("balanceChecksNotificationMinute", picked.minute,
        pagesNeedingRefresh: [], updateGlobalState: false);
    if (!mounted) return;
    setState(() {});
    await initializeNotificationsPlatform();
    if (mounted) await setBalanceReminders(context);
  }

  Future<bool> turn(bool value) async {
    await updateSettings("notificationsBalanceChecks", value, updateGlobalState: false);
    if (value) {
      await initializeNotificationsPlatform();
      if (mounted) await setBalanceReminders(context);
    } else {
      await cancelBalanceReminders();
    }
    if (mounted) setState(() => enabled = value);
    return true;
  }

  Widget _row(BalanceDue due) {
    int days = checkDaysOf(due.account);
    return SettingsContainerSwitch(
      key: ValueKey("check-reminder-" + due.accountPk),
      title: due.account.name,
      description: checkReminderText(due),
      icon: externalIcon(Icons.account_balance_outlined, Icons.account_balance_rounded),
      initialValue: days > 0,
      onTap: () => openCheckReminderSheet(context, due.account),
      onSwitched: (value) async {
        if (!value) before[due.accountPk] = days;
        await database.externalAccountsDao
            .setCheckDays(due.accountPk, value ? before[due.accountPk] ?? defaultCheckDays : 0);
        // The switch follows the stored value.
        return false;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    double radius = getPlatform() == PlatformOS.isIOS ? 10 : 15;
    return BalanceDuesWatch(
      builder: (context, dues) {
        List<BalanceDue> accounts = inDueOrder([
          for (BalanceDue due in dues?.values ?? const <BalanceDue>[])
            if (!due.archived) due,
        ], (due) => due.due);
        // There is nothing to check without a shadow account.
        if (accounts.isEmpty) return SizedBox.shrink();
        return Column(
          children: [
            Divider(
              indent: 20,
              endIndent: 20,
              thickness: 2,
              color: getColor(context, "dividerColor"),
            ),
            SettingsContainerSwitch(
              key: const ValueKey("notifications-balance-checks"),
              title: "balance-checks".tr(),
              initialValue: enabled,
              onSwitched: turn,
              icon: externalIcon(Icons.account_balance_outlined, Icons.account_balance_rounded),
            ),
            AnimatedExpanded(
              expand: enabled,
              child: SettingsContainer(
                key: const ValueKey("balance-checks-time"),
                title: "balance-checks-time".tr(),
                icon: Icons.timer,
                onTap: pickTime,
                afterWidget: TimeDigits(timeOfDay: time),
              ),
            ),
            // How often each account is due stands on its own: the clocks and the banner go by it without notifications
            // too.
            Container(
              margin: const EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadiusDirectional.circular(radius),
                color: appStateSettings["materialYou"]
                    ? dynamicPastel(context, Theme.of(context).colorScheme.secondaryContainer,
                        amountLight: 0, amountDark: 0.6)
                    : getColor(context, "lightDarkAccent"),
              ),
              child: ClipRRect(
                borderRadius: BorderRadiusDirectional.circular(radius),
                child: Column(children: [for (BalanceDue due in accounts) _row(due)]),
              ),
            ),
          ],
        );
      },
    );
  }
}
