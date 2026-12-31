import 'dart:io';
import 'dart:math';

import 'package:budget/database/tables.dart';
import 'package:budget/functions.dart';
import 'package:budget/pages/settingsPage.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountPicker.dart';
import 'package:budget/widgets/amountUnlock.dart';
import 'package:budget/widgets/animatedExpanded.dart';
import 'package:budget/widgets/button.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textWidgets.dart';
import 'package:budget/widgets/util/contextMenu.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/number_symbols_data.dart';
import 'package:math_expressions/math_expressions.dart';
import 'package:budget/colors.dart';
import 'package:provider/provider.dart';
import 'package:budget/struct/currencyFunctions.dart';
import 'package:budget/widgets/selectCurrencySheet.dart';
import 'package:universal_io/io.dart';
import 'dart:ui' as ui;

String getDecimalSeparator() {
  if (appStateSettings["customNumberFormat"] == true) {
    return appStateSettings["numberFormatDecimal"].toString();
  }
  String? locale = appStateSettings["customNumberFormat"] == true
      ? "en-US"
      : Platform.localeName;
  return numberFormatSymbols[(locale).split("-")[0]]?.DECIMAL_SEP ?? ".";
}

enum NumberPadFormat {
  format123,
  format789,
}

NumberPadFormat getNumberPadFormat() {
  int? rawNumPadFormat = appStateSettings["numberPadFormat"] as int?;

  if (rawNumPadFormat != null &&
      rawNumPadFormat >= 0 &&
      rawNumPadFormat < NumberPadFormat.values.length) {
    return NumberPadFormat.values[rawNumPadFormat];
  } else {
    return NumberPadFormat.values[0];
  }
}

/// Returns the amount for [digits] typed with automatic decimals: the last
/// [decimals] digits go after the decimal point, and leading zeros drop.
String autoDecimalAmount(String digits, int decimals) {
  digits = digits.replaceFirst(RegExp(r'^0+'), "");
  if (digits == "") return "";
  if (decimals <= 0) return digits;
  digits = digits.padLeft(decimals + 1, "0");
  int point = digits.length - decimals;
  return digits.substring(0, point) + "." + digits.substring(point);
}

/// Returns the digits [amount] stands for under automatic decimals, with
/// exactly [decimals] digits after the point, so "12.5" with 2 decimals gives
/// "1250".
String autoDecimalDigits(String amount, int decimals) {
  String unsigned = amount.replaceAll("-", "");
  if (unsigned == "") return "";
  List<String> parts = unsigned.split(".");
  if (decimals <= 0) return parts[0];
  String fraction = parts.length > 1 ? parts[1] : "";
  return parts[0] + fraction.padRight(decimals, "0").substring(0, decimals);
}

class SelectAmount extends StatefulWidget {
  SelectAmount({
    Key? key,
    required this.setSelectedAmount,
    this.amountPassed = "", //the string of calculations
    this.amountIsSuggested = false,
    this.onSuggestionChanged,
    this.next,
    this.popWithAmount = false,
    this.nextLabel,
    this.secondLabel,
    this.secondIcon,
    this.onSecond,
    this.currencyKey,
    this.walletPkForCurrency,
    this.onlyShowCurrencyIcon = false,
    this.allowZero = false,
    this.padding = EdgeInsetsDirectional.zero,
    this.enableWalletPicker = false,
    this.setSelectedWalletPk,
    this.selectedWalletPk,
    this.extraWidgetAboveNumbers,
    this.showEnteredNumber = true,
    this.convertToMoney = true,
    this.allDecimals = false,
    this.hideWalletPickerIfOneCurrency = false,
    this.hideNextButton = false,
    this.decimals,
    this.amountTappableBuilder,
    this.showCalculation = true,
    this.enableCalculator = true,
    this.onClear,
    this.hideCurrency = false,
    this.originalCurrency,
    this.onCurrencySelected,
    this.accountAmountText,
    this.canBeHidden = true,
    this.severalAccounts,
    this.nextLabelNow,
  }) : super(key: key);
  final Function(double, String) setSelectedAmount;
  final String amountPassed;
  // Whether amountPassed is a suggestion of the app, which the first digit replaces. A digit goes behind an amount
  // that the user typed or saved.
  final bool amountIsSuggested;
  // Runs once the user changes the suggestion. Another account or its currency leaves the amount a suggestion.
  final VoidCallback? onSuggestionChanged;
  final VoidCallback? next;
  final bool popWithAmount;
  final String? nextLabel;
  // A second button before the one of `next`, shown when `onSecond` is given.
  final String? secondLabel;
  final IconData? secondIcon;
  final VoidCallback? onSecond;
  final String? currencyKey;
  final String? walletPkForCurrency;
  final bool onlyShowCurrencyIcon;
  final bool allowZero;
  final EdgeInsetsDirectional padding;
  final bool enableWalletPicker;
  final Function(String)? setSelectedWalletPk;
  final String? selectedWalletPk;
  final Widget? extraWidgetAboveNumbers;
  final bool showEnteredNumber;
  final bool convertToMoney;
  final bool allDecimals;
  final bool hideWalletPickerIfOneCurrency;
  final bool hideNextButton;
  final int? decimals;
  final Widget Function(void Function() onLongPress, String amountConverted)?
      amountTappableBuilder;
  final bool showCalculation;
  final bool enableCalculator;
  // Shows a "clear" button next to the next button while an amount is typed.
  // It sets the amount to 0, then runs this callback.
  final VoidCallback? onClear;
  // Shows the amount without a currency symbol or code.
  final bool hideCurrency;
  // The currency of the amount when it isn't the account's.
  final String? originalCurrency;
  // Puts a button with the currency at the end of the amount's row, in place of the one that converts the amount. It
  // gets null for the account's own currency.
  final void Function(String? currency)? onCurrencySelected;
  // Returns the line below the amount: what the account pays for an amount in another currency.
  final String? Function()? accountAmountText;
  // Offers several accounts in the picker of the accounts.
  final SeveralAccounts? severalAccounts;
  // Replaces nextLabel while it returns a text, such as after another choice of accounts.
  final String? Function()? nextLabelNow;
  // Whether amountPassed is an amount that private mode can hide. The pad then asks for the screen lock first.
  final bool canBeHidden;

  @override
  _SelectAmountState createState() => _SelectAmountState();
}

class _SelectAmountState extends State<SelectAmount> {
  String amount = "";
  // Whether the amount is still the suggestion that the pad opened with.
  late bool suggested = widget.amountIsSuggested;

  void endSuggestion() {
    if (!suggested) return;
    suggested = false;
    widget.onSuggestionChanged?.call();
  }

  FocusNode _focusNode = FocusNode();
  late FocusAttachment _focusAttachment;
  // The account whose currency and decimals the amount has. Some pads name only the account whose amount they show.
  late String? selectedWalletPk =
      widget.selectedWalletPk ?? widget.walletPkForCurrency;
  late String? originalCurrency = widget.originalCurrency;

  TransactionWallet? getSelectedWallet({required bool listen}) {
    return Provider.of<AllWallets>(context, listen: listen)
        .indexedByPk[selectedWalletPk];
  }

  int getDecimals({required bool listen}) {
    if (originalCurrency != null) return 2;
    return widget.decimals ??
        getSelectedWallet(listen: listen)?.decimals ??
        Provider.of<AllWallets>(context, listen: false)
            .indexedByPk[appStateSettings["selectedWalletPk"]]
            ?.decimals ??
        2;
  }

  bool isControlPressed = false;

  // Whether the pad waits for the screen lock, because private mode hides the amount that it opened with.
  bool locked = false;

  String? _amountCurrency({required bool listen}) =>
      widget.currencyKey ??
      originalCurrency ??
      getSelectedWallet(listen: listen)?.currency;

  Future<void> _unlock(double amount) async {
    bool unlocked =
        await unlockAmount(context, amount, currency: _amountCurrency(listen: false));
    if (!mounted) return;
    if (unlocked) {
      setState(() => locked = false);
    } else {
      popRoute(context);
    }
  }

  // Hands over an amount that the user typed. The page below shows it from then on.
  void _setAmount(double amount, String calculation) {
    if (widget.canBeHidden && widget.convertToMoney)
      AmountUnlock.of(context)?.addTyped(amount);
    widget.setSelectedAmount(amount, calculation);
  }

  @override
  void initState() {
    // print(widget.allWallets);
    super.initState();
    double? passed = double.tryParse(widget.amountPassed);
    if (widget.canBeHidden &&
        widget.convertToMoney &&
        passed != null &&
        needsUnlock(context, passed, currency: _amountCurrency(listen: false))) {
      locked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _unlock(passed));
    }
    try {
      amount = widget.allDecimals
          ? double.parse(widget.amountPassed).toString()
          : double.parse(widget.amountPassed)
              .toStringAsFixed(getDecimals(listen: false));
    } catch (e) {
      print(e.toString());
    }
    amount = removeTrailingZeroes(amount);
    if (amount == "0") {
      amount = "";
    }
    if (widget.allDecimals) _openedDecimals = countDecimalDigits(amount);
    // if (amount.endsWith(".0")) {
    //   amount = widget.amountPassed.replaceAll(".0", "");
    // }
    _focusAttachment = _focusNode.attach(context, onKeyEvent: (node, event) {
      bool keyIsPressed = event.runtimeType == KeyDownEvent ||
          event.runtimeType == KeyRepeatEvent;
      if (event.logicalKey.keyLabel.toLowerCase().contains("control")) {
        if (keyIsPressed) {
          isControlPressed = true;
        } else {
          isControlPressed = false;
        }
      }
      if (keyIsPressed && event.logicalKey.keyLabel == "Go Back" ||
          event.logicalKey == LogicalKeyboardKey.escape) {
        popRoute(context);
      } else if (locked) {
        return KeyEventResult.handled;
      } else if (isControlPressed &&
          keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.keyC) {
        copyToClipboard(amount);
      } else if (isControlPressed &&
          keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.keyV) {
        pasteFromClipboard();
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit0) {
        addToAmount("0");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit1) {
        addToAmount("1");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit2) {
        addToAmount("2");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit3) {
        addToAmount("3");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit4) {
        addToAmount("4");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit5) {
        addToAmount("5");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit6) {
        addToAmount("6");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit7) {
        addToAmount("7");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit8) {
        addToAmount("8");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit9) {
        addToAmount("9");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad0) {
        addToAmount("0");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad1) {
        addToAmount("1");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad2) {
        addToAmount("2");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad3) {
        addToAmount("3");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad4) {
        addToAmount("4");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad5) {
        addToAmount("5");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad6) {
        addToAmount("6");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad7) {
        addToAmount("7");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad8) {
        addToAmount("8");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad9) {
        addToAmount("9");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.asterisk) {
        addToAmount("×");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpadMultiply) {
        addToAmount("×");
      } else if (keyIsPressed && event.logicalKey == LogicalKeyboardKey.slash) {
        addToAmount("÷");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpadDivide) {
        addToAmount("÷");
      } else if (keyIsPressed && event.logicalKey == LogicalKeyboardKey.add) {
        addToAmount("+");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpadAdd) {
        addToAmount("+");
      } else if (keyIsPressed && event.logicalKey == LogicalKeyboardKey.minus) {
        addToAmount("-");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpadSubtract) {
        addToAmount("-");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.period) {
        addToAmount(".");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpadDecimal) {
        addToAmount(".");
      } else if (keyIsPressed && event.logicalKey == LogicalKeyboardKey.comma) {
        addToAmount(".");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.backspace) {
        removeToAmount();
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.delete) {
        removeToAmount();
      } else if (keyIsPressed && event.logicalKey == LogicalKeyboardKey.enter) {
        if (widget.next != null) {
          widget.next!();
        }
        if (widget.popWithAmount) {
          popRoute(
              context,
              (amount == ""
                  ? 0
                  : includesOperations(amount, false)
                      ? calculateResult(amount)
                      : double.tryParse(amount) ?? 0));
        }
      }
      return KeyEventResult.handled;
    });
    _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  // Returns whether automatic decimals place the point in the amount: the
  // setting is on and the amount holds no calculation.
  bool usesAutoDecimals() {
    return appStateSettings["autoDecimals"] == true &&
        !includesOperations(amount, false);
  }

  // Rebuilds the amount from its digits after [edit] changes them, keeping
  // its sign. Each digit shifts the point one place, so the point never needs
  // a key.
  void setAutoDecimalAmount(String Function(String digits) edit) {
    int decimals = getDecimals(listen: false);
    String sign = amount.startsWith("-") ? "-" : "";
    String digits = edit(autoDecimalDigits(amount, decimals));
    String next = autoDecimalAmount(digits, decimals);
    setState(() {
      amount = next == "" && sign == "-" ? "" : sign + next;
    });
    _setAmount(double.tryParse(amount) ?? 0, amount);
    bottomSheetControllerGlobal.reMeasure();
  }

  void addToAmount(String input, {bool hapticFeedback = true}) {
    if (appStateSettings["numberPadHapticFeedback"] == true && hapticFeedback) {
      if (includesOperations(input, false))
        HapticFeedback.mediumImpact();
      else
        HapticFeedback.selectionClick();
    }
    if (suggested && input != "") {
      endSuggestion();
      bool digit = RegExp(r'^[0-9]+$').hasMatch(input);
      // An operator goes on with the suggestion: "42 + 3".
      if (digit || (input == "." && !usesAutoDecimals())) {
        setState(() => amount = "");
      }
    }
    if (usesAutoDecimals()) {
      if (RegExp(r'^[0-9]+$').hasMatch(input)) {
        setAutoDecimalAmount((digits) => digits + input);
        return;
      }
      if (input == ".") return;
    }
    // bottomSheetControllerGlobal.snapToExtent(0);
    String amountClone = amount;
    if (input == "." &&
        !decimalCheck(operationsWithSpaces(amountClone + "."))) {
    } else if (amount.length == 0 && !includesOperations(input, false)) {
      if (input == "0") {
      } else if (input == ".") {
        setState(() {
          amount += "0" + input;
        });
      } else {
        setState(() {
          amount += input;
        });
      }
    } else if (amount.length != 0 &&
            (!includesOperations(amount.substring(amount.length - 1), true) &&
                includesOperations(input, true)) ||
        !includesOperations(input, true)) {
      setState(() {
        amount += input;
      });
    } else if (amount.length != 0 &&
        includesOperations(amount.substring(amount.length - 1), false) &&
        input == ".") {
      setState(() {
        amount += "0" + input;
      });
    } else if (amount.length != 0 &&
        amount.substring(amount.length - 1) == "." &&
        includesOperations(input, false)) {
      setState(() {
        amount = amount.substring(0, amount.length - 1) + input;
      });
    } else if (amount.length != 0 &&
        includesOperations(amount.substring(amount.length - 1), false) &&
        includesOperations(input, false)) {
      //replace last input operation with a new one
      setState(() {
        amount = amount.substring(0, amount.length - 1) + input;
      });
    } else if (amount.length <= 0 && input == "-") {
      setState(() {
        amount = "-";
      });
    }
    _setAmount(
        (amount == ""
            ? 0
            : includesOperations(amount, false)
                ? calculateResult(amount)
                : double.tryParse(amount) ?? 0),
        amount);
    bottomSheetControllerGlobal.reMeasure();
  }

  void removeToAmount() {
    endSuggestion();
    if (appStateSettings["numberPadHapticFeedback"] == true) {
      HapticFeedback.mediumImpact();
    }
    if (usesAutoDecimals() && amount.contains(RegExp(r'[0-9]'))) {
      setAutoDecimalAmount((digits) => digits.substring(0, digits.length - 1));
      return;
    }
    // bottomSheetControllerGlobal.snapToExtent(0);
    setState(() {
      if (amount.length > 0) {
        amount = amount.substring(0, amount.length - 1);
      }
    });
    _setAmount(
        (amount == ""
            ? 0
            : includesOperations(amount, false)
                ? calculateResult(amount)
                : double.tryParse(amount) ?? 0),
        amount);
    bottomSheetControllerGlobal.reMeasure();
  }

  void removeAll() {
    endSuggestion();
    setState(() {
      amount = "";
    });
    _setAmount(
        (amount == ""
            ? 0
            : includesOperations(amount, false)
                ? calculateResult(amount)
                : double.tryParse(amount) ?? 0),
        amount);
    bottomSheetControllerGlobal.reMeasure();
  }

  bool includesOperations(String input, bool includeDecimal) {
    if (onlyOneOperationAndIsNegativeSign(amount)) return false;
    List<String> operations = [
      "÷",
      "×",
      "-",
      "+",
      (includeDecimal ? "." : "+")
    ];
    for (String operation in operations) {
      if (input.contains(operation)) {
        // print(operation);
        return true;
      }
    }
    return false;
  }

  bool onlyOneOperationAndIsNegativeSign(String amount) {
    List<String> operations = [
      "÷",
      "×",
      "-",
      "+",
    ];

    if (amount.startsWith("-")) {
      int operationCount = operations.fold<int>(
        0,
        (count, operation) => count + amount.split(operation).length - 1,
      );

      if (operationCount == 1 && amount.contains("-")) {
        return true;
      }
    }

    return false;
  }

  bool decimalCheck(input) {
    var splitInputs = input.split(" ");
    for (var splitInput in splitInputs) {
      // print('.'.allMatches(splitInput));
      if ('.'.allMatches(splitInput).length > 1) {
        return false;
      }
    }
    return true;
  }

  String operationsWithSpaces(String input) {
    return input
        .replaceAll("÷", " ÷ ")
        .replaceAll("×", " × ")
        .replaceAll("-", " - ")
        .replaceAll("+", " + ");
  }

  double calculateResult(String input) {
    if (input == "") {
      return 0;
    }
    String changedInput = input;
    if (includesOperations(input.substring(input.length - 1), true)) {
      changedInput = input.substring(0, input.length - 1);
    }
    changedInput = changedInput.replaceAll("÷", "/");
    changedInput = changedInput.replaceAll("×", "*");
    double result = 0;
    try {
      ContextModel cm = ContextModel();
      Parser p = new Parser();
      Expression exp = p.parse(changedInput);
      result = exp.evaluate(EvaluationType.REAL, cm);
    } catch (e) {
      print("Error calculating result");
    }
    if (onlyOneOperationAndIsNegativeSign(amount) && result == 0) {
      return -0;
    }
    return result;
  }

  bool canChange() {
    if (suggested || includesOperations(amount, false)) {
      return true;
    } else if (appStateSettings["autoDecimals"] == true) {
      return amount.replaceAll(RegExp(r'[^0-9]'), "").length < 15;
    } else if (amount.contains(".") &&
        amount.split(".")[1].length >= getDecimals(listen: false)) {
      return false;
    }
    return true;
  }

  pasteFromClipboard() async {
    double? amount = await readAmountFromClipboard();
    if (amount != null) {
      endSuggestion();
      setState(() {
        this.amount = amount.toString();
      });
      _setAmount(amount, amount.toString());
      bottomSheetControllerGlobal.reMeasure();
    }
  }

  pasteFromClipboardIntoCalculation() async {
    double? amount = await readAmountFromClipboard();
    if (amount != null) {
      for (String number in removeTrailingZeroes(amount.toString()).split("")) {
        addToAmount(number, hapticFeedback: false);
      }
    }
  }

  bool doesNotContainOtherNumbers(String input) {
    return !RegExp(r'[1-9]').hasMatch(input);
  }

  bool startsWithTwoZeroes(String input) {
    return RegExp(r'^00').hasMatch(input);
  }

  // The choice of several accounts with a pad that follows it. Another main account can have another currency.
  SeveralAccounts? get severalAccounts => switch (widget.severalAccounts) {
        SeveralAccounts several => SeveralAccounts(
            isActive: several.isActive,
            onStart: several.onStart,
            onEnd: several.onEnd,
            mainPk: several.mainPk,
            getSelected: several.getSelected,
            getDescription: several.getDescription,
            onToggle: (account) {
              several.onToggle(account);
              TransactionWallet? main = Provider.of<AllWallets>(context, listen: false).indexedByPk[several.mainPk()];
              if (main != null && main.walletPk != selectedWalletPk) {
                showWallet(main);
              } else {
                setState(() {});
              }
            },
          ),
        null => null,
      };

  setSelectedWallet(TransactionWallet wallet) {
    if (widget.setSelectedWalletPk != null)
      widget.setSelectedWalletPk!(wallet.walletPk);
    showWallet(wallet);
  }

  void showWallet(TransactionWallet wallet) {
    setState(() {
      selectedWalletPk = wallet.walletPk;
      // An account in the currency of the payment pays that amount.
      if (originalCurrency == wallet.currency) originalCurrency = null;
      try {
        amount =
            double.parse(amount).toStringAsFixed(getDecimals(listen: false));
      } catch (e) {}
      amount = removeTrailingZeroes(amount);
      addToAmount("");
    });
  }

  // Opens the list of currencies for the amount.
  Future<void> selectCurrency() async {
    String? accountCurrency = getSelectedWallet(listen: false)?.currency;
    String? picked = await openSelectCurrencySheet(
      context,
      selected: originalCurrency ?? accountCurrency,
      accountCurrency: accountCurrency,
    );
    if (!mounted) return;
    // Opening the sheet takes the focus that the amount needs to read a physical keyboard.
    _focusNode.requestFocus();
    if (picked == null) return;
    String? original = picked == accountCurrency ? null : picked;
    if (original == originalCurrency) return;
    widget.onCurrencySelected!(original);
    setState(() => originalCurrency = original);
    // The sheet follows its content once the line of the account's amount has grown or shrunk.
    Future.delayed(const Duration(milliseconds: 550), () {
      if (mounted) bottomSheetControllerGlobal.reMeasure();
    });
  }

  convertAmountToSelectedCurrency() {
    TransactionWallet? walletBefore = getSelectedWallet(listen: false);
    // get the index of the primary wallet
    int index = 0;
    for (TransactionWallet wallet
        in Provider.of<AllWallets>(context, listen: false).list) {
      if (wallet.walletPk == appStateSettings["selectedWalletPk"]) {
        break;
      }
      index++;
    }

    if (widget.setSelectedWalletPk != null)
      widget.setSelectedWalletPk!(
          Provider.of<AllWallets>(context, listen: false).list[index].walletPk);
    setState(() {
      selectedWalletPk =
          Provider.of<AllWallets>(context, listen: false).list[index].walletPk;
      try {
        amount = (double.parse(amount) *
                (walletBefore == null
                    ? 1
                    : (amountRatioToPrimaryCurrencyGivenPk(
                        Provider.of<AllWallets>(context, listen: false),
                        walletBefore.walletPk))))
            .toStringAsFixed(getDecimals(listen: false));
      } catch (e) {}
      amount = removeTrailingZeroes(amount);
      addToAmount("");
    });
  }

  Widget amountWidgetBuilder(String amountConverted) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      // The currency button is lower than the amount, and stands in the middle of it.
      crossAxisAlignment: widget.onCurrencySelected != null
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.end,
      children: [
        Flexible(
          child: CustomContextMenu(
            buttonItems: [
              ContextMenuButtonItem(
                type: ContextMenuButtonType.copy,
                onPressed: () {
                  ContextMenuController.removeAny();
                  copyToClipboard(amountConverted);
                },
              ),
              ContextMenuButtonItem(
                type: ContextMenuButtonType.paste,
                onPressed: () {
                  ContextMenuController.removeAny();
                  pasteFromClipboard();
                },
              ),
            ],
            tappableBuilder: (onLongPress) =>
                widget.amountTappableBuilder
                    ?.call(onLongPress, amountConverted) ??
                Tappable(
                  color: Colors.transparent,
                  borderRadius: 10,
                  onTap: () {
                    return;
                  },
                  onLongPress: onLongPress,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(
                      end: 8.0,
                      bottom: 5,
                      start: 5,
                      top: 5,
                    ),
                    child: TextFont(
                      autoSizeText: true,
                      maxLines: 1,
                      minFontSize: 16,
                      text: amountConverted,
                      // text: amount,
                      textAlign: TextAlign.end,
                      fontSize: 35,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
          ),
        ),
        if (widget.onCurrencySelected != null)
          MediaQuery.withNoTextScaling(
            child: Padding(
              padding: const EdgeInsetsDirectional.symmetric(vertical: 3),
              child: Tappable(
                key: const ValueKey("amount-currency"),
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: 13,
                onTap: selectCurrency,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(
                      start: 12, end: 5, top: 11, bottom: 11),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextFont(
                        text: (originalCurrency ??
                                getSelectedWallet(listen: true)?.currency ??
                                "")
                            .toUpperCase(),
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                      Icon(
                        appStateSettings["outlinedIcons"]
                            ? Icons.arrow_drop_down_outlined
                            : Icons.arrow_drop_down_rounded,
                        size: 24,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        widget.onCurrencySelected != null ||
                widget.enableWalletPicker == false ||
                Provider.of<AllWallets>(context).activeWith(selectedWalletPk).length <= 1 ||
                (widget.hideWalletPickerIfOneCurrency &&
                    Provider.of<AllWallets>(context).allContainSameCurrency())
            ? SizedBox.shrink()
            : MediaQuery.withNoTextScaling(
                child: Padding(
                  padding: const EdgeInsetsDirectional.symmetric(vertical: 3.0),
                  child: AnimatedExpanded(
                    axis: Axis.horizontal,
                    expand: (getSelectedWallet(listen: true)?.walletPk ==
                                appStateSettings["selectedWalletPk"] ||
                            ((Provider.of<AllWallets>(context)
                                    .indexedByPk[getSelectedWallet(listen: true)
                                        ?.walletPk]
                                    ?.currency) ==
                                Provider.of<AllWallets>(context)
                                    .indexedByPk[
                                        appStateSettings["selectedWalletPk"]]
                                    ?.currency)) ==
                        false,
                    child: Tappable(
                      key: ValueKey(getSelectedWallet(listen: true)?.walletPk),
                      color: Theme.of(context).colorScheme.secondaryContainer,
                      borderRadius: 13,
                      onTap: () => convertAmountToSelectedCurrency(),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                            horizontal: 8, vertical: 7),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.currency_exchange_rounded,
                              size: 16,
                            ),
                            SizedBox(height: 2),
                            TextFont(
                              text: Provider.of<AllWallets>(context)
                                      .indexedByPk[
                                          appStateSettings["selectedWalletPk"]]
                                      ?.currency
                                      .toString()
                                      .toUpperCase() ??
                                  "",
                              fontSize: 11,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
      ],
    );
  }

  // The decimals of the amount that a pad with `allDecimals` opened with.
  int _openedDecimals = 0;

  // The decimals of the amount's currency: the account's setting, or two for another currency. An amount that opened
  // with more decimals than its account has shows them all.
  int? get _shownDecimals {
    if (originalCurrency != null) return 2;
    int? decimals = getSelectedWallet(listen: false)?.decimals;
    return decimals == null ? null : max(decimals, _openedDecimals);
  }

  @override
  Widget build(BuildContext context) =>
      AbsorbPointer(absorbing: locked, child: _pad(context));

  Widget _pad(BuildContext context) {
    _focusAttachment.reparent();
    String? accountAmount = originalCurrency == null || locked
        ? null
        : widget.accountAmountText?.call();
    String amountConverted = amount;
    if (amountConverted == "") amountConverted = "0";
    amountConverted = widget.convertToMoney == false
        ? calculateResult(amountConverted)
            .toString()
            .replaceAll(".", getDecimalSeparator())
        : convertToMoney(
            forceAbsoluteZero: false,
            // The pad shows what the user types.
            locked
                ? Provider.of<AllWallets>(context)
                : Provider.of<AllWallets>(context).unhidden,
            calculateResult(amountConverted),
            currencyKey: _amountCurrency(listen: false),
            customSymbol: widget.hideCurrency ? "" : null,
            forceHideCurrencyName: widget.hideCurrency,
            allDecimals: true,
            forceAllDecimals: doesNotContainOtherNumbers(amount) &&
                startsWithTwoZeroes(amount) == false &&
                (_shownDecimals ?? 0) > 2,
            decimals: widget.decimals ??
                (_shownDecimals == 2 && includesOperations(amount, true)
                    ? 2
                    : min(
                        _shownDecimals ?? 1000,
                        includesOperations(amount, false)
                            ? countDecimalDigits(
                                calculateResult(amountConverted).toString())
                            : countDecimalDigits(amount),
                      )),
          );
    return Column(
      children: [
        Center(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.showEnteredNumber == true)
                Padding(
                  padding: widget.padding,
                  child: Builder(builder: (context) {
                    String calculationString = (includesOperations(
                                amount, false) &&
                            onlyOneOperationAndIsNegativeSign(amount) == false
                        ? operationsWithSpaces(amount)
                        : "");
                    Widget calculationWidget = calculationString == "" ||
                            widget.showCalculation == false
                        ? SizedBox.shrink()
                        : CustomContextMenu(
                            buttonItems: [
                              ContextMenuButtonItem(
                                type: ContextMenuButtonType.paste,
                                onPressed: () {
                                  ContextMenuController.removeAny();
                                  pasteFromClipboardIntoCalculation();
                                },
                              ),
                            ],
                            tappableBuilder: (onLongPress) => Tappable(
                              color: Colors.transparent,
                              borderRadius: 10,
                              onTap: () {
                                return;
                              },
                              onLongPress: onLongPress,
                              child: Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  end: 8.0,
                                  bottom: 5,
                                  start: 5,
                                  top: 5,
                                ),
                                child: TextFont(
                                  text: calculationString,
                                  textAlign: TextAlign.start,
                                  fontSize: 18,
                                  maxLines: 5,
                                ),
                              ),
                            ),
                          );
                    Widget amountWidget = amountWidgetBuilder(amountConverted);
                    return AnimatedSize(
                      curve: Curves.easeInOut,
                      clipBehavior: Clip.none,
                      duration: Duration(milliseconds: 500),
                      child: Directionality(
                        textDirection: ui.TextDirection.rtl,
                        child: Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                crossAxisAlignment: WrapCrossAlignment.start,
                                runAlignment: WrapAlignment.spaceBetween,
                                verticalDirection: VerticalDirection.up,
                                children: [
                                  Directionality(
                                      textDirection: ui.TextDirection.ltr,
                                      child: amountWidget),
                                  Directionality(
                                    textDirection: ui.TextDirection.ltr,
                                    child: calculationWidget,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ),
              AnimatedSizeSwitcher(
                child: accountAmount == null
                    ? SizedBox.shrink(key: ValueKey(1))
                    : Padding(
                        key: ValueKey(2),
                        // Ends where the currency button above it does.
                        padding: widget.padding
                            .add(const EdgeInsetsDirectional.only(bottom: 6)),
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: TextFont(
                            key: const ValueKey("amount-in-account"),
                            text: accountAmount,
                            textAlign: TextAlign.end,
                            fontSize: 16,
                            maxLines: 2,
                            textColor: getColor(context, "black")
                                .withValues(alpha: 0.7),
                          ),
                        ),
                      ),
              ),
              widget.enableWalletPicker == false ||
                      Provider.of<AllWallets>(context).activeWith(selectedWalletPk).length <= 1 ||
                      (widget.hideWalletPickerIfOneCurrency &&
                          Provider.of<AllWallets>(context)
                              .allContainSameCurrency())
                  ? SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsetsDirectional.only(top: 3),
                      child: AccountChips(
                        accounts: Provider.of<AllWallets>(context)
                            .activeWith(selectedWalletPk),
                        canEdit: true,
                        addButton: true,
                        several: severalAccounts,
                        getSelected: (TransactionWallet? wallet) {
                          return getSelectedWallet(listen: false)?.walletPk ==
                              wallet?.walletPk;
                        },
                        onSelected: (TransactionWallet? wallet) {
                          if (wallet == null) return;
                          setSelectedWallet(wallet);
                          bottomSheetControllerGlobal.reMeasure();
                        },
                        // Opening the picker takes the focus that the amount
                        // needs to read a physical keyboard.
                        onPickerClosed: _focusNode.requestFocus,
                      ),
                    ),
              SizedBox(height: 5),
              NumberPadAmount(
                extraWidgetAboveNumbers: widget.extraWidgetAboveNumbers,
                addToAmount: addToAmount,
                enableDecimal: true,
                removeToAmount: removeToAmount,
                removeAll: removeAll,
                padding: widget.padding,
                canChange: canChange,
                setState: () => setState(() {}),
                enableCalculator: widget.enableCalculator,
              ),
              SizedBox(height: 15),
              if (widget.hideNextButton == false)
                Padding(
                  padding: widget.padding,
                  child: Row(
                    children: [
                      AnimatedSizeSwitcher(
                        child: widget.onClear != null &&
                                amount != "" &&
                                amount != "0"
                            ? Padding(
                                key: ValueKey(1),
                                padding:
                                    const EdgeInsetsDirectional.only(end: 10),
                                child: Button(
                                  label: "clear".tr(),
                                  // The same size as in the button beside it.
                                  fullSizeLabel: true,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .tertiaryContainer,
                                  textColor: Theme.of(context)
                                      .colorScheme
                                      .onTertiaryContainer,
                                  onTap: () {
                                    removeAll();
                                    _setAmount(0, "");
                                    widget.onClear!();
                                  },
                                ),
                              )
                            : SizedBox.shrink(key: ValueKey(2)),
                      ),
                      if (widget.onSecond != null)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 10),
                          child: Button(
                            key: const ValueKey("amount-second"),
                            label: widget.secondLabel ?? "",
                            icon: widget.secondIcon,
                            // The same size as in the button beside it.
                            fullSizeLabel: true,
                            color: Theme.of(context)
                                .colorScheme
                                .secondaryContainer,
                            textColor: Theme.of(context)
                                .colorScheme
                                .onSecondaryContainer,
                            onTap: widget.onSecond!,
                          ),
                        ),
                      Expanded(
                        child: AnimatedSwitcher(
                    duration: Duration(milliseconds: 500),
                    child: widget.allowZero || (amount != "" && amount != "0")
                        ? Button(
                            key: Key("addSuccess"),
                            label: widget.nextLabelNow?.call() ?? widget.nextLabel ?? "",
                            width: MediaQuery.sizeOf(context).width,
                            onTap: () {
                              if (widget.allowZero && amount == "") {
                                _setAmount(0, "");
                              }
                              if (widget.next != null) {
                                widget.next!();
                              }
                              if (widget.popWithAmount) {
                                popRoute(
                                    context,
                                    (amount == ""
                                        ? 0
                                        : includesOperations(amount, false)
                                            ? calculateResult(amount)
                                            : double.tryParse(amount) ?? 0));
                              }
                            },
                          )
                        : Button(
                            key: Key("addNoSuccess"),
                            label: widget.nextLabelNow?.call() ?? widget.nextLabel ?? "",
                            width: MediaQuery.sizeOf(context).width,
                            onTap: () {},
                            color: Colors.grey,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
            ],
          ),
        ),
      ],
    );
  }
}

class NumberPadAmount extends StatelessWidget {
  const NumberPadAmount({
    required this.extraWidgetAboveNumbers,
    required this.addToAmount,
    required this.enableDecimal,
    required this.removeToAmount,
    required this.removeAll,
    required this.padding,
    required this.canChange,
    required this.setState,
    required this.enableCalculator,
    this.format,
    super.key,
  });
  final Widget? extraWidgetAboveNumbers;
  final Function(String input) addToAmount;
  final bool enableDecimal;
  final VoidCallback removeToAmount;
  final VoidCallback removeAll;
  final EdgeInsetsDirectional padding;
  final bool Function() canChange;
  final VoidCallback setState;
  final bool enableCalculator;
  final NumberPadFormat? format;

  @override
  Widget build(BuildContext context) {
    NumberPadFormat selectedFormat = format ?? getNumberPadFormat();
    Widget row123 = Row(
      textDirection: ui.TextDirection.ltr,
      children: [
        CalculatorButton(
          disabled: !canChange(),
          label: "1",
          editAmount: () {
            addToAmount("1");
          },
        ),
        CalculatorButton(
            disabled: !canChange(),
            label: "2",
            editAmount: () {
              addToAmount("2");
            }),
        CalculatorButton(
            disabled: !canChange(),
            label: "3",
            editAmount: () {
              addToAmount("3");
            }),
      ],
    );
    Widget row456 = Row(
      textDirection: ui.TextDirection.ltr,
      children: [
        CalculatorButton(
            disabled: !canChange(),
            label: "4",
            editAmount: () {
              addToAmount("4");
            }),
        CalculatorButton(
            disabled: !canChange(),
            label: "5",
            editAmount: () {
              addToAmount("5");
            }),
        CalculatorButton(
            disabled: !canChange(),
            label: "6",
            editAmount: () {
              addToAmount("6");
            }),
      ],
    );
    Widget row789 = Row(
      textDirection: ui.TextDirection.ltr,
      children: [
        CalculatorButton(
            disabled: !canChange(),
            label: "7",
            editAmount: () {
              addToAmount("7");
            }),
        CalculatorButton(
            disabled: !canChange(),
            label: "8",
            editAmount: () {
              addToAmount("8");
            }),
        CalculatorButton(
            disabled: !canChange(),
            label: "9",
            editAmount: () {
              addToAmount("9");
            }),
      ],
    );
    return Padding(
      padding: padding,
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadiusDirectional.circular(
              getPlatform() == PlatformOS.isIOS ? 10 : 20),
          child: GestureDetector(
            onLongPress: () async {
              HapticFeedback.heavyImpact();
              await openBottomSheet(
                context,
                NumberPadFormatSettingPopup(),
              );
              setState();
            },
            child: Container(
              constraints: BoxConstraints(maxWidth: 400),
              child: Column(
                children: [
                  if (extraWidgetAboveNumbers != null)
                    Container(
                      color: appStateSettings["materialYou"]
                          ? Theme.of(context).colorScheme.secondaryContainer
                          : Theme.of(context).brightness == Brightness.light
                              ? getColor(context, "lightDarkAccentHeavy")
                              : getColor(context, "lightDarkAccentHeavyLight"),
                      child: extraWidgetAboveNumbers!,
                    ),
                  Row(
                    textDirection: ui.TextDirection.ltr,
                    children: [
                      Flexible(
                        flex: 3,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (selectedFormat == NumberPadFormat.format123)
                              row123,
                            if (selectedFormat == NumberPadFormat.format123)
                              row456,
                            if (selectedFormat == NumberPadFormat.format123)
                              row789,
                            if (selectedFormat == NumberPadFormat.format789)
                              row789,
                            if (selectedFormat == NumberPadFormat.format789)
                              row456,
                            if (selectedFormat == NumberPadFormat.format789)
                              row123,
                            Row(
                              textDirection: ui.TextDirection.ltr,
                              children: [
                                CalculatorButton(
                                  disabled:
                                      enableDecimal == false || !canChange(),
                                  label: getDecimalSeparator(),
                                  editAmount: () {
                                    addToAmount(".");
                                  },
                                ),
                                CalculatorButton(
                                    disabled: !canChange(),
                                    label: "0",
                                    editAmount: () {
                                      addToAmount("0");
                                    }),
                                if (enableCalculator)
                                  if (appStateSettings["extraZerosButton"] !=
                                      null)
                                    CalculatorButton(
                                        disabled: !canChange(),
                                        label: appStateSettings[
                                            "extraZerosButton"],
                                        editAmount: () {
                                          addToAmount(appStateSettings[
                                              "extraZerosButton"]);
                                        }),
                                if (appStateSettings["extraZerosButton"] ==
                                        null ||
                                    enableCalculator == false)
                                  CalculatorButton(
                                    label: "<",
                                    editAmount: () {
                                      removeToAmount();
                                    },
                                    onLongPress: removeAll,
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (enableCalculator)
                        Flexible(
                          flex: 1,
                          child: Column(
                            mainAxisSize: MainAxisSize.max,
                            children: [
                              Row(
                                textDirection: ui.TextDirection.ltr,
                                children: [
                                  CalculatorButton(
                                    height:
                                        appStateSettings["extraZerosButton"] !=
                                                null
                                            ? 60 * 4 / 5
                                            : 60,
                                    label: "÷",
                                    editAmount: () {
                                      addToAmount("÷");
                                    },
                                  ),
                                ],
                              ),
                              Row(
                                textDirection: ui.TextDirection.ltr,
                                children: [
                                  CalculatorButton(
                                    height:
                                        appStateSettings["extraZerosButton"] !=
                                                null
                                            ? 60 * 4 / 5
                                            : 60,
                                    label: "×",
                                    editAmount: () {
                                      addToAmount("×");
                                    },
                                  ),
                                ],
                              ),
                              Row(
                                textDirection: ui.TextDirection.ltr,
                                children: [
                                  CalculatorButton(
                                    height:
                                        appStateSettings["extraZerosButton"] !=
                                                null
                                            ? 60 * 4 / 5
                                            : 60,
                                    label: "-",
                                    editAmount: () {
                                      addToAmount("-");
                                    },
                                  ),
                                ],
                              ),
                              Row(
                                textDirection: ui.TextDirection.ltr,
                                children: [
                                  CalculatorButton(
                                    height:
                                        appStateSettings["extraZerosButton"] !=
                                                null
                                            ? 60 * 4 / 5
                                            : 60,
                                    label: "+",
                                    editAmount: () {
                                      addToAmount("+");
                                    },
                                  ),
                                ],
                              ),
                              if (appStateSettings["extraZerosButton"] != null)
                                Row(
                                  textDirection: ui.TextDirection.ltr,
                                  children: [
                                    CalculatorButton(
                                      height: appStateSettings[
                                                  "extraZerosButton"] !=
                                              null
                                          ? 60 * 4 / 5
                                          : 60,
                                      label: "<",
                                      editAmount: () {
                                        removeToAmount();
                                      },
                                      onLongPress: removeAll,
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        )
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class CalculatorButton extends StatelessWidget {
  CalculatorButton({
    Key? key,
    required this.label,
    required this.editAmount,
    this.onLongPress = null,
    this.disabled = false,
    this.height = 60,
  }) : super(key: key);
  final String label;
  final VoidCallback editAmount;
  final VoidCallback? onLongPress;
  final bool disabled;
  final double? height;
  @override
  Widget build(BuildContext context) {
    Color buttonColor = appStateSettings["materialYou"]
        ? Theme.of(context).colorScheme.secondaryContainer
        : Theme.of(context).brightness == Brightness.light
            ? getColor(context, "lightDarkAccentHeavy")
            : getColor(context, "lightDarkAccentHeavyLight");
    return Expanded(
      child: Transform.scale(
        scale: 1.01,
        child: AnimatedContainer(
          duration: Duration(milliseconds: 200),
          color: disabled
              ? dynamicPastel(context, buttonColor,
                  amountDark: 0.15, amountLight: 0.3)
              : buttonColor,
          child: AnimatedOpacity(
            duration: Duration(milliseconds: 200),
            opacity: disabled ? 0.5 : 1,
            child: IgnorePointer(
              ignoring: disabled,
              child: Tappable(
                color: Colors.transparent,
                onLongPress: onLongPress,
                onTap: editAmount,
                child: Container(
                  height: height,
                  child: Center(
                    child: label == "<"
                        ? Icon(appStateSettings["outlinedIcons"]
                            ? Icons.backspace_outlined
                            : Icons.backspace_rounded)
                        : FullSizeLabel(
                            fontSize: 24,
                            child: TextFont(
                              fontSize: 24,
                              text: label,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SelectAmountValue extends StatefulWidget {
  SelectAmountValue({
    Key? key,
    required this.setSelectedAmount,
    this.amountPassed = "", //the string of calculations
    this.next,
    this.nextLabel,
    this.allowZero = false,
    this.enableDecimal = true,
    this.suffix = "",
    this.showEnteredNumber = true,
    this.extraWidgetAboveNumbers,
  }) : super(key: key);
  final Function(
    double amount,
    String stringAmount,
  ) setSelectedAmount;
  final String amountPassed;
  final VoidCallback? next;
  final String? nextLabel;
  final bool allowZero;
  final bool enableDecimal;
  final String suffix;
  final bool showEnteredNumber;
  final Widget? extraWidgetAboveNumbers;

  @override
  _SelectAmountValueState createState() => _SelectAmountValueState();
}

class _SelectAmountValueState extends State<SelectAmountValue> {
  String amount = "";

  FocusNode _focusNode = FocusNode();
  late FocusAttachment _focusAttachment;

  @override
  void initState() {
    super.initState();
    amount = widget.amountPassed;
    _focusAttachment = _focusNode.attach(context, onKeyEvent: (node, event) {
      bool keyIsPressed = event.runtimeType == KeyDownEvent ||
          event.runtimeType == KeyRepeatEvent;
      if (keyIsPressed && event.logicalKey.keyLabel == "Go Back" ||
          event.logicalKey == LogicalKeyboardKey.escape) {
        popRoute(context);
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit0) {
        addToAmount("0");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit1) {
        addToAmount("1");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit2) {
        addToAmount("2");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit3) {
        addToAmount("3");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit4) {
        addToAmount("4");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit5) {
        addToAmount("5");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit6) {
        addToAmount("6");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit7) {
        addToAmount("7");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit8) {
        addToAmount("8");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.digit9) {
        addToAmount("9");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad0) {
        addToAmount("0");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad1) {
        addToAmount("1");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad2) {
        addToAmount("2");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad3) {
        addToAmount("3");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad4) {
        addToAmount("4");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad5) {
        addToAmount("5");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad6) {
        addToAmount("6");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad7) {
        addToAmount("7");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad8) {
        addToAmount("8");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpad9) {
        addToAmount("9");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.period) {
        addToAmount(".");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.numpadDecimal) {
        addToAmount(".");
      } else if (keyIsPressed && event.logicalKey == LogicalKeyboardKey.comma) {
        addToAmount(".");
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.backspace) {
        removeToAmount();
      } else if (keyIsPressed &&
          event.logicalKey == LogicalKeyboardKey.delete) {
        removeToAmount();
      } else if (keyIsPressed && event.logicalKey == LogicalKeyboardKey.enter) {
        if (widget.next != null) {
          widget.next!();
        }
      }
      return KeyEventResult.handled;
    });
    _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void addToAmount(String input) {
    if (appStateSettings["numberPadHapticFeedback"] == true) {
      HapticFeedback.selectionClick();
    }

    if (input == "." && widget.enableDecimal == false) return;
    if (input == "." && amount.contains(".")) {
    } else {
      if (amount == "0" || amount == "") {
        if (input == ".") {
          setState(() {
            amount = "0" + input;
          });
        } else {
          setState(() {
            amount = input;
          });
        }
      } else {
        setState(() {
          amount += input;
        });
      }
    }
    widget.setSelectedAmount(double.tryParse(amount) ?? 0, amount);
  }

  void removeToAmount() {
    if (appStateSettings["numberPadHapticFeedback"] == true) {
      HapticFeedback.mediumImpact();
    }
    setState(() {
      if (amount.length > 0) {
        amount = amount.substring(0, amount.length - 1);
      }
    });
    widget.setSelectedAmount(double.tryParse(amount) ?? 0, amount);
  }

  void removeAll() {
    setState(() {
      amount = "";
    });
    widget.setSelectedAmount(double.tryParse(amount) ?? 0, amount);
  }

  @override
  Widget build(BuildContext context) {
    _focusAttachment.reparent();
    String amountConverted = amount.replaceAll(".", getDecimalSeparator());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (widget.showEnteredNumber == true)
          Padding(
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 8.0),
            child: AnimatedSwitcher(
              duration: Duration(milliseconds: 200),
              child: FractionallySizedBox(
                key: ValueKey(amount),
                widthFactor: 1,
                child: TextFont(
                  autoSizeText: true,
                  maxLines: 1,
                  minFontSize: 16,
                  text: amountConverted + widget.suffix,
                  textAlign: TextAlign.end,
                  fontSize: 35,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        Container(height: 10),
        NumberPadAmount(
          extraWidgetAboveNumbers: widget.extraWidgetAboveNumbers,
          addToAmount: addToAmount,
          enableDecimal: widget.enableDecimal,
          removeToAmount: removeToAmount,
          removeAll: removeAll,
          canChange: () => true,
          padding: EdgeInsetsDirectional.zero,
          setState: () => setState(() {}),
          enableCalculator: false,
        ),
        Container(height: 15),
        AnimatedSwitcher(
          duration: Duration(milliseconds: 500),
          child: amount != "" || widget.allowZero
              ? Button(
                  key: Key("addSuccess"),
                  label: widget.nextLabel ?? "",
                  width: MediaQuery.sizeOf(context).width,
                  onTap: () {
                    if (widget.next != null) {
                      widget.next!();
                    }
                  },
                )
              : Button(
                  key: Key("addNoSuccess"),
                  label: widget.nextLabel ?? "",
                  width: MediaQuery.sizeOf(context).width,
                  onTap: () {},
                  color: Colors.grey,
                ),
        )
      ],
    );
  }
}

String removeTrailingZeroes(String input) {
  if (!input.contains('.')) {
    return input;
  }
  int index = input.length - 1;
  while (input[index] == '0') {
    index--;
  }
  if (input[index] == '.') {
    index--;
  }
  return input.substring(0, index + 1);
}

int countNonTrailingZeroes(String input) {
  int decimalIndex = input.indexOf('.');

  if (decimalIndex == -1) {
    return 0;
  }

  int count = 0;
  for (int i = decimalIndex + 1; i < input.length; i++) {
    if (input[i] != '0') {
      count++;
    } else if (count > 0) {
      break;
    }
  }

  return count;
}
