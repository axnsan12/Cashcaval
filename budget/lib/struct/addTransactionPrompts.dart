import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

/// Describes one step that can be asked for when a transaction is added.
class PromptInfo {
  const PromptInfo({
    required this.key,
    required this.labelKey,
    required this.icon,
    this.hasOptions = false,
    this.descriptionKey,
  });

  /// The settings key that turns the step on; also its id in
  /// `addTransactionOrder`.
  final String key;
  final String labelKey;
  final IconData icon;
  final bool hasOptions;
  final String? descriptionKey;
}

const String promptTitle = "askForTransactionTitle";
const String promptCategory = "askForTransactionCategory";
const String promptAmount = "askForTransactionAmount";
const String promptDate = "askForTransactionDate";
const String promptTime = "askForTransactionTime";
const String promptNote = "askForTransactionNoteSeparate";
const String promptAccount = "askForTransactionAccount";
const String promptBudget = "askForTransactionBudget";
const String promptGoal = "askForTransactionGoal";
const String promptLoan = "askForTransactionLoan";
const String promptOptionalParams = "askForOptionalParams";

/// Every step, in the order the prompts page lists the disabled ones.
const List<PromptInfo> transactionPrompts = [
  PromptInfo(
      key: promptTitle,
      labelKey: "title",
      icon: Icons.title_rounded,
      hasOptions: true),
  PromptInfo(
      key: promptCategory,
      labelKey: "category",
      icon: Icons.category_rounded,
      hasOptions: true,
      descriptionKey: "skipped-when-title-sets-category"),
  PromptInfo(
      key: promptAmount,
      labelKey: "amount",
      icon: Icons.calculate_rounded,
      hasOptions: true),
  PromptInfo(
      key: promptDate, labelKey: "date", icon: Icons.calendar_month_rounded),
  PromptInfo(
      key: promptTime, labelKey: "time", icon: Icons.schedule_rounded),
  PromptInfo(
      key: promptNote,
      labelKey: "note",
      icon: Icons.sticky_note_2_rounded,
      hasOptions: true),
  PromptInfo(
      key: promptAccount,
      labelKey: "account",
      icon: Icons.account_balance_wallet_rounded),
  PromptInfo(
      key: promptBudget, labelKey: "budget", icon: Icons.donut_small_rounded),
  PromptInfo(key: promptGoal, labelKey: "goals", icon: Icons.savings_rounded),
  PromptInfo(
      key: promptLoan, labelKey: "loans", icon: Icons.archive_rounded),
  PromptInfo(
      key: promptOptionalParams,
      labelKey: "budget-goal-and-loan",
      icon: Icons.checklist_rounded,
      descriptionKey: "budget-goal-and-loan-description"),
];

/// The default value of `addTransactionOrder`, as Cashew stores it.
const List<String> defaultAddTransactionOrder = [
  promptDate,
  promptTime,
  promptTitle,
  promptNote,
  promptCategory,
  promptAmount,
  promptAccount,
  promptBudget,
  promptGoal,
  promptLoan,
  promptOptionalParams,
];

PromptInfo promptInfo(String key) =>
    transactionPrompts.firstWhere((prompt) => prompt.key == key);

/// Returns [current] without unknown or repeated keys and with every missing
/// default key inserted right after the key that precedes it in [defaults].
List<String> fixOrderList(List current, List<String> defaults) {
  List<String> out = [];
  for (dynamic key in current) {
    if (key is String && defaults.contains(key) && !out.contains(key)) {
      out.add(key);
    }
  }
  for (int i = 0; i < defaults.length; i++) {
    String key = defaults[i];
    if (out.contains(key)) continue;
    int insertAt = 0;
    for (int j = i - 1; j >= 0; j--) {
      int index = out.indexOf(defaults[j]);
      if (index != -1) {
        insertAt = index + 1;
        break;
      }
    }
    out.insert(insertAt, key);
  }
  return out;
}

bool isPromptEnabled(Map<String, dynamic> settings, String key) =>
    settings[key] == true;

/// Returns the enabled steps in the order they run.
List<String> enabledPrompts(Map<String, dynamic> settings) {
  List<String> order = fixOrderList(
      settings["addTransactionOrder"] ?? [], defaultAddTransactionOrder);
  return [
    for (String key in order)
      if (isPromptEnabled(settings, key)) key
  ];
}

/// Returns the disabled steps in the order the prompts page lists them.
List<String> disabledPrompts(Map<String, dynamic> settings) {
  List<String> order = fixOrderList(
      settings["addTransactionOrder"] ?? [], defaultAddTransactionOrder);
  return [
    for (String key in order)
      if (!isPromptEnabled(settings, key)) key
  ];
}

/// Returns the order after enabling or disabling [key]. An enabled step moves
/// right after the last enabled one, so it joins the end of the sequence.
List<String> orderAfterToggle(
    Map<String, dynamic> settings, String key, bool enabled) {
  List<String> order = fixOrderList(
      settings["addTransactionOrder"] ?? [], defaultAddTransactionOrder);
  if (!enabled) return order;
  List<String> enabledKeys = [
    for (String k in order)
      if (k != key && isPromptEnabled(settings, k)) k
  ];
  order.remove(key);
  if (enabledKeys.isEmpty) {
    order.insert(0, key);
  } else {
    order.insert(order.indexOf(enabledKeys.last) + 1, key);
  }
  return order;
}

/// Returns the order after moving the enabled step at [from] to [to], both
/// indices into [enabledPrompts]. Disabled steps keep their places.
List<String> orderAfterMove(Map<String, dynamic> settings, int from, int to) {
  List<String> order = fixOrderList(
      settings["addTransactionOrder"] ?? [], defaultAddTransactionOrder);
  List<String> enabled = enabledPrompts(settings);
  if (from < 0 || from >= enabled.length) return order;
  String moved = enabled.removeAt(from);
  enabled.insert(to.clamp(0, enabled.length), moved);
  // Refill the enabled slots of the full order with the new sequence.
  int next = 0;
  return [
    for (String key in order)
      if (isPromptEnabled(settings, key)) enabled[next++] else key
  ];
}

/// The steps that are on by default, in their order.
const List<String> defaultEnabledPrompts = [
  promptTitle,
  promptCategory,
  promptAmount,
];

/// The same steps with the amount before the category, so that the amount can
/// help to suggest one.
const List<String> amountFirstPrompts = [
  promptTitle,
  promptAmount,
  promptCategory,
];

/// Returns the order that runs [to] when [settings] run exactly the steps
/// [from] now, or null when the user chose other steps.
List<String>? orderInstead(Map<String, dynamic> settings,
    {required List<String> from, required List<String> to}) {
  if (!listEquals(enabledPrompts(settings), from)) return null;
  // Refill the enabled slots of the full order with the new sequence.
  int next = 0;
  return [
    for (String key in fixOrderList(
        settings["addTransactionOrder"] ?? [], defaultAddTransactionOrder))
      if (isPromptEnabled(settings, key)) to[next++] else key
  ];
}

/// Whether the amount is still asked for after step [index] of [steps], before
/// the category.
bool amountComesNext(List<String> steps, int index) {
  List<String> left = steps.sublist(index + 1);
  int amount = left.indexOf(promptAmount);
  int category = left.indexOf(promptCategory);
  return amount != -1 && (category == -1 || amount < category);
}

/// Returns the steps to run for a new transaction. Account is skipped with a
/// single account, and Date and Time when the caller already chose a date.
List<String> promptsToRun(
  Map<String, dynamic> settings, {
  int walletCount = 2,
  bool dateGiven = false,
}) {
  return [
    for (String key in enabledPrompts(settings))
      if (!(key == promptAccount && walletCount <= 1) &&
          !(dateGiven && (key == promptDate || key == promptTime)))
        key
  ];
}

/// The label key of the button that leads from a step to [nextKey].
String nextStepLabelKey(String? nextKey, {required bool saveAtEnd}) {
  switch (nextKey) {
    case promptTitle:
      return "set-title";
    case promptCategory:
      return "select-category";
    case promptAmount:
      return "enter-amount";
    case promptDate:
      return "select-date";
    case promptTime:
      return "select-time";
    case promptNote:
      return "add-note";
    case promptAccount:
      return "select-account";
    case promptBudget:
      return "select-budget";
    case promptGoal:
      return "select-goal";
    case promptLoan:
      return "select-loan";
    case promptOptionalParams:
      return "budget-goal-and-loan";
    default:
      return saveAtEnd ? "add-transaction" : "done";
  }
}
