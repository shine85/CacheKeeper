#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <string.h>
#import "../AxsCacheKeeperNetworkCache.h"
#import "../AxsCacheKeeperPolicy.h"

// 在生产 Hook 捕获原 IMP 前加透明观察层；每次仍调用 Foundation 的真实初始化器。
static id (*axs_cachekeeper_test_real_path)(id __attribute__((ns_consumed)), SEL, NSUInteger, NSUInteger, NSString *) __attribute__((ns_returns_retained));
static id (*axs_cachekeeper_test_real_url)(id __attribute__((ns_consumed)), SEL, NSUInteger, NSUInteger, NSURL *) __attribute__((ns_returns_retained));
static NSMutableArray<NSDictionary *> *axs_cachekeeper_test_network_calls;
static NSURLCache *(^axs_cachekeeper_test_after_init)(NSURLCache *);
static void (^axs_cachekeeper_test_before_init)(void);
static BOOL axs_cachekeeper_test_observe_network;
static BOOL axs_cachekeeper_test_network_prepared;
static void (*axs_cachekeeper_test_real_store_request)(id, SEL, NSCachedURLResponse *, NSURLRequest *);
static void (*axs_cachekeeper_test_real_store_task)(id, SEL, NSCachedURLResponse *, NSURLSessionDataTask *);
static NSCachedURLResponse *axs_cachekeeper_test_last_request_response,*axs_cachekeeper_test_last_task_response;
static NSUInteger axs_cachekeeper_test_store_request_calls,axs_cachekeeper_test_store_task_calls;

typedef NS_ENUM(NSUInteger, AxsCacheKeeperTestSourceMode) {
    AxsCacheKeeperTestSourceNormal, AxsCacheKeeperTestSourceHelper,
    AxsCacheKeeperTestSourceNoSymbol, AxsCacheKeeperTestSourceAnonymous
};
static __thread AxsCacheKeeperTestSourceMode axs_cachekeeper_test_source_mode;
static __thread NSUInteger axs_cachekeeper_test_source_injections;
static const char *axs_cachekeeper_test_cache_image;

// 仅测试链接覆盖 dladdr：真实解析后，仅改当前测试线程的已确认 NSURLCache 初始化来源。
// Foundation、生产 Hook 和原 setter 都照常执行，不改变直接 caller 或新增生产测试 API。
int dladdr(const void *address, Dl_info *info) {
    static int (*real)(const void *,Dl_info *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        real=(void *)dlsym(RTLD_NEXT,"dladdr");
        if (!real || (void *)real==(void *)&dladdr) {
            fprintf(stderr,"FAIL: network source shim could not resolve the real dladdr\n");
            exit(1);
        }
    });
    int result=real(address,info);
    if (result && axs_cachekeeper_test_source_mode!=AxsCacheKeeperTestSourceNormal &&
        axs_cachekeeper_test_cache_image && info->dli_fname && info->dli_sname &&
        !strcmp(info->dli_fname,axs_cachekeeper_test_cache_image) &&
        (!strcmp(info->dli_sname,"-[NSURLCache initWithMemoryCapacity:diskCapacity:diskPath:]") ||
         !strcmp(info->dli_sname,"-[NSURLCache initWithMemoryCapacity:diskCapacity:directoryURL:]"))) {
        axs_cachekeeper_test_source_injections++;
        if (axs_cachekeeper_test_source_mode==AxsCacheKeeperTestSourceHelper)
            info->dli_sname="axs_cachekeeper_test_unknown_system_helper";
        else if (axs_cachekeeper_test_source_mode==AxsCacheKeeperTestSourceNoSymbol) {
            info->dli_sname=NULL; info->dli_saddr=NULL;
        } else { memset(info,0,sizeof(*info)); return 0; }
    }
    return result;
}

static void axs_cachekeeper_network_require(BOOL condition, NSString *message) {
    if (!condition) { fprintf(stderr, "FAIL: network initialization: %s\n", message.UTF8String); exit(1); }
}
static void axs_cachekeeper_test_record_init(NSString *kind, NSUInteger memory, NSUInteger disk) {
    if (axs_cachekeeper_test_observe_network)
        [axs_cachekeeper_test_network_calls addObject:@{@"kind":kind, @"memory":@(memory), @"disk":@(disk)}];
}
static NSURLCache *axs_cachekeeper_test_finish_init(NSURLCache *result) {
    NSURLCache *(^action)(NSURLCache *)=axs_cachekeeper_test_after_init;
    if (action) {
        axs_cachekeeper_test_after_init=nil;
        return action(result);
    }
    return result;
}
static void axs_cachekeeper_test_start_init(void) {
    void (^action)(void)=axs_cachekeeper_test_before_init;
    axs_cachekeeper_test_before_init=nil;
    if (action) action();
}
static id axs_cachekeeper_test_init_path(id object __attribute__((ns_consumed)), SEL selector, NSUInteger memory, NSUInteger disk, NSString *path) __attribute__((ns_returns_retained));
static id axs_cachekeeper_test_init_path(id object __attribute__((ns_consumed)), SEL selector, NSUInteger memory, NSUInteger disk, NSString *path) {
    axs_cachekeeper_test_record_init(@"path",memory,disk);
    axs_cachekeeper_test_start_init();
    return axs_cachekeeper_test_finish_init(axs_cachekeeper_test_real_path(object,selector,memory,disk,path));
}
static id axs_cachekeeper_test_init_url(id object __attribute__((ns_consumed)), SEL selector, NSUInteger memory, NSUInteger disk, NSURL *url) __attribute__((ns_returns_retained));
static id axs_cachekeeper_test_init_url(id object __attribute__((ns_consumed)), SEL selector, NSUInteger memory, NSUInteger disk, NSURL *url) {
    axs_cachekeeper_test_record_init(@"url",memory,disk);
    axs_cachekeeper_test_start_init();
    return axs_cachekeeper_test_finish_init(axs_cachekeeper_test_real_url(object,selector,memory,disk,url));
}
static void axs_cachekeeper_test_store_request(id cache, SEL selector, NSCachedURLResponse *response, NSURLRequest *request) {
    axs_cachekeeper_test_last_request_response=response;
    axs_cachekeeper_test_store_request_calls++;
    axs_cachekeeper_test_real_store_request(cache,selector,response,request);
}
static void axs_cachekeeper_test_store_task(id cache, SEL selector, NSCachedURLResponse *response, NSURLSessionDataTask *task) {
    axs_cachekeeper_test_last_task_response=response;
    axs_cachekeeper_test_store_task_calls++;
    axs_cachekeeper_test_real_store_task(cache,selector,response,task);
}

void axs_cachekeeper_prepare_network_cache_tests(void) {
    if (axs_cachekeeper_test_network_prepared) return;
    axs_cachekeeper_test_network_prepared=YES;
    axs_cachekeeper_test_network_calls=[NSMutableArray array];
    axs_cachekeeper_test_cache_image=class_getImageName(NSURLCache.class);
    Method path=class_getInstanceMethod(NSURLCache.class,@selector(initWithMemoryCapacity:diskCapacity:diskPath:));
    axs_cachekeeper_network_require(path!=NULL,@"Foundation path 初始化器可用");
    axs_cachekeeper_test_real_path=(void *)method_setImplementation(path,(IMP)axs_cachekeeper_test_init_path);
    Method url=class_getInstanceMethod(NSURLCache.class,@selector(initWithMemoryCapacity:diskCapacity:directoryURL:));
    if (url) axs_cachekeeper_test_real_url=(void *)method_setImplementation(url,(IMP)axs_cachekeeper_test_init_url);
    Method storeRequest=class_getInstanceMethod(NSURLCache.class,@selector(storeCachedResponse:forRequest:));
    axs_cachekeeper_network_require(storeRequest!=NULL,@"Foundation request store入口可用");
    axs_cachekeeper_test_real_store_request=(void *)method_setImplementation(storeRequest,(IMP)axs_cachekeeper_test_store_request);
    Method storeTask=class_getInstanceMethod(NSURLCache.class,@selector(storeCachedResponse:forDataTask:));
    axs_cachekeeper_network_require(storeTask!=NULL,@"Foundation dataTask store入口可用");
    axs_cachekeeper_test_real_store_task=(void *)method_setImplementation(storeTask,(IMP)axs_cachekeeper_test_store_task);
    IMP setter=method_getImplementation(class_getInstanceMethod(NSURLCache.class,@selector(setDiskCapacity:)));
    axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO),@"初始关闭返回成功");
    axs_cachekeeper_network_require(method_getImplementation(path)==(IMP)axs_cachekeeper_test_init_path &&
        setter==method_getImplementation(class_getInstanceMethod(NSURLCache.class,@selector(setDiskCapacity:))),
        @"从未开启时不安装 Hook");
}

void axs_cachekeeper_run_network_store_forwarding_tests(NSString *fixture) {
    NSString *path=[fixture stringByAppendingPathComponent:@"store-forwarding-observation"];
    NSURLCache *cache=[[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:8388608 diskPath:path];
    axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"存储转发边界启用 prevent");
    NSURLRequest *request=[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://cachekeeper-fixture.invalid/forward-request"]];
    NSURLSession *session=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    NSURLSessionDataTask *task=[session dataTaskWithRequest:request];
    NSHTTPURLResponse *http=[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:201 HTTPVersion:@"HTTP/1.1"
        headerFields:@{@"Content-Type":@"application/octet-stream"}];
    NSCachedURLResponse *requestResponse=[[NSCachedURLResponse alloc] initWithResponse:http data:[@"request" dataUsingEncoding:NSUTF8StringEncoding]
        userInfo:@{@"identity":@"request"} storagePolicy:NSURLCacheStorageAllowed];
    NSCachedURLResponse *taskResponse=[[NSCachedURLResponse alloc] initWithResponse:http data:[@"task" dataUsingEncoding:NSUTF8StringEncoding]
        userInfo:@{@"identity":@"task"} storagePolicy:NSURLCacheStorageAllowed];

    axs_cachekeeper_test_last_request_response=nil;
    axs_cachekeeper_test_store_request_calls=0;
    [cache storeCachedResponse:requestResponse forRequest:request];
    NSCachedURLResponse *restrictedRequest=axs_cachekeeper_test_last_request_response;
    axs_cachekeeper_network_require(axs_cachekeeper_test_store_request_calls==1 && restrictedRequest!=requestResponse,
        @"prevent request入口转换磁盘响应一次并只转发一次");
    NSHTTPURLResponse *restrictedRequestHTTP=(NSHTTPURLResponse *)restrictedRequest.response;
    axs_cachekeeper_network_require(restrictedRequest.storagePolicy==NSURLCacheStorageAllowedInMemoryOnly &&
        [restrictedRequest.data isEqual:requestResponse.data] && restrictedRequest.response &&
        restrictedRequestHTTP.statusCode==201 && [restrictedRequestHTTP.allHeaderFields[@"Content-Type"] isEqual:@"application/octet-stream"] &&
        [restrictedRequest.userInfo isEqual:requestResponse.userInfo],@"prevent request转换保留公开字段并只降存储策略");

    axs_cachekeeper_test_last_task_response=nil;
    axs_cachekeeper_test_store_task_calls=0;
    [cache storeCachedResponse:taskResponse forDataTask:task];
    NSCachedURLResponse *restrictedTask=axs_cachekeeper_test_last_task_response;
    axs_cachekeeper_network_require(axs_cachekeeper_test_store_task_calls==1 && restrictedTask!=taskResponse,
        @"prevent task入口转换磁盘响应一次并只转发一次");
    NSHTTPURLResponse *restrictedTaskHTTP=(NSHTTPURLResponse *)restrictedTask.response;
    axs_cachekeeper_network_require(restrictedTask.storagePolicy==NSURLCacheStorageAllowedInMemoryOnly &&
        [restrictedTask.data isEqual:taskResponse.data] && restrictedTask.response &&
        restrictedTaskHTTP.statusCode==201 && [restrictedTaskHTTP.allHeaderFields[@"Content-Type"] isEqual:@"application/octet-stream"] &&
        [restrictedTask.userInfo isEqual:taskResponse.userInfo],@"prevent task转换保留公开字段并只降存储策略");

    axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO),@"关闭 prevent 后存储转发边界恢复");
    axs_cachekeeper_test_last_request_response=nil;
    axs_cachekeeper_test_store_request_calls=0;
    [cache storeCachedResponse:requestResponse forRequest:request];
    axs_cachekeeper_network_require(axs_cachekeeper_test_store_request_calls==1 &&
        axs_cachekeeper_test_last_request_response==requestResponse && requestResponse.storagePolicy==NSURLCacheStorageAllowed,
        @"关闭时 request入口原样透传响应对象及策略");
    axs_cachekeeper_test_last_task_response=nil;
    axs_cachekeeper_test_store_task_calls=0;
    [cache storeCachedResponse:taskResponse forDataTask:task];
    axs_cachekeeper_network_require(axs_cachekeeper_test_store_task_calls==1 &&
        axs_cachekeeper_test_last_task_response==taskResponse && taskResponse.storagePolicy==NSURLCacheStorageAllowed,
        @"关闭时 task入口原样透传响应对象及策略");
    axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO),@"存储转发观察测试关闭策略");
    puts("PASS: NSURLCache both store IMPs receive restricted copies when prevented and exact original objects when disabled");
}

static NSURLCache *axs_cachekeeper_test_create_cache(NSString *fixture, NSString *name, BOOL url) {
    NSString *path=[fixture stringByAppendingPathComponent:name];
    if (url) return [[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:8388608 directoryURL:[NSURL fileURLWithPath:path isDirectory:YES]];
    return [[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:8388608 diskPath:path];
}
static NSURLCache *axs_cachekeeper_test_create_unknown_cache(NSString *fixture, NSString *name, BOOL url, AxsCacheKeeperTestSourceMode mode) {
    axs_cachekeeper_test_source_mode=mode;
    axs_cachekeeper_test_source_injections=0;
    @try {
        NSURLCache *cache=axs_cachekeeper_test_create_cache(fixture,name,url);
        axs_cachekeeper_network_require(axs_cachekeeper_test_source_injections>0,@"未知来源夹具必须命中真实初始化器调用");
        return cache;
    } @finally { axs_cachekeeper_test_source_mode=AxsCacheKeeperTestSourceNormal; }
}
static void axs_cachekeeper_test_assert_boundary(NSString *kind, NSUInteger disk) {
    NSDictionary *entry=axs_cachekeeper_test_network_calls.firstObject;
    axs_cachekeeper_network_require([entry[@"kind"] isEqual:kind] && [entry[@"memory"] unsignedIntegerValue]==1048576,
        @"真实原方法收到原内存参数与对应构造器调用");
    axs_cachekeeper_network_require([entry[@"disk"] unsignedIntegerValue]==disk,
        [NSString stringWithFormat:@"%@ 原初始化器 disk 期望 %lu，实际 %@",kind,(unsigned long)disk,entry[@"disk"]]);
    if (!disk) for (NSDictionary *call in axs_cachekeeper_test_network_calls)
        axs_cachekeeper_network_require([call[@"disk"] unsignedIntegerValue]==0,@"构造器内部委托同样不能收到非零磁盘容量");
}

// Real response IO is separate from the initializer/ABI observations above. A zero
// disk budget must not disable memory caching or turn an equal refresh into a purge.
void axs_cachekeeper_run_network_mode_tests(NSString *fixture) {
    axs_cachekeeper_prepare_network_cache_tests();
    axs_cachekeeper_test_observe_network=NO;
    NSDictionary *clean=@{@"enabled":@YES,@"mode":@"clean",@"urlCache":@YES};
    NSDictionary *prevent=@{@"enabled":@YES,@"mode":@"prevent",@"urlCache":@YES};
    NSDictionary *off=@{@"enabled":@NO,@"mode":@"prevent",@"urlCache":@YES};
    NSData *payload=[@"synthetic network response; no device or user data" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *canary=[fixture stringByAppendingPathComponent:@"network-mode-private-canary.plist"];
    NSData *canaryBytes=[@"synthetic necessary APP configuration; keep unchanged" dataUsingEncoding:NSUTF8StringEncoding];
    axs_cachekeeper_network_require([canaryBytes writeToFile:canary atomically:YES],@"write isolated necessary-data sentinel");
    for (NSNumber *useURL in (axs_cachekeeper_test_real_url ? @[@NO,@YES] : @[@NO])) {
        BOOL url=useURL.boolValue;
        NSString *kind=url ? @"url" : @"path";
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(clean)),@"clean mode configuration");
        NSURLCache *cache=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-response-modes"],url);
        NSURLRequest *request=[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://cachekeeper-fixture.invalid/memory"]];
        NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
            headerFields:@{@"Cache-Control":@"public, max-age=3600",@"Content-Type":@"text/plain"}];
        NSCachedURLResponse *entry=[[NSCachedURLResponse alloc] initWithResponse:response data:payload userInfo:nil storagePolicy:NSURLCacheStorageAllowedInMemoryOnly];
        [cache storeCachedResponse:entry forRequest:request];
        axs_cachekeeper_network_require([[cache cachedResponseForRequest:request].data isEqual:payload],@"clean mode stores and reads a real response");
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(prevent)),@"prevent mode configuration");
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(prevent)),@"equal prevent refresh");
        axs_cachekeeper_network_require([[cache cachedResponseForRequest:request].data isEqual:payload],@"memory response survives restriction and equal refresh");
        NSURLCache *bornLimited=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-response-born-limited"],url);
        [bornLimited storeCachedResponse:entry forRequest:request];
        axs_cachekeeper_network_require([[bornLimited cachedResponseForRequest:request].data isEqual:payload],@"limited initializer still stores a real memory response");
        // Only the scheduling boundary is controlled: the late work uses the real
        // production setter and real Foundation store after the disabled state wins.
        dispatch_semaphore_t release=dispatch_semaphore_create(0),done=dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
            dispatch_semaphore_wait(release,DISPATCH_TIME_FOREVER);
            cache.diskCapacity=16777216;
            [cache storeCachedResponse:entry forRequest:request];
            dispatch_semaphore_signal(done);
        });
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(off)),@"disable before late response");
        dispatch_semaphore_signal(release);
        axs_cachekeeper_network_require(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,@"late response work finishes");
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(axs_cachekeeper_should_prevent(off)),@"equal disabled refresh after late response");
        axs_cachekeeper_network_require([[cache cachedResponseForRequest:request].data isEqual:payload],@"late response remains readable after disable");
        [cache removeCachedResponseForRequest:request];
        axs_cachekeeper_network_require([cache cachedResponseForRequest:request]==nil,@"APP response removal remains functional after disable");
    }
    axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO),@"response mode test leaves restriction disabled");
    axs_cachekeeper_network_require([[NSData dataWithContentsOfFile:canary] isEqual:canaryBytes],@"network modes preserve necessary APP fixture data byte for byte");
    puts("PASS: network mode real response IO, retained memory, equal refresh and late response after disable");
}

void axs_cachekeeper_run_network_cache_tests(NSString *fixture) {
    axs_cachekeeper_prepare_network_cache_tests();
    axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO),@"关闭前一组测试策略");
    for (NSNumber *useURL in (axs_cachekeeper_test_real_url ? @[@NO,@YES] : @[@NO])) {
        BOOL url=useURL.boolValue;
        NSString *kind=url ? @"url" : @"path";
        axs_cachekeeper_test_observe_network=YES;
        [axs_cachekeeper_test_network_calls removeAllObjects];
        NSURLCache *control=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-disabled"],url);
        axs_cachekeeper_test_assert_boundary(kind,8388608);
        axs_cachekeeper_network_require(control.diskCapacity==8388608 && control.memoryCapacity==1048576,@"未启用对照保留应用请求");

        axs_cachekeeper_test_observe_network=NO;
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"开启限制");
        axs_cachekeeper_test_observe_network=YES;
        [axs_cachekeeper_test_network_calls removeAllObjects];
        NSURLCache *limited=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-limited"],url);
        axs_cachekeeper_test_assert_boundary(kind,0);
        axs_cachekeeper_network_require(limited.diskCapacity==0 && limited.memoryCapacity==1048576,@"实际返回对象限制磁盘且保留内存");
        BOOL restored=axs_cachekeeper_configure_network_cache(NO);
        NSUInteger restoredDisk=limited.diskCapacity;
        fprintf(stderr,"NETWORK_TRACE restore kind=%s applied=%d disk=%lu memory=%lu\n",kind.UTF8String,
            restored,(unsigned long)restoredDisk,(unsigned long)limited.memoryCapacity);
        axs_cachekeeper_network_require(restored && restoredDisk==8388608,@"关闭恢复原始初始化请求，不恢复被压成的零");
        limited.diskCapacity=33554432;
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && limited.diskCapacity==33554432,@"重复关闭不覆盖后续应用容量");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"再次开启限制");
        NSURLCache *latest=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-latest"],url);
        latest.diskCapacity=16777216;
        axs_cachekeeper_network_require(latest.diskCapacity==0,@"启用期间显式请求仍被限制");
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && latest.diskCapacity==16777216,@"较新的显式请求优先于原始初始化容量");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"初始化中请求测试开启限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) { cache.diskCapacity=25165824; return cache; };
        NSURLCache *requested=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-in-init-request"],url);
        axs_cachekeeper_network_require(requested.diskCapacity==0 && axs_cachekeeper_configure_network_cache(NO) && requested.diskCapacity==25165824,
            @"真实初始化期间较新的 setter 请求不被外层旧参数覆盖");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"初始化中显式零请求测试开启限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) { cache.diskCapacity=0; return cache; };
        NSURLCache *zeroRequested=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-in-init-zero"],url);
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && zeroRequested.diskCapacity==0,
            @"真实初始化期间显式请求零不能被误当成内部转发而丢失");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"系统转发零请求测试开启限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
            NSInvocation *request=[NSInvocation invocationWithMethodSignature:[cache methodSignatureForSelector:@selector(setDiskCapacity:)]];
            request.target=cache;
            request.selector=@selector(setDiskCapacity:);
            NSUInteger capacity=0;
            [request setArgument:&capacity atIndex:2];
            [request invoke];
            return cache;
        };
        NSURLCache *invokedZero=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-in-init-invoked-zero"],url);
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && invokedZero.diskCapacity==0,
            @"由 NSInvocation 转发的应用零请求也不能误当作 NSURLCache 初始化器内部设置");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"初始化中多次请求测试开启限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) { cache.diskCapacity=25165824; cache.diskCapacity=0; return cache; };
        NSURLCache *lastZero=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-in-init-last-zero"],url);
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && lastZero.diskCapacity==0,
            @"真实初始化期间非零后再请求零，以最后一次请求为准");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"类簇返回测试开启限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
            (void)cache;
            // 真实原方法仍已运行；用另一个真实 Foundation 对象复现类簇替换返回值。
            return [[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:0 diskPath:[fixture stringByAppendingPathComponent:[kind stringByAppendingString:@"-replacement"]]];
        };
        NSURLCache *replaced=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-cluster"],url);
        axs_cachekeeper_network_require(replaced.diskCapacity==0 && replaced.memoryCapacity==1048576 &&
            axs_cachekeeper_configure_network_cache(NO) && replaced.diskCapacity==8388608,@"类簇替换对象恢复外层应用请求，而非内层转发的零");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"类簇新请求测试开启限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
            (void)cache;
            NSURLCache *replacement=[[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:0 diskPath:[fixture stringByAppendingPathComponent:[kind stringByAppendingString:@"-replacement-latest"]]];
            replacement.diskCapacity=41943040;
            return replacement;
        };
        NSURLCache *replacedLatest=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-cluster-latest"],url);
        axs_cachekeeper_network_require(replacedLatest.diskCapacity==0 && axs_cachekeeper_configure_network_cache(NO) && replacedLatest.diskCapacity==41943040,
            @"类簇替换对象的新 setter 请求优先于外层原始请求");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"类簇零请求测试开启限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
            (void)cache;
            NSURLCache *replacement=[[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:0 diskPath:[fixture stringByAppendingPathComponent:[kind stringByAppendingString:@"-replacement-zero"]]];
            replacement.diskCapacity=0;
            return replacement;
        };
        NSURLCache *replacedZero=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-cluster-zero"],url);
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && replacedZero.diskCapacity==0,
            @"类簇替换对象的新零请求也优先于外层原始请求");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"并发关闭测试开启限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
            dispatch_semaphore_t completed=dispatch_semaphore_create(0);
            __block BOOL applied=NO;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
                applied=axs_cachekeeper_configure_network_cache(NO);
                dispatch_semaphore_signal(completed);
            });
            axs_cachekeeper_network_require(dispatch_semaphore_wait(completed,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0 && !applied,
                @"关闭能立即返回，但初始化返回前不能声称非零容量已恢复");
            return cache;
        };
        NSURLCache *switched=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-switch-off"],url);
        axs_cachekeeper_network_require(switched.diskCapacity==8388608 && axs_cachekeeper_configure_network_cache(NO),
            @"初始化成功返回后才能确认恢复原请求");

        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"零容量初始化对照启用限制");
        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO),@"原请求就是零时没有非零恢复待办");
            return cache;
        };
        NSString *zeroPath=[fixture stringByAppendingPathComponent:[kind stringByAppendingString:@"-switch-off-zero"]];
        NSURLCache *zeroInit=url ? [[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:0 directoryURL:[NSURL fileURLWithPath:zeroPath isDirectory:YES]] :
            [[NSURLCache alloc] initWithMemoryCapacity:1048576 diskCapacity:0 diskPath:zeroPath];
        axs_cachekeeper_network_require(zeroInit && zeroInit.diskCapacity==0,@"真实零容量在返回后保持零");

        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"初始化中开启限制");
            return cache;
        };
        NSURLCache *switchedOn=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-switch-on"],url);
        axs_cachekeeper_network_require(switchedOn.diskCapacity==0 && axs_cachekeeper_configure_network_cache(NO) && switchedOn.diskCapacity==8388608,
            @"关闭状态进入而初始化中开启时，返回对象受限且可恢复");

        axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"关闭状态进入初始化后临时开启限制");
            cache.diskCapacity=25165824;
            axs_cachekeeper_network_require(cache.diskCapacity==0,@"初始化中临时开启确实压制新的非零请求");
            axs_cachekeeper_network_require(!axs_cachekeeper_configure_network_cache(NO),@"初始化结束前尚有被压成零的显式非零请求");
            return cache;
        };
        NSURLCache *switchedTwice=axs_cachekeeper_test_create_cache(fixture,[kind stringByAppendingString:@"-off-on-request-off"],url);
        axs_cachekeeper_network_require(switchedTwice.diskCapacity==25165824 && switchedTwice.memoryCapacity==1048576,
            @"关闭进入初始化、开启后新请求、返回前关闭，必须恢复最新非零容量");
        switchedTwice.diskCapacity=33554432;
        axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && switchedTwice.diskCapacity==33554432,
            @"短暂开启的初始化恢复完成后，重复关闭不覆盖后续请求");

        for (NSNumber *sourceMode in @[@(AxsCacheKeeperTestSourceHelper),@(AxsCacheKeeperTestSourceNoSymbol),@(AxsCacheKeeperTestSourceAnonymous)]) {
            AxsCacheKeeperTestSourceMode mode=sourceMode.unsignedIntegerValue;
            NSString *name=[NSString stringWithFormat:@"%@-unknown-%lu",kind,(unsigned long)mode];
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"未知来源测试启用限制");
            NSURLCache *unknown=axs_cachekeeper_test_create_unknown_cache(fixture,name,url,mode);
            axs_cachekeeper_network_require(unknown.diskCapacity==0 && unknown.memoryCapacity==1048576,@"未知来源仍限制磁盘且保持真实内存容量");
            axs_cachekeeper_network_require(!axs_cachekeeper_configure_network_cache(NO),@"未知来源即使实际容量等于记录也不得报告已验证恢复");
            axs_cachekeeper_network_require(!axs_cachekeeper_configure_network_cache(NO),@"重复关闭不能清除未知来源状态");
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES) && !axs_cachekeeper_configure_network_cache(NO),@"再次开启关闭不能清除未知来源状态");
            unknown.diskCapacity=0;
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && unknown.diskCapacity==0,@"返回后明确的 APP 零请求可解除未确认状态");

            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"未知来源后新请求测试开启限制");
            axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) { cache.diskCapacity=0; return cache; };
            NSURLCache *resolved=axs_cachekeeper_test_create_unknown_cache(fixture,[name stringByAppendingString:@"-resolved"],url,mode);
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && resolved.diskCapacity==0,@"初始化中后续明确零请求可解除未确认状态");

            axs_cachekeeper_test_before_init=^{ axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"关闭状态进入后开启未知来源测试"); };
            axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
                dispatch_semaphore_t completed=dispatch_semaphore_create(0);
                __block BOOL applied=YES;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
                    applied=axs_cachekeeper_configure_network_cache(NO);
                    dispatch_semaphore_signal(completed);
                });
                axs_cachekeeper_network_require(dispatch_semaphore_wait(completed,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0 && !applied,
                    @"其他线程关闭时，活动初始化帧的未知恢复也不能提前报告成功");
                return cache;
            };
            NSURLCache *unknownSwitched=axs_cachekeeper_test_create_unknown_cache(fixture,[name stringByAppendingString:@"-off-on-off"],url,mode);
            axs_cachekeeper_network_require(!axs_cachekeeper_configure_network_cache(NO),@"off-on-off 返回后仍保留未确认恢复");
            unknownSwitched.diskCapacity=33554432;
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO) && unknownSwitched.diskCapacity==33554432,@"明确新容量解除未确认状态，关闭不覆盖新值");

            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"nil 初始化返回测试开启限制");
            axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) { (void)cache; return nil; };
            NSURLCache *missing=axs_cachekeeper_test_create_unknown_cache(fixture,[name stringByAppendingString:@"-nil"],url,mode);
            axs_cachekeeper_network_require(!missing && axs_cachekeeper_configure_network_cache(NO),@"nil 返回移除未知活动帧，不能遗留全局失败");

            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"异常初始化退出测试开启限制");
            __block NSURLCache *failedRetained=nil;
            axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
                // Keep the real receiver alive after unwinding: removal of a
                // failed provisional state must not rely on an autorelease pool.
                failedRetained=cache;
                @throw [NSException exceptionWithName:@"AxsCacheKeeperTestInitializationFailure" reason:@"fixture" userInfo:nil];
            };
            BOOL caught=NO;
            @try { (void)axs_cachekeeper_test_create_unknown_cache(fixture,[name stringByAppendingString:@"-exception"],url,mode); }
            @catch (NSException *exception) { caught=[exception.name isEqual:@"AxsCacheKeeperTestInitializationFailure"]; }
            axs_cachekeeper_network_require(caught && axs_cachekeeper_configure_network_cache(NO),@"异常退出移除未知活动帧，不能遗留全局失败");
            failedRetained.diskCapacity=33554432;
            axs_cachekeeper_network_require(failedRetained.diskCapacity==33554432 && axs_cachekeeper_configure_network_cache(NO),
                @"异常返回后存活接收者的新明确请求必须正常记录，不能保留失败初始化状态");

            for (NSNumber *explicitCapacity in @[@0,@25165824]) {
                axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"异常前明确请求测试开启限制");
                __block NSURLCache *explicitRetained=nil;
                axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
                    explicitRetained=cache;
                    dispatch_semaphore_t requested=dispatch_semaphore_create(0);
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^{
                        cache.diskCapacity=explicitCapacity.unsignedIntegerValue;
                        dispatch_semaphore_signal(requested);
                    });
                    axs_cachekeeper_network_require(dispatch_semaphore_wait(requested,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC))==0,
                        @"真实初始化内另一线程的明确请求必须完成");
                    @throw [NSException exceptionWithName:@"AxsCacheKeeperTestInitializationFailure" reason:@"explicit request survives unwind" userInfo:nil];
                };
                caught=NO;
                @try {(void)axs_cachekeeper_test_create_unknown_cache(fixture,[name stringByAppendingFormat:@"-exception-explicit-%@",explicitCapacity],url,mode);}
                @catch (NSException *exception) {caught=[exception.name isEqual:@"AxsCacheKeeperTestInitializationFailure"];}
                axs_cachekeeper_network_require(caught && axs_cachekeeper_configure_network_cache(NO) &&
                    explicitRetained.diskCapacity==explicitCapacity.unsignedIntegerValue,
                    @"异常只丢弃未完成初始化来源，保留另一线程已发布的明确容量或零请求");
            }

            NSURLCache *existing=axs_cachekeeper_test_create_cache(fixture,[name stringByAppendingString:@"-existing-before-exception"],url);
            existing.diskCapacity=16777216;
            axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(YES),@"独立对象保留测试开启限制");
            __block NSURLCache *nestedRetained=nil;
            axs_cachekeeper_test_after_init=^NSURLCache *(NSURLCache *cache) {
                (void)cache;
                nestedRetained=axs_cachekeeper_test_create_cache(fixture,[name stringByAppendingString:@"-nested-before-exception"],url);
                nestedRetained.diskCapacity=25165824;
                existing.diskCapacity=41943040;
                @throw [NSException exceptionWithName:@"AxsCacheKeeperTestInitializationFailure" reason:@"other cache states survive unwind" userInfo:nil];
            };
            caught=NO;
            @try {(void)axs_cachekeeper_test_create_unknown_cache(fixture,[name stringByAppendingString:@"-exception-preserves-others"],url,mode);}
            @catch (NSException *exception) {caught=[exception.name isEqual:@"AxsCacheKeeperTestInitializationFailure"];}
            axs_cachekeeper_network_require(caught && axs_cachekeeper_configure_network_cache(NO) &&
                existing.diskCapacity==41943040 && nestedRetained.diskCapacity==25165824,
                @"外层初始化异常不得清除已存在对象的新请求或独立成功嵌套对象");
        }
        axs_cachekeeper_test_observe_network=NO;
    }
    axs_cachekeeper_test_after_init=nil;
    axs_cachekeeper_test_before_init=nil;
    [axs_cachekeeper_test_network_calls removeAllObjects];
    axs_cachekeeper_network_require(axs_cachekeeper_configure_network_cache(NO),@"测试退出关闭限制");
    axs_cachekeeper_run_network_mode_tests(fixture);
    puts("PASS: NSURLCache real initializer boundary, restoration, latest requests and concurrent toggle");
}
