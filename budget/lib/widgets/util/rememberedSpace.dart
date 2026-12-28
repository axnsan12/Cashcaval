import 'dart:async';

import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Keeps the place of a part of a page that takes a moment to load.
///
/// Until the part has loaded, it is as high as it was the last time on this device, also before a restart of the app.
/// What stands below then stays where it is when the part comes, and a tap doesn't land on something else. A part that
/// never showed takes no space, and neither does one that was last empty.
class RememberedSpace extends StatefulWidget {
  /// For a part that knows when it has loaded: [child] is null until then.
  const RememberedSpace({required this.id, required this.child, this.margin = EdgeInsets.zero, super.key})
      : untilFilled = false;

  /// For a part that says nothing while it loads: [child] is empty until then, or a box without its content.
  const RememberedSpace.untilFilled({
    required this.id,
    required Widget this.child,
    this.margin = EdgeInsets.zero,
    super.key,
  }) : untilFilled = true;

  /// Names the part among all of them on the device.
  final String id;

  final Widget? child;

  final bool untilFilled;

  /// The free space around the shape that shows while the part loads. Null draws no shape.
  final EdgeInsetsGeometry? margin;

  @override
  State<RememberedSpace> createState() => _RememberedSpaceState();
}

class _RememberedSpaceState extends State<RememberedSpace> {
  // A box without its content, such as the one of a graph, is lower than this.
  static const double _filledHeight = 48;
  // How long a part that stays empty keeps its place. It may have nothing to show any more.
  static const Duration _patience = Duration(seconds: 2);
  // How long a part that has come, but is lower than the last time, keeps the rest. Some measure their content first.
  static const Duration _patienceOnceFilled = Duration(milliseconds: 300);

  String get key => "spaceOf:" + widget.id;

  // The height that a part of the second kind keeps until it is filled, null once it is.
  double? held;
  double shown = 0;
  bool looked = false;
  Timer? patience;

  void releaseAfter(Duration time) {
    patience?.cancel();
    patience = Timer(time, () {
      setState(() => held = null);
      remember(shown);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.untilFilled || looked) return;
    looked = true;
    double height = remembered(context);
    if (height <= 0) return;
    held = height;
    releaseAfter(_patience);
  }

  @override
  void dispose() {
    patience?.cancel();
    super.dispose();
  }

  // The height holds for one width and one text size.
  String shape(BuildContext context) =>
      "${MediaQuery.sizeOf(context).width.round()}|${MediaQuery.textScalerOf(context).scale(100).round()}|";

  void remember(double height) {
    if (!mounted || widget.child == null) return;
    if (held case double held) {
      bool whole = height >= held - 0.5;
      if (!whole && height >= _filledHeight && shown < _filledHeight) releaseAfter(_patienceOnceFilled);
      if (whole) patience?.cancel();
      setState(() {
        shown = height;
        if (whole) this.held = null;
      });
      if (!whole) return;
    }
    String value = shape(context) + height.toStringAsFixed(1);
    if (sharedPreferences.getString(key) != value) sharedPreferences.setString(key, value);
  }

  double remembered(BuildContext context) {
    String known = sharedPreferences.getString(key) ?? "";
    String shape = this.shape(context);
    return known.startsWith(shape) ? double.tryParse(known.substring(shape.length)) ?? 0 : 0;
  }

  Widget _shape(BuildContext context) => Padding(
        padding: widget.margin!,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: getColor(context, "lightDarkAccentHeavyLight").withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(15),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (widget.untilFilled) {
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: held ?? 0),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            SizedBox(
              width: double.infinity,
              child: _HeightReader(onHeight: remember, child: widget.child),
            ),
            if (held != null && shown == 0 && widget.margin != null) Positioned.fill(child: _shape(context)),
          ],
        ),
      );
    }
    if (widget.child case Widget child) return _HeightReader(onHeight: remember, child: child);
    double height = remembered(context);
    if (height <= 0) return const SizedBox.shrink();
    return SizedBox(height: height, child: widget.margin == null ? null : _shape(context));
  }
}

/// Tells the height of its child after each frame that changes it.
class _HeightReader extends SingleChildRenderObjectWidget {
  const _HeightReader({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHeightReader(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderHeightReader renderObject) =>
      renderObject.onHeight = onHeight;
}

class _RenderHeightReader extends RenderProxyBox {
  _RenderHeightReader(this.onHeight);

  ValueChanged<double> onHeight;
  double? _told;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == _told) return;
    _told = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(_told!));
  }
}
