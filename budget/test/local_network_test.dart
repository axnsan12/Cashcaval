import 'dart:io';

import 'package:budget/struct/storage/localNetwork.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// The permission for a server in the local network (docs/features/storage.md §6). Hosts are invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late bool allowed;
  late bool answer;
  late int questions;
  late Map<String, String> addresses;
  late int explanations;
  Future<bool> explain() async {
    explanations++;
    return true;
  }

  setUp(() {
    allowed = false;
    answer = true;
    questions = explanations = 0;
    addresses = {"nas.home": "192.168.1.20", "cloud.example.org": "203.0.113.7"};
    lookUpHost = (host) async =>
        [InternetAddress.tryParse(host) ?? InternetAddress(addresses[host] ?? (throw const SocketException("no host")))];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      localNetworkChannel,
      (call) async {
        if (call.method == "isAllowed") return allowed;
        questions++;
        return allowed = answer;
      },
    );
  });

  tearDown(() {
    lookUpHost = InternetAddress.lookup;
    debugDefaultTargetPlatformOverride = null;
  });

  test('only addresses of local networks need the permission', () {
    for (String local in [
      "10.0.2.2", "172.16.0.1", "172.31.255.1", "192.168.1.20", "169.254.3.4", "100.64.0.1", "fe80::1", "fd12::1", //
    ]) {
      expect(isLocalNetworkAddress(InternetAddress(local)), isTrue, reason: local);
    }
    for (String other in ["172.32.0.1", "192.169.0.1", "100.128.0.1", "203.0.113.7", "127.0.0.1", "2001:db8::1"]) {
      expect(isLocalNetworkAddress(InternetAddress(other)), isFalse, reason: other);
    }
  });

  test('a server at home asks for it once, and only when the user connects', () async {
    expect(await mayReachHost("nas.home"), isFalse);
    expect(questions, 0);
    expect(await mayReachHost("nas.home", explain: explain), isTrue);
    expect(await mayReachHost("nas.home", explain: explain), isTrue);
    expect(await mayReachHost("nas.home"), isTrue);
    expect((explanations, questions), (1, 1));
  });

  test('a user who refuses it can still use a server on the internet', () async {
    answer = false;
    expect(await mayReachHost("192.168.1.20", explain: explain), isFalse);
    expect(await mayReachHost("cloud.example.org", explain: explain), isTrue);
    // The connection tells about a host that no one knows.
    expect(await mayReachHost("nowhere.invalid", explain: explain), isTrue);
    expect(questions, 1);
  });

  test('Android asks nothing when the user stops at the explanation', () async {
    expect(await mayReachHost("nas.home", explain: () async => false), isFalse);
    expect(questions, 0);
  });

  test('other systems have no such permission', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(await mayReachHost("nas.home", explain: explain), isTrue);
    expect(questions, 0);
  });
}
