import 'package:budget/struct/webGoogleToken.dart';

WebGoogleToken? storedWebGoogleToken() => null;

WebGoogleProfile? storedWebGoogleProfile() => null;

bool storedWebGoogleSession() => false;

void storeWebGoogleToken(WebGoogleToken token,
    {WebGoogleProfile? profile, bool? session}) {}

void clearWebGoogleToken({bool keepAccount = false}) {}

Future<WebGoogleToken> requestWebGoogleToken(String clientId, List<String> scopes,
        {String? loginHint}) =>
    throw UnsupportedError("Google tokens are requested this way on web only");

Future<bool> webGoogleServerAvailable() async => false;

Future<WebGoogleSignIn> signInWebGoogleThroughServer(
        String clientId, List<String> scopes,
        {String? loginHint}) =>
    throw UnsupportedError("Google sign-in goes through Cashcaval's server on web only");

Future<WebGoogleToken?> renewWebGoogleTokenThroughServer() async => null;

Future<void> signOutWebGoogleOnServer() async {}

Future<void> revokeWebGoogleGrant(String accessToken) async {}

DateTime? webGoogleSessionDeclinedAt() => null;

void markWebGoogleSessionDeclined() {}
