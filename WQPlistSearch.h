//
//  WQPlistSearch.h
//  WQ Files
//
//  Search in the property-list editor (#126): keys, text, numbers and dates at
//  every level below a container. Runs in short steps on the main thread,
//  where the document is edited, so it never reads a container while it
//  changes. Foundation only, so the host tests can check it.
//

#import <Foundation/Foundation.h>
#import "WQPlistEditorSupport.h"

NS_ASSUME_NONNULL_BEGIN

enum { WQPlistSearchMaxMatches = 500 };

@interface WQPlistMatch : NSObject
@property (nonatomic, strong) id container;   // the dictionary or array holding the match
@property (nonatomic, strong) id key;         // its NSString key, or NSNumber index in an array
@property (nonatomic, strong) id value;
@property (nonatomic, copy) NSArray *path;    // keys and indexes from the searched container to `container`
@end
@implementation WQPlistMatch
@end

@interface WQPlistSearchFrame : NSObject
@property (nonatomic, strong) id container;
@property (nonatomic, copy, nullable) NSArray *keys;   // nil for an array
@property (nonatomic, strong, nullable) id cameFrom;   // the key in the frame above
@property (nonatomic) NSUInteger next;
@end
@implementation WQPlistSearchFrame
@end

@interface WQPlistSearch : NSObject
- (instancetype)initWithContainer:(id)container query:(NSString *)query;
// Continues until `deadline` (CFAbsoluteTime) or the end; YES when finished.
- (BOOL)stepUntil:(CFAbsoluteTime)deadline;
@property (nonatomic, readonly) NSMutableArray<WQPlistMatch *> *matches;
@property (nonatomic, readonly) BOOL finished, limited;   // limited: stopped at the most matches
@end

@implementation WQPlistSearch {
    NSString *_query;
    NSMutableArray<WQPlistSearchFrame *> *_stack;
}

- (instancetype)initWithContainer:(id)container query:(NSString *)query
{
    if ((self = [super init])) {
        _query = [query copy];
        _matches = [NSMutableArray new];
        _stack = [NSMutableArray new];
        if (query.length) [self enter:container from:nil];
    }
    return self;
}

- (void)enter:(id)container from:(nullable id)key
{
    WQPlistSearchFrame *frame = [WQPlistSearchFrame new];
    frame.container = container;
    frame.cameFrom = key;
    if ([container isKindOfClass:NSDictionary.class]) {
        NSArray *keys = [(NSDictionary *)container allKeys];
        // In the editor's order, unless sorting alone would take too long.
        frame.keys = keys.count > 5000 ? keys : [keys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    } else if (![container isKindOfClass:NSArray.class]) {
        return;
    }
    [_stack addObject:frame];
}

- (BOOL)text:(NSString *)text
{
    return [text rangeOfString:_query options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch].location != NSNotFound;
}

- (BOOL)matches:(id)value
{
    if ([value isKindOfClass:NSString.class]) return [self text:value];
    if ([value isKindOfClass:NSNumber.class])
        return CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() && [self text:[value stringValue]];
    return [value isKindOfClass:NSDate.class] && [self text:WQPDateText(value)];
}

- (BOOL)stepUntil:(CFAbsoluteTime)deadline
{
    NSUInteger looked = 0;
    while (_stack.count && !_limited) {
        if (++looked % 32 == 0 && CFAbsoluteTimeGetCurrent() >= deadline) return NO;
        WQPlistSearchFrame *frame = _stack.lastObject;
        id key, value;
        // The keys are a snapshot and the count is read each time: an edit
        // between two steps can't break the walk.
        if (frame.keys) {
            if (frame.next >= frame.keys.count) { [_stack removeLastObject]; continue; }
            key = frame.keys[frame.next++];
            value = [(NSDictionary *)frame.container objectForKey:key];
            if (!value) continue;
        } else {
            if (frame.next >= [(NSArray *)frame.container count]) { [_stack removeLastObject]; continue; }
            key = @(frame.next);
            value = [(NSArray *)frame.container objectAtIndex:frame.next++];
        }
        if ((frame.keys && [self text:key]) || [self matches:value]) {
            WQPlistMatch *match = [WQPlistMatch new];
            match.container = frame.container;
            match.key = key;
            match.value = value;
            NSMutableArray *path = [NSMutableArray new];
            for (WQPlistSearchFrame *up in _stack) if (up.cameFrom) [path addObject:up.cameFrom];
            match.path = path;
            [_matches addObject:match];
            if (_matches.count == WQPlistSearchMaxMatches) { _limited = YES; break; }
        }
        [self enter:value from:key];
    }
    _finished = YES;
    return YES;
}

@end

NS_ASSUME_NONNULL_END
