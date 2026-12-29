import 'package:budget/colors.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/external/bankConsentPage.dart';
import 'package:budget/pages/external/externalAccountCards.dart';
import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/pages/external/notificationSetupPage.dart';
import 'package:budget/pages/external/scanSourcePage.dart';
import 'package:budget/pages/external/statementUploadPage.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/external/enableBanking/ebApp.dart';
import 'package:budget/struct/external/notificationSource.dart';
import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:budget/widgets/framework/popupFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

// The sources a user can add to an external account (EA-06), and the source rows that the link
// sheet (EA-03) shares. Statement uploads and typing by hand work everywhere. The bank connection, notifications and app
// scans need the Android app, and say so elsewhere. The other kinds read "Coming later".

// The kinds in the order the sheets list them. The bank connection is the only one with access to the bank, and it takes
// the longest to set up, so it comes after those that need neither.
const List<ExternalSourceKind> externalSourceKindsToOffer = [
  ExternalSourceKind.statement,
  ExternalSourceKind.notification,
  ExternalSourceKind.scan,
  ExternalSourceKind.psd2,
  ExternalSourceKind.api,
];

// The ways to fill a new external account: the sources, and by hand, which needs no source.
const List<ExternalSourceKind> waysToFillExternalAccount = [
  ExternalSourceKind.statement,
  ExternalSourceKind.notification,
  ExternalSourceKind.scan,
  ExternalSourceKind.manual,
  ExternalSourceKind.psd2,
  ExternalSourceKind.api,
];

// Whether this version of Cashcaval can set a source of `kind` up on this device.
bool externalSourceAvailable(ExternalSourceKind kind) => switch (kind) {
      ExternalSourceKind.statement => true,
      ExternalSourceKind.notification => notificationBridge.available,
      ExternalSourceKind.psd2 => ebKeys.available,
      ExternalSourceKind.scan => scanBridge.available,
      ExternalSourceKind.manual => true,
      _ => false,
    };

String externalSourceOptionTitle(ExternalSourceKind kind) =>
    kind == ExternalSourceKind.statement
    ? "external-add-source-statement".tr()
    : externalSourceKindName(kind);

// The kinds that only the Android app can set up.
const Set<ExternalSourceKind> androidSourceKinds = {
  ExternalSourceKind.psd2,
  ExternalSourceKind.notification,
  ExternalSourceKind.scan,
};

// Returns what a source of `kind` reads from and where it works. A kind that isn't available here says that it needs
// the Android app, or "Coming later" when no version of Cashcaval has it.
String externalSourceOptionDescription(ExternalSourceKind kind) {
  String description = switch (kind) {
    ExternalSourceKind.statement =>
      "external-add-source-statement-description".tr(),
    ExternalSourceKind.psd2 => "external-add-source-bank-description".tr(),
    ExternalSourceKind.notification =>
      "external-add-source-notifications-description".tr(),
    ExternalSourceKind.scan => "external-add-source-scan-description".tr(),
    ExternalSourceKind.api => "external-add-source-api-description".tr(),
    ExternalSourceKind.manual => "external-add-source-manual-description".tr(),
  };
  if (externalSourceAvailable(kind)) return description;
  if (androidSourceKinds.contains(kind)) return "android-app-only".tr();
  return description + " · " + "external-add-source-coming-later".tr();
}

// Names a way to fill an external account, with what the user has to know before choosing it: that it needs access to
// the bank, or the Android app on another platform.
String externalWayToFill(ExternalSourceKind kind) => [
      externalSourceKindName(kind),
      if (kind == ExternalSourceKind.psd2)
        "external-add-source-needs-bank-access".tr(),
      if (!externalSourceAvailable(kind)) "android-app-only".tr(),
    ].join(" · ");

// Opens the statement upload of an account, adding its statement source first when it has none.
Future<void> uploadStatementTo(
  BuildContext context,
  ExternalAccount account,
) async {
  await database.externalAccountsDao.sourceOfKind(
    account.externalAccountPk,
    ExternalSourceKind.statement,
    label: "external-source-statements".tr(),
  );
  if (!context.mounted) return;
  await openStatementUpload(context, account);
}

// Opens the Add Source sheet. Picking Statement upload adds the statement source and opens the
// upload; picking Notifications opens their setup. The caller passes the sources and imports it
// shows, so the sheet opens with every kind already marked.
Future<void> openAddSourceSheet(
  BuildContext context,
  ExternalAccount account, {
  List<ExternalSource>? sources,
  List<ExternalImport>? imports,
}) async {
  dynamic picked = await openBottomSheet(
    context,
    AddSourceSheet(account: account, sources: sources, imports: imports),
  );
  if (!context.mounted) return;
  if (picked == ExternalSourceKind.statement) {
    await uploadStatementTo(context, account);
  } else if (picked == ExternalSourceKind.notification) {
    await openNotificationSetup(context, account);
  } else if (picked == ExternalSourceKind.psd2) {
    await openBankConnection(context, account);
  } else if (picked == ExternalSourceKind.scan) {
    await openScanSetup(context, account);
  }
}

// What the trailing mark of a source option shows.
enum ExternalSourceOptionMark { open, added, unavailable }

// One kind of source in a list: its icon, name and description, and a mark: a chevron when it can
// be picked, a check when the account has it, a dash when it isn't available.
class ExternalSourceOption extends StatelessWidget {
  const ExternalSourceOption({
    required this.kind,
    required this.description,
    required this.mark,
    this.onTap,
    super.key,
  });

  final ExternalSourceKind kind;
  final String description;
  final ExternalSourceOptionMark mark;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    bool faint = mark != ExternalSourceOptionMark.open;
    Color secondary = externalSecondaryText(context);
    return Tappable(
      key: ValueKey("external-source-option-" + kind.name),
      onTap: onTap,
      color: Colors.transparent,
      borderRadius: 12,
      child: Padding(
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: 4,
          vertical: 9,
        ),
        child: Row(
          children: [
            Icon(
              externalSourceKindIcon(kind),
              size: 26,
              color: faint
                  ? secondary.withValues(alpha: 0.45)
                  : Theme.of(context).colorScheme.secondary,
            ),
            SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFont(
                    text: externalSourceOptionTitle(kind),
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    maxLines: 3,
                    textColor: faint ? secondary : null,
                  ),
                  SizedBox(height: 2),
                  TextFont(
                    text: description,
                    fontSize: 13.5,
                    maxLines: 4,
                    textColor: secondary,
                  ),
                ],
              ),
            ),
            SizedBox(width: 8),
            _OptionMark(mark: mark),
          ],
        ),
      ),
    );
  }
}

class _OptionMark extends StatelessWidget {
  const _OptionMark({required this.mark});

  final ExternalSourceOptionMark mark;

  @override
  Widget build(BuildContext context) {
    return switch (mark) {
      ExternalSourceOptionMark.open => Icon(
        externalIcon(Icons.chevron_right_outlined, Icons.chevron_right_rounded),
        color: Theme.of(context).colorScheme.secondary,
      ),
      ExternalSourceOptionMark.added => Icon(
        externalIcon(Icons.check_outlined, Icons.check_rounded),
        color: getColor(context, "incomeAmount"),
      ),
      ExternalSourceOptionMark.unavailable => TextFont(
        text: "—",
        fontSize: 16,
        textColor: externalSecondaryText(context).withValues(alpha: 0.5),
      ),
    };
  }
}

// The Add Source sheet (EA-06): one row per kind. Kinds the account has show a check with "Added";
// kinds that aren't available are greyed with the reason. Pops the picked kind.
class AddSourceSheet extends StatelessWidget {
  const AddSourceSheet({required this.account, this.sources, this.imports, super.key});

  final ExternalAccount account;
  final List<ExternalSource>? sources;
  final List<ExternalImport>? imports;

  @override
  Widget build(BuildContext context) {
    return PopupFramework(
      title: "external-account-add-source".tr(),
      subtitle: "external-add-source-subtitle".tr(),
      child: ExternalAccountWatch(
        accountPk: account.externalAccountPk,
        initialSources: this.sources,
        initialImports: this.imports,
        builder: (context, sources, imports) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (ExternalSourceKind kind in externalSourceKindsToOffer)
              _kindOption(context, kind, sources, imports),
          ],
        ),
      ),
    );
  }

  Widget _kindOption(
    BuildContext context,
    ExternalSourceKind kind,
    List<ExternalSource> sources,
    List<ExternalImport> imports,
  ) {
    ExternalSource? added = sources.where((s) => s.kind == kind).firstOrNull;
    if (added != null) {
      ExternalImport? last = latestImportOf(added.externalSourcePk, imports);
      return ExternalSourceOption(
        kind: kind,
        description: last == null
            ? "external-add-source-added".tr()
            : "external-add-source-added-last".tr(
                args: [
                  getWordedDateShort(
                    last.periodEnd,
                    includeYear: true,
                    showTodayTomorrow: false,
                  ),
                ],
              ),
        mark: ExternalSourceOptionMark.added,
      );
    }
    bool available = externalSourceAvailable(kind);
    return ExternalSourceOption(
      kind: kind,
      description: externalSourceOptionDescription(kind),
      mark: available
          ? ExternalSourceOptionMark.open
          : ExternalSourceOptionMark.unavailable,
      onTap: available ? () => popRoute(context, kind) : null,
    );
  }
}
