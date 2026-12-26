import 'package:flutter/widgets.dart';

/// Runs [action] once the page of [context] has finished opening, or at once when it isn't opening. A page
/// starts its slow loading with it, so that the work doesn't stop the opening animation halfway.
///
/// Call it when the widget is built, such as from a post-frame callback. The action doesn't run for a page
/// that closes while it is still opening.
void whenPageOpened(BuildContext context, VoidCallback action) {
  Animation<double>? opening = ModalRoute.of(context)?.animation;
  if (opening == null || opening.isCompleted) return action();
  late AnimationStatusListener listener;
  listener = (AnimationStatus status) {
    if (status == AnimationStatus.forward || status == AnimationStatus.reverse) return;
    opening.removeStatusListener(listener);
    if (status == AnimationStatus.completed && context.mounted) action();
  };
  opening.addStatusListener(listener);
}
