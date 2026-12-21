import 'dart:math';

import 'package:budget/struct/settings.dart';
import 'package:budget/struct/styleSettings.dart';
import 'package:flutter/material.dart';

/// Clips its child to a band whose top and bottom edges follow the same sine
/// wave, so a filled bar reads as a wavy ribbon.
class WavyBandClipper extends CustomClipper<Path> {
  const WavyBandClipper({this.wavelength = 24});
  final double wavelength;

  @override
  Path getClip(Size size) {
    double amplitude = size.height * 0.16;
    double offset = amplitude * 1.2;
    Path path = Path();
    double y(double x) => offset + amplitude * sin(2 * pi * x / wavelength);
    path.moveTo(0, y(0));
    for (double x = 0; x <= size.width; x += 1) {
      path.lineTo(x, y(x));
    }
    path.lineTo(size.width, y(size.width) + size.height - offset * 2);
    for (double x = size.width; x >= 0; x -= 1) {
      path.lineTo(x, y(x) + size.height - offset * 2);
    }
    path.close();
    return path;
  }

  @override
  bool shouldReclip(WavyBandClipper oldClipper) =>
      oldClipper.wavelength != wavelength;
}

/// Draws the filled part of a progress bar in the Progress Bar Style: as is
/// when Simple, clipped to a wavy band when Wavy.
class ProgressStyleClip extends StatelessWidget {
  const ProgressStyleClip({required this.child, this.style, super.key});
  final Widget child;
  final ProgressBarStyle? style;

  @override
  Widget build(BuildContext context) {
    if ((style ?? progressBarStyleOf(appStateSettings)) ==
        ProgressBarStyle.simple) {
      return child;
    }
    return ClipPath(clipper: WavyBandClipper(), child: child);
  }
}
