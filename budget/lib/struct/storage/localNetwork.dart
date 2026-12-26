import 'dart:io' show InternetAddress, InternetAddressType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Access to servers in the local network, such as a NAS at home. From Android 17 on, an app needs a permission for it,
// and a connection without the permission gets no answer. LocalNetworkAccess.kt asks for it.

const MethodChannel localNetworkChannel = MethodChannel("me.cvjd.cashcaval/local_network");

// Returns the addresses of a host. Tests replace it.
Future<List<InternetAddress>> Function(String host) lookUpHost = InternetAddress.lookup;

// Whether an address belongs to a local network, by the ranges that no one can reach over the internet.
bool isLocalNetworkAddress(InternetAddress address) {
  List<int> bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] < 32) ||
        (bytes[0] == 192 && bytes[1] == 168) ||
        (bytes[0] == 169 && bytes[1] == 254) ||
        (bytes[0] == 100 && bytes[1] >= 64 && bytes[1] < 128);
  }
  // Link-local addresses, fe80::/10, and unique local ones, fc00::/7.
  return (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80) || bytes[0] & 0xfe == 0xfc;
}

Future<bool> _isLocalHost(String host) async {
  try {
    return (await lookUpHost(host)).any(isLocalNetworkAddress);
  } catch (e) {
    // The connection itself then says that there is no such host.
    return false;
  }
}

// Whether Android lets the app reach the host. With `explain`, asks the user for the permission when that takes one.
// `explain` runs before Android's question, which doesn't say what the app wants, and returns whether to go on.
Future<bool> mayReachHost(String host, {Future<bool> Function()? explain}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
  try {
    if (await localNetworkChannel.invokeMethod<bool>("isAllowed") != false) return true;
    if (!await _isLocalHost(host)) return true;
    if (explain == null || !await explain()) return false;
    return await localNetworkChannel.invokeMethod<bool>("request") == true;
  } on MissingPluginException {
    return true;
  }
}
