// Durable, app-private scan state. Never stores sandbox tokens or file contents.
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#include <pthread.h>

NS_ASSUME_NONNULL_BEGIN
static inline NSString *WQScanJournalDirectory(void)
{
#ifdef WQ_ACCESS_TESTING
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"scan-journal"];
#else
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [support stringByAppendingPathComponent:@"ScanTasks"];
#endif
}
static inline NSString *WQScanJournalPath(NSString *key)
{
    NSData *data = [key dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *name = [NSMutableString new];
    for (NSUInteger i = 0; i < sizeof(digest); i++) [name appendFormat:@"%02x", digest[i]];
    return [WQScanJournalDirectory() stringByAppendingPathComponent:[name stringByAppendingString:@".plist"]];
}
static inline NSDictionary *_Nullable WQScanJournalLoad(NSString *key)
{
    NSDictionary *envelope = [NSDictionary dictionaryWithContentsOfFile:WQScanJournalPath(key)];
    if (![envelope isKindOfClass:NSDictionary.class] || ![envelope[@"version"] isEqual:@1] ||
        ![envelope[@"key"] isEqual:key] || ![envelope[@"value"] isKindOfClass:NSDictionary.class]) return nil;
    return envelope[@"value"];
}
static inline BOOL WQScanJournalFailed(NSString *key)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:@"WQScanJournalWriteFailed" object:key];
    });
    return NO;
}
static inline BOOL WQScanJournalSave(NSString *key, NSDictionary *value)
{
    // Directory setup once, not on every save. Scan slots save from several
    // threads, so the flag is set under a lock (review Dec 19). A failed
    // write (the folder may have been removed) sets the folder up again and
    // tries once more; a failed setup is tried again by the next save.
    static pthread_mutex_t setup = PTHREAD_MUTEX_INITIALIZER;
    static BOOL ready;
    NSString *directory = WQScanJournalDirectory();
    NSDictionary *envelope = @{@"version": @1, @"key": key, @"value": value};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:envelope format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!data) return WQScanJournalFailed(key);
    for (int attempt = 0; attempt < 2; attempt++) {
        pthread_mutex_lock(&setup);
        if (attempt) ready = NO;
        if (!ready) {
            if (![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES
                                                         attributes:@{NSFilePosixPermissions: @0700} error:nil]) {
                pthread_mutex_unlock(&setup);
                return WQScanJournalFailed(key);
            }
            NSURL *url = [NSURL fileURLWithPath:directory];
            [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
            ready = YES;
        }
        pthread_mutex_unlock(&setup);
        if ([data writeToFile:WQScanJournalPath(key) options:NSDataWritingAtomic error:nil]) return YES;
    }
    return WQScanJournalFailed(key);
}
static inline void WQScanJournalRemove(NSString *key)
{
    [NSFileManager.defaultManager removeItemAtPath:WQScanJournalPath(key) error:nil];
}
// Journals nobody resumed (an app uninstalled mid-measure, a scan never
// reopened): removed at launch once older than `age` seconds. A finished
// scan's result is no such journal: the Apps and Cache Cleaner lists show it
// until the next scan, however long ago that was.
static inline void WQScanJournalPrune(NSTimeInterval age)
{
    NSString *directory = WQScanJournalDirectory();
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil] ?: @[]) {
        if (![name hasSuffix:@".plist"]) continue;
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDate *modified = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
        if (!modified || -modified.timeIntervalSinceNow <= age) continue;
        id envelope = [NSDictionary dictionaryWithContentsOfFile:path];
        id key = [envelope isKindOfClass:NSDictionary.class] ? envelope[@"key"] : nil;
        if ([key isKindOfClass:NSString.class] && [key hasPrefix:@"task-result:"]) continue;
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}
static inline NSDictionary *WQScanEncode(id object, NSArray<NSString *> *keys)
{
    NSMutableDictionary *row = [NSMutableDictionary new];
    for (NSString *key in keys) { id value = [object valueForKey:key]; if (value) row[key] = value; }
    return row;
}
static inline void WQScanDecode(id object, NSDictionary *row, NSArray<NSString *> *strings, NSArray<NSString *> *numbers)
{
    for (NSString *key in strings) if ([row[key] isKindOfClass:NSString.class]) [object setValue:row[key] forKey:key];
    for (NSString *key in numbers) if ([row[key] isKindOfClass:NSNumber.class]) [object setValue:row[key] forKey:key];
}
NS_ASSUME_NONNULL_END
