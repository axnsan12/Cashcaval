import 'package:budget/colors.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Keeps the place of a part of a page that takes a moment to load.
///
/// While [child] is null, it is as high as the child was the last time on this device, also before a restart of the app.
/// What stands below then stays where it is when the child comes, and a tap doesn't land on something else. A part that
/// never showed takes no space, and neither does one that was last empty.
class RememberedSpace extends StatefulWidget {
  const RememberedSpace({required this.id, required this.child, this.margin = EdgeInsets.zero, super.key});

  /// Names the part among all of them on the device.
  final String id;

  /// Null while the part loads.
  final Widget? child;

  /// The free space around the shape that shows while the part loads.
  final EdgeInsetsGeometry margin;

  @override
  State<RememberedSpace> createState() => _RememberedSpaceState();
}

class _RememberedSpaceState extends State<RememberedSpace> {
  String get key => "spaceOf:" + widget.id;

  // The height holds for one width and one text size.
  String shape(BuildContext context) =>
      "${MediaQuery.sizeOf(context).width.round()}|${MediaQuery.textScalerOf(context).scale(100).round()}|";

  void remember(double height) {
    if (!mounted || widget.child == null) return;
    String value = shape(context) + height.toStringAsFixed(1);
    if (sharedPreferences.getString(key) != value) sharedPreferences.setString(key, value);
  }

  double remembered(BuildContext context) {
    String known = sharedPreferences.getString(key) ?? "";
    String shape = this.shape(context);
    return known.startsWith(shape) ? double.tryParse(known.substring(shape.length)) ?? 0 : 0;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.child case Widget child) return _HeightReader(onHeight: remember, child: child);
    double height = remembered(context);
    if (height <= 0) return const SizedBox.shrink();
    return Container(
      height: height,
      padding: widget.margin,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: getColor(context, "lightDarkAccentHeavyLight").withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(15),
        ),
      ),
    );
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
