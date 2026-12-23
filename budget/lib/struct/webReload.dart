// Reloads the web app's page. Other platforms have no page.
export 'webReload_stub.dart'
    if (dart.library.js_interop) 'webReload_web.dart';
