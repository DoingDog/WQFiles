//
//  WQPlistEditorSupportTests.m
//  WQ Files regression tests
//

#import <Foundation/Foundation.h>
#import "WQPlistEditorSupport.h"
#import "WQPlistSearch.h"

static int failures;

#define WQCheck(condition) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __func__, __LINE__, #condition); \
        failures++; \
    } \
} while (0)

// A binary plist can reference one array many times; the editable copy
// gives every reference its own. The count sees that before the copy is made.
static void TestNodeCount(void)
{
    NSUInteger budget = 10;
    WQCheck(WQPCountNodes(@{@"a": @1, @"b": @[@2, @3]}, &budget) && budget == 5);   // dict, 1, array, 2, 3
    budget = 4;
    WQCheck(!WQPCountNodes(@{@"a": @1, @"b": @[@2, @3]}, &budget));
    // Eight levels of ten references each: 11,111,111 values from 8 objects.
    id level = @[@0];
    for (int i = 0; i < 8; i++) {
        NSMutableArray *next = [NSMutableArray new];
        for (int j = 0; j < 10; j++) [next addObject:level];
        level = next;
    }
    budget = WQPMaxEditableNodes;
    NSDate *start = NSDate.date;
    WQCheck(!WQPCountNodes(level, &budget) && budget == 0);
    WQCheck(-start.timeIntervalSinceNow < 5.0);   // stops at the limit, not at the end
    budget = WQPMaxEditableNodes;
    WQCheck(WQPCountNodes(@[], &budget) && budget == WQPMaxEditableNodes - 1);
}

static void TestInputLimits(void)
{
    NSString *stringLimit = [@"" stringByPaddingToLength:WQPMaxStringInputCharacters
                                               withString:@"x"
                                          startingAtIndex:0];
    NSString *stringOver = [stringLimit stringByAppendingString:@"x"];
    NSString *dataLimit = [@"" stringByPaddingToLength:WQPMaxDataInputCharacters
                                             withString:@"0"
                                        startingAtIndex:0];
    NSString *dataOver = [dataLimit stringByAppendingString:@"0"];

    WQCheck(WQPStringInputWithinLimit(stringLimit));
    WQCheck(!WQPStringInputWithinLimit(stringOver));
    WQCheck(WQPDataInputWithinLimit(dataLimit));
    WQCheck(!WQPDataInputWithinLimit(dataOver));
}

static void TestPreviewAndSerializedLimits(void)
{
    NSString *longString = [@"" stringByPaddingToLength:WQPMaxDisplayedStringCharacters + 200
                                             withString:@"a"
                                        startingAtIndex:0];
    NSString *preview = WQPBoundedStringPreview(longString);
    WQCheck(preview.length <= WQPMaxDisplayedStringCharacters);
    WQCheck([preview containsString:@"…"]);
    WQCheck([WQPBoundedStringPreview(@"") isEqualToString:@"(empty)"]);
    // A translated suffix (review de650ed) is used and fits the limit.
    NSString *german = WQPBoundedStringPreviewLocalized(longString, @"(leer)", @" … (%lu Zeichen)");
    WQCheck(german.length <= WQPMaxDisplayedStringCharacters && [german hasSuffix:@"Zeichen)"]);
    WQCheck([WQPBoundedStringPreviewLocalized(@"", @"(leer)", @"%lu") isEqualToString:@"(leer)"]);
    // The cut never splits a character made of two UTF-16 units.
    NSMutableString *emoji = [NSMutableString new];
    for (int i = 0; i < 400; i++) [emoji appendString:@"😀"];
    NSString *cut = WQPBoundedStringPreview(emoji);
    WQCheck([cut dataUsingEncoding:NSUTF8StringEncoding] != nil && cut.length <= WQPMaxDisplayedStringCharacters);
    WQCheck(WQPBoundedStringPreview(@"short").length == 5);

    NSData *atLimit = [NSMutableData dataWithLength:WQPMaxSerializedBytes];
    NSData *overLimit = [NSMutableData dataWithLength:WQPMaxSerializedBytes + 1];
    WQCheck(WQPSerializedDataWithinLimit(atLimit));
    WQCheck(!WQPSerializedDataWithinLimit(overLimit));
}

static void TestFormatPolicy(void)
{
    WQCheck(WQPlistFormatIsWritable(NSPropertyListXMLFormat_v1_0));
    WQCheck(WQPlistFormatIsWritable(NSPropertyListBinaryFormat_v1_0));
    WQCheck(!WQPlistFormatIsWritable(NSPropertyListOpenStepFormat));
    WQCheck([WQPlistFormatName(NSPropertyListOpenStepFormat) isEqualToString:@"OpenStep"]);
    WQCheck([WQPlistFormatName(NSPropertyListXMLFormat_v1_0) isEqualToString:@"XML"]);
    NSData *openStep = [@"{ foo = bar; }" dataUsingEncoding:NSUTF8StringEncoding];
    NSPropertyListFormat format = 0;
    id plist = [NSPropertyListSerialization propertyListWithData:openStep options:0 format:&format error:nil];
    WQCheck(plist != nil);
    WQCheck(!WQPlistFormatIsWritable(format));
}

static void TestKeyedArchiveUIDs(void)
{
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:@{ @"a": @"b" }
                                            requiringSecureCoding:NO error:nil];
    WQCheck(archive.length > 0);
    NSPropertyListFormat format = 0;
    NSError *error = nil;
    id plist = [NSPropertyListSerialization propertyListWithData:archive
                                                         options:NSPropertyListMutableContainersAndLeaves
                                                          format:&format error:&error];
    WQCheck([plist isKindOfClass:NSDictionary.class]);
    id uid = plist[@"$top"][@"root"];
    WQCheck(uid != nil);
    WQCheck(WQPlistIsKeyedArchiveUID(uid));
    WQCheck(!WQPlistIsKeyedArchiveUID(@"plain string"));
    WQCheck(!WQPlistIsKeyedArchiveUID(@1));

    NSString *copyError = nil;
    id copy = WQPlistImmutableCopy(plist, &copyError);
    WQCheck(copy != nil && copyError == nil);
    NSData *encoded = copy ? [NSPropertyListSerialization dataWithPropertyList:copy
                                                                        format:NSPropertyListBinaryFormat_v1_0
                                                                       options:0 error:&error] : nil;
    WQCheck(encoded.length > 0);
    if (encoded) {
        id unarchived = [NSKeyedUnarchiver unarchivedObjectOfClass:NSDictionary.class
                                                          fromData:encoded error:&error];
        WQCheck([unarchived isEqual:@{ @"a": @"b" }]);
    }

    copyError = nil;
    WQCheck(WQPlistImmutableCopy([NSNull null], &copyError) == nil && copyError.length > 0);
}

static id RoundTrip(id value, NSPropertyListFormat format)
{
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{ @"v": value } format:format options:0 error:&error];
    if (!data) return nil;
    NSDictionary *back = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:&error];
    return back[@"v"];
}

static void TestDateRoundTrips(void)
{
    // 0.75 s is exact in binary, so text -> date must reproduce it exactly.
    NSDate *fractional = [NSDate dateWithTimeIntervalSinceReferenceDate:815000000.75];
    NSString *text = WQPDateText(fractional);
    WQCheck([text containsString:@".750"]);
    NSDate *parsed = WQPParseDate(text);
    WQCheck(parsed && parsed.timeIntervalSinceReferenceDate == fractional.timeIntervalSinceReferenceDate);
    // Binary plists store the double, so the edited date is saved exactly.
    // (XML plist <date> has whole-second precision by format; that loss is
    // the file format's, not the editor's.)
    NSDate *saved = RoundTrip(parsed, NSPropertyListBinaryFormat_v1_0);
    WQCheck(saved && saved.timeIntervalSinceReferenceDate == fractional.timeIntervalSinceReferenceDate);
    NSDate *odd = [NSDate dateWithTimeIntervalSinceReferenceDate:815000000.123456];
    WQCheck(fabs(WQPParseDate(WQPDateText(odd)).timeIntervalSinceReferenceDate - odd.timeIntervalSinceReferenceDate) < 0.001);

    // Whole seconds keep the short form; both forms parse.
    NSDate *whole = [NSDate dateWithTimeIntervalSinceReferenceDate:815000000];
    WQCheck(![WQPDateText(whole) containsString:@"."]);
    WQCheck([WQPParseDate(WQPDateText(whole)) isEqualToDate:whole]);
    WQCheck([WQPParseDate(@"2026-11-09T15:00:00Z") isEqualToDate:WQPParseDate(@"2026-11-09T15:00:00.000Z")]);
    WQCheck(WQPParseDate(@"2026-11-09T15:00:00.250+01:00").timeIntervalSinceReferenceDate
            == WQPParseDate(@"2026-11-09T14:00:00Z").timeIntervalSinceReferenceDate + 0.25);
    WQCheck(WQPParseDate(@"") == nil);
    WQCheck(WQPParseDate(@"yesterday") == nil);
}

static void TestIntegerParsing(void)
{
    WQCheck([WQPParseInteger(@"42") isEqualToNumber:@42]);
    WQCheck([WQPParseReal(@"1.5") isEqualToNumber:@1.5]);
    WQCheck([WQPParseReal(@"1,5") isEqualToNumber:@1.5]);
    WQCheck([WQPParseReal(@" -2.25e3 ") isEqualToNumber:@(-2250.0)]);
    WQCheck(WQPParseReal(@"1e999") == nil);
    WQCheck(WQPParseReal(@"1,2,3") == nil);
    WQCheck(WQPParseReal(@"1.5x") == nil);
    WQCheck(WQPParseReal(@"") == nil);
    WQCheck([WQPParseInteger(@" -7 ") isEqualToNumber:@(-7)]);
    WQCheck([WQPParseInteger(@"+5") isEqualToNumber:@5]);
    WQCheck([WQPParseInteger(@"9223372036854775807") isEqualToNumber:@(LLONG_MAX)]);
    WQCheck([WQPParseInteger(@"-9223372036854775808") isEqualToNumber:@(LLONG_MIN)]);
    WQCheck(WQPParseInteger(@"-9223372036854775809") == nil);   // below LLONG_MIN: rejected, not clamped

    NSNumber *above = WQPParseInteger(@"9223372036854775808");
    WQCheck(above && above.unsignedLongLongValue == (unsigned long long)LLONG_MAX + 1);
    NSNumber *max = WQPParseInteger(@"18446744073709551615");
    WQCheck(max && max.unsignedLongLongValue == ULLONG_MAX);
    WQCheck(max && ![max isEqualToNumber:@(LLONG_MAX)]);
    WQCheck([max.stringValue isEqualToString:@"18446744073709551615"]);
    WQCheck(WQPParseInteger(@"18446744073709551616") == nil);   // above ULLONG_MAX: rejected
    WQCheck(WQPParseInteger(@"99999999999999999999999") == nil);

    WQCheck(WQPParseInteger(@"") == nil);
    WQCheck(WQPParseInteger(@"-") == nil);
    WQCheck(WQPParseInteger(@"12a") == nil);
    WQCheck(WQPParseInteger(@"1.5") == nil);
    WQCheck(WQPParseInteger(@"0x10") == nil);
    WQCheck(WQPParseInteger(@"１２") == nil);   // full-width digits

    // The displayed text of a ULLONG_MAX leaf re-parses to the same value and
    // survives XML and binary serialization.
    NSNumber *leaf = [NSNumber numberWithUnsignedLongLong:ULLONG_MAX];
    WQCheck([WQPParseInteger(leaf.stringValue) isEqualToNumber:leaf]);
    for (NSNumber *format in @[ @(NSPropertyListXMLFormat_v1_0), @(NSPropertyListBinaryFormat_v1_0) ]) {
        NSNumber *saved = RoundTrip(max, (NSPropertyListFormat)format.unsignedIntegerValue);
        WQCheck(saved && saved.unsignedLongLongValue == ULLONG_MAX);
        WQCheck([saved.stringValue isEqualToString:@"18446744073709551615"]);
        NSNumber *signedMax = RoundTrip(WQPParseInteger(@"9223372036854775807"), (NSPropertyListFormat)format.unsignedIntegerValue);
        WQCheck(signedMax && signedMax.longLongValue == LLONG_MAX);
        NSNumber *signedMin = RoundTrip(WQPParseInteger(@"-9223372036854775808"), (NSPropertyListFormat)format.unsignedIntegerValue);
        WQCheck(signedMin && signedMin.longLongValue == LLONG_MIN);
    }
}

static void TestFractionalDates(void)
{
    NSDate *whole = [NSDate dateWithTimeIntervalSinceReferenceDate:1000];
    NSDate *fraction = [NSDate dateWithTimeIntervalSinceReferenceDate:1000.75];
    WQCheck(!WQPHasFractionalDate(whole));
    WQCheck(WQPHasFractionalDate(fraction));
    WQCheck(!WQPHasFractionalDate(@{@"a": @[whole, @1, @"x"]}));
    WQCheck(WQPHasFractionalDate(@{@"a": @[@{@"b": fraction}]}));
}

// The file viewer shows only real binary and XML plists as XML (review
// de650ed): plain words and "key = value;" text parse as OpenStep plists and
// must stay text. A binary plist with fractional dates is read only as XML.
static void TestViewerXMLPolicy(void)
{
    NSData *(^utf8)(NSString *) = ^NSData *(NSString *t) { return [t dataUsingEncoding:NSUTF8StringEncoding]; };
    for (NSString *text in @[@"hello", @"42\n", @"true", @"example=value;", @"{ a = b; }", @"\"quoted\""]) {
        NSString *xml = @"x";
        WQCheck(WQPXMLViewFor(utf8(text), 1 << 20, &xml, NULL) == WQPXMLViewNone);
        WQCheck(xml == nil);
    }
    NSDictionary *plain = @{@"name": @"x", @"when": [NSDate dateWithTimeIntervalSinceReferenceDate:1000]};
    NSDictionary *fractional = @{@"name": @"x", @"when": [NSDate dateWithTimeIntervalSinceReferenceDate:123.625]};
    NSData *binary = [NSPropertyListSerialization dataWithPropertyList:plain format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    NSData *binaryFraction = [NSPropertyListSerialization dataWithPropertyList:fractional format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    NSData *xmlData = [NSPropertyListSerialization dataWithPropertyList:plain format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    NSString *xml = nil;
    NSPropertyListFormat format = 0;
    WQCheck(WQPXMLViewFor(binary, 1 << 20, &xml, &format) == WQPXMLViewEditable);
    WQCheck(format == NSPropertyListBinaryFormat_v1_0 && [xml containsString:@"<key>name</key>"]);
    WQCheck(WQPXMLViewFor(binaryFraction, 1 << 20, &xml, &format) == WQPXMLViewReadOnlyDates);
    WQCheck(xml.length > 0);
    WQCheck(WQPXMLViewFor(xmlData, 1 << 20, &xml, &format) == WQPXMLViewEditable && format == NSPropertyListXMLFormat_v1_0);
    // Leading blank lines and a byte order mark are allowed before <?xml.
    NSMutableData *bom = [NSMutableData dataWithBytes:"\xEF\xBB\xBF\n  " length:6];
    [bom appendData:xmlData];
    WQCheck(WQPXMLViewFor(bom, 1 << 20, &xml, NULL) == WQPXMLViewEditable);
    // XML larger than the limit isn't converted.
    WQCheck(WQPXMLViewFor(binary, 16, &xml, NULL) == WQPXMLViewNone && xml == nil);
    // An XML-looking file that isn't a plist stays text.
    WQCheck(WQPXMLViewFor(utf8(@"<?xml version=\"1.0\"?><html><body/></html>"), 1 << 20, &xml, NULL) == WQPXMLViewNone);
    // A binary plist that expands past the node limit isn't converted:
    // six levels of twelve references, 3.3 million values.
    id level = @[@0];
    for (int i = 0; i < 6; i++) {
        NSMutableArray *next = [NSMutableArray new];
        for (int j = 0; j < 12; j++) [next addObject:level];
        level = next;
    }
    NSData *bomb = [NSPropertyListSerialization dataWithPropertyList:level format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    WQCheck(WQPXMLViewFor(bomb, NSUIntegerMax, &xml, NULL) == WQPXMLViewNone);
}

static NSString *Found(WQPlistSearch *search)
{
    NSMutableArray *lines = [NSMutableArray new];
    for (WQPlistMatch *m in search.matches)
        [lines addObject:[[m.path arrayByAddingObject:m.key] componentsJoinedByString:@"/"]];
    return [lines componentsJoinedByString:@" "];
}

static void TestSearch(void)
{
    NSMutableDictionary *root = [@{
        @"Alpha": @"nothing here",
        @"beta": [@{ @"list": [@[@"x", @"Brightness", @{ @"deep": @42 }] mutableCopy], @"on": @YES } mutableCopy],
        @"brightness": @0.75,
        @"data": [@"bright" dataUsingEncoding:NSUTF8StringEncoding],
        @"when": [NSDate dateWithTimeIntervalSinceReferenceDate:0],
    } mutableCopy];
    WQPlistSearch *(^all)(NSString *) = ^(NSString *query) {
        WQPlistSearch *search = [[WQPlistSearch alloc] initWithContainer:root query:query];
        WQCheck([search stepUntil:CFAbsoluteTimeGetCurrent() + 60] && search.finished);
        return search;
    };
    WQCheck([Found(all(@"BRIGHT")) isEqualToString:@"beta/list/1 brightness"]);   // text and keys, any case, not data
    WQCheck([Found(all(@"42")) isEqualToString:@"beta/list/2/deep"]);
    WQCheck([Found(all(@"0.75")) isEqualToString:@"brightness"]);
    WQCheck([Found(all(@"2001-01-01")) isEqualToString:@"when"]);
    WQCheck([Found(all(@"list")) isEqualToString:@"beta/list"]);
    WQCheck(all(@"1").matches.count == 1);   // the date; not the switch, not array positions
    WQCheck(all(@"").matches.count == 0 && all(@"zebra").matches.count == 0);
    WQPlistMatch *match = all(@"deep").matches.firstObject;
    WQCheck(match.container == root[@"beta"][@"list"][2] && [match.value isEqual:@42]);
    // In steps, with the document edited in between.
    WQPlistSearch *search = [[WQPlistSearch alloc] initWithContainer:root query:@"value"];
    NSMutableArray *many = [NSMutableArray new];
    for (int i = 0; i < 2000; i++) [many addObject:[NSString stringWithFormat:@"value %d", i]];
    root[@"beta"][@"list"] = many;
    WQCheck(![search stepUntil:0] && !search.finished);
    [many removeObjectsInRange:NSMakeRange(10, many.count - 10)];
    [root removeObjectForKey:@"when"];
    WQCheck([search stepUntil:CFAbsoluteTimeGetCurrent() + 60] && search.matches.count >= 1 && !search.limited);
    for (int i = 0; i < 2000; i++) [many addObject:@"value"];
    search = [[WQPlistSearch alloc] initWithContainer:many query:@"value"];
    WQCheck([search stepUntil:CFAbsoluteTimeGetCurrent() + 60] && search.limited && search.matches.count == WQPlistSearchMaxMatches);
}

int main(void)
{
    @autoreleasepool {
        TestInputLimits();
        TestSearch();
        TestNodeCount();
        TestFractionalDates();
        TestViewerXMLPolicy();
        TestPreviewAndSerializedLimits();
        TestFormatPolicy();
        TestKeyedArchiveUIDs();
        TestDateRoundTrips();
        TestIntegerParsing();
        if (failures) {
            fprintf(stderr, "%d plist support regression check(s) failed\n", failures);
            return 1;
        }
        puts("All WQPlistEditorSupport regression tests passed.");
    }
    return 0;
}
