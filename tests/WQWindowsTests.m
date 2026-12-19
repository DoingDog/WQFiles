//
//  WQWindowsTests.m
//  WQ Files regression tests: the Home tab's windows (#121).
//
#import <Foundation/Foundation.h>
#import "WQWindows.h"

static int failures;
#define WQCheck(condition) do { \
    if (!(condition)) { fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #condition); failures++; } \
} while (0)

static NSDictionary *folder(NSString *path) { return @{ @"path": path, @"title": path.lastPathComponent, @"readOnly": @NO }; }

static void TestStartsWithOneWindow(void)
{
    for (id saved in @[[NSNull null], @"x", @{}, @{ @"windows": @"x" }, @{ @"windows": @[@1, @"y"] }]) {
        WQWindowList *list = [[WQWindowList alloc] initWithSaved:saved];
        WQCheck(list.windows.count == 1 && list.current == 0 && list.currentWindow.folders.count == 0);
    }
    WQCheck([[WQWindowList alloc] initWithSaved:nil].windows.count == 1);
}

static void TestSavedFormRoundTrip(void)
{
    WQWindowList *list = [[WQWindowList alloc] initWithSaved:nil];
    list.currentWindow.folders = @[folder(@"/var/mobile"), folder(@"/var/mobile/Library")];
    WQWindowRecord *second = [list addWindowWithFolders:@[folder(@"/private/var/tmp")]];
    WQCheck(list.windows.count == 2 && list.currentWindow == second && list.current == 1);
    // Through the property list form user defaults keep.
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:list.savedForm format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    id read = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
    WQWindowList *again = [[WQWindowList alloc] initWithSaved:read];
    WQCheck(again.windows.count == 2 && again.current == 1);
    WQCheck([again.windows[0].folders isEqual:list.windows[0].folders]);
    WQCheck([again.currentWindow.identifier isEqualToString:second.identifier]);
    WQCheck([again.recentlyUsed.firstObject isEqual:again.currentWindow]);
}

static void TestBadEntriesAreDropped(void)
{
    WQWindowList *list = [[WQWindowList alloc] initWithSaved:@{ @"current": @7, @"windows": @[
        @{ @"id": @"a", @"folders": @[@{ @"path": @"relative" }, @{ @"path": @"/ok", @"readOnly": @"yes" }, @3] },
        @{ @"id": @"a", @"folders": @"x" } ] }];
    WQCheck(list.windows.count == 2 && list.current == 0);   // out of range: the first
    WQCheck(list.windows[0].folders.count == 1 && [list.windows[0].folders[0][@"path"] isEqualToString:@"/ok"]);
    WQCheck([list.windows[0].folders[0][@"title"] isEqualToString:@"ok"] && ![list.windows[0].folders[0][@"readOnly"] boolValue]);
    WQCheck(![list.windows[0].identifier isEqualToString:list.windows[1].identifier]);   // a repeated id is replaced
}

static void TestLimit(void)
{
    WQWindowList *list = [[WQWindowList alloc] initWithSaved:nil];
    while ([list addWindowWithFolders:@[]]) {}
    WQCheck(list.windows.count == WQWindowLimit);
    NSMutableArray *many = [NSMutableArray new];
    for (NSUInteger i = 0; i < WQWindowLimit + 5; i++) [many addObject:@{ @"folders": @[] }];
    WQCheck([[WQWindowList alloc] initWithSaved:@{ @"windows": many }].windows.count == WQWindowLimit);
}

static void TestNewWindowGoesNextToCurrent(void)
{
    WQWindowList *list = [[WQWindowList alloc] initWithSaved:nil];
    WQWindowRecord *a = list.currentWindow, *b = [list addWindowWithFolders:@[]], *c = [list addWindowWithFolders:@[]];
    [list selectWindow:a];
    WQWindowRecord *d = [list addWindowWithFolders:@[]];
    WQCheck([list.windows isEqualToArray:(@[a, d, b, c])]);
}

static void TestClosing(void)
{
    WQWindowList *list = [[WQWindowList alloc] initWithSaved:nil];
    WQWindowRecord *a = list.currentWindow, *b = [list addWindowWithFolders:@[]], *c = [list addWindowWithFolders:@[]];
    [list selectWindow:a];
    [list selectWindow:c];   // used: c, a, b
    WQCheck([list.recentlyUsed isEqualToArray:(@[c, a, b])]);
    // Closing the one in front brings the one used before it.
    WQCheck([list closeWindow:c] == a && list.currentWindow == a);
    // Closing another keeps the one in front.
    WQCheck([list closeWindow:b] == a && list.currentWindow == a && list.current == 0);
    // The last one leaves a new empty window.
    a.folders = @[folder(@"/x")];
    WQWindowRecord *empty = [list closeWindow:a];
    WQCheck(list.windows.count == 1 && empty != a && empty.folders.count == 0 && list.currentWindow == empty);
}

static void TestMissingFoldersCutTheStack(void)
{
    NSArray *folders = @[folder(@"/a"), folder(@"/a/b"), folder(@"/a/b/c")];
    NSArray *kept = WQWindowFoldersExisting(folders, ^BOOL(NSString *path) { return ![path isEqualToString:@"/a/b"]; });
    WQCheck(kept.count == 1 && [kept[0][@"path"] isEqualToString:@"/a"]);
    WQCheck(WQWindowFoldersExisting(folders, ^BOOL(NSString *__unused path) { return YES; }).count == 3);
}

// Apps, Clean and Backups opened in a window are kept with it; unknown
// tools are dropped, and a tool never cuts the stack.
static void TestToolScreens(void)
{
    WQCheck([WQWindowFolderEntry(@{ @"screen": @"apps" }) isEqual:(@{ @"screen": @"apps" })]);
    WQCheck(WQWindowFolderEntry(@{ @"screen": @"clean", @"path": @"/x" })[@"path"] == nil);
    WQCheck(WQWindowFolderEntry(@{ @"screen": @"terminal" }) == nil);
    WQCheck(WQWindowFolderEntry(@{ @"screen": @5 }) == nil);
    NSArray *stack = @[@{ @"screen": @"apps" }, folder(@"/c/app"), folder(@"/c/app/Library")];
    WQWindowList *list = [[WQWindowList alloc] initWithSaved:nil];
    [list addWindowWithFolders:stack];
    WQWindowList *again = [[WQWindowList alloc] initWithSaved:list.savedForm];
    WQCheck([again.currentWindow.folders isEqualToArray:stack]);
    NSArray *kept = WQWindowFoldersExisting(stack, ^BOOL(NSString *path) { return ![path hasSuffix:@"Library"]; });
    WQCheck(kept.count == 2 && [kept[0][@"screen"] isEqualToString:@"apps"]);
}

static void TestTitleKeys(void)
{
    // Review of build 142 (A2): a built-in place keeps its key; an unknown
    // key is dropped, so a saved string never becomes a lookup.
    NSDictionary *builtin = WQWindowFolderEntry(@{ @"path": @"/private/var/mobile/Containers/Data/Application", @"title": @"App Data", @"titleKey": @"App Data" });
    WQCheck([builtin[@"titleKey"] isEqualToString:@"App Data"]);
    WQCheck(WQWindowFolderEntry(@{ @"path": @"/x", @"title": @"x", @"titleKey": @"Delete Everything" })[@"titleKey"] == nil);
    WQCheck(WQWindowFolderEntry(@{ @"path": @"/x", @"title": @"x", @"titleKey": @5 })[@"titleKey"] == nil);
    WQCheck(WQWindowFolderEntry(@{ @"path": @"/x", @"title": @"x" })[@"titleKey"] == nil);
    WQWindowList *list = [[WQWindowList alloc] initWithSaved:nil];
    [list addWindowWithFolders:@[builtin]];
    WQWindowList *again = [[WQWindowList alloc] initWithSaved:list.savedForm];
    WQCheck([again.currentWindow.folders.firstObject[@"titleKey"] isEqualToString:@"App Data"]);
}

static void TestTabsPerWindow(void)
{
    WQWindowList *list = [[WQWindowList alloc] initWithSaved:nil];
    WQWindowRecord *window = list.currentWindow;
    WQCheck(window.tab == 0 && window.frontEntry == nil && [window foldersForTab:2].count == 0);
    window.tab = 2;
    WQCheck([window.frontEntry isEqual:(@{ @"screen": @"clean" })]);   // the tool's start screen
    [window setFolders:@[folder(@"/c/WhatsApp")] forTab:2];
    window.folders = @[folder(@"/home")];
    WQCheck([window.frontEntry[@"path"] isEqualToString:@"/c/WhatsApp"]);
    window.tab = 9;
    WQCheck(window.tab == 0);
    window.tab = 2;
    // Saved and read back, every tab and the selected one.
    WQWindowList *again = [[WQWindowList alloc] initWithSaved:list.savedForm];
    WQWindowRecord *back = again.currentWindow;
    WQCheck(back.tab == 2 && [[back foldersForTab:2] isEqualToArray:(@[folder(@"/c/WhatsApp")])]
            && [back.folders isEqualToArray:(@[folder(@"/home")])] && [back foldersForTab:1].count == 0);
    // A copy is its own: changing it leaves the source as it was.
    WQWindowRecord *copy = [again addWindowCopying:back];
    WQCheck(copy != back && copy.tab == 2 && [[copy foldersForTab:2] isEqualToArray:[back foldersForTab:2]]);
    [copy setFolders:@[] forTab:2];
    copy.tab = 1;
    WQCheck(back.tab == 2 && [back foldersForTab:2].count == 1 && [copy.frontEntry isEqual:(@{ @"screen": @"apps" })]);
    // Saved before tabs existed: Home only, Home selected.
    WQWindowList *old = [[WQWindowList alloc] initWithSaved:@{ @"windows": @[@{ @"id": @"A", @"folders": @[folder(@"/a")] }], @"current": @0 }];
    WQCheck(old.currentWindow.tab == 0 && old.currentWindow.folders.count == 1 && [old.currentWindow foldersForTab:3].count == 0);
    // Bad tab values and entries.
    WQWindowList *bad = [[WQWindowList alloc] initWithSaved:@{ @"windows": @[@{ @"id": @"B", @"tab": @"x", @"tabs": @[@5, @[@{ @"path": @"rel" }, folder(@"/ok")]] }] }];
    WQCheck(bad.currentWindow.tab == 0 && [bad.currentWindow foldersForTab:1].count == 0 && [bad.currentWindow foldersForTab:2].count == 1);
}

int main(void)
{
    @autoreleasepool {
        TestStartsWithOneWindow();
        TestSavedFormRoundTrip();
        TestBadEntriesAreDropped();
        TestLimit();
        TestNewWindowGoesNextToCurrent();
        TestClosing();
        TestMissingFoldersCutTheStack();
        TestToolScreens();
        TestTabsPerWindow();
        TestTitleKeys();
        if (failures) { fprintf(stderr, "WQWindowsTests: %d failure(s)\n", failures); return 1; }
        printf("WQWindowsTests: passed\n");
    }
    return 0;
}
