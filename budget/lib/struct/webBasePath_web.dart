import 'package:web/web.dart' as web;

// Returns the path of the page's base URL, which `flutter build web --base-href` sets.
String webBasePath() {
  String path = Uri.parse(web.document.baseURI).path;
  return path.isEmpty ? "/" : path;
}
