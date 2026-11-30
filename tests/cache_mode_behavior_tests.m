#import <Foundation/Foundation.h>
#import "../AxsCacheKeeperPolicy.h"
#import "../AxsCacheKeeperNetworkCache.h"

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
static NSURLCache *ckpreexisting_cache(NSString *root,NSString *name,BOOL url) {
    NSString *path=[root stringByAppendingPathComponent:name];
    return url ? [[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:8388608 directoryURL:[NSURL fileURLWithPath:path isDirectory:YES]] :
        [[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:8388608 diskPath:path];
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
static void ckstore_data_task(NSURLCache *cache,NSString *name) {
    NSURLSession *session=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    NSURLSessionDataTask *task=[session dataTaskWithRequest:ckrequest(name)];
    [cache storeCachedResponse:ckresponse(name,NSURLCacheStorageAllowed) forDataTask:task];
}
static void ckstore_data_task_with_policy(NSURLCache *cache,NSString *name,NSURLCacheStoragePolicy policy) {
    NSURLSession *session=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    NSURLSessionDataTask *task=[session dataTaskWithRequest:ckrequest(name)];
    [cache storeCachedResponse:ckresponse(name,policy) forDataTask:task];
}
static BOOL ckwait(BOOL (^condition)(void)) {
    NSTimeInterval end=NSProcessInfo.processInfo.systemUptime+3;
    while (!condition() && NSProcessInfo.processInfo.systemUptime<end) [NSThread sleepForTimeInterval:0.02];
    return condition();
}
int main(int argc,const char **argv) {
    @autoreleasepool {
        ckcheck(argc==4,"expected action, fixture and initializer");
        NSString *action=[NSString stringWithUTF8String:argv[1]],*root=[NSString stringWithUTF8String:argv[2]];
        BOOL url=!strcmp(argv[3],"url");
        // No HTTP request is sent. These are synthetic cacheable responses in the
        // test process's own Foundation cache directories, not user containers.
        if ([action isEqual:@"produce"]) {
            axs_cachekeeper_run_network_mode_tests(root);
            axs_cachekeeper_run_network_store_forwarding_tests(root);
            NSDictionary *clean=@{@"enabled":@YES,@"mode":@"clean",@"urlCache":@YES};
            NSDictionary *limited=@{@"enabled":@YES,@"mode":@"prevent",@"urlCache":@YES};
            NSDictionary *off=@{@"enabled":@NO,@"mode":@"prevent",@"urlCache":@YES};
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
            ckstore_data_task(taskCache,@"preexisting-task-blocked");
            NSCachedURLResponse *requestMemory=[requestCache cachedResponseForRequest:ckrequest(@"preexisting-request-blocked")];
            NSCachedURLResponse *taskMemory=[taskCache cachedResponseForRequest:ckrequest(@"preexisting-task-blocked")];
            ckcheck([requestMemory.data isEqual:ckpayload()] && [taskMemory.data isEqual:ckpayload()],"both restricted public stores keep real response data in memory");
            ckcheck([requestMemory.userInfo[@"fixture"] isEqual:@"preexisting-request-blocked"] &&
                [taskMemory.userInfo[@"fixture"] isEqual:@"preexisting-task-blocked"] && requestMemory.response && taskMemory.response,
                "restricted conversion preserves public response and userInfo");
            NSHTTPURLResponse *requestHTTP=(NSHTTPURLResponse *)requestMemory.response;
            NSHTTPURLResponse *taskHTTP=(NSHTTPURLResponse *)taskMemory.response;
            ckcheck(requestHTTP.statusCode==200 && taskHTTP.statusCode==200 &&
                [requestHTTP.allHeaderFields[@"Content-Type"] isEqual:@"application/octet-stream"] &&
                [taskHTTP.allHeaderFields[@"Cache-Control"] isEqual:@"public, max-age=3600"],
                "restricted conversion preserves response status and headers for request and task entries");
            [requestCache storeCachedResponse:ckresponse(@"strict-memory",NSURLCacheStorageAllowedInMemoryOnly) forRequest:ckrequest(@"strict-memory")];
            ckcheck([requestCache cachedResponseForRequest:ckrequest(@"strict-memory")].storagePolicy==NSURLCacheStorageAllowedInMemoryOnly,
                "already stricter memory-only policy is not upgraded");
            ckstore_data_task_with_policy(taskCache,@"strict-none",NSURLCacheStorageNotAllowed);
            ckcheck([taskCache cachedResponseForRequest:ckrequest(@"strict-none")] == nil,
                "not-allowed response policy is never upgraded to memory or disk storage");
            ckcheck(axs_cachekeeper_configure_network_cache(NO),"disable after restricted stores");
            ckcheck([ckrequest_nil_store_outcome(requestCache,nilRequest) isEqual:requestNilBefore],"disabled request nil behavior matches unhooked Foundation");
            ckcheck([cktask_nil_store_outcome(taskCache,nilTask) isEqual:taskNilBefore],"disabled task nil behavior matches unhooked Foundation");
            [requestCache storeCachedResponse:ckresponse(@"preexisting-request-restored",NSURLCacheStorageAllowed) forRequest:ckrequest(@"preexisting-request-restored")];
            ckstore_data_task(taskCache,@"preexisting-task-restored");
            ckcheck(axs_cachekeeper_configure_network_cache(YES),"re-enable after restored writes");
            NSCachedURLResponse *toggledRequest=ckresponse(@"toggle-request-blocked",NSURLCacheStorageAllowed);
            NSCachedURLResponse *toggledTask=ckresponse(@"toggle-task-blocked",NSURLCacheStorageAllowed);
            [requestCache storeCachedResponse:toggledRequest forRequest:ckrequest(@"toggle-request-blocked")];
            ckstore_data_task(taskCache,@"toggle-task-blocked");
            ckcheck([requestCache cachedResponseForRequest:ckrequest(@"toggle-request-blocked")].storagePolicy==NSURLCacheStorageAllowedInMemoryOnly &&
                [taskCache cachedResponseForRequest:ckrequest(@"toggle-task-blocked")].storagePolicy==NSURLCacheStorageAllowedInMemoryOnly,
                "re-enabled request and task entries return to memory-only policy");
            ckcheck(axs_cachekeeper_configure_network_cache(NO),"final disable after toggled restricted writes");
            [NSThread sleepForTimeInterval:1];
        } else {
            if ([action isEqual:@"store-verify"]) {
                NSURLCache *requestCache=ckpreexisting_cache(root,@"preexisting-request",url);
                NSURLCache *taskCache=ckpreexisting_cache(root,@"preexisting-task",url);
                ckcheck([requestCache cachedResponseForRequest:ckrequest(@"preexisting-request-blocked")]==nil,"request entry written during prevent was not persisted");
                ckcheck([taskCache cachedResponseForRequest:ckrequest(@"preexisting-task-blocked")]==nil,"task entry written during prevent was not persisted");
                ckcheck([requestCache cachedResponseForRequest:ckrequest(@"toggle-request-blocked")]==nil &&
                    [taskCache cachedResponseForRequest:ckrequest(@"toggle-task-blocked")]==nil,
                    "re-enabled request and task writes do not persist across process exit");
                for (NSArray *pair in @[@[requestCache,@"preexisting-request-restored"],@[taskCache,@"preexisting-task-restored"]]) {
                    NSURLCache *cache=pair[0];NSString *name=pair[1];
                    NSCachedURLResponse *saved=ckwait(^BOOL{return [cache cachedResponseForRequest:ckrequest(name)]!=nil;}) ? [cache cachedResponseForRequest:ckrequest(name)] : nil;
                    ckcheck([saved.data isEqual:ckpayload()],"disabled public store entry persists across process exit");
                    ckcheck([saved.userInfo[@"fixture"] isEqual:name],"public userInfo survives disabled store");
                    ckcheck(saved.response && saved.response.expectedContentLength==NSURLResponseUnknownLength,
                        "response remains present after public store");
                }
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
