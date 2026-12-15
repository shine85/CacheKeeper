#import "AxsCacheKeeperNetworkVerification.h"
#import "../../AxsCacheKeeperNetworkCache.h"
#import <substrate.h>
#import <TargetConditionals.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#if __has_feature(ptrauth_calls)
#include <ptrauth.h>
#endif

#ifndef AXS_CACHEKEEPER_VERIFY_SOURCE
#define AXS_CACHEKEEPER_VERIFY_SOURCE "unrecorded"
#endif
#ifndef AXS_CACHEKEEPER_VERIFY_VERSION
#define AXS_CACHEKEEPER_VERIFY_VERSION "unrecorded"
#endif
#if TARGET_OS_IPHONE && defined(AXS_CACHEKEEPER_VERIFY_TEST_SHIM)
#error The device verifier must use the system Hook library, never the desktop test shim.
#endif

static const NSUInteger AxsCacheKeeperVerificationCapacity=8*1024*1024;
static const NSUInteger AxsCacheKeeperVerificationPayloadBytes=128*1024;
static NSString *const AxsCacheKeeperVerificationFailure=@"AxsCacheKeeperVerificationFailure";

static void axs_cachekeeper_verify_require(BOOL condition,NSString *reason) {
    if (!condition) @throw [NSException exceptionWithName:AxsCacheKeeperVerificationFailure reason:reason userInfo:nil];
}
static NSString *axs_cachekeeper_verify_architecture(void) {
#if defined(__arm64e__)
    return @"arm64e";
#elif defined(__aarch64__) || defined(__arm64__)
    return @"arm64";
#elif defined(__x86_64__)
    return @"x86_64";
#else
    return @"unsupported";
#endif
}
static NSString *axs_cachekeeper_verify_platform(void) {
#if TARGET_OS_IPHONE
    return @"ios";
#else
    return @"macos";
#endif
}
static NSString *axs_cachekeeper_verify_scope(void) {
#if defined(AXS_CACHEKEEPER_VERIFY_TEST_SHIM)
    return @"macos-algorithm-shim";
#else
    return @"ios-system-hook";
#endif
}
static NSString *axs_cachekeeper_verify_process_token(void) {
    static NSString *token;static dispatch_once_t once;
    dispatch_once(&once,^{ token=NSUUID.UUID.UUIDString; });
    return token;
}
static const void *axs_cachekeeper_verify_function_address(const void *address) {
#if __has_feature(ptrauth_calls)
    return ptrauth_strip(address,ptrauth_key_function_pointer);
#else
    return address;
#endif
}
static NSArray *axs_cachekeeper_verify_unhooked_methods(void) {
    NSMutableArray *evidence=[NSMutableArray array];
    for (NSString *name in @[@"initWithMemoryCapacity:diskCapacity:diskPath:",
        @"initWithMemoryCapacity:diskCapacity:directoryURL:",@"setDiskCapacity:",
        @"storeCachedResponse:forRequest:",@"storeCachedResponse:forDataTask:"]) {
        Method method=class_getInstanceMethod(NSURLCache.class,NSSelectorFromString(name));
        axs_cachekeeper_verify_require(method!=NULL,@"system-cache-selector-unavailable");
        IMP implementation=method_getImplementation(method);
        const void *address=axs_cachekeeper_verify_function_address((const void *)implementation);
        Dl_info source={0};
        axs_cachekeeper_verify_require(dladdr(address,&source)!=0 && source.dli_fname,@"system-cache-implementation-unresolved");
        NSString *image=[NSString stringWithUTF8String:source.dli_fname];
        axs_cachekeeper_verify_require([image hasPrefix:@"/System/Library/"] || [image hasPrefix:@"/usr/lib/"],@"system-cache-already-interposed");
        [evidence addObject:@{@"selector":name,@"image":image.lastPathComponent}];
    }
    return evidence;
}
static BOOL axs_cachekeeper_verify_revision_valid(NSString *value) {
    return value.length==40 && [value rangeOfCharacterFromSet:
        [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location==NSNotFound;
}
static NSString *axs_cachekeeper_verify_root(NSString *input) {
    axs_cachekeeper_verify_require([input isKindOfClass:NSString.class] && input.isAbsolutePath &&
        [input rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound,@"invalid-fixture-root");
    // Reject traversal before standardization can resolve away a symlinked
    // ancestor. Validation must inspect the path the caller actually supplied.
    for (NSString *part in [input componentsSeparatedByString:@"/"])
        axs_cachekeeper_verify_require(![part isEqual:@"."] && ![part isEqual:@".."],@"fixture-root-traversal");
    NSString *path=input.stringByStandardizingPath;
    axs_cachekeeper_verify_require([path.lastPathComponent hasPrefix:@"cachekeeper-verify-"] &&
        path.lastPathComponent.length>19,@"fixture-root-not-dedicated");
    struct stat metadata;
    axs_cachekeeper_verify_require(lstat(path.fileSystemRepresentation,&metadata)==0 && S_ISDIR(metadata.st_mode),@"fixture-root-not-directory-or-symlink");
    axs_cachekeeper_verify_require(metadata.st_uid==geteuid() && !(metadata.st_mode&0077),@"fixture-root-owner-or-mode");
    // Darwin's documented /var and /tmp aliases are canonicalized. Any other
    // symlink in the supplied path is rejected before Foundation receives it.
    NSString *cursor=@"/";
    for (NSString *part in path.pathComponents) {
        if ([part isEqual:@"/"]) continue;
        cursor=[cursor stringByAppendingPathComponent:part];
        axs_cachekeeper_verify_require(lstat(cursor.fileSystemRepresentation,&metadata)==0,@"fixture-ancestor-unreadable");
        if (S_ISLNK(metadata.st_mode)) {
            axs_cachekeeper_verify_require([cursor isEqual:@"/var"] || [cursor isEqual:@"/tmp"],@"fixture-ancestor-symlink");
        }
    }
    char resolved[PATH_MAX];
    axs_cachekeeper_verify_require(realpath(path.fileSystemRepresentation,resolved)!=NULL,@"fixture-root-resolution-failed");
    return [NSString stringWithUTF8String:resolved];
}
static void axs_cachekeeper_verify_tree(NSString *root) {
    __block BOOL readFailed=NO;
    NSDirectoryEnumerator *files=[[NSFileManager defaultManager] enumeratorAtURL:[NSURL fileURLWithPath:root isDirectory:YES]
        includingPropertiesForKeys:nil options:0 errorHandler:^BOOL(NSURL *url,NSError *error) {
            (void)url;(void)error;readFailed=YES;return NO;
        }];
    axs_cachekeeper_verify_require(files!=nil,@"fixture-tree-unreadable");
    NSUInteger count=0;
    for (NSURL *file in files) {
        struct stat metadata;
        axs_cachekeeper_verify_require(++count<=4096,@"fixture-tree-entry-limit");
        axs_cachekeeper_verify_require(lstat(file.fileSystemRepresentation,&metadata)==0 &&
            !S_ISLNK(metadata.st_mode) && (S_ISREG(metadata.st_mode)||S_ISDIR(metadata.st_mode)) &&
            metadata.st_uid==geteuid() && (!S_ISREG(metadata.st_mode) || metadata.st_nlink==1),@"fixture-tree-unsafe-entry");
    }
    axs_cachekeeper_verify_require(!readFailed,@"fixture-tree-unreadable");
}
static NSDictionary *axs_cachekeeper_verify_read_json(int rootFD,NSString *name) {
    int file=openat(rootFD,name.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    axs_cachekeeper_verify_require(file>=0,@"prerequisite-read-failed");
    NSMutableData *data=[NSMutableData data];struct stat metadata;
    @try {
        axs_cachekeeper_verify_require(fstat(file,&metadata)==0 && S_ISREG(metadata.st_mode) &&
            metadata.st_uid==geteuid() && metadata.st_size>0 && metadata.st_size<=1024*1024,@"prerequisite-file-invalid");
        unsigned char buffer[4096];ssize_t count;
        while ((count=read(file,buffer,sizeof(buffer)))!=0) {
            if (count<0 && errno==EINTR) continue;
            axs_cachekeeper_verify_require(count>0 && data.length+(NSUInteger)count<=1024*1024,@"prerequisite-read-failed");
            [data appendBytes:buffer length:(NSUInteger)count];
        }
    } @finally { close(file); }
    NSError *error=nil;id result=[NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    axs_cachekeeper_verify_require(!error && [result isKindOfClass:NSDictionary.class],@"prerequisite-json-invalid");
    return result;
}
static BOOL axs_cachekeeper_verify_write_json(int rootFD,NSString *name,NSDictionary *value) {
    NSError *error=nil;NSData *data=[NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:&error];
    if (!data || error) return NO;
    NSString *temporary=[NSString stringWithFormat:@".result-%@.pending",NSUUID.UUID.UUIDString];
    int file=openat(rootFD,temporary.fileSystemRepresentation,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    if (file<0) return NO;
    NSUInteger offset=0;BOOL success=YES;
    while (offset<data.length) {
        ssize_t count=write(file,(const unsigned char *)data.bytes+offset,data.length-offset);
        if (count<0 && errno==EINTR) continue;
        if (count<=0) { success=NO;break; }
        offset+=(NSUInteger)count;
    }
    if (success && fsync(file)) success=NO;
    if (close(file)) success=NO;
    // linkat publishes a complete file atomically and refuses an existing name.
    // Only this call's newly created temporary leaf is ever removed.
    if (success && linkat(rootFD,temporary.fileSystemRepresentation,rootFD,name.fileSystemRepresentation,0)) success=NO;
    if (unlinkat(rootFD,temporary.fileSystemRepresentation,0)) success=NO;
    return success;
}
static NSArray<NSString *> *axs_cachekeeper_verify_identity_keys(void) {
    return @[@"sourceRevision",@"toolVersion",@"platform",@"architecture",@"systemVersion",@"initializer",@"evidenceScope"];
}
static void axs_cachekeeper_verify_identity(NSDictionary *saved,NSDictionary *current) {
    axs_cachekeeper_verify_require([saved[@"schemaVersion"] isEqual:@1] &&
        [saved[@"uid"] isEqual:current[@"uid"]],@"prerequisite-identity-mismatch");
    for (NSString *key in axs_cachekeeper_verify_identity_keys())
        axs_cachekeeper_verify_require([saved[key] isKindOfClass:NSString.class] && [saved[key] isEqual:current[key]],@"prerequisite-identity-mismatch");
}
static NSDictionary *axs_cachekeeper_verify_prerequisite(int rootFD,NSString *phase,NSDictionary *current) {
    NSDictionary *saved=axs_cachekeeper_verify_read_json(rootFD,[NSString stringWithFormat:@"phase-%@.json",phase]);
    axs_cachekeeper_verify_identity(saved,current);
    axs_cachekeeper_verify_require([saved[@"state"] isEqual:@"passed"] && [saved[@"phase"] isEqual:phase] &&
        [saved[@"fixtureIdentity"] isEqual:current[@"fixtureIdentity"]],@"prerequisite-not-passed");
    axs_cachekeeper_verify_require([saved[@"processIdentity"] isKindOfClass:NSString.class] &&
        ![saved[@"processIdentity"] isEqual:current[@"processIdentity"]],@"fresh-process-required");
    NSArray *observations=saved[@"observations"];
    axs_cachekeeper_verify_require([observations isKindOfClass:NSArray.class] &&
        observations.count==([phase isEqual:@"producer"] ? 6 : 2),@"prerequisite-observations-invalid");
    NSMutableSet *pairs=[NSMutableSet set];NSMutableDictionary *objects=[NSMutableDictionary dictionary];
    NSArray *stages=[phase isEqual:@"producer"] ? @[@"allowed",@"restricted",@"restored"] : @[@"control"];
    for (id value in observations) {
        axs_cachekeeper_verify_require([value isKindOfClass:NSDictionary.class],@"prerequisite-observations-invalid");
        NSDictionary *observation=value;
        axs_cachekeeper_verify_require([observation[@"outcome"] isEqual:@"hit"] &&
            [observation[@"payloadBytes"] isKindOfClass:NSNumber.class] &&
            [observation[@"payloadBytes"] isEqual:@(AxsCacheKeeperVerificationPayloadBytes)] &&
            [observation[@"readCompleted"] isEqual:@YES] &&
            [@[@"request",@"task"] containsObject:observation[@"entry"] ?: @""] &&
            [stages containsObject:observation[@"stage"] ?: @""] &&
            [observation[@"objectIdentity"] isKindOfClass:NSString.class] &&
            [observation[@"objectIdentity"] hasPrefix:[saved[@"processIdentity"] stringByAppendingString:@":"]],@"prerequisite-observations-invalid");
        NSString *entry=observation[@"entry"],*identity=observation[@"objectIdentity"];
        NSString *pair=[NSString stringWithFormat:@"%@/%@",entry,observation[@"stage"]];
        axs_cachekeeper_verify_require(![pairs containsObject:pair] && (!objects[entry] || [objects[entry] isEqual:identity]),@"prerequisite-same-object-invalid");
        [pairs addObject:pair];objects[entry]=identity;
    }
    if ([phase isEqual:@"control-producer"]) {
        NSArray *controls=saved[@"unhookedMemoryControls"];
        axs_cachekeeper_verify_require([controls isKindOfClass:NSArray.class] && controls.count==2,@"prerequisite-memory-control-invalid");
        NSMutableSet *entries=[NSMutableSet set];
        for (id value in controls) {
            axs_cachekeeper_verify_require([value isKindOfClass:NSDictionary.class],@"prerequisite-memory-control-invalid");
            NSDictionary *observation=value;NSString *entry=observation[@"entry"];
            axs_cachekeeper_verify_require([@[@"request",@"task"] containsObject:entry ?: @""] && ![entries containsObject:entry] &&
                [observation[@"outcome"] isEqual:@"hit"] && [observation[@"readCompleted"] isEqual:@YES] &&
                [observation[@"payloadBytes"] isEqual:@(AxsCacheKeeperVerificationPayloadBytes)] &&
                [observation[@"stage"] isEqual:@"memory-control"] &&
                [observation[@"objectIdentity"] isEqual:objects[entry]],@"prerequisite-memory-control-invalid");
            [entries addObject:entry];
        }
    }
    return saved;
}
static NSURLCache *axs_cachekeeper_verify_cache(NSString *root,NSString *name,NSString *kind,BOOL create,int rootFD) {
    if (create) axs_cachekeeper_verify_require(mkdirat(rootFD,name.fileSystemRepresentation,0700)==0,@"fixture-cache-creation-failed");
    struct stat metadata;
    axs_cachekeeper_verify_require(fstatat(rootFD,name.fileSystemRepresentation,&metadata,AT_SYMLINK_NOFOLLOW)==0 &&
        S_ISDIR(metadata.st_mode) && metadata.st_uid==geteuid(),@"fixture-cache-invalid");
    NSString *path=[root stringByAppendingPathComponent:name];
    NSURLCache *cache=[kind isEqual:@"url"] ?
        [[NSURLCache alloc] initWithMemoryCapacity:AxsCacheKeeperVerificationCapacity diskCapacity:AxsCacheKeeperVerificationCapacity directoryURL:[NSURL fileURLWithPath:path isDirectory:YES]] :
        [[NSURLCache alloc] initWithMemoryCapacity:AxsCacheKeeperVerificationCapacity diskCapacity:AxsCacheKeeperVerificationCapacity diskPath:path];
    axs_cachekeeper_verify_require(cache!=nil,@"fixture-cache-unavailable");
    return cache;
}
static NSData *axs_cachekeeper_verify_payload(void) {
    NSMutableData *data=[NSMutableData dataWithLength:AxsCacheKeeperVerificationPayloadBytes];
    for (NSUInteger i=0;i<data.length;i++) ((unsigned char *)data.mutableBytes)[i]=(unsigned char)((i*73+19)%251);
    return data;
}
static NSURLRequest *axs_cachekeeper_verify_request(NSString *fixture,NSString *name) {
    return [NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://cachekeeper-fixture.invalid/%@/%@",fixture,name]]];
}
static NSCachedURLResponse *axs_cachekeeper_verify_response(NSURLRequest *request,NSString *name,NSURLCacheStoragePolicy policy) {
    NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
        headerFields:@{@"Cache-Control":@"public, max-age=3600",@"Content-Type":@"application/octet-stream"}];
    return [[NSCachedURLResponse alloc] initWithResponse:response data:axs_cachekeeper_verify_payload()
        userInfo:@{@"fixture":name} storagePolicy:policy];
}
static NSCachedURLResponse *axs_cachekeeper_verify_lookup(NSURLCache *cache,NSURLRequest *request,NSURLSessionDataTask *task) {
    if (!task) return [cache cachedResponseForRequest:request];
    dispatch_semaphore_t completion=dispatch_semaphore_create(0);NSObject *lock=[NSObject new];
    __block NSCachedURLResponse *found=nil;
    [cache getCachedResponseForDataTask:task completionHandler:^(NSCachedURLResponse *response) {
        @synchronized(lock) { found=response; }
        dispatch_semaphore_signal(completion);
    }];
    axs_cachekeeper_verify_require(dispatch_semaphore_wait(completion,dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC))==0,@"task-read-timeout");
    @synchronized(lock) { return found; }
}
static NSDictionary *axs_cachekeeper_verify_entry(NSURLCache *cache,NSString *fixture,NSString *entry,
    NSString *stage,NSDictionary<NSString *,NSURLSessionDataTask *> *tasks,BOOL write,BOOL expectedHit,NSURLCacheStoragePolicy policy) {
    NSString *name=[NSString stringWithFormat:@"%@-%@",entry,stage];
    NSURLRequest *request=axs_cachekeeper_verify_request(fixture,name);
    NSURLSessionDataTask *task=nil;
    if ([entry isEqual:@"task"]) {
        task=tasks[stage];
        axs_cachekeeper_verify_require(task && task.state==NSURLSessionTaskStateSuspended &&
            [task.currentRequest.URL isEqual:request.URL],@"task-current-request-unavailable");
    }
    if (write) {
        NSCachedURLResponse *response=axs_cachekeeper_verify_response(request,name,policy);
        if (task) [cache storeCachedResponse:response forDataTask:task];
        else [cache storeCachedResponse:response forRequest:request];
    }
    NSCachedURLResponse *saved=nil;NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+3;
    do {
        saved=axs_cachekeeper_verify_lookup(cache,request,task);
        if (saved || !expectedHit) break;
        [NSThread sleepForTimeInterval:0.02];
    } while (NSProcessInfo.processInfo.systemUptime<deadline);
    axs_cachekeeper_verify_require(expectedHit ? saved!=nil : saved==nil,
        expectedHit ? @"expected-cache-hit-missing" : @"restricted-response-persisted");
    if (saved) {
        axs_cachekeeper_verify_require([saved.data isEqual:axs_cachekeeper_verify_payload()] &&
            [saved.userInfo[@"fixture"] isEqual:name] && [saved.response isKindOfClass:NSHTTPURLResponse.class],@"response-payload-or-metadata-mismatch");
        NSHTTPURLResponse *http=(NSHTTPURLResponse *)saved.response;
        axs_cachekeeper_verify_require(http.statusCode==200 && [http.URL isEqual:request.URL] &&
            [http.allHeaderFields[@"Content-Type"] isEqual:@"application/octet-stream"],@"response-public-fields-mismatch");
    }
    return @{@"entry":entry,@"stage":stage,@"outcome":saved ? @"hit" : @"miss",
        @"payloadBytes":@(saved.data.length),@"objectIdentity":[NSString stringWithFormat:@"%@:%p",axs_cachekeeper_verify_process_token(),(__bridge void *)cache],
        @"storagePolicy":saved ? @(saved.storagePolicy) : NSNull.null,
        @"readCompleted":@YES,@"taskResumed":@NO};
}

static NSMutableDictionary *axs_cachekeeper_verify_result(NSString *phase,NSString *initializerKind) {
    return [@{@"schemaVersion":@1,@"state":@"failed",@"phase":phase ?: @"",
        @"initializer":initializerKind ?: @"",@"sourceRevision":@AXS_CACHEKEEPER_VERIFY_SOURCE,
        @"toolVersion":@AXS_CACHEKEEPER_VERIFY_VERSION,@"platform":axs_cachekeeper_verify_platform(),
        @"architecture":axs_cachekeeper_verify_architecture(),@"systemVersion":NSProcessInfo.processInfo.operatingSystemVersionString,
        @"evidenceScope":axs_cachekeeper_verify_scope(),@"processIdentity":axs_cachekeeper_verify_process_token(),
        @"pid":@(getpid()),@"uid":@(geteuid()),@"memoryCapacityBytes":@(AxsCacheKeeperVerificationCapacity),
        @"diskCapacityBytes":@(AxsCacheKeeperVerificationCapacity),@"fixturePayloadBytes":@(AxsCacheKeeperVerificationPayloadBytes),
        @"observations":[NSMutableArray array],@"productionHooksRequested":@NO,@"networkRequestsSent":@0} mutableCopy];
}
NSDictionary *axs_cachekeeper_verify_cli_rejection(NSString *phase,NSString *initializerKind,NSString *reason) {
    NSMutableDictionary *result=axs_cachekeeper_verify_result(phase,initializerKind);
    result[@"reason"]=reason;return [result copy];
}
NSDictionary *axs_cachekeeper_verify_network(NSString *fixtureRoot,NSString *phase,NSString *initializerKind) {
    NSMutableDictionary *result=axs_cachekeeper_verify_result(phase,initializerKind);
    int rootFD=-1;BOOL mayPublish=NO,enabled=NO;NSString *reportName=nil;
    NSURLSession *session=nil;NSURLCache *shared=nil;
    @try {
        axs_cachekeeper_verify_require([@[@"control-producer",@"control-verifier",@"producer",@"verifier"] containsObject:phase ?: @""],@"invalid-phase");
        axs_cachekeeper_verify_require([@[@"path",@"url"] containsObject:initializerKind ?: @""],@"invalid-initializer");
        axs_cachekeeper_verify_require(axs_cachekeeper_verify_revision_valid(result[@"sourceRevision"]) &&
            ![result[@"toolVersion"] isEqual:@"unrecorded"],@"build-identity-unavailable");
        NSString *root=axs_cachekeeper_verify_root(fixtureRoot);
        rootFD=open(root.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
        axs_cachekeeper_verify_require(rootFD>=0,@"fixture-root-open-failed");
        reportName=[NSString stringWithFormat:@"phase-%@.json",phase];
        struct stat metadata;
        axs_cachekeeper_verify_require(fstatat(rootFD,reportName.fileSystemRepresentation,&metadata,AT_SYMLINK_NOFOLLOW)!=0 && errno==ENOENT,@"phase-already-recorded");
        NSError *error=nil;NSArray *children=[[NSFileManager defaultManager] contentsOfDirectoryAtPath:root error:&error];
        axs_cachekeeper_verify_require(children && !error,@"fixture-root-list-failed");
        if ([phase isEqual:@"control-producer"]) {
            axs_cachekeeper_verify_require(children.count==0,@"fixture-root-not-empty");
            result[@"fixtureIdentity"]=NSUUID.UUID.UUIDString;
            NSMutableDictionary *owner=[result mutableCopy];owner[@"state"]=@"owned";
            axs_cachekeeper_verify_require(axs_cachekeeper_verify_write_json(rootFD,@"owner.json",owner),@"fixture-owner-write-failed");
            mayPublish=YES;
        } else {
            NSDictionary *owner=axs_cachekeeper_verify_read_json(rootFD,@"owner.json");
            axs_cachekeeper_verify_identity(owner,result);
            axs_cachekeeper_verify_require([owner[@"state"] isEqual:@"owned"] && [owner[@"fixtureIdentity"] isKindOfClass:NSString.class] &&
                [[NSUUID alloc] initWithUUIDString:owner[@"fixtureIdentity"]]!=nil,@"fixture-owner-invalid");
            result[@"fixtureIdentity"]=owner[@"fixtureIdentity"];mayPublish=YES;
            NSSet *allowed=[NSSet setWithArray:@[@"owner.json",@"control-request",@"control-task",@"main-request",@"main-task",@"shared",
                @"phase-control-producer.json",@"phase-control-verifier.json",@"phase-producer.json",@"phase-verifier.json"]];
            for (NSString *name in children) axs_cachekeeper_verify_require([allowed containsObject:name],@"fixture-root-unknown-content");
        }
        axs_cachekeeper_verify_tree(root);
        if (![phase isEqual:@"control-producer"]) (void)axs_cachekeeper_verify_prerequisite(rootFD,@"control-producer",result);
        if ([phase isEqual:@"producer"] || [phase isEqual:@"verifier"])
            (void)axs_cachekeeper_verify_prerequisite(rootFD,@"control-verifier",result);
        if ([phase isEqual:@"verifier"]) {
            NSDictionary *producer=axs_cachekeeper_verify_prerequisite(rootFD,@"producer",result);
            result[@"producerProcessIdentity"]=producer[@"processIdentity"];
        }
        result[@"unhookedMethods"]=axs_cachekeeper_verify_unhooked_methods();
        BOOL producing=[phase isEqual:@"producer"] || [phase isEqual:@"control-producer"];
        BOOL control=[phase hasPrefix:@"control-"];
        NSString *prefix=control ? @"control" : @"main";
        NSMutableDictionary *caches=[NSMutableDictionary dictionary];
        for (NSString *entry in @[@"request",@"task"]) caches[entry]=axs_cachekeeper_verify_cache(root,
            [NSString stringWithFormat:@"%@-%@",prefix,entry],initializerKind,producing,rootFD);
        if (producing && !control) {
            shared=axs_cachekeeper_verify_cache(root,@"shared",initializerKind,YES,rootFD);
            [NSURLCache setSharedURLCache:shared];
        }
        // 会话配置本身可能创建额外的临时缓存。所有任务在首次启用前创建，
        // 只向自有缓存直接读写，整个切换期间保持挂起，退出时统一取消。
        NSArray *stages=control ? (producing ? @[@"control",@"memory-control"] : @[@"control"]) :
            @[@"allowed",@"restricted",@"restored"];
        NSURLSessionConfiguration *configuration=NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.URLCache=caches[@"task"];
        session=[NSURLSession sessionWithConfiguration:configuration];
        NSMutableDictionary<NSString *,NSURLSessionDataTask *> *tasks=[NSMutableDictionary dictionary];
        for (NSString *stage in stages) {
            NSURLRequest *request=axs_cachekeeper_verify_request(result[@"fixtureIdentity"],[@"task-" stringByAppendingString:stage]);
            NSURLSessionDataTask *task=[session dataTaskWithRequest:request];
            axs_cachekeeper_verify_require(task!=nil,@"task-current-request-unavailable");
            tasks[stage]=task;
        }
        NSMutableArray *observations=result[@"observations"];
        if (control) {
            for (NSString *entry in @[@"request",@"task"]) [observations addObject:
                axs_cachekeeper_verify_entry(caches[entry],result[@"fixtureIdentity"],entry,@"control",tasks,producing,YES,NSURLCacheStorageAllowed)];
            if (producing) {
                NSMutableArray *memoryControls=[NSMutableArray array];result[@"unhookedMemoryControls"]=memoryControls;
                for (NSString *entry in @[@"request",@"task"]) [memoryControls addObject:
                    axs_cachekeeper_verify_entry(caches[entry],result[@"fixtureIdentity"],entry,@"memory-control",tasks,YES,YES,NSURLCacheStorageAllowedInMemoryOnly)];
            }
        } else if (producing) {
#if !defined(AXS_CACHEKEEPER_VERIFY_TEST_SHIM)
            Dl_info hook={0},own={0};
            axs_cachekeeper_verify_require(dladdr(axs_cachekeeper_verify_function_address((const void *)&MSHookMessageEx),&hook)!=0 && hook.dli_fname!=NULL &&
                dladdr(axs_cachekeeper_verify_function_address((const void *)&axs_cachekeeper_verify_network),&own)!=0 && hook.dli_fbase!=own.dli_fbase,@"system-hook-dependency-unavailable");
            result[@"hookLibrary"]=[[NSString stringWithUTF8String:hook.dli_fname] lastPathComponent];
#endif
            NSMutableDictionary *capacities=[NSMutableDictionary dictionary];result[@"sharedDiskCapacity"]=capacities;
            for (NSString *stage in stages) {
                if ([stage isEqual:@"restricted"]) {
                    result[@"productionHooksRequested"]=@YES;enabled=YES;
                    BOOL applied=axs_cachekeeper_configure_network_cache(YES);
                    if (!applied) result[@"enableEvidence"]=axs_cachekeeper_network_capacity_evidence(shared);
                    axs_cachekeeper_verify_require(applied,@"production-hook-enable-failed");
                } else if ([stage isEqual:@"restored"]) {
                    BOOL restored=axs_cachekeeper_configure_network_cache(NO);
                    result[@"disableEvidence"]=axs_cachekeeper_network_capacity_evidence(shared);
                    axs_cachekeeper_verify_require(restored,@"production-hook-disable-failed");
                }
                NSUInteger actual=shared.diskCapacity;
                capacities[stage]=@(actual);
                NSUInteger expected=[stage isEqual:@"restricted"] ? 0 : AxsCacheKeeperVerificationCapacity;
                axs_cachekeeper_verify_require(NSURLCache.sharedURLCache==shared && actual==expected,@"shared-capacity-mismatch");
                if ([stage isEqual:@"restored"]) enabled=NO;
                for (NSString *entry in @[@"request",@"task"]) [observations addObject:
                    axs_cachekeeper_verify_entry(caches[entry],result[@"fixtureIdentity"],entry,stage,tasks,YES,YES,NSURLCacheStorageAllowed)];
            }
        } else {
            for (NSString *entry in @[@"request",@"task"]) {
                // Positive reads open and validate the same persisted database
                // before the negative lookup can count as an actual absence.
                NSDictionary *allowed=axs_cachekeeper_verify_entry(caches[entry],result[@"fixtureIdentity"],entry,@"allowed",tasks,NO,YES,NSURLCacheStorageAllowed);
                NSDictionary *restored=axs_cachekeeper_verify_entry(caches[entry],result[@"fixtureIdentity"],entry,@"restored",tasks,NO,YES,NSURLCacheStorageAllowed);
                NSDictionary *restricted=axs_cachekeeper_verify_entry(caches[entry],result[@"fixtureIdentity"],entry,@"restricted",tasks,NO,NO,NSURLCacheStorageAllowed);
                [observations addObjectsFromArray:@[allowed,restricted,restored]];
            }
        }
        // Delay is only a persistence opportunity; the next process's positive
        // read is the oracle. A missing positive is failure, never assumed flush.
        if (producing) [NSThread sleepForTimeInterval:1];
        result[@"state"]=@"passed";
    } @catch (NSException *exception) {
        result[@"state"]=@"failed";
        result[@"reason"]=[exception.name isEqual:AxsCacheKeeperVerificationFailure] ? (exception.reason ?: @"verification-failed") : @"foundation-exception";
        if (![exception.name isEqual:AxsCacheKeeperVerificationFailure]) result[@"exceptionName"]=exception.name ?: @"unknown";
    } @finally {
        if (enabled) {
            @try { result[@"failureCleanupDisabled"]=@(axs_cachekeeper_configure_network_cache(NO)); }
            @catch (NSException *exception) { (void)exception;result[@"failureCleanupDisabled"]=@NO; }
            result[@"cleanupEvidence"]=axs_cachekeeper_network_capacity_evidence(shared);
        }
        [session invalidateAndCancel];
    }
    if (mayPublish && !axs_cachekeeper_verify_write_json(rootFD,reportName,result)) {
        result[@"state"]=@"failed";result[@"reason"]=@"result-publication-failed";
    }
    if (rootFD>=0) close(rootFD);
    return [result copy];
}
