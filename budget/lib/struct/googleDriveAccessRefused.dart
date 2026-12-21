// Thrown when the user leaves a Drive scope unticked on Google's consent screen. Google lets the
// user untick each scope Cashcaval asks for beyond the basic profile, such as access to Cashcaval's own
// folder in Google Drive.
class GoogleDriveAccessRefused implements Exception {
  const GoogleDriveAccessRefused();

  @override
  String toString() => "Google Drive access was not granted";
}
