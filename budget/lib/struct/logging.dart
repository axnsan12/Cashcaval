import 'dart:async';
import 'package:budget/functions.dart';
import 'package:budget/struct/languageMap.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/dropdownSelect.dart';
import 'package:budget/widgets/exportCSV.dart';
import 'package:budget/widgets/folderField.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

LogService logService = LogService();

class LogService {
  static const int maxLogSize = 12500;
  static const int minLogSize = 10000;

  /// Whether what the app prints also goes to the log of the system. A released app keeps it out, because a phone's bug
  /// report includes that log, and an error can quote the user's data: a failed query names the values it wrote. The
  /// browser's console stays with the user.
  bool printsToSystemLog = !kReleaseMode || kIsWeb;

  // Where the lines for the system's log go: the zone around `captureLogs`, which doesn't pass them back here.
  Zone _outside = Zone.root;

  final List<String> _logs = [];

  final List<String> filterKeywords = [
    "[🌎 Easy Localization] [WARNING]",
  ];

  void log(String message) {
    if (appStateSettings["logging"] == true) {
      bool shouldLog =
          !filterKeywords.any((keyword) => message.contains(keyword));
      if (shouldLog) _add(message);
    }
    _printOutside(message);
  }

  // Records an error that nothing else shows. The log keeps errors also while Debug Logging is off, so one
  // that has just happened can still be looked up.
  void logError(Object error, StackTrace? stackTrace) {
    String message = "Error: $error" + (stackTrace == null ? "" : "\n$stackTrace");
    _add(message);
    _printOutside(message);
  }

  void _printOutside(String message) {
    if (printsToSystemLog) _outside.print(message);
  }

  void _add(String message) {
    _logs.insert(0, "[${DateTime.now()}] : $message");
    if (_logs.length > maxLogSize) {
      _logs.removeRange(minLogSize, _logs.length);
    }
  }

  String exportLogs() {
    return _logs.join('\n');
  }

  List<String> getLogs() => _logs;
}

/// Runs [body] with its printed lines and uncaught errors going to [logService]. Each entry point of the app runs in it,
/// because lines printed outside go to the system's log.
captureLogs(Function body) {
  logService._outside = Zone.current;
  runZonedGuarded(
    () async {
      await body();
    },
    logService.logError,
    zoneSpecification: ZoneSpecification(
      print: (Zone self, ZoneDelegate parent, Zone zone, String message) {
        logService.log(message);
      },
    ),
  );
}

/// Writes the logs to a text file in the folder that the user chooses.
Future<void> saveLogs(BuildContext boxContext) {
  String fileName = "cashcaval-logs-" +
      cleanFileNameString(DateTime.now().toString()) +
      ".txt";
  return askToSaveFile(
    boxContext,
    fileName: fileName,
    onSave: (folder) => saveFile(
      boxContext: boxContext,
      dataStore: null,
      dataString: logService.exportLogs(),
      fileName: fileName,
      successMessage: "logs-saved-success".tr(),
      errorMessage: "error-saving".tr(),
      folder: folder,
    ),
  );
}

/// Debug Logging: the switch that records the app's log lines on this
/// device, and the lines recorded so far.
class LogPage extends StatelessWidget {
  const LogPage({super.key});

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "debug-logging".tr(),
      backButton: true,
      dragDownToDismiss: true,
      actions: [
        CustomPopupMenuButton(
          showButtons: true,
          keepOutFirst: true,
          items: [
            DropdownItemMenu(
              id: "copy-logs",
              label: "copy-logs".tr(),
              icon: Icons.copy_all,
              action: () {
                copyToClipboard(logService.exportLogs());
              },
            ),
            DropdownItemMenu(
              id: "save-logs",
              label: "save-logs".tr(),
              icon: appStateSettings["outlinedIcons"]
                  ? Icons.download_outlined
                  : Icons.download_rounded,
              action: () => saveLogs(context),
            ),
          ],
        ),
      ],
      slivers: [
        SliverToBoxAdapter(
          child: SettingsContainerSwitch(
            title: "enable-logging".tr(),
            description: "debug-logging-description".tr(
              namedArgs: {"app": globalAppName},
            ),
            onSwitched: (value) {
              updateSettings("logging", value, updateGlobalState: false);
            },
            initialValue: appStateSettings["logging"] == true,
            icon: appStateSettings["outlinedIcons"]
                ? Icons.summarize_outlined
                : Icons.summarize_rounded,
          ),
        ),
        SliverPadding(
          padding: EdgeInsetsDirectional.symmetric(vertical: 7, horizontal: 13),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (BuildContext context, int index) {
                String log = logService.getLogs()[index];
                return Padding(
                  padding: const EdgeInsetsDirectional.only(bottom: 4),
                  child: CodeBlock(
                    text: log,
                    fontSize: 13,
                    textAlign: TextAlign.left,
                    highlight: log.toLowerCase().contains("error"),
                  ),
                );
              },
              childCount: logService.getLogs().length,
            ),
          ),
        ),
      ],
    );
  }
}
