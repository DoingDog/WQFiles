//
//  WQHotdogTests.m
//  WQ Files regression tests
//
//  Include the implementation so the bookmark serializer can be exercised
//  without an iOS device or an XPC service. No sandbox operation is attempted.
//  sandbox token 的记录逻辑用假的 consume 测试（WQ_HOTDOG_TESTING）。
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

// 按 sandbox_extension_issue_file 返回的形状构造的一行 token；解析器读取的字段只有
// 扩展类和路径。
static NSString *TokenLine(NSString *cls, NSString *path)
{
    return [NSString stringWithFormat:@"7f3a9c;00;%@;01;01000007;0000000000000002;01;%@", cls, path];
}

static NSString *ReadWriteLine(NSString *path) { return TokenLine(@"com.apple.app-sandbox.read-write", path); }

// 与 WQHotdog.m 自己的 kMediaRoot、kLibraryRoot 同名会重复定义，所以带 Token 前缀。
static NSString *const kTokenAppRoot = @"/private/var/mobile/Containers/Data/Application";
static NSString *const kTokenMediaRoot = @"/private/var/mobile/Media";
static NSString *const kTokenLibraryRoot = @"/private/var/mobile/Library";

// 假的 consume：路径在 `refused` 中的行返回失败，并统计 consume 和 release 的调用次数。
// 由 TokenTestTearDown 复位。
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

// 不给其他测试留下任何状态：没有保存的行，没有覆盖的根，没有假的 consume。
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
    // /var 的写法与其他路径一样被规范化。
    WQCheck([wq_hd_token_path(ReadWriteLine(@"/var/mobile/Media")) isEqualToString:kTokenMediaRoot]);
    WQCheck(wq_hd_token_path(@"a;b;c") == nil);
    WQCheck(wq_hd_token_path(@"") == nil);
    // 路径本身含有 ";" 的行：token 格式没有转义，取到的是最后一个 ";" 之后的那一段。这里
    // 那一段是 "b"，不以 "/" 开头，所以返回 nil（Facet 和 GestaltX 签发的三个根都不含 ";"）。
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

// 粘贴的 token 接受的是 hotd0g 自己能到达的范围（wq_hotdog_supports）：/private/var/mobile 本身，
// 以及其下 Containers、Media、Library 之内的路径，read-write。Facet 和 GestaltX 的 helper 为其中
// 的三个根（App Data、Media、Library）签发；/private/var/containers 下 hotd0g 到不了，不接受。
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
    // GestaltX 为自己取到的 MobileGestalt 缓存 token 不是给 WQ Files 的：/private/var/containers 下
    // 只有 worse_query 能到，hotd0g 到不了。
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches")) == nil);
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"/private/var/containers/Bundle/Application")) == nil);
    // 不在 hotd0g 的任何根之下。
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"/")) == nil);
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine(@"")) == nil);
    WQCheck(wq_hd_token_acceptable_root(@"") == nil);
    // ".." 在匹配根之前就被解析，所以无法借它跳出 hotd0g 的根：这里解析成 /private/var/containers/Data/System。
    WQCheck(wq_hd_token_acceptable_root(ReadWriteLine([kTokenAppRoot stringByAppendingPathComponent:@"../../../../containers/Data/System"])) == nil);
    // 解析之后仍在范围之内的 ".." 被接受：这里解析成 /private/var/mobile/Containers，它在其中。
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

    // 通过真实的 import 覆盖 Application 和 Library（Media 被拒绝）。consume 被拒绝的行
    // 也算被接受的行，所以 accepted 为 YES。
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

    // 再次粘贴同一段文本：仍被覆盖的根保留 handle，只有没有被覆盖的 Media 会再试一次
    // （这次仍被拒绝），没有任何 release。
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    WQCheck(([wq_hotdog_token_import(three, &accepted) isEqualToArray:@[kTokenAppRoot, kTokenLibraryRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1);
    WQCheck(tokenReleased == 0);
    WQCheck(SavedTokenLines().count == 2);
    WQCheck(!wq_hotdog_token_covers(kTokenMediaRoot));

    // 同一次开机内换了文本（Facet 或 GestaltX 重新激活）而根相同：Library 不 consume，文本里没有的
    // Application 释放 handle，保存的行换成文本里的这一行，Library 原来的行不再保留。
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

    // 每一行都无效的文本不改动原有状态：accepted 为 NO。
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = YES;
    WQCheck(([wq_hotdog_token_import(@"not a token\ncom.apple.app-sandbox.read-write;01;/private/var/containers/Data/System", &accepted)
              isEqualToArray:@[kTokenLibraryRoot]]));
    WQCheck(!accepted);
    WQCheck(tokenConsumed == 0);
    WQCheck(tokenReleased == 0);
    WQCheck([SavedTokenLines() isEqualToArray:@[newLibraryLine]]);

    // 根已被覆盖的行不重复 consume；文本带上了之前被拒绝的 Media：Media 被消费，Library
    // 保留 handle，保存的是文本里的两行。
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

    // 被接受的行 consume 被拒绝：这个根不被覆盖，也没有 release；它的已保存行保留，下次
    // 启动再试。新进程：Library 和 Media 都未被覆盖，保存的两行还在。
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

    // Library 的行重新 consume 成功：两个根又都被覆盖，后面的用例从这个状态开始。
    tokenRefused = [NSSet set];
    tokenConsumed = 0;
    tokenReleased = 0;
    WQCheck(([wq_hotdog_token_import(mediaAndLibrary, NULL) isEqualToArray:@[kTokenLibraryRoot, kTokenMediaRoot]]));
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);

    // 新进程：覆盖的根消失，保存的行还在。restore 重新 consume；失败的行照样保存。
    wq_hd_test_forget_token_roots();
    WQCheck(!wq_hotdog_token_active() && wq_hotdog_token_saved());
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[kTokenLibraryRoot, kTokenMediaRoot]]));
    WQCheck(tokenConsumed == 2);
    // 第二次调用不再 consume 任何行。
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[kTokenLibraryRoot, kTokenMediaRoot]]));
    WQCheck(tokenConsumed == 0);
    // Media 在启动时失败：仍然保存，不被覆盖。App 被覆盖，所以 status 不说 token 失效
    // （WQApps.m 和 WQHealth.m 把 status 带给用户，有根可用时那句话与事实不符）。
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
    // 两个保存的根都被拒绝：没有任何覆盖，status 说明 token 失效。宿主测试没有本地化表，
    // WQLocalized 返回 key 本身。
    tokenRefused = [NSSet setWithObjects:kTokenAppRoot, kTokenMediaRoot, nil];
    wq_hd_test_forget_token_roots();
    tokenConsumed = 0;
    WQCheck(wq_hotdog_token_restore().count == 0);
    WQCheck(tokenConsumed == 2);
    WQCheck(SavedTokenLines().count == 2);
    WQCheck([wq_hotdog_status() containsString:@"sandbox token no longer works"]);
    // 下一次启动只有 Media 被拒绝：App 重新被覆盖，后面的用例从这个状态开始。
    tokenRefused = [NSSet setWithObject:kTokenMediaRoot];
    tokenConsumed = 0;
    WQCheck(([wq_hotdog_token_restore() isEqualToArray:@[kTokenAppRoot]]));
    WQCheck(tokenConsumed == 2);

    // reset（切换 Access Route）保留 token 状态。
    wq_hotdog_reset();
    WQCheck([wq_hotdog_token_roots() isEqualToArray:@[kTokenAppRoot]]);
    WQCheck(SavedTokenLines().count == 2);

    // clear 只 release 一次，清空覆盖的根，删除保存的行。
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

// consume 被拒绝的根不算被覆盖：之后持有扩展的根才被覆盖（本次 consume 成功，或原来已有
// handle），所以再次粘贴时会重试它，它下面的路径也不会被当作已授权（review）。
static void TestTokenRefusedImport(void)
{
    wq_hotdog_token_clear();
    NSString *appLine = ReadWriteLine(kTokenAppRoot);
    NSString *mediaLine = ReadWriteLine(kTokenMediaRoot);
    NSString *libraryLine = ReadWriteLine(kTokenLibraryRoot);
    NSString *three = [@[appLine, mediaLine, libraryLine] componentsJoinedByString:@"\n"];
    BOOL accepted = NO;

    // a. 空状态下粘贴三行，Media 被拒绝：返回 Application 和 Library，Media 不被覆盖；
    // 它的行不保存（之前没有保存过任何行）；有被接受的行，所以 accepted 为 YES。
    TokenTestSetUp([NSSet setWithObject:kTokenMediaRoot]);
    WQCheck(([wq_hotdog_token_import(three, &accepted) isEqualToArray:@[kTokenAppRoot, kTokenLibraryRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 3 && tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[appLine, libraryLine]]));
    WQCheck(wq_hotdog_token_covers(kTokenAppRoot) && wq_hotdog_token_covers(kTokenLibraryRoot));
    WQCheck(!wq_hotdog_token_covers(kTokenMediaRoot));

    // b. 同样的文本再粘贴一次：Media 没有被覆盖，所以再 consume 一次（这次仍被拒绝），
    // 另外两个根保留 handle，保存的行不变。
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = NO;
    WQCheck(([wq_hotdog_token_import(three, &accepted) isEqualToArray:@[kTokenAppRoot, kTokenLibraryRoot]]));
    WQCheck(accepted);
    WQCheck(tokenConsumed == 1 && tokenReleased == 0);
    WQCheck(([SavedTokenLines() isEqualToArray:@[appLine, libraryLine]]));
    WQCheck(!wq_hotdog_token_covers(kTokenMediaRoot));
    // Media 这次 consume 成功：三个根都被覆盖，没有任何 release，保存文本的三行。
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

    // c. 新进程：保存了两行，没有 handle。粘贴只有 Application 一行的文本，consume 被拒绝：
    // 返回空，accepted 为 YES，文本没有提到的两行不再保存，Application 的行也不保存（它
    // 之前没有保存过），没有任何 release。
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

    // d. 没有任何被接受的行的文本：accepted 为 NO，保存的行和覆盖的根都不变。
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

// Facet 和 GestaltX 的三个根之外的根（整个 Containers、/private/var/mobile、Shared/AppGroup）
// 由同一套 import、restore、clear 处理：一行被接受的条件是路径在 hotd0g 的范围之内
// （wq_hotdog_supports），覆盖判定按路径前缀比较，所以祖先根覆盖它之下的 App Groups、
// Extension Data 和 Internal Daemons；/private/var/containers 不在其中。
static void TestTokenWideRoots(void)
{
    NSString *containers = @"/private/var/mobile/Containers";
    NSString *appGroup = @"/private/var/mobile/Containers/Shared/AppGroup";
    NSString *mobile = @"/private/var/mobile";
    BOOL accepted = NO;

    wq_hotdog_token_clear();
    TokenTestSetUp([NSSet set]);

    // a. 只有一行 Containers：返回它自己；Application 及其下的容器、App Groups、Extension
    // Data、Internal Daemons 都被覆盖；Media、Library 和 /private/var/containers 不被覆盖。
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
    // clear 释放这一个 handle，之后不覆盖任何路径。
    tokenReleased = 0;
    wq_hotdog_token_clear();
    WQCheck(tokenReleased == 1);
    WQCheck(wq_hotdog_token_roots().count == 0);
    WQCheck(SavedTokenLines().count == 0);

    // b. 只有一行 /private/var/mobile：覆盖它自己、Containers、Media、Library；不覆盖
    // /private/var/containers 下的 App Bundles。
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

    // c. 父根和子根在同一段文本里（Containers 和 Data/Application）：两个路径不相同，子根不算
    // 已被父根覆盖，所以两行都被 consume；返回按 compare 排序的两个根，保存两行；clear 释放
    // 两个 handle。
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

    // d. 文本只有 Containers 的 read-only 一行：没有一行被接受，什么都不 consume，什么都不覆盖。
    tokenConsumed = 0;
    tokenReleased = 0;
    accepted = YES;
    WQCheck(wq_hotdog_token_import(TokenLine(@"com.apple.app-sandbox.read-only", containers), &accepted).count == 0);
    WQCheck(!accepted);
    WQCheck(tokenConsumed == 0 && tokenReleased == 0);
    WQCheck(!wq_hotdog_token_covers(containers));
    WQCheck(SavedTokenLines().count == 0);

    // e. restore：经 import 保存一行 Shared/AppGroup（在 Facet 和 GestaltX 的三个根之外），新进程
    // 之后重新 consume 它，AppGroup 及其下的 UUID 被覆盖；第二次调用不再 consume。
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

// import、restore、clear 由 wq_hd_token_operation_lock 串行化：consume 期间不持有
// wq_hd_lock（主线程的读取照常回答），同时开始的 clear 等 import 写回之后才清，所以
// import 返回的 handle 被 release 恰好一次，不会两边各自处理同一个 handle。
// 两个操作各在自己的线程上，跨线程读写的计数都是 _Atomic。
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
        // 在 consume 的中途读取状态：没有死锁，也没有把旧快照写回。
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
    // import 正停在 consume 上；现在另一个线程 clear，它必须等 import 写回。
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        wq_hotdog_token_clear();
        atomic_store(&cleared, 1);
    });
    // clear 还没开始改状态（被操作锁挡住）：此刻根尚未覆盖，也没有 release。
    usleep(20000);
    WQCheck(atomic_load(&cleared) == 0);
    WQCheck(!wq_hotdog_token_active());
    WQCheck(atomic_load(&releasedHere) == 0);
    dispatch_semaphore_signal(goOn);

    // 等 clear 结束：它释放的正是 import 刚返回的那个 handle，恰好一次。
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
