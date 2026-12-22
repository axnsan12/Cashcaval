import 'package:flutter/foundation.dart' show Uint8List;

import 'package:budget/struct/external/scan/scanBridge.dart';
import 'package:flutter/material.dart';

// Icons already asked for, by package. A request runs once per app and the picture stays for the
// session, so scrolling a list back and forth loads nothing again.
final Map<String, Future<Uint8List?>> _icons = {};

// Forgets the icons asked for. Tests call it between cases.
void resetScanAppIcons() => _icons.clear();

Future<Uint8List?> scanAppIconOf(String package) => _icons.putIfAbsent(package, () => scanBridge.appIcon(package));

// An installed app's icon. A placeholder holds its place while Android draws the picture off the
// main thread, so a long list never waits for it.
class ScanAppIcon extends StatelessWidget {
  const ScanAppIcon({required this.package, this.size = 40, super.key});

  final String package;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: FutureBuilder<Uint8List?>(
        future: scanAppIconOf(package),
        builder: (context, snapshot) {
          Uint8List? bytes = snapshot.data;
          if (bytes == null) {
            return DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(size * 0.22),
              ),
              child: Icon(Icons.apps_rounded, size: size * 0.55, color: Theme.of(context).colorScheme.onSurfaceVariant),
            );
          }
          return Image.memory(
            bytes,
            width: size,
            height: size,
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
          );
        },
      ),
    );
  }
}
