# WQ Files — review follow-up, 19 December 2026

Scope: the current tree (starting from commit `a5fb9c7`) after the earlier read-only review at `5d7a907`, plus the fixes made in this pass. The review covered bugs, concurrency, file safety, UI performance, code quality, translations and stability.

## Validation

- `bash tests/run_all_tests.sh` — passed (host fixtures, 51 Python/static checks, browser UI, strict iOS arm64 link check, Info.plist and entitlements). Logs: `.work/tests/all.Gb0qfO` (the build preflight on the final tree).
- `WQ_ASAN=1 bash tests/run_all_tests.sh` — passed. Logs: `.work/tests/all.GaMMgl`.
- Clang static analyzer on `WQAccess.m`, `WQHotdog.m`, `WQUI.m`, `WQApps.m`, `WQCache.m` and `main.m` — 0 warnings.
- Simulator UI lifecycle test (iPhone 17 Pro, iOS 26.3 runtime) — passed; artifacts in `.work/tests/ui.RfnZHO`.
- Translation parity, placeholders and code-to-table checks — passed for all 44 languages (now 1,415 keys).
- No physical-device run was available for the new UI/version changes. The device evidence in the README supports the underlying iOS 15-17 plain-bookmark route.
- Review build: `WQFiles-review.ipa` and `WQFiles-trollstore-review.tipa`, version 0.9.75 (142).

## Earlier findings — verified fixed

1. **Carrier "Ready" from a non-empty Mobile Documents only** — replaced by the `Ready / Unchecked / Missing` state, full-search failure tracking, and tests. The false positive is gone.
2. **hotd0g connection races** — serialized connection attempts, generation checks, reset closes the old connection, invalidation handlers only clear their own connection.
3. **Grant cache lock held during slow XPC** — split into a cache lock and a request lock; cached paths and route changes no longer wait for a slow request. Generation handling and tests were added.
4. **Staging directory left behind on open failure** — cleaned up and the original error retained.
5. **Unreliable sync `errno`** — `wq_sync_folder` returns its own error; `wq_write_data_durably` reports it. `F_FULLFSYNC` fallback is limited to unsupported filesystems.
6. **App Store waits / cancellation, journal initialization lock, filesystem-representation handling** — all fixed; tests added where practical.

## New findings fixed in this pass

### 1. Carrier setup was shown where no carrier is needed (iOS 15-17)

`wq_configure_hotdog_carrier_row` always said **Choose On My iPhone folder** when no carrier was found, even on iOS 15/16/17, where the plain-bookmark route needs no carrier. The startup offer could also ask for a folder there if the health check failed for another reason. This contradicted the footer/README and was the source of the "I didn't have to select a folder on iOS 17" confusion.

- Added `wq_hotdog_plain_bookmark_available()` with the version rule (iOS 15-17 true, 18+ false) and a regression test.
- The Settings row now shows **No folder needed** on iOS 15-17 (new string in all 44 languages) and skips the bookmark/directory probe there.
- The startup setup offer is skipped on those versions, and the Access Route chooser only offers the carrier picker where a carrier is actually needed.
- The behavior for iOS 18 and iOS 27 is unchanged.

### 2. iOS 15 was missing from the carrier/route UI wording

The footer and Access Route chooser said "iOS 16/17" in both the English keys and translations. Updated to **iOS 15/16/17** in all 44 tables and the code literals. README's "need no carrier" and icon statements now include iOS 15 too.

### 3. German translation quality

- "bei hotd0g bevorzugen wird zuerst hotd0g versucht" and "verwendet hotd0g bevorzugen weiterhin worse_query" were not grammatical. Replaced with quoted option names: „hotd0g bevorzugen“, „Automatisch“, „Nur worse_query“.
- Standardized the Settings item to **Lokale hotd0g-Einrichtung** instead of the mixed **hotd0g-Lokaleinrichtung**.

### 4. Interrupted sync calls

`F_FULLFSYNC`/`fsync` are now retried on `EINTR`, so a signal handler cannot make a durable write look failed. Real errors (EIO, ENOSPC) still fail the write.

### 5. Crash Logs scan on releases where the paths cannot open

The Cache Cleaner tried both crash-log roots on every scan, including iOS 15-18 (mobile Library is refused) and iOS 26 (System Groups are unreachable). That could trigger a slow hotd0g grant for a path that can never open.

- `WQCacheCrashLogCandidates` now returns none below iOS 27; added the version helper and a test. The existing README behavior (no crash-log section there) is now explicit in code.

### 6. Header documentation drift

Updated `WQHotdog.h` to say Library is refused on iOS 15-18 (only some paths open on iOS 27), to document the new plain-bookmark helper, and to clarify that `wq_hotdog_entitled` is diagnostic only.

## Remaining risks and recommendations

### Medium-low — a stale saved carrier can still show "Ready"

`wq_hd_carrier_validated()` checks that a bookmark has a FileProvider identifier, not that the daemon can still resolve it. A carrier whose provider/domain disappeared can therefore show **Ready** while every grant fails. On iOS 18+ this also suppresses the startup setup offer.

Consider recording "last carrier grant succeeded" and invalidating a saved carrier after a carrier-based failure, or adding an explicit "Test carrier" action in Settings. This needs care so a transient service failure does not discard a good bookmark.

### Low-medium — changing Access Route can drop handles used by an operation in progress

`wq_set_access_route` clears the grant cache and releases all handles immediately. An operation that has already opened descriptors keeps working, but paths it opens afterwards may fail. Consider deferring the clear until no mutation is active, or leasing handles while an operation uses them.

### Low — Library paths are still attempted on iOS 15-18

`wq_hotdog_supports` includes Library and `wq_hotdog_token` tries the forged routes before the plain bookmark. On iOS 15-18 the daemon refuses Library, so a Go to Path or other Library access can trigger the Photos and LocalStorage attempts (including the inode walk) before failing. The Crash Logs case is now gated; the general case could be optimized by trying the plain route first on iOS 15-17 or caching a version-based negative result. The device tests should decide the exact rule.

### Low — main-thread carrier state I/O on iOS 18 and later

The Settings row calls `wq_hotdog_carrier_state()` on the main thread, which creates bookmarks and may list Mobile Documents. The plain-bookmark versions now avoid it; iOS 18/27 could still do small synchronous filesystem work. A short cache or an off-main refresh would remove the jitter.

### Low — icon memory ceiling

The two icon caches are now 3,000-entry dictionaries rather than NSCaches (intentional, to survive backgrounding). Rounded icons and 120 px App Store icons can together hold a large number of bitmaps until a memory warning clears them. Consider a byte-based limit or a lower count limit; verify on a low-memory device.

### Code quality

- `main.m` (~11.5k lines) and `WQAccess.m` (~5k) remain the largest files. Incremental extraction of Settings/Troubleshooting, search and scan UI would lower review and regression risk; the current suite is a good safety net.
- `wq_hotdog_entitled` is unused outside the header/implementation. It is still diagnostic-only; either use it where the connection flags are logged or remove it.
- The `WQHotdog` connection/carrier state is now well-factored, but the bookmark serializers duplicate the TOC rebuild logic in two places; a shared helper would reduce the chance of a future divergence.

### Translations

All tables have matching keys, placeholders and no long English leftovers. The Access Route sentence uses translated option names as sentence subjects; German was corrected, but the same construction remains awkward in some languages (French/Spanish/Italian use infinitive/imperative route names directly). Native-speaker review of that one sentence across those languages is worthwhile.

## Suggested next steps

1. Run the iOS 15-17 Settings/startup flow on physical devices to confirm the new **No folder needed** row/prompt behavior.
2. Add the stale-carrier retest/invalidations described above.
3. Consider the route-change lease/deferral and the Library version-gating optimizations.
4. Add a byte-bounded icon cache if memory measurements on low-memory devices show pressure.
