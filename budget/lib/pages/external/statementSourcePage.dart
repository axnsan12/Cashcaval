import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/statementPasswordSheet.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/pages/external/unlinkSheets.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/externalImporter.dart';
import 'package:budget/struct/external/statementFiles.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:budget/struct/files/fileUploads.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:budget/struct/files/namedFile.dart';
import 'package:budget/struct/storage/storageConnection.dart';
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openAttachment.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/recognizedLanguagesSetting.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/longColumn.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The page of an account's statement source (EA-41), titled Statements under the account's name:
// its imports, each of which can be removed, the password saved on this device, which copy of each
// statement goes to the storage, Upload Statement and Remove Source.
class StatementSourcePage extends StatefulWidget {
  const StatementSourcePage({required this.externalSourcePk, super.key});

  final String externalSourcePk;

  @override
  State<StatementSourcePage> createState() => _StatementSourcePageState();
}

class _StatementSourcePageState extends State<StatementSourcePage> {
  late final Stream<ExternalSource?> source = database.externalAccountsDao
      .watchSource(widget.externalSourcePk);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalSource?>(
      stream: source,
      builder: (context, snapshot) {
        ExternalSource? current = snapshot.data;
        if (current == null) {
          return PageFramework(
            title: "external-source-statements".tr(),
            dragDownToDismiss: true,
            listWidgets: [],
          );
        }
        return _StatementSourceWithAccount(source: current);
      },
    );
  }
}

class _StatementSourceWithAccount extends StatefulWidget {
  const _StatementSourceWithAccount({required this.source});

  final ExternalSource source;

  @override
  State<_StatementSourceWithAccount> createState() =>
      _StatementSourceWithAccountState();
}

class _StatementSourceWithAccountState
    extends State<_StatementSourceWithAccount> {
  late final Stream<ExternalAccount?> account = database.externalAccountsDao
      .watchAccount(widget.source.externalAccountFk);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ExternalAccount?>(
      stream: account,
      builder: (context, snapshot) {
        ExternalAccount? current = snapshot.data;
        return PageFramework(
          title: "external-source-statements".tr(),
          dragDownToDismiss: true,
          horizontalPaddingConstrained: true,
          listWidgets: [
            if (current != null)
              StatementSourceDetails(source: widget.source, account: current),
          ],
        );
      },
    );
  }
}

// The sections of the statement source page.
class StatementSourceDetails extends StatelessWidget {
  const StatementSourceDetails({
    required this.source,
    required this.account,
    super.key,
  });

  final ExternalSource source;
  final ExternalAccount account;

  Future<void> removeSource(BuildContext context) async {
    bool removed = await openRemoveSourceSheet(context, source);
    if (removed && context.mounted) popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 18),
          child: AccountText(
            key: const ValueKey("statement-source-account"),
            text: shadowAccountText(context, account),
            fontSize: 14,
            maxLines: 3,
            textColor: externalSecondaryText(context),
          ),
        ),
        ExternalSectionHeader(title: "statement-source-imports".tr()),
        _ImportsList(sourcePk: source.externalSourcePk),
        Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 18,
            vertical: 8,
          ),
          child: Button(
            key: const ValueKey("statement-source-upload"),
            label: "external-account-upload-statement".tr(),
            onTap: () => openStatementUpload(context, account),
          ),
        ),
        const RecognizedLanguagesSetting(
          key: ValueKey("statement-recognized-languages"),
        ),
        // The password saved on this device for the account's PDF statements.
        ExternalSectionHeader(title: "statement-password-title".tr()),
        StatementPasswordSetting(account: account),
        ExternalSectionHeader(title: "statement-files".tr()),
        KeepStatementFilesSetting(source: source, account: account),
        SizedBox(height: 10),
        RemoveSourceRow(
          key: const ValueKey("statement-source-remove"),
          description: "statement-source-remove-description".tr(),
          onTap: () => removeSource(context),
        ),
        SizedBox(height: 20),
      ],
    );
  }
}

// The source's imports, the latest period first.
class _ImportsList extends StatefulWidget {
  const _ImportsList({required this.sourcePk});

  final String sourcePk;

  @override
  State<_ImportsList> createState() => _ImportsListState();
}

class _ImportsListState extends State<_ImportsList> {
  late final Stream<List<ExternalImport>> imports = database.externalAccountsDao
      .watchImports(widget.sourcePk);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ExternalImport>>(
      stream: imports,
      builder: (context, snapshot) {
        List<ExternalImport> applied = [
          for (ExternalImport i in snapshot.data ?? const [])
            if (i.status == ExternalImportStatus.applied) i,
        ];
        if (snapshot.hasData && applied.isEmpty) {
          return Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 18,
              vertical: 6,
            ),
            child: TextFont(
              text: "statement-source-no-imports".tr(),
              fontSize: 14,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
          );
        }
        return LongColumn(
          children: [
            for (ExternalImport i in applied) StatementImportRow(import: i),
          ],
        );
      },
    );
  }
}

// Returns an import's details line: "statement.csv · 28 rows · totals ✓".
String statementImportDetails(ExternalImport import) => [
  if ((import.fileName ?? "").trim() != "") import.fileName!.trim(),
  externalCount("statement-source-rows", import.rowCount),
  externalTotalsLabel(import.totalsCheck),
].whereType<String>().join(" · ");

// One import: its period, file name, row count and totals check. A tap opens its sheet.
class StatementImportRow extends StatelessWidget {
  const StatementImportRow({required this.import, super.key});

  final ExternalImport import;

  @override
  Widget build(BuildContext context) {
    return Tappable(
      key: ValueKey("statement-import-" + import.externalImportPk),
      color: Colors.transparent,
      onTap: () => openBottomSheet(
        context,
        fullSnap: true,
        StatementImportSheet(import: import),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 18,
          vertical: 10,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: formatExternalPeriod(
                      import.periodStart,
                      import.periodEnd,
                    ),
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    maxLines: 2,
                  ),
                  SizedBox(height: 2),
                  TextFont(
                    text: statementImportDetails(import),
                    fontSize: 14,
                    maxLines: 4,
                    textColor: externalSecondaryText(context),
                  ),
                ],
              ),
            ),
            Icon(
              externalIcon(
                Icons.chevron_right_outlined,
                Icons.chevron_right_rounded,
              ),
              color: Theme.of(context).colorScheme.secondary,
            ),
          ],
        ),
      ),
    );
  }
}

// One import's details and Remove This Import.
class StatementImportSheet extends StatelessWidget {
  const StatementImportSheet({required this.import, super.key});

  final ExternalImport import;

  Future<void> remove(BuildContext context) async {
    bool removed = await confirmAndRemoveImport(context, import);
    if (removed && context.mounted) popRoute(context);
  }

  @override
  Widget build(BuildContext context) {
    List<String> lines = [
      statementImportDetails(import),
      "statement-source-imported-on".tr(
        args: [
          getWordedDateShort(
            import.dateCreated,
            includeYear: true,
            showTodayTomorrow: false,
          ),
        ],
      ),
    ];
    return PopupFramework(
      title: formatExternalPeriod(import.periodStart, import.periodEnd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (String line in lines)
            Padding(
              padding: const EdgeInsetsDirectional.only(bottom: 4),
              child: TextFont(text: line, fontSize: 15, maxLines: 5),
            ),
          StatementFileRow(import: import),
          SizedBox(height: 12),
          Button(
            key: const ValueKey("statement-source-remove-import"),
            label: "statement-source-remove-import".tr(),
            color: Theme.of(context).colorScheme.errorContainer,
            textColor: Theme.of(context).colorScheme.onErrorContainer,
            onTap: () => remove(context),
          ),
        ],
      ),
    );
  }
}

// The statement file that an import kept: where it is, and what it still waits for. A tap opens it. Shows nothing for an
// import that kept none.
class StatementFileRow extends StatelessWidget {
  const StatementFileRow({required this.import, super.key});

  final ExternalImport import;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([knownFiles, fileUploads]),
      builder: (context, _) {
        String? driveLink = import.driveFileId == null ? null : driveLinkOf(import.driveFileId!);
        NamedFile? file = import.namedFileFk != null
            ? knownFiles.behind(fileLinkOf(import.namedFileFk!))
            : driveLink == null
                ? null
                : knownFiles.behind(driveLink);
        if (file == null && driveLink == null) return SizedBox.shrink();
        String? status = file == null ? null : fileStatusText(file.filePk);
        return Padding(
          padding: const EdgeInsetsDirectional.only(top: 8),
          child: SettingsContainerOutlined(
            key: const ValueKey("statement-import-file"),
            title: file == null ? "statement-file".tr() : nameOf(file.path),
            description: status ?? (file == null || file.provider == "" ? googleDrivePlace : file.provider),
            icon: externalIcon(Icons.description_outlined, Icons.description_rounded),
            isWideOutlined: true,
            onTap: () => file == null ? openUrl(driveLink!) : openNamedFile(context, file.filePk),
          ),
        );
      },
    );
  }
}

// Asks to remove an import, stating what goes and what stays, and removes it. Returns whether it
// did.
Future<bool> confirmAndRemoveImport(
  BuildContext context,
  ExternalImport import,
) async {
  ExternalImportRemovalCounts counts = await database.externalAccountsDao
      .importRemovalCounts(import.externalImportPk);
  if (!context.mounted) return false;
  dynamic confirmed = await openPopup(
    context,
    title: "statement-source-remove-import-question".tr(),
    subtitle: formatExternalPeriod(import.periodStart, import.periodEnd),
    description: [
      if (counts.rows > 0)
        externalCount("statement-source-remove-import-rows", counts.rows),
      if (counts.onlyThisImport > 0)
        externalCount(
          "statement-source-remove-import-only",
          counts.onlyThisImport,
        ),
      "statement-source-remove-import-stays".tr(),
    ].join(" "),
    icon: externalIcon(Icons.delete_outline_rounded, Icons.delete_rounded),
    onCancel: () => popRoute(context, false),
    onCancelLabel: "cancel".tr(),
    onSubmit: () => popRoute(context, true),
    onSubmitLabel: "remove".tr(),
  );
  if (confirmed != true) return false;
  await ExternalImporter(database).removeImport(import.externalImportPk);
  return true;
}

// The password saved on this device for an account's PDF statements: "Saved on this phone" with
// Change and Remove (Remove asks first), "Not saved on this device", or in the browser, which never
// saves one, "Asked at every upload in the browser".
class StatementPasswordSetting extends StatefulWidget {
  const StatementPasswordSetting({required this.account, super.key});

  final ExternalAccount account;

  @override
  State<StatementPasswordSetting> createState() =>
      _StatementPasswordSettingState();
}

class _StatementPasswordSettingState extends State<StatementPasswordSetting> {
  late Future<bool> saved = load();

  Future<bool> load() =>
      statementPasswords.isSaved(widget.account.externalAccountPk);

  void reload() {
    Future<bool> next = load();
    setState(() {
      saved = next;
    });
  }

  Future<void> change() async {
    bool changed = await openChangeStatementPasswordSheet(
      context,
      account: widget.account,
    );
    if (changed && mounted) reload();
  }

  Future<void> remove() async {
    dynamic confirmed = await openPopup(
      context,
      title: "statement-password-remove-question".tr(),
      description: "statement-password-remove-description".tr(
        args: [shadowAccountName(context, widget.account, listen: false).trim()],
      ),
      icon: externalIcon(Icons.key_off_outlined, Icons.key_off_rounded),
      onCancel: () => popRoute(context, false),
      onCancelLabel: "cancel".tr(),
      onSubmit: () => popRoute(context, true),
      onSubmitLabel: "remove".tr(),
    );
    if (confirmed != true) return;
    await statementPasswords.remove(widget.account.externalAccountPk);
    if (mounted) reload();
  }

  Widget text(String title, String description, {Key? key}) {
    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextFont(
          text: title,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          maxLines: 2,
        ),
        SizedBox(height: 2),
        TextFont(
          text: description,
          fontSize: 14,
          maxLines: 6,
          textColor: externalSecondaryText(context),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    String name = shadowAccountName(context, widget.account).trim();
    if (!statementPasswords.canSave) {
      return Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 18,
          vertical: 6,
        ),
        child: text(
          "statement-password-web".tr(),
          "statement-password-web-description".tr(),
          key: const ValueKey("statement-password-web"),
        ),
      );
    }
    return FutureBuilder<bool>(
      future: saved,
      builder: (context, snapshot) {
        if (!snapshot.hasData) return SizedBox(height: 48);
        bool isSaved = snapshot.data!;
        return Padding(
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: 18,
            vertical: 6,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              isSaved
                  ? text(
                      "statement-password-saved".tr(),
                      "statement-password-saved-description".tr(args: [name]),
                      key: const ValueKey("statement-password-saved"),
                    )
                  : text(
                      "statement-password-not-saved".tr(),
                      "statement-password-not-saved-description".tr(),
                      key: const ValueKey("statement-password-not-saved"),
                    ),
              if (isSaved) ...[
                SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Button(
                      key: const ValueKey("statement-password-change"),
                      flexibleLayout: true,
                      label: "change".tr(),
                      color: Theme.of(context).colorScheme.tertiaryContainer,
                      textColor: Theme.of(
                        context,
                      ).colorScheme.onTertiaryContainer,
                      onTap: change,
                    ),
                    Button(
                      key: const ValueKey("statement-password-remove"),
                      flexibleLayout: true,
                      label: "remove".tr(),
                      color: Theme.of(context).colorScheme.errorContainer,
                      textColor: Theme.of(context).colorScheme.onErrorContainer,
                      onTap: remove,
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

// Which copy of each statement goes to Drive: Don't keep, Original file or Decrypted copy.
class KeepStatementFilesSetting extends StatelessWidget {
  const KeepStatementFilesSetting({
    required this.source,
    required this.account,
    super.key,
  });

  final ExternalSource source;
  final ExternalAccount account;

  @override
  Widget build(BuildContext context) {
    ExternalKeptCopy current = keptCopyOf(
      database.externalAccountsDao.configOf(source),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (ExternalKeptCopy copy in ExternalKeptCopy.values)
          _KeepFilesOption(
            copy: copy,
            selected: copy == current,
            onTap: () => database.externalAccountsDao.setSourceConfig(
              source.externalSourcePk,
              "keepFiles",
              copy.name,
            ),
          ),
        if (current != ExternalKeptCopy.none)
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: 18,
              end: 18,
              top: 4,
            ),
            child: TextFont(
              key: const ValueKey("statement-source-keep-folder"),
              text: "statement-files-go-to".tr(args: [
                storageFolderPlace([statementsFolderName, shadowAccountName(context, account).trim()]),
              ]),
              fontSize: 13,
              maxLines: 4,
              textColor: externalSecondaryText(context),
            ),
          ),
      ],
    );
  }
}

class _KeepFilesOption extends StatelessWidget {
  const _KeepFilesOption({
    required this.copy,
    required this.selected,
    required this.onTap,
  });

  final ExternalKeptCopy copy;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    (String, String) text = switch (copy) {
      ExternalKeptCopy.none => (
        "statement-source-keep-none".tr(),
        "statement-source-keep-none-description".tr(),
      ),
      ExternalKeptCopy.original => (
        "statement-source-keep-original".tr(),
        "statement-source-keep-original-description".tr(),
      ),
      ExternalKeptCopy.decrypted => (
        "statement-source-keep-decrypted".tr(),
        "statement-source-keep-decrypted-description".tr(),
      ),
    };
    return Tappable(
      key: ValueKey("statement-keep-" + copy.name),
      color: Colors.transparent,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 18,
          vertical: 9,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              color: Theme.of(context).colorScheme.primary,
            ),
            SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: text.$1,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    maxLines: 2,
                  ),
                  SizedBox(height: 2),
                  TextFont(
                    text: text.$2,
                    fontSize: 14,
                    maxLines: 6,
                    textColor: copy == ExternalKeptCopy.decrypted
                        ? getColor(context, "warningOrange")
                        : externalSecondaryText(context),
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
