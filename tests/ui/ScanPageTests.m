#import <XCTest/XCTest.h>
#import "../../AxsCacheKeeperDiagnostics.h"
// The visual harness already owns a CKScanPage navigation substitute. Compile the
// actual product implementation under an isolated class name, unchanged behavior.
#define CKScanPage AxsCacheKeeperActualScanPage
#import "../../Prefs/ScanPage.m"
#undef CKScanPage

@interface AxsCacheKeeperScanFixture : AxsCacheKeeperActualScanPage
@property(nonatomic,copy) NSString *axs_cachekeeper_folder,*axs_cachekeeper_lastMessage;
@property(nonatomic,strong) XCTestExpectation *axs_cachekeeper_appeared;
@property(atomic,copy) NSDictionary *axs_cachekeeper_currentRelease,*axs_cachekeeper_currentContainers;
@property(nonatomic,copy) NSString *axs_cachekeeper_openedPath;
@end
@implementation AxsCacheKeeperScanFixture
- (NSString *)file:(NSString *)name {return [self.axs_cachekeeper_folder stringByAppendingPathComponent:name];}
- (void)message:(NSString *)text {self.axs_cachekeeper_lastMessage=text;}
- (NSDictionary *)axs_cachekeeper_release_for_bundle:(NSString *)bundle {
    NSAssert(!NSThread.isMainThread,@"安装身份只能在后台队列复核");
    return self.axs_cachekeeper_currentRelease ?: @{};
}
- (NSDictionary *)axs_cachekeeper_containers_for_bundle:(NSString *)bundle {
    NSAssert(!NSThread.isMainThread,@"容器只能在后台队列复核");
    return self.axs_cachekeeper_currentContainers;
}
- (void)axs_cachekeeper_open_filza:(NSString *)path { self.axs_cachekeeper_openedPath=path; }
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];[self.axs_cachekeeper_appeared fulfill];self.axs_cachekeeper_appeared=nil;
}
@end

@interface AxsCacheKeeperScanPageTests : XCTestCase <UINavigationControllerDelegate>
@property(nonatomic,strong) UIWindow *window,*previousWindow;
@property(nonatomic,strong) AxsCacheKeeperScanFixture *page;
@property(nonatomic,weak) UINavigationController *expectedNavigation;
@property(nonatomic,weak) UIViewController *expectedController;
@property(nonatomic,strong) XCTestExpectation *navigationFinished;
@property(nonatomic,copy) NSString *folder;
@end
@implementation AxsCacheKeeperScanPageTests
- (void)setUp {
    [super setUp];self.folder=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:[self.folder stringByAppendingPathComponent:@"Status"] withIntermediateDirectories:YES attributes:nil error:NULL];
    self.page=[AxsCacheKeeperScanFixture new];self.page.axs_cachekeeper_folder=self.folder;self.page.bundle=[@"dev.local.scanpage." stringByAppendingString:[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""]];self.page.appName=@"扫描测试";
    [@{self.page.bundle:@{@"enabled":@NO}} writeToFile:[self.page file:@"appEnabled.plist"] atomically:YES];
    XCTestExpectation *appeared=[self expectationWithDescription:@"UIKit completed ScanPage's initial appearance"];
    self.page.axs_cachekeeper_appeared=appeared;
    self.previousWindow=UIApplication.sharedApplication.delegate.window;self.window=[[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];self.window.rootViewController=[[UINavigationController alloc] initWithRootViewController:self.page];[self.window makeKeyAndVisible];[self.page loadViewIfNeeded];
    [self waitForExpectations:@[appeared] timeout:5];
    [self axs_cachekeeper_wait_for_release_queue];
    XCTAssertEqual([self.page tableView:self.page.tableView numberOfRowsInSection:0],8);
}
- (void)navigationController:(UINavigationController *)navigationController didShowViewController:(UIViewController *)viewController animated:(BOOL)animated {
    (void)animated;
    if (self.navigationFinished && navigationController==self.expectedNavigation && viewController==self.expectedController) {
        [self.navigationFinished fulfill];self.navigationFinished=nil;self.expectedNavigation=nil;self.expectedController=nil;
    }
}
- (void)tearDown {
    [self.page.timer invalidate];[self.page.statusTimer invalidate];
    self.window.hidden=YES;self.window.rootViewController=nil;[self.previousWindow makeKeyWindow];self.page=nil;self.window=nil;
    [NSFileManager.defaultManager removeItemAtPath:self.folder error:NULL];[super tearDown];
}
- (NSDictionary *)axs_cachekeeper_progress:(NSString *)state {
    return @{@"state":state,@"slices":@2,@"entriesVisited":@10,@"rootsCompleted":@0,@"rootsTotal":@1,@"entryLimit":@100,@"sliceEntryLimit":@10,@"maxOpenDirectories":@2,@"wallTimeLimitSeconds":@300};
}
- (void)axs_cachekeeper_receipt:(NSString *)state error:(NSString *)error {
    NSMutableDictionary *diagnostics=axs_cachekeeper_scan_diagnostics_new();diagnostics[@"measurementComplete"]=@NO;
    NSMutableDictionary *record=[@{@"bundle":self.page.bundle,@"token":self.page.token,@"rows":@[],@"previousRows":@[],@"updated":NSDate.date,@"complete":@NO,@"scanDiagnostics":diagnostics,@"scanProgress":[self axs_cachekeeper_progress:state]} mutableCopy];
    if (error) record[@"error"]=error;
    XCTAssertTrue([record writeToURL:[NSURL fileURLWithPath:[self.page file:@"scan.plist"]] error:NULL]);
}
- (void)axs_cachekeeper_saveCleanupHistory {
    NSDictionary *context=axs_cachekeeper_cleanup_context(@"clean",YES,YES,NO,YES,@"0.7.2-188.1",@"1.0",@"110",@"platform-cache:2",@[],@[],@[]);
    NSDictionary *round=@{@"roundID":@"saved-round",@"finishedAt":[NSDate dateWithTimeIntervalSince1970:1700000000],
        @"removed":@3,@"bytes":@36,@"failed":@1,@"endReason":@4,@"coverageComplete":@NO,@"context":context,@"releaseEvidence":@{@"state":@"notRecorded"}};
    NSDictionary *report=@{@"removed":@3,@"bytes":@36,@"failed":@0,@"updated":[NSDate dateWithTimeIntervalSince1970:1700001000],
        @"confirmedRoundID":@"saved-round",@"cleanupContext":context,@"lastEffectiveCleanup":round,
        @"cleanupHistory":@{@"schemaVersion":@1,@"state":@"recorded",@"capacity":@16,@"truncatedCount":@0,@"rounds":@[round]}};
    XCTAssertTrue(([report writeToFile:[self.page file:[NSString stringWithFormat:@"Status/%@.auto.plist",self.page.bundle]] atomically:YES]));
}
- (void)axs_cachekeeper_assertHistoryWithHint:(NSString *)hint {
    self.page.displayCache=nil;
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    NSString *text=cell.detailTextLabel.text;
    NSDateFormatter *formatter=[NSDateFormatter new];formatter.locale=[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    formatter.timeZone=NSTimeZone.localTimeZone;formatter.dateFormat=@"yyyy-MM-dd HH:mm:ss";
    NSString *savedTime=[formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:1700000000]];
    NSDictionary *facts=@{self.page.actionStatus:@1,hint:@1,@"累计清理 3 个":@1,@"最近一轮：":@1,@"最近实际清理：":@1,
        savedTime:@2,@"3 项 /":@2,@"只清理":@2,@"插件 0.7.2-188.1":@2,@"APP 1.0（构建 110）":@2,
        @"该轮失败 1 项":@2,@"该轮已中止":@2,@"该轮覆盖未完整":@2};
    for (NSString *fact in facts) {
        NSUInteger count=[text componentsSeparatedByString:fact].count-1;
        XCTAssertEqual(count,[facts[fact] unsignedIntegerValue],@"HISTORY_CONFIGURATION: expected saved fact %@ exactly %@ times in %@",fact,facts[fact],text);
    }
    XCTAssertTrue([text hasPrefix:[self.page.actionStatus stringByAppendingString:@"\n"]],@"HISTORY_CONFIGURATION: action status must remain the first line");
    XCTAssertTrue([text hasSuffix:hint],@"HISTORY_CONFIGURATION: current configuration hint must follow the retained history");
    NSRange total=[cell.detailTextLabel.text rangeOfString:@"累计清理 "];
    XCTAssertNotEqual(total.location,NSNotFound,@"HISTORY_CONFIGURATION: current hint must not erase cumulative cleanup");
    if (total.location!=NSNotFound) {
        XCTAssertEqualObjects([cell.detailTextLabel.attributedText attribute:NSForegroundColorAttributeName atIndex:total.location effectiveRange:NULL],UIColor.systemRedColor,@"The retained cumulative cleanup line must keep its red emphasis");
        XCTAssertNotEqualObjects([cell.detailTextLabel.attributedText attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL],UIColor.systemRedColor,@"Action status must not inherit the historical red range");
    }
}
- (void)testScanDeltaUsesTwoIndependentCompleteSnapshotsFromOneContainer {
    self.page.token=@"delta";
    NSDictionary *priorRow=@{@"path":@"Library/Caches",@"bytes":@2097152,@"complete":@YES};
    NSDictionary *currentRow=@{@"path":@"Library/Caches",@"bytes":@1048576,@"complete":@YES};
    NSDate *now=[NSDate dateWithTimeIntervalSince1970:1700000100];
    NSDictionary *prior=@{@"home":@"/same",@"updated":[now dateByAddingTimeInterval:-1],@"rows":@[priorRow]};
    NSDictionary *current=@{@"home":@"/same",@"updated":now,@"rows":@[currentRow]};
    NSString *(^detail)(NSDictionary *,NSDictionary *)=^NSString *(NSDictionary *before,NSDictionary *after) {
        NSMutableDictionary *receipt=[after mutableCopy];receipt[@"previousRows"]=before[@"rows"];
        receipt[@"recentScans"]=@[before,after];receipt[@"bundle"]=self.page.bundle;receipt[@"token"]=self.page.token;
        XCTAssertTrue([receipt writeToFile:[self.page file:@"scan.plist"] atomically:YES]);
        [self.page check];
        return [self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]].detailTextLabel.text;
    };
    NSString *valid=detail(prior,current);
    XCTAssertTrue([valid containsString:@"较上次大小快照变化 -1.00 MB"] && [valid containsString:@"需至少"]);
    NSMutableDictionary *changed=[prior mutableCopy];changed[@"home"]=@"/other";
    XCTAssertFalse([detail(changed,current) containsString:@"较上次"]);
    changed[@"home"]=@"/same";changed[@"rows"]=@[@{@"path":@"Library/Caches",@"bytes":@0,@"complete":@NO}];
    XCTAssertFalse([detail(changed,current) containsString:@"较上次"]);
    XCTAssertFalse([detail(prior,changed) containsString:@"较上次"]);
    XCTAssertFalse([detail(current,current) containsString:@"较上次"]);
}
- (void)testForeignReceiptWithSameTokenDoesNotHideMatchingHistory {
    [self.page scan];
    [self axs_cachekeeper_receipt:@"saveFailed" error:@"本次未完成"];
    NSMutableDictionary *saved=[[NSDictionary dictionaryWithContentsOfFile:[self.page file:@"scan.plist"]] mutableCopy];
    saved[@"scanProgress"]=[self axs_cachekeeper_progress:@"cancelled"];saved[@"error"]=@"当前应用已停止";
    XCTAssertTrue(([@{self.page.bundle:saved} writeToFile:[self.page file:@"snapshots.plist"] atomically:YES]));
    saved[@"bundle"]=@"dev.local.another";saved[@"error"]=@"其他应用";
    XCTAssertTrue([saved writeToFile:[self.page file:@"scan.plist"] atomically:YES]);
    [self.page check];
    XCTAssertNil(self.page.timer);
    XCTAssertEqualObjects(self.page.axs_cachekeeper_lastMessage,@"当前应用已停止");
    XCTAssertEqualObjects(self.page.axs_cachekeeper_scanSnapshot[@"bundle"],self.page.bundle);
}
- (void)testUpgradeKeepsPriorSizeReadOnlyUntilNewScan {
    NSDictionary *old=@{@"version":@"1.0",@"build":@"1"},*new=@{@"version":@"1.0",@"build":@"2"};
    NSDictionary *row=@{@"path":@"Library/Caches",@"manageable":@YES,@"bytes":@1048576,@"complete":@YES};
    NSMutableDictionary *receipt=[@{@"bundle":self.page.bundle,@"rows":@[row],@"scanRelease":old,
        @"home":self.folder,@"complete":@YES,@"updated":NSDate.date} mutableCopy];
    AxsCacheKeeperScanFixture *page=self.page;
    page.installedRelease=new;page.axs_cachekeeper_currentRelease=new;page.token=@"old";
    page.axs_cachekeeper_currentContainers=@{@"home":[NSURL fileURLWithPath:self.folder]};
    receipt[@"token"]=page.token;
    receipt[@"scanProgress"]=[self axs_cachekeeper_progress:@"complete"];receipt[@"scanDiagnostics"]=axs_cachekeeper_scan_diagnostics_new();
    XCTAssertTrue(([@{page.bundle:receipt} writeToFile:[page file:@"snapshots.plist"] atomically:YES]));
    [page axs_cachekeeper_refresh_visible_release];
    XCTAssertTrue(page.axs_cachekeeper_refreshPending);
    [page check];[self axs_cachekeeper_wait_for_release_queue];
    NSIndexPath *path=[NSIndexPath indexPathForRow:0 inSection:1];
    UITableViewCell *cell=[page tableView:page.tableView cellForRowAtIndexPath:path];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"版本已变化"]);
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"1.00 MB"]);
    XCTAssertNil(cell.accessoryView);
    XCTAssertTrue(page.enableAllButton.enabled);
    XCTAssertNil([page tableView:page.tableView contextMenuConfigurationForRowAtIndexPath:path point:CGPointZero]);
    receipt[@"scanRelease"]=new;receipt[@"token"]=@"refreshed";page.token=receipt[@"token"];
    XCTAssertTrue(([@{page.bundle:receipt} writeToFile:[page file:@"snapshots.plist"] atomically:YES]));
    [page check];[self axs_cachekeeper_wait_for_release_queue];
    cell=[page tableView:page.tableView cellForRowAtIndexPath:path];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"历史容器未确认"]);
    XCTAssertNil(cell.accessoryView);
    XCTAssertNil([page tableView:page.tableView contextMenuConfigurationForRowAtIndexPath:path point:CGPointZero]);
    receipt[@"token"]=@"with-roots";page.token=receipt[@"token"];
    receipt[@"scanRoots"]=axs_cachekeeper_scan_roots(page.axs_cachekeeper_currentContainers[@"home"],@{});
    XCTAssertTrue(([@{page.bundle:receipt} writeToFile:[page file:@"snapshots.plist"] atomically:YES]));
    [page check];[self axs_cachekeeper_wait_for_release_queue];
    cell=[page tableView:page.tableView cellForRowAtIndexPath:path];
    XCTAssertFalse([cell.detailTextLabel.text containsString:@"版本已变化"]);
    XCTAssertTrue([(UISwitch *)cell.accessoryView isEnabled]);
    XCTAssertNil(page.axs_cachekeeper_lastMessage);
}
- (NSIndexPath *)axs_cachekeeper_visible_directory {
    NSDictionary *release=@{@"version":@"1.0",@"build":@"1"};
    NSDictionary *row=@{@"path":@"Library/Caches",@"manageable":@YES,@"bytes":@1048576,@"complete":@YES};
    NSDictionary *shared=@{@"path":@"Group/group.test/Library/Caches",@"readOnly":@YES,@"bytes":@524288,@"complete":@YES};
    NSString *group=[self.folder stringByAppendingPathComponent:@"shared"];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:group withIntermediateDirectories:YES attributes:nil error:NULL]);
    self.page.axs_cachekeeper_currentRelease=release;
    self.page.axs_cachekeeper_currentContainers=@{@"home":[NSURL fileURLWithPath:self.folder],@"groups":@{@"group.test":[NSURL fileURLWithPath:group]}};
    self.page.installedRelease=release;self.page.token=@"visible";
    NSDictionary *receipt=@{@"bundle":self.page.bundle,@"token":self.page.token,@"rows":@[row,shared],@"scanRelease":release,
        @"scanProgress":[self axs_cachekeeper_progress:@"complete"],@"scanDiagnostics":axs_cachekeeper_scan_diagnostics_new(),
        @"scanRoots":axs_cachekeeper_scan_roots(self.page.axs_cachekeeper_currentContainers[@"home"],self.page.axs_cachekeeper_currentContainers[@"groups"]),
        @"groups":@{@"group.test":group},@"home":self.folder,@"complete":@YES,@"updated":NSDate.date};
    XCTAssertTrue(([@{self.page.bundle:receipt} writeToFile:[self.page file:@"snapshots.plist"] atomically:YES]));
    [self.page check];[self axs_cachekeeper_wait_for_release_queue];
    NSIndexPath *path=[NSIndexPath indexPathForRow:0 inSection:1];
    XCTAssertNotNil([self.page tableView:self.page.tableView cellForRowAtIndexPath:path].accessoryView);
    return path;
}
- (void)axs_cachekeeper_wait_for_release_queue {
    XCTestExpectation *drain=[self expectationWithDescription:@"安装身份及目录动作已回到主队列"];
    dispatch_async(self.page.axs_cachekeeper_releaseQueue,^{dispatch_async(dispatch_get_main_queue(),^{[drain fulfill];});});
    [self waitForExpectations:@[drain] timeout:5];
}
- (void)testVisiblePageRechecksUpgradeWithoutNewScan {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    self.page.axs_cachekeeper_currentRelease=@{@"version":@"1.0",@"build":@"2"};
    [self.page.statusTimer fire];[self axs_cachekeeper_wait_for_release_queue];
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:path];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"版本已变化"] && [cell.detailTextLabel.text containsString:@"1.00 MB"] &&
                  !cell.accessoryView && ![self.page tableView:self.page.tableView contextMenuConfigurationForRowAtIndexPath:path point:CGPointZero],
                  @"VISIBLE_UPGRADE: old directories must remain visible but read-only after a build change");
    XCTAssertTrue(self.page.enableAllButton.enabled);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.page file:@"request.plist"]]);
}
- (void)testOpenPageAdoptsNewBatchAndRevokesPriorMenu {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:path]];
    XCTAssertEqual(menu.children.count,2u);if (menu.children.count!=2) return;
    NSString *history=[self.page file:@"snapshots.plist"];
    NSMutableDictionary *next=[self.page.axs_cachekeeper_scanSnapshot mutableCopy];
    next[@"token"]=@"new-batch";next[@"scanServiceVersion"]=@"0.7.2-167.1";
    next[@"rows"]=@[@{@"path":@"Library/Caches",@"manageable":@YES,@"bytes":@4194304,@"complete":@YES}];
    XCTAssertTrue(([@{self.page.bundle:next} writeToFile:history atomically:YES]));
    [self.page.statusTimer fire];[self axs_cachekeeper_wait_for_release_queue];
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:path];
    NSString *header=[self.page tableView:self.page.tableView titleForHeaderInSection:1];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"4.00 MB"] && cell.accessoryView &&
                  [header containsString:@"与面板一致"],@"BATCH_REFRESH: newer batch must replace the visible directory and service together");
    [[UIControl new] sendAction:(UIAction *)menu.children.lastObject];[self axs_cachekeeper_wait_for_release_queue];
    XCTAssertNil(self.page.axs_cachekeeper_openedPath);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.page file:@"request.plist"]]);
}
- (void)testFirstBatchArrivesWhileOpenAndDoesNotOverwriteNewerSaveFailure {
    NSString *file=[self.page file:@"snapshots.plist"];
    NSDate *now=[NSDate dateWithTimeIntervalSince1970:1700000000];
    NSMutableDictionary *receipt=[@{@"token":@"batch",@"bundle":self.page.bundle,@"updated":now,@"complete":@YES,
        @"rows":@[@{@"path":@"Library/Caches",@"manageable":@YES,@"bytes":@2097152,@"complete":@YES}],
        @"scanProgress":[self axs_cachekeeper_progress:@"complete"],@"scanDiagnostics":axs_cachekeeper_scan_diagnostics_new()} mutableCopy];
    XCTAssertTrue(([@{self.page.bundle:receipt} writeToFile:file atomically:YES]));
    [self.page.statusTimer fire];[self axs_cachekeeper_wait_for_release_queue];
    XCTAssertEqualObjects(self.page.axs_cachekeeper_scanSnapshot[@"token"],@"batch");
    XCTAssertEqual(self.page.cacheRows.count,1u);
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"版本未确认"] && !cell.accessoryView);
    [self.page scan];
    receipt[@"token"]=self.page.token;
    receipt[@"scanProgress"]=[self axs_cachekeeper_progress:@"saveFailed"];receipt[@"complete"]=@NO;receipt[@"error"]=@"保存失败";
    XCTAssertTrue([receipt writeToFile:[self.page file:@"scan.plist"] atomically:YES]);
    [self.page check];[self axs_cachekeeper_wait_for_release_queue];
    [self.page.statusTimer fire];[self axs_cachekeeper_wait_for_release_queue];
    XCTAssertEqualObjects(self.page.scanError,@"保存失败");
    XCTAssertEqualObjects(self.page.axs_cachekeeper_scanSnapshot[@"token"],self.page.token);
    receipt[@"updated"]=[now dateByAddingTimeInterval:1];receipt[@"token"]=@"later";
    receipt[@"scanProgress"]=[self axs_cachekeeper_progress:@"complete"];receipt[@"complete"]=@YES;
    [receipt removeObjectForKey:@"error"];
    XCTAssertTrue(([@{self.page.bundle:receipt} writeToFile:file atomically:YES]));
    [self.page.statusTimer fire];[self axs_cachekeeper_wait_for_release_queue];
    XCTAssertEqualObjects(self.page.axs_cachekeeper_scanSnapshot[@"token"],@"later");
    XCTAssertNil(self.page.scanError);
}
- (void)testVisibleHistoryRecoversFromCorruptionWithoutActingOnOtherApps {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    NSString *file=[self.page file:@"snapshots.plist"];
    NSDictionary *record=self.page.axs_cachekeeper_scanSnapshot;
    UITableViewCell *(^refresh)(void)=^UITableViewCell *{
        [self.page.statusTimer fire];[self axs_cachekeeper_wait_for_release_queue];
        return [self.page tableView:self.page.tableView cellForRowAtIndexPath:path];
    };
    XCTAssertTrue([@"broken" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    UITableViewCell *cell=refresh();
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"1.00 MB"] && !cell.accessoryView);
    NSMutableDictionary *other=[record mutableCopy];other[@"bundle"]=@"other.app";other[@"token"]=@"other";
    XCTAssertTrue(([@{self.page.bundle:other} writeToFile:file atomically:YES]));
    XCTAssertNil(refresh().accessoryView);
    XCTAssertEqualObjects(self.page.axs_cachekeeper_scanSnapshot,record);
    XCTAssertTrue(([@{self.page.bundle:record} writeToFile:file atomically:YES]));
    XCTAssertNotNil(refresh().accessoryView);
}
- (void)testStaleMenuSwitchAndTapRecheckBeforeExecuting {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    UISwitch *toggle=(UISwitch *)[self.page tableView:self.page.tableView cellForRowAtIndexPath:path].accessoryView;
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:path]];
    XCTAssertEqual(menu.children.count,2u);if (menu.children.count!=2) return;
    NSData *original=[NSData dataWithContentsOfFile:[self.page file:@"appEnabled.plist"]];
    self.page.axs_cachekeeper_currentRelease=@{};
    toggle.on=YES;[toggle sendActionsForControlEvents:UIControlEventValueChanged];
    for (UIAction *action in menu.children) [[UIControl new] sendAction:action];
    [self.page tableView:self.page.tableView didSelectRowAtIndexPath:path];
    [self axs_cachekeeper_wait_for_release_queue];
    XCTAssertNil(self.page.axs_cachekeeper_openedPath);
    XCTAssertEqual(self.page.navigationController.topViewController,self.page);
    XCTAssertEqualObjects(original,[NSData dataWithContentsOfFile:[self.page file:@"appEnabled.plist"]]);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.page file:@"directories.plist"]]);
    XCTAssertTrue([[self.page tableView:self.page.tableView cellForRowAtIndexPath:path].detailTextLabel.text containsString:@"版本未确认"]);
}
- (void)testCurrentSwitchPersistsAndOldMenuCannotFollowReplacement {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    UISwitch *toggle=(UISwitch *)[self.page tableView:self.page.tableView cellForRowAtIndexPath:path].accessoryView;
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:path]];
    UIAction *open=(UIAction *)menu.children.lastObject;
    XCTAssertNotNil(open);if (!open) return;
    toggle.on=YES;[toggle sendActionsForControlEvents:UIControlEventValueChanged];[self axs_cachekeeper_wait_for_release_queue];
    XCTAssertEqualObjects([NSDictionary dictionaryWithContentsOfFile:[self.page file:@"directories.plist"]][self.page.bundle],@[@"Library/Caches"]);
    [[UIControl new] sendAction:open];[self axs_cachekeeper_wait_for_release_queue];
    XCTAssertEqualObjects(self.page.axs_cachekeeper_openedPath,[self.folder stringByAppendingPathComponent:@"Library/Caches"]);
    self.page.axs_cachekeeper_openedPath=nil;
    NSMutableDictionary *other=[self.page.axs_cachekeeper_scanSnapshot mutableCopy];other[@"token"]=@"next";other[@"home"]=@"/other";
    XCTAssertTrue(([@{self.page.bundle:other} writeToFile:[self.page file:@"snapshots.plist"] atomically:YES]));
    [[UIControl new] sendAction:open];[self axs_cachekeeper_wait_for_release_queue];
    XCTAssertNil(self.page.axs_cachekeeper_openedPath);
    XCTAssertNil([self.page tableView:self.page.tableView cellForRowAtIndexPath:path].accessoryView);
}
- (void)testSameBuildReplacementBlocksOldHomeEvenWhenHistoryIsUnchanged {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    UISwitch *toggle=(UISwitch *)[self.page tableView:self.page.tableView cellForRowAtIndexPath:path].accessoryView;
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:path]];
    XCTAssertEqual(menu.children.count,2u);if (menu.children.count!=2) return;
    self.page.axs_cachekeeper_currentContainers=@{@"home":[NSURL fileURLWithPath:@"/new/home"]};
    toggle.on=YES;[toggle sendActionsForControlEvents:UIControlEventValueChanged];
    [[UIControl new] sendAction:(UIAction *)menu.children.lastObject];
    [self axs_cachekeeper_wait_for_release_queue];
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:path];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"主容器已变化"] && !cell.accessoryView && !self.page.axs_cachekeeper_openedPath &&
                  ![NSFileManager.defaultManager fileExistsAtPath:[self.page file:@"directories.plist"]],
                  @"REPLACED_HOME: the old switch and menu may not follow a same-build reinstall");
    [self.page axs_cachekeeper_enable_all];
    XCTAssertTrue(axs_cachekeeper_should_prevent([NSDictionary dictionaryWithContentsOfFile:[self.page file:@"appEnabled.plist"]][self.page.bundle]));
}
- (void)testSamePathGroupReplacementRevokesOnlySharedMenu {
    NSIndexPath *home=[self axs_cachekeeper_visible_directory];
    self.page.showOtherData=YES;[self.page axs_cachekeeper_reload];
    NSIndexPath *group=[NSIndexPath indexPathForRow:1 inSection:3];
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:group]];
    XCTAssertEqual(menu.children.count,2u);if (menu.children.count!=2) return;
    NSString *root=[self.folder stringByAppendingPathComponent:@"shared"];
    XCTAssertTrue([NSFileManager.defaultManager moveItemAtPath:root toPath:[self.folder stringByAppendingPathComponent:@"prior"] error:NULL]);
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:NO attributes:nil error:NULL]);
    [[UIControl new] sendAction:(UIAction *)menu.children.lastObject];[self axs_cachekeeper_wait_for_release_queue];
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:group];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"共享容器已变化"] && !self.page.axs_cachekeeper_openedPath &&
        [self.page tableView:self.page.tableView cellForRowAtIndexPath:home].accessoryView,
        @"SAME_PATH_GROUP: old shared menu cannot target the newly created directory");
}
- (void)testReplacedGroupCannotOpenButUnaffectedHomeStaysAvailable {
    NSIndexPath *home=[self axs_cachekeeper_visible_directory];
    self.page.showOtherData=YES;[self.page axs_cachekeeper_reload];
    NSIndexPath *group=[NSIndexPath indexPathForRow:1 inSection:3];
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:group]];
    XCTAssertEqual(menu.children.count,2u);if (menu.children.count!=2) return;
    self.page.axs_cachekeeper_currentContainers=@{@"home":[NSURL fileURLWithPath:self.folder],@"groups":@{@"group.test":[NSURL fileURLWithPath:@"/new/group"]}};
    [[UIControl new] sendAction:(UIAction *)menu.children.lastObject];[self axs_cachekeeper_wait_for_release_queue];
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:group];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"共享容器已变化"] && !self.page.axs_cachekeeper_openedPath &&
                  ![self.page tableView:self.page.tableView contextMenuConfigurationForRowAtIndexPath:group point:CGPointZero],
                  @"REPLACED_GROUP: an old shared directory may not open after remapping");
    UISwitch *toggle=(UISwitch *)[self.page tableView:self.page.tableView cellForRowAtIndexPath:home].accessoryView;
    XCTAssertNotNil(toggle);
    toggle.on=YES;[toggle sendActionsForControlEvents:UIControlEventValueChanged];[self axs_cachekeeper_wait_for_release_queue];
    XCTAssertEqualObjects([NSDictionary dictionaryWithContentsOfFile:[self.page file:@"directories.plist"]][self.page.bundle],@[@"Library/Caches"]);
}
- (void)testBackgroundInvalidatesQueuedActionAndForegroundRechecksContainer {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:path]];
    XCTAssertEqual(menu.children.count,2u);if (menu.children.count!=2) return;
    [[UIControl new] sendAction:(UIAction *)menu.children.lastObject];
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    [self axs_cachekeeper_wait_for_release_queue];
    XCTAssertNil(self.page.axs_cachekeeper_openedPath);
    self.page.axs_cachekeeper_currentContainers=@{};
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    [self axs_cachekeeper_wait_for_release_queue];
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:path];
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"主容器未确认"] && !cell.accessoryView);
}
- (void)testQueuedActionCannotSurviveLeavingAndReenteringPage {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:path]];
    XCTAssertEqual(menu.children.count,2u);if (menu.children.count!=2) return;
    UINavigationController *nav=self.page.navigationController;
    UIViewController *next=[UIViewController new];
    nav.delegate=self;
    dispatch_queue_t queue=self.page.axs_cachekeeper_releaseQueue;
    dispatch_suspend(queue);
    @try {
        [[UIControl new] sendAction:(UIAction *)menu.children.lastObject];
        XCTestExpectation *left=[self expectationWithDescription:@"已离开扫描页面"];
        self.navigationFinished=left;self.expectedNavigation=nav;self.expectedController=next;
        [nav pushViewController:next animated:NO];
        [self waitForExpectations:@[left] timeout:5];
        XCTAssertNil(self.page.statusTimer);
        XCTestExpectation *back=[self expectationWithDescription:@"已重返扫描页面"];
        self.navigationFinished=back;self.expectedNavigation=nav;self.expectedController=self.page;
        [nav popViewControllerAnimated:NO];
        [self waitForExpectations:@[back] timeout:5];
        XCTAssertEqual(nav.topViewController,self.page);
        XCTAssertNotNil(self.page.statusTimer);
        [[UIControl new] sendAction:(UIAction *)menu.children.lastObject];
    } @finally {
        dispatch_resume(queue);
        nav.delegate=nil;
    }
    [self axs_cachekeeper_wait_for_release_queue];
    XCTAssertNil(self.page.axs_cachekeeper_openedPath,@"PAGE_REENTRY: previous menu and queued action expired on departure");
    UIMenu *fresh=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:path]];
    XCTAssertEqual(fresh.children.count,2u);if (fresh.children.count!=2) return;
    [[UIControl new] sendAction:(UIAction *)fresh.children.lastObject];
    [self axs_cachekeeper_wait_for_release_queue];
    XCTAssertEqualObjects(self.page.axs_cachekeeper_openedPath,[self.folder stringByAppendingPathComponent:@"Library/Caches"]);
}
- (void)testNonFinalScanRemainsReadOnlyAndInvalidatesEarlierAction {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    UIMenu *menu=[self.page axs_cachekeeper_menu_for_row:[self.page axs_cachekeeper_row_at:path]];
    XCTAssertEqual(menu.children.count,2u);if (menu.children.count!=2) return;
    [[UIControl new] sendAction:(UIAction *)menu.children.lastObject];
    [self.page scan];
    NSMutableDictionary *record=[self.page.axs_cachekeeper_scanSnapshot mutableCopy];
    record[@"token"]=self.page.token;record[@"scanProgress"]=[self axs_cachekeeper_progress:@"cancelled"];record[@"complete"]=@NO;
    XCTAssertTrue(([@{self.page.bundle:record} writeToFile:[self.page file:@"snapshots.plist"] atomically:YES]));
    [self.page check];[self axs_cachekeeper_wait_for_release_queue];
    UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:path];
    XCTAssertNil(self.page.axs_cachekeeper_openedPath);
    XCTAssertNil(cell.accessoryView);
    XCTAssertTrue([cell.detailTextLabel.text containsString:@"检测未完成"] && [cell.detailTextLabel.text containsString:@"1.00 MB"]);
    XCTAssertTrue(self.page.enableAllButton.enabled);
}
- (void)testTurningOffAppCancelsEarlierDirectoryEnable {
    NSIndexPath *path=[self axs_cachekeeper_visible_directory];
    [self.page axs_cachekeeper_enable_all];
    UISwitch *directory=(UISwitch *)[self.page tableView:self.page.tableView cellForRowAtIndexPath:path].accessoryView;
    XCTAssertNotNil(directory);
    directory.on=YES;[directory sendActionsForControlEvents:UIControlEventValueChanged];
    NSIndexPath *masterPath=[NSIndexPath indexPathForRow:0 inSection:0];
    UISwitch *master=(UISwitch *)[self.page tableView:self.page.tableView cellForRowAtIndexPath:masterPath].accessoryView;
    XCTAssertTrue(master.on);master.on=NO;[master sendActionsForControlEvents:UIControlEventValueChanged];
    [self axs_cachekeeper_wait_for_release_queue];
    NSDictionary *state=[NSDictionary dictionaryWithContentsOfFile:[self.page file:@"appEnabled.plist"]][self.page.bundle];
    XCTAssertFalse(axs_cachekeeper_app_enabled(state));
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.page file:@"directories.plist"]]);
}
- (void)testDisabledAppKeepsHistoricalSummaryAndActionStatus {
    [self axs_cachekeeper_saveCleanupHistory];self.page.actionStatus=@"操作状态：配置已保存";
    NSData *before=[NSData dataWithContentsOfFile:[self.page file:@"appEnabled.plist"]];
    [self axs_cachekeeper_assertHistoryWithHint:@"未开启；打开总开关、单项开启或一键开启后才生效"];
    XCTAssertEqualObjects(before,[NSData dataWithContentsOfFile:[self.page file:@"appEnabled.plist"]]);
}
- (void)testEnabledAppWithoutDirectoriesKeepsHistoricalSummaryAndActionStatus {
    [self axs_cachekeeper_saveCleanupHistory];self.page.actionStatus=@"操作状态：配置已保存";
    XCTAssertTrue(([@{self.page.bundle:@{@"enabled":@YES,@"autoDiscover":@NO}} writeToFile:[self.page file:@"appEnabled.plist"] atomically:YES]));
    XCTAssertTrue([@{} writeToFile:[self.page file:@"directories.plist"] atomically:YES]);
    NSData *before=[NSData dataWithContentsOfFile:[self.page file:@"appEnabled.plist"]];
    [self axs_cachekeeper_assertHistoryWithHint:@"总开关已开启；未选择文件清理目录，网络缓存按独立选项执行"];
    XCTAssertEqualObjects(before,[NSData dataWithContentsOfFile:[self.page file:@"appEnabled.plist"]]);
}
- (void)testRestrictionCopyNamesOnlyAdaptedDiskWriterScope {
    UITableViewCell *mode=[self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:0]];
    UITableViewCell *urlCache=[self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:0]];
    UITableViewCell *image=[self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:5 inSection:0]];
    NSString *modeCopy=[mode.contentView.subviews description];
    NSString *urlCacheCopy=[urlCache.textLabel.text stringByAppendingFormat:@" %@",urlCache.detailTextLabel.text];
    NSString *imageCopy=image.detailTextLabel.text;
    XCTAssertTrue([modeCopy containsString:@"SDWebImage"] || [imageCopy containsString:@"SDWebImage"]);
    XCTAssertTrue([urlCacheCopy containsString:@"NSURLCache"]);
    XCTAssertTrue([urlCacheCopy containsString:@"SDWebImage"]);
    XCTAssertFalse([urlCacheCopy containsString:@"网络磁盘缓存"]);
    XCTAssertTrue([imageCopy containsString:@"磁盘写入"]);
    XCTAssertTrue([imageCopy containsString:@"未知"]);
    XCTAssertFalse([imageCopy containsString:@"禁止所有"]);
    XCTAssertFalse([imageCopy containsString:@"任何磁盘写入"]);
    XCTAssertFalse([imageCopy containsString:@"所有网络缓存"]);
}
- (void)testUnreadableSettingsKeepHistoryAndRecoverWhenReadable {
    NSIndexPath *directory=[self axs_cachekeeper_visible_directory];
    [self axs_cachekeeper_saveCleanupHistory];
    NSString *settings=[self.page file:@"appEnabled.plist"],*paths=[self.page file:@"directories.plist"];
    NSDictionary *saved=@{self.page.bundle:@{@"enabled":@YES,@"mode":@"prevent",@"urlCache":@YES}};
    UITableViewCell *(^row)(NSInteger)=^UITableViewCell *(NSInteger index) {
        return [self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:index inSection:0]];
    };
    XCTAssertTrue([saved writeToFile:settings atomically:YES]);[self.page axs_cachekeeper_reload];
    XCTAssertTrue([(UISwitch *)row(2).accessoryView isOn]);
    NSData *broken=[@"<plist>" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([broken writeToFile:settings atomically:YES]);[self.page.statusTimer fire];
    [self axs_cachekeeper_wait_for_release_queue];
    UIStackView *stack=(UIStackView *)row(1).contentView.subviews.firstObject;
    UISegmentedControl *mode=(UISegmentedControl *)stack.arrangedSubviews[1];
    XCTAssertTrue(!mode.enabled && mode.selectedSegmentIndex==UISegmentedControlNoSegment &&
        [row(0).detailTextLabel.text containsString:@"累计清理 3 个"] &&
        [row(5).detailTextLabel.text containsString:@"当前配置无法确认"] && ![row(5).detailTextLabel.text containsString:@"已关闭图片缓存管理"] &&
        !row(0).accessoryView && !row(2).accessoryView && !row(3).accessoryView && !row(4).accessoryView &&
        !self.page.enableAllButton.enabled && ![self.page tableView:self.page.tableView cellForRowAtIndexPath:directory].accessoryView,
        @"CONFIG_UNKNOWN: unreadable state must not show disabled or editable settings");
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:settings],broken);
    XCTAssertTrue([saved writeToFile:settings atomically:YES]);[self.page.statusTimer fire];
    [self axs_cachekeeper_wait_for_release_queue];
    XCTAssertTrue(self.page.enableAllButton.enabled && [(UISwitch *)row(2).accessoryView isOn]);
    XCTAssertTrue([row(5).detailTextLabel.text containsString:@"限制磁盘写入"]);
    XCTAssertNil(self.page.scanError);
    XCTAssertTrue([broken writeToFile:paths atomically:YES]);[self.page axs_cachekeeper_reload];
    XCTAssertTrue([row(0).detailTextLabel.text containsString:@"目录配置"] && !self.page.enableAllButton.enabled);
    XCTAssertTrue([(UISwitch *)row(2).accessoryView isOn]);
    XCTAssertFalse([row(5).detailTextLabel.text containsString:@"当前配置无法确认"]);
    UISwitch *master=(UISwitch *)row(0).accessoryView;
    XCTAssertTrue(master.enabled && master.on);
    master.on=NO;[master sendActionsForControlEvents:UIControlEventValueChanged];
    [self axs_cachekeeper_wait_for_release_queue];
    NSDictionary *state=[NSDictionary dictionaryWithContentsOfFile:settings][self.page.bundle];
    XCTAssertEqualObjects(state[@"enabled"],@NO);
    XCTAssertEqualObjects(state[@"mode"],@"prevent");
    UISwitch *disabled=(UISwitch *)row(0).accessoryView;
    XCTAssertTrue(disabled && !disabled.enabled && !disabled.on);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:paths],broken);
    XCTAssertTrue([@{} writeToFile:paths atomically:YES]);[self.page axs_cachekeeper_reload];
    XCTAssertTrue(self.page.enableAllButton.enabled);
}
- (void)testBrokenReceiptsAreDistinctFromMissingAndRecoverSeparately {
    UITableViewCell *(^row)(NSInteger)=^UITableViewCell *(NSInteger index) {
        return [self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:index inSection:0]];
    };
    XCTAssertTrue([row(0).detailTextLabel.text containsString:@"尚无清理记录"]);
    XCTAssertFalse([row(0).detailTextLabel.text containsString:@"累计清理"]);
    XCTAssertTrue([row(4).detailTextLabel.text containsString:@"尚无执行记录"]);
    XCTAssertTrue([row(5).detailTextLabel.text containsString:@"尚无可用的图片缓存回执"]);
    NSData *broken=[@"<plist>" dataUsingEncoding:NSUTF8StringEncoding];
    for (NSString *kind in @[@"auto",@"network",@"webkit",@"imagecache"]) {
        NSString *name=[NSString stringWithFormat:@"Status/%@.%@.plist",self.page.bundle,kind];
        XCTAssertTrue([broken writeToFile:[self.page file:name] atomically:YES]);
    }
    [self.page axs_cachekeeper_reload];
    XCTAssertTrue([row(0).detailTextLabel.text containsString:@"清理记录读取失败"]);
    XCTAssertFalse([row(0).detailTextLabel.text containsString:@"累计清理"]);
    XCTAssertTrue([row(2).detailTextLabel.text containsString:@"网络缓存记录读取失败"]);
    XCTAssertTrue([row(4).detailTextLabel.text containsString:@"网页缓存记录读取失败"]);
    XCTAssertFalse([row(4).detailTextLabel.text containsString:@"尚无执行记录"]);
    XCTAssertTrue([row(5).detailTextLabel.text containsString:@"图片缓存记录读取失败"]);
    XCTAssertFalse([row(5).detailTextLabel.text containsString:@"尚无可用"]);
    XCTAssertTrue(row(0).accessoryView && self.page.enableAllButton.enabled);
    [self axs_cachekeeper_saveCleanupHistory];[self.page axs_cachekeeper_reload];
    XCTAssertTrue([row(0).detailTextLabel.text containsString:@"累计清理 3 个"]);
    XCTAssertFalse([row(0).detailTextLabel.text containsString:@"读取失败"]);
    XCTAssertTrue([row(2).detailTextLabel.text containsString:@"网络缓存记录读取失败"]);
    NSString *network=[self.page file:[NSString stringWithFormat:@"Status/%@.network.plist",self.page.bundle]];
    XCTAssertTrue([@{@"prevent":@YES} writeToFile:network atomically:YES]);[self.page axs_cachekeeper_reload];
    XCTAssertTrue([row(2).detailTextLabel.text containsString:@"网络缓存记录读取失败"]);
    XCTAssertTrue(([@{@"prevent":@NO,@"applied":@NO} writeToFile:network atomically:YES]));[self.page axs_cachekeeper_reload];
    XCTAssertTrue([row(2).detailTextLabel.text containsString:@"容量恢复待重试"]);
    NSDictionary *unknown=@{@"prevent":@NO,@"applied":@NO,@"policyObservation":@"configurationUnavailable",@"updated":NSDate.date,
        @"runtimeInfo":@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-167.1",@"firstObserved":@1700000000}};
    XCTAssertTrue([unknown writeToFile:network atomically:YES]);[self.page axs_cachekeeper_reload];
    XCTAssertTrue([row(2).detailTextLabel.text containsString:@"配置不可用"]);
    XCTAssertFalse([row(2).detailTextLabel.text containsString:@"容量恢复待重试"]);
    XCTAssertNil(self.page.scanError);
}
- (void)testImageSDKCellShowsTheSavedResultIndependentlyOfRequestedPolicy {
    NSString *settings=[self.page file:@"appEnabled.plist"];
    NSDictionary *configuration=@{self.page.bundle:@{@"enabled":@YES,@"mode":@"prevent"}};
    XCTAssertTrue([configuration writeToFile:settings atomically:YES]);
    NSString *file=[self.page file:[NSString stringWithFormat:@"Status/%@.imagecache.plist",self.page.bundle]];
    UITableViewCell *(^row)(void)=^{
        [self.page axs_cachekeeper_reload];
        return [self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:5 inSection:0]];
    };
    UITableViewCell *missing=row();
    XCTAssertEqualObjects(missing.textLabel.text,@"图片 SDK 缓存");
    XCTAssertTrue([missing.detailTextLabel.text containsString:@"尚无可用的图片缓存回执"]);
    NSMutableDictionary *record=[@{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"unsupported",@"reason":@"unsupportedSDK",
        @"observed":@0,@"eligible":@0,@"restricted":@0,@"writesBlocked":@0,@"queued":@0,@"submitted":@0,
        @"apiCompleted":@0,@"skipped":@0,@"pending":@0,@"updated":NSDate.date,@"bytesState":@"notMeasured"} mutableCopy];
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    UITableViewCell *unsupported=row();
    XCTAssertEqualObjects(unsupported.textLabel.text,missing.textLabel.text);
    XCTAssertTrue([unsupported.detailTextLabel.text containsString:@"尚未识别到已适配的 SDWebImage 实现"]);
    record[@"state"]=@"apiCompleted";record[@"reason"]=@"none";record[@"observed"]=@1;record[@"eligible"]=@1;
    record[@"queued"]=@1;record[@"submitted"]=@1;record[@"apiCompleted"]=@1;
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"清理 API 累计完成 1 次"]);
    record[@"queued"]=@3;record[@"skipped"]=@2;
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"清理 API 累计完成 1 次"]);
    AxsCacheKeeperWriteObservation observed={0};
    uint64_t first=axs_cachekeeper_write_epoch_begin(&observed,1,1,true,2);
    axs_cachekeeper_write_observe_owner(&observed,first,0,true,true,1);
    axs_cachekeeper_write_observe_owner(&observed,first,0,true,false,1);
    record[@"writeObservation"]=axs_cachekeeper_write_observation_record(observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"非空写入拦截 1 次，放行 0 次"]);
    uint64_t second=axs_cachekeeper_write_epoch_begin(&observed,2,1,false,2);
    record[@"state"]=@"disabled";record[@"reason"]=@"appDisabled";
    record[@"writeObservation"]=axs_cachekeeper_write_observation_record(observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"未观察到非空写入"]);
    axs_cachekeeper_write_observe_owner(&observed,second,1,false,true,1);
    record[@"writeObservation"]=axs_cachekeeper_write_observation_record(observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    NSString *observedText=row().detailTextLabel.text;
    XCTAssertTrue([observedText containsString:@"关闭期间"] && [observedText containsString:@"非空写入拦截 0 次，放行 1 次"] && [observedText containsString:@"未核实落盘"]);
    record[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"尚未匹配到同一实例的同一入口"]);
    axs_cachekeeper_write_observe_owner(&observed,second,0,false,true,2);
    record[@"writeObservation"]=axs_cachekeeper_write_observation_record(observed);
    record[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"尚未匹配到同一实例的同一入口"]);
    axs_cachekeeper_write_observe_owner(&observed,second,0,false,true,1);
    record[@"writeObservation"]=axs_cachekeeper_write_observation_record(observed);
    record[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    NSString *paired=row().detailTextLabel.text;
    XCTAssertTrue([paired containsString:@"同一实例的同一入口在关闭前有拦截、关闭后有放行"] && [paired containsString:@"未核实落盘"]);
    // 前台刷新可能追加空的关闭阶段。仍可核对同一轮较早的放行，但不能跨残缺历史。
    axs_cachekeeper_write_epoch_begin(&observed,3,1,false,2);
    record[@"writeObservation"]=axs_cachekeeper_write_observation_record(observed);
    record[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    NSString *refreshed=row().detailTextLabel.text;
    XCTAssertTrue([refreshed containsString:@"未观察到非空写入"] && [refreshed containsString:@"同一实例的同一入口在关闭前有拦截、关闭后有放行"]);
    observed.epochs[1].ownersOmitted=true;
    record[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"实例记录不完整"]);
    observed.epochs[1].ownersOmitted=false;
    uint64_t replaced=axs_cachekeeper_write_epoch_begin(&observed,4,2,false,2);
    axs_cachekeeper_write_observe_owner(&observed,replaced,0,false,true,1);
    record[@"writeObservation"]=axs_cachekeeper_write_observation_record(observed);
    record[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&observed);
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"尚未匹配到同一实例的同一入口"]);
    record[@"skipped"]=@3;
    XCTAssertTrue([record writeToFile:file atomically:YES]);
    XCTAssertTrue([row().detailTextLabel.text containsString:@"图片缓存记录读取失败"]);
}
- (void)testSpecialScopeUsesVerifiedVersionEvenBeforeFirstScan {
    self.page.bundle=@"com.tencent.mqq";
    self.page.axs_cachekeeper_currentRelease=@{@"version":@"9.3.90",@"build":@"9.3.90.610"};
    NSString *(^status)(void)=^{
        [self.page.statusTimer fire];[self axs_cachekeeper_wait_for_release_queue];
        return [self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:8 inSection:0]].detailTextLabel.text;
    };
    XCTAssertEqual([self.page tableView:self.page.tableView numberOfRowsInSection:0],9);
    XCTAssertTrue([status() containsString:@"仍需核验"]);
    self.page.axs_cachekeeper_currentRelease=@{@"version":@"9.3.95",@"build":@"9.3.95.616"};
    XCTAssertTrue([status() containsString:@"版本不匹配"]);
    self.page.axs_cachekeeper_currentRelease=nil;
    XCTAssertTrue([status() containsString:@"版本未确认"]);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.page file:@"request.plist"]]);
}
- (void)testGurdCellSeparatesVersionAndLatestOperationFromReceipt {
    self.page.bundle=AxsCacheKeeperGurdHostBundle;
    NSString *file=[self.page file:[NSString stringWithFormat:@"Status/%@.gurd.plist",self.page.bundle]];
    NSString *(^status)(void)=^{
        [self.page axs_cachekeeper_reload];
        return [self.page tableView:self.page.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:8 inSection:0]].detailTextLabel.text;
    };
    XCTAssertTrue([status() containsString:@"尚无资源清理记录"]);
    NSDictionary *runtime=@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-167.1",@"firstObserved":@120};
    NSDictionary *old=@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-120.1",@"firstObserved":@100};
    NSDictionary *none=@{@"state":@"notRecorded",@"files":@0,@"logicalBytes":@0,@"allocatedBytes":@0,@"entries":@0,@"errorCode":@0};
    NSMutableDictionary *op=[@{@"event":@1,@"runtimeInfo":old,@"configuration":@1,@"phase":@"skipped",@"reason":@"unsupportedHost",
        @"submission":@"notSubmitted",@"hostCompletion":@"notProvided",@"observation":@"notObserved",@"before":none,@"after":none,
        @"logicalDecrease":@0,@"allocatedDecrease":@0,@"physicalUniqueReclaimed":@"notMeasured",@"scopeProof":axs_cachekeeper_gurd_scope_unproven_default()} mutableCopy];
    NSDictionary *record=@{@"schemaVersion":@2,@"updated":NSDate.date,@"runtimeInfo":runtime,@"family":@"gurd",@"contract":@"aweme412021WhitelistV1",
        @"state":@"idle",@"reason":@"none",@"restriction":@"unsupported",@"background":@NO,@"operations":@[op]};
    XCTAssertTrue([record writeToFile:file atomically:YES]);NSString *saved=status();
    XCTAssertTrue([saved containsString:@"167.1"] && [saved containsString:@"120.1"] && [saved containsString:@"抖音版本不支持，未提交清理"]);
    op[@"reason"]=@"scopeUnproven";
    XCTAssertTrue([record writeToFile:file atomically:YES]);XCTAssertTrue([status() containsString:@"可清范围未确认"]);
    op[@"submission"]=@"submitted";
    XCTAssertTrue([record writeToFile:file atomically:YES]);XCTAssertTrue([status() containsString:@"记录读取失败"]);
}
- (void)testManualStorageGuideMatchesSwiftgramBundleWithNoScanRequired {
    self.page.appName=@"Swiftgram";
    NSString *other=[self.page tableView:self.page.tableView titleForFooterInSection:0];
    XCTAssertFalse([other containsString:@"Storage Usage"]);
    self.page.bundle=@"app.swiftgram.ios";
    NSString *swiftgram=[self.page tableView:self.page.tableView titleForFooterInSection:0];
    XCTAssertTrue([swiftgram hasPrefix:other]);
    XCTAssertTrue([swiftgram containsString:@"13.0（319）"]);
    XCTAssertTrue([swiftgram containsString:@"Storage Usage"]);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.page file:@"request.plist"]]);
}
- (void)testServiceVersionComesFromMatchingScanReceipt {
    [self.page scan];[self axs_cachekeeper_receipt:@"running" error:nil];
    NSString *file=[self.page file:@"scan.plist"];
    NSMutableDictionary *receipt=[[NSDictionary dictionaryWithContentsOfFile:file] mutableCopy];
    NSString *(^header)(void)=^{return [self.page tableView:self.page.tableView titleForHeaderInSection:1];};
    receipt[@"scanServiceVersion"]=@"0.7.2-100.1";receipt[@"bundle"]=@"other.app";
    XCTAssertTrue([receipt writeToFile:file atomically:YES]);[self.page check];
    XCTAssertFalse([header() containsString:@"100.1"]);
    receipt[@"bundle"]=self.page.bundle;
    XCTAssertTrue([receipt writeToFile:file atomically:YES]);[self.page check];
    XCTAssertTrue([header() containsString:@"100.1"] && [header() containsString:@"167.1"] && [header() containsString:@"重载桌面"]);
    receipt[@"scanServiceVersion"]=@"0.7.2-167.1";
    XCTAssertTrue([receipt writeToFile:file atomically:YES]);[self.page check];
    XCTAssertTrue([header() containsString:@"与面板一致"] && ![header() containsString:@"重载桌面"]);
    [receipt removeObjectForKey:@"scanServiceVersion"];
    XCTAssertTrue([receipt writeToFile:file atomically:YES]);[self.page check];
    XCTAssertTrue([header() containsString:@"版本未确认"]);
}
- (void)testRunningReceiptKeepsWaitingAndStopRetainsToken {
    [self.page scan];NSString *token=self.page.token;XCTAssertNotNil(self.page.timer);
    self.page.started=NSProcessInfo.processInfo.systemUptime-40;
    [self axs_cachekeeper_receipt:@"running" error:nil];[self.page check];
    XCTAssertNotNil(self.page.timer);XCTAssertTrue([self.page.title containsString:@"已计量"]);
    [self.page scan];NSDictionary *request=[NSDictionary dictionaryWithContentsOfFile:[self.page file:@"request.plist"]];
    XCTAssertEqualObjects(request[@"token"],token);XCTAssertEqualObjects(self.page.token,token);XCTAssertTrue([request[@"cancel"] boolValue]);XCTAssertNotNil(self.page.timer);XCTAssertEqualObjects(self.page.scanButton.title,@"正在停止");
    [self axs_cachekeeper_receipt:@"cancelled" error:nil];[self.page check];XCTAssertNil(self.page.timer);XCTAssertEqualObjects(self.page.title,self.page.appName);XCTAssertTrue(self.page.scanButton.enabled);
}
- (void)testSaveFailureStopsWaitingAndShowsRealFailure {
    [self.page scan];[self axs_cachekeeper_receipt:@"saveFailed" error:@"检测结果保存失败；本次未完成"];
    [self.page check];XCTAssertNil(self.page.timer);XCTAssertTrue([self.page.axs_cachekeeper_lastMessage containsString:@"保存失败"]);XCTAssertTrue(self.page.scanButton.enabled);
}
- (void)testRequestWriteFailureDoesNotStartTimer {
    [NSFileManager.defaultManager createDirectoryAtPath:[self.page file:@"request.plist"] withIntermediateDirectories:NO attributes:nil error:NULL];
    [self.page scan];XCTAssertNil(self.page.timer);XCTAssertTrue([self.page.axs_cachekeeper_lastMessage containsString:@"无法写入检测请求"]);
}
- (void)testSavedStateRowsNeverStartRequestsOrModifyConfiguration {
    NSData *before=[NSData dataWithContentsOfFile:[self.page file:@"appEnabled.plist"]];
    NSDictionary *host=@{@"schemaVersion":@1,@"source":@"hostAutomatic",@"transportTrust":@"unauthenticated",@"updated":@(NSDate.date.timeIntervalSince1970),
        @"runtimeInfo":@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-167.1",@"firstObserved":@1700000000},
        @"existingContainerGatePassed":@YES,@"authorizationAttempted":@NO,@"sharedAccessGranted":@NO,@"authorizationCode":@0,
        @"configurationReadScope":@"appEnabled",@"configurationReadState":@"notPermitted",@"previousPublishState":@"notAttempted",@"previousPublishErrorCode":@0};
    NSString *file=[self.page file:[NSString stringWithFormat:@"Status/%@.host.plist",self.page.bundle]];
    XCTAssertTrue([host writeToFile:file atomically:YES]);
    NSData *saved=[NSData dataWithContentsOfFile:file];
    NSSet *contents=[NSSet setWithArray:[NSFileManager.defaultManager subpathsAtPath:self.folder]];
    for (NSNumber *row in @[@6,@7]) {
        NSIndexPath *path=[NSIndexPath indexPathForRow:row.integerValue inSection:0];
        UITableViewCell *cell=[self.page tableView:self.page.tableView cellForRowAtIndexPath:path];
        XCTAssertEqual(cell.selectionStyle,UITableViewCellSelectionStyleNone);
        if (row.integerValue==6) XCTAssertTrue([cell.detailTextLabel.text containsString:@"currentVersion"]);
        [self.page tableView:self.page.tableView didSelectRowAtIndexPath:path];
    }
    [self.page axs_cachekeeper_reload];
    XCTAssertEqualObjects(contents,[NSSet setWithArray:[NSFileManager.defaultManager subpathsAtPath:self.folder]]);
    XCTAssertEqualObjects(before,[NSData dataWithContentsOfFile:[self.page file:@"appEnabled.plist"]]);
    XCTAssertEqualObjects(saved,[NSData dataWithContentsOfFile:file]);
    XCTAssertEqual(self.page.navigationController.topViewController,self.page);
}
- (void)testOneClickIgnoresHistoricalAndDiscoveredRowsAndKeepsExplicitExclusions {
    XCTAssertTrue(self.page.enableAllButton.enabled);
    XCTAssertEqual(self.page.cacheRows.count,0u);
    [self.page axs_cachekeeper_enable_all];
    NSString *settings=[self.page file:@"appEnabled.plist"],*directories=[self.page file:@"directories.plist"];
    NSDictionary *initial=[NSDictionary dictionaryWithContentsOfFile:settings][self.page.bundle];
    XCTAssertTrue(axs_cachekeeper_should_prevent(initial) && axs_cachekeeper_auto_discover(initial));
    XCTAssertFalse(axs_cachekeeper_webkit_disk_cache_enabled(initial));
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:directories]);
    NSString *report=[self.page file:[NSString stringWithFormat:@"Status/%@.auto.plist",self.page.bundle]];
    XCTAssertTrue(([@{@"discoveredPaths":@[@"tmp"]} writeToFile:report atomically:YES]));
    self.page.rows=@[@{@"path":@"Library/Caches",@"manageable":@YES}];
    NSDictionary *disabled=@{@"enabled":@NO,@"excludedPaths":@[@"tmp"],@"webKitDiskCache":@YES};
    XCTAssertTrue(([@{self.page.bundle:disabled} writeToFile:settings atomically:YES]));
    [self.page axs_cachekeeper_reload];
    NSUInteger discovered=[self.page.cacheRows indexOfObjectPassingTest:^BOOL(NSDictionary *row,NSUInteger index,BOOL *stop) {
        (void)index;(void)stop;return [row[@"path"] isEqual:@"tmp"];
    }];
    XCTAssertNotEqual(discovered,NSNotFound);
    if (discovered!=NSNotFound) {
        NSIndexPath *path=[NSIndexPath indexPathForRow:discovered inSection:1];
        UITableViewCell *historical=[self.page tableView:self.page.tableView cellForRowAtIndexPath:path];
        XCTAssertTrue([historical.detailTextLabel.text containsString:@"上次自动发现"]);
        XCTAssertNil(historical.accessoryView);
        XCTAssertNil([self.page tableView:self.page.tableView contextMenuConfigurationForRowAtIndexPath:path point:CGPointZero]);
    }
    [self.page axs_cachekeeper_enable_all];
    NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:settings][self.page.bundle];
    XCTAssertTrue(axs_cachekeeper_should_prevent(saved) && axs_cachekeeper_webkit_disk_cache_enabled(saved));
    XCTAssertEqualObjects(saved[@"excludedPaths"],disabled[@"excludedPaths"]);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:directories]);
    XCTAssertTrue([self.page.actionStatus containsString:@"保留"]);
    XCTAssertFalse([self.page.actionStatus containsString:@"个缓存目录"]);
}
- (void)testNormalConfigurationHasNoDevelopmentCollectionEntry {
    XCTAssertNil(self.page.navigationItem.leftBarButtonItem);
    XCTAssertEqual(self.page.navigationItem.rightBarButtonItems.count,2u);
    XCTAssertEqualObjects(self.page.navigationItem.rightBarButtonItems[0].title,@"一键开启");
    XCTAssertEqualObjects(self.page.navigationItem.rightBarButtonItems[1].title,@"检测目录");
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.page file:@"capacityRequest.plist"]]);
    XCTAssertEqualObjects([NSDictionary dictionaryWithContentsOfFile:[self.page file:@"appEnabled.plist"]][self.page.bundle][@"enabled"],@NO);
}
@end
