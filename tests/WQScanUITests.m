// Runs real UIKit controllers against an application-owned task with fixture
// results. No sandbox exploit, real app-container scan or destructive action.
#import <UIKit/UIKit.h>
#import "../WQApps.h"
#import "../WQCache.h"
#import "../WQScanTask.h"
#import "../WQUI.h"
#import "../WQAccess.h"
#import "../WQDir.h"
#import "../WQWindows.h"
#import <objc/message.h>
#include <sys/stat.h>

UITabBarController *wq_windows_testing_tabs(BOOL atLaunch);

static void mark(NSString *name)
{
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [NSFileManager.defaultManager createDirectoryAtPath:documents withIntermediateDirectories:YES attributes:nil error:nil];
    [@"ok" writeToFile:[documents stringByAppendingPathComponent:name] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSLog(@"TEST: %@", name);
}
static void require(BOOL condition, NSString *name)
{
    if (!condition) { mark([@"FAIL-" stringByAppendingString:name]); exit(1); }   // no crash report
    NSLog(@"PASS: %@", name);
}
static NSDictionary *result(void)
{
    return @{@"rows": @[@{@"name": @"Fixture", @"containerPath": @"/fixture", @"container": @"/fixture",
                          @"limited": @YES, @"bytes": @123, @"cacheBytes": @123},
                        // A folder added to the Cache Cleaner from Files.
                        @{@"name": @"Fixture", @"bundleID": @"com.example.fixture", @"containerPath": @"/fixture",
                          @"customRelative": @"Library/Fixture", @"customAutoSelect": @YES, @"cacheBytes": @7,
                          @"records": @[@{@"path": @"/fixture/Library/Fixture", @"relativePath": @"Library/Fixture"}]}],
             @"note": @"", @"complete": @YES};
}
@interface TestScene : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@property UITabBarController *tabs;
@property WQScanTask *appsTask, *cleanTask;
@property NSUInteger appsGeneration, cleanGeneration;
@property BOOL waitingForBackground;
@end
@implementation TestScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
    (void)session; (void)options;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
    if ([arguments containsObject:@"windows"] || [arguments containsObject:@"windows-relaunch"]) {
        [self runWindowsTest:[arguments containsObject:@"windows-relaunch"]];
        return;
    }
    if ([arguments containsObject:@"minimal-home"]) {
        // For the screenshot: Home in Minimal with Favorites as rows (issue #123).
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSMutableArray *favorites = [NSMutableArray new];
        for (NSString *name in @[@"AirDrop", @"Downloads", @"Projects"]) {
            NSString *dir = [documents stringByAppendingPathComponent:name];
            [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            [favorites addObject:@{ @"path": dir, @"title": name, @"readOnly": @NO }];
        }
        [NSUserDefaults.standardUserDefaults setObject:favorites forKey:@"WQFavorites"];
        [NSUserDefaults.standardUserDefaults setInteger:2 forKey:@"WQHomeLayout"];
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WQFavoritesOnTop"];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:WQWindowsDefaultsKey];
        self.tabs = wq_windows_testing_tabs(NO);
        self.window.rootViewController = self.tabs;
        [self.window makeKeyAndVisible];
        after(1.5, ^{
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQHomeLayout"];
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQFavorites"];
            [NSUserDefaults.standardUserDefaults removeObjectForKey:@"WQFavoritesOnTop"];
            mark(@"minimal-home-shown");
        });
        return;
    }
    (void)wq_scan_queue();
    wq_cache_custom_target_add(@"com.example.fixture", @"Fixture", @"/fixture", @"Library/Fixture", NO, YES);
    // The app's own entry point installs this; the fixture has its own main.
    wq_scan_lifecycle_install(NULL);
    self.appsTask = [WQScanTask taskNamed:@"apps"];
    self.cleanTask = [WQScanTask taskNamed:@"clean"];
    BOOL recovery = [NSProcessInfo.processInfo.arguments containsObject:@"recover"];
    if (recovery) {
        require(self.cleanTask.interrupted, @"interrupted-job-found-after-termination");
        require(self.cleanTask.result != nil, @"previous-result-survived-termination");
        NSString *identifier = self.cleanTask.identifier;
        self.cleanGeneration = [self.cleanTask beginFresh:NO cancel:^{}];
        require([identifier isEqual:self.cleanTask.identifier], @"same-job-resumed");
    } else {
        self.appsGeneration = [self.appsTask beginFresh:YES cancel:^{}];
        self.cleanGeneration = [self.cleanTask beginFresh:YES cancel:^{}];
    }
    self.tabs = [UITabBarController new];
    self.tabs.viewControllers = @[[[UINavigationController alloc] initWithRootViewController:[UIViewController new]],
        [[UINavigationController alloc] initWithRootViewController:[[WQAppsViewController alloc] initRestoringBundleID:@"com.example.fixture"]],
        [[UINavigationController alloc] initWithRootViewController:[WQCacheCleanerViewController new]],
        [[UINavigationController alloc] initWithRootViewController:[UIViewController new]]];
    self.window.rootViewController = self.tabs;
    [self.window makeKeyAndVisible];
    __weak TestScene *weakSelf = self;
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *__unused note) {
        TestScene *self = weakSelf;
        if (!self.waitingForBackground) return;
        require(self.cleanTask.paused && self.cleanTask.running, @"background-pauses-without-cancelling");
        mark(@"background-paused");
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *__unused note) {
        TestScene *self = weakSelf;
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (!self.waitingForBackground || ![NSFileManager.defaultManager fileExistsAtPath:[documents stringByAppendingPathComponent:@"background-paused"]]) return;
        require(!self.cleanTask.paused && self.cleanTask.running, @"foreground-keeps-same-job");
        self.waitingForBackground = NO;
        [self.cleanTask finish:result() generation:self.cleanGeneration];
        [self.cleanTask beginFresh:YES cancel:^{}];
        mark(@"ready-to-terminate");
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (recovery) {
            [self.cleanTask finish:result() generation:self.cleanGeneration];
            self.tabs.selectedIndex = 2;
            WQCacheCleanerViewController *clean = (id)((UINavigationController *)self.tabs.selectedViewController).topViewController;
            [clean loadViewIfNeeded];
            require([[clean valueForKey:@"items"] count] == 2, @"recovered-result-displayed");
            mark(@"recovery-passed");
        } else [self checkIOYield];
    });
}
- (void)checkIOYield
{
    NSString *base = [NSTemporaryDirectory() stringByAppendingPathComponent:@"yield-fixture"];
    [NSFileManager.defaultManager removeItemAtPath:base error:nil];
    // Sizes count space on disk (#110): the expectation is what the files
    // take, as the filesystem reports it, not their 20 bytes of content.
    unsigned long long expected = 0;
    for (int i = 0; i < 20; i++) {
        NSString *dir = [base stringByAppendingPathComponent:[NSString stringWithFormat:@"%d", i]];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *file = [dir stringByAppendingPathComponent:@"file"];
        [@"x" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
        struct stat st;
        if (lstat(file.fileSystemRepresentation, &st) == 0) expected += (unsigned long long)st.st_blocks * 512;
    }
    dispatch_async(wq_scan_queue(), ^{
        __block NSUInteger steps = 0;
        __block BOOL foregroundRan = NO, yielded = NO;
        unsigned long long bytes = 0;
        WQMeasureResult measured = wq_measure_tree_resumable(base, @"ui-fixture", NSUUID.UUID.UUIDString, nil, &bytes, ^(void (^work)(void)) {
            wq_scan_read(^{
                steps++;
                if (steps > 2 && foregroundRan) yielded = YES;
                work();
            });
            if (steps == 2) dispatch_async(wq_io(), ^{ foregroundRan = YES; });
        });
        dispatch_async(dispatch_get_main_queue(), ^{
            if (bytes != expected) NSLog(@"measured %llu bytes, expected %llu", bytes, expected);
            require(measured == WQMeasureResultKnown && bytes == expected, @"real-resumable-measurement-finishes");
            require(yielded, @"foreground-io-runs-between-scan-directories");
            [self switchTab:0];
        });
    });
}
- (void)switchTab:(NSUInteger)step
{
    if (step < 12) {
        self.tabs.selectedIndex = step % 4;
        require(self.appsTask.running && self.cleanTask.running, @"tab-switch-keeps-tasks-running");
        require(self.appsTask.generation == self.appsGeneration && self.cleanTask.generation == self.cleanGeneration, @"tab-switch-does-not-restart");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self switchTab:step + 1]; });
        return;
    }
    WQAppsViewController *apps = (id)((UINavigationController *)self.tabs.viewControllers[1]).topViewController;
    // During a transition a covered controller can still be in the window.
    // Keep that state until the asynchronous backup refresh has also completed.
    [self.window addSubview:apps.view];
    require(apps.view.window != nil && self.tabs.selectedIndex != 1, @"covered-apps-still-attached-to-window");
    [self.appsTask finish:result() generation:self.appsGeneration];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        require(![[apps valueForKey:@"refreshingBackups"] boolValue], @"backup-refresh-completed-before-visibility-check");
        require([[apps valueForKey:@"restoreBundleID"] isEqual:@"com.example.fixture"], @"covered-apps-retains-pending-restore");
        [apps.view removeFromSuperview];
        [self checkRebuiltScreen];
    });
}
- (void)checkRebuiltScreen
{
    [self.cleanTask finish:result() generation:self.cleanGeneration];
    // Rebuild a screen: it must render saved results without starting a worker.
    WQCacheCleanerViewController *replacement = [WQCacheCleanerViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:replacement];
    self.tabs.viewControllers = @[nav];
    self.tabs.selectedIndex = 0;
    [replacement loadViewIfNeeded];
    require(!self.cleanTask.running && self.cleanTask.generation == self.cleanGeneration, @"rebuilt-screen-does-not-rescan");
    require([[replacement valueForKey:@"items"] count] == 2, @"rebuilt-screen-renders-results");
    require(replacement.navigationItem.prompt.length > 0, @"result-timestamp-visible");
    // A clean scan's empty note doesn't blank the selection summary.
    require([replacement valueForKey:@"status"] == nil, @"empty-note-keeps-summary");
    // Select Automatically off takes back the automatic selection, on this
    // screen and on a second Cleaner (review of build 142).
    WQCacheCleanerViewController *second = [WQCacheCleanerViewController new];
    [second loadViewIfNeeded];
    [second viewWillAppear:NO];
    id custom = nil;
    for (id it in [replacement valueForKey:@"items"]) if ([it valueForKey:@"customRelative"]) custom = it;
    [custom setValue:@YES forKey:@"selected"];
    require(custom && [[custom valueForKey:@"customAutoSelect"] boolValue], @"custom-target-auto-selected");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [replacement performSelector:NSSelectorFromString(@"toggleAutoSelect:") withObject:custom];
    NSArray *selected = [replacement performSelector:NSSelectorFromString(@"selectedItems")];
#pragma clang diagnostic pop
    require(![[custom valueForKey:@"selected"] boolValue] && ![[custom valueForKey:@"customAutoSelect"] boolValue]
            && ![selected containsObject:custom], @"auto-select-off-unselects");
    id other = nil;
    for (id it in [second valueForKey:@"items"]) if ([it valueForKey:@"customRelative"]) other = it;
    require(!other || ![[other valueForKey:@"customAutoSelect"] boolValue], @"auto-select-off-reaches-other-cleaner");
    // Removed from Files: the row goes at once, and a restored result
    // doesn't bring it back (review de650ed).
    wq_cache_custom_target_remove(@"com.example.fixture", @"Library/Fixture");
    require([[replacement valueForKey:@"items"] count] == 1, @"removed-custom-target-leaves-screen");
    WQCacheCleanerViewController *fresh = [WQCacheCleanerViewController new];
    [fresh loadViewIfNeeded];
    [fresh viewWillAppear:NO];
    require([[fresh valueForKey:@"items"] count] == 1, @"removed-custom-target-not-restored");
    wq_cache_custom_target_add(@"com.example.fixture", @"Fixture", @"/fixture", @"Library/Fixture", NO, YES);
    require([[replacement valueForKey:@"items"] count] == 1, @"re-added-target-waits-for-a-scan");
    self.cleanGeneration = [self.cleanTask beginFresh:YES cancel:^{}];
    NSString *identifier = self.cleanTask.identifier;
    [self.cleanTask pause];
    require(self.cleanTask.userPaused && !self.cleanTask.running, @"explicit-pause-keeps-job");
    require([replacement.navigationItem.rightBarButtonItems.firstObject.title isEqual:@"Resume Scan"], @"resume-control-visible");
    self.cleanGeneration = [self.cleanTask beginFresh:NO cancel:^{}];
    require([identifier isEqual:self.cleanTask.identifier], @"explicit-resume-keeps-checkpoints");
    self.waitingForBackground = YES;
    mark(@"ready-for-background");
}

// Windows (#121): the real tabs and Home screens, folders in the app's own
// Documents. First launch: open, stack, switch and close windows through the
// Windows button and switcher. Relaunch: the window in front comes back,
// cut where a folder is gone.
static void after(double seconds, dispatch_block_t block)
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}
static WQWindowList *savedWindows(void)
{
    return [[WQWindowList alloc] initWithSaved:[NSUserDefaults.standardUserDefaults objectForKey:WQWindowsDefaultsKey]];
}
static NSArray<NSString *> *folderTitles(UITabBarController *tabs)
{
    NSMutableArray *titles = [NSMutableArray new];
    for (UIViewController *vc in ((UINavigationController *)tabs.viewControllers.firstObject).viewControllers)
        if ([vc isKindOfClass:WQDirViewController.class]) [titles addObject:vc.title ?: @""];
    return titles;
}
static UIBarButtonItem *windowsButtonOn(UIViewController *top)
{
    for (UIBarButtonItem *item in [top.navigationItem.leftBarButtonItems ?: @[] arrayByAddingObjectsFromArray:top.navigationItem.rightBarButtonItems ?: @[]])
        if ([item.accessibilityLabel isEqualToString:@"Windows"]) return item;
    return nil;
}
static UIBarButtonItem *windowsButton(UITabBarController *tabs)
{
    return windowsButtonOn(((UINavigationController *)tabs.selectedViewController).topViewController);
}
// A tap on a tab: selected, and the window told.
static void selectTab(UITabBarController *tabs, NSUInteger index)
{
    tabs.selectedIndex = index;
    [tabs.delegate tabBarController:tabs didSelectViewController:tabs.selectedViewController];
}
static UICollectionViewController *openSwitcher(UITabBarController *tabs)
{
    UIBarButtonItem *button = windowsButton(tabs);
    require(button != nil, @"windows-button-shown");
    [UIApplication.sharedApplication sendAction:button.action to:button.target from:button forEvent:nil];
    return nil;
}
static UICollectionViewController *shownSwitcher(UITabBarController *tabs)
{
    UINavigationController *sheet = (UINavigationController *)tabs.presentedViewController;
    require([sheet isKindOfClass:UINavigationController.class] && [sheet.topViewController isKindOfClass:UICollectionViewController.class], @"switcher-presented");
    UICollectionViewController *switcher = (UICollectionViewController *)sheet.topViewController;
    [switcher.collectionView layoutIfNeeded];
    return switcher;
}

- (void)runWindowsTest:(BOOL)relaunch
{
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *a = [documents stringByAppendingPathComponent:@"WindowA"], *inner = [a stringByAppendingPathComponent:@"Inner"];
    NSString *b = [documents stringByAppendingPathComponent:@"WindowB"];
    if (!relaunch) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:WQWindowsDefaultsKey];
        // Upgraded from a build before windows: only the last folder is saved.
        [NSUserDefaults.standardUserDefaults setObject:@{ @"path": b, @"title": @"Legacy", @"readOnly": @NO } forKey:@"WQLastFolder"];
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"WQRestoreWindows"];   // Settings → Restore Windows
        for (NSString *dir in @[inner, b]) [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    self.tabs = wq_windows_testing_tabs(relaunch);
    self.window.rootViewController = self.tabs;
    [self.window makeKeyAndVisible];
    UITabBarController *tabs = self.tabs;
    if (relaunch) {
        after(0.8, ^{
            require(folderTitles(tabs).count == 0 && [[savedWindows().currentWindow.folders valueForKey:@"path"] isEqual:(@[a, inner])],
                    @"launch-keeps-saved-folders-until-reopen");
            // Gone since: the window comes back up to its parent.
            [NSFileManager.defaultManager removeItemAtPath:inner error:nil];
            UIViewController *home = ((UINavigationController *)tabs.viewControllers.firstObject).viewControllers.firstObject;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            [home performSelector:NSSelectorFromString(@"reopenLastFolder")];
#pragma clang diagnostic pop
            after(1.5, ^{
                require([folderTitles(tabs) isEqual:(@[@"WindowA"])], @"relaunch-restores-window-up-to-missing-folder");
                WQWindowList *saved = savedWindows();
                require(saved.windows.count == 2 && saved.current == 1 && [[saved.currentWindow.folders valueForKey:@"path"] isEqual:(@[a])],
                        @"relaunch-keeps-windows");
                openSwitcher(tabs);
                after(1.0, ^{
                    // Home was last shown before the relaunch: its card still has its picture, in the card's shape.
                    UICollectionViewController *switcher = shownSwitcher(tabs);
                    UIImageView *preview = [[switcher.collectionView cellForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]] valueForKey:@"preview"];
                    require(preview.image && preview.contentMode == UIViewContentModeScaleAspectFill, @"card-picture-survives-relaunch");
                    require(fabs(preview.bounds.size.height - preview.bounds.size.width * 1.3) < 1.5 && preview.bounds.size.width > 50, @"card-shape");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                    [switcher performSelector:NSSelectorFromString(@"newWindow")];
#pragma clang diagnostic pop
                    after(1.2, ^{
                        // + copies the window in front.
                        WQWindowList *copied = savedWindows();
                        require(copied.windows.count == 3 && copied.current == 2 && [[copied.currentWindow.folders valueForKey:@"path"] isEqual:(@[a])]
                                && [folderTitles(tabs) isEqual:(@[@"WindowA"])], @"new-window-copies-front");
                        openSwitcher(tabs);
                        after(1.0, ^{
                            UICollectionViewController *again = shownSwitcher(tabs);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                            [again performSelector:NSSelectorFromString(@"closeOthers")];
#pragma clang diagnostic pop
                            require(savedWindows().windows.count == 1, @"close-others");
                            [again.collectionView layoutIfNeeded];   // the cards after the reload
                            UICollectionViewCell *cell = [again.collectionView cellForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
                            [(UIButton *)[cell valueForKey:@"closeButton"] sendActionsForControlEvents:UIControlEventTouchUpInside];
                            after(1.2, ^{
                                // The last one closed: a new window at Home, and the switcher is gone.
                                require(!tabs.presentedViewController, @"closing-last-window-closes-switcher");
                                require(savedWindows().windows.count == 1 && savedWindows().currentWindow.folders.count == 0, @"closing-last-window-leaves-new-one");
                                require(folderTitles(tabs).count == 0, @"closing-last-window-shows-home");
                                // Tools → Apps: this window's Apps tab, kept with the window.
                                UINavigationController *window = tabs.viewControllers.firstObject;
                                ((void (*)(id, SEL, NSInteger))objc_msgSend)(window.viewControllers.firstObject, NSSelectorFromString(@"openTab:"), 1);
                                after(1.0, ^{
                                    UINavigationController *apps = (UINavigationController *)tabs.selectedViewController;
                                    require(tabs.selectedIndex == 1 && tabs.viewControllers.firstObject == window
                                            && [NSStringFromClass(apps.topViewController.class) isEqualToString:@"WQAppsViewController"]
                                            && windowsButtonOn(apps.topViewController) != nil, @"tools-apps-opens-window-apps-tab");
                                    require(savedWindows().currentWindow.tab == 1 && savedWindows().currentWindow.folders.count == 0, @"apps-tab-saved-with-window");
                                    // + copies it, on its Apps tab.
                                    openSwitcher(tabs);
                                    after(1.0, ^{
                                        UICollectionViewController *switcher = shownSwitcher(tabs);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                                        [switcher performSelector:NSSelectorFromString(@"newWindow")];
#pragma clang diagnostic pop
                                        after(1.2, ^{
                                            UINavigationController *copy = tabs.viewControllers.firstObject;
                                            require(copy != window && savedWindows().windows.count == 2 && tabs.selectedIndex == 1
                                                    && tabs.selectedViewController != apps && savedWindows().currentWindow.tab == 1, @"new-window-copies-apps");
                                            // The Clean tab is this window's: its card shows it, and + copies it
                                            // with the folder opened there; the window it came from keeps its own.
                                            selectTab(tabs, 2);
                                            UINavigationController *cleanNav = (UINavigationController *)tabs.selectedViewController;
                                            [cleanNav pushViewController:[[WQDirViewController alloc] initWithPath:b title:@"WhatsApp"] animated:NO];
                                            after(0.8, ^{
                                                openSwitcher(tabs);
                                                after(1.0, ^{
                                                    UICollectionViewController *fromClean = shownSwitcher(tabs);
                                                    UICollectionViewCell *card = [fromClean.collectionView cellForItemAtIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
                                                    require([[[card valueForKey:@"titleLabel"] text] isEqualToString:@"WhatsApp"], @"card-shows-clean-tab");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                                                    [fromClean performSelector:NSSelectorFromString(@"newWindow")];
#pragma clang diagnostic pop
                                                    after(1.2, ^{
                                                        UINavigationController *cleanCopy = (UINavigationController *)tabs.selectedViewController;
                                                        WQWindowList *saved = savedWindows();
                                                        require(tabs.selectedIndex == 2 && cleanCopy != cleanNav && saved.windows.count == 3
                                                                && [cleanCopy.topViewController.title isEqualToString:@"WhatsApp"]
                                                                && saved.currentWindow.tab == 2 && [[saved.currentWindow foldersForTab:2] valueForKey:@"path"] != nil
                                                                && [[[saved.currentWindow foldersForTab:2] valueForKey:@"path"] isEqual:(@[b])], @"new-window-copies-clean-tab");
                                                        // Back to the cleaner in the copy: the source still shows WhatsApp.
                                                        [cleanCopy popToRootViewControllerAnimated:NO];
                                                        after(0.8, ^{
                                                            WQWindowList *now = savedWindows();
                                                            WQWindowRecord *source = now.windows[now.current - 1];
                                                            require([now.currentWindow foldersForTab:2].count == 0 && [[now.currentWindow.frontEntry objectForKey:@"screen"] isEqualToString:@"clean"]
                                                                    && [[[source foldersForTab:2] valueForKey:@"path"] isEqual:(@[b])] && cleanNav.viewControllers.count == 2,
                                                                    @"copy-and-source-apart");
                                                            // A built-in place is saved by its key (review of build 142, A2).
                                                            wq_open_in_new_window(tabs.selectedViewController, wq_app_backup_root(), WQLocalized(@"App Backups"), NO);
                                                            require([savedWindows().currentWindow.folders.firstObject[@"titleKey"] isEqualToString:@"App Backups"],
                                                                    @"built-in place saved by its key");
                                                            // Issue #123 and Minimal's Favorites: rows like Containers, and
                                                            // a move in the list's Edit mode changes the saved order and Home.
                                                            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
                                                            [defaults setObject:@[@{ @"path": a, @"title": @"FavA", @"readOnly": @NO },
                                                                                  @{ @"path": b, @"title": @"FavB", @"readOnly": @NO }] forKey:@"WQFavorites"];
                                                            [defaults setInteger:2 forKey:@"WQHomeLayout"];   // Minimal
                                                            selectTab(tabs, 0);
                                                            UINavigationController *homeNav = (UINavigationController *)tabs.selectedViewController;
                                                            [homeNav popToRootViewControllerAnimated:NO];
                                                            UIViewController *home = homeNav.viewControllers.firstObject;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                                                            [home performSelector:NSSelectorFromString(@"refreshHomeLayout")];
                                                            [home performSelector:NSSelectorFromString(@"rebuildFavorites")];
#pragma clang diagnostic pop
                                                            NSArray *(^rowTitles)(void) = ^NSArray * {
                                                                UIStackView *list = [home valueForKey:@"_favoritesList"];
                                                                NSMutableArray *titles = [NSMutableArray new];
                                                                for (UIView *row in list.arrangedSubviews)
                                                                    if ([row.accessibilityIdentifier isEqualToString:@"favorite-row"])
                                                                        [titles addObject:((UILabel *)[row valueForKey:@"titleLabel"]).text ?: @""];
                                                                return titles;
                                                            };
                                                            UIView *rail = [home valueForKey:@"_favoritesRail"];
                                                            require([rowTitles() isEqual:(@[@"FavA", @"FavB"])] && rail.hidden, @"minimal-favorites-are-rows");
                                                            UITableViewController *list = [NSClassFromString(@"WQFavoritesViewController") new];
                                                            [list setValue:@YES forKey:@"startsEditing"];
                                                            [homeNav pushViewController:list animated:NO];
                                                            after(0.6, ^{
                                                                require(list.isEditing, @"edit-order-opens-editing");
                                                                [list.tableView.dataSource tableView:list.tableView
                                                                                  moveRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:0]
                                                                                         toIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
                                                                require([[[defaults arrayForKey:@"WQFavorites"] valueForKey:@"title"] isEqual:(@[@"FavB", @"FavA"])],
                                                                        @"favorites-order-saved");
                                                                [homeNav popToRootViewControllerAnimated:NO];
                                                                after(0.6, ^{
                                                                    require([rowTitles() isEqual:(@[@"FavB", @"FavA"])], @"home-follows-favorites-order");
                                                                    [defaults removeObjectForKey:@"WQHomeLayout"];
                                                                    [defaults removeObjectForKey:@"WQFavorites"];
                                                                    mark(@"windows-passed");
                                                                });
                                                            });
                                                        });
                                                    });
                                                });
                                            });
                                        });
                                    });
                                });
                            });
                        });
                    });
                });
            });
        });
        return;
    }
    after(0.8, ^{
        UINavigationController *first = tabs.viewControllers.firstObject;
        require(savedWindows().windows.count == 1 && windowsButton(tabs) != nil, @"windows-start-with-one");
        require([folderTitles(tabs) isEqual:(@[@"Legacy"])] && [[savedWindows().currentWindow.folders valueForKey:@"path"] isEqual:(@[b])],
                @"upgrade-keeps-last-folder");
        wq_open_in_new_window(first.topViewController, a, @"WindowA", NO);
        UINavigationController *windowA = tabs.viewControllers.firstObject;
        WQWindowList *saved = savedWindows();
        require(windowA != first && [folderTitles(tabs) isEqual:(@[@"WindowA"])] && saved.windows.count == 2 && saved.current == 1,
                @"open-in-new-window");
        [windowA pushViewController:[[WQDirViewController alloc] initWithPath:inner title:@"Inner"] animated:NO];
        after(0.8, ^{
            require([[savedWindows().currentWindow.folders valueForKey:@"path"] isEqual:(@[a, inner])], @"window-stack-saved");
            wq_open_in_new_window(windowA.topViewController, b, @"WindowB", NO);
            require(savedWindows().windows.count == 3 && savedWindows().current == 2, @"third-window-after-current");
            after(0.8, ^{
                openSwitcher(tabs);
                after(1.0, ^{
                    require([shownSwitcher(tabs).collectionView numberOfItemsInSection:0] == 3, @"switcher-lists-windows");
                    mark(@"switcher-shown");   // the runner takes a screenshot
                });
                after(3.5, ^{
                    UICollectionViewController *switcher = shownSwitcher(tabs);
                    UICollectionViewCell *cell = [switcher.collectionView cellForItemAtIndexPath:[NSIndexPath indexPathForItem:2 inSection:0]];
                    UIButton *close = [cell valueForKey:@"closeButton"];
                    [close sendActionsForControlEvents:UIControlEventTouchUpInside];
                    require(savedWindows().windows.count == 2 && [switcher.collectionView numberOfItemsInSection:0] == 2, @"close-window");
                    require(tabs.viewControllers.firstObject == windowA && [folderTitles(tabs) isEqual:(@[@"WindowA", @"Inner"])],
                            @"closing-front-window-brings-previous");
                    [switcher.collectionView.delegate collectionView:switcher.collectionView didSelectItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
                    after(1.2, ^{
                        require(!tabs.presentedViewController && tabs.viewControllers.firstObject == first && savedWindows().current == 0,
                                @"switch-to-kept-window");
                        openSwitcher(tabs);
                        after(1.0, ^{
                            UICollectionViewController *again = shownSwitcher(tabs);
                            [again.collectionView.delegate collectionView:again.collectionView didSelectItemAtIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
                            after(1.2, ^{
                                require(tabs.viewControllers.firstObject == windowA && savedWindows().current == 1, @"switch-back-keeps-stack");
                                // Each window has its own tabs: Windows is on the Apps tab too, on its start screen and above it.
                                selectTab(tabs, 1);
                                UINavigationController *appsNav = (UINavigationController *)tabs.selectedViewController;
                                after(0.8, ^{
                                    require(windowsButtonOn(appsNav.topViewController) != nil, @"windows-button-on-apps-tab");
                                    [appsNav pushViewController:[[WQDirViewController alloc] initWithPath:b title:@"AppFolder"] animated:NO];
                                    after(0.8, ^{
                                        UIBarButtonItem *button = windowsButtonOn(appsNav.topViewController);
                                        require(button != nil, @"windows-button-in-apps-folder");
                                        [UIApplication.sharedApplication sendAction:button.action to:button.target from:button forEvent:nil];
                                        after(1.0, ^{
                                            UICollectionViewController *fromApps = shownSwitcher(tabs);
                                            [fromApps.collectionView.delegate collectionView:fromApps.collectionView didSelectItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]];
                                            after(1.2, ^{
                                                require(tabs.selectedIndex == 0 && tabs.viewControllers.firstObject == first && savedWindows().current == 0
                                                        && ![tabs.viewControllers containsObject:appsNav], @"switcher-from-apps-tab-goes-to-window");
                                                require(savedWindows().windows[1].tab == 1 && [[[savedWindows().windows[1] foldersForTab:1] valueForKey:@"path"] isEqual:(@[b])],
                                                        @"window-keeps-its-apps-tab");
                                                // Back to WindowA for the relaunch.
                                                openSwitcher(tabs);
                                                after(1.0, ^{
                                                    UICollectionViewController *back = shownSwitcher(tabs);
                                                    [back.collectionView.delegate collectionView:back.collectionView didSelectItemAtIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
                                                    after(1.2, ^{
                                                        require(tabs.viewControllers.firstObject == windowA && savedWindows().current == 1
                                                                && tabs.selectedViewController == appsNav && [appsNav.topViewController.title isEqualToString:@"AppFolder"],
                                                                @"back-to-window-a-on-its-apps-tab");
                                                        [appsNav popToRootViewControllerAnimated:NO];
                                                        selectTab(tabs, 0);
                                                        after(0.8, ^{
                                                            require(savedWindows().currentWindow.tab == 0 && [savedWindows().currentWindow foldersForTab:1].count == 0, @"window-a-back-home");
                                                            mark(@"windows-ready");
                                                        });
                                                    });
                                                });
                                            });
                                        });
                                    });
                                });
                            });
                        });
                    });
                });
            });
        });
    });
}
@end
@interface TestApp : UIResponder <UIApplicationDelegate>
@end
@implementation TestApp
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
    (void)app; (void)options;
    UISceneConfiguration *configuration = [[UISceneConfiguration alloc] initWithName:@"Tests" sessionRole:session.role];
    configuration.delegateClass = TestScene.class;
    return configuration;
}
@end
int main(int argc, char *argv[])
{
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(TestApp.class)); }
}
