import 'package:budget/colors.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("The system accent wins when the device has one", () {
    expect(resolvedAccentColor(stored: "0xff112233", system: "0xff445566"),
        "0xff445566");
  });

  test("A device without a system accent keeps the stored color", () {
    expect(resolvedAccentColor(stored: "0xff112233", system: null),
        "0xff112233");
  });

  test("With neither, the default accent applies", () {
    expect(resolvedAccentColor(stored: null, system: null),
        toHexString(defaultAccentColor));
  });
}
