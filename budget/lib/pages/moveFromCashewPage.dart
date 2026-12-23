import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/onBoardingPage.dart';
import 'package:budget/struct/cashewApp.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/guidePictures/cashewExportPicture.dart';
import 'package:budget/widgets/importDB.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/viewAllTransactionsButton.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

// Set once the guide has imported a file. The first-start page then stays until the app restarts,
// although hasOnboarded is already true, so nothing runs on the replaced database.
bool firstStartImportAwaitsRestart = false;

// The page of a first start: the guide for moving from Cashew while showMoveFromCashewGuide is set,
// and the welcome pages after the user starts without importing.
class FirstStartPage extends StatefulWidget {
  const FirstStartPage({super.key});

  @override
  State<FirstStartPage> createState() => _FirstStartPageState();
}

class _FirstStartPageState extends State<FirstStartPage> {
  bool showGuide = showMoveFromCashewGuide;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: Duration(milliseconds: 300),
      child: showGuide
          ? MoveFromCashewPage(
              key: ValueKey("move-from-cashew"),
              onStartWithoutImporting: () => setState(() => showGuide = false),
            )
          : OnBoardingPage(key: ValueKey("welcome")),
    );
  }
}

// Opens Cashew, or tells the user to open it themselves when it doesn't start.
Future<void> openCashewFromGuide() async {
  if (await openCashewApp()) return;
  openSnackbar(SnackbarMessage(
    title: "cashew-could-not-open".tr(),
    icon: appStateSettings["outlinedIcons"]
        ? Icons.warning_outlined
        : Icons.warning_rounded,
  ));
}

// Imports the file the user picks in Downloads, marks onboarding as done and restarts the app, as an
// import from the settings does. The app is still empty, so no overwrite warning shows. A file that
// can't be imported shows its error and leaves the user on the guide.
Future<void> importCashewFileOnFirstStart(BuildContext context) async {
  await openLoadingPopupTryCatch(
    () async {
      String? fileName = await importDBFileFromDevice(context,
          pickFile: pickCashewFileFromDownloads);
      if (fileName == null) return null;
      firstStartImportAwaitsRestart = true;
      await updateSettings("hasOnboarded", true, updateGlobalState: false);
      return fileName;
    },
    onSuccess: (result) {
      if (result != null) {
        restartAppAfterDataChange(
          description: kIsWeb
              ? "refresh-required-to-load-backup".tr()
              : "restart-required-to-load-backup".tr(),
        );
      }
    },
  );
}

// Explains how to bring Cashew's data into Cashcaval: open Cashew, export its data file, choose the
// file here. The callbacks run the buttons; tests replace them.
class MoveFromCashewPage extends StatelessWidget {
  const MoveFromCashewPage({
    super.key,
    required this.onStartWithoutImporting,
    this.onOpenCashew = openCashewFromGuide,
    this.onChooseFile = importCashewFileOnFirstStart,
  });

  final VoidCallback onStartWithoutImporting;
  final Future<void> Function() onOpenCashew;
  final Future<void> Function(BuildContext context) onChooseFile;

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        child: Center(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsetsDirectional.symmetric(
                horizontal: 25, vertical: 20),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: 500),
                  child: Column(
                    children: [
                      Image(
                        image: AssetImage("assets/icon/icon-small.png"),
                        width: 96,
                        height: 96,
                      ),
                      SizedBox(height: 15),
                      TextFont(
                        text: "move-from-cashew-title".tr(),
                        fontWeight: FontWeight.bold,
                        textAlign: TextAlign.center,
                        fontSize: 25,
                        maxLines: 5,
                      ),
                      SizedBox(height: 10),
                      TextFont(
                        text: "move-from-cashew-description".tr(),
                        textAlign: TextAlign.center,
                        fontSize: 16,
                        maxLines: 10,
                      ),
                      SizedBox(height: 25),
                      MoveFromCashewStep(
                        number: 1,
                        text: "move-from-cashew-step-1".tr(),
                        action: Button(
                          key: ValueKey("open-cashew"),
                          label: "open-cashew".tr(),
                          flexibleLayout: true,
                          icon: outlined
                              ? Icons.open_in_new_outlined
                              : Icons.open_in_new_rounded,
                          onTap: () => onOpenCashew(),
                        ),
                      ),
                      MoveFromCashewStep(
                        number: 2,
                        text: "move-from-cashew-step-2".tr(),
                        picture: const CashewExportPicture(),
                      ),
                      MoveFromCashewStep(
                        number: 3,
                        text: "move-from-cashew-step-3".tr(),
                        action: Button(
                          key: ValueKey("choose-cashew-file"),
                          label: "choose-cashew-file".tr(),
                          flexibleLayout: true,
                          icon: outlined
                              ? Icons.file_open_outlined
                              : Icons.file_open_rounded,
                          onTap: () => onChooseFile(context),
                        ),
                      ),
                      SizedBox(height: 5),
                      TextFont(
                        text: "move-from-cashew-note".tr(),
                        textAlign: TextAlign.center,
                        fontSize: 14,
                        maxLines: 5,
                        textColor: getColor(context, "black").withOpacity(0.5),
                      ),
                      SizedBox(height: 25),
                      LowKeyButton(
                        key: ValueKey("start-without-importing"),
                        onTap: onStartWithoutImporting,
                        text: "start-without-importing".tr(),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// One numbered step of the guide, with an optional picture and an optional button under its text.
class MoveFromCashewStep extends StatelessWidget {
  const MoveFromCashewStep({
    super.key,
    required this.number,
    required this.text,
    this.picture,
    this.action,
  });

  final int number;
  final String text;
  final Widget? picture;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.secondaryContainer,
              shape: BoxShape.circle,
            ),
            child: TextFont(
              text: number.toString(),
              fontWeight: FontWeight.bold,
              fontSize: 17,
              textColor: Theme.of(context).colorScheme.onSecondaryContainer,
            ),
          ),
          SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(top: 6),
                  child: TextFont(
                    text: text,
                    fontSize: 16,
                    maxLines: 10,
                  ),
                ),
                if (picture != null)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 10),
                    child: picture,
                  ),
                if (action != null)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 10),
                    child: IntrinsicWidth(child: action),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
