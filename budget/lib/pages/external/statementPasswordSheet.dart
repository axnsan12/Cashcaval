import 'dart:math' as math;

import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/struct/external/pdfText.dart';
import 'package:budget/struct/external/statementPasswords.dart';
import 'package:budget/struct/external/statementFiles.dart' show statementsFolderName,
        suggestedKeptCopy;
import 'package:budget/struct/storage/storageConnection.dart' show storageFolderPlace;
import 'package:budget/widgets/accountText.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The password prompt of a protected PDF statement (EA-07, docs/features/external-accounts.md §5.4
// item 2), and the sheet that changes a saved password (EA-41).

// Opens the password prompt. Returns the answer once a password opened the file, or null when the
// user cancelled.
Future<StatementPasswordAnswer?> openStatementPasswordSheet(
  BuildContext context, {
  required String accountName,
  required String fileName,
  required StatementPasswordPrompt prompt,
  bool askKeep = false,
}) async {
  dynamic answer = await openBottomSheet(
    context,
    fullSnap: true,
    StatementPasswordSheet(
      accountName: accountName,
      fileName: fileName,
      prompt: prompt,
      askKeep: askKeep,
    ),
  );
  return answer is StatementPasswordAnswer ? answer : null;
}

// The prompt: the password field, "Wrong password." with a shake after a failed try, Remember (on
// by default, absent in the browser), the copy to keep at the source's first upload, Cancel and
// Open. Pops a StatementPasswordAnswer once a password opened the file.
class StatementPasswordSheet extends StatefulWidget {
  const StatementPasswordSheet({
    required this.accountName,
    required this.fileName,
    required this.prompt,
    this.askKeep = false,
    super.key,
  });

  final String accountName;
  final String fileName;
  final StatementPasswordPrompt prompt;
  // Whether the sheet offers the copy to keep.
  final bool askKeep;

  @override
  State<StatementPasswordSheet> createState() => _StatementPasswordSheetState();
}

class _StatementPasswordSheetState extends State<StatementPasswordSheet>
    with SingleTickerProviderStateMixin {
  final TextEditingController password = TextEditingController();
  late final AnimationController shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  );
  bool remember = true;
  ExternalKeptCopy keep = suggestedKeptCopy;
  bool wrong = false;
  bool unreadable = false;
  bool opening = false;

  @override
  void dispose() {
    password.dispose();
    shake.dispose();
    super.dispose();
  }

  Future<void> open() async {
    String typed = password.text;
    if (typed.isEmpty || opening) return;
    setState(() {
      opening = true;
      unreadable = false;
    });
    PdfStatementText? text;
    try {
      text = await widget.prompt.attempt(typed);
    } on PdfOpenException {
      if (mounted) {
        setState(() {
          opening = false;
          unreadable = true;
        });
      }
      return;
    }
    if (!mounted) return;
    if (text == null) {
      setState(() {
        opening = false;
        wrong = true;
      });
      shake.forward(from: 0);
      return;
    }
    popRoute(
      context,
      StatementPasswordAnswer(
        password: typed,
        text: text,
        remember: widget.prompt.canRemember && remember,
        keep: widget.askKeep ? keep : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Color faint = externalSecondaryText(context);
    return PopupFramework(
      title: "statement-password-title".tr(),
      subtitle: widget.prompt.savedFailed
          ? "statement-password-saved-failed".tr()
          : "statement-password-protected".tr(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFont(
            key: const ValueKey("statement-password-file"),
            text: widget.fileName,
            fontSize: 14,
            maxLines: 2,
            textColor: faint,
          ),
          SizedBox(height: 10),
          AnimatedBuilder(
            animation: shake,
            builder: (context, child) => Transform.translate(
              offset: Offset(
                math.sin(shake.value * math.pi * 6) * 10 * (1 - shake.value),
                0,
              ),
              child: child,
            ),
            child: TextInput(
              key: const ValueKey("statement-password-field"),
              labelText: "statement-password-field".tr(),
              controller: password,
              obscureText: true,
              autocorrect: false,
              autoFocus: true,
              padding: EdgeInsetsDirectional.zero,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => open(),
              onChanged: (_) {
                if (wrong) setState(() => wrong = false);
              },
            ),
          ),
          if (wrong)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6, start: 2),
              child: TextFont(
                key: const ValueKey("statement-password-wrong"),
                text: "statement-password-wrong".tr(),
                fontSize: 14,
                maxLines: 2,
                textColor: getColor(context, "expenseAmount"),
              ),
            ),
          if (unreadable)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 6, start: 2),
              child: TextFont(
                text: "statement-pdf-unreadable".tr(),
                fontSize: 14,
                maxLines: 4,
                textColor: getColor(context, "expenseAmount"),
              ),
            ),
          SizedBox(height: 8),
          if (widget.prompt.canRemember)
            SettingsContainerSwitch(
              key: const ValueKey("statement-password-remember"),
              title: "statement-password-remember".tr(
                args: [widget.accountName.trim()],
              ),
              description: "statement-password-remember-description".tr(),
              initialValue: remember,
              horizontalPadding: 0,
              enableBorderRadius: true,
              onSwitched: (value) => setState(() => remember = value),
            ),
          if (widget.askKeep)
            Padding(
              padding: const EdgeInsetsDirectional.only(top: 8),
              child: StatementKeepChoice(
                accountName: widget.accountName,
                selected: keep,
                offerDecrypted: true,
                onChanged: (value) => setState(() => keep = value),
              ),
            ),
          SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Button(
                  key: const ValueKey("statement-password-cancel"),
                  label: "cancel".tr(),
                  expandedLayout: true,
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  textColor: Theme.of(context).colorScheme.onTertiaryContainer,
                  onTap: () => popRoute(context),
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Button(
                  key: const ValueKey("statement-password-open"),
                  label: "statement-password-open".tr(),
                  expandedLayout: true,
                  disabled: opening,
                  onTap: open,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// The copy of a statement to keep: Don't Keep, Original File (the default with a storage) and, for a
// protected PDF, Decrypted Copy, with its warning while it is chosen.
class StatementKeepChoice extends StatelessWidget {
  const StatementKeepChoice({
    required this.accountName,
    required this.selected,
    required this.onChanged,
    this.offerDecrypted = false,
    super.key,
  });

  final String accountName;
  final ExternalKeptCopy selected;
  final ValueChanged<ExternalKeptCopy> onChanged;
  final bool offerDecrypted;

  @override
  Widget build(BuildContext context) {
    Widget label(String text) => Text(text, textAlign: TextAlign.center, maxLines: 2);
    ExternalKeptCopy shown = !offerDecrypted && selected == ExternalKeptCopy.decrypted
        ? ExternalKeptCopy.original
        : selected;
    return Column(
      key: const ValueKey("statement-keep-choice"),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextFont(
          text: "statement-keep-file".tr(),
          fontSize: 15,
          fontWeight: FontWeight.bold,
          maxLines: 2,
        ),
        SizedBox(height: 2),
        TextFont(
          text: storageFolderPlace([statementsFolderName, accountName.trim()]),
          fontSize: 13,
          maxLines: 3,
          textColor: externalSecondaryText(context),
        ),
        SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<ExternalKeptCopy>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: ExternalKeptCopy.none,
                label: label("statement-preview-keep-none".tr()),
              ),
              ButtonSegment(
                value: ExternalKeptCopy.original,
                label: label("statement-preview-keep-original".tr()),
              ),
              if (offerDecrypted)
                ButtonSegment(
                  value: ExternalKeptCopy.decrypted,
                  label: label("statement-pdf-keep-decrypted".tr()),
                ),
            ],
            selected: {shown},
            onSelectionChanged: (values) => onChanged(values.first),
          ),
        ),
        if (shown == ExternalKeptCopy.decrypted)
          Padding(
            padding: const EdgeInsetsDirectional.only(top: 6, start: 2),
            child: TextFont(
              key: const ValueKey("statement-keep-decrypted-warning"),
              text: "statement-decrypted-warning".tr(),
              fontSize: 13,
              maxLines: 4,
              textColor: getColor(context, "warningOrange"),
            ),
          ),
      ],
    );
  }
}

// Asks for a new password of an external account's statements and saves it on this device (EA-41,
// Change). Returns whether it saved one.
Future<bool> openChangeStatementPasswordSheet(
  BuildContext context, {
  required ExternalAccount account,
  StatementPasswords? passwords,
}) async {
  dynamic saved = await openBottomSheet(
    context,
    fullSnap: true,
    _ChangeStatementPasswordSheet(
      account: account,
      passwords: passwords ?? statementPasswords,
    ),
  );
  return saved == true;
}

class _ChangeStatementPasswordSheet extends StatefulWidget {
  const _ChangeStatementPasswordSheet({required this.account, required this.passwords});

  final ExternalAccount account;
  final StatementPasswords passwords;

  @override
  State<_ChangeStatementPasswordSheet> createState() => _ChangeStatementPasswordSheetState();
}

class _ChangeStatementPasswordSheetState extends State<_ChangeStatementPasswordSheet> {
  final TextEditingController password = TextEditingController();

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (password.text.isEmpty) return;
    await widget.passwords.save(widget.account.externalAccountPk, password.text);
    if (mounted) popRoute(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "statement-password-change-title".tr(),
      subtitle: "statement-password-change-description".tr(
        args: [shadowAccountName(context, widget.account).trim()],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextInput(
            key: const ValueKey("statement-password-new"),
            labelText: "statement-password-new".tr(),
            controller: password,
            obscureText: true,
            autocorrect: false,
            autoFocus: true,
            padding: EdgeInsetsDirectional.zero,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => save(),
          ),
          SizedBox(height: 16),
          Button(
            key: const ValueKey("statement-password-save"),
            label: "save".tr(),
            expandedLayout: true,
            onTap: save,
          ),
        ],
      ),
    );
  }
}
