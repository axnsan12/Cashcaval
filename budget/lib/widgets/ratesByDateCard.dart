import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/settingsSections.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/exchangeRateHistory.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Returns an approximate download size, such as "1 MB" or "400 KB".
String approximateDownloadSize(int days) {
  double kilobytes = days * snapshotBytes / 1024;
  if (kilobytes >= 1024) return (kilobytes / 1024).round().toString() + " MB";
  return kilobytes.round().toString() + " KB";
}

// The Exchange Rates page's card for rates by date: the switch, how many of the needed days are
// cached, and a button that downloads the rest with a progress bar.
class RatesByDateCard extends StatefulWidget {
  const RatesByDateCard({super.key});

  @override
  State<RatesByDateCard> createState() => _RatesByDateCardState();
}

class _RatesByDateCardState extends State<RatesByDateCard> {
  Future<RatesByDateStatus>? status;
  (int done, int total)? progress;
  bool cancelled = false;
  bool lastDownloadIncomplete = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    status ??= loadStatus();
  }

  Future<RatesByDateStatus> loadStatus() {
    String primary =
        primaryCurrency(Provider.of<AllWallets>(context, listen: false)) ?? "";
    return ratesByDateStatus(
      database,
      primary: primary,
      cachedCurrencyExchange: appStateSettings["cachedCurrencyExchange"],
    );
  }

  Future<void> download() async {
    String? primary =
        primaryCurrency(Provider.of<AllWallets>(context, listen: false));
    if (primary == null) return;
    setState(() {
      cancelled = false;
      lastDownloadIncomplete = false;
      progress = (0, 0);
    });
    int stored = 0;
    int requested = 0;
    try {
      stored = await backfillExchangeRates(
        database,
        primary: primary,
        cachedCurrencyExchange: appStateSettings["cachedCurrencyExchange"],
        maxDays: null,
        onProgress: (done, total) {
          requested = total;
          if (mounted) setState(() => progress = (done, total));
        },
        shouldCancel: () => cancelled,
      );
    } catch (e) {
      print("Error downloading dated exchange rates: " + e.toString());
    }
    if (!mounted) return;
    setState(() {
      lastDownloadIncomplete = !cancelled && stored < requested;
      progress = null;
      status = loadStatus();
    });
  }

  @override
  Widget build(BuildContext context) {
    bool enabled = appStateSettings["exchangeRatesByDate"] != false;
    return SettingsCard(
      children: [
        SettingsContainerSwitch(
          title: "rates-by-date".tr(),
          description: "rates-by-date-switch".tr(),
          initialValue: enabled,
          icon: appStateSettings["outlinedIcons"]
              ? Icons.calendar_month_outlined
              : Icons.calendar_month_rounded,
          onSwitched: (value) async {
            await updateSettings("exchangeRatesByDate", value,
                updateGlobalState: true);
            setState(() {});
          },
        ),
        if (enabled)
          Padding(
            padding: const EdgeInsetsDirectional.only(
                start: 18, end: 18, top: 4, bottom: 14),
            child: FutureBuilder<RatesByDateStatus>(
              future: status,
              builder: (context, snapshot) {
                RatesByDateStatus? data = snapshot.data;
                if (data == null) return SizedBox(height: 20);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFont(
                      text: ratesByDateStatusText(data),
                      fontSize: 14,
                      maxLines: 4,
                    ),
                    if (progress != null) ...[
                      SizedBox(height: 10),
                      TextFont(
                        text: "rates-by-date-downloading".tr(args: [
                          progress!.$1.toString(),
                          progress!.$2.toString(),
                        ]),
                        fontSize: 14,
                      ),
                      SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: LinearProgressIndicator(
                          minHeight: 6,
                          value: progress!.$2 == 0
                              ? null
                              : progress!.$1 / progress!.$2,
                        ),
                      ),
                      SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: TextButton(
                          onPressed: () => setState(() => cancelled = true),
                          child: Text("cancel".tr()),
                        ),
                      ),
                    ] else if (data.missingDays > 0) ...[
                      SizedBox(height: 10),
                      Button(
                        flexibleLayout: true,
                        label: "rates-by-date-download".tr(args: [
                          data.missingDays.toString(),
                          approximateDownloadSize(data.missingDays),
                        ]),
                        onTap: download,
                      ),
                    ],
                    if (lastDownloadIncomplete) ...[
                      SizedBox(height: 8),
                      TextFont(
                        text: "rates-by-date-download-failed".tr(),
                        fontSize: 13,
                        maxLines: 3,
                        textColor: getColor(context, "warningOrange"),
                      ),
                    ],
                    SizedBox(height: 10),
                    TextFont(
                      text: "rates-by-date-source".tr(args: [
                        getWordedDateShort(DateTime(2024, 3, 2),
                            includeYear: true),
                      ]),
                      fontSize: 12,
                      maxLines: 3,
                      textColor: getColor(context, "textLight"),
                    ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}

// Returns the card's status line: "Rates for 300 of 430 days · 112 to download · 18 days before
// Mar 2, 2024 use the earliest rate".
String ratesByDateStatusText(RatesByDateStatus status) {
  List<String> parts = [
    "rates-by-date-status".tr(args: [
      status.cachedDays.toString(),
      status.neededDays.toString(),
    ]),
  ];
  if (status.missingDays > 0) {
    parts.add("rates-by-date-to-download"
        .tr(args: [status.missingDays.toString()]));
  }
  if (status.daysBeforeFirstSnapshot > 0) {
    parts.add("rates-by-date-before-first".tr(args: [
      status.daysBeforeFirstSnapshot.toString(),
      getWordedDateShort(DateTime(2024, 3, 2), includeYear: true),
    ]));
  }
  return parts.join(" · ");
}
