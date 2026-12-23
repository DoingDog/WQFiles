//
//  WQHotdog.h
//  WQ Files
//
//  hotd0g by Simon Münch (lostfnm), https://github.com/lostfnm/hotd0g,
//  GPL-3.0-or-later. A second sandbox-escape route, independent of
//  worse_query.
//
//  siriactionsd vends com.apple.siri.VoiceShortcuts.xpc, whose
//  -resolveBookmarkData: turns a caller-supplied bookmark into a sandbox
//  extension without the access check its siblings have, and never checks the
//  bookmark's FileProvider signature. By forging the FileProvider identifier
//  we make a provider resolve a file outside its own tree:
//    - PhotosFileProvider accepts "../" and reaches /private/var/mobile,
//      .../Containers, .../Media and .../Library;
//    - LocalStorage accepts fid=<inode> and is the fallback for Library.
//
//  The daemon hands back a sandbox-extension token. Consumed, it yields a
//  handle just like a worse_query token: the same sandbox_extension_release
//  frees it, so wq_grant holds and evicts both the same way.
//
//  On iPadOS 27.0.1 the XPC connection worked with development and
//  distribution signatures, with and without com.apple.developer.siri, so
//  the signature is not checked up front. A refused connection shows up as
//  NSCocoaErrorDomain 4097 in wq_hotdog_status() and the Log.
//

#ifndef WQHotdog_h
#define WQHotdog_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// A consumed sandbox-extension handle for `path` (>= 0), or a negative code:
//   -1 unsupported path (not under a reachable root)
//   -2 the Shortcuts service can't be reached on this device
//   -3 the target can't be located (no inode for a Library path)
//   -4 the daemon returned no token (denied, or the forge was rejected)
//   -5 the token could not be consumed, or didn't open the target
// Release the handle with sandbox_extension_release, exactly like a
// worse_query handle. Paths must be in /private/var/... form.
int64_t wq_hotdog_token(NSString *path);

// The roots hotd0g can reach: /private/var/mobile, .../Containers,
// .../Media and .../Library. NO for anything else, so callers can skip the
// attempt. Library is in this list but is refused on iOS 15 to 18 (only
// iOS 27 opens some of it), so an attempt there can fail in the daemon.
BOOL wq_hotdog_supports(NSString *path);

// Whether the plain-bookmark route works without a FileProvider carrier.
// It does on iOS 15, 16 and 17; from iOS 18 the forged routes need a carrier.
// Used to avoid asking for a folder where none is needed.
BOOL wq_hotdog_plain_bookmark_available(void);
// The version rule behind it, for the tests (iOS 15-17 -> YES).
static inline BOOL WQHotdogPlainBookmarkAvailableForVersion(NSInteger major)
{
    return major < 18;
}

// Whether the Shortcuts XPC service answered at least once this run. Connects
// lazily on the first call; a failed connect is remembered for a few seconds
// so later calls don't stall. Costs one XPC round trip the first time.
BOOL wq_hotdog_available(void);

// Diagnostic only: whether the signature has com.apple.developer.siri or
// get-task-allow. The connection attempt logs the same flags (siri=, dev=);
// neither turned out to be required (iPadOS 27.0.1).
BOOL wq_hotdog_entitled(void);

// A short, user-facing reason for the last hotd0g failure ("no FileProvider
// carrier", "VoiceShortcuts XPC failed … 4097", ...). Never
// nil; starts as "not probed yet".
NSString *wq_hotdog_status(void);

// The Siri Shortcuts service refused even the connection test (EPERM): it is
// stuck and needs a device restart. Cleared by the next connection that works.
BOOL wq_hotdog_service_refused(void);

// When the Siri Shortcuts service cut the connection off because WQ Files'
// signature names no app iOS knows (another ID than the installed one, or an
// app not registered yet): the reason, for the user. nil otherwise.
NSString *wq_hotdog_identity_problem(void);

// The folder's children as full paths (like wq_enumerate), listed after
// hotd0g granted the folder (nil when hotd0g can't reach it). This is what
// replaces the multi-hour inode scan on iOS 18: the container parents become
// ordinary readable folders once granted.
NSArray<NSString *> * _Nullable wq_hotdog_list_dir(NSString *path);

// Save a real FileProvider bookmark supplied by UIDocumentPicker. A folder
// under "On My iPhone" works without iCloud Drive. Only the bookmark and its
// opaque FileProvider prefix are kept; the selected folder is not read.
// Choosing a new item replaces the previous carrier and makes it immediately
// available, including after an earlier automatic lookup failed.
BOOL wq_hotdog_set_carrier_url(NSURL *url);

// What is known about the carrier, from local checks only (no XPC, no
// FileProvider enumeration):
//   Ready      a bookmark with a FileProvider identifier is in use, saved,
//              in WQ Files' own Documents, or in Mobile Documents / CloudDocs;
//   Unchecked  none validated, but Mobile Documents has entries and the full
//              search (which looks inside them) hasn't run yet;
//   Missing    none validated, and either the full search ran and found
//              none, or there is nothing for it to look at.
// Only Ready means grants can work; "Mobile Documents has entries" alone
// once counted as Ready (review Dec 19) and hid the setup on devices
// without iCloud Drive.
typedef NS_ENUM(NSInteger, WQHotdogCarrierState) {
    WQHotdogCarrierMissing = 0,
    WQHotdogCarrierUnchecked,
    WQHotdogCarrierReady,
};
WQHotdogCarrierState wq_hotdog_carrier_state(void);
// The decision itself, for the tests.
static inline WQHotdogCarrierState WQHotdogCarrierStateFrom(BOOL validated, BOOL fullSearchFailed, BOOL mobileDocumentsHasEntries)
{
    if (validated) return WQHotdogCarrierReady;
    if (fullSearchFailed) return WQHotdogCarrierMissing;
    return mobileDocumentsHasEntries ? WQHotdogCarrierUnchecked : WQHotdogCarrierMissing;
}
// wq_hotdog_carrier_state() == WQHotdogCarrierReady.
BOOL wq_hotdog_has_carrier(void);

// Forget the connection/carrier caches: the next call connects and looks for
// a carrier again. Called when the Access Route changes. The sandbox token
// below is not touched: it is independent of the route.
void wq_hotdog_reset(void);

// A sandbox token from another hotd0g app (Facet and GestaltX: About >
// Sandbox Token (blobswap) > Activate & Copy Token) is an alternative to the
// carrier bookmark: either one valid is enough for hotd0g. Each line of the
// text is a read-write sandbox-extension token for a path hotd0g itself
// reaches (wq_hotdog_supports: /private/var/mobile, and what is under
// Containers, Media and Library there). Facet and GestaltX issue lines for
// App Data, Media and Library, so their text has up to three lines; a token
// for a wider path also covers App Groups, Extension Data and Internal
// Daemons. /private/var/containers is not reached by hotd0g, so a line for
// it is refused. Each line WQ Files accepts is consumed; a path a line covers
// needs neither the XPC route nor worse_query, under every Access Route.
// Lines are saved in NSUserDefaults and consumed again on every launch; one
// that fails then stays saved and is shown as expired (copy a new one from
// Facet or GestaltX).
//
// Whether `path`, normalized like every hotd0g path, equals or is inside a
// covered root. Memory only: safe on the main thread.
BOOL wq_hotdog_token_covers(NSString *path);
// The covered roots, sorted; empty when none is.
NSArray<NSString *> *wq_hotdog_token_roots(void);
// At least one root is covered.
BOOL wq_hotdog_token_active(void);
// At least one token line is saved, whether or not it still consumes.
BOOL wq_hotdog_token_saved(void);

// The user's Paste action: `raw` is the clipboard text. A line is accepted
// when it is valid, read-write and for a path hotd0g reaches (see the
// comment above wq_hotdog_token_covers). After it, a root
// is covered when it holds an extension: a line whose root is covered
// already keeps its handle, any other accepted line is consumed and covers
// its root when that succeeds (a refused consume leaves the root uncovered,
// to be tried again by the next paste). The handles of roots the text
// doesn't mention are released. The saved lines become the accepted lines
// that hold an extension afterwards; a root whose line was refused now and
// that held no handle keeps its old saved line, if it had one, so it is
// tried again on the next launch (a root that had no saved line keeps none,
// so only the next paste retries it).
// When the text has no accepted line, nothing changes. Returns the roots
// covered afterwards, sorted (for a text without an accepted line: the
// roots covered before). *accepted, when not NULL, gets whether the text had
// at least one accepted line, whether or not its consume succeeded. Off the
// main thread.
NSArray<NSString *> *wq_hotdog_token_import(NSString *raw, BOOL *_Nullable accepted);

// Once per launch: consumes the saved lines again; roots whose consume
// succeeds are covered (added to those covered already), lines that fail stay
// saved. A line whose root is covered already is skipped, so a second call
// only consumes what is missing. When a line fails and no root is covered
// afterwards, the hotd0g status says that the saved token no longer works;
// while some root is covered, the status is left alone. Returns all covered
// roots, sorted. Off the main thread.
NSArray<NSString *> *wq_hotdog_token_restore(void);

// Forget the saved lines, release the handles: nothing is covered afterwards.
void wq_hotdog_token_clear(void);

#ifdef WQ_HOTDOG_TESTING
// Host tests that link WQHotdog.m on its own (not #import): the covered roots
// in memory, without consuming anything. nil or an empty array covers none.
void wq_test_hotdog_set_token_roots(NSArray<NSString *> *_Nullable roots);
#endif

// Whether the Siri Shortcuts service (siriactionsd), which hotd0g goes
// through, answers right now. An app can't list processes on iOS, so "is it
// running" is asked the only way there is: one harmless request (resolving a
// bookmark of WQ Files' own temporary folder) on a connection of its own.
typedef NS_ENUM(NSInteger, WQHotdogServiceState) {
    WQHotdogServiceAnswering,      // replied
    WQHotdogServiceNotRunning,     // the connection was cut off or is invalid (4097, 4099)
    WQHotdogServiceNotAnswering,   // no reply in time: running or not, it is stuck
    WQHotdogServiceRefusing,       // replied with a refusal (EPERM): stuck until the device restarts
    WQHotdogServiceUnknown,        // anything else; see *detail
};
// Blocks for up to a few seconds: never on the main thread. *seconds gets how
// long the answer took, *detail the error text when it is not Answering.
WQHotdogServiceState wq_hotdog_probe_service(NSTimeInterval *_Nullable seconds, NSString *_Nullable *_Nullable detail);

NS_ASSUME_NONNULL_END

#endif /* WQHotdog_h */
