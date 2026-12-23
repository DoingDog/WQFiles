//
//  WQHealth.m
//  WQ Files
//

#import "WQHealth.h"
#import "WQAccess.h"
#import "WQAppsSupport.h"
#import "WQLaunchServices.h"
#import "WQLocalization.h"
#import "WQAccessSafety.h"
#import "WQHotdog.h"
#include <sys/stat.h>
#include <sys/sysctl.h>

@implementation WQHealthCheck
@end

static WQHealthCheck *wq_check(NSString *title, WQHealthState state, NSString *detail)
{
    WQHealthCheck *c = [WQHealthCheck new];
    c.title = WQLocalized(title);
    c.key = title;
    c.state = state;
    c.detail = detail ?: @"";
    return c;
}

static BOOL gBundlesReachable;
BOOL wq_app_bundles_reachable(void) { return gBundlesReachable; }

WQHealthState wq_health_worst(NSArray<WQHealthCheck *> *checks)
{
    WQHealthState worst = WQHealthOK;
    for (WQHealthCheck *c in checks) if (c.state > worst) worst = c.state;
    return worst;
}

WQHealthState wq_health_access_state(NSUInteger opened, NSUInteger sampled)
{
    if (!sampled) return WQHealthSkipped;
    if (!opened) return WQHealthFailed;
    // Some apps' folders refuse for their own reasons; most must open.
    return opened * 2 >= sampled ? WQHealthOK : WQHealthWarning;
}

WQHealthState wq_health_names_state(BOOL namesLoaded, BOOL knownName, NSUInteger labeled, NSUInteger sampled)
{
    if (!namesLoaded || !knownName) return WQHealthWarning;
    if (sampled && labeled * 2 < sampled) return WQHealthWarning;
    return WQHealthOK;
}

// Up to `count` folders spread over the list, not WQ Files' own.
static NSArray<NSString *> *wq_health_sample(NSArray<NSString *> *containers, NSString *home, NSUInteger count)
{
    NSMutableArray *others = [NSMutableArray new];
    for (NSString *c in containers)
        if (![[c stringByResolvingSymlinksInPath] isEqualToString:home]) [others addObject:c];
    if (others.count <= count) return others;
    NSMutableArray *picked = [NSMutableArray new];
    for (NSUInteger i = 0; i < count; i++) [picked addObject:others[i * others.count / count]];
    return picked;
}

static NSString *wq_health_build(void)
{
#if TARGET_OS_SIMULATOR
    // The simulator reports the Mac's build (e.g. 26B131), not an iOS one.
    return @"";
#endif
    char build[32] = {0};
    size_t len = sizeof build - 1;
    return sysctlbyname("kern.osversion", build, &len, NULL, 0) == 0 ? @(build) : @"";
}

BOOL wq_worse_query_patched(void)
{
    return WQWorseQueryPatchedBuild(wq_health_build());
}

NSArray<WQHealthCheck *> *wq_health_run(void (^stage)(NSString *))
{
    NSMutableArray<WQHealthCheck *> *checks = [NSMutableArray new];
    NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *osText = [NSString stringWithFormat:@"%ld.%ld.%ld", (long)os.majorVersion, (long)os.minorVersion, (long)os.patchVersion];
    NSString *build = wq_health_build();
    BOOL patched = WQWorseQueryPatchedBuild(build);
    if (patched) wq_log(@"health: build %@ is iOS 27.3 beta 2 or later, where Apple patched worse_query", build);

    // The sandbox token the user pastes (WQHotdog.h) is consumed again on
    // every launch, and that must finish before any enumerate/grant below,
    // or the checks would not see it. wq_hotdog_token_restore must be called
    // off the main thread: all three callers of wq_health_run in main.m (the
    // launch check of either design, Quick Check and Try Again) put it on a
    // global queue, so no thread switch is needed here.
    NSArray<NSString *> *tokenRoots = wq_hotdog_token_restore();
    // The log says only how many paths are covered and which ones, never the
    // token text itself. After it, the siriactionsd probe result is only
    // diagnostic: this line lets a Log tell "using the sandbox token" from
    // "using hotd0g's XPC".
    if (tokenRoots.count || wq_hotdog_token_saved())
        wq_log(@"health: sandbox token covers %lu path(s): %@", (unsigned long)tokenRoots.count,
               tokenRoots.count ? [tokenRoots componentsJoinedByString:@", "] : @"none");
    // On Try Again, gGrants may still hold the markers written while the
    // token was last valid (WQAccess.h); if not a single line can be
    // consumed now, the paths it covered would stay "granted" and open
    // would return EPERM. Clearing the cache makes those paths request
    // access again under the current route. On a first launch the cache is
    // empty, so this does nothing.
    if (wq_hotdog_token_saved() && !tokenRoots.count) wq_forget_grants();

    // 1. App Group: worse_query keeps its token cache there, so without it
    // no worse_query token can be asked for. hotd0g doesn't use it: where
    // worse_query doesn't exist (iOS 16-18, patched 27.3 beta 2+) a missing
    // group is not a failure.
    if (stage) stage(WQLocalized(@"Checking the App Group…"));
    // On iOS 26/27 a signature without the group can still reach other apps
    // through hotd0g (wq_grant already falls back when worse_query has no
    // group), so the group is only required when hotd0g can't connect.
    NSString *group = wq_app_group();
    BOOL worseQueryOS = wq_worse_query_supported_os();
    // With a sandbox token active the App Group is not needed either, and
    // hotd0g's XPC is not used, so wq_hotdog_available() is not consulted:
    // it makes an XPC probe to the Siri Shortcuts service that can wait
    // several seconds and fails when the service does not answer. || is
    // evaluated left to right, so with a token active it is not called.
    // hotdogInstead is only used for the App Group verdict and text; the
    // service probe below has its own condition (hotdogXPC).
    BOOL hotdogInstead = wq_hotdog_token_active() ||
        (!group && worseQueryOS && wq_access_route() != WQAccessRouteWorseQueryOnly && wq_hotdog_available());
    if (!group && hotdogInstead) wq_log(@"health: no App Group, so worse_query can't run; using hotd0g instead");
    // hotd0g's XPC route is really in use: the token is not active, yet
    // hotdogInstead is still YES, which can only be the wq_hotdog_available()
    // on the right of the || above. With a token active, hotdogInstead is YES
    // because of the token, and there was no probe.
    BOOL hotdogXPC = !wq_hotdog_token_active() && hotdogInstead;
    BOOL groupNeeded = worseQueryOS && !hotdogInstead;
    BOOL canAccess = group || !groupNeeded;
    [checks addObject:wq_check(@"App Group", group ? WQHealthOK : groupNeeded ? WQHealthFailed : WQHealthSkipped,
        group ?: groupNeeded ? WQLocalized(@"Missing: the tool that signed WQ Files removed it. Re-install with AltStore, SideStore or Impactor.")
               : hotdogInstead ? WQLocalized(@"Missing, so worse_query can't run: WQ Files uses hotd0g instead, which doesn't use the App Group.")
                             : WQLocalized(@"Not needed: on this iOS version WQ Files uses hotd0g, which doesn't use the App Group.")) ];

    // Where hotd0g's XPC route is in use, say in the Log whether its service
    // answers: "not running", "stuck" and "refusing" need different advice,
    // and a Log someone sends in should tell them apart. The probe runs when
    // hotd0g's XPC route is in use (hotdogXPC), and also where worse_query
    // doesn't exist on this iOS version: there hotd0g is the only other
    // route, and with a sandbox token active its XPC route is still used for
    // paths outside the token's roots. With a token active where worse_query
    // exists, hotdogXPC is NO and the probe is skipped: it can wait several
    // seconds for a service nothing depends on.
    if (hotdogXPC || !worseQueryOS) {
        NSTimeInterval took = 0;
        NSString *why = nil;
        WQHotdogServiceState service = wq_hotdog_probe_service(&took, &why);
        NSString *state = service == WQHotdogServiceAnswering ? [NSString stringWithFormat:@"answering (%.2f s)", took]
            : service == WQHotdogServiceNotRunning ? @"not running (the connection was cut off)"
            : service == WQHotdogServiceNotAnswering ? [NSString stringWithFormat:@"not answering (no reply in %.0f s)", took]
            : service == WQHotdogServiceRefusing ? @"refusing requests (stuck until the device restarts)"
            : @"state unknown";
        wq_log(@"health: Siri Shortcuts service (siriactionsd): %@%@", state,
               why.length && service != WQHotdogServiceAnswering ? [NSString stringWithFormat:@" [%@]", why] : @"");
    }

    // 2. Other apps' folders.
    if (stage) stage(WQLocalized(@"Finding other apps' folders…"));
    NSString *home = [NSHomeDirectory() stringByResolvingSymlinksInPath];
    NSArray<NSString *> *containers = canAccess ? wq_enumerate(@"/private/var/mobile/Containers/Data/Application", 0, nil, nil) : nil;
    NSArray<NSString *> *sample = wq_health_sample(containers ?: @[], home, 8);
    WQHealthCheck *folders;
    if (!canAccess) folders = wq_check(@"Other apps' folders", WQHealthSkipped, WQLocalized(@"Needs the App Group."));
    // The next two branches concern the sandbox token only, and come before
    // the XPC attribution: when the token has stopped working or does not
    // cover everything, the state of the Siri Shortcuts service is
    // irrelevant. With no token saved, neither branch is taken.
    // (a) A token is saved, but at launch not a single line could be consumed
    // (usual after a device restart).
    else if (!containers && wq_hotdog_token_saved() && !wq_hotdog_token_active())
        folders = wq_check(@"Other apps' folders", WQHealthFailed, WQLocalized(@"The saved sandbox token no longer works (this happens after a device restart). Copy a new one from Facet or GestaltX (About → Sandbox Token (blobswap) → Activate & Copy Token) and paste it in Settings → Troubleshooting → Sandbox Token (see Log)."));
    // (b) The token is active, but no line covers the root the app containers
    // are in (Facet and GestaltX issue per root, and may have issued only
    // some of them).
    else if (!containers && wq_hotdog_token_active() && !wq_hotdog_token_covers(@"/private/var/mobile/Containers/Data/Application"))
        folders = wq_check(@"Other apps' folders", WQHealthFailed, WQLocalized(@"The sandbox token doesn't cover the app folders. Copy the whole token from Facet or GestaltX again (About → Sandbox Token (blobswap) → Activate & Copy Token) and paste it in Settings → Troubleshooting → Sandbox Token."));
    else if (!containers && !wq_worse_query_available() && wq_hotdog_identity_problem())
        folders = wq_check(@"Other apps' folders", WQHealthFailed, wq_hotdog_identity_problem());
    else if (!containers && !wq_worse_query_available() && wq_hotdog_service_refused())
        folders = wq_check(@"Other apps' folders", WQHealthFailed,
            WQLocalized(@"The Siri Shortcuts service, which hotd0g goes through, isn't answering: it isn't running or got stuck (for example after many folders were opened). Restart the device, then open WQ Files again. On a jailbroken device, killing siriactionsd (for example with CocoaTop) does the same: it starts again on the next connection."));
    else if (!containers && !wq_worse_query_available())
        folders = wq_check(@"Other apps' folders", WQHealthFailed,
            WQLocalizedFormat(@"hotd0g is the only access route on this iOS version and couldn't list them: %@. Open Settings → Troubleshooting → hotd0g Local Setup, and see Log.", wq_hotdog_status()));
    else if (!containers && wq_full_scan_was_declined())
        folders = wq_check(@"Other apps' folders", WQHealthSkipped, WQLocalized(@"The scan for them was declined; Apps and the Cache Cleaner stay empty until it runs."));
    else if (!containers)
        folders = wq_check(@"Other apps' folders", WQHealthFailed, WQLocalized(@"They can't be found on this device (see Log for the reason)."));
    else if (!sample.count)
        folders = wq_check(@"Other apps' folders", WQHealthFailed, WQLocalizedFormat(@"Only WQ Files' own folder was found (%lu in total).", (unsigned long)containers.count));
    else
        folders = wq_check(@"Other apps' folders", WQHealthOK, WQLocalizedFormat(@"%lu found.", (unsigned long)containers.count));
    [checks addObject:folders];

    // 3. Sandbox access: tokens that really open those folders.
    if (stage) stage(WQLocalized(@"Checking access…"));
    NSUInteger opened = 0, labeled = 0;
    NSMutableArray *refused = [NSMutableArray new];
    for (NSString *c in sample) {
        NSString *error = nil;
        if (wq_grant(c) && wq_list(c, &error)) opened++;
        else [refused addObject:[NSString stringWithFormat:@"%@ (%@)", c.lastPathComponent, error ?: @"no token"]];
        NSString *label = wq_container_label(c);
        if (label && WQAppsSupportBundleIDValid(label)) labeled++;
    }
    WQHealthState access = wq_health_access_state(opened, sample.count);
    if (refused.count) wq_log(@"health: %lu of %lu sampled folders refused: %@", (unsigned long)refused.count,
                              (unsigned long)sample.count, [refused componentsJoinedByString:@", "]);
    [checks addObject:wq_check(@"Sandbox access", access,
        access == WQHealthSkipped ? WQLocalized(@"Nothing to check.")
        // On a supported iOS the technique works; a failure there is local
        // (access cache, another app in the same App Group), not "iOS".
        : access == WQHealthFailed && patched
            ? WQLocalizedFormat(@"None of %lu sampled app folders could be opened. Apple patched worse_query in iOS 27.3 beta 2, so this build (%@) uses hotd0g, which couldn't open them either. Restart the device and try again; if it stays like this, send the Log.", (unsigned long)sample.count, build)
        : access == WQHealthFailed && (os.majorVersion == 26 || os.majorVersion == 27)
            ? WQLocalizedFormat(@"None of %lu sampled app folders could be opened, even after repairing the access cache. Another app that shares WQ Files' App Group (for example in LiveContainer) can get in the way: close it, then tap Reset Access Cache and Try Again. If it stays like this, send the Log.", (unsigned long)sample.count)
        : access == WQHealthFailed ? WQLocalizedFormat(@"None of %lu sampled app folders could be opened: the sandbox escape doesn't work on iOS %@.", (unsigned long)sample.count, osText)
        : WQLocalizedFormat(@"%lu of %lu sampled app folders open.", (unsigned long)opened, (unsigned long)sample.count))];

    // 4. App database: names and container labels (layout offsets).
    if (stage) stage(WQLocalized(@"Reading app names…"));
    if (canAccess && access != WQHealthFailed && !wq_display_names_loaded()) wq_load_display_names();
    // Without the database (iOS 15: it is out of hotd0g's reach) names can
    // still come from LaunchServices itself; that counts when Safari has one
    // from the system (WQ Files' own built-in name for Safari doesn't).
    BOOL knownName = wq_display_name_from_system(@"com.apple.mobilesafari");
    BOOL namesLoaded = wq_display_names_loaded() || knownName;
    WQHealthState names = access == WQHealthFailed || !canAccess ? WQHealthSkipped
                        : wq_health_names_state(namesLoaded, knownName, labeled, sample.count);
    [checks addObject:wq_check(@"App names", names,
        names == WQHealthSkipped ? WQLocalized(@"Needs sandbox access.")
        : names == WQHealthOK ? WQLocalizedFormat(@"%lu of %lu sampled folders identified.", (unsigned long)labeled, (unsigned long)sample.count)
        : WQLocalizedFormat(@"The app database can't be read properly on iOS %@ (%lu of %lu sampled folders identified). Apps show folder IDs instead of names; backups and restores need the right app, so check before restoring.", osText, (unsigned long)labeled, (unsigned long)sample.count))];

    // App bundles open on some iOS versions only (not on 26 or 27.0.1):
    // App Bundles and Open App Bundle are shown when one does.
    BOOL bundles = NO;
    if (access == WQHealthOK) {
        NSArray<NSString *> *all = wq_ls_bundle_containers();
        for (NSNumber *index in WQSpreadSampleIndexes(all.count, 3)) {
            NSString *b = all[index.unsignedIntegerValue];
            bundles = wq_grant(b) && wq_list(b, NULL) != nil;
            if (bundles) break;
        }
        wq_log(@"health: app bundle folders %@", bundles ? @"open" : @"don't open (App Bundles hidden)");
    }
    gBundlesReachable = bundles;

    // 5. iOS version. Older releases and builds where worse_query is patched
    // (27.3 beta 2+) work through hotd0g when it found the containers; that
    // is still marked experimental until device-validated.
    BOOL hotdogWorks = (os.majorVersion < 26 || patched) && containers.count > 1 && !wq_worse_query_available();
    BOOL tested = ((os.majorVersion == 26 || os.majorVersion == 27) && !patched) || hotdogWorks;
    [checks addObject:wq_check(@"iOS version", tested ? WQHealthOK : WQHealthWarning,
        tested && hotdogWorks ? WQLocalizedFormat(@"iOS %@ through hotd0g (experimental).", osText)
        : tested ? osText
        : patched ? WQLocalizedFormat(@"iOS %@ (%@): Apple patched worse_query in iOS 27.3 beta 2, so WQ Files uses hotd0g here.", osText, build)
        : WQLocalizedFormat(@"iOS %@ hasn't been tested with this version of WQ Files.", osText))];

#if defined(WQ_SPLORK_PROBE)
    // Stage 0 only: diagnostics for the Splork/Gester includePath scope, kept
    // out of normal builds. It logs, adds no health row, and changes no UI.
    {
        NSArray<NSString *> *probeBundles = wq_ls_bundle_containers();
        NSArray<NSString *> *extra = probeBundles.firstObject ? @[probeBundles.firstObject] : @[];
        wq_probe_extended_scopes(extra);
        extern void wq_probe_icon_apis(void);   // WQUI.m, probe builds only
        wq_probe_icon_apis();
    }
#endif

    NSMutableArray *summary = [NSMutableArray new];
    for (WQHealthCheck *c in checks) [summary addObject:[NSString stringWithFormat:@"%@=%@", c.key,
        @[@"ok", @"skipped", @"warning", @"FAILED"][(NSUInteger)c.state]]];
    wq_log(@"health: iOS %@: %@", osText, [summary componentsJoinedByString:@", "]);
    return checks;
}
