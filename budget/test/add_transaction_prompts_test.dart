import 'package:budget/struct/addTransactionPrompts.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> settingsWith(List<String> enabled, {List? order}) => {
      "addTransactionOrder": order ?? defaultAddTransactionOrder,
      for (PromptInfo prompt in transactionPrompts)
        prompt.key: enabled.contains(prompt.key),
    };

void main() {
  test('fixOrderList drops unknown keys and inserts missing ones', () {
    expect(
      fixOrderList(["x", promptTitle, promptTitle, promptAmount],
          [promptTitle, promptCategory, promptAmount, promptNote]),
      [promptTitle, promptCategory, promptAmount, promptNote],
    );
    expect(fixOrderList([], [promptTitle, promptAmount]),
        [promptTitle, promptAmount]);
  });

  test('Cashew defaults run title, category, then amount', () {
    Map<String, dynamic> settings =
        settingsWith([promptTitle, promptCategory, promptAmount]);
    expect(enabledPrompts(settings), [promptTitle, promptCategory, promptAmount]);
    expect(disabledPrompts(settings).first, promptDate);
  });

  test('an enabled step joins the end of the sequence', () {
    Map<String, dynamic> settings =
        settingsWith([promptTitle, promptCategory, promptAmount]);
    List<String> order = orderAfterToggle(settings, promptDate, true);
    settings["addTransactionOrder"] = order;
    settings[promptDate] = true;
    expect(enabledPrompts(settings),
        [promptTitle, promptCategory, promptAmount, promptDate]);
  });

  test('moving an enabled step keeps disabled steps in place', () {
    Map<String, dynamic> settings =
        settingsWith([promptTitle, promptCategory, promptAmount]);
    List<String> order = orderAfterMove(settings, 2, 0);
    settings["addTransactionOrder"] = order;
    expect(enabledPrompts(settings), [promptAmount, promptTitle, promptCategory]);
    expect(order.length, defaultAddTransactionOrder.length);
    expect(order.indexOf(promptDate), 0);
  });

  test('promptsToRun skips account with one account and date when given', () {
    Map<String, dynamic> settings = settingsWith(
        [promptTitle, promptAccount, promptDate, promptTime]);
    expect(promptsToRun(settings, walletCount: 1, dateGiven: true),
        [promptTitle]);
    expect(promptsToRun(settings, walletCount: 3).toSet(),
        {promptTitle, promptAccount, promptDate, promptTime});
  });

  test('the last step saves or finishes', () {
    expect(nextStepLabelKey(null, saveAtEnd: true), "add-transaction");
    expect(nextStepLabelKey(null, saveAtEnd: false), "done");
    expect(nextStepLabelKey(promptCategory, saveAtEnd: true), "select-category");
  });
}
