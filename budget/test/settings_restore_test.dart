import 'package:budget/struct/settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a restored backup keeps this device\'s sign-in state and secrets', () {
    Map<String, dynamic> device = {
      "hasSignedIn": false,
      "currentUserEmail": "",
      "apiKey": "device-key",
      "theme": "light",
    };
    Map<String, dynamic> backup = {
      "hasSignedIn": true,
      "currentUserEmail": "other@example.com",
      "apiKey": "backup-key",
      "theme": "dark",
      "backupSync": true,
    };
    Map<String, dynamic> restored = settingsAfterRestore(device, backup);
    expect(restored["hasSignedIn"], false);
    expect(restored["currentUserEmail"], "");
    expect(restored["apiKey"], "device-key");
    expect(restored["theme"], "dark");
    expect(restored["backupSync"], true);
  });

  test('a device without a secret gets none from the backup', () {
    Map<String, dynamic> restored = settingsAfterRestore(
        {"hasSignedIn": true}, {"apiKey": "backup-key", "hasSignedIn": false});
    expect(restored.containsKey("apiKey"), isFalse);
    expect(restored["hasSignedIn"], true);
  });
}
