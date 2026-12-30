import 'package:budget/functions.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/struct/driveFolders.dart' show cashcavalDriveFolderName;
import 'package:budget/struct/settings.dart';
import 'package:budget/struct/storage/errorForLog.dart';
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/globalSnackbar.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openSnackbar.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

String _parentOf(String path) => path.contains("/") ? path.substring(0, path.lastIndexOf("/")) : "";

// Returns a path and the names of the folders in it. A path that is missing gives way to the closest one above it.
Future<(String, List<String>)> _closestFolder(WebDavStorage server, String path) async {
  while (true) {
    List<String>? folders = await server.foldersIn(path);
    if (folders != null) return (path, folders);
    if (path == "") throw const StorageException(StorageProblem.wrongAddress, status: 404);
    path = _parentOf(path);
  }
}

// Lets the user pick a folder on a server (ST-18), and returns its path, or null. Starts in `path`. Throws a
// StorageException when the server doesn't list the first folder.
Future<String?> pickFolderOnServer(BuildContext context, WebDavStorage server, String path) async {
  List<String> folders;
  (path, folders) = await _closestFolder(server, path);
  // The user has left the form.
  if (!context.mounted) return null;
  loadingIndeterminateKey.currentState?.setVisibility(false);
  dynamic picked = await pushRoute(context, PickFolderPage(server: server, path: path, folders: folders));
  return picked is String ? picked : null;
}

// The folders on a server, one level at a time. Pops the path of the folder that the user picks.
class PickFolderPage extends StatefulWidget {
  const PickFolderPage({required this.server, required this.path, required this.folders, super.key});

  final WebDavStorage server;
  // The folder that shows first, and the names of the folders in it.
  final String path;
  final List<String> folders;

  @override
  State<PickFolderPage> createState() => _PickFolderPageState();
}

class _PickFolderPageState extends State<PickFolderPage> {
  late String path = widget.path;
  late List<String> folders = widget.folders;
  bool loading = false;

  List<String> get parts => path == "" ? const [] : path.split("/");

  String below(String name) => path == "" ? name : "$path/$name";

  // Whether to offer a folder with Cashcaval's name here. The server gets it when the user connects.
  bool get offersNewFolder {
    bool isCashcaval(String name) => name.toLowerCase() == cashcavalDriveFolderName.toLowerCase();
    return !parts.any(isCashcaval) && !folders.any(isCashcaval);
  }

  Future<void> open(String next) async {
    if (loading) return;
    setState(() => loading = true);
    loadingIndeterminateKey.currentState?.setVisibility(true);
    try {
      var (String found, List<String> content) = await _closestFolder(widget.server, next);
      path = found;
      folders = content;
    } catch (e) {
      // The user has left the page, which ends the connection.
      if (!mounted) return;
      print("Error listing the folders of a server: " + errorForLog(e));
      openSnackbar(SnackbarMessage(
        title: (e is StorageException ? e : const StorageException(StorageProblem.failed)).message,
        icon: appStateSettings["outlinedIcons"] ? Icons.folder_off_outlined : Icons.folder_off_rounded,
      ));
    } finally {
      loadingIndeterminateKey.currentState?.setVisibility(false);
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    bool outlined = appStateSettings["outlinedIcons"] == true;
    return PageFramework(
      // Each folder starts at the top of its list.
      key: ValueKey(path),
      title: "choose-folder".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      staticOverlay: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: SaveBottomButton(
          label: "use-this-folder".tr(),
          // Cashcaval needs a folder of its own.
          disabled: loading || path == "",
          onTap: () => popRoute(context, path),
        ),
      ),
      listWidgets: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 8),
          child: TextFont(
            key: const ValueKey("folder-place"),
            text: [widget.server.address.authority, ...parts].join(" / "),
            fontSize: 15,
            maxLines: 6,
            textColor: storageSecondaryText(context),
          ),
        ),
        if (path != "")
          SettingsContainer(
            key: const ValueKey("parent-folder"),
            title: "parent-folder".tr(),
            icon: outlined ? Icons.arrow_upward_outlined : Icons.arrow_upward_rounded,
            onTap: () => open(_parentOf(path)),
          ),
        if (offersNewFolder)
          SettingsContainer(
            key: const ValueKey("new-folder"),
            title: cashcavalDriveFolderName,
            description: "new-folder".tr(),
            icon: outlined ? Icons.create_new_folder_outlined : Icons.create_new_folder_rounded,
            onTap: () {
              if (!loading) popRoute(context, below(cashcavalDriveFolderName));
            },
          ),
        for (String name in folders)
          SettingsContainer(
            key: ValueKey("folder-$name"),
            title: name,
            icon: outlined ? Icons.folder_outlined : Icons.folder_rounded,
            afterWidget: Icon(
              outlined ? Icons.chevron_right_outlined : Icons.chevron_right_rounded,
              color: storageSecondaryText(context),
            ),
            onTap: () => open(below(name)),
          ),
        if (folders.isEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 20, vertical: 18),
            child: TextFont(
              text: "no-folders".tr(),
              fontSize: 15,
              textAlign: TextAlign.center,
              textColor: storageSecondaryText(context),
            ),
          ),
        const SizedBox(height: 90),
      ],
    );
  }
}
