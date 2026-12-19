//
//  WQWindows.h
//  WQ Files: windows of the four tabs (#121), without UIKit
//
//  A window is a set of the four tabs: Home, Apps, Clean and Backups. Kept
//  here: which windows there are, the screens each tab of each one shows
//  (oldest first), which tab is selected, which window is in front and
//  which were used last, and how that is saved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const WQWindowsDefaultsKey;
extern const NSUInteger WQWindowLimit;
extern const NSUInteger WQWindowTabCount;   // Home, Apps, Clean, Backups

@interface WQWindowRecord : NSObject
@property (nonatomic, readonly, copy) NSString *identifier;
// A tab's stack is the screens above its start screen, oldest first:
// folders ({path, title, readOnly}) and tools ({screen: apps, clean or
// backups}); empty = the start screen. This is the Home tab's.
@property (nonatomic, copy) NSArray<NSDictionary *> *folders;
// The tab selected in this window, 0 (Home) to WQWindowTabCount - 1.
@property (nonatomic) NSUInteger tab;
// A tab's screens above its start screen (Home, Apps, Clean or Backups).
- (NSArray<NSDictionary *> *)foldersForTab:(NSUInteger)tab;
- (void)setFolders:(NSArray<NSDictionary *> *)folders forTab:(NSUInteger)tab;
// What the selected tab shows on top: an entry, a tool's start screen
// ({screen}) or nil for Home.
- (nullable NSDictionary *)frontEntry;
@end

@interface WQWindowList : NSObject
@property (nonatomic, readonly) NSArray<WQWindowRecord *> *windows;   // never empty
@property (nonatomic, readonly) NSUInteger current;
@property (nonatomic, readonly) WQWindowRecord *currentWindow;

// From the saved form (anything else gives one empty window).
- (instancetype)initWithSaved:(nullable id)saved;
- (NSDictionary *)savedForm;

// A new window, in front, after the current one; nil at the limit.
- (nullable WQWindowRecord *)addWindowWithFolders:(NSArray<NSDictionary *> *)folders;
// A copy of a window: every tab and the selected one.
- (nullable WQWindowRecord *)addWindowCopying:(WQWindowRecord *)source;
- (void)selectWindow:(WQWindowRecord *)window;
// The last one closed leaves an empty window. Returns the one now in front.
- (WQWindowRecord *)closeWindow:(WQWindowRecord *)window;
- (nullable WQWindowRecord *)windowWithIdentifier:(NSString *)identifier;
// Most recently in front first (the current window first of all).
- (NSArray<WQWindowRecord *> *)recentlyUsed;
@end

// The built-in places whose title is saved as a key and translated when
// shown (App Data, App Backups …): a window opened in one language reads
// right in another (review of build 142, A2).
NSArray<NSString *> *WQWindowTitleKeys(void);
// A folder or tool entry as saved, or nil when it is neither.
NSDictionary *_Nullable WQWindowFolderEntry(id _Nullable entry);
// The folders up to the first that no longer exists (its parent stays).
NSArray<NSDictionary *> *WQWindowFoldersExisting(NSArray<NSDictionary *> *folders, BOOL (^exists)(NSString *path));

NS_ASSUME_NONNULL_END
