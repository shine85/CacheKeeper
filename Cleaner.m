#import <UIKit/UIKit.h>
#import <libSandy.h>
#import "AxsCacheKeeperPolicy.h"
#import "AxsCacheKeeperNetworkCache.h"
#import "AxsCacheKeeperNetworkPolicyReceipt.h"
#import "AxsCacheKeeperWebKitCache.h"
#import "AxsCacheKeeperImageCacheRuntime.h"
#import "AxsCacheKeeperGurdRuntime.h"
#import "AxsCacheKeeperHostEvidence.h"
#import "AxsCacheKeeperRuntimeBuild.h"
#include <roothide.h>
#include <unistd.h>

static AxsCacheKeeperHostEvidenceServer *axs_cachekeeper_host_evidence;
static BOOL axs_cachekeeper_access;
static BOOL axs_cachekeeper_authorization_attempted;
static int axs_cachekeeper_sandy_status;
static BOOL axs_cachekeeper_container_eligible;
static AxsCacheKeeperNetworkPolicyPhase axs_cachekeeper_network_phase;
static NSString *axs_cachekeeper_previous_message;
static NSDictionary *axs_cachekeeper_pending_network_report;

static void axs_cachekeeper_publish_network_report(NSString *folder, NSString *bundle) {
    if (!axs_cachekeeper_pending_network_report) return;
    NSString *path=[[folder stringByAppendingPathComponent:@"Status"] stringByAppendingPathComponent:[bundle stringByAppendingString:@".network.plist"]];
    NSError *error=nil;
    if (axs_cachekeeper_access && [axs_cachekeeper_pending_network_report writeToURL:[NSURL fileURLWithPath:path] error:&error]) {
        axs_cachekeeper_previous_message=axs_cachekeeper_pending_network_report[@"message"];
        axs_cachekeeper_pending_network_report=nil;
    } else NSLog(@"[CacheKeeper] %@ 网络回执未保存：%@；下次刷新重试",bundle,error ?: @"共享目录访问未获准");
}

static void axs_cachekeeper_observe_host(void) {
    [axs_cachekeeper_host_evidence axs_cachekeeper_observeContainer:axs_cachekeeper_container_eligible authorizationAttempted:axs_cachekeeper_authorization_attempted authorizationCode:axs_cachekeeper_sandy_status sharedAccess:axs_cachekeeper_access];
}

static void axs_cachekeeper_refresh_network(void) {
    if (!axs_cachekeeper_container_eligible) return;
    NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
    NSString *folder = jbroot(@"/var/mobile/Library/CacheKeeper");
    NSString *statePath = [folder stringByAppendingPathComponent:@"appEnabled.plist"];
    NSError *readError=nil;
    NSDictionary *states = axs_cachekeeper_read_input(statePath,&readError);
    BOOL readable = axs_cachekeeper_access && states!=nil;
    BOOL webKitAuthorized=readable && !readError && axs_cachekeeper_state_valid(states[bundle]) &&
        axs_cachekeeper_app_enabled(states[bundle]) && axs_cachekeeper_webkit_disk_cache_enabled(states[bundle]);
    axs_cachekeeper_configure_webkit(axs_cachekeeper_container_eligible,axs_cachekeeper_access,webKitAuthorized);
    axs_cachekeeper_configure_image_cache(axs_cachekeeper_container_eligible,axs_cachekeeper_access);
    axs_cachekeeper_configure_gurd_cache(axs_cachekeeper_container_eligible,axs_cachekeeper_access);
    BOOL valid=readable && !readError && states[bundle]!=nil && axs_cachekeeper_state_valid(states[bundle]);
    BOOL prevent=valid && axs_cachekeeper_should_prevent(states[bundle]);
    AxsCacheKeeperNetworkPolicyRequest request=AxsCacheKeeperNetworkRequestUnknown;
    if (prevent) request=AxsCacheKeeperNetworkRequestLimit;
    else if (valid) request=axs_cachekeeper_app_enabled(states[bundle]) ? AxsCacheKeeperNetworkRequestUnrestricted : AxsCacheKeeperNetworkRequestOff;
    AxsCacheKeeperNetworkPolicyPhase previous=axs_cachekeeper_network_phase;
    BOOL restoring=axs_cachekeeper_network_needs_restore(previous);
    if (request==AxsCacheKeeperNetworkRequestUnknown && !restoring) {
        axs_cachekeeper_network_phase=AxsCacheKeeperNetworkUnrestricted;
        axs_cachekeeper_publish_network_report(folder,bundle);return;
    }
    BOOL inactiveObservation=request==AxsCacheKeeperNetworkRequestOff && !restoring && previous!=AxsCacheKeeperNetworkRestoredOff;
    BOOL applied=inactiveObservation || axs_cachekeeper_configure_network_cache(prevent);
    AxsCacheKeeperNetworkPolicyPhase phase=axs_cachekeeper_network_phase_after(previous,request,applied);
    axs_cachekeeper_network_phase=phase;
    BOOL restored=phase==AxsCacheKeeperNetworkRestoredOff || phase==AxsCacheKeeperNetworkRestoredEnabled;
    NSString *message;
    if (inactiveObservation) message=@"此宿主进程当前未启用网络缓存限制";
    else if (prevent) message=applied ? @"已配置标准 NSURLCache 容量与存储入口限制，实际写盘效果未验证" : @"标准 NSURLCache 限制未全部应用，等待下次刷新";
    else if (!applied) message=valid ? @"容量恢复尚未成功，下次刷新时重试" : @"配置不可用，容量恢复尚未成功，下次刷新时重试";
    else if (!valid) message=@"配置不可用，本次已撤销限制请求，当前设置未确认";
    else if (restored) message=@"未限制标准 NSURLCache 存储入口，已恢复容量请求";
    else message=@"已读取配置，当前模式或选项未请求网络限制";
    if (phase==previous && [message isEqual:axs_cachekeeper_previous_message]) return;
    axs_cachekeeper_previous_message=nil;
    NSMutableDictionary *report=[@{@"pid":@(getpid()), @"updated":NSDate.date, @"prevent":@(prevent),@"applied":@(applied), @"message":message,@"runtimeInfo":axs_cachekeeper_runtime_info()} mutableCopy];
    if (inactiveObservation) report[@"policyObservation"]=@"disabledInProcess";
    if (restored) report[@"policyObservation"]=@"capacityRestoreReported";
    axs_cachekeeper_pending_network_report=report;
    axs_cachekeeper_publish_network_report(folder,bundle);
}
static void axs_cachekeeper_preferences_changed(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{ axs_cachekeeper_refresh_network(); axs_cachekeeper_observe_host(); });
}
__attribute__((constructor)) static void Start(void) {
    @autoreleasepool {
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        if (![NSBundle.mainBundle.bundlePath.pathExtension isEqual:@"app"] ||
            !axs_cachekeeper_bundle_id(bundle)) return;
        axs_cachekeeper_host_evidence=[[AxsCacheKeeperHostEvidenceServer alloc] initWithBundle:bundle folder:jbroot(@"/var/mobile/Library/CacheKeeper") runtimeInfo:axs_cachekeeper_runtime_info()];
        axs_cachekeeper_container_eligible=[NSHomeDirectory() containsString:@"/Containers/Data/Application/"];
        if (axs_cachekeeper_container_eligible) {
            axs_cachekeeper_authorization_attempted=YES;
            axs_cachekeeper_sandy_status=libSandy_applyProfile("CacheKeeperAccess");
            axs_cachekeeper_access=axs_cachekeeper_sandy_status==kLibSandySuccess;
            if (!axs_cachekeeper_access) NSLog(@"[CacheKeeper] 共享配置访问失败：%d",axs_cachekeeper_sandy_status);
        }
        axs_cachekeeper_observe_host();
        // 尽早设置共享缓存；尚未读取配置的其他 APP 保持原容量。
        axs_cachekeeper_refresh_network();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            axs_cachekeeper_preferences_changed, (__bridge CFStringRef)AxsCacheKeeperPreferencesChanged, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                axs_cachekeeper_observe_host();
                axs_cachekeeper_refresh_network();
            }];
        });
    }
}
