#import <Foundation/Foundation.h>
#import "../AxsCacheKeeperPolicy.h"
#import "../AxsCacheKeeperNetworkCache.h"
#import "../AxsCacheKeeperNetworkPolicyReceipt.h"
#import "AxsCacheKeeperPreferenceRefresh.h"

extern void axs_cachekeeper_run_network_mode_tests(NSString *fixture);
extern void axs_cachekeeper_run_network_store_forwarding_tests(NSString *fixture);
static void ckcheck(BOOL condition, const char *message) {
    if (!condition) {fprintf(stderr,"FAIL: cache mode behavior: %s\n",message);exit(1);}
}
static NSURLRequest *ckrequest(NSString *name) {
    return [NSURLRequest requestWithURL:[NSURL URLWithString:[@"https://cachekeeper-fixture.invalid/" stringByAppendingString:name]]];
}
static NSData *ckpayload(void) {
    NSMutableData *data=[NSMutableData dataWithLength:131072];
    for (NSUInteger i=0;i<data.length;i++) ((unsigned char *)data.mutableBytes)[i]=(unsigned char)((i*73+19)%251);
    return data;
}
static NSURLCache *ckcache(NSString *root,NSString *name,BOOL url) {
    NSString *path=[root stringByAppendingPathComponent:name];
    return url ? [[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:8388608 directoryURL:[NSURL fileURLWithPath:path isDirectory:YES]] :
        [[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:8388608 diskPath:path];
}
// The unhooked controls prove Foundation admits this 128 KiB payload in 8 MiB memory.
// A 1 MiB fixture rejected MemoryOnly entries before any production hook ran.
static NSURLCache *ckpreexisting_cache(NSString *root,NSString *name,BOOL url) {
    NSString *path=[root stringByAppendingPathComponent:name];
    return url ? [[NSURLCache alloc] initWithMemoryCapacity:8388608 diskCapacity:8388608 directoryURL:[NSURL fileURLWithPath:path isDirectory:YES]] :
        [[NSURLCache alloc] initWithMemoryCapacity:8388608 diskCapacity:8388608 diskPath:path];
}
static NSCachedURLResponse *ckresponse(NSString *name, NSURLCacheStoragePolicy policy) {
    NSURLRequest *request=ckrequest(name);
    NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
        headerFields:@{@"Cache-Control":@"public, max-age=3600",@"Content-Type":@"application/octet-stream"}];
    return [[NSCachedURLResponse alloc] initWithResponse:response data:ckpayload() userInfo:@{@"fixture":name} storagePolicy:policy];
}
static NSString *ckrequest_nil_store_outcome(NSURLCache *cache, NSURLRequest *request) {
    SEL selector=@selector(storeCachedResponse:forRequest:);
    IMP implementation=[cache methodForSelector:selector];
    void (*store)(id,SEL,NSCachedURLResponse *,NSURLRequest *)=(void (*)(id,SEL,NSCachedURLResponse *,NSURLRequest *))implementation;
    NSCachedURLResponse *response=nil;
    @try { store(cache,selector,response,request); }
    @catch (NSException *exception) { return exception.name ?: @"<unnamed exception>"; }
    return @"no exception";
}
static NSString *cktask_nil_store_outcome(NSURLCache *cache, NSURLSessionDataTask *task) {
    SEL selector=@selector(storeCachedResponse:forDataTask:);
    IMP implementation=[cache methodForSelector:selector];
    void (*store)(id,SEL,NSCachedURLResponse *,NSURLSessionDataTask *)=(void (*)(id,SEL,NSCachedURLResponse *,NSURLSessionDataTask *))implementation;
    NSCachedURLResponse *response=nil;
    @try { store(cache,selector,response,task); }
    @catch (NSException *exception) { return exception.name ?: @"<unnamed exception>"; }
    return @"no exception";
}
static void ckstore(NSURLCache *cache,NSString *name) {
    [cache storeCachedResponse:ckresponse(name,NSURLCacheStorageAllowed) forRequest:ckrequest(name)];
}
@interface AxsCacheKeeperTaskFixtureGate : NSObject
@property(nonatomic,strong) dispatch_semaphore_t started;
@property(nonatomic,strong) dispatch_semaphore_t resumeGate;
@property(nonatomic) BOOL stopped;
@end
@implementation AxsCacheKeeperTaskFixtureGate
@end
static NSMutableDictionary<NSString *,AxsCacheKeeperTaskFixtureGate *> *cktask_gates;
static NSLock *cktask_gates_lock;
@interface AxsCacheKeeperTaskFixtureProtocol : NSURLProtocol
@end
@implementation AxsCacheKeeperTaskFixtureProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    return [request.URL.host isEqualToString:@"cachekeeper-fixture.invalid"];
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSString *key=self.request.URL.absoluteString;
    [cktask_gates_lock lock];
    AxsCacheKeeperTaskFixtureGate *gate=cktask_gates[key];
    [cktask_gates_lock unlock];
    if (!gate) {
        [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadURL userInfo:nil]];
        return;
    }
    dispatch_semaphore_signal(gate.started);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        dispatch_semaphore_wait(gate.resumeGate,DISPATCH_TIME_FOREVER);
        @synchronized (gate) { if (gate.stopped) return; }
        NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
            headerFields:@{@"Cache-Control":@"no-store",@"Content-Type":@"application/octet-stream"}];
        [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        [self.client URLProtocol:self didLoadData:[NSData data]];
        [self.client URLProtocolDidFinishLoading:self];
    });
}
- (void)stopLoading {
    NSString *key=self.request.URL.absoluteString;
    [cktask_gates_lock lock];
    AxsCacheKeeperTaskFixtureGate *gate=cktask_gates[key];
    @synchronized (gate) { if (gate) gate.stopped=YES; }
    [cktask_gates_lock unlock];
    if (gate) dispatch_semaphore_signal(gate.resumeGate);
}
@end
static NSURLSessionDataTask *ckactive_data_task(NSURLCache *cache,NSString *name,NSURLSession **sessionOut) {
    static dispatch_once_t once;
    dispatch_once(&once,^{ cktask_gates=[NSMutableDictionary dictionary];cktask_gates_lock=[NSLock new]; });
    NSURLRequest *request=ckrequest(name);
    AxsCacheKeeperTaskFixtureGate *gate=[AxsCacheKeeperTaskFixtureGate new];
    gate.started=dispatch_semaphore_create(0);
    gate.resumeGate=dispatch_semaphore_create(0);
    [cktask_gates_lock lock];
    cktask_gates[request.URL.absoluteString]=gate;
    [cktask_gates_lock unlock];
    NSURLSessionConfiguration *configuration=[NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.URLCache=cache;
    configuration.protocolClasses=@[[AxsCacheKeeperTaskFixtureProtocol class]];
    NSURLSession *session=[NSURLSession sessionWithConfiguration:configuration];
    NSURLSessionDataTask *task=[session dataTaskWithRequest:request];
    [task resume];
    ckcheck(dispatch_semaphore_wait(gate.started,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,
        "fixture task reaches controlled URL protocol");
    ckcheck(task.currentRequest!=nil,"resumed fixture task has a current request");
    if (sessionOut) *sessionOut=session;
    return task;
}
@interface AxsCacheKeeperUnresponsiveCache : NSURLCache
@end
@implementation AxsCacheKeeperUnresponsiveCache
- (void)getCachedResponseForDataTask:(NSURLSessionDataTask *)task completionHandler:(void (^)(NSCachedURLResponse *))completionHandler {
    (void)task;(void)completionHandler;
}
@end
static NSCachedURLResponse *cktask_response(NSURLCache *cache,NSURLSessionDataTask *task) {
    dispatch_semaphore_t completed=dispatch_semaphore_create(0);
    __block NSCachedURLResponse *result=nil;
    [cache getCachedResponseForDataTask:task completionHandler:^(NSCachedURLResponse *response) {
        result=response;
        dispatch_semaphore_signal(completed);
    }];
    ckcheck(dispatch_semaphore_wait(completed,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,
        "Foundation task cache lookup completed before deadline");
    return result;
}
static void ckfinish_active_task(NSURLSessionDataTask *task) {
    NSString *key=task.originalRequest.URL.absoluteString;
    [cktask_gates_lock lock];
    AxsCacheKeeperTaskFixtureGate *gate=cktask_gates[key];
    @synchronized (gate) { if (gate) gate.stopped=YES; }
    [cktask_gates_lock unlock];
    if (gate) dispatch_semaphore_signal(gate.resumeGate);
    [task cancel];
    [cktask_gates_lock lock];
    [cktask_gates removeObjectForKey:key];
    [cktask_gates_lock unlock];
}
static NSURLSessionDataTask *ckstore_data_task(NSURLCache *cache,NSString *name,NSURLSession **sessionOut) {
    NSURLSessionDataTask *task=ckactive_data_task(cache,name,sessionOut);
    [cache storeCachedResponse:ckresponse(name,NSURLCacheStorageAllowed) forDataTask:task];
    return task;
}
static NSURLSessionDataTask *ckstore_data_task_with_policy(NSURLCache *cache,NSString *name,NSURLCacheStoragePolicy policy,NSURLSession **sessionOut) {
    NSURLSessionDataTask *task=ckactive_data_task(cache,name,sessionOut);
    [cache storeCachedResponse:ckresponse(name,policy) forDataTask:task];
    return task;
}
static BOOL ckwait(BOOL (^condition)(void)) {
    NSTimeInterval end=NSProcessInfo.processInfo.systemUptime+3;
    while (!condition() && NSProcessInfo.processInfo.systemUptime<end) [NSThread sleepForTimeInterval:0.02];
    return condition();
}
static void ckfoundation_memory_store_controls(NSString *root,BOOL url) {
    for (NSString *entry in @[@"request",@"task"]) {
        NSString *name=[@"memory-only-positive-" stringByAppendingString:entry];
        NSURLCache *cache=ckpreexisting_cache(root,name,url);
        NSCachedURLResponse *response=ckresponse(name,NSURLCacheStorageAllowedInMemoryOnly);
        NSURLSession *session=nil;NSURLSessionDataTask *task=nil;
        if ([entry isEqual:@"request"]) [cache storeCachedResponse:response forRequest:ckrequest(name)];
        else {
            task=ckactive_data_task(cache,name,&session);
            [cache storeCachedResponse:response forDataTask:task];
        }
        NSCachedURLResponse *saved=task ? cktask_response(cache,task) : [cache cachedResponseForRequest:ckrequest(name)];
        ckcheck([saved.data isEqual:ckpayload()],"unhooked Foundation accepts same payload with memory-only policy");
        fprintf(stderr,"FOUNDATION_POSITIVE initializer=%s entry=%s payload=%lu memory=%lu policy=%lu\n",url ? "url" : "path",
            entry.UTF8String,(unsigned long)saved.data.length,(unsigned long)cache.memoryCapacity,(unsigned long)saved.storagePolicy);
        if (task) ckfinish_active_task(task);
        [session invalidateAndCancel];
    }
}
// 每个场景使用独立进程。启动只读一次旧配置，随后只发送一次变更，不进入前台。
static NSString *ckstartupPath,*ckstartupName;
static NSURLCache *ckstartupCache;
static AxsCacheKeeperPreferenceRefresh ckstartupSubscription;
static dispatch_semaphore_t ckfinishInitial;
static BOOL ckstartupLimit,ckstartupURL,ckstartupPending,ckstartupUpdated;
static void ckstartup_write(BOOL limited) {
    NSDictionary *state=@{@"dev.local.startup":@{@"enabled":@YES,@"mode":limited ? @"prevent" : @"clean",@"urlCache":@YES}};
    ckcheck([state writeToFile:ckstartupPath atomically:YES],"save startup configuration");
}
static BOOL ckstartup_read(void) {
    NSError *error=nil;
    NSDictionary *state=axs_cachekeeper_read_input(ckstartupPath,&error)[@"dev.local.startup"];
    ckcheck(state && !error,"read startup configuration");
    return axs_cachekeeper_should_prevent(state);
}
static void ckstartup_refresh(void) {
    // 首次读和正式通知串行。后台变体用主队列标记检出提前进入的回调。
    BOOL first=ckfinishInitial ? !NSThread.isMainThread : !ckstartupCache;
    if (!first) {
        ckcheck(NSThread.isMainThread && !ckstartupPending,"notification waits for initial refresh to finish");
        ckcheck(!ckstartupUpdated,"one change triggers one refresh");
        ckcheck(axs_cachekeeper_configure_network_cache(ckstartup_read()),"apply changed startup policy");
        ckstartupUpdated=YES;
        return;
    }
    BOOL limit=ckstartup_read();
    ckcheck(limit==ckstartupLimit,"first snapshot has initial policy");
    ckstartup_write(!limit);
    CFNotificationCenterRef center=CFNotificationCenterGetDarwinNotifyCenter();
    if (ckfinishInitial) {
        // 在初次读取之后确定性调用生产回调。排在它后面的标记才允许旧快照继续应用。
        dispatch_async(dispatch_get_main_queue(),^{
            axs_cachekeeper_preferences_changed(center,&ckstartupSubscription,(__bridge CFStringRef)ckstartupName,NULL,NULL);
            dispatch_async(dispatch_get_main_queue(),^{
                ckstartupPending=NO;
                dispatch_semaphore_signal(ckfinishInitial);
            });
        });
        ckcheck(!dispatch_semaphore_wait(ckfinishInitial,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"main queue processed startup change");
    } else CFNotificationCenterPostNotification(center,(__bridge CFStringRef)ckstartupName,NULL,NULL,YES);
    ckcheck(axs_cachekeeper_configure_network_cache(limit),"apply startup policy");
    ckstartupCache=ckcache(ckstartupPath.stringByDeletingLastPathComponent,@"startup",ckstartupURL);
    [NSURLCache setSharedURLCache:ckstartupCache];
    ckcheck(ckstartupCache.diskCapacity==(limit ? 0 : 8388608),"first snapshot applied to shared cache");
}
static BOOL ckstartup_saved(NSURLCache *cache,NSString *name) {
    return ckwait(^BOOL{return [[cache cachedResponseForRequest:ckrequest(name)].data isEqual:ckpayload()];});
}
static void ckstartup(NSString *root,BOOL url,BOOL initialLimit,BOOL background) {
    ckstartupPath=[root stringByAppendingPathComponent:@"appEnabled.plist"];
    ckstartupName=[@"dev.local.cachekeeper.fixture." stringByAppendingString:NSUUID.UUID.UUIDString];
    ckstartupLimit=initialLimit;ckstartupURL=url;
    ckstartup_write(initialLimit);
    void (^start)(void)=^{
        @autoreleasepool { axs_cachekeeper_start_preference_refresh(&ckstartupSubscription,ckstartupName,ckstartup_refresh); }
    };
    if (background) {
        ckstartupPending=YES;ckfinishInitial=dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),start);
    } else start();
    NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+8;
    while (!ckstartupUpdated && NSProcessInfo.processInfo.systemUptime<deadline)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    ckcheck(ckstartupUpdated,"one startup change reaches the same process without a foreground event");
    ckcheck(NSURLCache.sharedURLCache==ckstartupCache && ckstartupCache.diskCapacity==(initialLimit ? 8388608 : 0),
        "startup switch updates the same cache capacity");
    ckstore(ckstartupCache,@"startup-response");
    if (initialLimit) ckcheck(ckstartup_saved(ckstartupCache,@"startup-response"),"startup switch restores nonempty cache writes");
    [NSThread sleepForTimeInterval:1];
}
int main(int argc,const char **argv) {
    @autoreleasepool {
        ckcheck(argc==4,"expected action, fixture and initializer");
        NSString *action=[NSString stringWithUTF8String:argv[1]],*root=[NSString stringWithUTF8String:argv[2]];
        BOOL url=!strcmp(argv[3],"url");
        // No HTTP request is sent. These are synthetic cacheable responses in the
        // test process's own Foundation cache directories, not user containers.
        if ([action isEqual:@"startup-control"]) {
            NSURLCache *control=ckcache(root,@"startup",url);
            ckstore(control,@"startup-control");
            ckcheck(ckstartup_saved(control,@"startup-control"),"unrestricted startup control is readable");
            [NSThread sleepForTimeInterval:1];return 0;
        }
        if ([action isEqual:@"startup-control-verify"]) {
            // 容量调整为零可能淘汰旧响应，须先在独立进程核对同目录可持久化。
            ckcheck(ckstartup_saved(ckcache(root,@"startup",url),@"startup-control"),"same startup directory persists positive control");
            return 0;
        }
        if ([action isEqual:@"startup-disable"] || [action isEqual:@"startup-enable"] || [action isEqual:@"startup-background"]) {
            ckstartup(root,url,![action isEqual:@"startup-enable"],[action isEqual:@"startup-background"]);return 0;
        }
        if ([action isEqual:@"startup-disable-verify"] || [action isEqual:@"startup-enable-verify"] || [action isEqual:@"startup-background-verify"]) {
            NSURLCache *cache=ckcache(root,@"startup",url);
            BOOL restricted=[action isEqual:@"startup-enable-verify"];
            ckcheck(restricted ? [cache cachedResponseForRequest:ckrequest(@"startup-response")]==nil : ckstartup_saved(cache,@"startup-response"),
                "startup change controls persistence after process exit");
            puts("PASS: one startup notification controls real Foundation writes across processes");return 0;
        }
        if ([action isEqual:@"task-read-timeout"]) {
            NSURLSession *session=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
            NSURLSessionDataTask *task=[session dataTaskWithRequest:ckrequest(@"timeout-control")];
            (void)cktask_response([AxsCacheKeeperUnresponsiveCache new],task);
            ckcheck(NO,"timeout fixture must not return a cache miss");
        } else if ([action isEqual:@"produce"]) {
            axs_cachekeeper_run_network_mode_tests(root);
            axs_cachekeeper_run_network_store_forwarding_tests(root);
            NSDictionary *clean=@{@"enabled":@YES,@"mode":@"clean",@"urlCache":@YES};
            NSDictionary *limited=@{@"enabled":@YES,@"mode":@"prevent",@"urlCache":@YES};
            NSDictionary *off=@{@"enabled":@NO,@"mode":@"prevent",@"urlCache":@YES};
            ckcheck(axs_cachekeeper_network_request(nil)==AxsCacheKeeperNetworkRequestUnknown &&
                axs_cachekeeper_network_request(@{@"mode":@"prevent"})==AxsCacheKeeperNetworkRequestUnknown &&
                axs_cachekeeper_network_request(@{@"enabled":@2})==AxsCacheKeeperNetworkRequestUnknown &&
                axs_cachekeeper_network_request(@NO)==AxsCacheKeeperNetworkRequestOff &&
                axs_cachekeeper_network_request(@YES)==AxsCacheKeeperNetworkRequestLimit &&
                axs_cachekeeper_network_request(clean)==AxsCacheKeeperNetworkRequestUnrestricted &&
                axs_cachekeeper_network_request(limited)==AxsCacheKeeperNetworkRequestLimit &&
                axs_cachekeeper_network_request(off)==AxsCacheKeeperNetworkRequestOff,
                "only an explicit valid switch can certify network disable");
            ckcheck(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(clean)),"configure clean");
            NSURLCache *control=ckcache(root,@"clean",url);ckstore(control,@"clean");
            ckcheck(ckwait(^BOOL{return [[control cachedResponseForRequest:ckrequest(@"clean")].data isEqual:ckpayload()];}),"clean mode real disk response is readable");
            ckcheck(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(limited)),"configure limited");
            NSURLCache *blocked=ckcache(root,@"limited",url);ckstore(blocked,@"limited");
            ckcheck([blocked cachedResponseForRequest:ckrequest(@"limited")]==nil,"limited disk-only response must not be retrievable");
            ckcheck(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(off)),"configure disabled");
            // Reuse the very same limited object: a fresh disabled object alone
            // cannot detect a lost pending restoration on existing instances.
            ckstore(blocked,@"restored");
            ckcheck(ckwait(^BOOL{return [[blocked cachedResponseForRequest:ckrequest(@"restored")].data isEqual:ckpayload()];}),"same limited cache resumes real disk IO after disable");
            ckcheck(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(off)),"repeat disabled");
            ckstore(blocked,@"late");
            ckcheck(ckwait(^BOOL{return [[blocked cachedResponseForRequest:ckrequest(@"late")].data isEqual:ckpayload()];}),"disabled refresh preserves later disk IO");
            // Foundation can defer persistence. Cross-process reads below, not
            // this delay or currentDiskUsage, are the durability oracle.
            [NSThread sleepForTimeInterval:1];
        } else if ([action isEqual:@"store-red-produce"]) {
            // Isolate the historical defect: an existing private NSURLCache is
            // created before the first prevent hook, then only its request store
            // is exercised. Keep this producer compatible with pre-hook source
            // so unrelated newer invariants cannot mask the disk-persistence RED.
            NSURLCache *requestCache=ckpreexisting_cache(root,@"preexisting-request",url);
            ckcheck(axs_cachekeeper_configure_network_cache(YES),"first enable after preexisting cache");
            [requestCache storeCachedResponse:ckresponse(@"preexisting-request-blocked",NSURLCacheStorageAllowed)
                forRequest:ckrequest(@"preexisting-request-blocked")];
            [NSThread sleepForTimeInterval:1];
        } else if ([action isEqual:@"store-red-control-produce"]) {
            // Positive control for the RED oracle: the same Foundation cache
            // layout must persist a normal Allowed response across processes.
            NSURLCache *requestCache=ckpreexisting_cache(root,@"preexisting-request-control",url);
            [requestCache storeCachedResponse:ckresponse(@"preexisting-request-control",NSURLCacheStorageAllowed)
                forRequest:ckrequest(@"preexisting-request-control")];
            [NSThread sleepForTimeInterval:1];
        } else if ([action isEqual:@"store-red-control-verify"]) {
            NSURLCache *requestCache=ckpreexisting_cache(root,@"preexisting-request-control",url);
            NSCachedURLResponse *saved=ckwait(^BOOL{return [requestCache cachedResponseForRequest:ckrequest(@"preexisting-request-control")]!=nil;}) ?
                [requestCache cachedResponseForRequest:ckrequest(@"preexisting-request-control")] : nil;
            ckcheck([saved.data isEqual:ckpayload()],"unrestricted positive control persists across processes");
            puts("PASS: unrestricted positive control persisted across processes");
            return 0;
        } else if ([action isEqual:@"store-red-verify"]) {
            NSURLCache *requestCache=ckpreexisting_cache(root,@"preexisting-request",url);
            ckcheck([requestCache cachedResponseForRequest:ckrequest(@"preexisting-request-blocked")] == nil,
                "request entry written during prevent was not persisted");
            puts("PASS: preexisting request entry was not persisted across processes");
            return 0;
        } else if ([action isEqual:@"store-produce"]) {
            ckfoundation_memory_store_controls(root,url);
            // These nonshared caches are born before the first enable installs
            // hooks. The storage wrapper, rather than the capacity ledger, must
            // enforce the later policy for both public entry points.
            NSURLCache *requestCache=ckpreexisting_cache(root,@"preexisting-request",url);
            NSURLCache *taskCache=ckpreexisting_cache(root,@"preexisting-task",url);
            NSURLRequest *nilRequest=ckrequest(@"nil-response");
            NSURLSession *nilSession=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
            NSURLSessionDataTask *nilTask=[nilSession dataTaskWithRequest:nilRequest];
            NSString *requestNilBefore=ckrequest_nil_store_outcome(requestCache,nilRequest);
            NSString *taskNilBefore=cktask_nil_store_outcome(taskCache,nilTask);
            ckcheck(axs_cachekeeper_configure_network_cache(YES),"first enable after nonshared caches already exist");
            ckcheck([ckrequest_nil_store_outcome(requestCache,nilRequest) isEqual:requestNilBefore],"request nil behavior matches unhooked Foundation");
            ckcheck([cktask_nil_store_outcome(taskCache,nilTask) isEqual:taskNilBefore],"task nil behavior matches unhooked Foundation");
            NSCachedURLResponse *requestEntry=ckresponse(@"preexisting-request-blocked",NSURLCacheStorageAllowed);
            [requestCache storeCachedResponse:requestEntry forRequest:ckrequest(@"preexisting-request-blocked")];
            NSURLSession *blockedSession=nil;
            NSURLSessionDataTask *blockedTask=ckstore_data_task(taskCache,@"preexisting-task-blocked",&blockedSession);
            NSCachedURLResponse *requestMemory=[requestCache cachedResponseForRequest:ckrequest(@"preexisting-request-blocked")];
            NSCachedURLResponse *taskMemory=cktask_response(taskCache,blockedTask);
            fprintf(stderr,"DIAGNOSTIC: restricted request response=%s dataLength=%lu; task response=%s dataLength=%lu\n",
                requestMemory ? "present" : "nil",(unsigned long)requestMemory.data.length,
                taskMemory ? "present" : "nil",(unsigned long)taskMemory.data.length);
            ckcheck([requestMemory.data isEqual:ckpayload()],"restricted request store keeps real response data in memory");
            ckcheck([taskMemory.data isEqual:ckpayload()],"restricted task store keeps real response data in memory");
            ckcheck([requestMemory.userInfo[@"fixture"] isEqual:@"preexisting-request-blocked"] &&
                [taskMemory.userInfo[@"fixture"] isEqual:@"preexisting-task-blocked"] && requestMemory.response && taskMemory.response,
                "restricted conversion preserves public response and userInfo");
            NSHTTPURLResponse *requestHTTP=(NSHTTPURLResponse *)requestMemory.response;
            NSHTTPURLResponse *taskHTTP=(NSHTTPURLResponse *)taskMemory.response;
            ckcheck(requestHTTP.statusCode==200 && taskHTTP.statusCode==200 &&
                [requestHTTP.allHeaderFields[@"Content-Type"] isEqual:@"application/octet-stream"] &&
                [taskHTTP.allHeaderFields[@"Cache-Control"] isEqual:@"public, max-age=3600"],
                "restricted conversion preserves response status and headers for request and task entries");
            ckfinish_active_task(blockedTask);
            [blockedSession invalidateAndCancel];
            [requestCache storeCachedResponse:ckresponse(@"strict-memory",NSURLCacheStorageAllowedInMemoryOnly) forRequest:ckrequest(@"strict-memory")];
            ckcheck([requestCache cachedResponseForRequest:ckrequest(@"strict-memory")].storagePolicy==NSURLCacheStorageAllowedInMemoryOnly,
                "already stricter memory-only policy is not upgraded");
            NSURLSession *strictSession=nil;
            NSURLSessionDataTask *strictTask=ckstore_data_task_with_policy(taskCache,@"strict-none",NSURLCacheStorageNotAllowed,&strictSession);
            ckcheck(cktask_response(taskCache,strictTask) == nil,
                "not-allowed response policy is never upgraded to memory or disk storage");
            ckfinish_active_task(strictTask);
            [strictSession invalidateAndCancel];
            ckcheck(axs_cachekeeper_configure_network_cache(NO),"disable after restricted stores");
            ckcheck([ckrequest_nil_store_outcome(requestCache,nilRequest) isEqual:requestNilBefore],"disabled request nil behavior matches unhooked Foundation");
            ckcheck([cktask_nil_store_outcome(taskCache,nilTask) isEqual:taskNilBefore],"disabled task nil behavior matches unhooked Foundation");
            [requestCache storeCachedResponse:ckresponse(@"preexisting-request-restored",NSURLCacheStorageAllowed) forRequest:ckrequest(@"preexisting-request-restored")];
            NSURLSession *restoredSession=nil;
            NSURLSessionDataTask *restoredTask=ckstore_data_task(taskCache,@"preexisting-task-restored",&restoredSession);
            ckcheck([cktask_response(taskCache,restoredTask).data isEqual:ckpayload()],"disabled task store keeps real response data readable");
            ckfinish_active_task(restoredTask);
            [restoredSession invalidateAndCancel];
            ckcheck(axs_cachekeeper_configure_network_cache(YES),"re-enable after restored writes");
            NSCachedURLResponse *toggledRequest=ckresponse(@"toggle-request-blocked",NSURLCacheStorageAllowed);
            [requestCache storeCachedResponse:toggledRequest forRequest:ckrequest(@"toggle-request-blocked")];
            NSURLSession *toggledSession=nil;
            NSURLSessionDataTask *toggledTask=ckstore_data_task(taskCache,@"toggle-task-blocked",&toggledSession);
            ckcheck([requestCache cachedResponseForRequest:ckrequest(@"toggle-request-blocked")].storagePolicy==NSURLCacheStorageAllowedInMemoryOnly &&
                cktask_response(taskCache,toggledTask).storagePolicy==NSURLCacheStorageAllowedInMemoryOnly,
                "re-enabled request and task entries return to memory-only policy");
            ckfinish_active_task(toggledTask);
            [toggledSession invalidateAndCancel];
            ckcheck(axs_cachekeeper_configure_network_cache(NO),"final disable after toggled restricted writes");
            [NSThread sleepForTimeInterval:1];
        } else {
            if ([action isEqual:@"store-verify"]) {
                NSURLCache *requestCache=ckpreexisting_cache(root,@"preexisting-request",url);
                NSURLCache *taskCache=ckpreexisting_cache(root,@"preexisting-task",url);
                NSURLSession *blockedSession=nil,*toggledSession=nil,*restoredSession=nil;
                NSURLSessionDataTask *blockedTask=ckactive_data_task(taskCache,@"preexisting-task-blocked",&blockedSession);
                NSURLSessionDataTask *toggledTask=ckactive_data_task(taskCache,@"toggle-task-blocked",&toggledSession);
                NSURLSessionDataTask *restoredTask=ckactive_data_task(taskCache,@"preexisting-task-restored",&restoredSession);
                ckcheck([requestCache cachedResponseForRequest:ckrequest(@"preexisting-request-blocked")]==nil,"request entry written during prevent was not persisted");
                ckcheck(cktask_response(taskCache,blockedTask)==nil,"task entry written during prevent was not persisted");
                ckcheck([requestCache cachedResponseForRequest:ckrequest(@"toggle-request-blocked")]==nil &&
                    cktask_response(taskCache,toggledTask)==nil,
                    "re-enabled request and task writes do not persist across process exit");
                for (NSArray *pair in @[@[requestCache,@"preexisting-request-restored"],@[taskCache,@"preexisting-task-restored"]]) {
                    NSURLCache *cache=pair[0];NSString *name=pair[1];
                    __block NSCachedURLResponse *saved=nil;
                    if (cache==taskCache) {
                        saved=cktask_response(taskCache,restoredTask);
                        ckwait(^BOOL{ if (!saved) saved=cktask_response(taskCache,restoredTask); return saved!=nil; });
                    } else {
                        NSURLRequest *request=ckrequest(name);
                        saved=ckwait(^BOOL{return [cache cachedResponseForRequest:request]!=nil;}) ?
                            [cache cachedResponseForRequest:request] : nil;
                    }
                    ckcheck([saved.data isEqual:ckpayload()],"disabled public store entry persists across process exit");
                    ckcheck([saved.userInfo[@"fixture"] isEqual:name],"public userInfo survives disabled store");
                    ckcheck(saved.response && saved.response.expectedContentLength==NSURLResponseUnknownLength,
                        "response remains present after public store");
                }
                ckfinish_active_task(blockedTask);
                ckfinish_active_task(toggledTask);
                ckfinish_active_task(restoredTask);
                [blockedSession invalidateAndCancel];
                [toggledSession invalidateAndCancel];
                [restoredSession invalidateAndCancel];
                puts("PASS: preexisting nonshared NSURLCache request/task stores restrict and restore across processes");
                return 0;
            }
            ckcheck([action isEqual:@"verify"],"unknown fixture action");
            NSURLCache *control=ckcache(root,@"clean",url),*restored=ckcache(root,@"limited",url);
            ckcheck(ckwait(^BOOL{return [[control cachedResponseForRequest:ckrequest(@"clean")].data isEqual:ckpayload()];}),"clean mode response survives process exit");
            ckcheck([restored cachedResponseForRequest:ckrequest(@"limited")]==nil,"limited response was not persisted");
            ckcheck(ckwait(^BOOL{return [[restored cachedResponseForRequest:ckrequest(@"restored")].data isEqual:ckpayload()];}),"restored response survives process exit");
            ckcheck(ckwait(^BOOL{return [[restored cachedResponseForRequest:ckrequest(@"late")].data isEqual:ckpayload()];}),"late disabled response survives process exit");
        }
        puts("PASS: real Foundation disk responses across clean, restricted, disabled and process exit");
    }
    return 0;
}
