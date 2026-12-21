// The Google access token of the web build. Google Identity Services gives a browser a token for about
// an hour and no refresh token. On cashcaval.cvjd.me, Cashcaval's server holds a refresh token for the
// browser instead, in a cookie the page cannot read, and renews the token without the user
// (webGoogleTokenStore_web.dart). Without the server, a new token needs the user. Cashcaval keeps the
// token in the browser's local storage until it expires, so a reload within the hour signs in
// silently, and keeps the account (its email is the sign-in hint for the next token). Any script on
// the page can read local storage; the token only reaches Cashcaval's own Drive files and expires within
// the hour.
export 'webGoogleTokenStore_stub.dart'
    if (dart.library.js_interop) 'webGoogleTokenStore_web.dart';

// The signed-in account, stored with the token so that a reload shows it before any request.
class WebGoogleProfile {
  const WebGoogleProfile({required this.email, this.name, this.photoUrl});
  final String email;
  final String? name;
  final String? photoUrl;
}

class WebGoogleToken {
  WebGoogleToken({
    required this.accessToken,
    required this.expiresAt,
    required this.scopes,
  });

  final String accessToken;
  final DateTime expiresAt;
  // The scopes the user granted.
  final List<String> scopes;

  // Whether the token grants every scope in wanted and stays valid for at least two more minutes.
  bool covers(List<String> wanted) =>
      wanted.every(scopes.contains) &&
      DateTime.now().isBefore(expiresAt.subtract(Duration(minutes: 2)));
}

// A sign-in through Cashcaval's server: the token, and whether the server now holds a session that
// renews it.
class WebGoogleSignIn {
  WebGoogleSignIn(this.token, {required this.session});

  final WebGoogleToken token;
  final bool session;
}
