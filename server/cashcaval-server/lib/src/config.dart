import 'dart:convert';

// The server's settings, read from the environment. docs/google-cloud-setup.md §6 lists the
// variables and where their values come from.
class ServerConfig {
  ServerConfig({
    required this.googleClientId,
    required this.googleClientSecret,
    required this.cookieKey,
    required this.origin,
    this.port = 8081,
    Uri? googleTokenEndpoint,
    Uri? googleTokenInfoEndpoint,
  })  : googleTokenEndpoint =
            googleTokenEndpoint ?? Uri.parse("https://oauth2.googleapis.com/token"),
        googleTokenInfoEndpoint =
            googleTokenInfoEndpoint ?? Uri.parse("https://oauth2.googleapis.com/tokeninfo");

  // The ID of the app's web OAuth client.
  final String googleClientId;
  final String googleClientSecret;
  // 32 bytes that encrypt the session cookie.
  final List<int> cookieKey;
  // The site's origin, such as https://cashcaval.cvjd.me. Requests must come from it, and Google's
  // popup code flow names it as the redirect URI.
  final String origin;
  final int port;
  final Uri googleTokenEndpoint;
  final Uri googleTokenInfoEndpoint;

  // Reads the settings. Throws a ConfigError that names every missing or malformed variable.
  static ServerConfig fromEnvironment(Map<String, String> env) {
    List<String> problems = [];
    String require(String name) {
      String value = (env[name] ?? "").trim();
      if (value.isEmpty) problems.add("$name is not set");
      return value;
    }

    String clientId = require("CASHCAVAL_GOOGLE_CLIENT_ID");
    String clientSecret = require("CASHCAVAL_GOOGLE_CLIENT_SECRET");
    String keyText = require("CASHCAVAL_COOKIE_KEY");
    List<int> key = [];
    if (keyText.isNotEmpty) {
      try {
        key = base64.decode(keyText);
      } on FormatException {
        problems.add("CASHCAVAL_COOKIE_KEY is not base64");
      }
      if (key.isNotEmpty && key.length != 32) {
        problems.add("CASHCAVAL_COOKIE_KEY must decode to 32 bytes, not ${key.length}");
      }
    }
    String origin = (env["CASHCAVAL_ORIGIN"] ?? "https://cashcaval.cvjd.me").trim();
    Uri? originUri = Uri.tryParse(origin);
    if (originUri == null ||
        !originUri.hasScheme ||
        originUri.host.isEmpty ||
        (originUri.path.isNotEmpty && originUri.path != "/")) {
      problems.add("CASHCAVAL_ORIGIN must be a scheme and host, such as https://cashcaval.cvjd.me");
    }
    int? port = int.tryParse(env["PORT"] ?? "8081");
    if (port == null) problems.add("PORT is not a number");

    if (problems.isNotEmpty) throw ConfigError(problems);
    return ServerConfig(
      googleClientId: clientId,
      googleClientSecret: clientSecret,
      cookieKey: key,
      origin: origin.endsWith("/") ? origin.substring(0, origin.length - 1) : origin,
      port: port!,
    );
  }
}

class ConfigError implements Exception {
  ConfigError(this.problems);
  final List<String> problems;

  @override
  String toString() => "The server's environment is incomplete: ${problems.join("; ")}.";
}
