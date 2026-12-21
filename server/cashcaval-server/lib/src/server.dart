import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'config.dart';
import 'google_auth.dart';
import 'http_util.dart';
import 'session_cookie.dart';

// Builds the API that nginx forwards /api/ to:
//   GET  /api/health              answers {"ok": true}; the container's health check reads it
//   POST /api/auth/google/code    exchanges a Google sign-in code (GoogleAuth)
//   POST /api/auth/google/token   renews the access token from the session cookie
//   POST /api/auth/google/signout deletes the session cookie
// Further services, such as shared transactions, add their routes under /api/ here.
Handler buildHandler(ServerConfig config, {required http.Client client, DateTime Function()? now}) {
  GoogleAuth googleAuth = GoogleAuth(config, client, SessionSealer(config.cookieKey), now: now);
  Router api = Router(notFoundHandler: (Request request) => jsonError(404, "not_found"))
    ..get('/api/health', (Request request) => Response.ok(
          json.encode({"ok": true}),
          headers: {...noStore, "content-type": "application/json; charset=utf-8"},
        ))
    ..mount(
      '/api/auth/google/',
      const Pipeline().addMiddleware(sameSiteOnly(config.origin)).addHandler(googleAuth.router.call),
    );
  return const Pipeline().addMiddleware(_logRequests()).addHandler(api.call);
}

// Logs each request's method, path, status and duration. It logs no query, header or body, so no
// code, token or cookie reaches the log.
Middleware _logRequests() => (Handler inner) => (Request request) async {
      Stopwatch watch = Stopwatch()..start();
      Response response = await inner(request);
      print("${DateTime.now().toUtc().toIso8601String()} ${request.method} "
          "/${request.url.path} ${response.statusCode} ${watch.elapsedMilliseconds}ms");
      return response;
    };
