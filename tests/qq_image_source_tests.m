#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <sys/mman.h>
#import <objc/runtime.h>
static NSString *axs_qq_fixture_home;
static NSString *axs_qq_test_home(void) {return axs_qq_fixture_home;}
static BOOL axs_qq_diagnostic_lookup;
static Class axs_qq_diagnostic_owner;
static BOOL axs_qq_test_restricted(id owner);
static Class axs_qq_test_class(const char *name) {
 if (axs_qq_diagnostic_lookup && !strcmp(name,"SDImageCache")) return axs_qq_diagnostic_owner;
 return objc_getClass(name);
}
#define NSHomeDirectory axs_qq_test_home
#define objc_getClass axs_qq_test_class
#import "../AxsCacheKeeperQQImageSource.m"
#undef objc_getClass
#undef NSHomeDirectory
#import "../AxsCacheKeeperImageDiscovery.h"
#import "../AxsCacheKeeperImageCache.m"
static BOOL axs_qq_test_restricted(id owner) {
 return ((AxsCacheKeeperImageBinding *)objc_getAssociatedObject(owner,AxsCacheKeeperImageBindingKey)).restricted;
}

static void ck(BOOL ok,const char *message) {if (!ok) {fprintf(stderr,"FAIL: qq-source: %s\n",message);exit(1);}}
static NSUInteger axs_qq_foreign_length_calls;
static NSUInteger axs_qq_foreign_length(id object,SEL selector) {(void)object;(void)selector;axs_qq_foreign_length_calls++;return 131072;}
@interface AxsCacheKeeperQQForeignData : NSData @end
@implementation AxsCacheKeeperQQForeignData
- (NSUInteger)length {axs_qq_foreign_length_calls++;return 131072;}
- (const void *)bytes {return NULL;}
@end
static void axs_qq_shape_evidence(id value,SEL first,SEL second,const char *label) {
 Class cls=object_getClass(value);Dl_info owner={0},one={0},two={0};
 dladdr((__bridge const void *)cls,&owner);
 dladdr(AxsCacheKeeperImageLegacyCodeAddress((const void *)class_getMethodImplementation(cls,first)),&one);
 if (second) dladdr(AxsCacheKeeperImageLegacyCodeAddress((const void *)class_getMethodImplementation(cls,second)),&two);
 fprintf(stderr,"QQ_SHAPE %s class=%s owner=%s first=%s second=%s anchorsEqual=%d\n",label,class_getName(cls),
  owner.dli_fname ?: "unknown",one.dli_fname ?: "unknown",two.dli_fname ?: "none",
  axs_cachekeeper_qq_foundation_base==axs_cachekeeper_qq_corefoundation_base);
}
static id seenImage,seenKey;
static NSUInteger writes,clears;
static BOOL throwClear,failClear;
static void (^afterWriteDecision)(void);
static atomic_uint observedOwners;
static AxsCacheKeeperImageCache *engine;
@interface AxsCacheKeeperQQRefreshFixture : AxsCacheKeeperImageCache @end
@implementation AxsCacheKeeperQQRefreshFixture
- (void)startObserving {self.supported=YES;}
@end
@interface AxsCacheKeeperQQDiagnosticBundle : NSBundle
@property(nonatomic,copy) NSString *version;
@end
@implementation AxsCacheKeeperQQDiagnosticBundle
- (NSString *)bundleIdentifier {return @"com.tencent.mqq";}
- (id)objectForInfoDictionaryKey:(NSString *)key {
 if ([key isEqual:@"CFBundleShortVersionString"]) return self.version;
 if ([key isEqual:@"CFBundleVersion"]) return @"9.3.90.610";
 return nil;
}
- (NSString *)executablePath {return nil;}
@end
@interface AxsCacheKeeperQQMissingMethod : NSObject @end
@implementation AxsCacheKeeperQQMissingMethod @end
@interface AxsCacheKeeperQQWrongSignature : NSObject
- (BOOL)cachePathForKey:(id)key;
@end
@implementation AxsCacheKeeperQQWrongSignature
- (BOOL)cachePathForKey:(id)key {(void)key;return NO;}
@end
@interface AxsCacheKeeperQQThrowingArray : NSArray @end
@implementation AxsCacheKeeperQQThrowingArray
- (NSUInteger)count {[NSException raise:@"fixtureArray" format:@"count must retain original exception"];return 0;}
- (id)objectAtIndex:(NSUInteger)index {(void)index;return nil;}
@end
@interface AxsCacheKeeperQQStatefulArray : NSArray
@property(nonatomic,strong) NSArray *values;
@property(nonatomic) NSUInteger countReads,itemReads;
@property(nonatomic) BOOL throwsOnce;
@end
@implementation AxsCacheKeeperQQStatefulArray
- (NSUInteger)count {self.countReads++;if (self.throwsOnce && self.countReads==1) [NSException raise:@"fixtureOnce" format:@"first count access"];return self.values.count;}
- (id)objectAtIndex:(NSUInteger)index {self.itemReads++;return self.values[index];}
@end
@interface AxsCacheKeeperQQFixture : NSObject {
@public
 id memory;
 NSString *root;
 NSOperationQueue *input;
 NSOperationQueue *output;
}
+ (NSString *)imageCachePath;
- (void)syncStoreImage:(NSData *)image forKey:(NSString *)key;
- (void)storeKeyWithDataToDisk:(NSArray *)values;
- (void)clearDisk;
@end
@implementation AxsCacheKeeperQQFixture
+ (NSString *)imageCachePath {return [axs_qq_fixture_home stringByAppendingPathComponent:@"Library/Caches/QMusic/ImageCache"];}
- (instancetype)init {if ((self=[super init])) {memory=[NSMutableDictionary new];root=[self.class imageCachePath];input=[NSOperationQueue new];output=[NSOperationQueue new];input.maxConcurrentOperationCount=1;output.maxConcurrentOperationCount=1;}return self;}
- (NSString *)cachePathForKey:(NSString *)key {return [root stringByAppendingPathComponent:key];}
- (void)syncStoreImage:(NSData *)image forKey:(NSString *)key {seenImage=image;seenKey=key;writes++;ck([image writeToFile:[self cachePathForKey:key] atomically:NO],"fixture original writes real file");}
- (void)storeKeyWithDataToDisk:(NSArray *)values {writes++;NSUInteger count=values.count;id key=values[0];NSData *bytes=count>1 ? values[1] : [memory objectForKey:key];if (!bytes) return;ck([bytes writeToFile:[self cachePathForKey:key] atomically:NO],"async endpoint writes real file");}
- (void)clearDisk {clears++;if (throwClear) [NSException raise:@"fixtureClear" format:@"owned fixture exception"];if (failClear) return;NSFileManager *fm=NSFileManager.defaultManager;ck([fm removeItemAtPath:root error:NULL],"host clear removes fixture root");ck([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL],"host clear recreates fixture root");}
+ (id)sharedImageCache {return nil;}
- (void)storeImage:(id)image forKey:(id)key {(void)image;(void)key;}
- (void)storeImage:(id)image forKey:(id)key toDisk:(BOOL)disk {(void)image;(void)key;(void)disk;}
- (void)storeImage:(id)image imageData:(id)data forKey:(id)key toDisk:(BOOL)disk {
 if (!image || !key) return;[memory setObject:image forKey:key];if (!disk) return;
 NSArray *values=data ? [NSArray arrayWithObjects:key,data,nil] : [NSArray arrayWithObjects:key,nil];
 [input addOperation:[[NSInvocationOperation alloc] initWithTarget:self selector:@selector(storeKeyWithDataToDisk:) object:values]];
}
@end
static void axs_qq_test_discovery_failures(void) {
 Method mainBundle=class_getClassMethod(NSBundle.class,@selector(mainBundle));
 AxsCacheKeeperQQDiagnosticBundle *bundle=[AxsCacheKeeperQQDiagnosticBundle new];bundle.version=@"9.3.91";
 IMP fake=imp_implementationWithBlock(^NSBundle *(id object) {(void)object;return bundle;});
 IMP original=method_setImplementation(mainBundle,fake);axs_qq_diagnostic_lookup=YES;
 @try {
  __block NSUInteger providerCalls=0,publications=0;
  __block NSDictionary *published=nil;
  AxsCacheKeeperImageCache *diagnostic=[[AxsCacheKeeperImageCache alloc] initWithContextProvider:^NSDictionary *{
   providerCalls++;
   return @{@"valid":@YES,@"appState":@{@"enabled":@YES,@"mode":@"prevent"},@"selected":@[],
    @"home":axs_qq_fixture_home,@"bundle":bundle.bundleIdentifier,@"version":bundle.version,
    @"installation":@"",@"reportWritable":@YES};
  } observer:^(NSDictionary *receipt) {published=receipt;publications++;}];
  NSArray *cases=@[@{@"version":@"9.3.91",@"owner":NSNull.null,@"failure":@"hostIdentity",@"stage":@"source",@"word":@"版本"},
   @{@"version":@"9.3.90",@"owner":NSNull.null,@"failure":@"missingClass",@"stage":@"classes",@"word":@"缓存类"},
   @{@"version":@"9.3.90",@"owner":AxsCacheKeeperQQMissingMethod.class,@"failure":@"missingMethod",@"stage":@"method",@"word":@"接口缺失"},
   @{@"version":@"9.3.90",@"owner":AxsCacheKeeperQQWrongSignature.class,@"failure":@"signature",@"stage":@"method",@"word":@"签名"},
   @{@"version":@"9.3.90",@"owner":AxsCacheKeeperQQFixture.class,@"failure":@"methodBody",@"stage":@"method",@"word":@"实现指纹"}];
  for (NSDictionary *test in cases) {
   bundle.version=test[@"version"];axs_qq_diagnostic_owner=test[@"owner"]==NSNull.null ? Nil : test[@"owner"];
   NSDictionary *source=[AxsCacheKeeperQQImageSource prepare];
   ck([source[@"failure"] isEqual:test[@"failure"]] && [source[@"stage"] isEqual:test[@"stage"]],"real QQ preparation preserves first failing boundary");
   NSUInteger previousCalls=providerCalls,previousPublications=publications;published=nil;
   dispatch_semaphore_t refreshed=dispatch_semaphore_create(0);
   [diagnostic refreshWithCompletion:^{dispatch_semaphore_signal(refreshed);}];
   ck(!dispatch_semaphore_wait(refreshed,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"QQ diagnostic refresh completes within fixture deadline");
   // startObserving also queues a runtime observation. Drain that publication
   // before reading captured values or changing the next scenario's bundle.
   dispatch_sync(diagnostic.work,^{});
   ck(providerCalls==previousCalls+1 && publications>previousPublications && published && [published isEqual:diagnostic.receipt],
      "configuration refresh consumes provider context and publishes its own current receipt");
   ck(!diagnostic.supported && [diagnostic.discoveryCheck isEqual:source] && !atomic_load(&axs_cachekeeper_qq_ready),"engine preserves source rejection without enabling hooks");
   ck([published[@"state"] isEqual:@"unsupported"] && [published[@"reason"] isEqual:@"unsupportedSDK"] &&
      [published[@"discoveryCheck"] isEqual:source],"production refresh derives unsupportedSDK from the actual source rejection");
   ck([axs_cachekeeper_image_cache_message(published) containsString:test[@"word"]],"published refresh receipt reaches projected UI cause");
  }
 } @finally {axs_qq_diagnostic_lookup=NO;axs_qq_diagnostic_owner=Nil;method_setImplementation(mainBundle,original);imp_removeBlock(fake);}
}
int main(int argc,const char *argv[]) {@autoreleasepool {
 ck(argc==2,"owned fixture directory supplied");axs_qq_fixture_home=@(argv[1]);
 NSDictionary *ordinary=[AxsCacheKeeperQQImageSource prepare];
 ck(![AxsCacheKeeperQQImageSource matchesCurrentHost] && [ordinary[@"source"] isEqual:@"qqImageRejected"] && [ordinary[@"failure"] isEqual:@"hostIdentity"],"ordinary executable cannot acquire QQ hooks and preserves identity rejection");
 axs_qq_test_discovery_failures();
 NSDictionary *rejected=@{@"schemaVersion":@1,@"classMask":@1,@"methodIndex":@4,@"stage":@"method",@"imageKind":@"unknown",@"source":@"qqImageRejected",@"failure":@"signature"};
 ck(axs_cachekeeper_image_discovery_projection(rejected)!=nil,"QQ ABI rejection survives discovery independently of a missing class");
 NSMutableDictionary *unsupported=[@{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"unsupported",@"reason":@"unsupportedSDK",@"observed":@0,@"eligible":@0,@"restricted":@0,@"writesBlocked":@0,@"queued":@0,@"submitted":@0,@"apiCompleted":@0,@"skipped":@0,@"pending":@0,@"updated":NSDate.date,@"bytesState":@"notMeasured",@"discoveryCheck":rejected} mutableCopy];
 ck([axs_cachekeeper_image_cache_message(unsupported) containsString:@"签名"],"QQ ABI mismatch is displayed as interface rejection");
 NSMutableDictionary *invalidQQ=[rejected mutableCopy];invalidQQ[@"stage"]=@"complete";invalidQQ[@"failure"]=@"none";
 ck(!axs_cachekeeper_image_discovery_projection(invalidQQ),"QQ rejection cannot acquire accepted fingerprint state");
 invalidQQ=[rejected mutableCopy];invalidQQ[@"source"]=@"imageUUID";
 ck(!axs_cachekeeper_image_discovery_projection(invalidQQ),"QQ rejection does not weaken modern four-class gate");
 invalidQQ=[rejected mutableCopy];invalidQQ[@"methodIndex"]=@11;
 ck(!axs_cachekeeper_image_discovery_projection(invalidQQ),"QQ rejection cannot refer beyond its ten source methods");
 invalidQQ=[rejected mutableCopy];invalidQQ[@"stage"]=@"classes";invalidQQ[@"failure"]=@"missingClass";invalidQQ[@"methodIndex"]=@0;
 ck(!axs_cachekeeper_image_discovery_projection(invalidQQ),"present QQ class cannot be relabeled missing");
 for (NSArray *failure in @[@[@"image",@"imageIdentity",@"主镜像"],@[@"source",@"helperBody",@"辅助实现"],
                           @[@"source",@"selectorBinding",@"选择器"],@[@"source",@"instanceLayout",@"布局"]]) {
  NSDictionary *source=axs_cachekeeper_qq_discovery(NSObject.class,failure[0],failure[1],0);
  unsupported[@"discoveryCheck"]=source;
  ck(source && [axs_cachekeeper_image_cache_message(unsupported) containsString:failure[2]],"remaining source rejection categories survive the same receipt and UI projection");
 }
 NSMutableDictionary *modern=[rejected mutableCopy];modern[@"classMask"]=@15;modern[@"source"]=@"imageUUID";modern[@"imageKind"]=@"main";
 ck(axs_cachekeeper_image_discovery_projection(modern)!=nil,"modern four-class method rejection remains readable");
 NSDictionary *single=@{@"schemaVersion":@1,@"classMask":@1,@"methodIndex":@0,@"stage":@"complete",@"imageKind":@"main",@"source":@"qqImageFingerprint",@"failure":@"none"};
 ck(axs_cachekeeper_image_discovery_projection(single)!=nil,"explicit QQ single owner discovery is representable");
 NSMutableDictionary *unknown=[single mutableCopy];unknown[@"source"]=@"imageFingerprint";
 ck(!axs_cachekeeper_image_discovery_projection(unknown),"unrelated single class does not gain modern support");
 unknown=[single mutableCopy];unknown[@"classMask"]=@15;
 ck(!axs_cachekeeper_image_discovery_projection(unknown),"QQ source cannot forge modern four-class layout");
 Class cls=AxsCacheKeeperQQFixture.class;axs_cachekeeper_qq_class=cls;axs_cachekeeper_qq_base=(void *)1;
 axs_cachekeeper_image_class=cls;
 atomic_store(&axs_cachekeeper_qq_ready,true);
 for (NSUInteger n=0;n<10;n++) {const AxsCacheKeeperQQMethod *spec=&axs_cachekeeper_qq_methods[n];Method m=class_getInstanceMethod(spec->classMethod ? object_getClass(cls) : cls,sel_registerName(spec->selector));ck(m!=NULL,"fixture supplies declared method");axs_cachekeeper_qq_runtime[n]=m;axs_cachekeeper_qq_original[n]=method_getImplementation(m);}
 axs_cachekeeper_qq_root_ivar=class_getInstanceVariable(cls,"root");axs_cachekeeper_qq_in_ivar=class_getInstanceVariable(cls,"input");axs_cachekeeper_qq_out_ivar=class_getInstanceVariable(cls,"output");
 NSFileManager *fm=NSFileManager.defaultManager;ck([fm createDirectoryAtPath:[cls imageCachePath] withIntermediateDirectories:YES attributes:nil error:NULL],"fixture root created");
 axs_cachekeeper_qq_root_paths=@[[cls imageCachePath]];
 __block NSDictionary *policy=@{@"enabled":@YES,@"mode":@"prevent",@"autoDiscover":@YES};
 __block NSUInteger contextReads=0;
 engine=[[AxsCacheKeeperQQRefreshFixture alloc] initWithContextProvider:^NSDictionary *{
  contextReads++;
  BOOL enabled=[policy[@"enabled"] boolValue];
  return @{@"valid":@YES,@"appState":policy,@"home":axs_qq_fixture_home,
   @"bundle":@"com.tencent.mqq",@"version":@"9.3.90",@"selected":@[],
   @"installation":enabled ? @"owned-qq-installation" : @"",
   @"installationCheck":@{@"state":@"notRequested",@"errorCode":@0}};
 } observer:nil];
 engine.context=@{@"home":axs_qq_fixture_home};
 dispatch_suspend(engine.work);
 [AxsCacheKeeperQQImageSource installWithObserver:^AxsCacheKeeperQQObservationResult(id owner) {
  [engine axs_cachekeeper_observe:owner sourceReason:nil attributes:nil contract:AxsCacheKeeperImageContractQQMusic];
  if (objc_getAssociatedObject(owner,AxsCacheKeeperImageBindingKey)) {atomic_fetch_add(&observedOwners,1);return AxsCacheKeeperQQObservationRegistered;}
  return AxsCacheKeeperQQObservationRetry;
 } forwardedWrite:^(id owner,unsigned writer,AxsCacheKeeperQQWritePayload payload) {AxsCacheKeeperQQForwardClassified(owner,writer,payload);}
 blockedWrite:^BOOL(id owner,unsigned writer,AxsCacheKeeperQQWritePayload payload) {
  BOOL blocked=AxsCacheKeeperImageBlocksWriteClassified(owner,writer,(unsigned)payload);
  void (^after)(void)=afterWriteDecision;afterWriteDecision=nil;if (after) after();return blocked;
 }
 beforeClear:^id(id owner) {return AxsCacheKeeperQQBeforeNaturalClear(objc_getAssociatedObject(owner,AxsCacheKeeperImageBindingKey),owner);}
 afterClear:^(id owner,id token,BOOL completed) {AxsCacheKeeperQQAfterNaturalClear(objc_getAssociatedObject(owner,AxsCacheKeeperImageBindingKey),owner,token,completed);}];
 __weak AxsCacheKeeperQQFixture *oldOwner=nil;
 @autoreleasepool {
 AxsCacheKeeperQQFixture *one=[AxsCacheKeeperQQFixture new],*two=[AxsCacheKeeperQQFixture new];oldOwner=one;
 NSDictionary *a=objc_getAssociatedObject(one,axs_cachekeeper_qq_binding_key),*b=objc_getAssociatedObject(two,axs_cachekeeper_qq_binding_key);
 ck(a[@"gate"]==b[@"gate"],"two owners of the same exact root share one gate");
 atomic_store(&axs_cachekeeper_qq_ready,false);
 ck(axs_cachekeeper_qq_owner_gate(one)==a[@"gate"],"source revalidation does not revoke serialization gate");
 AxsCacheKeeperQQFixture *deferred=[AxsCacheKeeperQQFixture new];
 ck(!objc_getAssociatedObject(deferred,axs_cachekeeper_qq_observed_key),"temporarily unavailable owner remains retryable");
 atomic_store(&axs_cachekeeper_qq_ready,true);
 axs_cachekeeper_qq_observe(deferred);axs_cachekeeper_qq_observe(deferred);
 ck(atomic_load(&observedOwners)==3,"deferred owner registers exactly once after source recovery");
 NSMutableData *data=[NSMutableData dataWithLength:131072];memset(data.mutableBytes,0x5a,data.length);NSString *key=@"0123456789abcdef0123456789abcdef";
 AxsCacheKeeperQQImageRoot *heldGate=a[@"gate"];
 [heldGate enter];atomic_store(&axs_cachekeeper_qq_ready,false);
 dispatch_semaphore_t started=dispatch_semaphore_create(0),syncDone=dispatch_semaphore_create(0),asyncDone=dispatch_semaphore_create(0);
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{dispatch_semaphore_signal(started);[one syncStoreImage:data forKey:key];dispatch_semaphore_signal(syncDone);});
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{dispatch_semaphore_signal(started);[two storeKeyWithDataToDisk:@[key,data]];dispatch_semaphore_signal(asyncDone);});
 ck(!dispatch_semaphore_wait(started,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)) && !dispatch_semaphore_wait(started,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC)),"both writer threads started");
 ck(dispatch_semaphore_wait(syncDone,dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC))!=0 && dispatch_semaphore_wait(asyncDone,dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC))!=0 && writes==0,"revalidation cannot bypass held root gate for sync or async writer");
 [heldGate leave];
 ck(!dispatch_semaphore_wait(syncDone,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)) && !dispatch_semaphore_wait(asyncDone,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"both original calls forward after release while source unavailable");
 ck(writes==2 && seenImage==data && seenKey==key,"unavailable source forwards unchanged arguments under gate");writes=0;atomic_store(&axs_cachekeeper_qq_ready,true);
 AxsCacheKeeperImageBinding *productionBinding=objc_getAssociatedObject(one,AxsCacheKeeperImageBindingKey);
 ck(productionBinding.identity!=nil,"QQ root baseline is established before asynchronous refresh");
 atomic_store(&axs_cachekeeper_qq_ready,false);[one clearDisk];atomic_store(&axs_cachekeeper_qq_ready,true);
 ck(!productionBinding.invalidated && [productionBinding.identity isEqual:AxsCacheKeeperImagePathIdentity(productionBinding.home,productionBinding.relative,NULL)],"natural clear before refresh and during revalidation preserves verified ancestor transition");
 clears=0;productionBinding.restricted=YES;
 AxsCacheKeeperWriteCounts syncPrior=engine.writeLedger->observation.unattributed[0];
 [one syncStoreImage:(id)[NSObject new] forKey:key];
 AxsCacheKeeperWriteCounts syncAfter=engine.writeLedger->observation.unattributed[0];
 ck(writes==0 && syncAfter.blocked==syncPrior.blocked+1 && syncAfter.nonemptyBlocked==syncPrior.nonemptyBlocked &&
    syncAfter.emptyBlocked==syncPrior.emptyBlocked,"sync image object cannot claim nonempty payload bytes");
 [one syncStoreImage:data forKey:key];ck(writes==0,"prevent blocks sync disk endpoint");
 for (NSNumber *enabled in @[@NO,@YES]) for (NSNumber *throwFirst in @[@NO,@YES]) {
  productionBinding.restricted=enabled.boolValue;
  AxsCacheKeeperQQStatefulArray *original=[AxsCacheKeeperQQStatefulArray new],*hooked=[AxsCacheKeeperQQStatefulArray new];
  original.values=hooked.values=@[key,data];original.throwsOnce=hooked.throwsOnce=throwFirst.boolValue;
  NSString *originalException=nil,*hookException=nil;NSUInteger before=writes;
  @try {((void (*)(id,SEL,id))axs_cachekeeper_qq_original[8])(one,@selector(storeKeyWithDataToDisk:),original);}@catch(NSException *e) {originalException=e.name;}
  NSUInteger originalWrites=writes-before;before=writes;
  @try {[one storeKeyWithDataToDisk:hooked];}@catch(NSException *e) {hookException=e.name;}
  ck((originalException==hookException || [originalException isEqual:hookException]) && writes-before==originalWrites &&
     original.countReads==hooked.countReads && original.itemReads==hooked.itemReads,
     "custom array throw-once and getter side effects match one original invocation in either policy");
 }
 productionBinding.restricted=YES;writes=0;
 for (id malformed in @[@[],@[key,@1],@[key,NSData.data],[AxsCacheKeeperQQThrowingArray new]]) {
  NSString *originalException=nil,*hookException=nil;NSUInteger beforeWrites=writes;
  @try {((void (*)(id,SEL,id))axs_cachekeeper_qq_original[8])(one,@selector(storeKeyWithDataToDisk:),malformed);}@catch (NSException *e) {originalException=e.name;}
  NSUInteger originalWrites=writes-beforeWrites;beforeWrites=writes;
  @try {[one storeKeyWithDataToDisk:malformed];}@catch (NSException *e) {hookException=e.name;}
  ck((originalException==hookException || [originalException isEqual:hookException]) && writes-beforeWrites==originalWrites,"malformed and empty async calls preserve original forwarding and exception");
 }
 dispatch_semaphore_t malformedDone=dispatch_semaphore_create(0);
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{[two syncStoreImage:data forKey:key];dispatch_semaphore_signal(malformedDone);});
 ck(!dispatch_semaphore_wait(malformedDone,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"throwing async argument releases gate for another owner thread");
 writes=0;
 NSArray *standardPayload=[NSArray arrayWithObjects:key,data,nil];
 AxsCacheKeeperQQWritePayload standardClassification=AxsCacheKeeperQQWritePayloadUnknown;
 BOOL standardAccepted=axs_cachekeeper_qq_async_payload(standardPayload,&standardClassification);
 if (!standardAccepted || standardClassification!=AxsCacheKeeperQQWritePayloadNonempty) {
  axs_qq_shape_evidence(standardPayload,@selector(count),@selector(objectAtIndex:),"array");
  axs_qq_shape_evidence(key,@selector(length),NULL,"key");
  axs_qq_shape_evidence(data,@selector(length),NULL,"data");
 }
 ck(standardAccepted && standardClassification==AxsCacheKeeperQQWritePayloadNonempty,"fixed upstream two-element Foundation factory has a covered standard shape");
 NSInvocationOperation *operation=[[NSInvocationOperation alloc] initWithTarget:one selector:@selector(storeKeyWithDataToDisk:) object:standardPayload];
 [one->input addOperation:operation];[operation waitUntilFinished];ck(writes==0,"prevent blocks real queued disk endpoint");
 NSString *singleKey=@"abcdef0123456789abcdef0123456789ab";
 AxsCacheKeeperWriteCounts prior=engine.writeLedger->observation.unattributed[1];
 [one storeImage:data imageData:nil forKey:singleKey toDisk:YES];[one->input waitUntilAllOperationsAreFinished];
 ck(writes==0 && ![fm fileExistsAtPath:[one cachePathForKey:singleKey]],"normal nil imageData producer single-key branch is blocked at disk endpoint");
 AxsCacheKeeperWriteCounts singleCounts=engine.writeLedger->observation.unattributed[1];
 ck(singleCounts.blocked==prior.blocked+1 && singleCounts.nonemptyBlocked==prior.nonemptyBlocked && singleCounts.emptyBlocked==prior.emptyBlocked,
    "single-key suppression records unclassified payload instead of inventing nonempty image evidence");
 NSString *absentKey=@"fedcba9876543210fedcba9876543210";
 NSInvocationOperation *absent=[[NSInvocationOperation alloc] initWithTarget:one selector:@selector(storeKeyWithDataToDisk:) object:[NSArray arrayWithObjects:absentKey,nil]];
 [one->input addOperation:absent];[absent waitUntilFinished];
 AxsCacheKeeperWriteCounts absentCounts=engine.writeLedger->observation.unattributed[1];
 ck(writes==0 && absentCounts.blocked==singleCounts.blocked+1 && absentCounts.nonemptyBlocked==singleCounts.nonemptyBlocked,
    "missing memory image still produces only an unclassified suppressed disk attempt");
 productionBinding.restricted=NO;[one storeImage:data imageData:nil forKey:singleKey toDisk:YES];[one->input waitUntilAllOperationsAreFinished];
 ck(writes==1 && [fm attributesOfItemAtPath:[one cachePathForKey:singleKey] error:NULL].fileSize==131072,
    "disabled same-owner nil imageData producer writes stored image bytes");writes=0;
 productionBinding.restricted=NO;[one syncStoreImage:data forKey:key];ck(writes==1 && seenImage==data && seenKey==key,"disable forwards original image and key on same owner");
 ck([fm attributesOfItemAtPath:[one cachePathForKey:key] error:NULL].fileSize==131072,"forwarded data persists");
 failClear=YES;[one clearDisk];ck([fm fileExistsAtPath:[one cachePathForKey:key]],"native void return can leave residual data");failClear=NO;
 throwClear=YES;BOOL caught=NO;@try {[one clearDisk];}@catch (NSException *e) {caught=[e.name isEqual:@"fixtureClear"];}
 ck(caught,"host exception is preserved");throwClear=NO;
 dispatch_semaphore_t done=dispatch_semaphore_create(0);
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{[two syncStoreImage:data forKey:key];dispatch_semaphore_signal(done);});
 ck(!dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"exception releases shared gate for other thread");
 [one clearDisk];ck(clears==3 && ![fm fileExistsAtPath:[one cachePathForKey:key]],"host clear returns after actual fixture deletion");
 AxsCacheKeeperQQFixture *fresh=[AxsCacheKeeperQQFixture new];
 AxsCacheKeeperImageBinding *freshBinding=objc_getAssociatedObject(fresh,AxsCacheKeeperImageBindingKey);
 ck(freshBinding && !freshBinding.invalidated && AxsCacheKeeperImageInstanceUnchanged(freshBinding) && AxsCacheKeeperQQBeforeNaturalClear(freshBinding,fresh)!=nil,
    "replacement negative control starts with a valid actionable binding");
 fresh->root=[fresh->root stringByAppendingPathComponent:@"child"];
 ck(![AxsCacheKeeperQQImageSource owner:fresh matchesBinding:freshBinding.qqBinding],"root replacement revokes existing owner");
 ck(AxsCacheKeeperQQBeforeNaturalClear(freshBinding,fresh)==nil && freshBinding.invalidated,"arbitrary root replacement invalidates a previously valid binding");
 dispatch_resume(engine.work);dispatch_sync(engine.work, ^{});
 // Drain every owned operation and autoreleased target from the earlier negative cases.
 [one->input waitUntilAllOperationsAreFinished];[two->input waitUntilAllOperationsAreFinished];
 operation=nil;absent=nil;
 }
 dispatch_sync(engine.work,^{});
 ck(oldOwner==nil,"prior negative owner is released before recovery begins");
 AxsCacheKeeperQQFixture *one=[AxsCacheKeeperQQFixture new];
 AxsCacheKeeperImageBinding *productionBinding=objc_getAssociatedObject(one,AxsCacheKeeperImageBindingKey);
 dispatch_sync(engine.work,^{});
 void (^refresh)(NSDictionary *)=^(NSDictionary *state) {
  policy=state;NSUInteger before=contextReads;dispatch_semaphore_t complete=dispatch_semaphore_create(0);
  [engine refreshWithCompletion:^{dispatch_semaphore_signal(complete);}];
  ck(!dispatch_semaphore_wait(complete,dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC)),"QQ policy refresh completes");
  dispatch_sync(engine.work,^{});ck(contextReads==before+1,"QQ refresh consumes its current provider context");
 };
 refresh(@{@"enabled":@YES,@"mode":@"prevent",@"autoDiscover":@YES});
 ck(axs_qq_test_restricted(one) && productionBinding.traceWriteOwner,"current single owner receives prevent policy and attribution");
 uint64_t prevented=productionBinding.writeEpoch,ownerNumber=productionBinding.operationOwner;
 NSData *immutableData=[NSData dataWithBytes:(unsigned char[131072]){0x5a} length:131072];NSString *restoredKey=@"abcdefabcdefabcdefabcdefabcdefab";
 NSArray *recoveryPayload=[NSArray arrayWithObjects:restoredKey,immutableData,nil];
 AxsCacheKeeperQQWritePayload recoveryClassification=AxsCacheKeeperQQWritePayloadUnknown;
 BOOL recoverySupported=axs_cachekeeper_qq_async_payload(recoveryPayload,&recoveryClassification);
 Dl_info recoveryClass={0},recoveryLength={0};Class recoveryType=object_getClass(immutableData);
 dladdr((__bridge const void *)recoveryType,&recoveryClass);
 dladdr(AxsCacheKeeperImageLegacyCodeAddress((const void *)class_getMethodImplementation(recoveryType,@selector(length))),&recoveryLength);
 printf("QQ_PAYLOAD largeImmutable class=%s classSystem=%d lengthSystem=%d classDispatch=%d lengthDispatch=%d accepted=%d classification=%u\n",
  class_getName(recoveryType),recoveryClass.dli_fbase==axs_cachekeeper_qq_foundation_base || recoveryClass.dli_fbase==axs_cachekeeper_qq_corefoundation_base,
  recoveryLength.dli_fbase==axs_cachekeeper_qq_foundation_base || recoveryLength.dli_fbase==axs_cachekeeper_qq_corefoundation_base,
  recoveryClass.dli_fbase==axs_cachekeeper_qq_dispatch_base,recoveryLength.dli_fbase==axs_cachekeeper_qq_dispatch_base,
  recoverySupported,(unsigned)recoveryClassification);
 ck(recoverySupported && recoveryClassification==AxsCacheKeeperQQWritePayloadNonempty,"large immutable Foundation payload has a recorded shape");
 for (NSNumber *length in @[@1,@32,@4096,@131072]) {
  NSMutableData *mutable=[NSMutableData dataWithLength:length.unsignedIntegerValue];
  for (NSData *sample in @[[NSData dataWithBytes:mutable.bytes length:mutable.length],mutable,[mutable copy]]) {
   AxsCacheKeeperQQWritePayload classification=AxsCacheKeeperQQWritePayloadUnknown;
   ck(axs_cachekeeper_qq_async_payload([NSArray arrayWithObjects:restoredKey,sample,nil],&classification) &&
      classification==AxsCacheKeeperQQWritePayloadNonempty,"owned Foundation data sizes and mutability preserve nonempty classification");
  }
 }
 AxsCacheKeeperQQForeignData *foreign=[AxsCacheKeeperQQForeignData new];
 AxsCacheKeeperQQWritePayload foreignClassification=AxsCacheKeeperQQWritePayloadUnknown;
 ck(!axs_cachekeeper_qq_async_payload([NSArray arrayWithObjects:restoredKey,foreign,nil],&foreignClassification) &&
    axs_qq_foreign_length_calls==0,"custom data subclass is rejected without calling length");
 Method lengthMethod=class_getInstanceMethod(recoveryType,@selector(length));
 IMP originalLength=method_setImplementation(lengthMethod,(IMP)axs_qq_foreign_length);
 BOOL replacedAccepted=NO;
 @try {replacedAccepted=axs_cachekeeper_qq_async_payload(recoveryPayload,&foreignClassification);}
 @finally {method_setImplementation(lengthMethod,originalLength);}
 ck(!replacedAccepted && axs_qq_foreign_length_calls==0,"changed system data length implementation is rejected without invocation");
 [one storeImage:immutableData imageData:immutableData forKey:restoredKey toDisk:YES];[one->input waitUntilAllOperationsAreFinished];
 ck(![fm fileExistsAtPath:[one cachePathForKey:restoredKey]],"real async prevent leaves nonempty payload absent");
 refresh(@{@"enabled":@NO,@"mode":@"prevent",@"autoDiscover":@YES});
 uint64_t disabled=productionBinding.writeEpoch;
 ck(disabled>prevented && !productionBinding.restricted && productionBinding.traceWriteOwner,"disable retains same admitted owner in a new epoch");
 [one storeImage:immutableData imageData:immutableData forKey:restoredKey toDisk:YES];[one->input waitUntilAllOperationsAreFinished];
 ck([[NSData dataWithContentsOfFile:[one cachePathForKey:restoredKey]] isEqual:immutableData],"same-owner disabled async write persists exact nonempty bytes");
 dispatch_sync(engine.work,^{[engine axs_cachekeeper_publish];});
 NSDictionary *blockedEpoch=nil,*allowedEpoch=nil,*blockedOwners=nil,*allowedOwners=nil;
 for (NSDictionary *row in engine.receipt[@"writeObservation"][@"epochs"]) {
  if ([row[@"epoch"] unsignedLongLongValue]==prevented) blockedEpoch=row;
  if ([row[@"epoch"] unsignedLongLongValue]==disabled) allowedEpoch=row;
 }
 for (NSDictionary *row in engine.receipt[@"ownerWriteEvidence"][@"epochs"]) {
  if ([row[@"epoch"] unsignedLongLongValue]==prevented) blockedOwners=row;
  if ([row[@"epoch"] unsignedLongLongValue]==disabled) allowedOwners=row;
 }
 ck([blockedEpoch[@"extended"][@"nonemptyBlocked"] isEqual:@1],"async prevent records nonempty entry bytes");
 ck([allowedEpoch[@"extended"][@"nonemptyAllowed"] isEqual:@1] && [allowedEpoch[@"extended"][@"blocked"] isEqual:@0],
    "disabled async known payload retains nonempty allowed evidence");
 NSDictionary *blockedOwner=[blockedOwners[@"owners"] firstObject],*allowedOwner=[allowedOwners[@"owners"] firstObject];
 ck([blockedOwners[@"owners"] count]==1 && [allowedOwners[@"owners"] count]==1 &&
    [blockedOwner[@"owner"] unsignedLongLongValue]==ownerNumber && [allowedOwner[@"owner"] isEqual:blockedOwner[@"owner"]] &&
    [blockedOwner[@"extendedBlocked"] isEqual:@1] && [allowedOwner[@"extendedForwarded"] isEqual:@1],
    "async recovery receipt binds the same owner across real policy epochs");
 ck([engine.receipt[@"writeObservation"][@"diskPersistence"] isEqual:@"notMeasured"],"forwarding evidence does not claim general persistence measurement");
 NSUInteger beforeBlocked=productionBinding.blockedWrites;
 NSString *raceKey=@"fedcbafedcbafedcbafedcbafedcbafedc";
 afterWriteDecision=^{refresh(@{@"enabled":@YES,@"mode":@"prevent",@"autoDiscover":@YES});};
 [one storeImage:immutableData imageData:immutableData forKey:raceKey toDisk:YES];[one->input waitUntilAllOperationsAreFinished];
 ck([[NSData dataWithContentsOfFile:[one cachePathForKey:raceKey]] isEqual:immutableData] && productionBinding.blockedWrites==beforeBlocked,
    "selected forwarding cannot become a blocked decision during a policy race");
 uint64_t laterEpoch=productionBinding.writeEpoch;
 ck(laterEpoch>disabled && productionBinding.restricted,"race performs a real refresh into a later restrictive epoch");
 dispatch_sync(engine.work,^{[engine axs_cachekeeper_publish];});
 for (NSDictionary *row in engine.receipt[@"writeObservation"][@"epochs"]) {
  if ([row[@"epoch"] unsignedLongLongValue]==disabled)
   ck([row[@"extended"][@"nonemptyAllowed"] isEqual:@2] && [row[@"extended"][@"blocked"] isEqual:@0],"forwarding race remains allowed in the decided epoch");
  if ([row[@"epoch"] unsignedLongLongValue]==laterEpoch)
   ck([row[@"extended"][@"attempts"] isEqual:@0],"later policy epoch cannot borrow an earlier forwarding decision");
 }
 puts("PASS: qq-source real Foundation owner, shared gate, queued/sync writes, disable forwarding, clear and root drift");return 0;
}}
