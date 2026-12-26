// gzip in the background: in an isolate on a device, and by the browser on the web.
export 'gzip_io.dart' if (dart.library.js_interop) 'gzip_web.dart';
