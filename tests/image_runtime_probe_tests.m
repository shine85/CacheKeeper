// Reuse established host ABI fixtures; exercise the real engine, coordinator and Runtime.
#define AXS_CACHEKEEPER_RUNTIME_PROBE 1
#define main axs_cachekeeper_probe_existing_fixture_main
#import "image_runtime_source_tests.m"
#undef main
#import <UIKit/UIKit.h>
#import "AxsCacheKeeperInstallation.h"
#import "AxsCacheKeeperCapacityStatus.h"
#include <CommonCrypto/CommonDigest.h>
#include <notify.h>
static NSString *probeHome,*probeFolder,*probeIdentity=@"probe-installation";
static NSString *probeBundle=@"cachekeeper.owned.runtime.fixture";
static UIApplicationState probeState=UIApplicationStateActive;
static NSUInteger probeBegins,probeEnds;
static atomic_uint probeIdentityCalls;
NSString *axs_cachekeeper_image_runtime_fixture_folder(void) {return probeFolder;}
static NSString *probeHomeDirectory(void) {return probeHome;}
@interface AxsCacheKeeperProbeBundle : NSObject
+ (instancetype)mainBundle;
@property(nonatomic,readonly) NSString *bundleIdentifier;
@property(nonatomic,readonly) NSURL *bundleURL;
- (id)objectForInfoDictionaryKey:(NSString *)key;
@end
@implementation AxsCacheKeeperProbeBundle
+ (instancetype)mainBundle {static id instance;static dispatch_once_t once;dispatch_once(&once,^{instance=[self new];});return instance;}
- (NSString *)bundleIdentifier {return probeBundle;}
- (NSURL *)bundleURL {return [NSURL fileURLWithPath:probeHome];}
- (id)objectForInfoDictionaryKey:(NSString *)key {(void)key;return @"1";}
@end
NSDictionary *axs_cachekeeper_installation_snapshot_with_context(NSURL *url,NSString *bundle,NSString *version,AxsCacheKeeperInstallationContext kind,NSError **error) {
    (void)url;(void)bundle;(void)version;(void)kind;(void)error;
    axs_cachekeeper_runtime_require(!NSThread.isMainThread,"probe identity collection is off main");atomic_fetch_add(&probeIdentityCalls,1);
    return @{@"installationState":@"verified",@"fingerprint":probeIdentity};
}
BOOL axs_cachekeeper_validate_installation_snapshot_with_context(NSDictionary *value,NSURL *url,NSString *version,AxsCacheKeeperInstallationContext kind,NSError **error) {
    (void)url;(void)version;(void)kind;(void)error;
    axs_cachekeeper_runtime_require(!NSThread.isMainThread,"probe identity validation is off main");atomic_fetch_add(&probeIdentityCalls,1);
    return [value[@"fingerprint"] isEqual:probeIdentity];
}
NSDictionary *axs_cachekeeper_installation_image_observation(NSDictionary *value,NSURL *url,NSString *version) {(void)value;(void)url;(void)version;return @{@"state":@"unreadable"};}
#define NSBundle AxsCacheKeeperProbeBundle
#define NSHomeDirectory probeHomeDirectory
#ifdef AXS_CACHEKEEPER_PROBE_RUNTIME_INCLUDE
#import AXS_CACHEKEEPER_PROBE_RUNTIME_INCLUDE
#else
#import "AxsCacheKeeperImageCacheRuntime.m"
#endif
#undef NSHomeDirectory
#undef NSBundle
const UIBackgroundTaskIdentifier UIBackgroundTaskInvalid=NSUIntegerMax;
NSString * const UIApplicationDidBecomeActiveNotification=@"probe.active";
NSString * const UIApplicationDidEnterBackgroundNotification=@"probe.background";
@implementation UIApplication
+ (instancetype)sharedApplication {static id instance;static dispatch_once_t once;dispatch_once(&once,^{instance=[self new];});return instance;}
- (UIApplicationState)applicationState {return probeState;}
- (NSTimeInterval)backgroundTimeRemaining {return 30;}
- (UIBackgroundTaskIdentifier)beginBackgroundTaskWithName:(NSString *)name expirationHandler:(void (^)(void))expiration {(void)name;(void)expiration;return probeBegins++;}
- (void)endBackgroundTask:(UIBackgroundTaskIdentifier)task {axs_cachekeeper_runtime_require(NSThread.isMainThread && task<probeBegins,"probe exact UIKit task ends on main");probeEnds++;}
@end
static void probePump(NSTimeInterval seconds) {
    NSTimeInterval end=NSProcessInfo.processInfo.systemUptime+seconds;
    while(NSProcessInfo.processInfo.systemUptime<end) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
}
static void probeAwait(BOOL (^condition)(void),const char *message) {
    NSTimeInterval end=NSProcessInfo.processInfo.systemUptime+8;
    while(!condition() && NSProcessInfo.processInfo.systemUptime<end) probePump(.01);
    axs_cachekeeper_runtime_require(condition(),message);
}
static void probeWrite(BOOL enabled,NSArray *selected) {
    NSString *bundle=probeBundle;
    axs_cachekeeper_runtime_require([@{bundle:@{@"enabled":@(enabled),@"mode":@"auto",@"autoDiscover":@NO}} writeToFile:[probeFolder stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES] &&
        [@{bundle:selected} writeToFile:[probeFolder stringByAppendingPathComponent:@"directories.plist"] atomically:YES],"probe real policy plists written");
}
static void probeConfigure(BOOL access) {
#if AXS_CACHEKEEPER_OLD_IMAGE_RUNTIME
    axs_cachekeeper_configure_image_cache(YES,access);
#else
    NSError *error=nil;
    NSDictionary *states=axs_cachekeeper_read_input([probeFolder stringByAppendingPathComponent:@"appEnabled.plist"],&error);
    axs_cachekeeper_update_image_cache(YES,access,access && !error ? states[probeBundle] : nil);
#endif
}
static void probeMode(BOOL enabled,NSString *mode) {
    NSDictionary *state=@{@"enabled":@(enabled),@"mode":mode,@"autoDiscover":@NO};
    axs_cachekeeper_runtime_require([@{probeBundle:state} writeToFile:[probeFolder stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES],"write current APP mode");
    probeConfigure(YES);
}
static NSUInteger probeConfigurationEvents(void) {
    NSUInteger count=0;for(NSDictionary *process in axs_cachekeeper_image_engine.receipt[@"operationHistory"][@"processes"])
        for(NSDictionary *event in process[@"events"]) if([event[@"trigger"] isEqual:@"configuration"]) count++;
    return count;
}
static void probeBackground(void) {probeState=UIApplicationStateBackground;[NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];}
static void probeForeground(void) {probeState=UIApplicationStateActive;[NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];}
// 只暂停目标实例的第一次 getter。刷新、真实 writer 及随后关闭共用同一磁盘对象。
static void probeBindingEpochRace(AxsCacheKeeperImageCache *engine,SDImageCache *first,BOOL holdWriter) {
    __attribute__((objc_precise_lifetime)) SDImageCache *second=[[SDImageCache alloc] initWithNamespace:@"epoch-race-second" diskCacheDirectory:[probeHome stringByAppendingPathComponent:@"Library/Caches"] config:[SDImageCacheConfig new]];
    probeMode(YES,@"prevent");dispatch_sync(engine.work,^{});
    axs_cachekeeper_runtime_require([engine.receipt[@"eligible"] isEqual:@2] && [engine.receipt[@"restricted"] isEqual:@2],"both owners start restricted");
    SDDiskCache *disk=first.diskCache;
    NSString *key=@"continuous-write",*path=[first.diskCachePath stringByAppendingPathComponent:key];
    NSData *data=[@"continuous restriction" dataUsingEncoding:NSUTF8StringEncoding];
    axs_cachekeeper_runtime_lazy_root=YES;
    dispatch_semaphore_t entered=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0),done=dispatch_semaphore_create(0);
    __block BOOL held=NO;
    axs_cachekeeper_runtime_disk_getter_probe=^(id owner) {
        if (owner!=(holdWriter ? first : second)) return;
        @synchronized(entered) {if (held) return;held=YES;}
        dispatch_semaphore_signal(entered);
        axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"held getter released");
    };
    if (holdWriter) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
        [disk setData:data forKey:key];dispatch_semaphore_signal(done);
    });
    else probeMode(YES,@"auto");
    axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC)),"target identity check paused");
    if (holdWriter) {
        probeMode(YES,@"auto");dispatch_sync(engine.work,^{});
        NSDictionary *current=[engine.receipt[@"writeObservation"][@"epochs"] lastObject];
        axs_cachekeeper_runtime_require([current[@"mode"] isEqual:@"auto"] && [engine.receipt[@"restricted"] isEqual:@2],"new restriction commits during identity check");
    } else [disk setData:data forKey:key];
    dispatch_semaphore_signal(release);
    if (holdWriter) axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC)),"writer finishes after new restriction");
    dispatch_sync(engine.work,^{[engine axs_cachekeeper_publish];});
    axs_cachekeeper_runtime_disk_getter_probe=nil;
    axs_cachekeeper_runtime_require(![NSFileManager.defaultManager fileExistsAtPath:path],holdWriter ? "in-flight write stays blocked across restricting epochs" : "first owner stays blocked while second owner is checked");
    NSDictionary *observation=engine.receipt[@"writeObservation"];
    NSDictionary *attempts=holdWriter ? observation[@"unattributed"] : nil;
    if (!holdWriter) for (NSDictionary *row in observation[@"epochs"]) if ([row[@"mode"] isEqual:@"prevent"]) attempts=row;
    axs_cachekeeper_runtime_require([attempts[@"data"][@"nonemptyBlocked"] isEqual:@1] && [[observation[@"epochs"] lastObject][@"data"][@"attempts"] isEqual:@0],"write never relabelled as a new epoch attempt");
    probeMode(NO,@"auto");dispatch_sync(engine.work,^{});
    [disk setData:data forKey:key];dispatch_sync(engine.work,^{[engine axs_cachekeeper_publish];});
    NSDictionary *record=engine.receipt,*disabled=[record[@"writeObservation"][@"epochs"] lastObject];
    NSDictionary *group=[record[@"ownerWriteEvidence"][@"epochs"] lastObject],*item=[group[@"owners"] firstObject];
    axs_cachekeeper_runtime_require([[NSData dataWithContentsOfFile:path] isEqual:data] && [record[@"state"] isEqual:@"disabled"] &&
        [record[@"restricted"] isEqual:@0] && [disabled[@"enabled"] isEqual:@NO] && [group[@"epoch"] isEqual:disabled[@"epoch"]] &&
        [item[@"owner"] isEqual:@1] && [item[@"dataForwarded"] isEqual:@1] && axs_cachekeeper_image_cache_raw_projection(record)!=nil,
        "same disk persists the first disabled write and attributes it to the disabled owner");
}
// 进设置关闭后回到原 APP。把首笔写入确定地放在前台通知和异步复核之间。
static void probeForegroundOff(AxsCacheKeeperImageCache *engine,SDImageCache *owner,BOOL pending) {
    dispatch_sync(engine.work,^{});
    NSData *payload=[@"first foreground payload" dataUsingEncoding:NSUTF8StringEncoding];
    axs_cachekeeper_runtime_lazy_root=YES;
    [owner.diskCache setData:payload forKey:@"limited"];
    if (!pending) {probeMode(NO,@"prevent");dispatch_sync(engine.work,^{});}
    dispatch_suspend(engine.work);
    @try {
        if (pending) probeMode(NO,@"prevent");
        probeForeground();
        [owner.diskCache setData:payload forKey:@"returned"];
    } @finally {dispatch_resume(engine.work);}
    dispatch_sync(engine.work,^{});
    NSDictionary *record=engine.receipt;
    NSArray *epochs=record[@"writeObservation"][@"epochs"],*groups=record[@"ownerWriteEvidence"][@"epochs"];
    NSNumber *before=nil,*after=nil;
    for (NSUInteger i=0;i<epochs.count;i++) {
        NSDictionary *row=epochs[i],*entry=[groups[i][@"owners"] firstObject];
        if ([row[@"enabled"] boolValue] && [entry[@"dataBlocked"] isEqual:@1]) before=entry[@"owner"];
        if (![row[@"enabled"] boolValue] && [entry[@"dataForwarded"] isEqual:@1]) after=entry[@"owner"];
    }
    axs_cachekeeper_runtime_require(![NSFileManager.defaultManager fileExistsAtPath:[owner.diskCachePath stringByAppendingPathComponent:@"limited"]] &&
        [[NSData dataWithContentsOfFile:[owner.diskCachePath stringByAppendingPathComponent:@"returned"]] isEqual:payload],"foreground returns the original disk after disable");
    axs_cachekeeper_runtime_require([before isEqual:after] && [record[@"writeObservation"][@"unattributed"][@"data"][@"nonemptyAllowed"] isEqual:@0] &&
        axs_cachekeeper_image_cache_raw_projection(record)!=nil,"foreground preserves the first disabled write on the original owner");
}
// 让后台持有已读完的旧快照，用户此时再送达通知，控制提交顺序而不依赖延时。
static void probeReadRace(AxsCacheKeeperImageCache *engine,SDImageCache *owner,const char *scenario) {
    BOOL staleBackground=!strcmp(scenario,"read-background");
    BOOL expiry=!strcmp(scenario,"read-expiry"),repeat=staleBackground || !strcmp(scenario,"read-repeat");
    BOOL disable=!strcmp(scenario,"read-off");
    dispatch_sync(engine.work,^{});
    if (expiry) {
        probeMode(YES,@"clean");dispatch_sync(engine.work,^{});
        axs_cachekeeper_runtime_require([engine.receipt[@"restricted"] isEqual:@0],"expiry starts unrestricted");
    } else if (repeat) {
        NSDictionary *old=@{@"enabled":@YES,@"mode":@"clean",@"autoDiscover":@NO};
        axs_cachekeeper_runtime_require([@{probeBundle:old} writeToFile:[probeFolder stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES],"stage old sample without a notice");
    }
    dispatch_semaphore_t read=dispatch_semaphore_create(0),resume=dispatch_semaphore_create(0);
    AxsCacheKeeperImageContextProvider original=engine.provider;
    __block BOOL held=NO;
    engine.provider=^NSDictionary *{
        NSDictionary *context=original();
        if (!held) {
            held=YES;dispatch_semaphore_signal(read);
            axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(resume,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"release already captured policy");
        }
        return context;
    };
    if (expiry) probeMode(YES,@"auto");
    else if (staleBackground) probeBackground();
    else dispatch_async(engine.work,^{[engine axs_cachekeeper_schedule_refresh:@"imageLoad"];});
    axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(read,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC)),"old provider read reached fence");
    NSUInteger before=engine.generation;
    if (expiry) [engine expireBackgroundTime];
    else {
        probeMode(!disable,repeat || disable ? @"auto" : @"clean");
        for (NSUInteger i=0;i<3;i++) probeConfigure(YES);
    }
    dispatch_semaphore_signal(resume);
    // 等旧读取退出，再等它因快照冲突而追加的复核完成。
    dispatch_sync(engine.work,^{});
    dispatch_sync(engine.work,^{});engine.provider=original;
    if (staleBackground) {
        NSDictionary *process=[engine.receipt[@"operationHistory"][@"processes"] lastObject];
        BOOL superseded=NO;
        for (NSDictionary *event in process[@"events"]) if ([event[@"trigger"] isEqual:@"background"])
            superseded=[event[@"refresh"] isEqual:@"obsolete"] && [event[@"state"] isEqual:@"finished"];
        axs_cachekeeper_runtime_require(superseded && [engine.receipt[@"queued"] isEqual:@0] && ![process[@"actions"] count],"obsolete background refresh cannot schedule old eligible owners");
        probeAwait(^BOOL {return probeBegins==1 && probeEnds==1;},"obsolete background closes its task once");
    }
    NSData *data=[@"after old policy" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *key=@"old-read",*path=[owner.diskCachePath stringByAppendingPathComponent:key];
    axs_cachekeeper_runtime_lazy_root=YES;
    [owner.diskCache setData:data forKey:key];
    if (expiry || repeat) {
        axs_cachekeeper_runtime_require(![NSFileManager.defaultManager fileExistsAtPath:path] && [engine.receipt[@"restricted"] isEqual:@1],
            expiry ? "cleanup expiration does not discard a validated write policy" : "duplicate notification supersedes a different in-flight sample");
    } else {
        axs_cachekeeper_runtime_require([[NSData dataWithContentsOfFile:path] isEqual:data] && [engine.receipt[@"restricted"] isEqual:@0],"stale read never restores the old write gate");
        axs_cachekeeper_runtime_require(engine.generation==before+(disable ? 1u : 0u),"repeated notices withdraw cleanup at most once");
    }
}
// 阻塞准备队列，让后台只读到最后一次关闭，验证中间状态不会被错误拼接。
static void probeInterruptedOff(AxsCacheKeeperImageCache *engine,SDImageCache *owner,const char *scenario) {
    BOOL lostAccess=!strcmp(scenario,"interrupted-off");
    BOOL reopened=!strcmp(scenario,"interrupted-reopen");
    probeMode(YES,@"prevent");
    dispatch_sync(engine.work,^{});
    NSData *data=[@"interrupted policy" dataUsingEncoding:NSUTF8StringEncoding];
    axs_cachekeeper_runtime_lazy_root=YES;
    [owner.diskCache setData:data forKey:@"blocked"];
    dispatch_sync(engine.work,^{[engine axs_cachekeeper_publish];});
    NSDictionary *previous=[engine.receipt[@"writeObservation"][@"epochs"] lastObject];
    axs_cachekeeper_runtime_require([previous[@"data"][@"nonemptyBlocked"] isEqual:@1],"previous installation has an actual blocked attempt");
    dispatch_suspend(engine.work);
    @try {
        if (lostAccess) probeConfigure(NO);
        else {
            if (reopened) probeMode(NO,@"prevent");
            probeMode(YES,reopened ? @"prevent" : @"clean");
            probeConfigure(YES);
        }
        probeMode(NO,@"auto");
        [owner.diskCache setData:data forKey:@"before-refresh"];
    } @finally {dispatch_resume(engine.work);}
    dispatch_sync(engine.work,^{});
    [owner.diskCache setData:data forKey:@"after-refresh"];
    dispatch_sync(engine.work,^{[engine axs_cachekeeper_publish];});
    NSDictionary *record=engine.receipt,*observation=record[@"writeObservation"],*off=[observation[@"epochs"] lastObject];
    NSDictionary *group=[record[@"ownerWriteEvidence"][@"epochs"] lastObject];
    axs_cachekeeper_runtime_require([[NSData dataWithContentsOfFile:[owner.diskCachePath stringByAppendingPathComponent:@"before-refresh"]] isEqual:data] &&
        [[NSData dataWithContentsOfFile:[owner.diskCachePath stringByAppendingPathComponent:@"after-refresh"]] isEqual:data],"policy interruption keeps original disk writes");
    axs_cachekeeper_runtime_require([off[@"enabled"] isEqual:@NO] && [off[@"installation"] unsignedIntegerValue]==[previous[@"installation"] unsignedIntegerValue]+1 &&
        [observation[@"unattributed"][@"data"][@"nonemptyAllowed"] isEqual:@1] && [off[@"data"][@"nonemptyAllowed"] isEqual:@1] &&
        [group[@"omitted"] boolValue] && ![group[@"owners"] count] && axs_cachekeeper_image_cache_raw_projection(record)!=nil,
        lostAccess ? "access interruption breaks continuity even when preparation only sees off" :
        "unadopted policy cannot bridge two recovery phases");
    probeMode(YES,@"prevent");dispatch_sync(engine.work,^{});
    [owner.diskCache setData:data forKey:@"revalidated"];
    axs_cachekeeper_runtime_require([engine.receipt[@"restricted"] isEqual:@1] &&
        ![NSFileManager.defaultManager fileExistsAtPath:[owner.diskCachePath stringByAppendingPathComponent:@"revalidated"]],
        "verified policy resumes restriction on original disk after interruption");
}
// 关闭后配置丢失不是第二次关闭。失读时仍转交真实写入，但不能给旧的关闭阶段补证。
static void probeUnknownAfterOff(AxsCacheKeeperImageCache *engine,SDImageCache *owner,const char *scenario) {
    probeMode(NO,@"auto");dispatch_sync(engine.work,^{});
    NSDictionary *before=engine.receipt[@"writeObservation"];
    axs_cachekeeper_runtime_require([[before[@"epochs"] lastObject][@"enabled"] isEqual:@NO],"known off epoch established");
    NSString *input=[probeFolder stringByAppendingPathComponent:@"appEnabled.plist"];
    BOOL denied=!strcmp(scenario,"unknown-access");
    BOOL corrupt=!strcmp(scenario,"unknown-corrupt");
    if (corrupt) {
        axs_cachekeeper_runtime_require([[@"invalid configuration" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:input atomically:YES],"write unreadable plist fixture");
    } else if (!denied) {
        NSDictionary *states=!strcmp(scenario,"unknown-entry") ? @{} : @{probeBundle:@{@"mode":@"clean"}};
        axs_cachekeeper_runtime_require([states writeToFile:input atomically:YES],"no explicit APP switch in plist");
    }
    axs_cachekeeper_runtime_lazy_root=YES;
    NSData *data=[@"unattributed nonempty payload" dataUsingEncoding:NSUTF8StringEncoding];
    dispatch_suspend(engine.work);
    @try {
        probeConfigure(!denied);probeConfigure(!denied);
        probeForeground();
        [owner.diskCache setData:data forKey:@"during-notice"];
    } @finally {dispatch_resume(engine.work);}
    dispatch_sync(axs_cachekeeper_image_policy_queue,^{});dispatch_sync(engine.work,^{});
    [owner.diskCache setData:data forKey:@"after-refresh"];
    dispatch_sync(engine.work,^{[engine axs_cachekeeper_publish];});
    NSDictionary *record=engine.receipt,*after=record[@"writeObservation"];
    for (NSString *key in @[@"during-notice",@"after-refresh"])
        axs_cachekeeper_runtime_require([[NSData dataWithContentsOfFile:[owner.diskCachePath stringByAppendingPathComponent:key]] isEqual:data],"unknown policy preserves original writes");
    axs_cachekeeper_runtime_require([before[@"epochs"] isEqual:after[@"epochs"]] &&
        [after[@"unattributed"][@"data"][@"nonemptyAllowed"] isEqual:@2] &&
        [record[@"restricted"] isEqual:@0] && [record[@"eligible"] isEqual:@0] && axs_cachekeeper_image_cache_raw_projection(record)!=nil,
        "missing policy never inherits disabled evidence");
    if (denied || corrupt)
        axs_cachekeeper_runtime_require([record[@"reason"] isEqual:@"configurationInvalid"] && !axs_cachekeeper_app_enabled(engine.context[@"appState"]) &&
            !axs_cachekeeper_has_app_switch(engine.context[@"appState"]),"failed read cannot become adopted off policy");
    probeMode(YES,@"prevent");dispatch_sync(engine.work,^{});
    [owner.diskCache setData:data forKey:@"rechecked"];
    axs_cachekeeper_runtime_require([engine.receipt[@"restricted"] isEqual:@1] && ![NSFileManager.defaultManager fileExistsAtPath:[owner.diskCachePath stringByAppendingPathComponent:@"rechecked"]],"known policy revalidates the same owner after an unknown interval");
}
static void probeImmediateRestore(AxsCacheKeeperImageCache *engine,SDImageCache *owner,BOOL clean,BOOL rapid) {
    dispatch_sync(engine.work,^{});
    NSData *payload=[@"nonempty image" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *key=@"0123456789abcdef0123456789abcdef";
    NSString *path=[owner.diskCachePath stringByAppendingPathComponent:key];
    axs_cachekeeper_runtime_lazy_root=YES;
    [owner.diskCache setData:payload forKey:key];
    axs_cachekeeper_runtime_require(![NSFileManager.defaultManager fileExistsAtPath:path],"nonempty image starts restricted on this disk");
    dispatch_semaphore_t entered=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
    dispatch_async(engine.work,^{
        @synchronized(axs_cachekeeper_image_context_lock) {
            dispatch_semaphore_signal(entered);
            axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"mode change never waits for report IO or preparation");
        }
    });
    axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC)),"hold image policy and engine queues");
    probeMode(clean,clean ? @"clean" : @"auto");
    [owner.diskCache setData:payload forKey:key];
    axs_cachekeeper_runtime_require([[NSData dataWithContentsOfFile:path] isEqual:payload],"same disk restores nonempty writes before policy IO resumes");
    unsigned writes=atomic_load(&axs_cachekeeper_runtime_writes);
    if (rapid) {
        probeMode(YES,@"auto");
        [owner.diskCache setData:payload forKey:@"pre-validation"];
        axs_cachekeeper_runtime_require(atomic_load(&axs_cachekeeper_runtime_writes)==writes+1,"re-enable cannot restrict before complete validation");
    }
    dispatch_semaphore_signal(release);
    dispatch_sync(axs_cachekeeper_image_policy_queue,^{});dispatch_sync(engine.work,^{});
    if (!clean) {
        BOOL matched=NO;
        NSDictionary *record=engine.receipt;
        for (NSDictionary *row in record[@"writeObservation"][@"epochs"]) {
            if ([row[@"enabled"] boolValue] || ![row[@"data"][@"nonemptyAllowed"] isEqual:@1]) continue;
            for (NSDictionary *group in record[@"ownerWriteEvidence"][@"epochs"]) {
                if (![group[@"epoch"] isEqual:row[@"epoch"]]) continue;
                NSDictionary *item=[group[@"owners"] firstObject];
                matched=[item[@"dataForwarded"] isEqual:@1] && [row[@"identityState"] isEqual:@"notRevalidated"];
            }
        }
        axs_cachekeeper_runtime_require(matched && axs_cachekeeper_image_cache_raw_projection(record)!=nil,"immediate disabled write retains exact owner and unverified installation status");
    }
    if (!rapid) {
        probeAwait(^BOOL {return [engine.receipt[@"state"] isEqual:clean ? @"ready" : @"disabled"];},"engine adopts the relaxed policy");
        probeMode(YES,@"auto");
    }
    probeAwait(^BOOL {return [engine.receipt[@"restricted"] unsignedIntegerValue]==1;},"re-enable rechecks owner even when policy probes coalesce");
    writes=atomic_load(&axs_cachekeeper_runtime_writes);
    [owner.diskCache setData:payload forKey:@"blocked-again"];
    axs_cachekeeper_runtime_require(atomic_load(&axs_cachekeeper_runtime_writes)==writes,"re-enabled original disk blocks the next write");
}
#if AXS_CACHEKEEPER_IMAGE_COMMIT_GUARD
static void probeCommitMode(AxsCacheKeeperImageCache *engine,SDImageCache *owner,const char *scenario) {
    BOOL clean=!strcmp(scenario,"commit-clean"),directory=!strcmp(scenario,"commit-directory"),unrelated=!strcmp(scenario,"commit-webkit");
    BOOL allowed=clean || unrelated;
    dispatch_sync(engine.work,^{});
    NSData *payload=[@"image at commit" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *stock=[owner.diskCachePath stringByAppendingPathComponent:@"0123456789abcdef0123456789abcdef"];
    axs_cachekeeper_runtime_require([payload writeToFile:stock atomically:YES],"seed removable stock before policy change");
    dispatch_semaphore_t entered=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
    AxsCacheKeeperImageBeforePluginCommitForTests=^{
        dispatch_semaphore_signal(entered);
        axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC)),"release image commit gate");
    };
    axs_cachekeeper_runtime_remove_fault=1;
    probeBackground();
    axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,4*NSEC_PER_SEC)),"sampled SDK root awaits final admission");
    NSUInteger generation=engine.generation;
    if (directory) {
        // 两份 plist 分开写入，主线程回调尚未到达时也不能清理已撤销目录。
        probeWrite(YES,@[]);
    } else if (unrelated) {
        NSDictionary *state=@{@"enabled":@YES,@"mode":@"auto",@"autoDiscover":@NO,@"webKitDiskCache":@YES};
        axs_cachekeeper_runtime_require([@{probeBundle:state} writeToFile:[probeFolder stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES],"update only WebKit policy");
        probeConfigure(YES);
    } else {
        probeMode(clean,clean ? @"clean" : @"auto");
        if (!clean) axs_cachekeeper_runtime_require(engine.generation!=generation,"disable withdraws cleanup before returning from the notification");
        probeConfigure(YES);
    }
    if (allowed) {
        dispatch_sync(axs_cachekeeper_image_policy_queue,^{});dispatch_sync(engine.work,^{});probePump(.15);
        axs_cachekeeper_runtime_require(engine.generation==generation && probeEnds==0,"write mode and WebKit changes preserve authorized SDK cleanup");
    }
    dispatch_semaphore_signal(release);
    dispatch_sync(owner.ioQueue,^{});dispatch_sync(engine.work,^{});
    AxsCacheKeeperImageBeforePluginCommitForTests=nil;
    axs_cachekeeper_runtime_require([engine.receipt[@"submitted"] unsignedIntegerValue]==(allowed ? 1u : 0u) && [engine.receipt[@"pending"] unsignedIntegerValue]==0,"only authorized cleanup enters SDK");
    if (allowed) axs_cachekeeper_runtime_require(![NSFileManager.defaultManager fileExistsAtPath:stock],"authorized cleanup removes actual stock");
    else axs_cachekeeper_runtime_require([[NSData dataWithContentsOfFile:stock] isEqual:payload],"disable preserves stock before submission");
    NSDictionary *process=[engine.receipt[@"operationHistory"][@"processes"] lastObject];
    NSDictionary *action=[process[@"actions"] lastObject];
    axs_cachekeeper_runtime_require([action[@"state"] isEqual:allowed ? @"apiCompleted" : @"skipped"],"original action retains its terminal result");
    BOOL closed=NO;
    for (NSDictionary *event in process[@"events"]) if ([event[@"eventID"] isEqual:action[@"eventID"]])
        closed=[event[@"trigger"] isEqual:@"background"] && [event[@"state"] isEqual:@"finished"];
    axs_cachekeeper_runtime_require(closed,"original background event closes with its own child");
    probeAwait(^BOOL {return probeBegins==1 && probeEnds==1;},"release original background time exactly once");
}
#endif
// 保持前台，不主动刷新引擎。只读 Runtime 实际落盘的回执。
static void probeWriterPublication(AxsCacheKeeperImageCache *engine,SDImageCache *owner) {
    NSString *path=[[probeFolder stringByAppendingPathComponent:@"Status"] stringByAppendingPathComponent:[probeBundle stringByAppendingString:@".imagecache.plist"]];
    NSData *payload=[@"writer" dataUsingEncoding:NSUTF8StringEncoding];
    axs_cachekeeper_runtime_lazy_root=YES;
    dispatch_sync(axs_cachekeeper_image_policy_queue,^{});dispatch_sync(engine.work,^{});
    void (^original)(NSDictionary *)=[engine.observer copy];
    dispatch_semaphore_t entered=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
    __block NSUInteger publications=0;
    engine.observer=^(NSDictionary *receipt) {
        NSDictionary *row=[receipt[@"writeObservation"][@"epochs"] lastObject];
        if ([row[@"data"][@"nonemptyBlocked"] unsignedIntegerValue] && ++publications==1) {
            axs_cachekeeper_runtime_require(!NSThread.isMainThread,"writer publication runs off main");
            dispatch_semaphore_signal(entered);
            axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"writer observer released");
        }
        original(receipt);
    };
    for (NSUInteger i=0;i<64;i++) [owner.diskCache setData:payload forKey:@"burst"];
    axs_cachekeeper_runtime_require(!dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,6*NSEC_PER_SEC)),"foreground writers publish without manual refresh");
    [owner.diskCache setData:payload forKey:@"during-save"];
    dispatch_semaphore_signal(release);
    probeAwait(^BOOL {
        NSDictionary *row=[[NSDictionary dictionaryWithContentsOfFile:path][@"writeObservation"][@"epochs"] lastObject];
        return [row[@"data"][@"nonemptyBlocked"] isEqual:@65];
    },"writer during observer IO reaches next saved receipt");
    dispatch_sync(engine.work,^{engine.observer=original;});
    axs_cachekeeper_runtime_require(publications==2 && !atomic_load(&axs_cachekeeper_runtime_writes),"burst and in-flight write produce two snapshots and no disk writes");
    probeMode(NO,@"auto");dispatch_sync(axs_cachekeeper_image_policy_queue,^{});dispatch_sync(engine.work,^{});
    [owner.diskCache setData:payload forKey:@"restored"];
    probeAwait(^BOOL {
        NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:path];
        NSDictionary *row=[saved[@"writeObservation"][@"epochs"] lastObject];
        return [row[@"enabled"] isEqual:@NO] && [row[@"data"][@"nonemptyAllowed"] isEqual:@1] && axs_cachekeeper_image_cache_raw_projection(saved)!=nil;
    },"same disk forwarded write persists in disabled receipt without lifecycle event");
    axs_cachekeeper_runtime_require([[NSData dataWithContentsOfFile:[owner.diskCachePath stringByAppendingPathComponent:@"restored"]] isEqual:payload],"same disk receives payload after disable");
}
static void probeReceiptIO(AxsCacheKeeperImageCache *engine,SDImageCache *owner) {
    dispatch_sync(engine.work,^{});
    axs_cachekeeper_runtime_require([engine.receipt[@"restricted"] unsignedIntegerValue]==1,"receipt IO case begins with an active write restriction");
    unsigned writes=atomic_load(&axs_cachekeeper_runtime_writes);
    [owner.diskCache setData:[@"blocked before foreground" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"receipt-io-blocked"];
    axs_cachekeeper_runtime_require(atomic_load(&axs_cachekeeper_runtime_writes)==writes,"actual nonempty SDK write is blocked before foreground revocation");
    void (^original)(NSDictionary *)=[engine.observer copy];
    dispatch_semaphore_t held=dispatch_semaphore_create(0),entered=dispatch_semaphore_create(0);
    dispatch_semaphore_t returned=dispatch_semaphore_create(0),released=dispatch_semaphore_create(0);
    __block BOOL returnedWhileHeld=NO;
    engine.observer=^(NSDictionary *receipt) {dispatch_semaphore_signal(entered);original(receipt);};
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        @synchronized(axs_cachekeeper_image_context_lock) {
            dispatch_semaphore_signal(held);
            returnedWhileHeld=dispatch_semaphore_wait(returned,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0;
        }
        dispatch_semaphore_signal(released);
    });
    axs_cachekeeper_runtime_require(dispatch_semaphore_wait(held,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"receipt IO context is held");
    dispatch_async(engine.work,^{[engine axs_cachekeeper_publish];});
    axs_cachekeeper_runtime_require(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"actual Runtime observer reaches held receipt IO");
    // The timeout belongs to the holder: a regressed main-thread call is released
    // and fails explicitly instead of hanging the test process indefinitely.
    probeForeground();
    NSDictionary *snapshot=engine.receipt;
    NSData *payload=[@"foreground write after synchronous revocation" dataUsingEncoding:NSUTF8StringEncoding];
    axs_cachekeeper_runtime_lazy_root=YES;
    [owner.diskCache setData:payload forKey:@"receipt-io-write"];
    dispatch_semaphore_signal(returned);
    axs_cachekeeper_runtime_require(dispatch_semaphore_wait(released,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"receipt IO holder finishes");
    axs_cachekeeper_runtime_require(returnedWhileHeld,"foreground and receipt access never wait for receipt IO");
    axs_cachekeeper_runtime_require(snapshot && [[NSData dataWithContentsOfFile:[owner.diskCachePath stringByAppendingPathComponent:@"receipt-io-write"]] isEqual:payload],"foreground revocation reaches original nonempty writer while report IO is held");
    dispatch_sync(engine.work,^{});
    engine.observer=original;
    NSString *path=[[probeFolder stringByAppendingPathComponent:@"Status"] stringByAppendingPathComponent:[probeBundle stringByAppendingString:@".imagecache.plist"]];
    axs_cachekeeper_runtime_require(axs_cachekeeper_image_cache_raw_projection([NSDictionary dictionaryWithContentsOfFile:path])!=nil,"real Runtime observer still persists valid receipt after IO resumes");
}
static void probeTerminalReceipt(AxsCacheKeeperImageCache *engine,SDImageCache *owner,BOOL disable) {
    dispatch_sync(engine.work,^{});probePump(.05);dispatch_sync(engine.work,^{});
    NSString *path=[[probeFolder stringByAppendingPathComponent:@"Status"] stringByAppendingPathComponent:[probeBundle stringByAppendingString:@".imagecache.plist"]];
    NSString *stock=[owner.diskCachePath stringByAppendingPathComponent:@"0123456789abcdef0123456789abcdef"];
    axs_cachekeeper_runtime_require([[@"actual cache stock" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:stock atomically:YES],"terminal publication fixture has actual SDK stock");
    dispatch_semaphore_t sdkHeld=dispatch_semaphore_create(0),sdkRelease=dispatch_semaphore_create(0);
    dispatch_semaphore_t terminalEntered=dispatch_semaphore_create(0),terminalRelease=dispatch_semaphore_create(0);
    dispatch_async(owner.ioQueue,^{
        dispatch_semaphore_signal(sdkHeld);
        axs_cachekeeper_runtime_require(dispatch_semaphore_wait(sdkRelease,dispatch_time(DISPATCH_TIME_NOW,8*NSEC_PER_SEC))==0,"terminal fixture SDK queue released");
    });
    axs_cachekeeper_runtime_require(dispatch_semaphore_wait(sdkHeld,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,"terminal fixture owns real SDK queue fence");
    void (^original)(NSDictionary *)=[engine.observer copy];__block BOOL terminalHeld=NO;
    engine.observer=^(NSDictionary *receipt) {
        if (!terminalHeld && [receipt[@"apiCompleted"] unsignedIntegerValue]==1 && ![receipt[@"pending"] unsignedIntegerValue]) {
            terminalHeld=YES;dispatch_semaphore_signal(terminalEntered);
            axs_cachekeeper_runtime_require(dispatch_semaphore_wait(terminalRelease,dispatch_time(DISPATCH_TIME_NOW,8*NSEC_PER_SEC))==0,"terminal observer persistence released");
        }
        original(receipt);
    };
    NSUInteger ended=probeEnds,begun=probeBegins;
    probeBackground();
    // Do not run main callbacks until completion is queued and the following
    // terminal snapshot is visible but its real Runtime observer is still held.
    dispatch_sync(engine.work,^{});
    NSDictionary *pending=[NSDictionary dictionaryWithContentsOfFile:path];
    axs_cachekeeper_runtime_require(probeBegins==begun+1 && probeEnds==ended && [pending[@"pending"] unsignedIntegerValue]==1,"pending SDK action is persisted before preparation completion is delivered");
    dispatch_semaphore_signal(sdkRelease);
    long terminalWait=dispatch_semaphore_wait(terminalEntered,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC));
    if (terminalWait) {
        NSDictionary *receipt=engine.receipt;
        fprintf(stderr,"TERMINAL_FIXTURE state=%s reason=%s pending=%lu completed=%lu clears=%u\n",
            [receipt[@"state"] UTF8String],[receipt[@"reason"] UTF8String],
            (unsigned long)[receipt[@"pending"] unsignedIntegerValue],
            (unsigned long)[receipt[@"apiCompleted"] unsignedIntegerValue],atomic_load(&axs_cachekeeper_runtime_clears));
    }
    axs_cachekeeper_runtime_require(terminalWait==0,"completed SDK action reaches terminal publication before disk write");
    axs_cachekeeper_runtime_require([NSFileManager.defaultManager fileExistsAtPath:stock] && atomic_load(&axs_cachekeeper_runtime_clears)==1,"established no-op SDK fixture completed with actual residual stock before terminal persistence");
    if (disable) probeMode(NO,@"auto");
    probePump(.1);
    axs_cachekeeper_runtime_require(probeEnds==ended,"background task survives older notices until terminal receipt publication finishes");
    axs_cachekeeper_runtime_require([[NSDictionary dictionaryWithContentsOfFile:path][@"pending"] unsignedIntegerValue]==1,"terminal receipt is still pending on disk while observer is held");
    dispatch_semaphore_signal(terminalRelease);
    probeAwait(^BOOL{return probeEnds==ended+1;},"terminal publication ends exactly the active background task");
    dispatch_sync(engine.work,^{});engine.observer=original;
    NSDictionary *saved=[NSDictionary dictionaryWithContentsOfFile:path];
    axs_cachekeeper_runtime_require([saved[@"apiCompleted"] unsignedIntegerValue]==1 && [saved[@"pending"] unsignedIntegerValue]==0 && axs_cachekeeper_image_cache_raw_projection(saved)!=nil,"terminal SDK result is actually persisted before task completion");
    probePump(.05);axs_cachekeeper_runtime_require(probeEnds==ended+1,"older and terminal notices never end the task twice");
}
static void probeReceiptOrder(AxsCacheKeeperImageCache *engine) {
    dispatch_sync(engine.work,^{});
    void (^original)(NSDictionary *)=[engine.observer copy];
    dispatch_semaphore_t first=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
    dispatch_semaphore_t attempting=dispatch_semaphore_create(0),second=dispatch_semaphore_create(0);
    dispatch_group_t publishers=dispatch_group_create();
    NSMutableArray<NSDate *> *finished=[NSMutableArray new];
    __block NSUInteger ordinal=0;
    engine.observer=^(NSDictionary *receipt) {
        NSUInteger current;@synchronized(finished) {current=++ordinal;}
        if (current==1) {
            dispatch_semaphore_signal(first);
            axs_cachekeeper_runtime_require(dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"first receipt publisher released");
        } else dispatch_semaphore_signal(second);
        original(receipt);
        @synchronized(finished) {[finished addObject:receipt[@"updated"]];}
    };
    dispatch_group_async(publishers,dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{[engine axs_cachekeeper_publish];});
    axs_cachekeeper_runtime_require(dispatch_semaphore_wait(first,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"first receipt observer entered");
    dispatch_group_async(publishers,dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{dispatch_semaphore_signal(attempting);[engine axs_cachekeeper_publish];});
    axs_cachekeeper_runtime_require(dispatch_semaphore_wait(attempting,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"second receipt publisher starts concurrently");
    BOOL overtook=dispatch_semaphore_wait(second,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0;
    dispatch_semaphore_signal(release);
    axs_cachekeeper_runtime_require(dispatch_group_wait(publishers,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"both receipt publishers finish");
    engine.observer=original;
    NSString *path=[[probeFolder stringByAppendingPathComponent:@"Status"] stringByAppendingPathComponent:[probeBundle stringByAppendingString:@".imagecache.plist"]];
    NSDate *saved=[NSDictionary dictionaryWithContentsOfFile:path][@"updated"];
    axs_cachekeeper_runtime_require(!overtook && finished.count==2 && [finished[0] compare:finished[1]]!=NSOrderedDescending && [saved isEqual:finished.lastObject],"receipt callbacks stay ordered and newest snapshot remains on disk");
}
int main(int argc,const char *argv[]) {@autoreleasepool {
    axs_cachekeeper_runtime_require(argc==3,"probe scenario and temporary home supplied");probeHome=[NSString stringWithUTF8String:argv[2]];probeFolder=[probeHome stringByAppendingPathComponent:@"shared"];
    if (!strcmp(argv[1],"legacy-request")) probeBundle=@"com.baidu.netdisk";
    axs_cachekeeper_runtime_require([NSFileManager.defaultManager createDirectoryAtPath:[probeFolder stringByAppendingPathComponent:@"Status"] withIntermediateDirectories:YES attributes:nil error:nil],"probe configuration directory created");
    for(uint32_t i=0;i<_dyld_image_count();i++) if(_dyld_get_image_header(i)->filetype==MH_EXECUTE) axs_cachekeeper_runtime_main_header=_dyld_get_image_header(i);
    axs_cachekeeper_runtime_fingerprinted=YES;axs_cachekeeper_runtime_helper_original=method_getImplementation(class_getClassMethod(AxsCacheKeeperRuntimeSourceHelper.class,@selector(axs_cachekeeper_sample)));
    if (!strcmp(argv[1],"initial-background")) probeState=UIApplicationStateBackground;
    probeWrite(YES,@[@"Library/Caches"]);probeConfigure(YES);
    if (strcmp(argv[1],"initial-background")) probePump(.25);
    AxsCacheKeeperImageCache *engine=axs_cachekeeper_image_engine;
    __attribute__((objc_precise_lifetime)) SDImageCache *owner=[[SDImageCache alloc] initWithNamespace:@"probe" diskCacheDirectory:[probeHome stringByAppendingPathComponent:@"Library/Caches"] config:[SDImageCacheConfig new]];
    probeAwait(^BOOL {return [engine.receipt[@"eligible"] unsignedIntegerValue]==1;},"probe actual host owner is admitted");
    if (!strcmp(argv[1],"initial-background")) {
        probeAwait(^BOOL{return [engine.receipt[@"apiCompleted"] unsignedIntegerValue]>0;},"initial background state triggers ordinary cleanup without another notification");
        NSUInteger begins=probeBegins;
        probeBackground();probePump(.15);
        axs_cachekeeper_runtime_require(probeBegins==begins,"duplicate initial background never submits another batch");
        probeForeground();probePump(.15);
        axs_cachekeeper_runtime_require(engine.foreground && probeEnds==probeBegins,"foreground closes initial background lifecycle");
        printf("PASS: image-runtime-probe initial-background\n");return 0;
    }
    if (!strcmp(argv[1],"binding-epoch-race") || !strcmp(argv[1],"writer-epoch-race")) {
        probeBindingEpochRace(engine,owner,!strcmp(argv[1],"writer-epoch-race"));
        printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
    }
    if (!strcmp(argv[1],"foreground-off") || !strcmp(argv[1],"foreground-pending-off")) {
        probeForegroundOff(engine,owner,!strcmp(argv[1],"foreground-pending-off"));
        printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
    }
    if (!strncmp(argv[1],"read-",5)) {
        probeReadRace(engine,owner,argv[1]);
        printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
    }
    if (!strncmp(argv[1],"interrupted-",12)) {
        probeInterruptedOff(engine,owner,argv[1]);
        printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
    }
    if (!strncmp(argv[1],"unknown-",8)) {
        probeUnknownAfterOff(engine,owner,argv[1]);
        printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
    }
    if (!strncmp(argv[1],"restore-",8)) {
        if (strstr(argv[1],"repeat")) {
            probeMode(NO,@"auto");dispatch_sync(engine.work,^{});
            axs_cachekeeper_runtime_require([engine.receipt[@"state"] isEqual:@"disabled"],"first disable was adopted");
            probeWrite(YES,@[@"Library/Caches"]);
            [engine refreshWithCompletion:nil];dispatch_sync(engine.work,^{});
            axs_cachekeeper_runtime_require([engine.receipt[@"restricted"] unsignedIntegerValue]==1,"provider independently re-enabled writes restriction");
        }
        probeImmediateRestore(engine,owner,strstr(argv[1],"clean")!=NULL,strstr(argv[1],"rapid")!=NULL);
        printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
    }
#if AXS_CACHEKEEPER_IMAGE_COMMIT_GUARD
    if (!strncmp(argv[1],"commit-",7)) {
        probeCommitMode(engine,owner,argv[1]);
        printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
    }
#endif
    if (!strcmp(argv[1],"writer-publication") || !strcmp(argv[1],"receipt-io") || !strcmp(argv[1],"receipt-order") || !strncmp(argv[1],"receipt-terminal",16)) {
        if (!strcmp(argv[1],"writer-publication")) probeWriterPublication(engine,owner);
        else if (!strcmp(argv[1],"receipt-io")) probeReceiptIO(engine,owner);
        else if (!strncmp(argv[1],"receipt-terminal",16)) probeTerminalReceipt(engine,owner,!strcmp(argv[1],"receipt-terminal-off"));
        else probeReceiptOrder(engine);
        printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
    }
    if (!strcmp(argv[1],"legacy-request")) {
        NSString *statesPath=[probeFolder stringByAppendingPathComponent:@"appEnabled.plist"];
        NSData *before=[NSData dataWithContentsOfFile:statesPath];
        NSDictionary *base=@{@"bundle":probeBundle,@"state":@{@"enabled":@YES,@"mode":@"auto",@"autoDiscover":@NO},@"selected":@[@"Library/Caches"]};
        NSData *json=[NSJSONSerialization dataWithJSONObject:base options:NSJSONWritingSortedKeys error:NULL];
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(json.bytes,(CC_LONG)json.length,digest);
        NSMutableString *sha=[NSMutableString new];for(NSUInteger i=0;i<sizeof(digest);i++)[sha appendFormat:@"%02x",digest[i]];
        NSTimeInterval now=NSDate.date.timeIntervalSince1970;
        NSDictionary *request=@{@"schemaVersion":@1,@"sessionID":@"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",@"requestID":@"33333333333333333333333333333333",
            @"bundle":probeBundle,@"phase":@"disabled",@"step":@3,@"issuedAt":@(now),@"expiresAt":@(now+60),
            @"baselineSHA256":sha,@"processFirstObserved":axs_cachekeeper_runtime_info()[@"firstObserved"]};
        axs_cachekeeper_runtime_require(axs_cachekeeper_capacity_atomic_write(request,probeFolder,@"imageCollectionRequest.plist",4096,NULL),"legacy request fixture saved");
        probeConfigure(YES);probePump(.5);dispatch_sync(engine.work,^{});
        axs_cachekeeper_runtime_require([engine.receipt[@"restricted"] unsignedIntegerValue]==1 && !engine.receipt[@"imageCollection"],"legacy collection request never overrides ordinary user policy");
        unsigned writes=atomic_load(&axs_cachekeeper_runtime_writes);
        [owner.diskCache setData:[@"nonempty" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"legacy-blocked"];
        axs_cachekeeper_runtime_require(atomic_load(&axs_cachekeeper_runtime_writes)==writes,"ordinary user restriction still blocks actual SDK write");
        axs_cachekeeper_runtime_require([[NSData dataWithContentsOfFile:statesPath] isEqual:before],"discarded collection never changes original configuration bytes");
        probeWrite(NO,@[]);probeConfigure(YES);
        probeAwait(^BOOL{return [engine.receipt[@"state"] isEqual:@"disabled"];},"ordinary disable restores original behavior");
        [owner.diskCache setData:[@"nonempty" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"legacy-allowed"];
        axs_cachekeeper_runtime_require(atomic_load(&axs_cachekeeper_runtime_writes)==writes+1,"ordinary disable permits actual SDK write despite old request");
        printf("PASS: image-runtime-probe legacy-request\n");return 0;
    }
    dispatch_semaphore_t entered=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
    dispatch_async(owner.ioQueue,^{dispatch_semaphore_signal(entered);axs_cachekeeper_runtime_require(dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,8*NSEC_PER_SEC))==0,"probe SDK queue released in budget");});
    axs_cachekeeper_runtime_require(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,"probe actual host SDK queue held");
    if(!strcmp(argv[1],"delayed")) {
        // Sample a changed selection off main, queue its main notice, then begin
        // background before letting that notice run. Its policy is already current.
        probeWrite(YES,@[@"Library/Caches/probe"]);probeConfigure(YES);
        dispatch_sync(axs_cachekeeper_image_policy_queue,^{});
    }
    if(!strcmp(argv[1],"late-provider")) {
        dispatch_semaphore_t workerEntered=dispatch_semaphore_create(0),workerRelease=dispatch_semaphore_create(0);
        dispatch_async(engine.work,^{dispatch_semaphore_signal(workerEntered);axs_cachekeeper_runtime_require(dispatch_semaphore_wait(workerRelease,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"background preparation fence released");});
        axs_cachekeeper_runtime_require(dispatch_semaphore_wait(workerEntered,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,"old worker held before background trigger");
        probeBackground();probeWrite(YES,@[@"Library/Caches/probe"]);probeConfigure(YES);
        dispatch_sync(axs_cachekeeper_image_policy_queue,^{});dispatch_semaphore_signal(workerRelease);
    } else {probeBackground();}
    probeAwait(^BOOL {return [engine.receipt[@"pending"] unsignedIntegerValue]==1;},"probe real Runtime schedules in-flight action");
    NSUInteger generation=engine.generation,events=probeConfigurationEvents(),ended=probeEnds;
    if (!strcmp(argv[1],"same")) {
        NSTimeInterval now=NSDate.date.timeIntervalSince1970;
        NSDictionary *other=@{@"schemaVersion":@1,@"sessionID":@"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",@"requestID":@"11111111111111111111111111111111",
            @"bundle":@"com.baidu.netdisk",@"phase":@"prevent",@"step":@1,@"issuedAt":@(now),@"expiresAt":@(now+60),
            @"baselineSHA256":@"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",@"processFirstObserved":@1};
        axs_cachekeeper_runtime_require(axs_cachekeeper_capacity_atomic_write(other,probeFolder,@"imageCollectionRequest.plist",4096,NULL),"unrelated APP lease fixture written");
        notify_post("dev.local.cachekeeper.image.collection");probePump(.2);
        axs_cachekeeper_runtime_require(engine.generation==generation && probeConfigurationEvents()==events && probeEnds==ended,"other APP collection notification never cancels this APP work");
    }
    for(NSUInteger i=0;i<5;i++) probeConfigure(YES);probePump(.3);
    axs_cachekeeper_runtime_require(engine.generation==generation && probeConfigurationEvents()==events && probeEnds==ended,"identical Runtime probe preserves in-flight generation event and UIKit task");
    BOOL changed=!strcmp(argv[1],"changed"),accessChanged=!strcmp(argv[1],"access") || !strcmp(argv[1],"rapid"),installationChanged=!strcmp(argv[1],"installation");
    if(changed) {probeWrite(NO,@[]);probeConfigure(YES);}
    if(accessChanged) {
        dispatch_semaphore_t locked=dispatch_semaphore_create(0),unlock=dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{@synchronized(axs_cachekeeper_image_context_lock) {
            dispatch_semaphore_signal(locked);axs_cachekeeper_runtime_require(dispatch_semaphore_wait(unlock,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,"held provider IO released");
        }});
        axs_cachekeeper_runtime_require(dispatch_semaphore_wait(locked,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,"provider IO lock deliberately held");
        NSTimeInterval start=NSProcessInfo.processInfo.systemUptime;probeConfigure(NO);
        axs_cachekeeper_runtime_require(NSProcessInfo.processInfo.systemUptime-start<.2,"access revocation never waits for provider IO lock");
        dispatch_semaphore_signal(unlock);
    }
    if(installationChanged) {probeIdentity=@"probe-new-installation";probeConfigure(YES);}
    if(!strcmp(argv[1],"rapid")) {probeWrite(YES,@[]);probeConfigure(YES);}
    if(changed || accessChanged || installationChanged) probeAwait(^BOOL {return engine.generation>generation && probeEnds>ended;},"changed Runtime policy cancels pending action and platform time");
    dispatch_semaphore_signal(release);
    probeAwait(^BOOL {return [engine.receipt[@"pending"] unsignedIntegerValue]==0;},"probe actual queued action retires");
    axs_cachekeeper_runtime_require(atomic_load(&axs_cachekeeper_runtime_clears)==((changed || accessChanged || installationChanged) ? 0 : 1),"only unchanged Runtime policy enters host clear");
    if(changed) {unsigned calls=atomic_load(&probeIdentityCalls);for(NSUInteger i=0;i<3;i++) probeConfigure(YES);probePump(.15);axs_cachekeeper_runtime_require(atomic_load(&probeIdentityCalls)==calls,"disabled Runtime probes never request identity");}
    probeForeground();(void)owner;printf("PASS: image-runtime-probe %s\n",argv[1]);return 0;
}}
