//
//  WQUsageSupport.h
//  Disk Usage pie chart (#133): which items get their own slice, and which
//  slice a tap hits. Plain C, tested on the host.
//

#import <Foundation/Foundation.h>

// Slices with a color of their own; everything else is grouped as "Other".
enum { kWQUsageMaxSlices = 8 };

// How many of the `count` sizes (largest first) get their own slice: up to
// seven that take at least 2 % of the whole. A single item left over is shown
// as itself (the eighth color), not as an "Other" of one. When everything is
// small, the seven largest are shown anyway.
static inline NSUInteger WQUsageSliceCount(const unsigned long long *sizes, NSUInteger count)
{
    double total = 0;
    NSUInteger used = 0;
    for (NSUInteger i = 0; i < count; i++) { total += (double)sizes[i]; if (sizes[i]) used++; }
    NSUInteger most = MIN(used, (NSUInteger)kWQUsageMaxSlices - 1), slices = 0;
    while (slices < most && (double)sizes[slices] >= total * 0.02) slices++;
    if (!slices) slices = most;
    if (used == slices + 1) slices++;
    return slices;
}

// The slice at `turn` (0…1, clockwise from the top), or NSNotFound.
static inline NSUInteger WQUsageSliceAt(const unsigned long long *sizes, NSUInteger count, double turn)
{
    double total = 0, passed = 0;
    for (NSUInteger i = 0; i < count; i++) total += (double)sizes[i];
    if (total <= 0 || turn < 0 || turn > 1) return NSNotFound;
    for (NSUInteger i = 0; i < count; i++) {
        passed += (double)sizes[i] / total;
        if (sizes[i] && turn <= passed) return i;
    }
    // Rounding at the very end of the circle: the last slice.
    for (NSUInteger i = count; i-- > 0; ) if (sizes[i]) return i;
    return NSNotFound;
}
