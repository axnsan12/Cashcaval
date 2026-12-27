import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';

// Google sign-in as Android's plugin reports it. The consent screen grants only the scopes in
// `ticked` and still answers with a token. A request without a prompt gets a token only when every
// scope it names was granted. `authentications` counts the calls that can show an account sheet, and
// `tokenRequests` every authorization request.
class FakeGoogleSignIn extends GoogleSignInPlatform {
  Set<String> ticked = {};
  Set<String> granted = {};
  int prompts = 0;
  int authentications = 0;
  int tokenRequests = 0;
  int clearedTokens = 0;
  String? lastEmail;
  int _token = 0;
  // Makes a request fail with an error, as Google does for an account that it does not know and for a
  // passing failure alike.
  bool failWithError = false;
  // The account the user picks in the account chooser, or null when the user cancels it.
  String? picked = "tester@example.com";

  void reset({required Set<String> ticked}) {
    this.ticked = ticked;
    granted = {};
    prompts = 0;
    authentications = 0;
    tokenRequests = 0;
    clearedTokens = 0;
    _token = 0;
    lastEmail = null;
    failWithError = false;
    picked = "tester@example.com";
  }

  @override
  Future<void> clearAuthorizationToken(
      ClearAuthorizationTokenParams params) async {
    clearedTokens++;
    if (params.accessToken == token) replaceToken();
  }

  // The access token that every request gets. A new one takes its place when it runs out, or when Google has refused it.
  String get token => _token == 0 ? "token" : "token$_token";
  void replaceToken() => _token++;

  @override
  Future<void> init(InitParameters params) async {}

  @override
  Future<AuthenticationResults?>? attemptLightweightAuthentication(
      AttemptLightweightAuthenticationParameters params) async {
    authentications++;
    return null;
  }

  @override
  bool supportsAuthenticate() => true;

  @override
  Future<AuthenticationResults> authenticate(
      AuthenticateParameters params) async {
    authentications++;
    String? email = picked;
    if (email == null) {
      throw const GoogleSignInException(
          code: GoogleSignInExceptionCode.canceled);
    }
    return AuthenticationResults(
      user: GoogleSignInUserData(
          email: email,
          id: email,
          displayName: email == "tester@example.com" ? "Tester" : "Other"),
      authenticationTokens: const AuthenticationTokenData(idToken: null),
    );
  }

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
      ClientAuthorizationTokensForScopesParameters params) async {
    List<String> scopes = params.request.scopes;
    tokenRequests++;
    lastEmail = params.request.email;
    if (failWithError) {
      throw const GoogleSignInException(
          code: GoogleSignInExceptionCode.unknownError,
          description: "Cannot find a matching credential.");
    }
    if (!granted.containsAll(scopes)) {
      if (!params.request.promptIfUnauthorized) return null;
      prompts++;
      granted.addAll(scopes.where(ticked.contains));
    }
    return ClientAuthorizationTokenData(accessToken: token);
  }

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(
          ServerAuthorizationTokensForScopesParameters params) async =>
      null;

  @override
  Future<void> signOut(SignOutParams params) async {}

  @override
  Future<void> disconnect(DisconnectParams params) async {}
}
