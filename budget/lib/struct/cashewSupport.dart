// The dialog that asks Cashcaval's users to support Cashew, and the one that thanks those who do.
// openCashewSupportPromptCheck (widgets/cashewSupportDialogs.dart) shows them at startup.

// The user said they already support Cashew. A user setting: backups and sync carry it.
const String cashewSupporterSetting = "cashewSupporter";

// The thank-you dialog has been shown. Once it has, no Cashew dialog shows again.
const String cashewThanksShownSetting = "cashewThanksShown";

// When the support dialog last showed on this device, as DateTime.toString() gives it, or "" before
// the first time. A device setting: restores and sync keep this device's value.
const String cashewSupportLastShownSetting = "cashewSupportLastShown";

// Cashew's own setting: the product of the Cashew Pro purchase that a Cashew backup restores, such as
// cashew.pro.yearly, cashew.pro.monthly, cashew.pro.lifetime (Android) or cashew.pro.life (iOS).
const String cashewPurchaseIdSetting = "purchaseID";

// The time the support dialog waits after it last showed.
const Duration cashewSupportInterval = Duration(days: 30);

const String cashewPlayStoreUrl =
    "https://play.google.com/store/apps/details?id=com.budget.tracker_app";
const String cashewAppStoreUrl =
    "https://apps.apple.com/us/app/cashew-expense-budget-tracker/id6463662930";

enum CashewSupportPrompt { none, support, thanks }

// Returns whether the settings show a Cashew Pro purchase, restored from a Cashew backup.
bool boughtCashewPro(Map<String, dynamic> settings) {
  Object? purchaseId = settings[cashewPurchaseIdSetting];
  return purchaseId is String && purchaseId.startsWith("cashew.pro");
}

// Returns the Cashew dialog to show at a startup at the time now.
//
// Nothing shows before onboarding is done, nor in the session that finishes it: numLogins counts the
// startups after onboarding and is 0 until the first of them. A user who bought Cashew Pro or said they
// support Cashew gets the thank-you dialog once, and after it no dialog ever again. Everyone else gets
// the support dialog at the first startup and then at the first startup at least 30 days after it last
// showed.
CashewSupportPrompt cashewSupportPromptAt(
    Map<String, dynamic> settings, DateTime now) {
  if (settings["hasOnboarded"] != true) return CashewSupportPrompt.none;
  Object? numLogins = settings["numLogins"];
  if (numLogins is! num || numLogins < 1) return CashewSupportPrompt.none;
  if (settings[cashewThanksShownSetting] == true) {
    return CashewSupportPrompt.none;
  }
  if (boughtCashewPro(settings) || settings[cashewSupporterSetting] == true) {
    return CashewSupportPrompt.thanks;
  }
  DateTime? lastShown =
      DateTime.tryParse(settings[cashewSupportLastShownSetting]?.toString() ?? "");
  if (lastShown == null ||
      now.difference(lastShown) >= cashewSupportInterval) {
    return CashewSupportPrompt.support;
  }
  return CashewSupportPrompt.none;
}
