// Recently Deleted on the host: deleted files are listed (newest backup per
// path), overwritten files that still exist are not, and restoring recreates
// missing folders without replacing anything.
#define WQ_ACCESS_TESTING 1
#import "../WQAccess.m"
#import "../WQTrash.m"
#import "../WQSQLiteSave.m"
#include <stdlib.h>
#include <sys/stat.h>
SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator) { (void)allocator; return NULL; }
CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error)
{ (void)task; (void)entitlement; (void)error; return NULL; }

static void check(BOOL ok, NSString *name)
{
    if (!ok) { fprintf(stderr, "FAIL: %s\n", name.UTF8String); exit(1); }
    printf("PASS: %s\n", name.UTF8String);
}
static NSData *bytes(NSString *text) { return [text dataUsingEncoding:NSUTF8StringEncoding]; }
static void put(NSString *path, NSString *text) { check([bytes(text) writeToFile:path atomically:YES], @"write fixture"); }
static BOOL has(NSString *path, NSString *text) { return [[NSData dataWithContentsOfFile:path] isEqual:bytes(text)]; }

// A WAL database whose last `walRows` rows are only in its -wal: closed
// without the checkpoint, as an app that was killed leaves it.
static void make_wal_db(NSString *path, int mainRows, int walRows)
{
    sqlite3 *db = NULL;
    check(sqlite3_open(path.fileSystemRepresentation, &db) == SQLITE_OK, @"open fixture database");
    sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE t(x);", NULL, NULL, NULL);
    for (int i = 0; i < mainRows; i++) sqlite3_exec(db, "INSERT INTO t VALUES (1);", NULL, NULL, NULL);
    sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", NULL, NULL, NULL);
    for (int i = 0; i < walRows; i++) sqlite3_exec(db, "INSERT INTO t VALUES (2);", NULL, NULL, NULL);
    sqlite3_db_config(db, SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, 1, NULL);
    int persist = 1;
    sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist);
    sqlite3_close(db);
}
// Rows as SQLite reads them (with the -wal applied), or -1.
static int row_count(NSString *path)
{
    sqlite3 *db = NULL;
    int n = -1;
    if (sqlite3_open_v2(path.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE, NULL) == SQLITE_OK) {
        // Reading must not fold the -wal into the file on close.
        sqlite3_db_config(db, SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, 1, NULL);
        int persist = 1;
        sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist);
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(db, "SELECT count(*) FROM t", -1, &st, NULL) == SQLITE_OK && sqlite3_step(st) == SQLITE_ROW)
            n = sqlite3_column_int(st, 0);
        sqlite3_finalize(st);
    }
    sqlite3_close(db);
    return n;
}
static unsigned long long file_size(NSString *path)
{
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 ? (unsigned long long)st.st_size : 0;
}

int main(void)
{
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *base = [WQCanonicalVarPath(NSTemporaryDirectory().stringByResolvingSymlinksInPath) stringByAppendingPathComponent:
                          [@"WQTrashTests-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        check([fm createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:nil], @"fixture folder");
        wq_test_backup_root = [base stringByAppendingPathComponent:@"Backups"];
        wq_test_app_backup_root = [base stringByAppendingPathComponent:@"AppBackups"];
        NSString *data = [base stringByAppendingPathComponent:@"data"];
        NSString *folder = [data stringByAppendingPathComponent:@"Saves/Slot1"];
        [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *kept = [data stringByAppendingPathComponent:@"settings.plist"];
        NSString *gone = [data stringByAppendingPathComponent:@"notes.txt"];
        NSString *nested = [folder stringByAppendingPathComponent:@"game.sav"];
        put(kept, @"v1"); put(gone, @"first"); put(nested, @"progress");
        NSString *error = nil;

        check(wq_recently_deleted().count == 0, @"nothing deleted yet");
        check(wq_write(kept, bytes(@"v2"), &error), @"overwrite keeps a backup");
        check(wq_write(gone, bytes(@"second"), &error), @"overwrite before delete");
        usleep(1100000);   // a later stamp second for the delete
        check(wq_delete(gone, &error), @"delete a file");
        check(wq_delete(nested, &error), @"delete a file in a folder");
        check(rmdir(folder.fileSystemRepresentation) == 0 && rmdir(folder.stringByDeletingLastPathComponent.fileSystemRepresentation) == 0,
              @"remove the now empty folders");

        NSArray<WQDeletedItem *> *items = wq_recently_deleted();
        NSMutableSet *originals = [NSMutableSet new];
        for (WQDeletedItem *item in items) [originals addObject:item.originalPath];
        check(items.count == 2 && [originals isEqualToSet:[NSSet setWithObjects:gone, nested, nil]],
              @"lists exactly the deleted files, not the overwritten one that still exists");
        WQDeletedItem *notes = nil, *save = nil;
        for (WQDeletedItem *item in items) {
            if ([item.originalPath isEqualToString:gone]) notes = item;
            if ([item.originalPath isEqualToString:nested]) save = item;
        }
        check(has(notes.backupPath, @"second"), @"newest backup per path (the contents when deleted)");
        check(notes.date != nil && notes.size == 6, @"date and size known");

        check(wq_restore_deleted(save, &error) && has(nested, @"progress"), @"restore recreates the missing folders");
        check(wq_recently_deleted().count == 1, @"restored file leaves the list");
        put(gone, @"new file meanwhile");
        check(!wq_restore_deleted(notes, &error) && has(gone, @"new file meanwhile"), @"restore never replaces an existing file");
        check(wq_recently_deleted().count == 0, @"a path that exists again isn't listed");

        // Folder delete: everything inside goes, one backup unit, restorable.
        NSString *tree = [data stringByAppendingPathComponent:@"ADManager"];
        [fm createDirectoryAtPath:[tree stringByAppendingPathComponent:@"a/b/c"] withIntermediateDirectories:YES attributes:nil error:nil];
        put([tree stringByAppendingPathComponent:@"Backups.plist"], @"plist");
        put([tree stringByAppendingPathComponent:@"a/one.txt"], @"one");
        put([tree stringByAppendingPathComponent:@"a/b/c/deep.bin"], @"deep");
        put([tree stringByAppendingPathComponent:@"a/b/empty.dat"], @"");
        check(symlink("/etc/hosts", [tree stringByAppendingPathComponent:@"link"].fileSystemRepresentation) == 0, @"link fixture");
        check(mkfifo([tree stringByAppendingPathComponent:@"a/pipe"].fileSystemRepresentation, 0600) == 0, @"pipe fixture");
        WQTreeCount count = wq_tree_count(tree, 1000);
        check(count.regular == 4 && count.other == 2 && count.bytes == 12 && count.state == WQTreeCountExact,
              @"count tells regular files (backed up) from links and special files (not backed up)");
        WQTreeCount limited = wq_tree_count(tree, 2);
        check(limited.state == WQTreeCountLimited, @"count reports when it stopped at the limit");
        NSString *flat = [data stringByAppendingPathComponent:@"Flat"];
        [fm createDirectoryAtPath:flat withIntermediateDirectories:YES attributes:nil error:nil];
        for (int i = 0; i < 5; i++) put([flat stringByAppendingPathComponent:[NSString stringWithFormat:@"f%d", i]], @"x");
        WQTreeCount flatCount = wq_tree_count(flat, 2);
        check(flatCount.state == WQTreeCountLimited && flatCount.regular == 2, @"count stops at the limit inside one folder");
        [fm removeItemAtPath:flat error:nil];
        WQTreeCount single = wq_tree_count([tree stringByAppendingPathComponent:@"link"], 10);
        check(single.regular == 0 && single.other == 1 && single.state == WQTreeCountExact, @"count of a single link");
        NSString *locked = [data stringByAppendingPathComponent:@"Locked"];
        [fm createDirectoryAtPath:[locked stringByAppendingPathComponent:@"inner"] withIntermediateDirectories:YES attributes:nil error:nil];
        put([locked stringByAppendingPathComponent:@"inner/x"], @"x");
        check(chmod([locked stringByAppendingPathComponent:@"inner"].fileSystemRepresentation, 0) == 0, @"unreadable folder fixture");
        check(wq_tree_count(locked, 100).state == WQTreeCountUnreadable, @"count reports an unreadable folder");
        chmod([locked stringByAppendingPathComponent:@"inner"].fileSystemRepresentation, 0755);
        [fm removeItemAtPath:locked error:nil];
        check(!wq_delete(tree, &error), @"plain delete still refuses a non-empty folder");
        NSUInteger deleted = 0, progressCalls = 0;
        __block NSUInteger *calls = &progressCalls;
        NSString *unit = nil;
        check(wq_delete_tree(tree, nil, ^(NSUInteger n) { (void)n; (*calls)++; }, &deleted, &unit, &error), @"folder delete");
        check(![fm fileExistsAtPath:tree] && deleted == 6 && progressCalls == 6, @"folder and everything inside removed");
        NSArray *unitFiles = [[fm subpathsOfDirectoryAtPath:unit error:nil] filteredArrayUsingPredicate:
                              [NSPredicate predicateWithFormat:@"SELF ENDSWITH '.txt' OR SELF ENDSWITH '.bin' OR SELF ENDSWITH '.plist' OR SELF ENDSWITH '.dat'"]];
        check(unitFiles.count == 4, @"the four regular files are in one backup unit");
        NSUInteger fromTree = 0;
        WQDeletedItem *deep = nil;
        for (WQDeletedItem *item in wq_recently_deleted())
            if ([item.originalPath hasPrefix:[tree stringByAppendingString:@"/"]]) {
                fromTree++;
                if ([item.originalPath.lastPathComponent isEqualToString:@"deep.bin"]) deep = item;
            }
        check(fromTree == 4 && deep.unitFileCount == 4, @"Recently Deleted lists the folder's files");
        check(wq_restore_deleted(deep, &error) && has([tree stringByAppendingPathComponent:@"a/b/c/deep.bin"], @"deep"),
              @"a file of the deleted folder restores with its folders");
        // Cancel stops early; what was deleted is backed up.
        NSString *many = [data stringByAppendingPathComponent:@"Many"];
        [fm createDirectoryAtPath:many withIntermediateDirectories:YES attributes:nil error:nil];
        for (int i = 0; i < 5; i++) put([many stringByAppendingPathComponent:[NSString stringWithFormat:@"x%d", i]], @"x");
        __block NSUInteger seen = 0;
        check(!wq_delete_tree(many, ^BOOL { return seen >= 2; }, ^(NSUInteger n) { seen = n; }, &deleted, NULL, &error) &&
              deleted == 2 && [fm fileExistsAtPath:many], @"cancel stops after the current file");
        // Protected folders.
        check(wq_is_protected_folder(@"/private/var/mobile/Containers/Data/Application/4CE791DB-6B04-4A39-8F59-AF32BA61D494"), @"container root protected");
        check(wq_is_protected_folder(@"/private/var/mobile/Containers/Data/Application"), @"container parent protected");
        check(wq_is_protected_folder(@"/private/var/mobile"), @"shallow system folder protected");
        check(!wq_is_protected_folder(@"/private/var/mobile/Containers/Data/Application/4CE791DB-6B04-4A39-8F59-AF32BA61D494/Documents"),
              @"folders inside a container can be deleted");
        check(!wq_delete_tree(@"/private/var/mobile/Containers/Shared/AppGroup", nil, nil, NULL, NULL, &error), @"tree delete refuses protected");

        check(wq_backup_stamp_date(@"20261111-175959-512-1") != nil && wq_backup_stamp_date(@"notastamp") == nil, @"stamp dates");

        // CR-14: units are compared numerically, so counter 10 is newer than 9
        // (text order puts "-10" first and used to win as "visited last").
        check(WQBackupStampCompare(@"20261112-170500-123-9", @"20261112-170500-123-10") == NSOrderedAscending &&
              WQBackupStampCompare(@"20261112-170500-123-10", @"20261112-170500-123-9") == NSOrderedDescending &&
              WQBackupStampCompare(@"20261112-170500-123-10", @"20261112-170500-123-10") == NSOrderedSame,
              @"stamp counters compare as numbers");
        check(WQBackupStampCompare(@"20261112-170500", @"20261112-170500-000") == NSOrderedAscending &&
              WQBackupStampCompare(@"20261112-170500-123", @"20261112-170500-123-1") == NSOrderedAscending &&
              WQBackupStampCompare(@"20261112-170459-999-99", @"20261112-170500") == NSOrderedAscending,
              @"legacy stamps without milliseconds or counter order before newer fields");
        check(WQBackupStampCompare(@"20261112-170500-123-1", @"notastamp") == NSOrderedAscending, @"invalid names order after stamps");
        NSString *counted = [data stringByAppendingPathComponent:@"counted.txt"];
        for (NSString *stamp in @[@"20261112-170500-123-9", @"20261112-170500-123-10"]) {
            NSString *copy = [[wq_test_backup_root stringByAppendingPathComponent:stamp] stringByAppendingString:counted];
            [fm createDirectoryAtPath:copy.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            put(copy, [stamp hasSuffix:@"-10"] ? @"newer" : @"older");
        }
        WQDeletedItem *countedItem = nil;
        for (WQDeletedItem *item in wq_recently_deleted())
            if ([item.originalPath isEqualToString:counted]) countedItem = item;
        check(countedItem && has(countedItem.backupPath, @"newer") && [countedItem.unitPath hasSuffix:@"-10"],
              @"Recently Deleted picks the -10 unit over -9");

        // CR-15: the parent-grant memo is a fast path only. A double evicts
        // the parent's token after each use; the second missing file under
        // that parent must still be listed (it used to be omitted).
        NSString *foreignParent = @"/wq-test-foreign/Container/Documents";
        for (NSString *leaf in @[@"a.txt", @"b.txt"]) {
            NSString *copy = [[wq_test_backup_root stringByAppendingPathComponent:@"20261112-170600-000-1"]
                              stringByAppendingString:[foreignParent stringByAppendingPathComponent:leaf]];
            [fm createDirectoryAtPath:copy.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            put(copy, leaf);
        }
        NSMutableSet<NSString *> *held = [NSMutableSet new];
        __block NSUInteger grants = 0;
        wq_test_trash_grant = ^BOOL(NSString *path) { grants++; [held addObject:path]; return YES; };
        wq_test_presence = ^WQPathPresence(NSString *path) {
            if (![path hasPrefix:@"/wq-test-foreign/"]) return wq_presence_lstat(path);
            NSString *parent = path.stringByDeletingLastPathComponent;
            if (![held containsObject:parent]) return WQPathUnknown;   // no token: sandbox-denied
            [held removeObject:parent];                                // evicted after this use
            return WQPathMissing;
        };
        NSUInteger foreignListed = 0;
        for (WQDeletedItem *item in wq_recently_deleted())
            if ([item.originalPath hasPrefix:foreignParent]) foreignListed++;
        wq_test_trash_grant = nil;
        wq_test_presence = nil;
        check(foreignListed == 2 && grants == 2, @"an evicted parent token is reacquired, both missing files listed");

        // Enumeration failure is not "Nothing deleted".
        NSString *problem = nil;
        check(chmod(wq_test_backup_root.fileSystemRepresentation, 0) == 0, @"unreadable Backups fixture");
        NSArray *unreadable = wq_recently_deleted_checked(&problem);
        chmod(wq_test_backup_root.fileSystemRepresentation, 0755);
        check(unreadable == nil && problem.length, @"an unreadable Backups folder is reported, not shown as empty");
        problem = @"stale";
        check(wq_recently_deleted_checked(&problem) != nil && problem == nil, @"a readable Backups folder reports no problem");

        // A failed restore removes only the empty folders it created.
        NSString *restoreTarget = [data stringByAppendingPathComponent:@"New/Deeper/restored.txt"];
        WQDeletedItem *bogus = [WQDeletedItem new];
        bogus.originalPath = restoreTarget;
        bogus.backupPath = [base stringByAppendingPathComponent:@"no-such-backup"];
        bogus.unitPath = [wq_test_backup_root stringByAppendingPathComponent:@"20261112-170700-000-1"];
        check(!wq_restore_deleted(bogus, &error) && ![fm fileExistsAtPath:[data stringByAppendingPathComponent:@"New"]] &&
              [fm fileExistsAtPath:data], @"failed restore removes the folders it created, nothing above");
        // A SQLite database is restored with its -wal/-shm or not at all.
        NSString *dbDir = [data stringByAppendingPathComponent:@"DbSet"];
        check([fm createDirectoryAtPath:dbDir withIntermediateDirectories:YES attributes:nil error:nil], @"database fixture folder");
        NSMutableData *dbBytes = [NSMutableData dataWithBytes:"SQLite format 3" length:16];
        [dbBytes increaseLengthBy:4080];
        NSString *dbBackup = [base stringByAppendingPathComponent:@"app.sqlite.backup"];
        check([dbBytes writeToFile:dbBackup atomically:YES], @"database backup fixture");
        WQDeletedItem *db = [WQDeletedItem new];
        db.originalPath = [dbDir stringByAppendingPathComponent:@"app.sqlite"];
        db.backupPath = dbBackup;
        db.unitPath = [wq_test_backup_root stringByAppendingPathComponent:@"20261112-170800-000-1"];
        NSString *liveWAL = [db.originalPath stringByAppendingString:@"-wal"];
        check([fm createDirectoryAtPath:liveWAL withIntermediateDirectories:NO attributes:nil error:nil], @"a -wal that is not a file");
        error = nil;
        check(!wq_restore_deleted(db, &error) && error.length && ![fm fileExistsAtPath:db.originalPath],
              @"a -wal that can't be reset refuses the restore before the database is put back");
        check([fm removeItemAtPath:liveWAL error:nil], @"remove the blocking -wal");
        put(liveWAL, @"stale pages of another database");
        check(wq_restore_deleted(db, &error) && [[NSData dataWithContentsOfFile:db.originalPath] isEqual:dbBytes] &&
              [NSData dataWithContentsOfFile:liveWAL].length == 0, @"a stale -wal is emptied when the database is restored");

        // Review de650ed: a database deleted with rows only in its -wal comes
        // back with them. Delete takes its -wal and -shm along (one unit).
        NSString *walDir = [data stringByAppendingPathComponent:@"WalSet"];
        check([fm createDirectoryAtPath:walDir withIntermediateDirectories:YES attributes:nil error:nil], @"WAL fixture folder");
        NSString *walDB = [walDir stringByAppendingPathComponent:@"store.sqlite"];
        NSString *walFile = [walDB stringByAppendingString:@"-wal"], *shmFile = [walDB stringByAppendingString:@"-shm"];
        make_wal_db(walDB, 1, 3);
        check(file_size(walFile) > 0 && row_count(walDB) == 4, @"fixture: 3 of 4 rows only in the -wal");
        if (![fm fileExistsAtPath:shmFile]) put(shmFile, @"");   // as an app leaves it
        NSArray<NSString *> *along = nil;
        error = nil;
        check(wq_sqlite_delete_refusal(walFile) != nil, @"a -wal holding rows is refused on its own");
        check(!wq_delete_set_expecting(walFile, nil, &along, &error) && error.length && file_size(walFile) > 0,
              @"deleting the -wal alone leaves it in place");
        check(wq_sqlite_delete_refusal(shmFile) == nil, @"a -shm alone may go");
        check(wq_delete_set_expecting(walDB, nil, &along, &error), @"delete the database");
        check(along.count == 2 && ![fm fileExistsAtPath:walDB] && ![fm fileExistsAtPath:walFile] && ![fm fileExistsAtPath:shmFile],
              @"its -wal and -shm go along");
        WQDeletedItem *walItem = nil;
        NSUInteger listed = 0;
        for (WQDeletedItem *item in wq_recently_deleted()) {
            if (![item.originalPath hasPrefix:walDir]) continue;
            listed++;
            if ([item.originalPath isEqualToString:walDB]) walItem = item;
        }
        check(walItem && listed == 1 && walItem.unitFileCount == 3, @"listed once: the database, its unit holds all three");
        check(wq_restore_deleted(walItem, &error) && row_count(walDB) == 4, @"restored with every row its -wal held");
        // Delete Permanently (#135): the whole set goes, and no unit is left.
        NSString *permDB = [walDir stringByAppendingPathComponent:@"perm.sqlite"];
        NSString *permWAL = [permDB stringByAppendingString:@"-wal"];
        make_wal_db(permDB, 1, 3);
        NSUInteger permUnits = [fm contentsOfDirectoryAtPath:wq_test_backup_root error:nil].count;
        check(!wq_delete_set_permanently(permWAL, nil, NULL, &error) && file_size(permWAL) > 0,
              @"a -wal holding rows isn't deleted permanently on its own either");
        check(wq_delete_set_permanently(permDB, nil, &along, &error) && along.count >= 1 &&
              ![fm fileExistsAtPath:permDB] && ![fm fileExistsAtPath:permWAL], @"a database and its -wal deleted permanently");
        check([fm contentsOfDirectoryAtPath:wq_test_backup_root error:nil].count == permUnits, @"without a backup unit");
        // Review of build 142 (D1): the -wal's backup fails after the
        // database's worked. Nothing is deleted, and no unit is left that
        // Recently Deleted could offer without the -wal.
        NSString *realRoot = wq_test_backup_root;
        NSSet *unitsBefore = [NSSet setWithArray:[fm contentsOfDirectoryAtPath:realRoot error:nil]];
        wq_test_mutation_hook = ^(NSString *stage, NSString *path) {
            if (![stage isEqual:@"backedUp"] || ![path isEqual:walDB]) return;
            // Where the -wal's copy would go is taken: its backup fails.
            for (NSString *unitName in [fm contentsOfDirectoryAtPath:realRoot error:nil]) {
                if ([unitsBefore containsObject:unitName]) continue;
                NSString *target = [[realRoot stringByAppendingPathComponent:unitName] stringByAppendingString:WQCanonicalVarPath(walFile)];
                [fm createDirectoryAtPath:target withIntermediateDirectories:YES attributes:nil error:nil];
            }
        };
        error = nil;
        check(!wq_delete_set_expecting(walDB, nil, &along, &error) && error.length, @"a failed -wal backup fails the delete");
        wq_test_mutation_hook = nil;
        check([fm fileExistsAtPath:walDB] && file_size(walFile) > 0 && row_count(walDB) == 4, @"... and the whole set stays, every row");
        check([[NSSet setWithArray:[fm contentsOfDirectoryAtPath:realRoot error:nil]] isEqualToSet:unitsBefore],
              @"... and the database's backup unit is taken away again");
        BOOL offered = NO;
        for (WQDeletedItem *item in wq_recently_deleted()) offered = offered || [item.originalPath isEqualToString:walDB];
        check(!offered, @"... so Recently Deleted offers nothing without its -wal");
        // Deleting the database while its -wal stays (the old behaviour) is
        // what lost the rows: with them in one unit nothing is emptied.
        check(wq_delete_set_expecting(walDB, nil, &along, &error) && along.count >= 1, @"delete again");

        // File Backups restore over an existing database: checked first, and
        // a failure leaves the database as it was.
        make_wal_db(walDB, 2, 0);
        NSString *saved = [base stringByAppendingPathComponent:@"saved.sqlite"];
        check([fm copyItemAtPath:walDB toPath:saved error:nil], @"a backup of the 2-row database");
        sqlite3 *grow = NULL;
        sqlite3_open(walDB.fileSystemRepresentation, &grow);
        sqlite3_exec(grow, "INSERT INTO t VALUES (3); PRAGMA wal_checkpoint(TRUNCATE);", NULL, NULL, NULL);
        sqlite3_close(grow);
        [fm removeItemAtPath:walFile error:nil]; [fm removeItemAtPath:shmFile error:nil];
        check(row_count(walDB) == 3, @"the live database has 3 rows");
        [fm removeItemAtPath:walFile error:nil];
        check([fm createDirectoryAtPath:walFile withIntermediateDirectories:NO attributes:nil error:nil], @"a -wal that is a folder");
        NSData *before = [NSData dataWithContentsOfFile:walDB];
        NSMutableArray *units = [NSMutableArray new];
        error = nil;
        check(!wq_restore_file_set(walDB, saved, YES, units, &error) && error.length &&
              [[NSData dataWithContentsOfFile:walDB] isEqual:before] && units.count == 0,
              @"File Backups refuses before writing when the -wal can't be reset");
        [fm removeItemAtPath:walFile error:nil];
        check(wq_restore_file_set(walDB, saved, YES, units, &error) && row_count(walDB) == 2 && units.count >= 1,
              @"File Backups restore writes the database back and keeps the replaced one in Backups");
        // Review of build 142 (D4): the version a restore replaces had rows
        // only in its -wal. Its database and -wal go into one unit, so the
        // normal restore of that unit brings every row back.
        for (NSString *member in @[walDB, walFile, shmFile]) [fm removeItemAtPath:member error:nil];
        make_wal_db(walDB, 1, 2);
        check(row_count(walDB) == 3 && file_size(walFile) > 0, @"fixture: 2 of 3 rows only in the -wal");
        NSMutableArray<NSString *> *grouped = [NSMutableArray new];
        check(wq_restore_file_set(walDB, saved, YES, grouped, &error) && row_count(walDB) == 2 && grouped.count == 1,
              @"a set restore keeps what it replaced in one unit");
        NSString *previous = wq_unit_file(grouped.firstObject, walDB);
        check(file_size(previous) > 0 && file_size([previous stringByAppendingString:@"-wal"]) > 0,
              @"... the database and its -wal side by side");
        check(wq_restore_file_set(walDB, previous, YES, [NSMutableArray new], &error) && row_count(walDB) == 3,
              @"restoring that unit brings back the rows that were only in the -wal");
        // Replace All joins the units the same way: a unit handed in is used.
        NSString *joinA = [walDir stringByAppendingPathComponent:@"join-a.txt"], *joinB = [walDir stringByAppendingPathComponent:@"join-b.txt"];
        NSString *newBytes = [base stringByAppendingPathComponent:@"join-new.txt"];
        put(joinA, @"a"); put(joinB, @"b"); put(newBytes, @"new");
        NSString *joined = nil, *joinedFile = nil;
        check(wq_write_from_file_keeping(joinA, newBytes, nil, &joined, &joinedFile, &error) && joined, @"first file makes the unit");
        NSString *again = joined;
        check(wq_write_from_file_keeping(joinB, newBytes, nil, &again, &joinedFile, &error) && [again isEqualToString:joined] &&
              has(wq_unit_file(joined, joinB), @"b") && has(wq_unit_file(joined, joinA), @"a"), @"the second joins it");
        NSString *foreign = @"/tmp/not-a-unit";
        check(!wq_write_from_file_keeping(joinB, newBytes, nil, &foreign, &joinedFile, &error) && has(joinB, @"new") && !foreign,
              @"a unit outside Backups is refused before anything is written");
        put(walFile, @"x");
        check(!wq_restore_file_set(walDB, saved, NO, [NSMutableArray new], &error), @"not replacing: refuses an existing file");
        [fm removeItemAtPath:walFile error:nil];

        // Import (review de650ed): a database isn't put under the -wal of the
        // one that is there, and a -wal isn't put beside a database it
        // doesn't belong to.
        make_wal_db(walDB, 1, 2);
        NSSet *dbOnly = [NSSet setWithObject:@"store.sqlite"];
        NSSet *dbAndWal = [NSSet setWithObjects:@"store.sqlite", @"store.sqlite-wal", nil];
        check(wq_sqlite_import_refusal(walDB, dbOnly) != nil, @"import refuses a database over one with rows in its -wal");
        check(wq_sqlite_import_refusal(walDB, dbAndWal) == nil, @"the import may replace the set when it brings the -wal");
        check(wq_sqlite_import_refusal(walFile, [NSSet setWithObject:@"store.sqlite-wal"]) != nil,
              @"a -wal alone isn't imported beside a database that is here");
        check(wq_sqlite_import_refusal(walFile, dbAndWal) == nil, @"a -wal with its database may be imported");
        check(wq_sqlite_import_refusal(shmFile, [NSSet setWithObject:@"store.sqlite-shm"]) == nil, @"a -shm is harmless");
        check(wq_sqlite_import_refusal([walDir stringByAppendingPathComponent:@"other.sqlite"], dbOnly) == nil,
              @"a new database is never refused");
        // Review of build 142 (D3): no database by that name, but a -wal or
        // hot -journal of an earlier one is still there.
        NSString *orphanDB = [walDir stringByAppendingPathComponent:@"orphan.sqlite"];
        NSString *orphanWal = [orphanDB stringByAppendingString:@"-wal"];
        put(orphanWal, @"rows of an earlier database");
        NSSet *orphanOnly = [NSSet setWithObject:@"orphan.sqlite"];
        check(wq_sqlite_import_refusal(orphanDB, orphanOnly) != nil, @"a database isn't imported under an orphaned -wal");
        check(wq_sqlite_import_refusal(orphanDB, [NSSet setWithObjects:@"orphan.sqlite", @"orphan.sqlite-wal", nil]) == nil,
              @"an import that brings its own -wal replaces the orphan");
        NSString *freeName = wq_free_family_name_in(walDir, @"orphan.sqlite", [NSMutableSet new]);
        check(freeName && ![freeName isEqualToString:@"orphan.sqlite"] && has(orphanWal, @"rows of an earlier database"),
              @"Keep Both picks a name whose companions are free, and the orphan stays");
        NSString *hotDB = [walDir stringByAppendingPathComponent:@"hot.db"], *hotJournal = [hotDB stringByAppendingString:@"-journal"];
        static const unsigned char hotHeader[] = { 0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7, 1, 2, 3, 4 };
        [[NSData dataWithBytes:hotHeader length:sizeof hotHeader] writeToFile:hotJournal atomically:NO];
        check(wq_sqlite_import_refusal(hotDB, [NSSet setWithObject:@"hot.db"]) != nil, @"a database isn't imported under a hot -journal");
        [[NSMutableData dataWithLength:512] writeToFile:hotJournal atomically:NO];
        check(wq_sqlite_import_refusal(hotDB, [NSSet setWithObject:@"hot.db"]) == nil, @"a zeroed (cleanly closed) -journal holds nothing");
        [fm removeItemAtPath:orphanWal error:nil]; [fm removeItemAtPath:hotJournal error:nil];
        NSString *older = [base stringByAppendingPathComponent:@"older.txt"], *plain = [walDir stringByAppendingPathComponent:@"plain.txt"];
        put(plain, @"old"); put(older, @"new");
        NSString *keptUnit = nil, *keptFile = nil;
        check(wq_write_from_file_keeping(plain, older, wq_file_version(plain), &keptUnit, &keptFile, &error) && has(plain, @"new") &&
              has(keptFile, @"old") && [keptFile hasPrefix:keptUnit], @"the replaced file's backup is handed back for a rollback");

        // Import Folder → Merge and Replace (issue #132).
        NSString *(^at)(NSString *, NSString *) = ^(NSString *dir, NSString *name) { return [dir stringByAppendingPathComponent:name]; };
        NSString *from = at(base, @"picked/Documents"), *into = at(base, @"app/Documents");
        void (^fixture)(void) = ^{
            [fm removeItemAtPath:at(base, @"picked") error:nil]; [fm removeItemAtPath:at(base, @"app") error:nil];
            for (NSString *dir in @[at(from, @"saves"), at(from, @"mods/deep"), at(into, @"saves")])
                [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            put(at(from, @"saves/slot1"), @"new save"); put(at(into, @"saves/slot1"), @"old save");
            put(at(into, @"saves/slot2"), @"only here"); put(at(from, @"added.txt"), @"added");
            put(at(from, @"mods/deep/mod"), @"mod"); put(at(into, @"config"), @"old config"); put(at(from, @"config"), @"new config");
            symlink("added.txt", at(from, @"link").fileSystemRepresentation);
            mkfifo(at(from, @"pipe").fileSystemRepresentation, 0600);
            put(at(from, kWQMetadataPlistName), @"iOS's own");
            // The database here has rows only in its -wal; the import brings
            // a database without one.
            make_wal_db(at(into, @"game.db"), 1, 2);
            make_wal_db(at(from, @"game.db"), 5, 0);
            for (NSString *suffix in @[@"-wal", @"-shm"]) [fm removeItemAtPath:[at(from, @"game.db") stringByAppendingString:suffix] error:nil];
        };
        NSUInteger (^unitCount)(void) = ^{ return [fm contentsOfDirectoryAtPath:wq_test_backup_root error:nil].count; };
        BOOL (^untouched)(void) = ^BOOL {
            return has(at(into, @"saves/slot1"), @"old save") && has(at(into, @"saves/slot2"), @"only here") && has(at(into, @"config"), @"old config") &&
                ![fm fileExistsAtPath:at(into, @"added.txt")] && ![fm fileExistsAtPath:at(into, @"mods")] && !wq_link_target(at(into, @"link")) &&
                row_count(at(into, @"game.db")) == 3;
        };
        fixture();
        NSUInteger replacedCount = 0, backupsBefore = unitCount();
        error = nil;
        check(wq_merge_tree(from, into, &replacedCount, &error) && replacedCount == 3, @"a folder is merged and says how many files it replaced");
        check(has(at(into, @"saves/slot1"), @"new save") && has(at(into, @"config"), @"new config") && has(at(into, @"added.txt"), @"added") &&
              has(at(into, @"mods/deep/mod"), @"mod") && [wq_link_target(at(into, @"link")) isEqualToString:@"added.txt"], @"... with new and replaced items in place");
        check(has(at(into, @"saves/slot2"), @"only here"), @"... files only here stay");
        check(![fm fileExistsAtPath:at(into, @"pipe")] && ![fm fileExistsAtPath:at(into, kWQMetadataPlistName)], @"... pipes and iOS's metadata file are left out");
        check(row_count(at(into, @"game.db")) == 5, @"... the old -wal is not applied to the imported database");
        check(unitCount() == backupsBefore + 1, @"... everything replaced is in one backup");
        NSString *mergeUnit = nil;
        for (NSString *name in [fm contentsOfDirectoryAtPath:wq_test_backup_root error:nil])
            if (has(wq_unit_file(at(wq_test_backup_root, name), at(into, @"config")), @"old config")) mergeUnit = at(wq_test_backup_root, name);
        check(mergeUnit && has(wq_unit_file(mergeUnit, at(into, @"saves/slot1")), @"old save"), @"... with the previous versions");
        check(wq_restore_file_set(at(into, @"game.db"), wq_unit_file(mergeUnit, at(into, @"game.db")), YES, [NSMutableArray new], &error) &&
              row_count(at(into, @"game.db")) == 3, @"... and restoring the database from it brings its -wal rows back");

        // A failure half way: every kind of change is taken back.
        for (NSString *stopAfter in @[@"game.db-wal", @"config", @"game.db", @"added.txt", @"mods"]) {
            fixture();
            backupsBefore = unitCount();
            wq_test_tree_hook = ^(NSString *stage, NSString *path) {
                // The rest of the import disappears: whatever comes next fails.
                if ([stage isEqual:@"merged"] && [path.lastPathComponent isEqual:stopAfter]) [fm removeItemAtPath:from error:nil];
                if ([stage isEqual:@"merged"] && [stopAfter isEqual:@"mods"] && [path.lastPathComponent isEqual:@"mods"]) put(at(into, @"link"), @"theirs");
            };
            error = nil;
            BOOL merged = wq_merge_tree(from, into, &replacedCount, &error);
            wq_test_tree_hook = nil;
            if ([stopAfter isEqual:@"mods"]) {
                check(has(at(into, @"link"), @"theirs"), @"an item that appeared meanwhile is neither replaced nor removed");
                [fm removeItemAtPath:at(into, @"link") error:nil];
            }
            check(!merged && !replacedCount && [error containsString:@"put back as it was"] && untouched(),
                  [NSString stringWithFormat:@"a merge that fails after %@ puts everything back", stopAfter]);
            check(unitCount() <= backupsBefore + 1, @"... without leaving copies of the import in Backups");
        }

        // Refused before the first change.
        void (^refused)(NSString *) = ^(NSString *name) {
            NSUInteger was = unitCount();
            NSString *why = nil;
            check(!wq_merge_tree(from, into, NULL, &why) && [why containsString:@"Nothing was changed."] && unitCount() == was &&
                  has(at(into, @"config"), @"old config") && ![fm fileExistsAtPath:at(into, @"added.txt")], name);
        };
        fixture(); [fm removeItemAtPath:at(from, @"saves") error:nil]; put(at(from, @"saves"), @"a file");
        refused(@"a file is not merged over a folder");
        fixture(); [fm removeItemAtPath:at(into, @"saves") error:nil]; symlink("/tmp", at(into, @"saves").fileSystemRepresentation);
        refused(@"a folder is not merged through a link");
        fixture(); [fm removeItemAtPath:at(from, @"game.db") error:nil]; put(at(from, @"game.db-wal"), @"rows of another database");
        refused(@"a -wal without its database is not put beside the one here");
        fixture(); chmod(at(into, @"config").fileSystemRepresentation, 0400);
        refused(@"a file that can't be written refuses the merge up front");
        fixture();
        int holder = open(at(into, @"game.db").fileSystemRepresentation, O_RDONLY);
        check(flock(holder, LOCK_SH) == 0, @"another holder locks the database");
        refused(@"a database in use refuses the merge up front");
        close(holder);
        check(!wq_merge_tree(into, into, NULL, &error) && !wq_merge_tree(at(base, @"app"), into, NULL, &error) &&
              !wq_merge_tree(into, at(base, @"app"), NULL, &error), @"a folder is not merged with itself, its parent or its child");

        // Move Here → Merge and Replace (issue #134): the same merge, but the
        // source is gone afterwards.
        NSString *app = at(base, @"app");
        NSArray<NSString *> *(^listing)(NSString *) = ^NSArray<NSString *> *(NSString *dir) {
            return [[fm subpathsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)];
        };
        void (^moveFixture)(void) = ^{
            fixture();
            // These two always stay in the source; see below.
            [fm removeItemAtPath:at(from, @"pipe") error:nil]; [fm removeItemAtPath:at(from, kWQMetadataPlistName) error:nil];
        };
        BOOL left = YES;
        moveFixture();
        struct stat was, now;
        check(wq_stat(at(from, @"mods"), &was), @"the new folder is there before the move");
        backupsBefore = unitCount();
        error = nil;
        check(wq_move_merging(from, app, wq_item_identity(from), &replacedCount, &left, &error) && replacedCount == 3 && !left,
              @"a folder is moved into the one of the same name");
        check(has(at(into, @"saves/slot1"), @"new save") && has(at(into, @"config"), @"new config") && has(at(into, @"added.txt"), @"added") &&
              has(at(into, @"mods/deep/mod"), @"mod") && has(at(into, @"saves/slot2"), @"only here") &&
              [wq_link_target(at(into, @"link")) isEqualToString:@"added.txt"] && row_count(at(into, @"game.db")) == 5, @"... merged like an import");
        check(wq_stat(at(into, @"mods"), &now) && now.st_ino == was.st_ino, @"... new items are moved, not copied");
        check(![fm fileExistsAtPath:from], @"... and the old folder is gone");
        check(unitCount() == backupsBefore + 1, @"... with one backup, and none of the moved files");

        // A database whose newest rows are only in its -wal moves with them.
        moveFixture();
        [fm removeItemAtPath:at(from, @"game.db") error:nil];
        make_wal_db(at(from, @"game.db"), 4, 3);
        error = nil;
        check(wq_move_merging(from, app, nil, NULL, &left, &error) && !left && row_count(at(into, @"game.db")) == 7 && ![fm fileExistsAtPath:from],
              @"a database moves together with the rows in its -wal");

        // A failure half way puts both folders back.
        for (NSString *stopAfter in @[@"game.db-wal", @"config", @"game.db", @"added.txt", @"mods"]) {
            moveFixture();
            NSArray *sourceBefore = listing(from), *targetBefore = listing(into);
            wq_test_tree_hook = ^(NSString *stage, NSString *path) {
                // Written to by its app after the plan was made.
                if ([stage isEqual:@"merged"] && [path.lastPathComponent isEqual:stopAfter]) put(at(from, @"saves/slot1"), @"newer save");
            };
            error = nil;
            BOOL moved = wq_move_merging(from, app, nil, &replacedCount, &left, &error);
            wq_test_tree_hook = nil;
            check(!moved && !replacedCount && [error containsString:@"The move stopped, and everything was put back"] && untouched(),
                  [NSString stringWithFormat:@"a move that fails after %@ puts the destination back", stopAfter]);
            check([listing(from) isEqual:sourceBefore] && [listing(into) isEqual:targetBefore] && has(at(from, @"saves/slot1"), @"newer save") &&
                  has(at(from, @"mods/deep/mod"), @"mod") && has(at(from, @"config"), @"new config") && row_count(at(from, @"game.db")) == 5,
                  @"... and the source, with what was written meanwhile");
        }

        // Changed, or new, while the source is cleared: it stays.
        moveFixture();
        wq_test_tree_hook = ^(NSString *stage, NSString *path) {
            if ([stage isEqual:@"mergeClear"] && [path.lastPathComponent isEqual:@"slot1"]) {
                put(path, @"newer save"); put(at(from, @"late"), @"late");
            }
        };
        error = nil;
        BOOL finished = wq_move_merging(from, app, nil, NULL, &left, &error);
        wq_test_tree_hook = nil;
        check(finished && left && [listing(from) isEqual:(@[@"late", @"saves", @"saves/slot1"])] && has(at(from, @"saves/slot1"), @"newer save"),
              @"what changed at the last moment stays in the source, and it is said so");
        fixture();
        check(wq_move_merging(from, app, nil, NULL, &left, &error) && left && [listing(from) isEqual:([@[kWQMetadataPlistName, @"pipe"] sortedArrayUsingSelector:@selector(compare:)])],
              @"pipes and iOS's metadata file stay in the source");

        // Refused before the first change.
        void (^moveRefused)(NSDictionary *, NSString *) = ^(NSDictionary *identity, NSString *name) {
            NSArray *sourceBefore = listing(from), *targetBefore = listing(into);
            NSUInteger units = unitCount();
            check(!wq_move_merging(from, app, identity, NULL, NULL, NULL) && [listing(from) isEqual:sourceBefore] &&
                  [listing(into) isEqual:targetBefore] && unitCount() == units && has(at(into, @"config"), @"old config"), name);
        };
        moveFixture(); moveRefused(wq_item_identity(into), @"a folder replaced since it was selected is not moved");
        moveFixture(); [fm removeItemAtPath:at(from, @"saves") error:nil]; put(at(from, @"saves"), @"a file");
        moveRefused(nil, @"a file is not moved over a folder");
        moveFixture();
        holder = open(at(from, @"game.db").fileSystemRepresentation, O_RDONLY);
        check(flock(holder, LOCK_SH) == 0, @"another holder locks the source database");
        moveRefused(nil, @"a source database in use refuses the move up front");
        close(holder);
        check(!wq_move_merging(from, from.stringByDeletingLastPathComponent, nil, NULL, NULL, &error) && !wq_move_merging(app, into, nil, NULL, NULL, &error) &&
              [fm fileExistsAtPath:at(from, @"config")], @"a folder is not merged into itself or a folder inside it");

        // Several items: only the folders that were asked about are merged.
        moveFixture();
        NSString *other = at(base, @"picked/other.txt");
        put(other, @"other");
        NSMutableArray<NSString *> *stayed = [NSMutableArray new];
        check(wq_move_batch(@[from, other], nil, app, &error) == 1 && [error containsString:@"already there"] && untouched() && has(at(app, @"other.txt"), @"other"),
              @"without the answer, an existing folder is still refused");
        check(wq_move_batch_merging(@[from], nil, app, [NSSet setWithObject:from], &replacedCount, stayed, &error) == 0 && replacedCount == 3 && !stayed.count &&
              ![fm fileExistsAtPath:from], @"with it, the folder is merged");
        moveFixture(); [fm removeItemAtPath:into error:nil];
        check(wq_move_merging(from, app, nil, &replacedCount, &left, &error) && !left && !replacedCount && has(at(into, @"config"), @"new config") &&
              ![fm fileExistsAtPath:from], @"a destination folder that went meanwhile makes it a plain move");
        [fm removeItemAtPath:base error:nil];
        puts("All Recently Deleted tests passed.");
    }
    return 0;
}
