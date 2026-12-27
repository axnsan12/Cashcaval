import 'package:budget/colors.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/files/knownFiles.dart';
import 'package:flutter/material.dart';

String addInvisibleSpace(String original, String newString) {
  if (newString.length >= original.length) {
    return original;
  }

  // Replace characters in newString with zero-width spaces
  String modifiedString = newString;

  for (int i = newString.length; i < original.length; i++) {
    modifiedString += '\u200b'; // Zero-width space
  }
  return modifiedString;
}

const int _longestLabel = 40;

class LinkHighlighter extends TextEditingController {
  // The spans of the text that name a selected tag or person. They show in the accent colour.
  List<TextRange> _accents = const [];

  // Sets the accent spans, and redraws the text when they changed.
  void setAccents(List<TextRange> ranges) {
    if (ranges.length == _accents.length) {
      bool same = true;
      for (int i = 0; i < ranges.length; i++) {
        if (ranges[i] != _accents[i]) same = false;
      }
      if (same) return;
    }
    _accents = ranges;
    notifyListeners();
  }

  LinkHighlighter({String? initialText}) {
    this.text = withSpaceAfterLastLink(initialText ?? '');
    knownFiles.addListener(notifyListeners);
  }

  @override
  void dispose() {
    knownFiles.removeListener(notifyListeners);
    super.dispose();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    List<InlineSpan> children = [];
    int position = 0;
    for (TextRange accent in _accents) {
      if (accent.start < position || accent.end > text.length) continue;
      _addLinkSpans(
        context,
        text.substring(position, accent.start),
        style,
        children,
      );
      children.add(
        TextSpan(
          text: text.substring(accent.start, accent.end),
          style: (style ?? const TextStyle()).copyWith(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      position = accent.end;
    }
    _addLinkSpans(context, text.substring(position), style, children);
    return TextSpan(style: style, children: children);
  }

  void _addLinkSpans(
    BuildContext context,
    String text,
    TextStyle? style,
    List<InlineSpan> children,
  ) {
    text.splitMapJoin(
      noteLinkPattern,
      onMatch: (Match match) {
        String label = knownFiles.labelOf(match[0] ?? "") ?? getDomainNameFromURL(match[0] ?? "");
        // The label has to be shorter than the link.
        if (label.length > _longestLabel) label = label.substring(0, _longestLabel).trimRight() + "…";
        children.add(
          TextSpan(
            text: addInvisibleSpace(match[0] ?? "", " " + label + " "),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onPrimary,
              backgroundColor: dynamicPastel(
                context,
                Theme.of(context).colorScheme.primary.withOpacity(0.5),
                inverse: true,
                amountDark: 0.1,
                amountLight: 0.25,
              ),
            ),
          ),
        );
        return match[0] ?? "";
      },
      onNonMatch: (String text) {
        children.add(TextSpan(text: text, style: style));
        return text;
      },
    );
  }
}
