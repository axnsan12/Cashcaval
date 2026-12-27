# Showcase

Makes the pictures and animations of the site, the guides and the store listings: an invented year of finances, a mock
bank app with statements and receipts, and scripts that drive Cashcaval on an Android emulator and film it.

Everything in here is invented. No real bank, shop, person, account number or amount goes in, and the names are puns
that shouldn't pass for a real brand. The bank is called Attract, the wallet Otherwise and the broker Trade Kingdom.

| File | What it does |
|---|---|
| `dataset.py` | The year of Robin Nickels, as JSON. All dates count back from one day, and the same day gives the same data |
| `documents.py` | Bank statements (CSV, XLSX, PDF) and photographed receipts that fit the data |
| `../budget/tool/showcase/seed_showcase.dart` | The databases: `showcase.sqlite`; `unlinked.sqlite`, which doesn't know the bank yet; `itemized.sqlite`, with a receipt and its items on the last day; `typed.sqlite`, whose last transactions differ a little from the bank's; and `review.sqlite`, which has this month's statement on top of that |
| `attract_app.py`, `attract-app/` | The mock bank app. It lists the payments and posts notifications on request |
| `device.py`, `film.py`, `record.py` | Driving the emulator, cutting the films, and the showcases themselves |
| `browser.py` | Draws the PDFs and the graphics with an installed Chrome or Edge |
| `graphics.py` | The feature graphic, and the picture of the web app beside a phone |
| `place.py` | Copies the results to `server/cashcaval-site/content/home/media/` and `fastlane/` |
| `brands/` | The logos |

## Making it all again

Do this for the build that a release is made from, because the screens change.

1. **The data.** Pick a day outside December 15 to January 1, when the app wears a hat on Home:

   ```
   showcase/seed.sh <folder> 2027-01-20
   python showcase/attract_app.py <folder>
   ```

2. **The app.** A profile build is smooth and lets adb replace the database. The define takes away its overlay:

   ```
   flutter build apk --profile --target-platform android-x64 --dart-define=HIDE_PERFORMANCE_OVERLAY=true
   ```

3. **The emulator.** Save the app's data first when somebody else needs it: the scripts replace the database and the
   settings. Install both APKs, and let the mock bank post notifications:

   ```
   adb install -r app-profile.apk
   adb install -r <folder>/attract.apk
   adb shell pm grant com.example.attract android.permission.POST_NOTIFICATIONS
   ```

4. **The films.** Everything on the emulator runs three times slower while the emulator's own recorder films it, and the
   cut speeds it up to 60 frames a second. The cut leaves out the frames that repeat the one before, because every frame
   costs the visitor's processor time. The script prints how long a picture stays while something moves: 17 ms is
   smooth. Record a film again when most of its pictures stay longer than 33 ms, or when it jumps, which means that the
   recorder missed an animation. Check first that the emulator answers quickly and that `adb shell uptime` shows a load
   below its number of cores. Restart it otherwise, and again after an hour of filming, because it gets slower with time.
   A name records only that showcase:

   ```
   uv run showcase/record.py <folder> <output> [names...]
   uv run showcase/graphics.py <output> <web picture>
   ```

   `ADB` names adb when it isn't on the path, and `ANDROID_SERIAL` the emulator.

5. **Look at every film and picture** before it goes anywhere. Then copy them to the site and the store listing:

   ```
   uv run showcase/place.py <output>
   ```

   `record.py <folder> <output> --forms` writes `<output>/forms/`: GIFs of the notification and scan films for forms that
   take no video, and `google-play-accessibility.mp4` for Google Play's accessibility declaration. That video goes from
   Home to the finished scan in one take, and it isn't on the site.

6. **Put the emulator back**: `python -c "import device; device.Device('.', '.').restore_screen()"` in this folder ends
   the demo status bar and resets the size, the navigation and the clock.

## Things to know

- The page that chooses the app for notifications lists what other apps have sent, and the file picker lists other
  files. Both are in the part of a showcase before its `yield`, which isn't filmed. Keep it that way. The video for Google
  Play does show the list of apps to scan. Hide the ones that don't belong in it before that film, and show them again
  after it: `adb shell pm disable-user --user 0 <package>` and `adb shell pm enable <package>`.
- Looking up a text on the screen pauses accessibility services. The steps of the scan therefore tap fixed places.
- The receipt scan sends a real request, with the AI key that is in the app on the emulator. A secure connection needs
  the right date, so record `receipts` on its own with a data set that ends today.
- That film also takes a photo. `record.py <folder> <output> --camera` writes `camera.mp4`, a hand-held view of the
  invented receipt, and the emulator plays it as its camera when it starts with `-camera-back videofile:<path>`. Open the
  camera app before the film and look: when it shows a house made of pixels, that is the front camera, so switch to the
  back one. A fresh app also asks for notifications first, and needs Receipt Scanning and a key.
- Record only when the status bar shows Wi-Fi. Just after a start it can show a satellite instead.
- A showcase that can't find a text stops and leaves `raw/<name>-problem.png`.
