#import <UIKit/UIKit.h>

// Reapplies the pre-restore safety state after an interrupted restore.
// Call on the serial I/O queue before presenting the result to the user.
NSString *_Nullable wq_recover_interrupted_restore(void);

// Apps with a backup Restore accepts: the Backed Up filter, in Apps and in
// the Application folder. Reads every backup's manifest: off the main thread.
NSSet<NSString *> *_Nonnull wq_apps_backed_up_ids(void);

@interface WQAppsViewController : UITableViewController <UISearchResultsUpdating>
// Opens Apps and, once the list is read, offers to restore this app's backup
// (from the App Backups long-press menu).
- (nonnull instancetype)initRestoringBundleID:(nonnull NSString *)bundleID;
@end
