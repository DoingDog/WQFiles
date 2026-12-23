//
//  WQHotdogTests.m
//  WQ Files regression tests
//
//  Include the implementation so the bookmark serializer can be exercised
//  without an iOS device or an XPC service. No sandbox operation is attempted.
//  The sandbox token bookkeeping is tested with a fake consume
//  (WQ_HOTDOG_TESTING).
//

#define WQ_HOTDOG_TESTING 1
#import <Foundation/Foundation.h>
#include <stdatomic.h>
#import "WQHotdog.m"

void wq_log(NSString *format, ...) { (void)format; }

static int failures;

// Review of build 142: a run once stopped at the runner's 180 s limit with
// nothing to say where. Each test now prints its name and runs under its own
// limit; a test that hangs fails fast and names itself. The waits that can
// block are the single-flight gate (threads waiting on each other) and
// NSUserDefaults (it waits for the preferences daemon, which a sandbox may
// not offer).
static double PhaseLimit(void)
{
    const char *env = getenv("WQ_HOTDOG_PHASE_TIMEOUT");
    double value = env ? atof(env) : 0;
    return value > 0 ? value : 30;
}

static void Run(const char *name, void (^test)(void))
{
    printf("phase: %s\n", name);
    fflush(stdout);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool { test(); }
        dispatch_semaphore_signal(done);
    }];
    thread.stackSize = 8 << 20;
    [thread start];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(PhaseLimit() * NSEC_PER_SEC))) != 0) {
        fprintf(stderr, "FAIL %s: did not finish within %g s\n", name, PhaseLimit());
        fflush(stderr);
        _exit(1);
    }
}

#define WQCheck(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #condition); \
        failures++; \
    } \
} while (0)

static void Put32(NSMutableData *data, NSUInteger offset, uint32_t value)
{
    uint32_t little = OSSwapHostToLittleInt32(value);
    [data replaceBytesInRange:NSMakeRange(offset, 4) withBytes:&little length:4];
}

static void Append32(NSMutableData *data, uint32_t value)
{
    uint32_t little = OSSwapHostToLittleInt32(value);
    [data appendBytes:&little length:4];
}

// Minimal NSURL-bookmark-shaped fixture: 16-byte header, record body and one
// two-entry TOC. The parser does not need the other platform-specific records.
static NSData *Fixture(NSString *fpid)
{
    NSMutableData *body = [NSMutableData data];
    Append32(body, 0);  // first-TOC pointer
    NSData *identifier = [fpid dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t fpOff = wq_bm_append(body, 0x0101, identifier.bytes, (uint32_t)identifier.length);
    const char other[] = "unchanged record";
    uint32_t otherOff = wq_bm_append(body, 0x0101, other, sizeof(other) - 1);

    // wq_bm_append leaves each record and the body four-byte aligned.
    NSCAssert(body.length % 4 == 0, @"unaligned fixture");

    uint32_t toc = (uint32_t)body.length;
    Append32(body, 12 + 2 * 12);
    Append32(body, 0xfffffffe);
    Append32(body, 1);
    Append32(body, 0);
    Append32(body, 2);
    Append32(body, 0x2070);
    Append32(body, fpOff);
    Append32(body, 0);
    Append32(body, 0x1000);
    Append32(body, otherOff);
    Append32(body, 0);
    Put32(body, 0, toc);

    NSMutableData *out = [NSMutableData dataWithLength:16];
    [out replaceBytesInRange:NSMakeRange(0, 4) withBytes:"book" length:4];
    Put32(out, 8, 0x100);
    Put32(out, 12, 16);
    [out appendData:body];
    Put32(out, 4, (uint32_t)out.length);
    return out;
}

static NSString *Identifier(NSData *bookmark)
{
    NSData *record = wq_bm_record(bookmark, 0x2070);
    return record ? [[NSString alloc] initWithData:record encoding:NSUTF8StringEncoding] : nil;
}

static void TestLocalCarrierAndRewrite(void)
{
    // Real LocalStorage shape: an empty domain and an fid= item. The prefix is
    // opaque to hotd0g and must survive unchanged while everything else swaps.
    NSString *local = @"fp:/biZXiDYzMIZAUlsolN9EQazrsK9kg4_kfBllhQLgvJM=/com.apple.FileProvider.LocalStorage//fid=209765590";
    NSData *source = Fixture(local);
    NSData *carrier = nil;
    NSString *blob = nil;
    WQCheck(wq_hd_carrier_from_bookmark(source, &carrier, &blob));
    WQCheck([carrier isEqualToData:source]);
    WQCheck([blob isEqualToString:@"biZXiDYzMIZAUlsolN9EQazrsK9kg4_kfBllhQLgvJM="]);

    NSString *target = @"fp:/biZXiDYzMIZAUlsolN9EQazrsK9kg4_kfBllhQLgvJM=/com.apple.mobileslideshow.PhotosFileProvider//../../../../Data/Application";
    NSData *rewritten = wq_bm_rebuild(source, 0x2070,
                                      [target dataUsingEncoding:NSUTF8StringEncoding], 0x0101);
    WQCheck(rewritten.length > source.length);
    WQCheck([Identifier(rewritten) isEqualToString:target]);
    NSData *other = wq_bm_record(rewritten, 0x1000);
    WQCheck(other.length == sizeof("unchanged record") - 1);
    WQCheck(memcmp(other.bytes, "unchanged record", other.length) == 0);

    // Re-serializing an already rewritten bookmark must remain deterministic.
    NSData *again = wq_bm_rebuild(rewritten, 0x2070,
                                  [target dataUsingEncoding:NSUTF8StringEncoding], 0x0101);
    WQCheck([again isEqualToData:rewritten]);
}

static void TestMalformedBookmarks(void)
{
    NSData *valid = Fixture(@"fp:/blob/com.apple.FileProvider.LocalStorage//fid=1");
    WQCheck(wq_bm_rebuild(valid, 0x2070, [@"x" dataUsingEncoding:NSUTF8StringEncoding], 0x0101) != nil);
    WQCheck(wq_bm_rebuild([valid subdataWithRange:NSMakeRange(0, 12)], 0x2070,
                          [@"x" dataUsingEncoding:NSUTF8StringEncoding], 0x0101) == nil);
    NSMutableData *bad = [valid mutableCopy];
    Put32(bad, 12, UINT32_MAX);
    WQCheck(wq_bm_rebuild(bad, 0x2070, [@"x" dataUsingEncoding:NSUTF8StringEncoding], 0x0101) == nil);
    WQCheck(!wq_hd_carrier_from_bookmark(Fixture(@"not-a-file-provider-identifier"), NULL, NULL));
    WQCheck(!wq_hd_carrier_from_bookmark(Fixture(@"fp:///"), NULL, NULL));
}

static void TestFpIdentifierParsing(void)
{
    NSString *blob = nil;
    // The prefix is base64 and can contain "/", so it must be split at the
    // provider ("/com."), not at the second "/".
    WQCheck(wq_hd_parse_fp_blob(@"fp:/ab/cd+ef==/com.apple.mobileslideshow.PhotosFileProvider//../../../../Data", &blob));
    WQCheck([blob isEqualToString:@"ab/cd+ef=="]);
    WQCheck(wq_hd_parse_fp_blob(@"fp:/plainblob/com.apple.FileProvider.LocalStorage//fid=42", &blob));
    WQCheck([blob isEqualToString:@"plainblob"]);
    WQCheck(!wq_hd_parse_fp_blob(@"not-a-bookmark", NULL));
    WQCheck(!wq_hd_parse_fp_blob(@"fp:///", NULL));
}

static void TestListingReturnsFullPaths(void)
{
    NSArray *children = wq_hd_child_paths(@"/private/var/mobile/Containers/Data/Application",
                                          @[@"BEEA3FEB-9112-45DB-90FE-E146A96A53D5",
                                            @"0072C909-3063-4578-B0BA-387B4EBBCE06"]);
    WQCheck(([children isEqualToArray:@[
        @"/private/var/mobile/Containers/Data/Application/0072C909-3063-4578-B0BA-387B4EBBCE06",
        @"/private/var/mobile/Containers/Data/Application/BEEA3FEB-9112-45DB-90FE-E146A96A53D5"]]));
    WQCheck([wq_hd_child_paths(@"/x", @[]) isEqualToArray:@[]]);
}

static void TestPlainRouteByVersion(void)
{
    // iOS 15/16/17 resolve a plain bookmark without a carrier; from 18 the
    // forged routes need one, so the UI must not ask for a folder there.
    WQCheck(WQHotdogPlainBookmarkAvailableForVersion(15));
    WQCheck(WQHotdogPlainBookmarkAvailableForVersion(16));
    WQCheck(WQHotdogPlainBookmarkAvailableForVersion(17));
    WQCheck(!WQHotdogPlainBookmarkAvailableForVersion(18));
    WQCheck(!WQHotdogPlainBookmarkAvailableForVersion(26));
    WQCheck(!WQHotdogPlainBookmarkAvailableForVersion(27));
}

static void TestRoutes(void)
{
    WQCheck(wq_hotdog_supports(@"/private/var/mobile/Containers/Data/Application"));
    WQCheck(wq_hotdog_supports(@"/private/var/mobile/Media"));
    WQCheck(wq_hotdog_supports(@"/private/var/mobile/Library/Preferences"));
    WQCheck(!wq_hotdog_supports(@"/private/var/root"));
    WQCheck(!wq_hotdog_supports(@"/private/var/mobile/LibraryEvil"));

    WQCheck(wq_hotdog_supports(@"/private/var/mobile"));
    WQCheck(wq_hotdog_supports(@"/private/var/mobile/Library/Preferences"));
    // A caller may still hold the /var spelling; normalization must accept it.
    WQCheck(wq_hotdog_supports(@"/var/mobile/Containers/Data/Application"));
    WQCheck([wq_hd_norm(@"/var/mobile/Library/Preferences") isEqualToString:@"/private/var/mobile/Library/Preferences"]);
    WQCheck([wq_hd_norm(@"/private/var/mobile/Media") isEqualToString:@"/private/var/mobile/Media"]);
    WQCheck(!wq_hotdog_supports(@"/private/var/mobile/LibraryEvil"));
    WQCheck([wq_hd_photos_item(@"/private/var/mobile") isEqualToString:@"../../../../.."]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Media") isEqualToString:@"../../../../../Media"]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Media/DCIM") isEqualToString:@"../../../../../Media/DCIM"]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Library") isEqualToString:@"../../../../../Library"]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Library/Preferences")
             isEqualToString:@"../../../../../Library/Preferences"]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Containers") isEqualToString:@"../../../.."]);
    WQCheck([wq_hd_photos_item(@"/private/var/mobile/Containers/Data/Application")
             isEqualToString:@"../../../../Data/Application"]);
}

// Review Dec 19: a Mobile Documents folder with entries is not a carrier.
// Only a validated bookmark is Ready; a full search that found none outweighs
// a non-empty folder, so the setup prompt appears.
static void TestCarrierState(void)
{
    WQCheck(WQHotdogCarrierStateFrom(YES, NO, NO) == WQHotdogCarrierReady);
    WQCheck(WQHotdogCarrierStateFrom(YES, YES, YES) == WQHotdogCarrierReady);
    WQCheck(WQHotdogCarrierStateFrom(NO, NO, YES) == WQHotdogCarrierUnchecked);
    WQCheck(WQHotdogCarrierStateFrom(NO, YES, YES) == WQHotdogCarrierMissing);
    WQCheck(WQHotdogCarrierStateFrom(NO, NO, NO) == WQHotdogCarrierMissing);
    // The real function: no carrier validated here, and a failed full
    // search is Missing whatever Mobile Documents holds; reset forgets it.
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQHotdogCarrierPref];
    wq_hotdog_reset();
    gHDCarrierSearchFailed = YES;
    WQCheck(wq_hotdog_carrier_state() == WQHotdogCarrierMissing);
    WQCheck(!wq_hotdog_has_carrier());
    wq_hotdog_reset();
    WQCheck(!gHDCarrierSearchFailed);
    WQCheck(wq_hotdog_carrier_state() != WQHotdogCarrierReady);
}

// Review Dec 19: listing names are read like wq_list_each reads them, and
// "." and ".." are left out.
static void TestReadNames(void)
{
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray *made = @[@"plain", @"Cafe\u0301 decomposed", @"日本語", @".hidden"];
    for (NSString *name in made) [@"x" writeToFile:[dir stringByAppendingPathComponent:name] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    DIR *d = opendir(dir.fileSystemRepresentation);
    WQCheck(d != NULL);
    NSUInteger skipped = 99;
    int readError = 99;
    NSArray *names = d ? wq_hd_read_names(d, &skipped, &readError) : @[];
    if (d) closedir(d);
    WQCheck(skipped == 0 && readError == 0);
    WQCheck(names.count == made.count);
    for (NSString *name in made) WQCheck([names containsObject:name] ||
                                         [names containsObject:name.decomposedStringWithCanonicalMapping] ||
                                         [names containsObject:name.precomposedStringWithCanonicalMapping]);
    WQCheck(![names containsObject:@"."] && ![names containsObject:@".."]);
    [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
}

// Review Dec 19: one connection attempt at a time. Callers that arrive
// while one runs wait for it and take its result; a failure isn't retried by
// each of them; a reset makes an attempt's start generation stale.
static void TestConnectSingleFlight(void)
{
    __block _Atomic int attempts = 0;
    __block _Atomic int state = -1;   // what `settled` reports
    int (^settled)(void) = ^int { return atomic_load(&state); };
    __block _Atomic int successes = 0;
    dispatch_apply(8, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t i) {
        (void)i;
        BOOL ok = wq_hd_connect_single(settled, ^BOOL {
            atomic_fetch_add(&attempts, 1);
            usleep(100000);
            atomic_store(&state, 1);
            return YES;
        });
        if (ok) atomic_fetch_add(&successes, 1);
    });
    WQCheck(atomic_load(&attempts) == 1);
    WQCheck(atomic_load(&successes) == 8);

    atomic_store(&attempts, 0);
    atomic_store(&state, -1);
    __block _Atomic int failures = 0;
    dispatch_apply(8, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t i) {
        (void)i;
        BOOL ok = wq_hd_connect_single(settled, ^BOOL {
            atomic_fetch_add(&attempts, 1);
            usleep(100000);
            atomic_store(&state, 0);   // failed; the retry delay applies
            return NO;
        });
        if (!ok) atomic_fetch_add(&failures, 1);
    });
    WQCheck(atomic_load(&attempts) == 1);
    WQCheck(atomic_load(&failures) == 8);

    // An attempt that throws still lets the next one run.
    atomic_store(&state, -1);
    @try { wq_hd_connect_single(settled, ^BOOL { @throw [NSException exceptionWithName:@"t" reason:nil userInfo:nil]; }); }
    @catch (NSException *e) { (void)e; }
    WQCheck(wq_hd_connect_single(settled, ^BOOL { return YES; }));

    uint64_t before = wq_hd_generation();
    wq_hotdog_reset();
    WQCheck(wq_hd_generation() != before);
}

#pragma mark - sandbox token (Facet, GestaltX)

// One token line in the shape sandbox_extension_issue_file returns; the only
// fields the parser reads are the extension class and the path.
static NSString *TokenLine(NSString *cls, NSString *path)
{
    return [NSString stringWithFormat:@"7f3a9c;00;%@;01;01000007;0000000000000002;01;%@", cls, path];
}

static NSString *ReadWriteLine(NSString *path) { return TokenLine(@"com.apple.app-sandbox.read-write", path); }

// Same names as WQHotdog.m's own kMediaRoot and kLibraryRoot would be a
// duplicate definition, hence the Token prefix.
static NSString *const kTokenAppRoot = @"/private/var/mobile/Containers/Data/Application";
static NSString *const kTokenMediaRoot = @"/private/var/mobile/Media";
static NSString *const kTokenLibraryRoot = @"/private/var/mobile/Library";

// The fake consume: a line whose path is in `refused` fails, and consume and
// release calls are counted. Reset by TokenTestTearDown.
static NSUInteger tokenConsumed;
static NSUInteger tokenReleased;
static NSSet<NSString *> *tokenRefused;

static void TokenTestSetUp(NSSet<NSString *> *refused)
{
    tokenConsumed = 0;
    tokenReleased = 0;
    tokenRefused = [refused copy];
    wq_hd_test_consume = ^int64_t(NSString *line) {
        tokenConsumed++;
        return [tokenRefused containsObject:wq_hd_token_path(line)] ? -1 : (int64_t)(100 + tokenConsumed);
    };
    wq_hd_test_release = ^(int64_t handle) { (void)handle; tokenReleased++; };
}

// Leave no state behind for the other tests: no saved lines, no covered
// roots, no fake consume.
static void TokenTestTearDown(void)
{
    wq_hotdog_token_clear();
    wq_hd_test_consume = nil;
    wq_hd_test_release = nil;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kWQHotdogSandboxTokenPref];
}

static NSArray<NSString *> *SavedTokenLines(void)
{
    return [NSUserDefaults.standardUserDefaults arrayForKey:kWQHotdogSandboxTokenPref] ?: @[];
}

static void TestTokenTextSplitting(void)
{
    WQCheck(wq_hd_split_token_text(@"a\nb").count == 2);
    WQCheck(wq_hd_split_token_text(@"a\r\nb\r\n").count == 2);
    WQCheck(([wq_hd_split_token_text(@" a \n\n b ") isEqualToArray:@[@"a", @"b"]]));
    WQCheck(wq_hd_split_token_text(@"").count == 0);
    WQCheck(wq_hd_split_token_text(@" \r\n\t ").count == 0);
}

static void TestTokenPathParsing(void)
{
    WQCheck([wq_hd_token_path(ReadWriteLine(kTokenAppRoot)) isEqualToString:kTokenAppRoot]);
    // The /var spelling is normalized like any other path.
    WQCheck([wq_hd_token_path(ReadWriteLine(@"/var/mobile/Media")) isEqualToString:kTokenMediaRoot]);
    WQCheck(wq_hd_token_path(@"a;b;c") == nil);
    WQCheck(wq_hd_token_path(@"") == nil);
    // A line whose path itself contains ";": the token format has no
    // escaping, so what is taken is the piece after the last ";". Here that
    // piece is "b", which does not start with "/", so nil is returned (none
    // of the three roots Facet and GestaltX issue contains ";").
    WQCheck(wq_hd_token_path(@"a;b;/private/var/a;b") == nil);
    WQCheck([wq_hd_token_path(@"a;b; /private/var/mobile/Media/ ") isEqualToString:kTokenMediaRoot]);
}

static void TestTokenClassDetection(void)
{
    WQCheck(wq_hd_token_read_write(ReadWriteLine(kTokenAppRoot)));
    WQCheck(!wq_hd_token_read_write(TokenLine(@"com.apple.app-sandbox.read", kTokenAppRoot)));
    WQCheck(!wq_hd_token_read_write(TokenLine(@"com.apple.app-sandbox.read-only", kTokenAppRoot)));
    WQCheck(!wq_hd_token_read_write(@"a;b;01;/private/var/mobile"));
}

// A pasted token is accepted for the range hotd0g itself can reach
// (wq_hotdog_supports): /private/var/mobile itself, and paths under
// Containers, Media and Library beneath it, read-write. Facet's and
// GestaltX's helper issues lines for three of those roots (App Data, Media,
// Library); under /private/var/containers hotd0g cannot reach, so it is not
// accepted.
static void TestTokenAcceptance(void)
{
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(kTokenAppRoot)) isEqualToString:kTokenAppRoot]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(kTokenMediaRoot)) isEqualToString:kTokenMediaRoot]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(kTokenLibraryRoot)) isEqualToString:kTokenLibraryRoot]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(@"/var/mobile/Library/Preferences"))
             isEqualToString:@"/private/var/mobile/Library/Preferences"]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine([kTokenAppRoot stringByAppendingPathComponent:@"UUID"]))
             isEqualToString:[kTokenAppRoot stringByAppendingPathComponent:@"UUID"]]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/mobile")) isEqualToString:@"/private/var/mobile"]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/mobile/Containers"))
             isEqualToString:@"/private/var/mobile/Containers"]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/mobile/Containers/Data"))
             isEqualToString:@"/private/var/mobile/Containers/Data"]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/mobile/Containers/Shared/AppGroup/UUID"))
             isEqualToString:@"/private/var/mobile/Containers/Shared/AppGroup/UUID"]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/mobile/Containers/Data/PluginKitPlugin/UUID"))
             isEqualToString:@"/private/var/mobile/Containers/Data/PluginKitPlugin/UUID"]);
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/mobile/Containers/Data/InternalDaemon"))
             isEqualToString:@"/private/var/mobile/Containers/Data/InternalDaemon"]);
    WQCheck(wq_hd_token_acceptable_root(TokenLine(@"com.apple.app-sandbox.read", kTokenAppRoot)) == nil);
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/containers/Data/System")) == nil);
    // The MobileGestalt cache token GestaltX gets for itself is not meant for
    // WQ Files: under /private/var/containers only worse_query can reach;
    // hotd0g cannot.
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches")) == nil);
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/containers/Bundle/Application")) == nil);
    // Under none of hotd0g's roots.
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"/")) == nil);
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"")) == nil);
    WQCheck(wq_hd_token_acceptable_root(@"") == nil);
    // ".." is resolved before the roots are matched, so it cannot be used to
    // climb out of hotd0g's roots: this resolves to
    // /private/var/containers/Data/System.
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine([kTokenAppRoot stringByAppendingPathComponent:@"../../../../containers/Data/System"])) == nil);
    // A ".." that stays inside the range after resolving is accepted: this
    // resolves to /private/var/mobile/Containers, which is inside it.
    WQCheck([wq_hd_token_acceptable_root(ReadWriteLine([kTokenAppRoot stringByAppendingPathComponent:@"../.."]))
             isEqualToString:@"/private/var/mobile/Containers"]);
}

static void TestTokenCoverage(void)
{
    wq_hotdog_token_clear();
    WQCheck(!wq_hotdog_token_covers(kTokenAppRoot));
    WQCheck(!wq_hotdog_token_covers(@"/private/var/mobile/Library/Preferences"));
    WQCheck(!wq_hotdog_token_active());
    WQCheck(wq_hotdog_token_roots().count == 0);

    // Cover Application and Library through a real import (Media is
    // refused). A line whose consume is refused still counts as an accepted
    // line, so accepted is YES.
    TokenTestSetUp([NSSet setWithObject:kTokenMediaRoot]);
    NSString *three = [@[ReadWriteLine(kTokenAppRoot), ReadWriteLine(kTokenMediaRoot), ReadWriteLine(kTokenLibraryRoot)]
                       componentsJoinedByString:@"\n"];
    BOOL accepted = NO;
    NSArray<NSString *> *roots = wq_hotdog_token_import(three, &accepted);
    WQCheck(([roots isEqualToArray:@[kTokenAppRoot, kTokenLibraryRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 3);
    WQCheck(tokenReleased == 0);
    WQCheck(SavedTokenLines().count == 2);
    WQCheck(wq_hotdog_token_saved());
    WQCheck(wq_hotdog_token_active());
    WQCheck(wq_hotdog_token_covers(kTokenAppRoot));
    WQCheck(wq_hotdog_token_covers([kTokenAppRoot stringByAppendingPathComponent:@"0072C909-3063-4578-B0BA-387B4EBBCE06"]));
    WQCheck(wq_hotdog_token_covers(@"/private/var/mobile/Library/Preferences"));
    WQCheck(wq_hotdog_token_covers(@"/var/mobile/Library"));
    WQCheck(wq_hotdog_token_covers(kTokenLibraryRoot));
    WQCheck(!wq_hotdog_token_covers(@"/private/var/mobile/Containers/Data/PluginKitPlugin/UUID"));
    WQCheck(!wq_hotdog_token_covers(@"/private/var/mobile/LibraryEvil"));
    WQCheck(!wq_hotdog_token_covers(kTokenMediaRoot));
    WQCheck(!wq_hotdog_token_covers(@"/private/var/mobile"));

    // Paste the same text again: the roots still covered keep their handle,
    // and only Media, which is not covered, is tried once more (refused
    // again this time); nothing is released.
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    WQCheck(([wq_hotdog_token_import(three, &accepted) isEqualToArray:@[kTokenAppRoot, kTokenLibraryRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1);
    WQCheck(tokenReleased == 0);
    WQCheck(SavedTokenLines().count == 2);
    WQCheck(!wq_hotdog_token_covers(kTokenMediaRoot));

    // A different text within the same boot (Facet or GestaltX activated
    // again) with the same root: Library is not consumed, Application, which
    // the text does not mention, releases its handle, the saved line becomes
    // the one in this text, and Library's original line is no longer kept.
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    NSString *newLibraryLine = TokenLine(@"com.apple.app-sandbox.read-write;02", kTokenLibraryRoot);
    WQCheck(([wq_hotdog_token_import(newLibraryLine, &accepted) isEqualToArray:@[kTokenLibraryRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 0);
    WQCheck(tokenReleased == 1);
    WQCheck([SavedTokenLines() isEqualToArray:@[newLibraryLine]]);
    WQCheck(wq_hotdog_token_covers(kTokenLibraryRoot));
    WQCheck(!wq_hotdog_token_covers(kTokenAppRoot));

    // A text in which every line is invalid changes nothing: accepted is NO.
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = YES;
    WQCheck(([wq_hotdog_token_import(@"not a token\ncom.apple.app-sandbox.read-write;01;/private/var/containers/Data/System", &accepted)
              isEqualToArray:@[kTokenLibraryRoot]]));
    WQCheck(!accepted);
    WQCheck(tokenConsumed == 0);
    WQCheck(tokenReleased == 0);
    WQCheck([SavedTokenLines() isEqualToArray:@[newLibraryLine]]);

    // A line whose root is already covered is not consumed again; the text
    // now brings Media, refused before: Media is consumed, Library keeps its
    // handle, and what is saved is the two lines of the text.
    tokenRefused = [NSSet set];
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    NSString *mediaAndLibrary = [@[ReadWriteLine(kTokenMediaRoot), ReadWriteLine(kTokenLibraryRoot)]
                                 componentsJoinedByString:@"\n"];
    WQCheck(([wq_hotdog_token_import(mediaAndLibrary, &accepted)
              isEqualToArray:@[kTokenLibraryRoot, kTokenMediaRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1);
    WQCheck(tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[ReadWriteLine(kTokenMediaRoot), ReadWriteLine(kTokenLibraryRoot)]]));
    WQCheck(wq_hotdog_token_covers(kTokenMediaRoot));
    WQCheck(wq_hotdog_token_covers(@"/private/var/mobile/Library/Caches"));
    WQCheck(!wq_hotdog_token_covers(kTokenAppRoot));

    // An accepted line whose consume is refused: its root is not covered and
    // nothing is released; its saved line is kept, to be tried at the next
    // launch. New process: neither Library nor Media is covered, and the two
    // saved lines are still there.
    wq_hd_test_forget_token_roots();
    tokenRefused = [NSSet setWithObject:kTokenLibraryRoot];
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    WQCheck(([wq_hotdog_token_import(mediaAndLibrary, &accepted) isEqualToArray:@[kTokenMediaRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 2);
    WQCheck(tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[ReadWriteLine(kTokenMediaRoot), ReadWriteLine(kTokenLibraryRoot)]]));
    WQCheck(!wq_hotdog_token_covers(kTokenLibraryRoot));

    // Library's line is consumed successfully again: both roots are covered
    // again, and the cases below start from this state.
    tokenRefused = [NSSet set];
    tokenConsumed = 0;
    tokenReleased = 0;
    WQCheck(([wq_hotdog_token_import(mediaAndLibrary, NULL) isEqualToArray:@[kTokenLibraryRoot, kTokenMediaRoot]]));
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);

    // New process: the covered roots are gone, the saved lines remain.
    // restore consumes again; a line that fails is saved just the same.
    wq_hd_test_forget_token_roots();
    WQCheck(!wq_hotdog_token_active() && wq_hotdog_token_saved());
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[kTokenLibraryRoot, kTokenMediaRoot]]));
    WQCheck(tokenConsumed == 2);
    // The second call no longer consumes any line.
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[kTokenLibraryRoot, kTokenMediaRoot]]));
    WQCheck(tokenConsumed == 0);
    // Media fails at launch: still saved, not covered. App is covered, so
    // status does not say the token stopped working (WQApps.m and WQHealth.m
    // pass status to the user, and with a root usable that sentence would be
    // untrue).
    tokenRefused = [NSSet setWithObject:kTokenMediaRoot];
    [NSUserDefaults.standardUserDefaults setObject:@[ReadWriteLine(kTokenAppRoot), ReadWriteLine(kTokenMediaRoot)]
                                            forKey:kWQHotdogSandboxTokenPref];
    wq_hd_test_forget_token_roots();
    wq_hotdog_reset();
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[kTokenAppRoot]]));
    WQCheck(tokenConsumed == 2);
    WQCheck(SavedTokenLines().count == 2);
    WQCheck(!wq_hotdog_token_covers(kTokenMediaRoot));
    WQCheck(![wq_hotdog_status() containsString:@"sandbox token no longer works"]);
    // Both saved roots refused: nothing is covered, and status says the token
    // stopped working. The host tests have no localization table, so
    // WQLocalized returns the key itself.
    tokenRefused = [NSSet setWithObjects:kTokenAppRoot, kTokenMediaRoot, nil];
    wq_hd_test_forget_token_roots();
    tokenConsumed = 0;
    WQCheck(wq_hotdog_token_restore().count == 0);
    WQCheck(tokenConsumed == 2);
    WQCheck(SavedTokenLines().count == 2);
    WQCheck([wq_hotdog_status() containsString:@"sandbox token no longer works"]);
    // The next launch refuses Media only: App is covered again, and the
    // cases below start from this state.
    tokenRefused = [NSSet setWithObject:kTokenMediaRoot];
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[kTokenAppRoot]]));
    WQCheck(tokenConsumed == 2);

    // reset (an Access Route change) keeps the token state.
    wq_hotdog_reset();
    WQCheck([wq_hotdog_token_roots() isEqualToArray:@[kTokenAppRoot]]);
    WQCheck(SavedTokenLines().count == 2);

    // clear releases only once, empties the covered roots and deletes the
    // saved lines.
    tokenReleased = 0;
    wq_hotdog_token_clear();
    WQCheck(tokenReleased == 1);
    WQCheck(!wq_hotdog_token_active());
    WQCheck(!wq_hotdog_token_saved());
    WQCheck(![NSUserDefaults.standardUserDefaults objectForKey:kWQHotdogSandboxTokenPref]);
    tokenReleased = 0;
    wq_hotdog_token_clear();
    WQCheck(tokenReleased == 0);
    TokenTestTearDown();
}

// A root whose consume was refused does not count as covered: only a root
// that holds the extension afterwards is covered (this consume succeeded,
// or it already had a handle), so pasting again retries it, and paths under
// it are not treated as granted either (review).
static void TestTokenRefusedImport(void)
{
    wq_hotdog_token_clear();
    NSString *appLine = ReadWriteLine(kTokenAppRoot);
    NSString *mediaLine = ReadWriteLine(kTokenMediaRoot);
    NSString *libraryLine = ReadWriteLine(kTokenLibraryRoot);
    NSString *three = [@[appLine, mediaLine, libraryLine] componentsJoinedByString:@"\n"];
    BOOL accepted = NO;

    // a. Paste three lines from an empty state, Media refused: Application
    // and Library are returned, Media is not covered; its line is not saved
    // (no line had been saved before); there is an accepted line, so
    // accepted is YES.
    TokenTestSetUp([NSSet setWithObject:kTokenMediaRoot]);
    WQCheck(([wq_hotdog_token_import(three, &accepted) isEqualToArray:@[kTokenAppRoot, kTokenLibraryRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 3 && tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[appLine, libraryLine]]));
    WQCheck(wq_hotdog_token_covers(kTokenAppRoot) && wq_hotdog_token_covers(kTokenLibraryRoot));
    WQCheck(!wq_hotdog_token_covers(kTokenMediaRoot));

    // b. Paste the same text once more: Media is not covered, so it is
    // consumed once more (refused again this time); the other two roots keep
    // their handle, and the saved lines are unchanged.
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    WQCheck(([wq_hotdog_token_import(three, &accepted) isEqualToArray:@[kTokenAppRoot, kTokenLibraryRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[appLine, libraryLine]]));
    WQCheck(!wq_hotdog_token_covers(kTokenMediaRoot));
    // This time Media's consume succeeds: all three roots are covered,
    // nothing is released, and the text's three lines are saved.
    tokenRefused = [NSSet set];
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    WQCheck(([wq_hotdog_token_import(three, &accepted)
              isEqualToArray:@[kTokenAppRoot, kTokenLibraryRoot, kTokenMediaRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);
    WQCheck(wq_hotdog_token_covers(kTokenMediaRoot));
    WQCheck(([SavedTokenLines() isEqualToArray:@[appLine, mediaLine, libraryLine]]));

    // c. New process: two lines saved, no handle. Paste a text with only the
    // Application line, and consume is refused: the result is empty, accepted
    // is YES, the two lines the text does not mention are no longer saved,
    // and Application's line is not saved either (it had not been saved
    // before); nothing is released.
    [NSUserDefaults.standardUserDefaults setObject:@[mediaLine, libraryLine] forKey:kWQHotdogSandboxTokenPref];
    wq_hd_test_forget_token_roots();
    tokenRefused = [NSSet setWithObject:kTokenAppRoot];
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    WQCheck(wq_hotdog_token_import(appLine, &accepted).count == 0);
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);
    WQCheck(!wq_hotdog_token_active());
    WQCheck(!wq_hotdog_token_saved());
    WQCheck(SavedTokenLines().count == 0);

    // d. A text with no accepted line at all: accepted is NO, and the saved
    // lines and covered roots are unchanged.
    WQCheck(([wq_hotdog_token_import(libraryLine, NULL) isEqualToArray:@[kTokenLibraryRoot]]));
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = YES;
    WQCheck(([wq_hotdog_token_import(@"not a token\n", &accepted) isEqualToArray:@[kTokenLibraryRoot]]));
    WQCheck(!accepted);
    WQCheck(tokenConsumed == 0 && tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[libraryLine]]));
    WQCheck(wq_hotdog_token_covers(kTokenLibraryRoot));
    TokenTestTearDown();
}

// Roots other than the three Facet and GestaltX issue (all of Containers,
// /private/var/mobile, Shared/AppGroup) go through the same import, restore
// and clear: a line is accepted when its path is inside hotd0g's range
// (wq_hotdog_supports), coverage is decided by comparing path prefixes, so
// an ancestor root covers the App Groups, Extension Data and Internal
// Daemons under it; /private/var/containers is not among them.
static void TestTokenWideRoots(void)
{
    NSString *containers = @"/private/var/mobile/Containers";
    NSString *appGroup = @"/private/var/mobile/Containers/Shared/AppGroup";
    NSString *mobile = @"/private/var/mobile";
    BOOL accepted = NO;

    wq_hotdog_token_clear();
    TokenTestSetUp([NSSet set]);

    // a. A single Containers line: it is returned itself; Application and
    // the containers, App Groups, Extension Data and Internal Daemons under
    // it are all covered; Media, Library and /private/var/containers are not
    // covered.
    WQCheck(([wq_hotdog_token_import(ReadWriteLine(containers), &accepted) isEqualToArray:@[containers]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[ReadWriteLine(containers)]]));
    WQCheck(wq_hotdog_token_covers(containers));
    WQCheck(wq_hotdog_token_covers(kTokenAppRoot));
    WQCheck(wq_hotdog_token_covers([kTokenAppRoot stringByAppendingPathComponent:@"0072C909-3063-4578-B0BA-387B4EBBCE06"]));
    WQCheck(wq_hotdog_token_covers([appGroup stringByAppendingPathComponent:@"UUID"]));
    WQCheck(wq_hotdog_token_covers(@"/private/var/mobile/Containers/Data/PluginKitPlugin/UUID"));
    WQCheck(wq_hotdog_token_covers(@"/private/var/mobile/Containers/Data/InternalDaemon"));
    WQCheck(!wq_hotdog_token_covers(@"/private/var/mobile/Media/DCIM"));
    WQCheck(!wq_hotdog_token_covers(kTokenLibraryRoot));
    WQCheck(!wq_hotdog_token_covers(@"/private/var/containers/Data/System"));
    // clear releases that one handle; afterwards no path is covered.
    tokenReleased = 0;
    wq_hotdog_token_clear();
    WQCheck(tokenReleased == 1);
    WQCheck(wq_hotdog_token_roots().count == 0);
    WQCheck(SavedTokenLines().count == 0);

    // b. A single /private/var/mobile line: it covers itself, Containers,
    // Media and Library; it does not cover the App Bundles under
    // /private/var/containers.
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    WQCheck(([wq_hotdog_token_import(ReadWriteLine(mobile), &accepted) isEqualToArray:@[mobile]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);
    WQCheck(wq_hotdog_token_covers(mobile));
    WQCheck(wq_hotdog_token_covers(containers));
    WQCheck(wq_hotdog_token_covers(kTokenMediaRoot));
    WQCheck(wq_hotdog_token_covers(kTokenLibraryRoot));
    WQCheck(!wq_hotdog_token_covers(@"/private/var/containers/Bundle/Application"));
    wq_hotdog_token_clear();
    WQCheck(wq_hotdog_token_roots().count == 0);

    // c. A parent root and a child root in the same text (Containers and
    // Data/Application): the two paths differ, and the child does not count
    // as covered by the parent, so both lines are consumed; the two roots
    // are returned sorted by compare, two lines are saved, and clear
    // releases two handles.
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    NSString *parentAndChild = [@[ReadWriteLine(containers), ReadWriteLine(kTokenAppRoot)] componentsJoinedByString:@"\n"];
    WQCheck(([wq_hotdog_token_import(parentAndChild, &accepted) isEqualToArray:@[containers, kTokenAppRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 2 && tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[ReadWriteLine(containers), ReadWriteLine(kTokenAppRoot)]]));
    tokenReleased = 0;
    wq_hotdog_token_clear();
    WQCheck(tokenReleased == 2);
    WQCheck(wq_hotdog_token_roots().count == 0);

    // d. A text with only a read-only Containers line: no line is accepted,
    // nothing is consumed and nothing is covered.
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = YES;
    WQCheck(wq_hotdog_token_import(TokenLine(@"com.apple.app-sandbox.read-only", containers), &accepted).count == 0);
    WQCheck(!accepted);
    WQCheck(tokenConsumed == 0 && tokenReleased == 0);
    WQCheck(!wq_hotdog_token_covers(containers));
    WQCheck(SavedTokenLines().count == 0);

    // e. restore: import saves one Shared/AppGroup line (outside the three
    // roots Facet and GestaltX issue), a new process consumes it again
    // afterwards, and AppGroup and the UUID under it are covered; the second
    // call consumes no more.
    tokenConsumed = 0;
    accepted = NO;
    WQCheck(([wq_hotdog_token_import(ReadWriteLine(appGroup), &accepted) isEqualToArray:@[appGroup]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1);
    WQCheck(([SavedTokenLines() isEqualToArray:@[ReadWriteLine(appGroup)]]));
    wq_hd_test_forget_token_roots();
    WQCheck(!wq_hotdog_token_active() && wq_hotdog_token_saved());
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[appGroup]]));
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);
    WQCheck(wq_hotdog_token_covers(appGroup));
    WQCheck(wq_hotdog_token_covers([appGroup stringByAppendingPathComponent:@"UUID"]));
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[appGroup]]));
    WQCheck(tokenConsumed == 0);
    TokenTestTearDown();
}

// import, restore and clear are serialized by wq_hd_token_operation_lock:
// wq_hd_lock is not held during a consume (the main thread's reads are
// answered as usual), and a clear that starts at the same time waits until
// import has written its state back, so the handle import returned is
// released exactly once, and the two sides never act on the same handle
// separately.
// The two operations each run on their own thread; every counter read or
// written across threads is _Atomic.
static void TestTokenOperationsSerialized(void)
{
    wq_hotdog_token_clear();
    __block dispatch_semaphore_t inConsume = dispatch_semaphore_create(0);
    __block dispatch_semaphore_t goOn = dispatch_semaphore_create(0);
    __block _Atomic int coversCalls = 0;
    __block _Atomic int coveredDuringConsume = 0;
    __block _Atomic int consumedHere = 0;
    __block _Atomic int releasedHere = 0;
    __block _Atomic int cleared = 0;
    wq_hd_test_consume = ^int64_t(NSString *line) {
        (void)line;
        int n = atomic_fetch_add(&consumedHere, 1) + 1;
        // Read the state in the middle of a consume: no deadlock, and no
        // old snapshot is written back.
        atomic_fetch_add(&coversCalls, 1);
        atomic_store(&coveredDuringConsume, wq_hotdog_token_covers(kTokenLibraryRoot) ? 1 : 0);
        dispatch_semaphore_signal(inConsume);
        dispatch_semaphore_wait(goOn, DISPATCH_TIME_FOREVER);
        return (int64_t)(200 + n);
    };
    wq_hd_test_release = ^(int64_t handle) { (void)handle; atomic_fetch_add(&releasedHere, 1); };

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        wq_hotdog_token_import(ReadWriteLine(kTokenLibraryRoot), NULL);
    });
    WQCheck(dispatch_semaphore_wait(inConsume, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0);
    // import is stopped inside consume; now clear on another thread, which
    // must wait for import to write its state back.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        wq_hotdog_token_clear();
        atomic_store(&cleared, 1);
    });
    // clear has not started changing state yet (held off by the operation
    // lock): at this moment the root is not covered yet and nothing has
    // been released.
    usleep(20000);
    WQCheck(atomic_load(&cleared) == 0);
    WQCheck(!wq_hotdog_token_active());
    WQCheck(atomic_load(&releasedHere) == 0);
    dispatch_semaphore_signal(goOn);

    // Wait for clear to finish: what it releases is exactly the handle
    // import has just returned, exactly once.
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!atomic_load(&cleared) && [deadline compare:NSDate.date] == NSOrderedDescending) usleep(1000);
    WQCheck(atomic_load(&cleared) == 1);
    WQCheck(atomic_load(&coversCalls) == 1);
    WQCheck(atomic_load(&coveredDuringConsume) == 0);
    WQCheck(atomic_load(&consumedHere) == 1);
    WQCheck(atomic_load(&releasedHere) == 1);
    WQCheck(!wq_hotdog_token_active());
    WQCheck(!wq_hotdog_token_saved());
    wq_hd_test_consume = nil;
    wq_hd_test_release = nil;
    TokenTestTearDown();
}

int main(void)
{
    @autoreleasepool {
        Run("TestLocalCarrierAndRewrite", ^{ TestLocalCarrierAndRewrite(); });
        Run("TestMalformedBookmarks", ^{ TestMalformedBookmarks(); });
        Run("TestFpIdentifierParsing", ^{ TestFpIdentifierParsing(); });
        Run("TestListingReturnsFullPaths", ^{ TestListingReturnsFullPaths(); });
        Run("TestPlainRouteByVersion", ^{ TestPlainRouteByVersion(); });
        Run("TestRoutes", ^{ TestRoutes(); });
        Run("TestCarrierState", ^{ TestCarrierState(); });
        Run("TestReadNames", ^{ TestReadNames(); });
        Run("TestConnectSingleFlight", ^{ TestConnectSingleFlight(); });
        Run("TestTokenTextSplitting", ^{ TestTokenTextSplitting(); });
        Run("TestTokenPathParsing", ^{ TestTokenPathParsing(); });
        Run("TestTokenClassDetection", ^{ TestTokenClassDetection(); });
        Run("TestTokenAcceptance", ^{ TestTokenAcceptance(); });
        Run("TestTokenCoverage", ^{ TestTokenCoverage(); });
        Run("TestTokenRefusedImport", ^{ TestTokenRefusedImport(); });
        Run("TestTokenWideRoots", ^{ TestTokenWideRoots(); });
        Run("TestTokenOperationsSerialized", ^{ TestTokenOperationsSerialized(); });
        if (failures) {
            fprintf(stderr, "WQHotdogTests: %d failure(s)\n", failures);
            return 1;
        }
        puts("WQHotdogTests: all tests passed");
        return 0;
    }
}
