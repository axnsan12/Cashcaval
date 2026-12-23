import 'package:web/web.dart' as web;

// Reloads the page at the app's base address. The current address may hold an app link, such as
// `/addTransaction`, which a plain reload would run again.
void reloadWebPage() {
  web.window.history.replaceState(null, '', web.document.baseURI);
  web.window.location.reload();
}
