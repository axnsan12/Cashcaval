import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/storage/copyBackups.dart';
import 'package:budget/pages/storage/storageFlow.dart';
import 'package:budget/struct/driveFolders.dart' show cashcavalDriveFolderName;
import 'package:budget/struct/storage/fileStorage.dart';
import 'package:budget/struct/storage/localNetwork.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/struct/storage/webDavStorage.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/saveBottomButton.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// Returns the address of a server as the user typed it, or null when it isn't one. HTTPS is the default. A name and a
// password in the address go, because they have fields of their own.
Uri? parseServerAddress(String text) {
  text = text.trim();
  if (text == "") return null;
  Uri? uri = Uri.tryParse(text.contains("://") ? text : "https://$text");
  if (uri == null || uri.host == "" || !(uri.isScheme("https") || uri.isScheme("http"))) return null;
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    pathSegments: uri.pathSegments.where((segment) => segment != ""),
  );
}

// Returns the folder as a path without empty parts, or null when it isn't one.
String? parseStorageFolder(String text) {
  List<String> segments = [
    for (String segment in text.split("/"))
      if (segment.trim() != "") segment.trim(),
  ];
  if (segments.isEmpty || segments.any((segment) => segment == "." || segment == "..")) return null;
  return segments.join("/");
}

// Tries a connection. Returns the address to use from now on, and how a server without HTTPS is known again.
typedef WebDavCheck = Future<(Uri, String?)> Function(Uri address, String user, String password, String folder);

Future<(Uri, String?)> _checkWebDav(Uri address, String user, String password, String folder) async {
  WebDavStorage storage = WebDavStorage(address: address, user: user, password: password, folder: folder);
  try {
    Uri known = await storage.check();
    WebDavStorage checked = WebDavStorage(address: known, user: user, password: password, folder: folder);
    try {
      return (known, await checked.readServerMark());
    } finally {
      checked.close();
    }
  } finally {
    storage.close();
  }
}

enum _Field { address, user, password, folder }

// The form of a WebDAV server (ST-03, ST-04). Pops true once the server is connected.
class WebDavPage extends StatefulWidget {
  const WebDavPage({this.current, this.check = _checkWebDav, super.key});

  // The connection to change, or null for a new one.
  final StorageConnection? current;
  final WebDavCheck check;

  @override
  State<WebDavPage> createState() => _WebDavPageState();
}

class _WebDavPageState extends State<WebDavPage> {
  late final Map<_Field, TextEditingController> controllers = {
    _Field.address: TextEditingController(text: widget.current?.address),
    _Field.user: TextEditingController(text: widget.current?.user),
    _Field.password: TextEditingController(),
    _Field.folder: TextEditingController(text: widget.current?.folder ?? cashcavalDriveFolderName),
  };
  bool connecting = false;
  StorageException? failure;

  @override
  void dispose() {
    for (TextEditingController controller in controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String textOf(_Field field) => controllers[field]!.text.trim();

  bool get isFilled =>
      parseServerAddress(textOf(_Field.address)) != null &&
      textOf(_Field.user) != "" &&
      textOf(_Field.password) != "" &&
      parseStorageFolder(textOf(_Field.folder)) != null;

  bool get isPlainHttp => parseServerAddress(textOf(_Field.address))?.isScheme("http") == true;

  // The field that an error is about.
  static _Field _fieldOf(StorageProblem problem) => switch (problem) {
        StorageProblem.refused => _Field.password,
        StorageProblem.denied ||
        StorageProblem.readOnly ||
        StorageProblem.missing ||
        StorageProblem.full ||
        StorageProblem.failed =>
          _Field.folder,
        _ => _Field.address,
      };

  Future<void> connect() async {
    if (connecting || !isFilled) return;
    minimizeKeyboard(context);
    setState(() {
      connecting = true;
      failure = null;
    });
    loadingIndeterminateKey.currentState?.setVisibility(true);
    String user = textOf(_Field.user);
    String password = textOf(_Field.password);
    String folder = parseStorageFolder(textOf(_Field.folder))!;
    try {
      Uri address = parseServerAddress(textOf(_Field.address))!;
      if (!await mayReachHost(address.host, explain: () => explainLocalNetwork(context))) {
        throw const StorageException(StorageProblem.localNetworkDenied);
      }
      String? serverMark;
      (address, serverMark) = await widget.check(address, user, password, folder);
      StorageConnection connection =
          StorageConnection.webDav(address: address.toString(), user: user, folder: folder, serverMark: serverMark);
      if (!await offerToCopyBackups(
        liveContext(context),
        to: connection,
        open: () => openFileStorage(connection, password: password, byUser: true),
      )) return;
      await useWebDavStorage(connection, password);
      if (mounted) popRoute(context, true);
    } catch (e) {
      print("Error connecting to WebDAV: " + e.toString());
      failure = e is StorageException ? e : const StorageException(StorageProblem.failed);
    } finally {
      loadingIndeterminateKey.currentState?.setVisibility(false);
      if (mounted) setState(() => connecting = false);
    }
  }

  Widget note(String text, Color color) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(22, 6, 22, 0),
        child: TextFont(text: text, fontSize: 13, maxLines: 6, textColor: color),
      );

  // A field with its label above it, and what there is to say about it below.
  Widget field(
    _Field field, {
    required String label,
    String hint = "",
    TextInputType? keyboardType,
    String? warning,
  }) {
    bool isLast = field == _Field.values.last;
    return Column(
      key: ValueKey(field),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(22, 14, 22, 5),
          child: TextFont(text: label, fontSize: 14, maxLines: 2, textColor: storageSecondaryText(context)),
        ),
        TextInput(
          key: ValueKey("webdav-${field.name}"),
          labelText: hint,
          controller: controllers[field],
          keyboardType: keyboardType,
          obscureText: field == _Field.password,
          autocorrect: false,
          textCapitalization: TextCapitalization.none,
          textInputAction: isLast ? TextInputAction.done : TextInputAction.next,
          readOnly: connecting,
          onSubmitted: isLast ? (_) => connect() : null,
          onChanged: (_) => setState(() => failure = null),
        ),
        if (failure != null && _fieldOf(failure!.problem) == field)
          note(failure!.message, Theme.of(context).colorScheme.error),
        if (warning != null) note(warning, getColor(context, "warningOrange")),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "WebDAV",
      dragDownToDismiss: true,
      resizeToAvoidBottomInset: true,
      horizontalPaddingConstrained: true,
      staticOverlay: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: SaveBottomButton(
          label: (connecting ? "connecting" : "connect").tr(),
          disabled: connecting || !isFilled,
          onTap: connect,
        ),
      ),
      listWidgets: [
        field(
          _Field.address,
          label: "server-address".tr(),
          hint: "cloud.example.org/remote.php/dav/files/…",
          keyboardType: TextInputType.url,
          warning: isPlainHttp ? "storage-plain-http".tr() : null,
        ),
        field(_Field.user, label: "username".tr(), keyboardType: TextInputType.emailAddress),
        field(_Field.password, label: "app-password".tr()),
        field(_Field.folder, label: "folder".tr()),
        const SizedBox(height: 10),
        note("storage-not-encrypted".tr(), storageSecondaryText(context)),
        const SizedBox(height: 90),
      ],
    );
  }
}
