//
//  WQWindows.m
//  WQ Files: the windows of the Home tab (#121), without UIKit
//

#import "WQWindows.h"

NSString *const WQWindowsDefaultsKey = @"WQWindows";
const NSUInteger WQWindowLimit = 12;

@implementation WQWindowRecord

- (instancetype)initWithIdentifier:(NSString *)identifier folders:(NSArray<NSDictionary *> *)folders
{
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _folders = [folders copy];
    }
    return self;
}

@end

NSDictionary *WQWindowFolderEntry(id entry)
{
    if (![entry isKindOfClass:NSDictionary.class]) return nil;
    // A tool opened in the window: Apps, Clean or Backups.
    id screen = entry[@"screen"];
    if (screen) return [@[@"apps", @"clean", @"backups"] containsObject:screen] ? @{ @"screen": screen } : nil;
    NSString *path = entry[@"path"];
    if (![path isKindOfClass:NSString.class] || ![path hasPrefix:@"/"]) return nil;
    NSString *title = [entry[@"title"] isKindOfClass:NSString.class] && [entry[@"title"] length] ? entry[@"title"]
                    : (path.lastPathComponent.length ? path.lastPathComponent : @"/");
    return @{ @"path": path, @"title": title, @"readOnly": @([entry[@"readOnly"] isKindOfClass:NSNumber.class] && [entry[@"readOnly"] boolValue]) };
}

NSArray<NSDictionary *> *WQWindowFoldersExisting(NSArray<NSDictionary *> *folders, BOOL (^exists)(NSString *path))
{
    NSMutableArray *kept = [NSMutableArray new];
    for (NSDictionary *folder in folders) {
        if (!folder[@"screen"] && !exists(folder[@"path"])) break;   // a tool is always there
        [kept addObject:folder];
    }
    return kept;
}

static NSArray<NSDictionary *> *wq_window_folders(id saved)
{
    NSMutableArray *folders = [NSMutableArray new];
    if (![saved isKindOfClass:NSArray.class]) return folders;
    for (id entry in saved) {
        NSDictionary *folder = WQWindowFolderEntry(entry);
        if (folder) [folders addObject:folder];
    }
    return folders;
}

@implementation WQWindowList {
    NSMutableArray<WQWindowRecord *> *_windows;
    NSMutableArray<WQWindowRecord *> *_recent;   // most recently in front first
}

- (instancetype)initWithSaved:(id)saved
{
    if ((self = [super init])) {
        _windows = [NSMutableArray new];
        NSDictionary *form = [saved isKindOfClass:NSDictionary.class] ? saved : nil;
        NSArray *list = [form[@"windows"] isKindOfClass:NSArray.class] ? form[@"windows"] : @[];
        NSMutableSet *seen = [NSMutableSet new];
        for (id entry in list) {
            if (_windows.count == WQWindowLimit) break;
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            NSString *identifier = [entry[@"id"] isKindOfClass:NSString.class] && [entry[@"id"] length] && ![seen containsObject:entry[@"id"]]
                ? entry[@"id"] : NSUUID.UUID.UUIDString;
            [seen addObject:identifier];
            [_windows addObject:[[WQWindowRecord alloc] initWithIdentifier:identifier folders:wq_window_folders(entry[@"folders"])]];
        }
        if (!_windows.count) [_windows addObject:[[WQWindowRecord alloc] initWithIdentifier:NSUUID.UUID.UUIDString folders:@[]]];
        NSInteger current = [form[@"current"] isKindOfClass:NSNumber.class] ? [form[@"current"] integerValue] : 0;
        _current = current >= 0 && (NSUInteger)current < _windows.count ? (NSUInteger)current : 0;
        _recent = [NSMutableArray arrayWithObject:_windows[_current]];
        for (WQWindowRecord *window in _windows) if (window != _windows[_current]) [_recent addObject:window];
    }
    return self;
}

- (NSArray<WQWindowRecord *> *)windows { return [_windows copy]; }
- (WQWindowRecord *)currentWindow { return _windows[_current]; }
- (NSArray<WQWindowRecord *> *)recentlyUsed { return [_recent copy]; }

- (NSDictionary *)savedForm
{
    NSMutableArray *list = [NSMutableArray new];
    for (WQWindowRecord *window in _windows) [list addObject:@{ @"id": window.identifier, @"folders": window.folders ?: @[] }];
    return @{ @"windows": list, @"current": @(_current) };
}

- (WQWindowRecord *)windowWithIdentifier:(NSString *)identifier
{
    for (WQWindowRecord *window in _windows) if ([window.identifier isEqualToString:identifier]) return window;
    return nil;
}

- (WQWindowRecord *)addWindowWithFolders:(NSArray<NSDictionary *> *)folders
{
    if (_windows.count >= WQWindowLimit) return nil;
    WQWindowRecord *window = [[WQWindowRecord alloc] initWithIdentifier:NSUUID.UUID.UUIDString folders:wq_window_folders(folders)];
    [_windows insertObject:window atIndex:_current + 1];
    [self selectWindow:window];
    return window;
}

- (void)selectWindow:(WQWindowRecord *)window
{
    NSUInteger index = [_windows indexOfObjectIdenticalTo:window];
    if (index == NSNotFound) return;
    _current = index;
    [_recent removeObjectIdenticalTo:window];
    [_recent insertObject:window atIndex:0];
}

- (WQWindowRecord *)closeWindow:(WQWindowRecord *)window
{
    NSUInteger index = [_windows indexOfObjectIdenticalTo:window];
    if (index == NSNotFound) return self.currentWindow;
    WQWindowRecord *front = self.currentWindow;
    [_windows removeObjectAtIndex:index];
    [_recent removeObjectIdenticalTo:window];
    if (!_windows.count) {
        WQWindowRecord *empty = [[WQWindowRecord alloc] initWithIdentifier:NSUUID.UUID.UUIDString folders:@[]];
        [_windows addObject:empty];
        [_recent addObject:empty];
        _current = 0;
        return empty;
    }
    // Closing the one in front: the one used before it comes forward.
    WQWindowRecord *next = front == window ? _recent.firstObject : front;
    _current = [_windows indexOfObjectIdenticalTo:next];
    [self selectWindow:next];
    return next;
}

@end
