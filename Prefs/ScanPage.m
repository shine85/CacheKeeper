#import <UIKit/UIKit.h>
#include <roothide.h>
#include <sys/stat.h>
#import "../AxsCacheKeeperPolicy.h"
#import "../AxsCacheKeeperInstallation.h"
#import "../AxsCacheKeeperRecords.h"
#import "../AxsCacheKeeperSelection.h"
#import "../AxsCacheKeeperPresentation.h"
#import "../AxsCacheKeeperFilza.h"
#import "InspectionPage.h"
#import "../AxsCacheKeeperInspection.h"
#import "../AxsCacheKeeperHostEvidence.h"
#import "../AxsCacheKeeperInjectionConditions.h"
#import "../AxsCacheKeeperWebKitStatus.h"
#import "../AxsCacheKeeperImageCacheStatus.h"
#include <dlfcn.h>

@interface CKScanPage : UITableViewController
@property(nonatomic,copy) NSString *bundle;
@property(nonatomic,copy) NSString *appName;
@property(nonatomic,copy) NSDictionary *installedRelease;
@property(nonatomic,strong) NSArray *rows;
@property(nonatomic,strong) NSDictionary *axs_cachekeeper_scanSnapshot;
@property(nonatomic,strong) NSDictionary *axs_cachekeeper_savedInjectionConditions;
@property(nonatomic) BOOL axs_cachekeeper_injectionReadPending;
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic,copy) NSString *token;
@property(nonatomic) NSTimeInterval started;
@property(nonatomic,strong) NSTimer *statusTimer;
@property(nonatomic,strong) dispatch_queue_t axs_cachekeeper_releaseQueue;
@property(nonatomic) BOOL axs_cachekeeper_refreshPending;
@property(nonatomic) NSUInteger axs_cachekeeper_visibleGeneration;
@property(nonatomic) BOOL axs_cachekeeper_backgrounded;
@property(nonatomic) BOOL axs_cachekeeper_recordChanged;
@property(nonatomic,copy) NSArray *axs_cachekeeper_historyStamp;
@property(nonatomic,copy) NSDictionary *axs_cachekeeper_containerNotes;
@property(nonatomic,copy) NSString *scanError;
@property(nonatomic,strong) NSMutableDictionary *displayCache;
@property(nonatomic,strong) NSMutableSet<NSString *> *axs_cachekeeper_unreadable;
@property(nonatomic,strong) UIBarButtonItem *scanButton;
@property(nonatomic,strong) UIBarButtonItem *enableAllButton;
@property(nonatomic,strong) NSArray *cacheRows;
@property(nonatomic,strong) NSArray *otherRows;
@property(nonatomic) BOOL showOtherData;
@property(nonatomic,strong) NSArray *unknownRows;
@property(nonatomic) BOOL showUnknownData;
@property(nonatomic,copy) NSString *actionStatus;
@property(nonatomic,strong) NSDate *scanUpdated;
@end
@implementation CKScanPage {
    // 只由本页面的串行队列访问，安装指纹不进入展示模型和历史文件。
    NSDictionary *_axs_cachekeeper_installation;
    NSString *_axs_cachekeeper_installationBundle;
}
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (NSString *)file:(NSString *)name {return [jbroot(@"/var/mobile/Library/CacheKeeper") stringByAppendingPathComponent:name];}
- (NSDictionary *)axs_cachekeeper_display:(NSString *)name {
    if (!self.displayCache) {
        self.displayCache=[NSMutableDictionary new];
        self.axs_cachekeeper_unreadable=[NSMutableSet new];
    }
    if (!self.displayCache[name]) {
        NSError *error=nil;
        NSString *path=[self file:name];
        NSDictionary *value=nil;
        if ([name isEqual:@"directories.plist"] || [name isEqual:@"appEnabled.plist"]) value=axs_cachekeeper_read_input(path,&error);
        else if ([name hasSuffix:@".auto.plist"]) value=axs_cachekeeper_read_records(path,&error);
        else {
            // 图片的 skipped 是累计次数，目录记录的同名字段是布尔值。各组件按自身回执校验。
            id raw=axs_cachekeeper_read_plist(path,&error);
            if (raw) {
                if ([name hasSuffix:@".imagecache.plist"]) value=axs_cachekeeper_image_cache_raw_projection(raw);
                else if ([name hasSuffix:@".gurd.plist"]) value=axs_cachekeeper_gurd_receipt_projection(raw);
                else if ([name hasSuffix:@".webkit.plist"]) value=axs_cachekeeper_webkit_raw_projection(raw);
                else if ([name hasSuffix:@".network.plist"] && axs_cachekeeper_network_projection(raw)) value=raw;
                if (!value) [self.axs_cachekeeper_unreadable addObject:name];
            }
        }
        if (error) [self.axs_cachekeeper_unreadable addObject:name];
        self.displayCache[name]=value ?: @{};
    }
    return self.displayCache[name];
}
- (NSDictionary *)axs_cachekeeper_receipt:(NSString *)kind {
    NSString *name=[NSString stringWithFormat:@"Status/%@.%@.plist",self.bundle,kind];
    NSDictionary *record=[self axs_cachekeeper_display:name];
    // 缺失返回空字典，读取失败单独返回 nil，不用空回执覆盖已知状态。
    return [self.axs_cachekeeper_unreadable containsObject:name] ? nil : record;
}
- (NSString *)axs_cachekeeper_settings_error {
    return [self.axs_cachekeeper_unreadable containsObject:@"appEnabled.plist"] ? @"开关配置读取失败，当前配置无法确认" : nil;
}
- (NSString *)axs_cachekeeper_selection_error {
    return [self axs_cachekeeper_settings_error] ?: ([self.axs_cachekeeper_unreadable containsObject:@"directories.plist"] ? @"目录配置读取失败，当前选择无法确认" : nil);
}
- (NSString *)axs_cachekeeper_snapshot_note {
    NSDictionary *record=self.axs_cachekeeper_scanSnapshot;
    NSString *state=record[@"scanProgress"][@"state"];
    if ([state isEqual:@"identityChanged"]) return @"应用或目录已变化，需重新检测";
    if (self.axs_cachekeeper_recordChanged) return @"检测记录已变化或不可读，需重新检测";
    if (state && ![state isEqual:@"complete"] && ![state isEqual:@"partial"]) return @"检测未完成，仅供查看";
    NSString *version=axs_cachekeeper_scan_release_note(record,self.installedRelease ?: (state ? @{} : nil));
    if (version) return version;
    if ([record[@"scanRelease"] count] && (!state || ![record[@"bundle"] isEqual:self.bundle])) return @"检测记录未确认，需重新检测";
    return self.axs_cachekeeper_containerNotes[@""];
}
- (NSString *)axs_cachekeeper_note_for_path:(NSString *)relative {
    NSString *note=[self axs_cachekeeper_snapshot_note];
    if (note || ![self.axs_cachekeeper_scanSnapshot[@"scanRelease"] count]) return note;
    if (!self.axs_cachekeeper_containerNotes) return @"正在核对应用容器";
    if (![relative hasPrefix:@"Group/"]) return [self.axs_cachekeeper_scanSnapshot[@"home"] length] ? nil : @"主容器未确认，需重新检测";
    NSArray *parts=[relative componentsSeparatedByString:@"/"];
    if (parts.count<3 || !axs_cachekeeper_bundle_id(parts[1]) || ![self.axs_cachekeeper_scanSnapshot[@"groups"][parts[1]] length]) return @"共享容器未确认，需重新检测";
    return self.axs_cachekeeper_containerNotes[parts[1]];
}
- (NSString *)axs_cachekeeper_note_for_row:(NSDictionary *)row {
    // 自动回执不含可复核的容器信息，不能据此改写用户选择或拼接绝对路径。
    if ([row[@"automatic"] isEqual:@YES]) return @"上次自动发现，检测目录后可单独设置";
    return [self axs_cachekeeper_note_for_path:row[@"path"]];
}
- (void)axs_cachekeeper_reload {
    self.displayCache=nil;
    [self axs_cachekeeper_refresh_injection_conditions];
    NSDictionary *report=[self axs_cachekeeper_receipt:@"auto"];
    NSArray *rows=axs_cachekeeper_display_rows(self.rows,[self axs_cachekeeper_snapshot_note] ? nil : report[@"discoveredPaths"]);
    NSDictionary *directories=[self axs_cachekeeper_display:@"directories.plist"];
    NSDictionary *states=[self axs_cachekeeper_display:@"appEnabled.plist"];
    NSString *error=[self axs_cachekeeper_selection_error];
    if (error) self.actionStatus=nil;
    self.cacheRows=error ? axs_cachekeeper_manageable_rows(rows) : axs_cachekeeper_prioritized_rows(rows,directories[self.bundle],states[self.bundle]);
    self.otherRows=axs_cachekeeper_known_readonly_rows(rows);
    self.unknownRows=axs_cachekeeper_unknown_rows(rows);
    self.enableAllButton.enabled=!self.timer && !error;
    [self.tableView reloadData];
}
- (void)axs_cachekeeper_refresh_injection_conditions {
    if (self.axs_cachekeeper_injectionReadPending || !self.bundle.length) return;
    self.axs_cachekeeper_injectionReadPending=YES;
    NSString *bundle=[self.bundle copy];
    NSString *path=[jbroot(@"/var/mobile/Library/Preferences/com.opa334.choicyprefs.plist") copy];
    __weak typeof(self) weak=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        @autoreleasepool {
            NSDictionary *projection=axs_cachekeeper_injection_conditions_projection(
                axs_cachekeeper_injection_conditions_read(path),bundle);
            dispatch_async(dispatch_get_main_queue(),^{
                __strong typeof(weak) self=weak;
                if (!self) return;
                self.axs_cachekeeper_injectionReadPending=NO;
                self.axs_cachekeeper_savedInjectionConditions=projection;
                [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:7 inSection:0]]
                                      withRowAnimation:UITableViewRowAnimationNone];
            });
        }
    });
}
- (void)axs_cachekeeper_apply_snapshot:(NSDictionary *)record {
    self.axs_cachekeeper_scanSnapshot=record;
    self.rows=axs_cachekeeper_parent_rows(record[@"rows"]);
    self.scanUpdated=record[@"updated"];self.scanError=record[@"error"];
    self.axs_cachekeeper_historyStamp=nil;
}
- (void)viewDidLoad {
    [super viewDidLoad];self.title=self.appName;
    self.axs_cachekeeper_releaseQueue=dispatch_queue_create("dev.local.cachekeeper.detail-release",DISPATCH_QUEUE_SERIAL);
    NSError *historyError=nil;
    NSDictionary *history=axs_cachekeeper_read_records([self file:@"snapshots.plist"],&historyError);
    NSDictionary *saved=history[self.bundle];
    if (saved[@"bundle"] && ![saved[@"bundle"] isEqual:self.bundle]) self.axs_cachekeeper_recordChanged=YES;
    else [self axs_cachekeeper_apply_snapshot:saved];
    if (historyError) self.axs_cachekeeper_recordChanged=YES;
    self.scanButton=[[UIBarButtonItem alloc] initWithTitle:@"检测目录" style:UIBarButtonItemStylePlain target:self action:@selector(scan)];
    self.enableAllButton=[[UIBarButtonItem alloc] initWithTitle:@"一键开启" style:UIBarButtonItemStylePlain target:self action:@selector(axs_cachekeeper_enable_all)];
    self.enableAllButton.accessibilityLabel=@"开启自动模式、网络磁盘缓存限制与新增缓存自动发现";
    self.navigationItem.rightBarButtonItems=@[self.enableAllButton,self.scanButton];
    [self axs_cachekeeper_reload];
}
- (void)scan {
    if (self.timer) {
        NSError *error=nil;
        if (![@{@"bundle":self.bundle,@"token":self.token,@"cancel":@YES} writeToURL:[NSURL fileURLWithPath:[self file:@"request.plist"]] error:&error])
            [self message:@"停止请求保存失败，检测状态未改变。"];
        else {self.scanButton.title=@"正在停止";self.scanButton.enabled=NO;}
        return;
    }
    self.actionStatus=nil;
    self.token=NSUUID.UUID.UUIDString;
    NSError *error=nil;
    if (![@{@"bundle":self.bundle,@"token":self.token} writeToURL:[NSURL fileURLWithPath:[self file:@"request.plist"]] error:&error]) {
        [self message:[NSString stringWithFormat:@"无法写入检测请求：%@（%@/%ld）。请检查配置目录是否存在、可写后重试。",error.localizedDescription,error.domain,(long)error.code]];return;
    }
    [self axs_cachekeeper_invalidate_actions];
    self.started=NSProcessInfo.processInfo.systemUptime;
    self.scanButton.enabled=YES;self.scanButton.title=@"停止";
    self.enableAllButton.enabled=NO;
    self.title=@"正在检测…";
    __weak typeof(self) weak=self;
    self.timer=[NSTimer scheduledTimerWithTimeInterval:.5 repeats:YES block:^(NSTimer *timer){[weak check];}];
    [self axs_cachekeeper_reload];
}
- (BOOL)axs_cachekeeper_matches_request:(NSDictionary *)record {
    return [record[@"token"] isEqual:self.token] && [record[@"bundle"] isEqual:self.bundle];
}
- (void)check {
    NSError *readError=nil;
    NSDictionary *result=axs_cachekeeper_read_records([self file:@"scan.plist"],&readError);
    if (readError) self.scanError=readError.localizedDescription;
    // The per-app history remains usable if another request replaced the global receipt,
    // or if the dedicated receipt write failed but the history failure marker succeeded.
    NSDictionary *history=axs_cachekeeper_read_records([self file:@"snapshots.plist"],NULL);
    NSDictionary *saved=history[self.bundle];
    if ([self axs_cachekeeper_matches_request:saved] &&
        (![self axs_cachekeeper_matches_request:result] || [saved[@"scanProgress"][@"state"] isEqual:@"saveFailed"])) result=saved;
    if ([self axs_cachekeeper_matches_request:result]) {
        // 详情页停留期间也可能升级。仅本次请求经终态复核后的版本可替换列表快照。
        NSString *state=result[@"scanProgress"][@"state"];
        if (([state isEqual:@"complete"] || [state isEqual:@"partial"]) && [result[@"scanRelease"] count])
            self.installedRelease=result[@"scanRelease"];
        [self axs_cachekeeper_invalidate_actions];
        [self axs_cachekeeper_apply_snapshot:result];
        self.axs_cachekeeper_recordChanged=NO;
        if ([result[@"scanProgress"][@"state"] isEqual:@"running"]) {
            self.title=[NSString stringWithFormat:@"已计量 %@ 项…",result[@"scanProgress"][@"entriesVisited"]];
            [self axs_cachekeeper_reload];
            if ([NSDate.date timeIntervalSinceDate:result[@"updated"]]<30) return;
            self.scanError=@"30 秒未收到新进度，检测状态未知；可重新发起检测。";
        } else {
            [self.timer invalidate];self.timer=nil;self.scanButton.enabled=YES;self.scanButton.title=@"检测目录";self.title=self.appName;
            [self axs_cachekeeper_reload];[self axs_cachekeeper_refresh_visible_release];
            if (self.scanError.length) { [self message:self.scanError];return; }
            if (!self.rows.count) [self message:@"没有检测到候选目录。请先打开该应用再返回检测，或检查插件是否已加载。"];
            return;
        }
    }
    if (NSProcessInfo.processInfo.systemUptime-self.started>30) {
        [self.timer invalidate];self.timer=nil;self.title=self.appName;self.scanButton.enabled=YES;self.scanButton.title=@"检测目录";
        [self axs_cachekeeper_reload];
        [self message:self.scanError.length ? self.scanError : @"尚未收到检测进度，状态未知。可重新检测；请检查桌面服务及配置目录访问。"];
    }
}
- (NSDictionary *)axs_cachekeeper_release_for_bundle:(NSString *)bundle {
    NSDictionary *previous=[bundle isEqual:_axs_cachekeeper_installationBundle] ? _axs_cachekeeper_installation : nil;
    _axs_cachekeeper_installationBundle=[bundle copy];
    _axs_cachekeeper_installation=previous ? axs_cachekeeper_registry_installation(bundle,previous) : nil;
    if (!_axs_cachekeeper_installation) _axs_cachekeeper_installation=axs_cachekeeper_registry_installation(bundle,nil);
    return axs_cachekeeper_scan_release(_axs_cachekeeper_installation);
}
- (NSDictionary *)axs_cachekeeper_containers_for_bundle:(NSString *)bundle {
    return axs_cachekeeper_registry_containers(bundle);
}
// 只把失配原因送回页面，当前注册路径留在后台。空键表示整次检测已失效。
- (NSDictionary *)axs_cachekeeper_container_notes:(NSDictionary *)snapshot current:(NSDictionary *)current {
    NSString *home=[current[@"home"] path];
    if ([snapshot[@"home"] length] && !home.length) return @{@"":@"主容器未确认，需重新检测"};
    if (home.length && ![home isEqual:snapshot[@"home"]]) return @{@"":@"主容器已变化，需重新检测"};
    NSDictionary *saved=snapshot[@"scanRoots"];
    NSData *primary=axs_cachekeeper_scan_root_key(current[@"home"]);
    if ([snapshot[@"home"] length]) {
        if (![saved[@""] length]) return @{@"":@"历史容器未确认，需重新检测"};
        if (!primary.length) return @{@"":@"主容器未确认，暂时只读"};
        if (![saved[@""] isEqual:primary]) return @{@"":@"主容器已变化，需重新检测"};
    }
    NSMutableDictionary *notes=[NSMutableDictionary new];
    for (NSString *identifier in snapshot[@"groups"]) {
        if (!axs_cachekeeper_bundle_id(identifier)) continue;
        NSString *path=[current[@"groups"][identifier] path];
        if (!path.length) notes[identifier]=@"共享容器未确认，需重新检测";
        else if (![path isEqual:snapshot[@"groups"][identifier]]) notes[identifier]=@"共享容器已变化，需重新检测";
        else {
            NSData *key=axs_cachekeeper_scan_root_key(current[@"groups"][identifier]);
            if (![saved[identifier] length]) notes[identifier]=@"历史共享容器未确认，需重新检测";
            else if (!key.length) notes[identifier]=@"共享容器未确认，暂时只读";
            else if (![saved[identifier] isEqual:key]) notes[identifier]=@"共享容器已变化，需重新检测";
        }
    }
    return notes;
}
- (BOOL)axs_cachekeeper_can_recheck:(NSDictionary *)snapshot generation:(NSUInteger)generation forAction:(BOOL)action {
    if (!self.statusTimer || self.timer || self.axs_cachekeeper_backgrounded || !self.bundle.length ||
        generation!=self.axs_cachekeeper_visibleGeneration || snapshot!=self.axs_cachekeeper_scanSnapshot) return NO;
    // 首次状态刷新在 viewWillAppear 发起，目录动作还必须属于当前可见页面。
    if (!action) return YES;
    UINavigationController *navigation=self.navigationController;
    return self.viewIfLoaded.window && (!navigation || navigation.topViewController==self);
}
- (void)axs_cachekeeper_recheck_snapshot:(NSDictionary *)snapshot path:(NSString *)relative generation:(NSUInteger)generation action:(void (^)(CKScanPage *))action {
    if (![self axs_cachekeeper_can_recheck:snapshot generation:generation forAction:action!=nil]) return;
    if (action && (self.axs_cachekeeper_recordChanged || ![snapshot[@"bundle"] isEqual:self.bundle] || ![snapshot[@"scanRelease"] count])) return;
    if (!action && self.axs_cachekeeper_refreshPending) return;
    if (!action) self.axs_cachekeeper_refreshPending=YES;
    NSString *bundle=self.bundle,*path=[self file:@"snapshots.plist"];
    NSArray *prior=self.axs_cachekeeper_historyStamp;
    dispatch_async(self.axs_cachekeeper_releaseQueue,^{
        @autoreleasepool {
            struct stat info;
            NSArray *stamp=(!stat(path.fileSystemRepresentation,&info) && S_ISREG(info.st_mode)) ? axs_cachekeeper_record_stamp(&info) : nil;
            NSError *error=nil;
            NSDictionary *saved=action || ![stamp isEqual:prior] ? axs_cachekeeper_read_records(path,&error)[bundle] : snapshot;
            BOOL same=saved==snapshot || [saved isEqual:snapshot];
            BOOL valid=!error && (!saved || [saved[@"bundle"] isEqual:bundle]);
            // 单次保存失败时，历史文件可能仍是前一轮，不能用旧结果覆盖失败提示。
            BOOL failed=[snapshot[@"scanProgress"][@"state"] isEqual:@"saveFailed"];
            NSComparisonResult order=snapshot[@"updated"] ? [saved[@"updated"] compare:snapshot[@"updated"]] : NSOrderedDescending;
            BOOL replace=!same && valid && [saved[@"token"] length] && saved[@"scanProgress"] &&
                (order==NSOrderedDescending || (order==NSOrderedSame && !failed));
            NSDictionary *next=replace ? saved : snapshot;
            BOOL stale=!valid || (!same && !replace);
            BOOL hasRelease=[next[@"scanRelease"] count]>0;
            BOOL needsVersion=hasRelease || axs_cachekeeper_presentation_needs_host_version(bundle);
            NSDictionary *release=needsVersion ? [self axs_cachekeeper_release_for_bundle:bundle] ?: @{} : nil;
            NSDictionary *containers=hasRelease ? [self axs_cachekeeper_containers_for_bundle:bundle] : nil;
            NSDictionary *notes=[self axs_cachekeeper_container_notes:next current:containers];
            dispatch_async(dispatch_get_main_queue(),^{
                if (generation!=self.axs_cachekeeper_visibleGeneration) return;
                if (!action) self.axs_cachekeeper_refreshPending=NO;
                if (![self axs_cachekeeper_can_recheck:snapshot generation:generation forAction:action!=nil] || ![self.bundle isEqual:bundle]) return;
                BOOL changed=replace || self.axs_cachekeeper_recordChanged!=stale || (release && ![self.installedRelease isEqual:release]) ||
                    ![self.axs_cachekeeper_containerNotes isEqual:notes];
                if (replace || stale!=self.axs_cachekeeper_recordChanged) [self axs_cachekeeper_invalidate_actions];
                if (replace) [self axs_cachekeeper_apply_snapshot:next];
                self.axs_cachekeeper_historyStamp=stale ? nil : stamp;
                if (release) self.installedRelease=release;
                self.axs_cachekeeper_containerNotes=notes;self.axs_cachekeeper_recordChanged=stale;
                if (action && same && !stale && ![self axs_cachekeeper_note_for_path:relative]) {action(self);return;}
                if (action || replace) self.actionStatus=nil;
                if (changed || action) [self axs_cachekeeper_reload];
            });
        }
    });
}
- (void)axs_cachekeeper_refresh_visible_release {
    [self axs_cachekeeper_recheck_snapshot:self.axs_cachekeeper_scanSnapshot path:nil generation:self.axs_cachekeeper_visibleGeneration action:nil];
}
- (void)axs_cachekeeper_invalidate_actions {
    self.axs_cachekeeper_visibleGeneration++;self.axs_cachekeeper_refreshPending=NO;
    self.axs_cachekeeper_containerNotes=nil;
}
- (void)axs_cachekeeper_background:(NSNotification *)notification {
    self.axs_cachekeeper_backgrounded=YES;[self axs_cachekeeper_invalidate_actions];
}
- (void)axs_cachekeeper_became_active:(NSNotification *)notification {
    self.axs_cachekeeper_backgrounded=NO;[self axs_cachekeeper_invalidate_actions];
    [self axs_cachekeeper_reload];[self axs_cachekeeper_refresh_visible_release];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; [self axs_cachekeeper_reload];
    if (self.statusTimer) return;
    self.axs_cachekeeper_backgrounded=NO;
    __weak typeof(self) weak=self;
    self.statusTimer=[NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer){
        if (weak.axs_cachekeeper_backgrounded) return;
        [weak axs_cachekeeper_reload];[weak axs_cachekeeper_refresh_visible_release];
    }];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(axs_cachekeeper_background:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(axs_cachekeeper_became_active:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [self axs_cachekeeper_refresh_visible_release];
}
- (void)viewWillDisappear:(BOOL)animated {
    [self axs_cachekeeper_invalidate_actions];
    [self.statusTimer invalidate];self.statusTimer=nil;
    [super viewWillDisappear:animated];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
}
- (void)dealloc { [self.timer invalidate];[self.statusTimer invalidate]; }
- (void)message:(NSString *)text {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"目录检测" message:text preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:alert animated:YES completion:nil];
}
- (void)axs_cachekeeper_filza_error:(NSString *)reason path:(NSString *)path {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Filza 目录打开失败" message:reason preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"复制目录路径" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string=path;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)axs_cachekeeper_open_filza:(NSString *)path {
    Class proxyClass=NSClassFromString(@"LSApplicationProxy");
    SEL lookup=NSSelectorFromString(@"applicationProxyForIdentifier:");
    id proxy=[proxyClass respondsToSelector:lookup] ? ((id(*)(id,SEL,id))objc_msgSend)(proxyClass,lookup,AxsCacheKeeperFilzaBundleID) : nil;
    SEL bundleSelector=NSSelectorFromString(@"bundleURL");
    NSURL *bundle=[proxy respondsToSelector:bundleSelector] ? ((id(*)(id,SEL))objc_msgSend)(proxy,bundleSelector) : nil;
    NSDictionary *info=[bundle isKindOfClass:NSURL.class] ? [NSDictionary dictionaryWithContentsOfURL:[bundle URLByAppendingPathComponent:@"Info.plist"]] : nil;
    if (!info) {
        [self axs_cachekeeper_filza_error:@"无法读取系统注册的 Filza 信息；可能未安装、注册未刷新或访问受限。可先在桌面打开 Filza，再试一次。" path:path];return;
    }
    NSURL *url=axs_cachekeeper_filza_url(path,info);
    if (!url) { [self axs_cachekeeper_filza_error:@"目录路径无效，未发送打开请求。" path:path];return; }
    __weak typeof(self) weak=self;
    __block BOOL finished=NO;
    void (^complete)(BOOL,NSError *)=^(BOOL success,NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (finished) return;
            finished=YES;
            if (!success) {
                NSString *details=error ? [NSString stringWithFormat:@"%@（%@/%ld）",error.localizedDescription,error.domain,(long)error.code] : @"系统拒绝了目录打开请求";
                [weak axs_cachekeeper_filza_error:[NSString stringWithFormat:@"Filza %@：%@。这不等于 Filza 未安装。",info[@"CFBundleShortVersionString"] ?: @"",details] path:path];
            } else {
                weak.actionStatus=@"已向 Filza 发送目录打开请求";
                [weak axs_cachekeeper_reload];
            }
        });
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,8*NSEC_PER_SEC),dispatch_get_main_queue(), ^{
        complete(NO,[NSError errorWithDomain:@"CacheKeeper.Filza" code:2 userInfo:@{NSLocalizedDescriptionKey:@"系统未及时返回打开结果"}]);
    });
    if (!url.isFileURL) {
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {complete(success,nil);}];return;
    }
    // Filza 5 官方包没有 URL scheme，使用已存在的应用标识 + 文件投递接口。
    static void *frontBoard;
    static dispatch_once_t once;
    dispatch_once(&once, ^{frontBoard=dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices",RTLD_LAZY|RTLD_LOCAL);});
    CFStringRef const *keyAddress=frontBoard ? (CFStringRef const *)dlsym(frontBoard,"FBSOpenApplicationOptionKeyPayloadURL") : NULL;
    NSString *payloadKey=keyAddress ? (__bridge NSString *)*keyAddress : nil;
    Class workspaceClass=NSClassFromString(@"LSApplicationWorkspace");
    SEL shared=NSSelectorFromString(@"defaultWorkspace");
    id workspace=[workspaceClass respondsToSelector:shared] ? ((id(*)(id,SEL))objc_msgSend)(workspaceClass,shared) : nil;
    id configuration=[NSClassFromString(@"_LSOpenConfiguration") new];
    axs_cachekeeper_send_filza_document(workspace,configuration,payloadKey,url,complete);
}
- (NSArray *)orderedRows {
    return self.cacheRows ?: @[];
}
- (NSDictionary *)axs_cachekeeper_row_at:(NSIndexPath *)path {
    if (path.section==1 && (NSUInteger)path.row<self.cacheRows.count) return self.cacheRows[path.row];
    if (path.section==2 && self.showUnknownData && path.row>0 && (NSUInteger)(path.row-1)<self.unknownRows.count) return self.unknownRows[path.row-1];
    if (path.section==3 && self.showOtherData && path.row>0 && (NSUInteger)(path.row-1)<self.otherRows.count) return self.otherRows[path.row-1];
    return nil;
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)table contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)path point:(CGPoint)point {
    UIMenu *menu=[self axs_cachekeeper_menu_for_row:[self axs_cachekeeper_row_at:path]];
    if (!menu) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray *suggested) {return menu;}];
}
- (void)axs_cachekeeper_inspect:(NSString *)relative snapshot:(NSDictionary *)snapshot generation:(NSUInteger)generation {
    [self axs_cachekeeper_recheck_snapshot:snapshot path:relative generation:generation action:^(CKScanPage *page) {
        [page.navigationController pushViewController:[[AxsCacheKeeperInspectionPage alloc] initWithBundle:page.bundle path:relative] animated:YES];
    }];
}
- (UIMenu *)axs_cachekeeper_menu_for_row:(NSDictionary *)row {
    NSDictionary *snapshot=self.axs_cachekeeper_scanSnapshot;
    NSString *relative=row[@"path"],*displayPath=relative,*home=snapshot[@"home"];
    if (self.timer || !relative || [self axs_cachekeeper_note_for_row:row]) return nil;
    if ([relative hasPrefix:@"Group/"]) {
        NSArray *parts=[relative componentsSeparatedByString:@"/"];
        if (parts.count<3) return nil;
        home=snapshot[@"groups"][parts[1]];
        relative=[[parts subarrayWithRange:NSMakeRange(2,parts.count-2)] componentsJoinedByString:@"/"];
    }
    if (!home.length || !axs_cachekeeper_relative_path(relative)) return nil;
    NSString *fullPath=[home stringByAppendingPathComponent:relative];
    NSUInteger generation=self.axs_cachekeeper_visibleGeneration;
    __weak typeof(self) weak=self;
    UIAction *open=[UIAction actionWithTitle:@"在 Filza 中打开目录" image:[UIImage systemImageNamed:@"folder"] identifier:nil handler:^(UIAction *action) {
        [weak axs_cachekeeper_recheck_snapshot:snapshot path:displayPath generation:generation action:^(CKScanPage *page) { [page axs_cachekeeper_open_filza:fullPath]; }];
    }];
    UIAction *inspect=[UIAction actionWithTitle:@"深度检测／查看档案" image:[UIImage systemImageNamed:@"doc.text.magnifyingglass"] identifier:nil handler:^(UIAction *action) {
        [weak axs_cachekeeper_inspect:displayPath snapshot:snapshot generation:generation];
    }];
    return [UIMenu menuWithTitle:@"" children:@[inspect,open]];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return 4; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    if (section==0) return axs_cachekeeper_presentation_special_scope(self.bundle,self.installedRelease) ? 9 : 8;
    if (section==1) return MAX((NSUInteger)1,self.cacheRows.count);
    if (section==2) return self.unknownRows.count ? 1+(self.showUnknownData ? self.unknownRows.count : 0) : 0;
    return self.otherRows.count ? 1+(self.showOtherData ? self.otherRows.count : 0) : 0;
}
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section {
    if (section==0) return @"缓存控制";
    if (section==1) {
        NSString *header=[NSString stringWithFormat:@"可管理缓存 · 已选置顶 · %lu 个父目录\n大小快照：%@（点击检测目录刷新）",(unsigned long)self.cacheRows.count,self.scanUpdated ? axs_cachekeeper_time_string(self.scanUpdated) : @"尚未检测"];
        NSDictionary *record=self.axs_cachekeeper_scanSnapshot;
        if (!record.count) return header;
        NSString *panel=[[NSBundle bundleForClass:self.class] objectForInfoDictionaryKey:@"CacheKeeperPackageVersion"];
        return [header stringByAppendingFormat:@"\n上次响应 · %@",axs_cachekeeper_presentation_service(record,panel)];
    }
    if (section==2) return self.unknownRows.count ? @"用途未知 · 待分析" : nil;
    return self.otherRows.count ? @"混合用途与共享数据" : nil;
}
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
    if (section==0) {
        NSString *controls=@"一键开启会启用自动模式、标准 NSURLCache 限制和自动发现，保留手动排除。无需先检测目录。图片写入限制仅覆盖已适配的 SDWebImage 磁盘写入路径；网页缓存回收需单独开启。限制磁盘缓存可能增加流量和重复加载。";
        if (![self.bundle isEqualToString:@"app.swiftgram.ios"]) return controls;
        return [controls stringByAppendingString:@"\n\n手动清理 Swiftgram 聊天媒体缓存：返回应用列表，长按 Swiftgram 并点「启动」。在 Swiftgram 13.0（319）中，进入「设置 → 数据与存储 → 存储用量（Storage Usage）」，选择要清理的媒体并确认。返回此页后可点「检测目录」刷新大小。"];
    }
    if (section==2) return self.unknownRows.count ? @"点击目录进入只读深度检测：类型组成、文件时间与最大文件。未知不等于必需，也不等于垃圾。未知内容暂不自动清理，待专属识别规则按占用适配；已定级为日志的目录仅清理日志特征文件。每目录开关默认开启（参与内容审查）；关闭则保留该目录，不自动清理。" : nil;
    if (section==3) return self.otherRows.count ? @"这些目录可能同时包含资源、业务状态或缓存，尚未逐项确认；不自动清理。已知敏感持久化目录已隐藏。" : nil;
    NSString *message=@"检测目录只更新大小快照，不删除 APP 文件；等待期间显示值不会自行重算。普通缓存须在 APP 稳定挂起满 60 秒或完全退出、文件超过 60 秒并通过预检后处理；专属日志必须完全退出。标准缓存目录（Library/Caches、tmp）按平台用途清理，数据库、图片和无后缀文件也可能清理；用户排除、已确认草稿、唯一副本及必要状态优先保留。自建 Cache 同名目录、Documents 和共享容器不会因此获得删除权限。未知资源等待专属规则。已选目录内新增内容自动覆盖；新增标准缓存根按自动发现选项纳入。点击目录查看实际删除和失败记录。";
    NSString *error=self.scanError.length ? self.scanError : (self.axs_cachekeeper_recordChanged ? [self axs_cachekeeper_snapshot_note] : nil);
    return error.length ? [error stringByAppendingFormat:@"\n%@",message] : message;
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    if (path.section==0 && path.row==0) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=@"此 APP 缓存控制";
        NSDictionary *report = [self axs_cachekeeper_receipt:@"auto"];
        cell.detailTextLabel.numberOfLines = 0;
        NSDictionary *states=[self axs_cachekeeper_display:@"appEnabled.plist"];
        NSDictionary *selected=[self axs_cachekeeper_display:@"directories.plist"];
        UISwitch *toggle=[UISwitch new];
        toggle.on=axs_cachekeeper_app_enabled(states[self.bundle]);
        NSString *summaryText = report ? axs_cachekeeper_summary(nil,report) : @"清理记录读取失败";
        NSString *error=[self axs_cachekeeper_selection_error];
        if (error) {
            if (![self axs_cachekeeper_settings_error]) error=[error stringByAppendingString:toggle.on ? @"，仍可关闭" : @"，暂不可开启"];
            summaryText=[error stringByAppendingFormat:@"\n%@",summaryText];
        }
        else if (!toggle.on) summaryText=[summaryText stringByAppendingString:@"\n未开启；打开总开关、单项开启或一键开启后才生效"];
        else if (!axs_cachekeeper_selected_paths(selected,states,self.bundle).count && !axs_cachekeeper_auto_discover(states[self.bundle])) summaryText=[summaryText stringByAppendingString:@"\n总开关已开启；未选择文件清理目录，网络缓存按独立选项执行"];
        NSString *note=[self axs_cachekeeper_snapshot_note];
        if (note) summaryText=[note stringByAppendingFormat:@"\n%@",summaryText];
        if (self.actionStatus.length) summaryText=[self.actionStatus stringByAppendingFormat:@"\n%@",summaryText];
        NSMutableAttributedString *summaryStyled = [[NSMutableAttributedString alloc] initWithString:summaryText];
        NSRange totalLine = [summaryText rangeOfString:@"累计清理 "];
        NSRange lastLine = [summaryText rangeOfString:@"上次清理："];
        NSUInteger redStart = totalLine.location != NSNotFound ? totalLine.location : lastLine.location;
        if (redStart != NSNotFound) {
            NSUInteger scanFrom = (lastLine.location != NSNotFound && lastLine.location >= redStart) ? lastLine.location : redStart;
            NSUInteger lineEnd = scanFrom;
            while (lineEnd < summaryText.length && [summaryText characterAtIndex:lineEnd] != '\n') lineEnd++;
            [summaryStyled addAttribute:NSForegroundColorAttributeName value:UIColor.systemRedColor range:NSMakeRange(redStart, lineEnd - redStart)];
        }
        cell.detailTextLabel.attributedText = summaryStyled;
        [toggle addTarget:self action:@selector(master:) forControlEvents:UIControlEventValueChanged];
        toggle.enabled=!error || toggle.on;
        if (![self axs_cachekeeper_settings_error]) cell.accessoryView=toggle;
        return cell;
    }
    if (path.section==0 && path.row==1) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        NSDictionary *states=[self axs_cachekeeper_display:@"appEnabled.plist"];
        UILabel *label=[UILabel new];label.text=@"选择一种模式";label.font=[UIFont preferredFontForTextStyle:UIFontTextStyleBody];label.adjustsFontForContentSizeCategory=YES;
        UISegmentedControl *control=[[UISegmentedControl alloc] initWithItems:@[@"自动",@"限制缓存并清理",@"只清理"]];
        NSArray *modes=@[@"auto",@"prevent",@"clean"];
        NSString *error=[self axs_cachekeeper_settings_error];
        control.enabled=!error;
        control.selectedSegmentIndex=error ? UISegmentedControlNoSegment : (NSInteger)[modes indexOfObject:axs_cachekeeper_mode(states[self.bundle])];
        if (error) label.text=error;
        control.accessibilityLabel=@"缓存控制模式，三选一";
        [control addTarget:self action:@selector(axs_cachekeeper_mode_changed:) forControlEvents:UIControlEventValueChanged];
        UILabel *detail=[UILabel new];detail.numberOfLines=0;detail.font=[UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];detail.textColor=UIColor.secondaryLabelColor;detail.adjustsFontForContentSizeCategory=YES;
        detail.text=@"三种模式都清理已确认的缓存。APP 挂起满 60 秒后可开始；专属日志需要完全退出。\n自动、限制缓存并清理：当前执行策略相同；下方开关只限制标准 NSURLCache，已适配 SDWebImage 磁盘写入由图片缓存路径单独观察和限制。\n只清理：允许 NSURLCache 与 SDWebImage 原有写盘，之后再清理。网页缓存由独立开关控制。未知写入方不在 SDWebImage 观察范围内；未知私有资源和已保留内容保持不动。";
        UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[label,control,detail]];
        stack.axis=UILayoutConstraintAxisVertical;stack.spacing=10;stack.translatesAutoresizingMaskIntoConstraints=NO;
        [cell.contentView addSubview:stack];
        UILayoutGuide *margins=cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],[stack.topAnchor constraintEqualToAnchor:margins.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor],[control.heightAnchor constraintGreaterThanOrEqualToConstant:44]]];
        cell.selectionStyle=UITableViewCellSelectionStyleNone;return cell;
    }
    if (path.section==0 && path.row==2) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=@"限制标准 NSURLCache";
        NSDictionary *states=[self axs_cachekeeper_display:@"appEnabled.plist"];
        UISwitch *toggle=[UISwitch new];toggle.on=axs_cachekeeper_url_cache_enabled(states[self.bundle]);
        toggle.enabled=axs_cachekeeper_wants_restriction(states[self.bundle]);
        NSString *error=[self axs_cachekeeper_settings_error];
        cell.detailTextLabel.text=error ?: (toggle.enabled ? @"仅限标准 NSURLCache；SDWebImage 已适配磁盘写入由当前模式控制。可能增加流量；不改变内存缓存" : @"只清理模式允许标准 NSURLCache 与 SDWebImage 原有写盘；选项已保留");
        NSDictionary *result=[self axs_cachekeeper_receipt:@"network"];
        if (!result) cell.detailTextLabel.text=[cell.detailTextLabel.text stringByAppendingString:@"\n网络缓存记录读取失败"];
        else if (result.count) {
            NSString *status=[result[@"policyObservation"] isEqual:@"configurationUnavailable"] ? @"配置不可用，未确认当前设置或主动关闭" :
                [result[@"policyObservation"] isEqual:@"capacityRestoreReported"] ? @"此宿主进程已完成容量恢复配置" :
                [result[@"policyObservation"] isEqual:@"disabledInProcess"] ? @"此宿主进程未启用限制" : [result[@"prevent"] boolValue] ? ([result[@"applied"] boolValue] ? @"容量与存储入口策略已配置" : @"限制未全部应用") :
                ([result[@"applied"] boolValue] ? @"本次未请求限制，未确认此前限制生效或恢复" : @"容量恢复待重试");
            NSString *panelVersion=[[NSBundle bundleForClass:self.class] objectForInfoDictionaryKey:@"CacheKeeperPackageVersion"];
            cell.detailTextLabel.text=[cell.detailTextLabel.text stringByAppendingFormat:@"\n%@\n当时NSURLCache策略：%@；覆盖范围限于公开存储入口，实际写盘效果未验证。",axs_cachekeeper_presentation_saved_runtime(result,panelVersion),status];
        }
        cell.detailTextLabel.numberOfLines=0;
        [toggle addTarget:self action:@selector(axs_cachekeeper_network_changed:) forControlEvents:UIControlEventValueChanged];
        if (!error) cell.accessoryView=toggle;
        return cell;
    }
    if (path.section==0 && path.row==3) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=@"自动纳入新增缓存目录";
        cell.detailTextLabel.text=@"退出后定期检查标准缓存根；手动关闭的目录不会重开";cell.detailTextLabel.numberOfLines=0;
        NSDictionary *states=[self axs_cachekeeper_display:@"appEnabled.plist"];
        UISwitch *toggle=[UISwitch new];toggle.on=axs_cachekeeper_auto_discover(states[self.bundle]);
        [toggle addTarget:self action:@selector(axs_cachekeeper_discovery_changed:) forControlEvents:UIControlEventValueChanged];
        NSString *error=[self axs_cachekeeper_selection_error];
        if (error) cell.detailTextLabel.text=error;
        else cell.accessoryView=toggle;
        return cell;
    }
    if (path.section==0 && path.row==4) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=@"切后台回收网页缓存";
        cell.detailTextLabel.numberOfLines=0;
        NSDictionary *states=[self axs_cachekeeper_display:@"appEnabled.plist"];
        id state=states[self.bundle];
        UISwitch *toggle=[UISwitch new];toggle.on=axs_cachekeeper_webkit_disk_cache_enabled(state);
        toggle.accessibilityIdentifier=@"CacheKeeperWebKitDiskCache";
        [toggle addTarget:self action:@selector(axs_cachekeeper_webkit_changed:) forControlEvents:UIControlEventValueChanged];
        NSString *detail=@"回收此 APP 使用的系统网页及媒体磁盘缓存；不请求清理 Cookie、网站数据库或离线网站存储。网页可能需要重新联网。开启后重新打开 APP，再切到后台。";
        NSString *error=[self axs_cachekeeper_settings_error];
        if (error) detail=error;
        else if (!axs_cachekeeper_app_enabled(state)) detail=[detail stringByAppendingString:@"\n此 APP 总开关关闭，暂不执行。"];
        else if (axs_cachekeeper_exclusions(state).count) detail=[detail stringByAppendingString:@"\n已设置目录保留；系统网页接口无法按路径排除，暂不执行。"];
        NSDictionary *record=[self axs_cachekeeper_receipt:@"webkit"];
        if (record.count) detail=[detail stringByAppendingFormat:@"\n%@\n当时结果：%@",axs_cachekeeper_presentation_saved_runtime(record,[[NSBundle bundleForClass:self.class] objectForInfoDictionaryKey:@"CacheKeeperPackageVersion"]),axs_cachekeeper_webkit_message(record)];
        else detail=[detail stringByAppendingString:record ? @"\n尚无执行记录；系统完成回调不代表已测得释放空间。" : @"\n网页缓存记录读取失败"];
        if (record[@"operationHistory"])
            detail=[detail stringByAppendingFormat:@"\n%@",axs_cachekeeper_operation_history_summary(record[@"operationHistory"])];
        cell.detailTextLabel.text=detail;if (!error) cell.accessoryView=toggle;
        cell.selectionStyle=UITableViewCellSelectionStyleNone;return cell;
    }
    if (path.section==0 && path.row==7) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=@"保存的注入条件（只读）";cell.detailTextLabel.numberOfLines=0;
        cell.accessibilityIdentifier=@"CacheKeeperSavedInjectionConditions";
        cell.detailTextLabel.text=axs_cachekeeper_injection_conditions_summary(self.axs_cachekeeper_savedInjectionConditions);
        cell.selectionStyle=UITableViewCellSelectionStyleNone;return cell;
    }
    if (path.section==0 && path.row==6) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=@"宿主运行状态";
        cell.accessibilityIdentifier=@"CacheKeeperReadonlyHost";cell.detailTextLabel.numberOfLines=0;
        NSString *version=[NSBundle bundleForClass:self.class].infoDictionary[@"CacheKeeperPackageVersion"];
        NSMutableArray *parts=[NSMutableArray new];
        for (NSArray *source in @[@[@"host",@"宿主自动记录"],@[@"hostObserved",@"面板观察"]]) {
            NSString *file=[self file:[NSString stringWithFormat:@"Status/%@.%@.plist",self.bundle,source[0]]];
            NSError *error=nil;NSData *bytes=[NSData dataWithContentsOfFile:file options:0 error:&error];
            id raw=bytes ? [NSPropertyListSerialization propertyListWithData:bytes options:0 format:NULL error:&error] : nil;
            NSDictionary *projected=[source[0] isEqual:@"host"] ? axs_cachekeeper_host_projection(raw) : axs_cachekeeper_host_observed_projection(raw);
            NSString *state=bytes ? (projected ? @"available" : @"invalid") : ([error.domain isEqual:NSCocoaErrorDomain] && error.code==NSFileReadNoSuchFileError ? @"missing" : @"unreadable");
            NSDictionary *envelope=projected ? @{@"state":state,@"data":projected} : @{@"state":state};
            [parts addObject:[NSString stringWithFormat:@"%@：%@",source[1],axs_cachekeeper_host_summary(envelope,version)]];
        }
        [parts addObject:@"显示已有运行记录及原始时间；不会主动请求采集或改变配置。"];
        cell.detailTextLabel.text=[parts componentsJoinedByString:@"\n"];cell.selectionStyle=UITableViewCellSelectionStyleNone;return cell;
    }
    if (path.section==0 && path.row==8) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=@"专属缓存范围";cell.detailTextLabel.numberOfLines=0;
        cell.accessibilityIdentifier=@"CacheKeeperSpecialScope";
        NSString *detail=axs_cachekeeper_presentation_special_scope(self.bundle,self.installedRelease);
        if ([self.bundle isEqual:AxsCacheKeeperGurdHostBundle]) {
            NSDictionary *record=[self axs_cachekeeper_receipt:@"gurd"];
            if (!record.count) detail=[detail stringByAppendingString:record ? @"\n尚无资源清理记录" : @"\n资源清理记录读取失败"];
            else {
                NSString *panelVersion=[[NSBundle bundleForClass:self.class] objectForInfoDictionaryKey:@"CacheKeeperPackageVersion"];
                detail=[detail stringByAppendingFormat:@"\n保存记录的插件：%@",axs_cachekeeper_presentation_saved_runtime(record,panelVersion)];
                NSDictionary *operation=[record[@"operations"] lastObject];
                if (operation) detail=[detail stringByAppendingFormat:@"\n最近操作（插件 %@）：%@",operation[@"runtimeInfo"][@"packageVersion"],
                    axs_cachekeeper_presentation_gurd_operation(operation)];
                else detail=[detail stringByAppendingString:@"\n尚无资源清理操作"];
            }
        }
        cell.detailTextLabel.text=detail;cell.selectionStyle=UITableViewCellSelectionStyleNone;return cell;
    }
    if (path.section==0 && path.row==5) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=@"图片 SDK 缓存";cell.detailTextLabel.numberOfLines=0;
        id state=[self axs_cachekeeper_display:@"appEnabled.plist"][self.bundle];
        NSString *detail=@"这里显示 SDWebImage 磁盘写入和清理记录。其他图片组件的状态未知。";
        NSString *error=[self axs_cachekeeper_settings_error];
        if (error) detail=[detail stringByAppendingFormat:@"\n%@",error];
        else if (!axs_cachekeeper_app_enabled(state)) detail=[detail stringByAppendingString:@"\n当前设置：此 APP 已关闭图片缓存管理。"];
        else detail=[detail stringByAppendingString:axs_cachekeeper_wants_restriction(state) ?
            @"\n当前设置：识别到兼容实例后，限制磁盘写入并在后台请求清理。" : @"\n当前设置：允许写盘，识别到兼容实例后在后台请求清理。"];
        NSDictionary *record=[self axs_cachekeeper_receipt:@"imagecache"];
        if (record.count) detail=[detail stringByAppendingFormat:@"\n%@\n%@\n当时结果：%@",
            axs_cachekeeper_presentation_saved_runtime(record,[[NSBundle bundleForClass:self.class] objectForInfoDictionaryKey:@"CacheKeeperPackageVersion"]),
            axs_cachekeeper_presentation_image_writes(record[@"writeObservation"]),axs_cachekeeper_image_cache_message(record)];
        else detail=[detail stringByAppendingString:record ? @"\n尚无可用的图片缓存回执。" : @"\n图片缓存记录读取失败"];
        NSString *pair=axs_cachekeeper_presentation_image_pair(record);
        if (pair) detail=[detail stringByAppendingFormat:@"\n%@",pair];
        if (record[@"operationHistory"])
            detail=[detail stringByAppendingFormat:@"\n%@",axs_cachekeeper_operation_history_summary(record[@"operationHistory"])];
        cell.detailTextLabel.text=detail;cell.selectionStyle=UITableViewCellSelectionStyleNone;return cell;
    }
    if ((path.section==2 || path.section==3) && path.row==0) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        BOOL unknown=path.section==2,expanded=unknown ? self.showUnknownData : self.showOtherData;
        NSArray *items=unknown ? self.unknownRows : self.otherRows;
        unsigned long long bytes=0;BOOL complete=YES;
        for (NSDictionary *row in items) {bytes+=[row[@"bytes"] unsignedLongLongValue];complete&=[row[@"complete"] boolValue];}
        cell.textLabel.text=[NSString stringWithFormat:@"%@%lu 项%@",expanded ? @"收起 " : @"展开 ",(unsigned long)items.count,unknown ? @"用途未知目录" : @"混合／共享数据"];
        cell.textLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];cell.textLabel.textColor=UIColor.systemBlueColor;
        cell.detailTextLabel.text=[NSString stringWithFormat:@"%@\n%@",axs_cachekeeper_presentation_snapshot(@{@"bytes":@(bytes),@"complete":@(complete)},self.scanUpdated),unknown ? @"未知内容暂不自动清理，待专属识别规则按占用适配" : @"不自动处理"];cell.detailTextLabel.numberOfLines=0;
        cell.imageView.image=[UIImage systemImageNamed:unknown ? @"questionmark.folder" : @"folder"];
        cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;cell.accessibilityValue=expanded ? @"已展开" : @"已折叠";return cell;
    }
    NSDictionary *row=[self axs_cachekeeper_row_at:path];
    if (!row) {
        UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.textLabel.text=self.timer ? @"正在检测缓存目录…" : @"尚无可管理缓存目录";
        cell.detailTextLabel.text=[self axs_cachekeeper_selection_error] ?: @"可以直接一键开启。使用目标 APP 后点“检测目录”查看大小。";
        cell.detailTextLabel.numberOfLines=0;cell.selectionStyle=UITableViewCellSelectionStyleNone;return cell;
    }
    NSString *relative=row[@"path"];
    UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text=[relative isEqual:@"Library/Caches"]?@"Library/Caches · 标准缓存":relative;cell.textLabel.numberOfLines=0;cell.detailTextLabel.numberOfLines=0;
    NSString *note=[self axs_cachekeeper_note_for_row:row];
    if (note) {
        cell.detailTextLabel.text=[NSString stringWithFormat:@"%@\n%@",note,axs_cachekeeper_presentation_snapshot(row,self.scanUpdated)];
        cell.selectionStyle=UITableViewCellSelectionStyleNone;return cell;
    }
    NSDictionary *config=[self axs_cachekeeper_display:@"directories.plist"];
    BOOL enabled=NO, partial=NO;
    NSDictionary *master=[self axs_cachekeeper_display:@"appEnabled.plist"];
    NSString *selectionError=[self axs_cachekeeper_selection_error];
    id viewState=master[self.bundle];
    NSArray *available=axs_cachekeeper_enableable_paths(self.cacheRows);
    NSArray *effective=axs_cachekeeper_effective_paths(config[self.bundle],viewState,available);
    enabled=axs_cachekeeper_row_selected(relative,effective);
    for (NSString *selected in effective) if ([selected hasPrefix:[relative stringByAppendingString:@"/"]]) partial=YES;
    NSDictionary *snapshot=self.axs_cachekeeper_scanSnapshot;
    NSArray<NSNumber *> *sizes=axs_cachekeeper_comparable_sizes(relative,snapshot[@"recentScans"],snapshot);
    BOOL masterOn=axs_cachekeeper_app_enabled(master[self.bundle]);
    BOOL manageable=axs_cachekeeper_row_manageable(row);
    BOOL judged=[axs_cachekeeper_log_paths(viewState) containsObject:relative];
    NSString *state=!manageable?@"仅供分析":(!masterOn?@"APP 未开启：不处理任何目录":(enabled?@"已纳入；退出后处理通过预检的缓存":@"未开启／已手动排除"));
    if (partial) state=[state stringByAppendingString:@"（保留旧配置中选定的部分子目录）"];
    if (judged) state=!masterOn ? @"已定级：日志目录；APP 未开启，不处理" : @"已定级：日志目录；退出后仅清理日志特征文件，数据与未知内容保留";
    if ([axs_cachekeeper_directory_kind(relative) isEqual:@"unknown"] && !judged) {
        // 未定级未知目录不走"已纳入/未开启"那套文案：它由内容审查决定，行文须与实际一致。
        // 任务 1 起零证据内容不再自动删除，未确认内容待专属识别规则按占用适配。
        BOOL excluded=axs_cachekeeper_row_selected(relative,axs_cachekeeper_exclusions(viewState));
        state=excluded ? @"已保留：不自动清理" : (!masterOn ? @"APP 未开启：不处理任何目录" : @"内容审查：未知内容暂不自动清理，待专属识别规则按占用适配");
    }
    // 残留分类（任务 5）：三类互斥——待处理（本轮可删未删完）、延期（近期＋变化合并）、
    // 待识别（用途未确认）；失败是独立诊断。字节为逻辑占用估计，非实测释放空间。
    // 结转报告（skipped）只结转未确认残留，其余字段未测量，缺键即未知，不显示为 0。
    NSDictionary *appReport=[self axs_cachekeeper_receipt:@"auto"];
    if (selectionError) state=selectionError;
    if (!appReport) state=[state stringByAppendingString:@"\n清理记录读取失败"];
    NSDictionary *directoryReport=appReport[@"directories"][relative];
    if ([directoryReport isKindOfClass:NSDictionary.class]) {
        NSString *ruleSummary=directoryReport[@"appRuleSummary"];
        if (!selectionError && masterOn && !axs_cachekeeper_row_selected(relative,axs_cachekeeper_exclusions(viewState)) &&
            [ruleSummary isKindOfClass:NSString.class] && ruleSummary.length) {
            state=[@"最近回执：" stringByAppendingString:ruleSummary];
            if ([directoryReport[@"appRuleWaitingForExit"] boolValue]) state=[state stringByAppendingString:@"\n该轮未确认进程完全退出，专属日志暂未处理"];
        }
        state=[state stringByAppendingFormat:@"\n%@",axs_cachekeeper_presentation_receipt(directoryReport,appReport)];
    }
    NSString *size=axs_cachekeeper_presentation_snapshot(row,self.scanUpdated);
    if (sizes.count>=2) size=[size stringByAppendingFormat:@" · 较上次大小快照变化 %+.2f MB",
        (sizes.lastObject.longLongValue-sizes[sizes.count-2].longLongValue)/1048576.0];
    NSString *trend=axs_cachekeeper_size_trend(sizes);
    cell.detailTextLabel.text=[NSString stringWithFormat:@"%@\n%@\n%@\n%@\n点击查看档案／补测大小",size,axs_cachekeeper_directory_description(relative),state,trend];
    if (!selectionError && (manageable || judged || [axs_cachekeeper_directory_kind(relative) isEqual:@"unknown"])) {
        BOOL excluded=axs_cachekeeper_row_selected(relative,axs_cachekeeper_exclusions(viewState));
        UISwitch *toggle=[UISwitch new];toggle.on=manageable ? enabled : (judged || !excluded);
        toggle.enabled=!self.timer;toggle.accessibilityIdentifier=relative;
        NSDictionary *snapshot=self.axs_cachekeeper_scanSnapshot;
        __weak typeof(self) weak=self;
        NSUInteger generation=self.axs_cachekeeper_visibleGeneration;
        [toggle addAction:[UIAction actionWithHandler:^(UIAction *action) {
            BOOL on=[(UISwitch *)action.sender isOn];
            [weak axs_cachekeeper_recheck_snapshot:snapshot path:relative generation:generation action:^(CKScanPage *page) {
                [page axs_cachekeeper_save_directory:relative enabled:on manageable:manageable judged:judged];
            }];
        }] forControlEvents:UIControlEventValueChanged];
        cell.accessoryView=toggle;
    }
    return cell;
}
- (void)master:(UISwitch *)toggle {
    // 单项开启也会启用 APP，不能让较早排队的写入撤销用户刚刚关闭的总开关。
    if (!toggle.on) {
        [self axs_cachekeeper_invalidate_actions];
        [self axs_cachekeeper_refresh_visible_release];
    }
    self.actionStatus=nil;
    NSString *error=axs_cachekeeper_save_master([self file:@"appEnabled.plist"].stringByDeletingLastPathComponent,self.bundle,
        toggle.on ? AxsCacheKeeperSwitchEnable : AxsCacheKeeperSwitchDisable,NULL,^{ axs_cachekeeper_notify_preferences(); });
    if (error) [self message:error];
    [self axs_cachekeeper_reload];
}
- (void)axs_cachekeeper_save_directory:(NSString *)relative enabled:(BOOL)enabled manageable:(BOOL)manageable judged:(BOOL)judged {
    NSString *folder=[self file:@"appEnabled.plist"].stringByDeletingLastPathComponent;
    NSString *error=nil,*status=nil;
    if (manageable) {
        error=axs_cachekeeper_update_selection(folder,self.bundle,@[relative],enabled);
        status=enabled ? @"已开启该缓存目录并保存" : @"已关闭该目录，自动发现不会重新开启";
    } else if (judged) {
        error=axs_cachekeeper_set_log_path(folder,self.bundle,relative,enabled);
        status=enabled ? @"已定级为日志目录；完全退出后按日志规则清理" : @"已取消日志目录定级；恢复为用途未知，按内容审查处理";
    } else {
        error=axs_cachekeeper_set_excluded_path(folder,self.bundle,relative,!enabled);
        status=enabled ? @"已恢复该目录的自动内容审查" : @"已保留该目录，不自动清理";
    }
    if (error) [self message:error]; else axs_cachekeeper_notify_preferences();
    self.actionStatus=error ?: status;
    [self axs_cachekeeper_reload];
}
- (void)axs_cachekeeper_enable_all {
    if (self.timer) return;
    NSString *error=axs_cachekeeper_save_master([self file:@"appEnabled.plist"].stringByDeletingLastPathComponent,self.bundle,
        AxsCacheKeeperSwitchPreset,NULL,^{ axs_cachekeeper_notify_preferences(); });
    if (error) [self message:error];
    self.actionStatus=error ?: @"已保存自动模式和标准 NSURLCache 限制。自动发现使用当前容器，保留手动排除。";
    [self axs_cachekeeper_reload];
}
- (void)axs_cachekeeper_save_mode:(NSString *)mode {
    NSString *path=[self file:@"appEnabled.plist"];
    NSMutableDictionary *states=axs_cachekeeper_edit_configuration(path);
    if (!states) { [self message:@"原配置存在但不可读，已停止保存。"];[self axs_cachekeeper_reload];return; }
    states[self.bundle]=axs_cachekeeper_state_with_mode(states[self.bundle],mode);
    if (![states writeToFile:path atomically:YES]) [self message:@"模式保存失败。"];
    else axs_cachekeeper_notify_preferences();
    self.actionStatus=nil;
    [self axs_cachekeeper_reload];
}
- (void)axs_cachekeeper_network_changed:(UISwitch *)toggle {
    NSString *path=[self file:@"appEnabled.plist"];
    NSMutableDictionary *states=axs_cachekeeper_edit_configuration(path);
    if (!states) { [self message:@"原配置不可读，停止保存。"];[self axs_cachekeeper_reload];return; }
    NSMutableDictionary *state=axs_cachekeeper_app_state(states[self.bundle],axs_cachekeeper_app_enabled(states[self.bundle]));
    state[@"urlCache"]=@(toggle.on);states[self.bundle]=state;
    if (![states writeToFile:path atomically:YES]) [self message:@"网络选项保存失败。"];
    else axs_cachekeeper_notify_preferences();
    self.actionStatus=nil;
    [self axs_cachekeeper_reload];
}
- (void)axs_cachekeeper_mode_changed:(UISegmentedControl *)control {
    NSArray *modes=@[@"auto",@"prevent",@"clean"];
    if (control.selectedSegmentIndex<0 || (NSUInteger)control.selectedSegmentIndex>=modes.count) return;
    [self axs_cachekeeper_save_mode:modes[control.selectedSegmentIndex]];
}
- (void)axs_cachekeeper_webkit_changed:(UISwitch *)toggle {
    NSString *path=[self file:@"appEnabled.plist"];
    NSMutableDictionary *states=axs_cachekeeper_edit_configuration(path);
    if (!states) { [self message:@"原配置不可读，停止保存。"];[self axs_cachekeeper_reload];return; }
    NSMutableDictionary *state=axs_cachekeeper_app_state(states[self.bundle],axs_cachekeeper_app_enabled(states[self.bundle]));
    state[@"webKitDiskCache"]=@(toggle.on);states[self.bundle]=state;
    if (![states writeToFile:path atomically:YES]) [self message:@"网页缓存选项保存失败。"];
    else axs_cachekeeper_notify_preferences();
    self.actionStatus=nil;[self axs_cachekeeper_reload];
}
- (void)axs_cachekeeper_discovery_changed:(UISwitch *)toggle {
    NSString *path=[self file:@"appEnabled.plist"];
    NSMutableDictionary *states=axs_cachekeeper_edit_configuration(path);
    if (!states) { [self message:@"原配置不可读，停止保存。"];[self axs_cachekeeper_reload];return; }
    NSMutableDictionary *state=axs_cachekeeper_app_state(states[self.bundle],axs_cachekeeper_app_enabled(states[self.bundle]));
    state[@"autoDiscover"]=@(toggle.on);states[self.bundle]=state;
    if (![states writeToFile:path atomically:YES]) [self message:@"自动发现设置保存失败。"];
    else axs_cachekeeper_notify_preferences();
    self.actionStatus=nil;[self axs_cachekeeper_reload];
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (path.section==0) return;
    NSDictionary *row=[self axs_cachekeeper_row_at:path];
    if (row && [self axs_cachekeeper_note_for_row:row]) return;
    if (row) { [self axs_cachekeeper_inspect:row[@"path"] snapshot:self.axs_cachekeeper_scanSnapshot generation:self.axs_cachekeeper_visibleGeneration];return; }
    if (path.section==2 && path.row==0) { self.showUnknownData=!self.showUnknownData;[self axs_cachekeeper_reload]; }
    if (path.section==3 && path.row==0) {
        self.showOtherData=!self.showOtherData;
        [self axs_cachekeeper_reload];
    }
}
@end
