//
//  WQWindows.h
//  WQ Files: the windows of the Home tab (#121), without UIKit
//
//  A window is one Home-tab stack. Kept here: which windows there are, the
//  folders each one shows (oldest first, as {path, title, readOnly}), which
//  one is in front and which were used last, and how that is saved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const WQWindowsDefaultsKey;
extern const NSUInteger WQWindowLimit;

@interface WQWindowRecord : NSObject
@property (nonatomic, readonly, copy) NSString *identifier;
// The screens of the stack above the start screen, oldest first: folders
// ({path, title, readOnly}) and tools ({screen: apps, clean or backups});
// empty = the start screen.
@property (nonatomic, copy) NSArray<NSDictionary *> *folders;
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
- (void)selectWindow:(WQWindowRecord *)window;
// The last one closed leaves an empty window. Returns the one now in front.
- (WQWindowRecord *)closeWindow:(WQWindowRecord *)window;
- (nullable WQWindowRecord *)windowWithIdentifier:(NSString *)identifier;
// Most recently in front first (the current window first of all).
- (NSArray<WQWindowRecord *> *)recentlyUsed;
@end

// A folder or tool entry as saved, or nil when it is neither.
NSDictionary *_Nullable WQWindowFolderEntry(id _Nullable entry);
// The folders up to the first that no longer exists (its parent stays).
NSArray<NSDictionary *> *WQWindowFoldersExisting(NSArray<NSDictionary *> *folders, BOOL (^exists)(NSString *path));

NS_ASSUME_NONNULL_END
