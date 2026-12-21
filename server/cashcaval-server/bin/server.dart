import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:cashcaval_server/cashcaval_server.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

// Starts Cashcaval's server. With --health it asks the running server for /api/health instead and exits
// 0 when it answers, which the container's health check uses.
Future<void> main(List<String> args) async {
  if (args.contains("--health")) exit(await _checkHealth());

  ServerConfig config;
  try {
    config = ServerConfig.fromEnvironment(Platform.environment);
  } on ConfigError catch (e) {
    stderr.writeln(e);
    exit(2);
  }

  http.Client client = http.Client();
  HttpServer server = await shelf_io.serve(
    buildHandler(config, client: client),
    InternetAddress.anyIPv4,
    config.port,
  );
  print("cashcaval-server answers on port ${server.port} for ${config.origin}");

  // Docker stops the container with SIGTERM.
  await Future.any([
    ProcessSignal.sigint.watch().first,
    if (!Platform.isWindows) ProcessSignal.sigterm.watch().first,
  ]);
  await server.close();
  client.close();
}

Future<int> _checkHealth() async {
  int port = int.tryParse(Platform.environment["PORT"] ?? "") ?? 8081;
  HttpClient client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
  try {
    HttpClientRequest request = await client.get("127.0.0.1", port, "/api/health");
    HttpClientResponse response = await request.close().timeout(const Duration(seconds: 3));
    await response.drain<void>();
    return response.statusCode == 200 ? 0 : 1;
  } catch (e) {
    return 1;
  } finally {
    client.close(force: true);
  }
}
