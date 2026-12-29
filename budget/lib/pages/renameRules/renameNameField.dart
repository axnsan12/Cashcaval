import 'package:budget/pages/external/externalWidgets.dart';
import 'package:budget/struct/titleSuggestions.dart';
import 'package:budget/widgets/tappable.dart';
import 'package:budget/widgets/textInput.dart';
import 'package:flutter/material.dart';

// The name field of the rule editor (RR-05) and of "Rename merchant" (EA-23), with suggestions under it while it has
// focus (docs/features/merchant-rename-rules.md §4.3, "Name suggestions"). It looks like the title field of the
// add-transaction page, whose associated titles are one of its sources.
class RenameNameField extends StatefulWidget {
  const RenameNameField({
    required this.controller,
    required this.index,
    required this.labelText,
    this.merchantNames = const [],
    this.onChanged,
    this.onPicked,
    this.onSubmitted,
    this.onListChanged,
    this.onUnfocused,
    this.icon,
    this.autoFocus = false,
    this.padding = const EdgeInsetsDirectional.symmetric(horizontal: 18),
    this.limit = 6,
    super.key,
  });

  final TextEditingController controller;
  final TitleSuggestionIndex index;
  final String labelText;
  // The names the matching merchants show without a rule, suggested while the field is empty.
  final List<String> merchantNames;
  final VoidCallback? onChanged;
  // Called with the suggestion the user tapped, after the field is filled.
  final ValueChanged<TitleSuggestion>? onPicked;
  // Called when the keyboard's button is pressed.
  final VoidCallback? onSubmitted;
  // Called after a frame in which the number of suggestions changed, so that a sheet can take up its new height.
  final VoidCallback? onListChanged;
  // Called when the user leaves the field.
  final VoidCallback? onUnfocused;
  final IconData? icon;
  final bool autoFocus;
  final EdgeInsetsDirectional padding;
  final int limit;

  @override
  State<RenameNameField> createState() => _RenameNameFieldState();
}

class _RenameNameFieldState extends State<RenameNameField> {
  final FocusNode focus = FocusNode();
  final GlobalKey listKey = GlobalKey();
  // Set when a suggestion was picked. The list stays hidden until the text changes again.
  bool picked = false;
  // How many suggestions the last build showed.
  int shown = 0;
  String lastText = "";

  @override
  void initState() {
    super.initState();
    lastText = widget.controller.text;
    focus.addListener(refresh);
    widget.controller.addListener(onText);
  }

  @override
  void dispose() {
    focus.removeListener(refresh);
    widget.controller.removeListener(onText);
    focus.dispose();
    super.dispose();
  }

  void refresh() {
    if (!focus.hasFocus) widget.onUnfocused?.call();
    setState(() {});
  }

  void onText() {
    if (widget.controller.text != lastText) {
      lastText = widget.controller.text;
      picked = false;
    }
    setState(() {});
  }

  // Fills the field with a suggestion, keeps focus, and puts the cursor at the end.
  void pick(TitleSuggestion suggestion) {
    picked = true;
    lastText = suggestion.title;
    widget.controller.value = TextEditingValue(
      text: suggestion.title,
      selection: TextSelection.collapsed(offset: suggestion.title.length),
    );
    widget.onChanged?.call();
    widget.onPicked?.call(suggestion);
    focus.requestFocus();
  }

  // Scrolls the page after the list appears, so that its last row sits above the keyboard. A page
  // that does not resize for the keyboard leaves the rows under it otherwise.
  void showList() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      BuildContext? list = listKey.currentContext;
      if (list == null || !list.mounted) return;
      RenderObject? box = list.findRenderObject();
      ScrollableState? scrollable = Scrollable.maybeOf(list);
      if (box is! RenderBox || !box.attached || scrollable == null) return;
      MediaQueryData view = MediaQueryData.fromView(View.of(list));
      double keyboardTop = view.size.height - view.viewInsets.bottom;
      double bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
      double overlap = bottom + 8 - keyboardTop;
      if (overlap <= 0) return;
      ScrollPosition position = scrollable.position;
      position.animateTo(
        (position.pixels + overlap).clamp(position.minScrollExtent, position.maxScrollExtent),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      );
    });
  }

  IconData iconOf(TitleSuggestionSource source) => switch (source) {
    TitleSuggestionSource.merchant => externalIcon(
      Icons.auto_fix_high_outlined,
      Icons.auto_fix_high_rounded,
    ),
    TitleSuggestionSource.rule => externalIcon(
      Icons.drive_file_rename_outline_outlined,
      Icons.drive_file_rename_outline_rounded,
    ),
    TitleSuggestionSource.transaction => externalIcon(
      Icons.history_outlined,
      Icons.history_rounded,
    ),
    TitleSuggestionSource.associated => externalIcon(Icons.title_outlined, Icons.title_rounded),
  };

  Widget row(TitleSuggestion suggestion, int position) {
    TextStyle style = TextStyle(
      fontSize: 16,
      color: Theme.of(context).colorScheme.onSecondaryContainer,
    );
    int? at = suggestion.matchStart;
    String title = suggestion.title;
    List<InlineSpan> spans = at == null
        ? [TextSpan(text: title)]
        : [
            TextSpan(text: title.substring(0, at)),
            TextSpan(
              text: title.substring(at, at + suggestion.matchLength),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            TextSpan(text: title.substring(at + suggestion.matchLength)),
          ];
    return Tappable(
      key: ValueKey("rename-rule-name-suggestion-$position"),
      borderRadius: 0,
      color: Colors.transparent,
      onTap: () => pick(suggestion),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsetsDirectional.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: [
              Opacity(
                opacity: 0.65,
                child: Icon(
                  iconOf(suggestion.source),
                  size: 20,
                  color: Theme.of(context).colorScheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text.rich(
                  TextSpan(style: style, children: spans),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Returns how many rows the screen has room for: those that fit above the keyboard once the
  // field and the page's header are counted, at least 3 and at most `limit`. A page's scaffold
  // removes the keyboard from the media query of its body, so this reads the view itself.
  int rowsThatFit(BuildContext context) {
    MediaQueryData view = MediaQueryData.fromView(View.of(context));
    double room = view.size.height - view.viewInsets.bottom - 230;
    return (room / 56).floor().clamp(3, widget.limit);
  }

  @override
  Widget build(BuildContext context) {
    List<TitleSuggestion> found = focus.hasFocus && !picked
        ? widget.index.suggest(
            widget.controller.text,
            limit: rowsThatFit(context),
            merchantNames: widget.merchantNames,
          )
        : const [];
    if (found.length > shown) showList();
    if (found.length != shown && widget.onListChanged != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onListChanged!();
      });
    }
    shown = found.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextInput(
          labelText: widget.labelText,
          controller: widget.controller,
          focusNode: focus,
          icon: widget.icon,
          autoFocus: widget.autoFocus,
          padding: widget.padding,
          onEditingComplete: widget.onSubmitted,
          // Lets a tap on a suggestion keep the focus in the field.
          handleOnTapOutside: false,
          onChanged: (_) => widget.onChanged?.call(),
        ),
        if (found.isNotEmpty)
          Padding(
            key: listKey,
            padding: widget.padding.add(const EdgeInsetsDirectional.only(top: 4)),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(15),
              child: Container(
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: Column(children: [for (int i = 0; i < found.length; i++) row(found[i], i)]),
              ),
            ),
          ),
      ],
    );
  }
}
