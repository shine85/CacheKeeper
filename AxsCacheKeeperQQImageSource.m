#import "AxsCacheKeeperQQImageSource.h"
#import "AxsCacheKeeperImageLegacySource.h"
#import "AxsCacheKeeperImageMachOObservation.h"
#import "AxsCacheKeeperImageDiscovery.h"
#include <dlfcn.h>

@implementation AxsCacheKeeperQQImageRoot {
 AxsCacheKeeperImageRootGate _gate;
 BOOL _initialized;
}
- (instancetype)init {if ((self=[super init])) {_initialized=axs_cachekeeper_image_root_gate_init(&_gate);if (!_initialized) return nil;}return self;}
- (void)enter {axs_cachekeeper_image_root_gate_enter(&_gate);}
- (void)leave {axs_cachekeeper_image_root_gate_leave(&_gate);}
- (void)dealloc {if (_initialized) axs_cachekeeper_image_root_gate_destroy(&_gate);}
@end

typedef struct {const char *selector,*abi;BOOL classMethod;uintptr_t offset;size_t length;const char *digest;} AxsCacheKeeperQQMethod;
static const AxsCacheKeeperQQMethod axs_cachekeeper_qq_methods[]={
 {"cachePathForKey:","@24@0:8@16",NO,0x15f9530,316,"6ebceea2567f2c1fdbe3d94781ccd01d38869a0e583aadd6ec7ee8dc835ad2e9"},
 {"clearDisk","v16@0:8",NO,0x15fa12c,132,"af4126f391d4c7a5ffd28ff90a034960b31f01e4c3f829e8ac2621e0283fd49f"},
 {"imageCachePath","@16@0:8",YES,0x15f94b8,120,"7ed02c66e6d425e255395e3088f1ab404800f204649aa5dd16b1f5bb88db0950"},
 {"init","@16@0:8",NO,0x15f9160,564,"08a5ca0447523e16011cf1e2f072a0c2bb41325a81eefe1fde13bffc09260195"},
 {"sharedImageCache","@16@0:8",YES,0x15f9428,64,"4c71df824c78a58050d728beea77d26e9aeccc8be88db098a61935b8dc0313a9"},
 {"storeImage:forKey:","v32@0:8@16@24",NO,0x15f9c84,76,"ab1ec8b6e08b4cb312ff9ffeb658bef82e982693a60de414b1510daf6413db45"},
 {"storeImage:forKey:toDisk:","v36@0:8@16@24B32",NO,0x15f9d6c,76,"19998d7680290e98f76ce851c9fbbb4527d90803c25645cb7957915d79755fd7"},
 {"storeImage:imageData:forKey:toDisk:","v44@0:8@16@24@32B40",NO,0x15f9b84,256,"22fab5fdf9ad88f9774cf2300e32ff2f6ba12be4c9ed713d646ea573c5429956"},
 {"storeKeyWithDataToDisk:","v24@0:8@16",NO,0x15f966c,320,"711cc59adf94127229b1b0222ab945023f16cf5b71f05c64a72d24ce6289a0d3"},
 {"syncStoreImage:forKey:","v32@0:8@16@24",NO,0x15f9cd0,156,"87915a707cd101743bfb77b8ed89f0ceb6cfb9eab39435cc6a14d0c297b412db"},
};
static const struct {uintptr_t offset;size_t length;const char *digest;} axs_cachekeeper_qq_helpers[]={
 {0x15fa8c8,12,"7f06e9b021d84e352aa12b472aec14bd83f9fc97b9c12fcf9e22a80539d8f980"},
 {0x15fa8ac,16,"994fc0b3b2eed17c3343b1b7b78ae8d426907dac5e0f220758e3113346bcb9c7"},
 {0x15fa89c,16,"8975d10dfd7689ae0f70cec80df9c3868c6776f299a9a0891b52b8d0ed30237e"},
 {0x7e43078,4,"2bccfd7e8c7c93ec6def0426fe41bf11d7468d3375b82ad4a371017e752a7d4a"},
 {0x7e44028,4,"38d459f6d5c1262eb855ba4430ef62e39c72284f3c855fc3567371ba657be683"},
 {0xfc7b7f0,4,"867d5c34d093b5ad1045f3e168998f5affdfdf09bad3bda4c436c339a090fd9b"},
 {0xfc7cae4,4,"442a7208e35dc19a4f5afe8515d242362387ee4c866c854c2943897c1cfa7b87"},
 {0x179e6cd0,4,"afdb6e94f2b82436b81f8aa1c359ce88961e05e72f4d029a8080a7f9ae83d50c"},
 {0x179e8014,4,"76083371105a7caba8e702f536993c60f8baff938dbd5b5eb0b295933fcfc1b2"},
};
static const struct {uintptr_t offset;const char *selector;} axs_cachekeeper_qq_selectors[]={
 {0x20e36708,"objectAtIndex:"},
 {0x20f9ddd8,"stringByAppendingPathComponent:"},
 {0x20d1eb58,"class"},
 {0x20dc67f0,"imageCachePath"},
 {0x20e2f0a8,"new"},
 {0x20d4c6a0,"defaultManager"},
 {0x20d7b020,"fileExistsAtPath:"},
 {0x20d38460,"createDirectoryAtPath:withIntermediateDirectories:attributes:error:"},
 {0x20f223a0,"setMaxConcurrentOperationCount:"},
 {0x20d11218,"cancelAllOperations"},
 {0x20e96070,"removeItemAtPath:error:"},
 {0x20ce5db8,"addOperation:"},
 {0x20dd8ca0,"initWithTarget:selector:object:"},
 {0x20ca2da8,"storeKeyWithDataToDisk:"},
 {0x20d38f90,"createFileAtPath:contents:attributes:"},
 {0x20d0a268,"cachePathForKey:"},
};
static Class axs_cachekeeper_qq_class;
static const void *axs_cachekeeper_qq_base;
static IMP axs_cachekeeper_qq_original[10];
static Method axs_cachekeeper_qq_runtime[10];
static Ivar axs_cachekeeper_qq_root_ivar,axs_cachekeeper_qq_in_ivar,axs_cachekeeper_qq_out_ivar;
static BOOL axs_cachekeeper_qq_installed;
static atomic_bool axs_cachekeeper_qq_ready;
static atomic_ulong axs_cachekeeper_qq_generation;
static AxsCacheKeeperQQObservationResult (^axs_cachekeeper_qq_observer)(id);
static void (^axs_cachekeeper_qq_forwarded)(id,unsigned,AxsCacheKeeperQQWritePayload);
static BOOL (^axs_cachekeeper_qq_blocked)(id,unsigned,AxsCacheKeeperQQWritePayload);
static id (^axs_cachekeeper_qq_before_clear)(id);
static void (^axs_cachekeeper_qq_after_clear)(id,id,BOOL);
static NSMapTable<NSString *,AxsCacheKeeperQQImageRoot *> *axs_cachekeeper_qq_roots;
static const void *axs_cachekeeper_qq_observed_key=&axs_cachekeeper_qq_observed_key;
static const void *axs_cachekeeper_qq_binding_key=&axs_cachekeeper_qq_binding_key;
static const void *axs_cachekeeper_qq_attempt_key=&axs_cachekeeper_qq_attempt_key;
static const void *axs_cachekeeper_qq_gate_key=&axs_cachekeeper_qq_gate_key;
static NSArray<NSString *> *axs_cachekeeper_qq_root_paths;
typedef struct {Class cls;IMP first,second;} AxsCacheKeeperQQPayloadShape;
static AxsCacheKeeperQQPayloadShape axs_cachekeeper_qq_array_shapes[2],axs_cachekeeper_qq_string_shapes[5],axs_cachekeeper_qq_data_shapes[5];
static const void *axs_cachekeeper_qq_foundation_base,*axs_cachekeeper_qq_corefoundation_base,*axs_cachekeeper_qq_dispatch_base;

static AxsCacheKeeperQQPayloadShape axs_cachekeeper_qq_shape(id sample,SEL first,SEL second,const void *additionalBase) {
 Class cls=object_getClass(sample);const char *image=class_getImageName(cls);
 Dl_info owner={0},one={0},two={0};IMP a=class_getMethodImplementation(cls,first),b=second ? class_getMethodImplementation(cls,second) : NULL;
 if (!image || !dladdr((__bridge const void *)cls,&owner) ||
     (owner.dli_fbase!=axs_cachekeeper_qq_foundation_base && owner.dli_fbase!=axs_cachekeeper_qq_corefoundation_base && owner.dli_fbase!=additionalBase) ||
     !a || !dladdr(AxsCacheKeeperImageLegacyCodeAddress((const void *)a),&one) ||
     (one.dli_fbase!=axs_cachekeeper_qq_foundation_base && one.dli_fbase!=axs_cachekeeper_qq_corefoundation_base && one.dli_fbase!=additionalBase) ||
     (second && (!b || !dladdr(AxsCacheKeeperImageLegacyCodeAddress((const void *)b),&two) ||
       (two.dli_fbase!=axs_cachekeeper_qq_foundation_base && two.dli_fbase!=axs_cachekeeper_qq_corefoundation_base && two.dli_fbase!=additionalBase))))
  return (AxsCacheKeeperQQPayloadShape){0};
 return (AxsCacheKeeperQQPayloadShape){cls,a,b};
}
static void axs_cachekeeper_qq_prepare_payload_shapes(void) {
 static dispatch_once_t once;dispatch_once(&once,^{
  Dl_info foundation={0},core={0},dispatch={0};
  // 用框架导出符号确定归属；桥接集合类不承诺定义在 Foundation 镜像中。
  if (!dladdr((const void *)&NSFoundationVersionNumber,&foundation) || !dladdr((const void *)CFArrayGetCount,&core)) return;
  axs_cachekeeper_qq_foundation_base=foundation.dli_fbase;axs_cachekeeper_qq_corefoundation_base=core.dli_fbase;
  // NSData 工厂可返回 libdispatch 的 OS_dispatch_data；只为自造 data 样本登记该系统来源。
  if (dladdr((const void *)dispatch_data_get_size,&dispatch)) axs_cachekeeper_qq_dispatch_base=dispatch.dli_fbase;
  // Mirror both fixed upstream immutable array factories. Samples
  // belong to us; no payload object is asked to describe or classify itself.
  axs_cachekeeper_qq_array_shapes[0]=axs_cachekeeper_qq_shape([NSArray arrayWithObjects:@"key",nil],@selector(count),@selector(objectAtIndex:),NULL);
  axs_cachekeeper_qq_array_shapes[1]=axs_cachekeeper_qq_shape([NSArray arrayWithObjects:@"key",NSData.data,nil],@selector(count),@selector(objectAtIndex:),NULL);
  NSString *shortString=[[NSString alloc] initWithBytes:"key" length:3 encoding:NSUTF8StringEncoding];
  NSString *longString=[[NSString alloc] initWithBytes:"0123456789abcdef0123456789abcdef" length:32 encoding:NSUTF8StringEncoding];
  NSArray *strings=@[@"literal",shortString,longString,[longString mutableCopy],[[NSString alloc] initWithFormat:@"%@-%@",longString,longString]];
  for (NSUInteger n=0;n<strings.count;n++) axs_cachekeeper_qq_string_shapes[n]=axs_cachekeeper_qq_shape(strings[n],@selector(length),NULL,NULL);
  unsigned char bytes[32]={0};NSData *data=[NSData dataWithBytes:bytes length:sizeof(bytes)];
  NSMutableData *large=[NSMutableData dataWithLength:131072];
  NSData *largeImmutable=[NSData dataWithBytes:large.bytes length:large.length];
  NSArray *datas=@[data,[data mutableCopy],NSData.data,large,largeImmutable];
  for (NSUInteger n=0;n<datas.count;n++) axs_cachekeeper_qq_data_shapes[n]=axs_cachekeeper_qq_shape(datas[n],@selector(length),NULL,axs_cachekeeper_qq_dispatch_base);
 });
}
static BOOL axs_cachekeeper_qq_shape_matches(id value,const AxsCacheKeeperQQPayloadShape *shape,SEL first,SEL second) {
 Class cls=object_getClass(value);
 return shape->cls && cls==shape->cls && class_getMethodImplementation(cls,first)==shape->first &&
  (!second || class_getMethodImplementation(cls,second)==shape->second);
}

static BOOL axs_cachekeeper_qq_read(uintptr_t address,void *bytes,size_t length,void *context) {
 (void)context;return AxsCacheKeeperImageLegacyRead(address,bytes,length,VM_PROT_READ);
}
static NSDictionary *axs_cachekeeper_qq_discovery(Class owner,NSString *stage,NSString *failure,NSUInteger index) {
 BOOL complete=[stage isEqual:@"complete"];
 return axs_cachekeeper_image_discovery_projection(@{@"schemaVersion":@1,@"classMask":@(owner ? 1 : 0),
  @"methodIndex":@(index),@"stage":stage,@"imageKind":complete ? @"main" : @"unknown",
  @"source":complete ? @"qqImageFingerprint" : @"qqImageRejected",@"failure":failure});
}
static BOOL axs_cachekeeper_qq_digest(uintptr_t address,size_t length,const char *expected) {
 unsigned char first[1024],second[1024],digest[CC_SHA256_DIGEST_LENGTH];
 if (!length || length>sizeof(first) || !AxsCacheKeeperImageLegacyRead(address,first,length,VM_PROT_READ|VM_PROT_EXECUTE) ||
     !AxsCacheKeeperImageLegacyRead(address,second,length,VM_PROT_READ|VM_PROT_EXECUTE) || memcmp(first,second,length)) return NO;
 CC_SHA256(first,(CC_LONG)length,digest);char hex[65];
 for (NSUInteger n=0;n<32;n++) snprintf(hex+n*2,3,"%02x",digest[n]);
 return !strcmp(hex,expected);
}
static Method axs_cachekeeper_qq_own_method(Class owner,const char *name) {
 unsigned count=0;Method *methods=class_copyMethodList(owner,&count),found=NULL;
 if (count>4096) {free(methods);return NULL;}
 for (unsigned n=0;n<count;n++) if (method_getName(methods[n])==sel_registerName(name)) {
  if (found) {free(methods);return NULL;}found=methods[n];
 }
 free(methods);return found;
}
static Ivar axs_cachekeeper_qq_object_ivar(Class owner,ptrdiff_t offset) {
 unsigned count=0;Ivar *ivars=class_copyIvarList(owner,&count),found=NULL;
 if (count>256 || class_getInstanceSize(owner)<(size_t)offset+sizeof(id)) {free(ivars);return NULL;}
 for (unsigned n=0;n<count;n++) if (ivar_getOffset(ivars[n])==offset) {
  const char *type=ivar_getTypeEncoding(ivars[n]);if (!type || type[0]!='@' || found) {free(ivars);return NULL;}found=ivars[n];
 }
 free(ivars);return found;
}
static AxsCacheKeeperQQImageRoot *axs_cachekeeper_qq_gate(NSString *path) {
 @synchronized(AxsCacheKeeperQQImageSource.class) {
  if (!axs_cachekeeper_qq_roots) axs_cachekeeper_qq_roots=[NSMapTable strongToWeakObjectsMapTable];
  AxsCacheKeeperQQImageRoot *root=[axs_cachekeeper_qq_roots objectForKey:path];
  if (!root) {root=[AxsCacheKeeperQQImageRoot new];if (root) [axs_cachekeeper_qq_roots setObject:root forKey:path];}
  return root;
 }
}
static void axs_cachekeeper_qq_observe(id owner) {
 if (!owner || !atomic_load(&axs_cachekeeper_qq_ready) || objc_getAssociatedObject(owner,axs_cachekeeper_qq_observed_key)) return;
 @synchronized(owner) {
  if (!atomic_load(&axs_cachekeeper_qq_ready) || objc_getAssociatedObject(owner,axs_cachekeeper_qq_observed_key)) return;
  unsigned long generation=atomic_load(&axs_cachekeeper_qq_generation);
  NSNumber *attempt=objc_getAssociatedObject(owner,axs_cachekeeper_qq_attempt_key);
  if (attempt && attempt.unsignedLongValue==generation) return;
  objc_setAssociatedObject(owner,axs_cachekeeper_qq_attempt_key,@(generation),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  AxsCacheKeeperQQObservationResult result=axs_cachekeeper_qq_observer ? axs_cachekeeper_qq_observer(owner) : AxsCacheKeeperQQObservationRetry;
  if (result!=AxsCacheKeeperQQObservationRetry)
   objc_setAssociatedObject(owner,axs_cachekeeper_qq_observed_key,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 }
}
static id axs_cachekeeper_qq_init(id object __attribute__((ns_consumed)),SEL selector) __attribute__((ns_returns_retained));
static id axs_cachekeeper_qq_init(id object __attribute__((ns_consumed)),SEL selector) {
 id (*original)(id __attribute__((ns_consumed)),SEL) __attribute__((ns_returns_retained))=(void *)axs_cachekeeper_qq_original[3];
 id owner=original(object,selector);axs_cachekeeper_qq_observe(owner);return owner;
}
static AxsCacheKeeperQQImageRoot *axs_cachekeeper_qq_owner_gate(id owner) {
 // Serialization survives revalidation, policy changes and admission failure.
 // A naturally created owner can share the already verified root while admission waits.
 AxsCacheKeeperQQImageRoot *gate=objc_getAssociatedObject(owner,axs_cachekeeper_qq_gate_key);
 if (gate) return gate;
 if (object_getClass(owner)!=axs_cachekeeper_qq_class || !axs_cachekeeper_qq_root_ivar) return nil;
 id path=object_getIvar(owner,axs_cachekeeper_qq_root_ivar);
 if (![path isKindOfClass:NSString.class] || ![axs_cachekeeper_qq_root_paths containsObject:path]) return nil;
 gate=axs_cachekeeper_qq_gate(axs_cachekeeper_qq_root_paths.firstObject);
 if (gate) objc_setAssociatedObject(owner,axs_cachekeeper_qq_gate_key,gate,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 return gate;
}
static void axs_cachekeeper_qq_sync(id owner,SEL selector,id image,id key) {
 axs_cachekeeper_qq_observe(owner);AxsCacheKeeperQQImageRoot *gate=axs_cachekeeper_qq_owner_gate(owner);[gate enter];
 // The image is encoded inside the original call; its pointer does not prove byte length.
 @try {if (!image || !key || !gate || !axs_cachekeeper_qq_blocked || !axs_cachekeeper_qq_blocked(owner,0,AxsCacheKeeperQQWritePayloadUnknown))
  ((void (*)(id,SEL,id,id))axs_cachekeeper_qq_original[9])(owner,selector,image,key);
 } @finally {[gate leave];}
}
static BOOL axs_cachekeeper_qq_async_payload(id values,AxsCacheKeeperQQWritePayload *payload) {
 BOOL arrayKnown=NO;
 for (NSUInteger n=0;n<2;n++) arrayKnown|=axs_cachekeeper_qq_shape_matches(values,&axs_cachekeeper_qq_array_shapes[n],@selector(count),@selector(objectAtIndex:));
 if (!arrayKnown) return NO;
 NSUInteger count=[values count];if (count!=1 && count!=2) return NO;
 id key=[values objectAtIndex:0];BOOL stringKnown=NO,dataKnown=NO;
 for (NSUInteger n=0;n<5;n++) stringKnown|=axs_cachekeeper_qq_shape_matches(key,&axs_cachekeeper_qq_string_shapes[n],@selector(length),NULL);
 if (!stringKnown || ![key length]) return NO;
 // The one-key path fetches/encodes memory cache inside the original endpoint.
 // Suppress that disk attempt without querying memory or claiming its payload.
 if (count==1) {*payload=AxsCacheKeeperQQWritePayloadUnknown;return YES;}
 id data=[values objectAtIndex:1];
 for (NSUInteger n=0;n<sizeof(axs_cachekeeper_qq_data_shapes)/sizeof(axs_cachekeeper_qq_data_shapes[0]);n++) dataKnown|=axs_cachekeeper_qq_shape_matches(data,&axs_cachekeeper_qq_data_shapes[n],@selector(length),NULL);
 if (!dataKnown || ![data length]) return NO;
 *payload=AxsCacheKeeperQQWritePayloadNonempty;return YES;
}
static void axs_cachekeeper_qq_store(id owner,SEL selector,id values) {
 axs_cachekeeper_qq_observe(owner);AxsCacheKeeperQQImageRoot *gate=axs_cachekeeper_qq_owner_gate(owner);[gate enter];
 // Preserve malformed/empty calls and their original exception behavior.
 @try {
  AxsCacheKeeperQQWritePayload payload=AxsCacheKeeperQQWritePayloadUnknown;
  BOOL supported=axs_cachekeeper_qq_async_payload(values,&payload);
  if (supported && gate && axs_cachekeeper_qq_blocked) {
   // One callback owns both the policy decision and its epoch. Once allowed,
   // later refreshes cannot retroactively block or reclassify this invocation.
   if (axs_cachekeeper_qq_blocked(owner,1,payload)) return;
  } else if (axs_cachekeeper_qq_forwarded) {
   axs_cachekeeper_qq_forwarded(owner,1,AxsCacheKeeperQQWritePayloadUnknown);
  }
  ((void (*)(id,SEL,id))axs_cachekeeper_qq_original[8])(owner,selector,values);
 } @finally {[gate leave];}
}
static void axs_cachekeeper_qq_clear(id owner,SEL selector) {
 axs_cachekeeper_qq_observe(owner);AxsCacheKeeperQQImageRoot *gate=axs_cachekeeper_qq_owner_gate(owner);[gate enter];
 BOOL completed=NO;id token=nil;
 @try {if (axs_cachekeeper_qq_before_clear) token=axs_cachekeeper_qq_before_clear(owner);
  ((void (*)(id,SEL))axs_cachekeeper_qq_original[1])(owner,selector);completed=YES;}
 @finally {@try {if (axs_cachekeeper_qq_after_clear) axs_cachekeeper_qq_after_clear(owner,token,completed);} @finally {[gate leave];}}
}
@implementation AxsCacheKeeperQQImageSource
+ (BOOL)matchesCurrentHost {
 NSBundle *bundle=NSBundle.mainBundle;
 return axs_cachekeeper_qq_image_identity(bundle.bundleIdentifier.UTF8String,
  [[bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] UTF8String],[[bundle objectForInfoDictionaryKey:@"CFBundleVersion"] UTF8String]);
}
+ (Class)ownerClass {return axs_cachekeeper_qq_class;}
+ (NSDictionary *)prepare {
 atomic_store(&axs_cachekeeper_qq_ready,false);
 Class owner=objc_getClass("SDImageCache");
 if (![self matchesCurrentHost]) return axs_cachekeeper_qq_discovery(owner,@"source",@"hostIdentity",0);
 AxsCacheKeeperImageRefreshExecutable();
 if (!owner) return axs_cachekeeper_qq_discovery(Nil,@"classes",@"missingClass",0);
 const void *base=NULL;
 for (NSUInteger n=0;n<10;n++) {
  const AxsCacheKeeperQQMethod *spec=&axs_cachekeeper_qq_methods[n];
  Method method=axs_cachekeeper_qq_own_method(spec->classMethod ? object_getClass(owner) : owner,spec->selector);
  if (!method) return axs_cachekeeper_qq_discovery(owner,@"method",@"missingMethod",n+1);
  const char *encoding=method_getTypeEncoding(method);
  if (!encoding || strcmp(encoding,spec->abi)) return axs_cachekeeper_qq_discovery(owner,@"method",@"signature",n+1);
  IMP actual=method_getImplementation(method),implementation=axs_cachekeeper_qq_installed ? axs_cachekeeper_qq_original[n] : actual;
  if (axs_cachekeeper_qq_installed && method!=axs_cachekeeper_qq_runtime[n]) return axs_cachekeeper_qq_discovery(owner,@"method",@"methodsChanged",n+1);
  Dl_info info={0};const void *address=AxsCacheKeeperImageLegacyCodeAddress((const void *)implementation);
  if (!dladdr(address,&info) || !info.dli_fbase || (base && base!=info.dli_fbase) || !info.dli_fname ||
      !class_getImageName(owner) || strcmp(info.dli_fname,class_getImageName(owner))) return axs_cachekeeper_qq_discovery(owner,@"method",@"methodImage",n+1);
  base=info.dli_fbase;
  if ((uintptr_t)address!=(uintptr_t)base+spec->offset || !axs_cachekeeper_qq_digest((uintptr_t)address,spec->length,spec->digest))
   return axs_cachekeeper_qq_discovery(owner,@"method",@"methodBody",n+1);
  if (!axs_cachekeeper_qq_installed) {axs_cachekeeper_qq_runtime[n]=method;axs_cachekeeper_qq_original[n]=implementation;}
 }
 AxsCacheKeeperExecutableImage main=AxsCacheKeeperImageExecutable();if (main.header!=base) return axs_cachekeeper_qq_discovery(owner,@"image",@"imageIdentity",0);
 NSDictionary *metadata=AxsCacheKeeperImageMachOObservation((uintptr_t)base,axs_cachekeeper_qq_read,NULL);
 if (![metadata[@"state"] isEqual:@"complete"] || ![metadata[@"uuid"] isEqual:@"ca91d4babe6b36998e9a5d309c7d80a7"])
  return axs_cachekeeper_qq_discovery(owner,@"image",@"imageIdentity",0);
 for (NSUInteger n=0;n<sizeof(axs_cachekeeper_qq_helpers)/sizeof(axs_cachekeeper_qq_helpers[0]);n++)
  if (!axs_cachekeeper_qq_digest((uintptr_t)base+axs_cachekeeper_qq_helpers[n].offset,axs_cachekeeper_qq_helpers[n].length,axs_cachekeeper_qq_helpers[n].digest))
   return axs_cachekeeper_qq_discovery(owner,@"source",@"helperBody",0);
 for (NSUInteger n=0;n<sizeof(axs_cachekeeper_qq_selectors)/sizeof(axs_cachekeeper_qq_selectors[0]);n++) {
  SEL selector=NULL;
  if (!AxsCacheKeeperImageLegacyRead((uintptr_t)base+axs_cachekeeper_qq_selectors[n].offset,&selector,sizeof(selector),VM_PROT_READ) ||
      selector!=sel_registerName(axs_cachekeeper_qq_selectors[n].selector)) return axs_cachekeeper_qq_discovery(owner,@"source",@"selectorBinding",0);
 }
 axs_cachekeeper_qq_root_ivar=axs_cachekeeper_qq_object_ivar(owner,0x10);
 axs_cachekeeper_qq_in_ivar=axs_cachekeeper_qq_object_ivar(owner,0x18);
 axs_cachekeeper_qq_out_ivar=axs_cachekeeper_qq_object_ivar(owner,0x20);
 if (!axs_cachekeeper_qq_root_ivar || !axs_cachekeeper_qq_in_ivar || !axs_cachekeeper_qq_out_ivar)
  return axs_cachekeeper_qq_discovery(owner,@"source",@"instanceLayout",0);
 axs_cachekeeper_qq_class=owner;axs_cachekeeper_qq_base=base;
 if (!axs_cachekeeper_qq_root_paths) {
  NSString *home=NSHomeDirectory();
  axs_cachekeeper_qq_root_paths=@[[home stringByAppendingPathComponent:@"Library/Caches/QMusic/ImageCache"],
   [home.stringByResolvingSymlinksInPath stringByAppendingPathComponent:@"Library/Caches/QMusic/ImageCache"]];
 }
 atomic_fetch_add(&axs_cachekeeper_qq_generation,1);
 atomic_store(&axs_cachekeeper_qq_ready,true);
 if (axs_cachekeeper_qq_installed && ![self methodsUnchanged]) {
  atomic_store(&axs_cachekeeper_qq_ready,false);return axs_cachekeeper_qq_discovery(owner,@"method",@"methodsChanged",0);
 }
 return axs_cachekeeper_qq_discovery(owner,@"complete",@"none",0);
}
+ (BOOL)methodsUnchanged {
 if (!atomic_load(&axs_cachekeeper_qq_ready) || !axs_cachekeeper_qq_class || !axs_cachekeeper_qq_base) return NO;
 for (NSUInteger n=0;n<10;n++) {
  IMP expected=axs_cachekeeper_qq_original[n];
  if (axs_cachekeeper_qq_installed) {
   if (n==1) expected=(IMP)axs_cachekeeper_qq_clear;else if (n==3) expected=(IMP)axs_cachekeeper_qq_init;
   else if (n==8) expected=(IMP)axs_cachekeeper_qq_store;else if (n==9) expected=(IMP)axs_cachekeeper_qq_sync;
  }
  if (method_getImplementation(axs_cachekeeper_qq_runtime[n])!=expected) return NO;
 }
 return YES;
}
+ (void)installWithObserver:(AxsCacheKeeperQQObservationResult (^)(id))observer forwardedWrite:(void (^)(id,unsigned,AxsCacheKeeperQQWritePayload))forwarded blockedWrite:(BOOL (^)(id,unsigned,AxsCacheKeeperQQWritePayload))blocked beforeClear:(id (^)(id))beforeClear afterClear:(void (^)(id,id,BOOL))afterClear {
 axs_cachekeeper_qq_prepare_payload_shapes();
 axs_cachekeeper_qq_observer=[observer copy];axs_cachekeeper_qq_blocked=[blocked copy];
 axs_cachekeeper_qq_forwarded=[forwarded copy];
 axs_cachekeeper_qq_before_clear=[beforeClear copy];
 axs_cachekeeper_qq_after_clear=[afterClear copy];
 if (axs_cachekeeper_qq_installed) return;
 method_setImplementation(axs_cachekeeper_qq_runtime[3],(IMP)axs_cachekeeper_qq_init);
 method_setImplementation(axs_cachekeeper_qq_runtime[1],(IMP)axs_cachekeeper_qq_clear);
 method_setImplementation(axs_cachekeeper_qq_runtime[8],(IMP)axs_cachekeeper_qq_store);
 method_setImplementation(axs_cachekeeper_qq_runtime[9],(IMP)axs_cachekeeper_qq_sync);
 axs_cachekeeper_qq_installed=YES;
}
+ (NSDictionary *)bindingForOwner:(id)owner reason:(NSString **)reason {
 if (reason) *reason=@"ownerClass";
 if (object_getClass(owner)!=axs_cachekeeper_qq_class || ![self methodsUnchanged]) return nil;
 id path=object_getIvar(owner,axs_cachekeeper_qq_root_ivar),input=object_getIvar(owner,axs_cachekeeper_qq_in_ivar),output=object_getIvar(owner,axs_cachekeeper_qq_out_ivar);
 if (reason) *reason=@"pathValueChanged";
 if (![path isKindOfClass:NSString.class]) return nil;
 NSString *expected=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/QMusic/ImageCache"];
 if (![path isEqual:expected] && ![path isEqual:[NSHomeDirectory().stringByResolvingSymlinksInPath stringByAppendingPathComponent:@"Library/Caches/QMusic/ImageCache"]]) return nil;
 id getter=((id (*)(id,SEL))axs_cachekeeper_qq_original[2])(axs_cachekeeper_qq_class,sel_registerName("imageCachePath"));
 if (![getter isEqual:path]) return nil;
 if (reason) *reason=@"queueIdentity";
 if (object_getClass(input)!=NSOperationQueue.class || object_getClass(output)!=NSOperationQueue.class || input==output ||
     [input maxConcurrentOperationCount]!=1 || [output maxConcurrentOperationCount]!=1) return nil;
 AxsCacheKeeperQQImageRoot *gate=axs_cachekeeper_qq_gate(expected);if (!gate) return nil;
 NSDictionary *binding=@{@"path":[path copy],@"input":input,@"output":output,@"gate":gate};
 objc_setAssociatedObject(owner,axs_cachekeeper_qq_gate_key,gate,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 objc_setAssociatedObject(owner,axs_cachekeeper_qq_binding_key,binding,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
 if (reason) *reason=nil;return binding;
}
+ (BOOL)owner:(id)owner matchesBinding:(NSDictionary *)binding {
 return [self methodsUnchanged] && [self owner:owner hasBindingStructure:binding];
}
+ (BOOL)owner:(id)owner matchesForwardingBinding:(NSDictionary *)binding {
 if (![self methodsUnchanged] || !binding || object_getClass(owner)!=axs_cachekeeper_qq_class) return NO;
 return object_getIvar(owner,axs_cachekeeper_qq_root_ivar)==binding[@"path"] &&
  object_getIvar(owner,axs_cachekeeper_qq_in_ivar)==binding[@"input"] &&
  object_getIvar(owner,axs_cachekeeper_qq_out_ivar)==binding[@"output"];
}
+ (BOOL)owner:(id)owner hasBindingStructure:(NSDictionary *)binding {
 if (!binding || object_getClass(owner)!=axs_cachekeeper_qq_class) return NO;
 id path=object_getIvar(owner,axs_cachekeeper_qq_root_ivar);
 id input=object_getIvar(owner,axs_cachekeeper_qq_in_ivar),output=object_getIvar(owner,axs_cachekeeper_qq_out_ivar);
 return [path isKindOfClass:NSString.class] && [path isEqual:binding[@"path"]] && input==binding[@"input"] && output==binding[@"output"];
}
+ (void)clearOwner:(id)owner {((void (*)(id,SEL))axs_cachekeeper_qq_original[1])(owner,sel_registerName("clearDisk"));}
@end
