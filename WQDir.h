//
//  WQDir.h
//  WQ Files folder browser interface
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface WQDirViewController : UITableViewController <UIDocumentPickerDelegate, UISearchResultsUpdating>
@property (nonatomic) BOOL readOnly;
// Show in Folder: the item with this name is scrolled to and highlighted
// once the folder has been listed.
@property (nonatomic, copy, nullable) NSString *revealName;
// Opened by Show in Folder: a button leads to the folder above (#135).
@property (nonatomic) BOOL offersParent;
- (instancetype)initWithPath:(NSString *)path title:(NSString *_Nullable)title;
@end

// Windows (#121): several folders open in the Home tab. Not in the classic
// design. A new window shows `path` and comes forward.
BOOL wq_windows_available(void);
void wq_open_in_new_window(UIViewController *from, NSString *path, NSString *_Nullable title, BOOL readOnly);

NS_ASSUME_NONNULL_END
