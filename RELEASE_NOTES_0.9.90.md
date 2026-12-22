> **Requires:** iOS 15.0 or later (Shortcuts actions: iOS 16). iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query when the signature has an App Group, and hotd0g otherwise; iOS 15 to 18 and iOS 27.3 beta 2+ use hotd0g.
> **hotd0g needs:** no special entitlement, but the signature must have an application-identifier (needed at least on iOS 16 and 17): with TrollStore or TrollStore Lite, install **WQFiles-trollstore.tipa**, not WQFiles.ipa. On iOS 18 and iOS 27 it needs a FileProvider carrier. See [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).


# Worse Query Files 0.9.90

A pie chart shows what takes up the space in a folder. Importing a folder can merge into the one that's already there. You can search inside text files, use a more compact list, and open WebP pictures and animated GIFs. On iOS 27.2 and later, Library/Caches and Library/Preferences open again.

## New

- **Disk Usage (#133):** a pie chart of what takes up the space, in the ••• menu of every folder and of lists like App Data.
  - Tap a slice or a row to go deeper. Small items are grouped as **Other**.
  - A progress bar shows which folder is being measured. Percentages appear when it's done.
  - Touch and hold a row and choose **Show in Folder** to delete, move or share the item.
- **Merge folders on import (#132):** when a folder with the same name is already there, **Import Folder** now asks. Before, it always imported a second folder, like "Documents 2".
  - **Merge and Replace** adds the new files and replaces those with the same name. Files that are only on the device stay.
  - Replaced files are backed up first, together in one backup.
  - The import is checked before anything changes. If a file fails later, everything is put back as it was.
  - A SQLite database is replaced as a whole, so rows from the old one can't end up in the new one.
  - Close the app that uses the files first.
- **Search in text files (#126):** tap the magnifying glass in the text viewer. On iOS 16 and later it uses the iOS find bar, with previous and next.
- **Compact List (#127):** a third folder view in the ••• menu, with one line per item and the size on the right, so about twice as many fit on the screen. Sorted by date, it shows the date instead.
- **Swipe right to rename (#127)** in folders.

## Improved

- **Pictures (#129):** WebP, TIFF, BMP, ICO and every other picture format iOS can read now open directly as a picture. Many of them opened in the hex viewer before.
- **Animated pictures (#129):** GIF, WebP and PNG animations play instead of showing only the first frame.
- **Wi-Fi Sharing uploads:**
  - The page checks before sending whether the file fits and may be uploaded, so a large upload isn't refused only at the end.
  - When an upload fails, the page shows the real reason.
  - If you leave WQ Files during an upload, it gets the extra time iOS allows to finish. For large files, keep WQ Files on screen.
- **Apps list:** the background shows through the rows, as in folders.
- **App Store Icons:** the text in Settings explains better why some app icons are missing.

## Fixed

- **iOS 27.2 and later with hotd0g (#101):** folders in /var/mobile/Library that iOS stopped opening on their own, such as Caches and Preferences, open again. A few files there stay read-only, for example com.apple.springboard.plist.
- **Switching between List and Icons (#128)** no longer leaves both views on top of each other.

## Translations

- Everything new is translated in every language.

## Credit

h6646163 asked for the disk usage chart ([#133](https://github.com/kolbicz/WQFiles/issues/133)). whatthesigmafeinfin asked to replace files on import ([#132](https://github.com/kolbicz/WQFiles/issues/132)). heinekenpsx asked for search in text files ([#126](https://github.com/kolbicz/WQFiles/issues/126)). yakknn asked for a view closer to Filza ([#127](https://github.com/kolbicz/WQFiles/issues/127)). Bionicblood reported the WebP and GIF problems ([#129](https://github.com/kolbicz/WQFiles/issues/129)) and the overlapping views ([#128](https://github.com/kolbicz/WQFiles/issues/128)).

Sandbox escapes: worse_query by forcequit ([@forcequitOS](https://x.com/forcequitOS)) and hotd0g by lost ([@lost_fnm](https://x.com/lost_fnm)), both GPL-3.0-or-later.
