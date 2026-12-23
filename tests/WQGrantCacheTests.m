// The grant cache and its two locks (review Dec 19): a cached folder never
// waits behind a slow request, one folder is requested once however many
// callers ask, a route change during a request keeps its grant out of the
// cache, and the cache stays within its limit under concurrent grants.
// A path covered by the sandbox token the user pastes comes before the cache
// and the routes: no access request is sent, the same under all three Access
// Routes; a route change only clears the marker in the cache, and when the
// marker is evicted it never reaches release.
#define WQ_ACCESS_TESTING 1
#import "../WQAccess.m"
#include <stdatomic.h>
#include <stdlib.h>
SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator) { (void)allocator; return NULL; }
CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error)
{ (void)task; (void)entitlement; (void)error; return NULL; }
static void check(BOOL ok, NSString *name)
{
    if (!ok) { fprintf(stderr, "FAIL: %s\n", name.UTF8String); exit(1); }
    printf("PASS: %s\n", name.UTF8String);
}
static NSUInteger cached(void) { [gGrantLock lock]; NSUInteger n = gGrants.count; [gGrantLock unlock]; return n; }
static NSString *folder(NSString *name) { return [@"/private/var/mobile/Containers/Data/Application" stringByAppendingPathComponent:name]; }

int main(void)
{
    @autoreleasepool {
        __block _Atomic int64_t nextHandle = 1;
        __block _Atomic int released = 0;
        wq_test_release_hook = ^(int64_t handle) { (void)handle; atomic_fetch_add(&released, 1); };
        dispatch_queue_t pool = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);

        // 1. A slow request for A doesn't hold up B, which is cached.
        dispatch_semaphore_t slowStarted = dispatch_semaphore_create(0), letSlowFinish = dispatch_semaphore_create(0);
        wq_test_acquire_hook = ^int64_t(NSString *key) {
            if ([key hasSuffix:@"/slow"]) {
                dispatch_semaphore_signal(slowStarted);
                dispatch_semaphore_wait(letSlowFinish, DISPATCH_TIME_FOREVER);
            }
            return atomic_fetch_add(&nextHandle, 1);
        };
        check(wq_grant(folder(@"cached")), @"grant a folder");
        dispatch_semaphore_t slowDone = dispatch_semaphore_create(0);
        dispatch_async(pool, ^{ wq_grant(folder(@"slow")); dispatch_semaphore_signal(slowDone); });
        dispatch_semaphore_wait(slowStarted, DISPATCH_TIME_FOREVER);
        CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        check(wq_grant(folder(@"cached")) && CFAbsoluteTimeGetCurrent() - start < 0.5,
              @"a cached folder is answered while another request is waiting");
        start = CFAbsoluteTimeGetCurrent();
        wq_set_access_route(wq_access_route() == WQAccessRouteAuto ? WQAccessRoutePreferHotdog : WQAccessRouteAuto);
        check(CFAbsoluteTimeGetCurrent() - start < 0.5 && cached() == 0, @"a route change doesn't wait for a request either");
        // 2. ...and the request that ran across the route change is asked
        // again, its first grant released instead of stored.
        atomic_store(&released, 0);
        __block _Atomic int slowCalls = 0;
        wq_test_acquire_hook = ^int64_t(NSString *key) {
            if ([key hasSuffix:@"/slow"]) atomic_fetch_add(&slowCalls, 1);
            return atomic_fetch_add(&nextHandle, 1);
        };
        dispatch_semaphore_signal(letSlowFinish);
        dispatch_semaphore_wait(slowDone, DISPATCH_TIME_FOREVER);
        check(atomic_load(&released) == 1 && atomic_load(&slowCalls) == 1 && cached() == 1,
              @"a grant from before a route change is released and requested again");

        // 3. Many callers for one folder: one request.
        __block _Atomic int sameCalls = 0;
        wq_test_acquire_hook = ^int64_t(NSString *key) {
            (void)key;
            atomic_fetch_add(&sameCalls, 1);
            usleep(50000);
            return atomic_fetch_add(&nextHandle, 1);
        };
        __block _Atomic int granted = 0;
        dispatch_apply(12, pool, ^(size_t i) { (void)i; if (wq_grant(folder(@"same"))) atomic_fetch_add(&granted, 1); });
        check(atomic_load(&sameCalls) == 1 && atomic_load(&granted) == 12, @"twelve callers for one folder: one request");

        // 4. A failure isn't stored; the next call asks again.
        __block _Atomic int failCalls = 0;
        wq_test_acquire_hook = ^int64_t(NSString *key) { (void)key; atomic_fetch_add(&failCalls, 1); return -1; };
        check(!wq_grant(folder(@"refused")) && !wq_grant(folder(@"refused")) && atomic_load(&failCalls) == 2,
              @"a refused folder is asked for again next time");

        // 5. The cache keeps its limit with grants from many threads.
        wq_test_acquire_hook = ^int64_t(NSString *key) { (void)key; return atomic_fetch_add(&nextHandle, 1); };
        atomic_store(&released, 0);
        NSUInteger before = cached();
        NSUInteger extra = kMaxGrants + 40;
        dispatch_apply(extra, pool, ^(size_t i) { wq_grant(folder([NSString stringWithFormat:@"many-%zu", i])); });
        check(cached() == kMaxGrants && (NSUInteger)atomic_load(&released) == before + extra - kMaxGrants,
              @"concurrent grants keep the cache at its limit, releasing exactly the overflow");
        [gGrantLock lock];
        BOOL consistent = gGrantOrder.count == gGrants.count && [NSSet setWithArray:gGrantOrder].count == gGrantOrder.count;
        [gGrantLock unlock];
        check(consistent, @"cache order and contents agree, without duplicates");

        // 6. A path a pasted sandbox token covers is granted without a request,
        //    under every Access Route; a route change drops the marker like any
        //    other grant and the release hook never sees it.
        NSString *appRoot = @"/private/var/mobile/Containers/Data/Application";
        NSString *uncovered = @"/private/var/mobile/Containers/Data/PluginKitPlugin/none";
        __block _Atomic int acquireCalls = 0;
        wq_test_acquire_hook = ^int64_t(NSString *key) {
            (void)key;
            atomic_fetch_add(&acquireCalls, 1);
            return atomic_fetch_add(&nextHandle, 1);
        };
        wq_grants_clear();
        atomic_store(&released, 0);
        wq_test_hotdog_set_token_roots(@[appRoot]);
        WQAccessRoute routes[] = {WQAccessRouteAuto, WQAccessRoutePreferHotdog, WQAccessRouteWorseQueryOnly};
        for (NSUInteger r = 0; r < sizeof routes / sizeof routes[0]; r++) {
            // Cleared first: the route may already be the one asked for (the
            // first round), and the point here is the grant, not the clear.
            wq_grants_clear();
            wq_set_access_route(routes[r]);
            check(cached() == 0, @"the cache starts empty for each route");
            atomic_store(&acquireCalls, 0);
            check(wq_grant(folder(@"covered")) && atomic_load(&acquireCalls) == 0 && cached() == 1,
                  @"a token-covered folder is granted without a request, under every route");
            atomic_store(&acquireCalls, 0);
            check(wq_grant(folder(@"covered")) && atomic_load(&acquireCalls) == 0,
                  @"a covered folder stays granted without a request");
            atomic_store(&acquireCalls, 0);
            check(wq_grant(uncovered) && atomic_load(&acquireCalls) == 1,
                  @"a folder outside the token roots is still requested");
        }
        // The cache now holds the marker and one real handle: the next route
        // change releases the handle and skips the marker; the token itself
        // survives (wq_hotdog_reset leaves it alone), so the covered folder is
        // granted again without a request.
        atomic_store(&released, 0);
        wq_set_access_route(WQAccessRouteAuto);
        check(atomic_load(&released) == 1 && cached() == 0,
              @"a route change releases the real handle and skips the marker");
        atomic_store(&acquireCalls, 0);
        check(wq_grant(folder(@"covered")) && atomic_load(&acquireCalls) == 0, @"the token survives a route change");
        [gGrantLock lock];
        BOOL markerOnly = [gGrants[folder(@"covered")] longLongValue] == kWQGrantByToken && gGrants.count == 1;
        [gGrantLock unlock];
        check(markerOnly, @"the covered folder is cached with the token marker");
        atomic_store(&acquireCalls, 0);
        // released still holds the one handle released by the route change
        // above; start counting from 0 here.
        atomic_store(&released, 0);
        check(wq_grant(uncovered) && atomic_load(&acquireCalls) == 1 && atomic_load(&released) == 0,
              @"an uncovered folder is requested once more; nothing released while the cache only grows");
        wq_set_access_route(WQAccessRoutePreferHotdog);
        check(atomic_load(&released) == 1 && cached() == 0,
              @"a route change releases the real handle and skips the marker, again");
        wq_set_access_route(WQAccessRouteAuto);

        // 7. Evicting the marker: only real handles reach the release hook.
        //    The token now covers one folder only, so every other grant is a
        //    real handle from the hook.
        wq_grants_clear();
        atomic_store(&released, 0);
        check(cached() == 0, @"cache cleared for the eviction test");
        wq_test_hotdog_set_token_roots(@[folder(@"token-only")]);
        check(wq_grant(folder(@"token-only")) && cached() == 1, @"marker stored");
        for (NSUInteger i = 0; i < kMaxGrants; i++) wq_grant(folder([NSString stringWithFormat:@"evict-%lu", (unsigned long)i]));
        check(atomic_load(&released) == 0 && cached() == kMaxGrants, @"evicting the marker releases no handle");
        [gGrantLock lock];
        BOOL markerGone = gGrants[folder(@"token-only")] == nil && ![gGrantOrder containsObject:folder(@"token-only")];
        [gGrantLock unlock];
        check(markerGone, @"the marker left the cache");
        check(wq_grant(folder(@"evict-extra")) && atomic_load(&released) == 1, @"the next eviction releases one real handle");
        wq_test_hotdog_set_token_roots(nil);
        atomic_store(&acquireCalls, 0);
        check(wq_grant(folder(@"covered")) && atomic_load(&acquireCalls) == 1, @"no token, the folder is requested again");

        // 8. After a paste that covers fewer roots (Settings → Troubleshooting →
        //    Sandbox Token), the app calls wq_forget_grants: the marker left
        //    for a path the new text doesn't cover must go, so the path is
        //    requested again instead of opening with EPERM; nothing reaches
        //    the release hook for it.
        wq_grants_clear();
        wq_test_hotdog_set_token_roots(@[folder(@"covered-root")]);
        atomic_store(&acquireCalls, 0);
        check(wq_grant([folder(@"covered-root") stringByAppendingPathComponent:@"app"]) && atomic_load(&acquireCalls) == 0,
              @"a folder under the token root is granted by the marker");
        wq_test_hotdog_set_token_roots(nil);
        check(wq_grant([folder(@"covered-root") stringByAppendingPathComponent:@"app"]) && atomic_load(&acquireCalls) == 0,
              @"without wq_forget_grants the stale marker still answers");
        atomic_store(&released, 0);
        wq_forget_grants();
        check(cached() == 0 && atomic_load(&released) == 0, @"wq_forget_grants drops the marker and releases nothing");
        atomic_store(&acquireCalls, 0);
        check(wq_grant([folder(@"covered-root") stringByAppendingPathComponent:@"app"]) && atomic_load(&acquireCalls) == 1,
              @"after wq_forget_grants the path is requested again");

        wq_test_acquire_hook = nil;
        wq_test_release_hook = nil;
        puts("All grant cache tests passed.");
    }
    return 0;
}
