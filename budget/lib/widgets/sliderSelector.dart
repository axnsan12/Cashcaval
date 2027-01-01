import 'package:budget/struct/accessibilityTreePace.dart';
import 'package:flutter/material.dart';

class SliderSelector extends StatefulWidget {
  const SliderSelector({
    super.key,
    required this.onChange,
    this.onFinished,
    required this.initialValue,
    this.divisions,
    required this.min,
    required this.max,
    this.displayFilter,
  });

  final Function(double) onChange;
  final Function(double)? onFinished;
  final double initialValue;
  final int? divisions;
  final double min;
  final double max;
  final String Function(double)? displayFilter;

  @override
  State<SliderSelector> createState() => _SliderSelectorState();
}

class _SliderSelectorState extends State<SliderSelector> {
  late double _currentSliderValue = widget.initialValue;
  @override
  Widget build(BuildContext context) {
    String label = widget.displayFilter != null
        ? widget.displayFilter!(_currentSliderValue)
        : _currentSliderValue.toStringAsFixed(2);
    // On Android, accessibleNavigation is also true for other accessibility services, such as the app scan. Elsewhere,
    // screenReaderMayBeOn is always true.
    bool screenReader =
        screenReaderMayBeOn && MediaQuery.accessibleNavigationOf(context);
    return Slider(
      min: widget.min,
      max: widget.max,
      value: _currentSliderValue,
      divisions: widget.divisions,
      // A screen reader reads the bubble's label as well as the value, so it gets no bubble.
      label: screenReader ? null : label,
      // Without this, the value is the position of the slider: 50% for a text size of 105%.
      semanticFormatterCallback: widget.displayFilter,
      onChanged: (double value) {
        widget.onChange(value);
        setState(() {
          _currentSliderValue = value;
        });
      },
      onChangeEnd: (double value) {
        if (widget.onFinished != null) {
          widget.onFinished!(value);
        }
      },
    );
  }
}
