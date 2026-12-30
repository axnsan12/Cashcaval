import 'dart:convert';

import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/externalAccountCards.dart' show externalSecondaryText;
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/external/enableBanking/client.dart';
import 'package:budget/struct/external/enableBanking/ebApp.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/framework/pageFramework.dart';
import 'package:budget/widgets/selectChips.dart';
import 'package:budget/widgets/settingsContainers.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/saveFile.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

// The setup of the bank connection (EA-12, docs/features/external-accounts.md §5.4): the user's own
// Enable Banking application on this phone. A new application gets a 4096-bit key that Cashcaval
// makes in the Android Keystore; the user pastes or uploads its certificate in Enable Banking's
// Control Panel, links their accounts there, and pastes the application ID. An existing application
// brings its own key file. Either way, a test call checks the pair before the page reports success.

const String ebSignUpUrl = "https://enablebanking.com/sign-in/";
const String ebControlPanelUrl = "https://enablebanking.com/cp/applications";
// The privacy policy and the terms of use share one page.
const String cashcavalPrivacyUrl = "https://cashcaval.cvjd.me/policy.html";
const String cashcavalTermsUrl = "https://cashcaval.cvjd.me/policy.html#terms";

// Opens the setup. Returns whether an application works on this phone when it closes.
Future<bool> openEnableBankingSetup(BuildContext context) async {
  dynamic ready = await pushRoute(context, const EnableBankingSetupPage());
  return ready == true;
}

enum _SetupPath { newApplication, existingApplication }

class EnableBankingSetupPage extends StatefulWidget {
  const EnableBankingSetupPage({super.key});

  @override
  State<EnableBankingSetupPage> createState() => _EnableBankingSetupPageState();
}

class _EnableBankingSetupPageState extends State<EnableBankingSetupPage> {
  _SetupPath path = _SetupPath.newApplication;
  final TextEditingController appId = TextEditingController();
  EbApp? saved;
  String? certificate;
  int? keyBits;
  bool? strongBox;
  String? pem;
  String? pemFileName;
  int? pemBits;
  String? pemProblem;
  bool working = false;
  bool makingKey = false;
  String? testMessage;
  bool? testPassed;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    appId.dispose();
    super.dispose();
  }

  Future<void> load() async {
    EbApp? app = await loadEbApp();
    String? cert;
    try {
      cert = await ebKeys.certificate(ebKeyAlias);
    } on EbKeyException {
      cert = null;
    }
    if (!mounted) return;
    setState(() {
      saved = app;
      certificate = cert;
      if (app != null) {
        appId.text = app.appId;
        path = app.key == EbKeyKind.pem
            ? _SetupPath.existingApplication
            : _SetupPath.newApplication;
      }
    });
  }

  // Makes the application's key. Enable Banking accepts 4096-bit keys, which StrongBox can't hold,
  // so the key goes into the TEE.
  Future<void> makeKey() async {
    setState(() {
      working = true;
      makingKey = true;
    });
    try {
      EbGeneratedKey key = await ebKeys.generateKey(ebKeyAlias, bits: 4096);
      setState(() {
        certificate = key.certificatePem;
        keyBits = key.bits;
        strongBox = key.strongBox;
        testMessage = null;
        testPassed = null;
      });
    } on EbKeyException catch (e) {
      setState(() => testMessage = "eb-setup-key-failed".tr(args: [e.message ?? e.code]));
    } finally {
      if (mounted) {
        setState(() {
          working = false;
          makingKey = false;
        });
      }
    }
  }

  void copyCertificate() {
    if (certificate == null) return;
    copyToClipboard(certificate!, customSnackbarDescription: "eb-setup-certificate-copied".tr());
  }

  Future<void> shareCertificate(BuildContext boxContext) async {
    if (certificate == null) return;
    await saveFile(
      boxContext: boxContext,
      dataStore: null,
      dataString: certificate,
      fileName: "cashcaval-enablebanking-certificate.pem",
      successMessage: "eb-setup-certificate-ready",
      errorMessage: "eb-setup-certificate-failed",
      folder: null,
      shareFile: true,
    );
  }

  Future<void> pickKeyFile() async {
    List<PlatformFile> files = await FilePicker.pickFiles();
    if (files.isEmpty) return;
    String text;
    try {
      text = utf8.decode(await files.first.readAsBytes());
    } catch (_) {
      setState(() => pemProblem = "eb-setup-key-unreadable".tr());
      return;
    }
    try {
      int bits = await ebKeys.checkPem(text);
      setState(() {
        pem = text;
        pemFileName = files.first.name;
        pemBits = bits;
        pemProblem = null;
        testMessage = null;
        testPassed = null;
      });
    } on EbKeyException catch (e) {
      setState(() {
        pem = null;
        pemFileName = files.first.name;
        pemBits = null;
        pemProblem = e.code == "encryptedKey"
            ? "eb-setup-key-encrypted".tr()
            : "eb-setup-key-unreadable".tr();
      });
    }
  }

  bool get canTest {
    if (appId.text.trim().isEmpty || working) return false;
    return path == _SetupPath.newApplication
        ? certificate != null
        : pem != null || saved?.key == EbKeyKind.pem;
  }

  // Saves the application and calls GET /aspsps with it. Keeps the application when the call
  // works, and says what to fix when it doesn't.
  Future<void> test() async {
    setState(() {
      working = true;
      testMessage = null;
      testPassed = null;
    });
    EbApp app = EbApp(
      appId: appId.text.trim(),
      key: path == _SetupPath.newApplication ? EbKeyKind.keystore : EbKeyKind.pem,
    );
    await saveEbApp(app);
    if (path == _SetupPath.existingApplication && pem != null) {
      await saveEbPem(pem);
    } else if (path == _SetupPath.newApplication) {
      await saveEbPem(null);
    }
    EnableBankingClient? client = await enableBankingClient();
    String message;
    bool passed = false;
    if (client == null) {
      message = "eb-setup-test-no-key".tr();
    } else {
      try {
        List<EbAspsp> banks = await client.aspsps();
        passed = true;
        message = "eb-setup-test-passed".tr(args: [banks.length.toString()]);
      } on EbException catch (e) {
        message = e.inactiveApplication
            ? "eb-setup-test-inactive".tr()
            : e.badJwt
            ? (path == _SetupPath.newApplication
                ? "eb-setup-test-bad-key".tr()
                : "eb-setup-test-bad-imported-key".tr())
            : "eb-setup-test-error".tr(args: [e.message]);
      } on EbKeyException catch (e) {
        message = "eb-setup-key-failed".tr(args: [e.message ?? e.code]);
      } catch (e) {
        message = "eb-setup-test-network".tr();
      } finally {
        client.close();
      }
    }
    if (!mounted) return;
    setState(() {
      working = false;
      saved = app;
      testMessage = message;
      testPassed = passed;
    });
  }

  Future<void> forget() async {
    await forgetEbApp();
    if (!mounted) return;
    setState(() {
      saved = null;
      certificate = null;
      pem = null;
      pemFileName = null;
      appId.clear();
      testMessage = null;
      testPassed = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return PageFramework(
      title: "eb-setup-title".tr(),
      dragDownToDismiss: true,
      horizontalPaddingConstrained: true,
      listWidgets: [
        _Text("eb-setup-intro".tr()),
        SelectChips<_SetupPath>(
          items: _SetupPath.values,
          allowMultipleSelected: false,
          wrapped: true,
          extraHorizontalPadding: 13,
          getSelected: (p) => p == path,
          onSelected: (p) => setState(() {
            path = p;
            testMessage = null;
            testPassed = null;
          }),
          getLabel: (p) => p == _SetupPath.newApplication
              ? "eb-setup-new".tr()
              : "eb-setup-existing".tr(),
        ),
        if (path == _SetupPath.newApplication) ..._newApplication(context),
        if (path == _SetupPath.existingApplication) ..._existingApplication(context),
        _Step(number: path == _SetupPath.newApplication ? 6 : 3, title: "eb-setup-test".tr()),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 4, 18, 4),
          child: Button(
            key: const ValueKey("eb-setup-test"),
            label: working && !makingKey ? "eb-setup-testing".tr() : "eb-setup-test-button".tr(),
            expandedLayout: true,
            loading: working && !makingKey,
            disabled: !canTest,
            onTap: test,
          ),
        ),
        if (testMessage != null)
          ExternalCard(
            key: const ValueKey("eb-setup-result"),
            borderColor: testPassed == true
                ? getColor(context, "incomeAmount")
                : Theme.of(context).colorScheme.error,
            child: TextFont(text: testMessage!, fontSize: 15, maxLines: 6),
          ),
        if (testPassed == true)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(18, 8, 18, 4),
            child: Button(
              key: const ValueKey("eb-setup-done"),
              label: "eb-setup-continue".tr(),
              expandedLayout: true,
              onTap: () => popRoute(context, true),
            ),
          ),
        if (saved != null)
          SettingsContainer(
            key: const ValueKey("eb-setup-forget"),
            title: "eb-setup-forget".tr(),
            description: "eb-setup-forget-description".tr(),
            icon: Icons.delete_outline,
            onTap: forget,
          ),
        SizedBox(height: 30),
      ],
    );
  }

  List<Widget> _newApplication(BuildContext context) {
    String email = (appStateSettings["currentUserEmail"] ?? "").toString().trim();
    return [
      _Step(number: 1, title: "eb-setup-step-account".tr()),
      _Text("eb-setup-step-account-description".tr()),
      _LinkButton(label: "eb-setup-open-enable-banking".tr(), url: ebSignUpUrl),
      _Step(number: 2, title: "eb-setup-step-register".tr()),
      _Text("eb-setup-step-register-description".tr()),
      _LinkButton(label: "eb-setup-open-control-panel".tr(), url: ebControlPanelUrl),
      _CopyRow(label: "eb-setup-value-name".tr(), value: "Cashcaval"),
      _CopyRow(label: "eb-setup-value-redirect".tr(), value: ebRedirectUrl),
      _CopyRow(
        label: "eb-setup-value-description".tr(),
        value: "eb-setup-value-description-text".tr(),
      ),
      if (email.isNotEmpty)
        _CopyRow(
          key: const ValueKey("eb-setup-value-email"),
          label: "eb-setup-value-email-label".tr(),
          value: email,
        ),
      _CopyRow(label: "eb-setup-value-privacy".tr(), value: cashcavalPrivacyUrl),
      _CopyRow(label: "eb-setup-value-terms".tr(), value: cashcavalTermsUrl),
      if (email.isEmpty) _Text("eb-setup-value-email".tr()),
      _Step(number: 3, title: "eb-setup-step-key".tr()),
      _Text(makingKey
          ? "eb-setup-making-key-description".tr()
          : certificate == null
          ? "eb-setup-step-key-description".tr()
          : keyBits == null
          ? "eb-setup-key-ready".tr()
          : strongBox == true
          ? "eb-setup-key-made-strongbox".tr(args: [keyBits.toString()])
          : "eb-setup-key-made".tr(args: [keyBits.toString()])),
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 4, 18, 4),
        child: certificate == null
            ? Button(
                key: const ValueKey("eb-setup-make-key"),
                label: makingKey ? "eb-setup-making-key".tr() : "eb-setup-make-key".tr(),
                expandedLayout: true,
                loading: makingKey,
                disabled: working,
                onTap: makeKey,
              )
            : Row(
                children: [
                  Expanded(
                    child: Button(
                      key: const ValueKey("eb-setup-copy-certificate"),
                      label: "eb-setup-copy-certificate".tr(),
                      expandedLayout: true,
                      onTap: copyCertificate,
                    ),
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Builder(
                      builder: (boxContext) => Button(
                        key: const ValueKey("eb-setup-share-certificate"),
                        label: "eb-setup-share-certificate".tr(),
                        expandedLayout: true,
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        textColor: Theme.of(context).colorScheme.onSecondaryContainer,
                        onTap: () => shareCertificate(boxContext),
                      ),
                    ),
                  ),
                ],
              ),
      ),
      _Step(number: 4, title: "eb-setup-step-link".tr()),
      _Text("eb-setup-step-link-description".tr()),
      _Step(number: 5, title: "eb-setup-step-id".tr()),
      _AppIdField(controller: appId, onChanged: () => setState(() {})),
    ];
  }

  List<Widget> _existingApplication(BuildContext context) => [
        _Step(number: 1, title: "eb-setup-step-id".tr()),
        _AppIdField(controller: appId, onChanged: () => setState(() {})),
        _Step(number: 2, title: "eb-setup-step-key-file".tr()),
        _Text(pemProblem ??
            (pemBits != null
                ? "eb-setup-key-file-ready".tr(args: [pemFileName ?? "", pemBits.toString()])
                : saved?.key == EbKeyKind.pem
                ? "eb-setup-key-file-saved".tr()
                : "eb-setup-key-file-description".tr())),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(18, 4, 18, 4),
          child: Button(
            key: const ValueKey("eb-setup-pick-key"),
            label: "eb-setup-pick-key".tr(),
            expandedLayout: true,
            disabled: working,
            onTap: pickKeyFile,
          ),
        ),
      ];
}

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.title});
  final int number;
  final String title;

  @override
  Widget build(BuildContext context) => ExternalSectionHeader(title: "$number. $title");
}

class _Text extends StatelessWidget {
  const _Text(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 6),
        child: TextFont(
          text: text,
          fontSize: 14,
          maxLines: 12,
          textColor: externalSecondaryText(context),
        ),
      );
}

class _LinkButton extends StatelessWidget {
  const _LinkButton({required this.label, required this.url});
  final String label;
  final String url;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 2, 18, 6),
        child: Button(
          label: label,
          expandedLayout: true,
          color: Theme.of(context).colorScheme.secondaryContainer,
          textColor: Theme.of(context).colorScheme.onSecondaryContainer,
          onTap: () => openUrl(url),
        ),
      );
}

// A value to paste into the Control Panel, with a copy button.
class _CopyRow extends StatelessWidget {
  const _CopyRow({required this.label, required this.value, super.key});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => SettingsContainer(
        title: label,
        description: value,
        icon: Icons.copy_outlined,
        onTap: () => copyToClipboard(value),
      );
}

class _AppIdField extends StatelessWidget {
  const _AppIdField({required this.controller, required this.onChanged});
  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(18, 0, 18, 6),
        child: TextInput(
          key: const ValueKey("eb-setup-app-id"),
          labelText: "eb-setup-app-id".tr(),
          controller: controller,
          padding: EdgeInsetsDirectional.zero,
          onChanged: (_) => onChanged(),
        ),
      );
}
