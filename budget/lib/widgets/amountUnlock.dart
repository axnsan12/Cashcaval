import 'package:budget/database/tables.dart';
import 'package:budget/struct/initializeBiometrics.dart';
import 'package:budget/struct/privateMode.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Shows the hidden amounts of one page after the screen lock (docs/features/private-mode.md PM-5, §3.6).

/// Rebuilds everything below `context`, also widgets that no provider reaches.
void rebuildBelow(BuildContext context) {
  void rebuild(Element element) {
    element.markNeedsBuild();
    element.visitChildren(rebuild);
  }

  context.visitChildElements(rebuild);
}

/// Rebuilds all open pages when private mode changes.
class RebuildOnPrivateMode extends StatefulWidget {
  const RebuildOnPrivateMode({required this.child, super.key});
  final Widget child;

  @override
  State<RebuildOnPrivateMode> createState() => _RebuildOnPrivateModeState();
}

class _RebuildOnPrivateModeState extends State<RebuildOnPrivateMode> {
  void _rebuild() => rebuildBelow(context);

  @override
  void initState() {
    super.initState();
    privateMode.addListener(_rebuild);
  }

  @override
  void dispose() {
    privateMode.removeListener(_rebuild);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// What a page shows although private mode hides it. The sheets over a page share this with it.
class AmountUnlock extends ChangeNotifier {
  bool _all = false;
  final Set<double> _typed = {};

  /// Whether the user has confirmed the screen lock for this page.
  bool get all => _all;

  void unlock() {
    if (_all) return;
    _all = true;
    notifyListeners();
  }

  /// Shows an amount that the user typed on this page. Its sign doesn't matter.
  void addTyped(double amount) => _typed.add(amount.abs());

  bool isTyped(double amount) => _typed.contains(amount.abs());

  /// Returns the unlock of the page or sheet of `context`, or null when it has none, such as a page of the navigation bar.
  static AmountUnlock? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_AmountUnlockScope>()?.unlock;
}

class _AmountUnlockScope extends InheritedWidget {
  const _AmountUnlockScope({required this.unlock, required super.child});
  final AmountUnlock unlock;

  @override
  bool updateShouldNotify(_AmountUnlockScope oldWidget) => unlock != oldWidget.unlock;
}

/// Goes around each page and each sheet that opens. Its amounts are hidden until `AmountUnlock.unlock`, and shown from
/// then until the page closes.
class AmountUnlockScope extends StatefulWidget {
  const AmountUnlockScope({required this.child, this.shared, super.key});

  /// The unlock of the page below a sheet. A page has its own.
  final AmountUnlock? shared;
  final Widget child;

  @override
  State<AmountUnlockScope> createState() => _AmountUnlockScopeState();
}

class _AmountUnlockScopeState extends State<AmountUnlockScope> {
  late final AmountUnlock unlock = widget.shared ?? AmountUnlock();

  void _changed() {
    setState(() {});
    rebuildBelow(context);
  }

  @override
  void initState() {
    super.initState();
    unlock.addListener(_changed);
  }

  @override
  void dispose() {
    unlock.removeListener(_changed);
    if (widget.shared == null) unlock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    AllWallets? wallets = _walletsOf(context);
    return _AmountUnlockScope(
      unlock: unlock,
      child: wallets == null
          ? widget.child
          : Provider<AllWallets>.value(
              value: unlock.all ? wallets.unhidden : wallets,
              child: widget.child,
            ),
    );
  }
}

// Null where no accounts are above, as in tests that build a single widget.
AllWallets? _walletsOf(BuildContext context) {
  try {
    return Provider.of<AllWallets>(context);
  } on ProviderNotFoundException {
    return null;
  }
}

/// Returns the accounts to format the amount of a field with. It shows when the user typed it on this page, and when the
/// field is empty, which stands for 0.
AllWallets walletsForField(BuildContext context, double? amount, {bool listen = true}) {
  AllWallets wallets = Provider.of<AllWallets>(context, listen: listen);
  return amount == null || amount == 0 || AmountUnlock.of(context)?.isTyped(amount) == true
      ? wallets.unhidden
      : wallets;
}

/// Returns whether the screen lock is needed before the user may change an amount: private mode hides it, and the user
/// has neither typed it on this page nor unlocked the page.
bool needsUnlock(BuildContext context, double amount, {String? currency}) =>
    hidesAmount(walletsForField(context, amount, listen: false), amount, currency: currency);

/// Asks for the screen lock when it is needed for an amount, and shows the amounts of the page from then on. Returns
/// false when the user didn't confirm it.
Future<bool> unlockAmount(BuildContext context, double amount, {String? currency}) async {
  if (!needsUnlock(context, amount, currency: currency)) return true;
  AmountUnlock? unlock = AmountUnlock.of(context);
  if (!await confirmScreenLock()) return false;
  unlock?.unlock();
  return true;
}
