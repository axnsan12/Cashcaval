import 'dart:convert';

import 'package:budget/struct/sharedFiles/sharedFile.dart';
import 'package:budget/struct/sharedFiles/sharedFilesBridge.dart';
import 'package:flutter/foundation.dart';

// Android's side of shared files, without the copies in the cache.
class FakeSharedFiles extends SharedFilesBridge {
  // Shares whose files are copied, and those that Android still copies.
  List<Share> ready = [];
  int copying = 0;
  VoidCallback? _onShared;

  @override
  void listen(VoidCallback onShared) => _onShared = onShared;

  @override
  Future<bool> waiting() async => ready.isNotEmpty || copying > 0;

  @override
  Future<List<Share>> take() async {
    List<Share> taken = ready;
    ready = [];
    return taken;
  }

  void share(Share share) {
    ready.add(share);
    _onShared?.call();
  }
}

Share shareOf(String name) => Share(
  files: [SharedFile(name: name, bytes: Uint8List.fromList(utf8.encode("a;b")))],
);
