# Extended container paths via the App Group cache-token trick — draft

Status: Stage 0 scope probe implemented in `b097a3a` (run on iOS 27.2.1), the
IconServices icon probe implemented in `00d77a8` (build 146), and the
IconServices fallback integrated in `9640b46` (build 147), followed by the
bundle-URL variant in `644b7ce` (build 148) and the direct icon-cache lookup in
`d6f5967` (build 149) because both IconServices image APIs returned their
generic image for App Store apps. The scope probe is still opt-in; the icon
fallback is in normal builds. Stages 1–2 are proposals only.
See [Stage 0 result](#stage-0-result--22-december-2026) and the icon-probe
result below.
Baseline: WQ Files 0.9.90 (144), commit `cc6fdfe`.
References: [huami1314/splork](https://github.com/huami1314/splork),
[sasobhabha/Gester](https://github.com/sasobhabha/Gester),
[huami1314/GestaltX](https://github.com/huami1314/GestaltX).

## 1. Bottom line

Yes — the file browser can gain additional paths, but the reach is best described as
**MCM container paths**, not "the whole filesystem".

The useful primitive is:

1. Make the App Group's own `Library/Caches` a symlink to the wanted directory.
   On iOS 27.3+ the legacy Caches symlink is canonicalized away, so Splork instead
   temporarily makes the App Group container root a symlink to a container whose
   `Library/Caches` is the wanted directory.
2. Ask `containermanagerd` for the App Group's class 7, part 3 (`Library/Caches`)
   with flags that include the resolved path:
   - iOS 26.0–27.2: flags `0x8100000000` (type 3 + include path).
   - iOS 27.3+: flags `0xA300000000` (type 3 + include path/info/creator), after
     swapping the App Group root during the query.
3. `containermanagerd` follows the symlink and issues the sandbox extension for
   the **resolved target**.
4. Consume that extension. It is a normal type-3 read/write directory scope.

Splork hardcodes the target to
`systemgroup.com.apple.mobilegestaltcache/Library/Caches`. Gester's write-up
describes the same class-7 symlink mechanism as reaching *other MCM containers
whose path is known* (app data, App Groups, SystemGroup). The container manager
is not checking that the resolved target is inside the App Group.

WQ Files already has almost all of the legacy machinery: `wq_query` swaps the App
Group's `Library/Caches` to the target, asks class 7/part 3, consumes the token
and recovers the swap. Its current flags are `0x8000000000`/`0x0800000000`, without
`includePath`. That difference is the main thing to test for iOS 26 and App
Bundles: the missing bit may be just a third query-flag set for targets outside
`/private/var/mobile`.

The main caveats are version-dependent:

- **iOS 15–18:** not supported by Splork/Gester; likely unavailable. Treat as
  unsupported until a device proves otherwise.
- **iOS 26.0–27.2:** legacy Caches-symlink mode. On 27.2.1 System Data and
  SystemGroup children were granted, but App Bundles were refused; GestaltX has
  no App Bundle route. General System Data/System Groups on iOS 26 still need a
  device run (GestaltX only confirms its MG route on iOS 26).
- **iOS 27.3+:** the legacy Caches symlink is canonicalized away. Splork's root-swap
  race is proven for the MobileGestalt **Caches** directory, not whole container
  roots. Whole App Bundles / System Data would require more research and risk.
- App Groups are required. No App Group means no token. On 27.3+, hotd0g's parent
  grant also needs the Siri/VoiceShortcuts access described in Splork's README.

There is no need to build a MobileGestalt editor. The cache-token scope is
read/write at the sandbox level, so WQ Files should make these extended browsed
areas **read-only** unless there is a deliberate reason not to; otherwise a file
browser could become a MobileGestalt/System Data editor by accident.

## 2. What we would gain

### Paths

| Path | Today | With the extended token | What it contains |
|---|---|---|---|
| `/private/var/containers/Bundle/Application` | hotd0g: no; worse_query: hidden/unsupported on 26 and 27.0.1 | **Refused on 27.2.1** at both the parent and bundle-container root; GestaltX does not implement App Bundle access. An individual `.app` child is untested, but the parent cannot be listed | `.app` bundles: `Info.plist`, `Assets.car`, app icon PNGs, `PlugIns`, `Frameworks`, provisioning profiles |
| `/private/var/containers/Data/System` | hidden on iOS 26; worse_query on iOS 27 | Works on 27.2.1, where worse_query already exposes it. iOS 26 test still needed; GestaltX's normal path does not support it | System Data containers |
| `/private/var/containers/Shared/SystemGroup` | hidden on iOS 26; worse_query on iOS 27 | Parent refused; known group children work on 27.2.1 (already via worse_query). iOS 26 test still needed; general access in GestaltX needs a private class-13 entitlement | System groups: see below |
| `/private/var/mobile/Containers/...` | already works | unchanged | App Data, Extension Data, Daemons, App Groups |
| `/private/var/db`, `/Applications`, `/private/var/root` | no | **do not promise** | Not MCM containers, root-owned, and DAC still applies |

Important SystemGroup children (shown by WQ Files' known list):

- `systemgroup.com.apple.lsd.iconscache` — LaunchServices icon cache.
- `systemgroup.com.apple.osanalytics` — crash/diagnostic reports.
- `systemgroup.com.apple.mobilegestaltcache` — MobileGestalt cache (browse/read
  only; no editor).
- `systemgroup.com.apple.configurationprofiles` — configuration/supervision.
- `systemgroup.com.apple.lsd.identifiers`, `ManagedSettings`, `ManagedConfiguration.ExternalTrust`,
  and the other known names already listed in `WQSystemGroupsViewController`.

### User-visible features

1. **System Data and System Groups on iOS 26**, where WQ Files currently hides
   them — only if an iOS 26 device confirms the includePath route. On iOS 27
   these are already available through worse_query, and GestaltX's normal path
   does not support them on iOS 26.
2. **Native app icons from `systemgroup.com.apple.lsd.iconscache`** if the cache
   format can be used. This is the icon opportunity independent of App Bundles.
3. **Crash Logs in the Cache Cleaner on iOS 26**, if the osanalytics SystemGroup
   opens. The iOS 27-only gate added in `3757a39` can become capability-based
   rather than version-based.
4. **Read-only browsing of MobileGestalt's cache** without adding a MobileGestalt
   editor, apply/respring, or backup/restore UI. This falls out of System Groups;
   it is not a separate feature.
5. **App Bundles:** not counted on. It failed on 27.2.1, GestaltX does not
   implement it, and a private class-3/2 entitlement route remains speculative.
   No App Bundle inspection/Open App Bundle feature is promised from this work.

### What we do **not** get

- No root, no kernel exploit, no bypass of Unix permissions. Root-owned files stay
  unreadable if the mode denies the mobile user.
- No `/private/var/root`, no `/private/var/db` guarantee, and no system volume.
- No App Bundles through the class-7 route (refused on 27.2.1), and no 27.3+
  whole-container roots from the published Splork root swap; only Caches
  directories are demonstrated. App Bundles and System Data roots need another
  primitive or private research.
- No iOS 15–18 support claim; these are outside the published support range.
- No MobileGestalt editing feature. The underlying token is read/write, so WQ
  Files must enforce read-only for these scopes if that is the chosen policy.
- No access on builds without an App Group. On 27.3+, no parent grant without the
  Siri/VoiceShortcuts permission.

## 3. Why WQ Files is well placed

WQ Files already has the hard safety pieces:

- `WQCacheSwapBegin` / `WQCacheSwapRecover` in `WQAccessSafety.h`: durable marker,
  preservation of the original Caches inode, recovery after a crash, compatibility
  with the worse_query swap point.
- `gGrantAcquireLock`: serializes access-cache swaps and container queries.
- `gGrantLock` and the grant cache: tokens are cached and released on route change.
- `wq_grant` route selection for worse_query/hotd0g and the fallback logic in
  `wq_grant_acquire`.
- Health probes for App Bundles (`gBundlesReachable`) and System areas
  (`wq_system_areas_offered` / `wq_system_areas_reachable`).
- Native icon fallback in `wq_app_icon_found` via `wq_bundle_icon`.

The legacy technique therefore does **not** need a new swap implementation for
iOS 26–27.2; it needs a flag variant, an allowlist, and capability/UI wiring.

## 4. Proposed implementation, staged

### Stage 0 — capability probe (implemented as `b097a3a`)

Before changing UI or the default route, add a probe that runs on a background
queue (and logs) for a small set of targets using the includePath query:

- `/private/var/containers/Bundle/Application`
- one known bundle beneath it
- `/private/var/containers/Data/System`
- `/private/var/containers/Shared/SystemGroup`
- known system groups (lsd icons cache, config profiles, osanalytics,
  mobilegestaltcache)

For each: acquire the token with flags `0x8100000000`, try `stat`/`list`, release,
and log the token's covered path. Do not write, do not show new UI yet. This one
build tells us whether the generalization is real on the user's devices.

The probe is compiled behind `WQ_SPLORK_PROBE` and run once by Health; normal
builds do not call it. Build with
`WQ_EXTRA_CFLAGS=-DWQ_SPLORK_PROBE ./build.sh`. Results are the Log lines
prefixed `extended probe:`.

### Stage 1 — legacy mode on iOS 26–27.2

> **Stage 0 result:** App Bundles failed on 27.2.1. Do not use this stage to
> pursue App Bundles. Only System Data/System Groups on iOS 26 remain candidates;
> confirm them with an iOS 26 probe first. The code sketch below applies to those.

If the probe works:

1. Refactor the query flags.

   Current:

   ```objc
   static int64_t wq_query_token_ex(NSString *group, BOOL altFlags,
                                    BOOL consumeIt, NSString **covered)
   {
       ...
       setFlags(query, altFlags ? 0x0000000800000000ULL
                                : 0x0000008000000000ULL);
   }
   ```

   Proposed shape:

   ```objc
   enum {
       WQTokenFlagType3         = 0x0000008000000000ULL,
       WQTokenFlagIncludePath   = 0x0000000100000000ULL,
       WQTokenFlagIncludeInfo   = 0x0000002000000000ULL,
       WQTokenFlagIncludeCreator= 0x0000000200000000ULL,
   };
   // legacy extended: 0x8100000000
   // 27.3+ race:      0xA300000000
   ```

   Add a `wq_query_token_flags(group, flags, consumeIt, covered)` helper and let
   the existing two-flag caller keep its behavior. The swap/recover/lock wrapper
   (`wq_query`) should take flags rather than `altFlags`, or a new wrapper should
   be added for extended targets. Do not change the standard flags for existing
   grants.

2. Add an allowlist and a root-grant cache.

   ```objc
   static NSArray<NSString *> *wq_extended_roots(void)
   {
       return @[
           @"/private/var/containers/Bundle/Application",
           @"/private/var/containers/Data/System",
           @"/private/var/containers/Shared/SystemGroup",
       ];
   }
   ```

   Grant the allowlisted **root**, not every child, and have `wq_grant` recognize
   that a live root token covers children. That avoids one expensive container
   query per app bundle or per icon. Keep this separate from the ordinary
   per-path cache (for example, a `gExtendedRoots` set checked by `wq_grant`,
   cleared by the same route/generation logic as `gGrants`). Do not make every
   cached parent token an implicit grant; only these explicitly extended roots.

3. Add the fallback in `wq_grant_acquire`.

   After the normal worse_query attempts and the hotd0g fallback, for a path under
   an extended root and only when the OS is in the legacy range:

   ```objc
   if (handle < 0 && wq_extended_target(key) && wq_extended_legacy_supported()) {
       handle = wq_query_with_flags(key, WQTokenFlagType3 | WQTokenFlagIncludePath);
       if (handle >= 0 && !wq_grant_opens(key)) {
           wq_release_handle(handle);
           handle = -8;
       }
   }
   ```

   Keep the existing `wq_grant_opens` verification: a token can be issued and
   consumed yet not open the target (already observed on 27.0.1). Try the other
   flags only where the current code does so. The extended query should not run
   on 27.3+, where the Caches symlink is canonicalized and the root swap is a
   separate mode.

4. Capability and UI.

   - The existing App Bundles health probe already calls `wq_grant` on bundle
     paths. If the extended fallback works, `gBundlesReachable` becomes true and
     App Bundles/Open App Bundle appear automatically. No new location table
     entry is needed.
   - `wq_system_areas_reachable` is currently an OS check (`major >= 27`). For
     iOS 26, it should use the probe result. Because it is called on the main
     thread, do not probe there: add a small cached capability set by the health
     run and let `healthCheckFinished` rebuild the locations. On iOS 27, preserve
     the current true behavior.
   - Update `wq_unreachable_areas_note` so iOS 26 is described as extended when
     the probe succeeds, and still hidden when the App Group is missing.
   - The Cache Cleaner's crash-log candidate gate can use the same capability
     (osanalytics SystemGroup reachable), rather than requiring iOS 27. Keep the
     safe no-candidate behavior otherwise.

5. Read-only policy.

   The extended roots include System Data and System Groups; they should be
   browsed, not edited. The cleanest enforcement is a policy function used by
   write paths:

   ```objc
   BOOL wq_extended_scope_read_only(NSString *path)
   {
       // Bundle/Application, Data/System, Shared/SystemGroup, or specifically
       // the MobileGestalt cache if that is the only exception.
   }
   ```

   Make `wq_write_refusal` return a localized read-only reason for these paths,
   and have the pickers/editors open read-only. App Bundles will usually be
   read-only by ownership anyway; do not rely on ownership for System Groups.
   Explicitly exclude MobileGestalt writes even if the token would permit them.

   If read-only system groups are not wanted, the minimum acceptable rule is:
   **never expose MobileGestalt write/edit/apply UI**, and keep App Bundles
   read-only. System Data writes are much riskier than reads.

### Stage 2 — iOS 27.3+ root swap

Only after Stage 1 results:

- Use the Splork race: hotd0g Photos grant for the App Groups parent, parent-write
  test, recovery of stale swap backups, temporary rename of the App Group
  container and rename of a symlink into its place, query class 7/part 3 with
  flags `0xA300000000`, restore, consume.
- Limit the target to the **Caches directory** of known containers first
  (MobileGestalt, lsd icon cache). That is the scope Splork proved.
- Require exclusive access: this temporarily replaces WQ Files' own App Group
  container root. It must not run while preferences, cache swaps, backups or
  other App Group writes are active. Crash recovery and a startup check are
  mandatory.
- Refuse LiveContainer's active App Group and other protected groups, following
  Splork's checks. Multi-group signing needs an explicitly selected safe group;
  do not assume the first group is safe.
- Do not expose App Bundles or System Data roots on 27.3+ until the container-root
  target is actually proven. A generalized root swap may need a shim directory
  whose `Library/Caches` points at the target, and it is not known whether the
  canonicalization on 27.3+ accepts that.
- Keep the 27.3+ path behind a separate experimental flag; on builds without the
  Siri/VoiceShortcuts permission, it will not get the hotd0g parent grant.

Splork is GPL-3.0 and WQ Files is GPL-3.0-or-later, so code can be reused with
attribution. The App Group root swap is the riskiest part of this proposal and
should not be the first implementation.

## Stage 0 result — 22 December 2026

Device: iPhone12,3, iOS 27.2.1 (24B156). Build: WQ Files 0.9.90 (145, `b097a3a`).
The signed App Group was `group.cz.kolbi.wqfiles.LPYXN7JAC8` (team-suffixed),
not the default `group.cz.kolbi.wqfiles`.

| Target | Result |
|---|---|
| App Data parent `.../Containers/Data/Application` | **handle -6**, no token, open EPERM (both standard and includePath) |
| App Groups parent `.../Shared/AppGroup` control | **handle 11/12**, covered exactly that path, 214 entries; both flags work |
| App Bundles parent `.../Bundle/Application` | **handle -6**, no token |
| App bundle container root `.../Bundle/Application/<UUID>` | **handle -6**, no token |
| System Data `.../Data/System` | **handle 13**, covered target, 35 entries |
| System Groups parent `.../Shared/SystemGroup` | **handle -6**, no token |
| `lsd.iconscache` container | **handle 14**, covered target, 2 entries |
| `osanalytics` container | **handle 15**, covered target, 3 entries |
| `configurationprofiles` container | **handle 16**, covered target, 2 entries |
| `mobilegestaltcache` container | **handle 17**, covered target, 2 entries |
| `ManagedSettings` / `lsd.identifiers` | target missing; **handle issued but covered the App Group Caches**, not the target |
| MobileGestalt/Library/Caches | **handle 20**, covered target, 1 entry |
| lsd icons cache/Library/Caches | **handle 21**, covered target, 1 entry |
| osanalytics/Library/Logs/CrashReporter | target missing; handle covered the App Group Caches |

Conclusions:

- The includePath flag is accepted: the App Group control and the SystemGroup
  children return tokens covering the target. The earlier hypothesis that the
  missing flag alone was blocking the new paths is **not** enough.
- **App Bundles are still refused** on 27.2.1 at the parent and bundle-container
  root. The class-7 target is not authorized for those bundle containers. Do not
  build Stage 1 around App Bundles without another primitive or a follow-up
  probe of a concrete `.app` path.
- System Data and SystemGroup children are reachable, but on iOS 27.2.1
  worse_query already exposes those areas. They are not new paths on this
  device. Their value is on iOS 26, where WQ Files currently hides them — that
  still needs an iOS 26 device run.
- **Safety finding:** for a missing target, the query can return a positive
  handle whose covered path is the App Group's own `Library/Caches`. A Stage 1
  implementation must require the target to exist and verify the token's
  covered path before storing it; an issued handle alone is not proof. The
  probe logged this case rather than using the token.
- `systemgroup.com.apple.lsd.iconscache/Library/Caches` is accessible on
  27.2.1. That is a possible native-icon source even while App Bundles remain
  closed, but the cache format still needs to be inspected.
- The App Bundles `bundle child` tested here was the bundle **container root**
  (`.../Application/<UUID>`), not the `.app` directory inside it. App Bundles
  cannot be listed while the parent/container root is refused. Per-app icon
  loading could still be tested with an actual `.app` path.

Revised next step:

1. Run the same probe build on an iOS 26 device. That is the only current
   version where System Data/System Groups are a new path.
2. Do not implement the App Bundles portion of Stage 1 from this result; test
   a real `.app` target only if per-app bundles/icons remain the goal.
3. If iOS 26 confirms the SystemGroup children, implement read-only System
   Data/SystemGroups there. Keep the MobileGestalt cache read-only and add no
   editor.
4. Investigate the lsd icon cache as a separate icon feature; it may give
   native icons on 27.2.1 even though the App Bundles path does not open.

## GestaltX findings (source review, 22 December 2026)

GestaltX ([repo](https://github.com/huami1314/GestaltX)) is relevant in three
ways.

### 1. Its ordinary access route has the same limits as WQ Files

- `worse_query.m` uses class 7/part 3 and flags `0x8000000000`/`0x0800000000`.
  It does **not** use the includePath flag for general paths.
- `GXCustomizationAccess`'s application/launch-image container checks accept
  only application data containers
  (`/private/var/mobile/Containers/Data/Application/<UUID>`); it has no
  App Bundle browsing API. SystemGroup access goes through the MG token or
  ordinary worse_query (iOS 27), not this app-container check.
- `GXLaunchServicesDatabase.m` parses the LaunchServices CSStore and records
  `.app` bundle paths, but only for naming/metadata; it does not open or read
  app bundles.
- `GXSandboxToken` (blobswap/helper) issues transferable tokens only for
  `/private/var/mobile/Containers/Data/Application`, `/private/var/mobile/Media`
  and `/private/var/mobile/Library`. It can import an externally supplied token,
  but it does not create a token for App Bundles or System Groups.

This is consistent with the Stage 0 result: App Bundles were refused on
27.2.1, and GestaltX does not advertise or implement App Bundle browsing.

### 2. General SystemGroup access is a separate, privilege-gated route

`GXSystemGroupAccess` uses class **13** with the system-group identifier and
part 3 (Caches), part 2 (Preferences) or part 6 (SystemData) (see
[GXSystemGroupAccess.h](https://github.com/huami1314/GestaltX/blob/main/GestaltX/GXSystemGroupAccess.h)
and
[GXSystemGroupAccess.m](https://github.com/huami1314/GestaltX/blob/main/GestaltX/GXSystemGroupAccess.m)).
It explicitly requires one of:

- `com.apple.private.MobileContainerManager.allowed`
- `com.apple.private.MobileContainerManager.otherIdLookup`

Without one of those entitlements, the daemon returns no token. GestaltX's
`Configuration/GestaltX-systemgroup.entitlements` is an optional signing file.
As of this source snapshot, `GXCustomizationAccess` does **not** call
`GXSystemGroupAccess`; the normal app uses its ordinary `worse_query` path,
which reaches SystemGroups on iOS 27 only (matching WQ Files). The class-13
route is therefore a reference implementation of the privileged alternative,
not a route GestaltX currently enables by default.
The route handles SystemGroup paths only; it does not handle App Bundles or
`/private/var/containers/Data/System` as a whole.

For WQ Files, this would be an **optional private-entitlement/TrollStore build**,
not a replacement for the App Group route. Normal sideloading/free-certificate
signing cannot carry those entitlements. It could add SystemGroup browsing
(including MobileGestalt reads) on versions where the App Group class-7 route
does not reach them, but it does **not** solve App Bundles and should not be
enabled by default.

### 3. Its MobileGestalt route is the same Splork split

`GXMGTokenAccess` uses the class 7 includePath query (`0x8100000000`) on iOS 26
and 27.0–27.2, and the hotd0g/Splork root-swap race on 27.3+. It only handles
paths inside `systemgroup.com.apple.mobilegestaltcache`; it targets the Caches
directory. The README reports iOS 26.0–27.4 beta support for this MG route.
This confirms that the includePath legacy path is usable on iOS 26 for MG, but
it is not evidence that includePath generalizes to App Bundles or to arbitrary
SystemGroup/SystemData targets on iOS 26.

### 4. Safety patterns worth copying

GestaltX checks that a target exists before a class-7 query, validates that the
returned token's covered path is within the requested target, releases mismatched
tokens, and preserves/restores the original Caches if a swap is interrupted
(`GXCacheDirectory.m`). Our Stage 0 log exposed exactly why that matters:
a missing target produced a positive handle covering the App Group's own
Caches. Any Stage 1 implementation should adopt these checks rather than
trusting `handle >= 0` or `open()` alone.

### Revised conclusion

- App Bundles appear to be out of reach through the App Group class-7 route;
  neither GestaltX nor Gester demonstrates them.
- System Data/SystemGroup access through the App Group route is likely only the
  existing iOS 27 `worse_query` reach. On iOS 26, expect that general SystemGroup
  access may require the private class-13 entitlement; iOS 26 MG access is
  confirmed by GestaltX, but general SystemGroup access is not.
- If SystemGroups on iOS 26 or 27.3+ are important, the next experiment is an
  optional TrollStore build with the container-manager entitlement and the
  class-13 route. That must be a separate, explicitly privileged variant.
- The remaining WQ-only opportunity is the lsd icon cache, which GestaltX does
  not use; it is accessible in our Stage 0 result but its format still needs
  inspection.

### Adjacent privileged lead: app-bundle storage entitlements

The class-7 route is not the only container-manager approach. TrollStore's root
helper is signed with `com.apple.private.security.storage.AppBundles` (and
`com.apple.private.MobileContainerManager.allowed`) and uses `MCMAppContainer`
to work with app bundle containers (`RootHelper/main.m`). It also directly
references `/var/containers/Shared/SystemGroup/systemgroup.com.apple.lsd.iconscache/Library/Caches/com.apple.IconsCache`
when refreshing icons.

That suggests a **TrollStore-only experiment** worth testing before declaring
App Bundles impossible:

- add `com.apple.private.security.storage.AppBundles` to an experimental
  TrollStore entitlements file and grant/read `/private/var/containers/Bundle/Application`;
- separately test `com.apple.private.MobileContainerManager.allowed` with the
  class-13 SystemGroup query (GestaltX's `GXSystemGroupAccess`);
- keep these out of the default free-certificate build. They are private
  entitlements, and the root-helper variant also uses platform/no-sandbox
  entitlements; that is a different security posture and must be opt-in.

This is a lead, not a result. It could give App Bundles and SystemGroups to a
privileged build, but it does not help ordinary sideloaded/free-certificate
users, and the exact minimal entitlement set needs device testing.

## Blobswap findings (source review, 22 December 2026)

Blobswap ([repo](https://github.com/rooootdev/blobswap)) is a hotd0g-based
sandbox escape, not a new path primitive:

- `bs_grant` accepts only `/private/var/mobile/Containers`,
  `/private/var/mobile/Media` and `/private/var/mobile/Library`; it rejects
  everything else.
- `AppState.issue_token` grants the Containers root and Library root via hotd0g
  and then calls `sandbox_extension_issue_file` to create transferable
  tokens for those roots.
- Its tokens can be saved/imported or consumed by another bundle ID, but they
  cover only those mobile roots. GestaltX's blobswap import has the same limit.
- This can reduce repeated hotd0g grants or let another signed app consume a
  token, but it adds no App Bundles, SystemData or SystemGroup path.

The one useful iOS 27 opportunity this points to is not a new directory: the
lsd icon cache is already reachable on 27.2.1. The public IconsCacheChanger
POC uses the private IconServices framework's `ISIcon` to get an icon digest
and decode the cache's `.isdata` files. WQ Files currently falls back to a
placeholder or App Store icon when the public/LaunchServices icon APIs refuse.
A read-only **IconServices / lsd icon cache** fallback is therefore the most
concrete normal-signing enhancement available on iOS 27 now. The comparator
probe is implemented in `00d77a8`: build with
`WQ_EXTRA_CFLAGS=-DWQ_ICON_PROBE`, launch, and search the Log for `iconprobe:`.
It compares UIKit, LaunchServices and IconServices per app, checks the
placeholder fingerprint and the digest's `.isdata` file, and writes no app
files. Only after that result should the fallback be wired into
`wq_app_icon_found`.

## Icon probe result — 22 December 2026

Build: WQ Files 0.9.90 (146, `00d77a8`), iPhone12,3, iOS 27.2.1.

The probe sampled 10 apps (six system and four third-party):

| App | UIKit | LaunchServices | IconServices |
|---|---|---|---|
| Safari, Settings, Photos, Camera, Messages, App Store | real | nil | real (180×180) |
| `com.imdb.imdb`, `com.3cx.3cxphone14`, `com.google.chrome.ios`, `com.google.ios.youtubemusic` | matches UIKit placeholder | nil | **real, not placeholder** |

- `IconServices classes ISBundleIdentifierIcon=yes ISImageDescriptor=yes`
- `cacheAccess=yes`; `.isdata` was not found by the digest name for any sample
  (`isdata=no`). The IconServices API itself returned the rendered images, so
  direct `.isdata` decoding is not needed.
- The UIKit and IconServices placeholder fingerprints (with a blank-image
  fallback) were enough to reject missing apps while keeping every real
  sampled icon.
- The fallback was integrated in `9640b46`: IconServices is tried after
  LaunchServices and before the bundle/App Store fallbacks, only on background
  icon lookups, and its result is filtered against the UIKit/IconServices
  placeholder fingerprints.

### Normal-build run after the fallback (build 147)

The 147 log on the same device shows `icon: IconServices classes ...=yes`, so
the fallback is compiled in and running. Because the normal icon log stops at
the first eight notes, it only shows three system icons and five apps that fell
through to the bundle fallback:

- `com.roothide.Bootstrap`
- `com.swisssign.swissid.mobile`
- `com.linkedin.LinkedIn`
- `ch.sunrise.MeinKonto`
- `mega.ios`

Those five did not receive a usable IconServices image (or their image was
rejected as a placeholder); the note cap hides any later successes. A targeted
probe for these exact IDs, logging the raw IconServices image in addition to
the filtered result, is the next step if they still show placeholders on screen.
`ISBundleIcon` with the known bundle URL is also worth testing as an alternate
for apps where `ISBundleIdentifierIcon` yields only a placeholder.

### Follow-up: build 148 — bundle-URL variant

The user's 147 result was precise: Apple apps had icons, App Store apps did not.
That means the identifier IconServices image for third-party apps was its
generic image (matching the IconServices placeholder fingerprint) and the
filter correctly rejected it. The 146 probe had compared it only with the UIKit
placeholder, so it appeared "real".

Build 148 adds `ISBundleIcon initWithBundleURL:` as the preferred IconServices
path, using the bundle URL from LaunchServices, plus a separate bundle-icon
placeholder fingerprint. The probe samples the five failing bundle IDs and
logs both raw images and the filtered `idReal` / `bundleReal` results.

If App Store icons still do not appear in build 148 and `bundleReal` is 0 for
those apps, the remaining path is the POC's direct `store.index` + `.isdata`
decode (the POC uses `ISIcon`'s digest to find an entry in `store.index` and
decodes the corresponding `.isdata` file). The API paths alone are not enough
for those apps.

### Follow-up: build 148/149 — both IconServices APIs and direct cache

The 148 normal log confirmed that `ISBundleIcon` is available and invoked, but
the five App Store apps still fell through to the bundle fallback. Both
IconServices image APIs therefore return only generic art for those apps (or
the filter correctly rejects it).

Build 149 adds a direct cache path:

1. enumerate the `com.apple.IconsCache/<store-UUID>` directories;
2. read each `store.index` and locate the record keyed by the ISIcon digest
   (the digest starts the 0x98-byte record);
3. read the unit UUID at digest + 0x58 and open `<unit>.isdata`;
4. decode the data with `IFCacheImage initWithData:uuid:validationToken:` and
   apply the existing placeholder filter.

The layout and the digest/unit mapping were validated against the simulator's
icon cache: the key `D834C54F-…` maps to unit
`B3BD90DA-…`, whose `.isdata` decodes to a 120x120 image. The probe now reports
`cacheID` and `cacheBundle` for each sampled app. If those are still empty on
the device, the next diagnostic is the exact store/index contents for one of
the failing apps.

## 5. Minimum code sketch

The important change is tiny in concept:

```objc
static int64_t wq_query_with_flags(NSString *group, uint64_t flags,
                                   BOOL consumeIt, NSString **covered)
{
    // same dlopen/dlsym, class 7, group id, part 3, single result,
    // container_copy_sandbox_token, sandbox_extension_consume as now,
    // but setFlags(query, flags) and log the covered path.
}

static int64_t wq_extended_grant(NSString *target)
{
    NSString *group = wq_app_group();
    NSString *root = wq_group_root(group);
    if (!group.length || !root.length) return -4;

    int library = WQOpenDirectoryNoLinks([root stringByAppendingPathComponent:@"Library"]);
    if (library < 0) return -4;

    int64_t handle = -1;
    @try {
        if (WQCacheSwapBegin(library, target))
            handle = wq_query_with_flags(group,
                                         WQTokenFlagType3 | WQTokenFlagIncludePath,
                                         YES, NULL);
    } @finally {
        if (!WQCacheSwapRecover(library) && handle >= 0) {
            wq_release_handle(handle);
            handle = -8;
        }
        close(library);
    }
    return handle;
}
```

In the real code this must share `wq_query`'s lock (`gGrantAcquireLock`), open the
App Group's lock file and call `flock` as the existing path does, and use the
same `wq_grant_opens` post-check. The snippet is deliberately above the existing
grant-cache implementation rather than a replacement.

Health probe shape:

```objc
if (wq_extended_legacy_supported()) {
    for (NSString *target in wq_extended_roots()) {
        BOOL ok = wq_grant(target) && wq_list(target, NULL) != nil;
        wq_log(@"extended scope %@: %@", target, ok ? @"open" : @"refused");
    }
    wq_set_extended_scopes_reachable([self anyTargetOpened]);
}
```

Do not call the probe on the main thread. On iOS 26 the home cards are rebuilt
after health, so the System Data/System Groups cards can appear once the probe
has an answer.

## 6. Device test matrix

| Device / iOS | Targets to test | Expected / question |
|---|---|---|
| iOS 15.8.8, 16, 17, 18 | App Bundles, System Data/Groups, MG cache | Likely unsupported; confirm no regression |
| iOS 26.7.x | System Data, System Groups, lsd icon cache, osanalytics, MG cache | Only remaining Stage 1 candidate; GestaltX does not confirm general SystemGroup access on 26 |
| iOS 27.0.1 | App Bundles, System Data/System Groups (already via worse_query), icons | App Bundles still needs another primitive |
| iOS 27.2 | App Bundles, System Groups, icon cache, MG cache | Stage 0 at 27.2.1: App Bundles refused; SystemGroups/icons accessible |
| iOS 27.3 / 27.3.1 / 27.4 beta | MG cache, lsd icon cache | Stage 2 root swap only for Caches; App Bundles/System Data not proven |
| Builds without App Group | all | Must remain unavailable; no crash or hang |
| LiveContainer/multi-group | all | Must refuse protected/active groups; no group-corruption |
| Crash during query | all | Caches swap and root swap recover on next launch |
| 27.3+ without Siri entitlement | stage 2 | Parent grant must fail cleanly, not crash the app |
| Read-only targets | System Data/Groups/MG | Write/edit/delete must be refused; App Bundles open read-only |

For each target, log: token flags, covered path, `stat`/`list` result, file
read, and write-refusal. Do not test writes to MobileGestalt; the user explicitly
does not want that feature.

## 7. Recommendation

1. Run the existing Stage 0 probe on an **iOS 26** device. That is the only
   remaining candidate for new System Data/System Group paths through the App
   Group route. GestaltX confirms its MG route on iOS 26, but not general
   SystemGroup access.
2. **Do not implement App Bundles through the class-7 route.** It failed at the
   parent and container root, and GestaltX does not implement it either. A
   private class-3/class-2 entitlement route is speculative and separate.
3. If iOS 26 confirms System Data/SystemGroups, implement that read-only for
   iOS 26 (and only where worse_query does not already expose them), with no
   MobileGestalt editor.
4. If SystemGroups on iOS 26 or 27.3+ are required, consider a separate
   **private-entitlement/TrollStore** build using GestaltX's class-13 patterns.
   It must be opt-in, must not be the standard build, and still does not solve
   App Bundles. The `MobileContainerManager` entitlements are not available to
   normal free-certificate signing.
5. Consider Stage 2 (27.3+ root-swap) only for the Caches directories (MG and
   lsd icon caches). It is not a route to App Bundles or System Data roots.
6. The lsd icon cache remains the practical icon opportunity on 27.2.1. Start
   with a read-only IconServices probe; do not make a raw `.isdata` parser the
   first step.
7. If TrollStore-only features are acceptable, test
   `com.apple.private.security.storage.AppBundles` and
   `com.apple.private.MobileContainerManager.allowed` in a separate privileged
   build. This is the only concrete route to App Bundles we have found; it is
   not available to normal signing.

## 8. Open decisions

- Should extended scopes be read-only? (Recommended: yes; definitely no
  MobileGestalt write UI.)
- Do we want App Bundles only first, or also System Data and System Groups?
- Is iOS 27.3+ in scope for the first prototype, or can Stage 1 ship on iOS 26–27.2
  first?
- Should extended access be automatic after a successful probe, or a user-visible
  experimental toggle (and therefore localized in 44 languages)?
- Are we willing to ship a **private-entitlement/TrollStore-only** build for
  SystemGroups and/or App Bundles, knowing normal signers cannot use it? If so,
  test `storage.AppBundles` and `MobileContainerManager.allowed` there.
- Should the lsd icon cache become a separate icon feature, independent of the
  extended-path work?
