#import <UIKit/UIKit.h>

// Reapplies the pre-restore safety state after an interrupted restore.
// Call on the serial I/O queue before presenting the result to the user.
NSString *_Nullable wq_recover_interrupted_restore(void);

// Apps with a backup Restore accepts: the Backed Up filter, in Apps and in
// the Application folder. Reads every backup's manifest: off the main thread.
NSSet<NSString *> *_Nonnull wq_apps_backed_up_ids(void);

// The name given to an app backup (AppBackups/<bundle id>/<backup>), or nil.
NSString *_Nullable wq_app_backup_name(NSString *_Nonnull backup);
// Whether `path` is an app backup that can carry a name.
BOOL wq_app_backup_can_be_named(NSString *_Nonnull path);
// Asks for a name and saves it in the backup's manifest (#139). The folder
// keeps its name. `done` runs on the main thread after a change.
void wq_prompt_backup_name(UIViewController *_Nonnull host, NSString *_Nonnull backup, void (^_Nullable done)(void));

@interface WQAppsViewController : UITableViewController <UISearchResultsUpdating>
// Opens Apps and, once the list is read, offers to restore this app's backup
// (from the App Backups long-press menu).
- (nonnull instancetype)initRestoringBundleID:(nonnull NSString *)bundleID;
@end
