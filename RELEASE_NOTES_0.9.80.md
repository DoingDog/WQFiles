> **Requires:** iOS 15.0 or later (Shortcuts actions: iOS 16). iOS 26 and iOS 27 up to 27.3 beta 1 use worse_query when the signature has an App Group, and hotd0g otherwise; iOS 15 to 18 and iOS 27.3 beta 2+ use hotd0g.
> **hotd0g needs:** no special entitlement, but the signature must have an application-identifier (needed at least on iOS 16 and 17): with TrollStore or TrollStore Lite, install **WQFiles-trollstore.tipa**, not WQFiles.ipa. On iOS 18 and iOS 27 it needs a FileProvider carrier. See [Signing: hotd0g](https://github.com/kolbicz/WQFiles#signing-hotd0g-ios-161718).


# Worse Query Files 0.9.80

Windows let you keep several folders open and switch between them. Thumbnails load more reliably. SQLite databases now keep their -wal when you copy, delete, import or restore them, so rows don't go missing. Counts read correctly in every language. This version also has many smaller fixes from a full code review.

## New

- **Windows (#121):** keep several places open at once, like windows in Filza or tabs in Safari.
  - **Opening:** touch and hold a folder, a container on Home, a Favorite or an app's container in Apps, and choose **Open in New Window**. Or tap **+** in the switcher to copy the window you're in, with all its tabs.
  - **Switching:** the **Windows** button, always at the top left, shows how many windows are open. Tap it on any tab to see a card for each window, with a preview of where you left it, then tap one to switch.
  - **Each window has its own tabs:** Home, Apps, Clean and Backups. A window remembers the tab you were on and what you opened in each one, so one window can be in Cache Cleaner while another is in an app's folder.
  - **Closing:** use **×** on a card, or **Close Other Windows** in the ••• menu. Closing the last window takes you back to Home.
  - **Limit:** up to 12 windows.
  - **Restore Windows:** turn it on in Settings to get every window back after a relaunch. If a folder is gone, its window opens at the nearest folder that's still there. When it's off, only the window in front comes back, if **Reopen Last Folder** is on. After the update, the folder **Reopen Last Folder** remembered opens in the first window.
  - **Language and text size:** places like App Data and App Backups are named in the language you use now, even in windows saved before you changed it. The window cards follow your text size.
  - **Unsaved changes:** a window with unsaved changes asks before it closes.
  - **Availability:** windows are in the new design only.
- **Favorites order (#123):** tap **Edit** in the Favorites list, or **Edit Order…** in the Favorites ••• menu on Home, and drag a Favorite to its place.
- **Plural forms:** item counts, selections, Delete, Move and Copy questions and app counts use the correct plural in 32 languages, following the language picked in WQ Files. English no longer says "1 keys".

## Improved

- **Thumbnails (#118):**
  - Pictures just below the first screen often stayed blank although their thumbnail was ready; they now appear as they scroll in.
  - A file that couldn't be read once is tried again instead of staying without a thumbnail.
  - A video whose frame can't be made gives up after 8 seconds.
- **Search:** Stop and the Search Limit take effect inside very large folders. A new search cancels the one under way, and results are sorted without freezing the screen.
- **SQLite viewer:**
  - Large tables and long text values open faster and use less memory. **Show Whole Value** reads a long value in full.
  - **Stop** and leaving the screen end a slow query, and a stopped page keeps the rows already shown.
- **Faster in large folders:** sorting, filters, thumbnails and App Store icon caches all do less work.
- **App Store requests:** they no longer wait forever and are cancelled when you change your search in the icon picker.

## Fixed

- **Minimal theme:** Favorites are rows like Containers and Tools, not orange pills.
- **SQLite databases and their -wal:** a database's newest rows can still be in its -wal file. These actions now keep them together:
  - **Copy and Duplicate** copy the rows still in the -wal, or refuse with a reason.
  - **Delete** puts the database and its -wal, -journal and -shm into Recently Deleted together, and restores them together. If any of them can't be saved there, nothing is deleted.
  - **Import** won't place a database beside a -wal left from another one. Importing a single file picks a free name instead; other ways of importing refuse with the reason.
  - **Replace** and **File Backups restore** keep a database and its -wal in one backup, so undoing brings back the rows that were only in the -wal.
  - **Restore** checks the whole set first and puts everything back if a step fails.
- **Crash in hotd0g Local Setup (#122):** some signing tools force folder pickers to make a copy. iOS then refused the folder picker and WQ Files crashed. It now explains what to change instead.
- **Unsaved edits:** these used to throw away unsaved changes. Now they ask first, as Back and Home do:
  - swiping the Settings sheet down
  - the full-screen back swipe on iOS 26
  - switching design
- **Cache Cleaner:**
  - A custom folder inside Library/Caches, tmp or another custom folder is refused, with the reason. Overlapping folders added before are counted once.
  - A removed target is no longer cleaned.
  - Apps in **Excluded Apps** are skipped by the **Clean All App Caches** shortcut.
  - Turning **Select Automatically** off also unselects the target, in every Cache Cleaner window.
- **Backups and restores:**
  - Saved to disk in a way that survives a sudden restart.
  - A backup that fails its check no longer marks the app as backed up.
  - A backup path too long to be opened again is refused.
  - An empty backup is shown as not valid, with the reason, and doesn't mark the app as backed up.
  - **Compare** stops right away when you tap Stop, even on large files.
  - **App restore:** a restore that finished is no longer undone when saving its recovery note to disk could not be confirmed. The data from before stays in Backups until the next launch.
- **Access Route:** where hotd0g is the only route (iOS 15 to 18, iOS 27.3+, or no App Group), Troubleshooting just says "hotd0g" instead of offering a choice that does nothing.
- **iOS 15 to 17:** Settings and the startup check no longer ask for a hotd0g carrier folder, which those versions don't need.
- **hotd0g:**
  - Checks, listings and access requests share one connection attempt instead of each starting their own.
  - Requests no longer stall behind a slow one.
  - Settings shows "Not checked yet" until the carrier search has run.
- **Themes:** importing a theme whose name matches another theme's file no longer overwrites it.
- **File viewer:** text that only looks like a plist stays editable text.
- **Wi-Fi sharing:** the password lockout counts each address separately.
- **Shortcuts:**
  - **Get File** and **List Folder** stay out of WQ Files' own Library.
  - **Back Up App Data** and **Back Up App Group** also need the Read switch.
- **SQLite viewer:** leaving the viewer just as a slow query started could crash WQ Files.
- **Preparing stuck on screen:** opening media from a folder with an active search no longer leaves "Preparing" up for good.
- **Delete during a search:** deleting a folder from search results asks its question instead of doing nothing.
- **Smaller fixes:** many other small fixes to the file core, ZIP export, the Inspector, the update check, App names and the icon picker.

## Translations

- Everything new is translated in every language.
- Serbian is in Latin script throughout.
- Croatian and Serbian list iOS 15 again.
- German grammar and terms are corrected.
- Some messages that were still in English are now translated: Restore, Cache Cleaner and file viewer.

## Credit

001-001haha asked to reorder Favorites ([#123](https://github.com/kolbicz/WQFiles/issues/123)). Bionicblood asked for windows ([#121](https://github.com/kolbicz/WQFiles/issues/121)) and reported the thumbnail problems ([#118](https://github.com/kolbicz/WQFiles/issues/118)). godlyshart reported the hotd0g Local Setup crash ([#122](https://github.com/kolbicz/WQFiles/issues/122)).

Sandbox escapes: worse_query by forcequit ([@forcequitOS](https://x.com/forcequitOS)) and hotd0g by lost ([@lost_fnm](https://x.com/lost_fnm)), both GPL-3.0-or-later.
