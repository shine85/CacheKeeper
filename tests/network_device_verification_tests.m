#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Weak import lets the first test fail on the missing implementation without a
// linker error. This is a real result-contract assertion, not a source scan.
extern NSDictionary *axs_cachekeeper_verify_network(NSString *,NSString *,NSString *) __attribute__((weak_import));

static void axs_cachekeeper_verification_require(BOOL value,const char *message) {
    if (!value) { fprintf(stderr,"FAIL: network verification: %s\n",message);exit(1); }
}
static void axs_cachekeeper_verification_unresponsive_lookup(id object,SEL selector,
    NSURLSessionDataTask *task,void (^completion)(NSCachedURLResponse *)) {
    (void)object;(void)selector;(void)task;(void)completion;
}
int main(int argc,const char **argv) {
    @autoreleasepool {
        axs_cachekeeper_verification_require(axs_cachekeeper_verify_network!=NULL,"verification implementation is available");
        axs_cachekeeper_verification_require(argc==5,"expected fixture, phase, initializer and expected state");
        NSString *root=[NSString stringWithUTF8String:argv[1]];
        NSString *phase=[NSString stringWithUTF8String:argv[2]];
        NSString *kind=[NSString stringWithUTF8String:argv[3]];
        NSString *expected=[NSString stringWithUTF8String:argv[4]];
        if ([expected isEqual:@"task-read-timeout"]) {
            SEL selector=@selector(getCachedResponseForDataTask:completionHandler:);
            Method method=class_getInstanceMethod(NSURLCache.class,selector);
            class_replaceMethod(NSURLCache.class,selector,(IMP)axs_cachekeeper_verification_unresponsive_lookup,method_getTypeEncoding(method));
        }
        NSDictionary *result=axs_cachekeeper_verify_network(root,phase,kind);
        axs_cachekeeper_verification_require([result isKindOfClass:NSDictionary.class],"verification returns a structured result");
        if ([expected isEqual:@"same-process"]) {
            axs_cachekeeper_verification_require([result[@"state"] isEqual:@"passed"],"same-process control producer succeeds first");
            result=axs_cachekeeper_verify_network(root,@"control-verifier",kind);
            axs_cachekeeper_verification_require([result[@"state"] isEqual:@"failed"] &&
                [result[@"reason"] isEqual:@"fresh-process-required"],"same-process memory cannot masquerade as disk persistence");
        } else if ([expected isEqual:@"task-read-timeout"]) {
            axs_cachekeeper_verification_require([result[@"state"] isEqual:@"failed"] &&
                [result[@"reason"] isEqual:@"task-read-timeout"],"task timeout is a failure, never a cache miss");
        } else {
            axs_cachekeeper_verification_require([result[@"state"] isEqual:expected],"phase produces its expected terminal state");
        }
        if ([expected isEqual:@"passed"]) {
            axs_cachekeeper_verification_require([result[@"sourceRevision"] length]==40,"source revision is recorded");
            axs_cachekeeper_verification_require([result[@"platform"] length]>0 && [result[@"architecture"] length]>0,"platform and architecture are recorded");
            axs_cachekeeper_verification_require([result[@"phase"] isEqual:phase] && [result[@"initializer"] isEqual:kind],"result belongs to the requested phase");
            if ([phase isEqual:@"producer"]) {
                NSArray *observations=result[@"observations"];
                axs_cachekeeper_verification_require(observations.count==6,"both entries record all three mode stages");
                for (NSString *entry in @[@"request",@"task"]) {
                    NSMutableSet *identities=[NSMutableSet set];NSMutableArray *stages=[NSMutableArray array];
                    for (NSDictionary *observation in observations) if ([observation[@"entry"] isEqual:entry]) {
                        [identities addObject:observation[@"objectIdentity"]];[stages addObject:observation[@"stage"]];
                        axs_cachekeeper_verification_require([observation[@"payloadBytes"] unsignedIntegerValue]==131072,
                            "each stage reads the nonempty fixture payload");
                    }
                    axs_cachekeeper_verification_require(identities.count==1 && [stages isEqual:@[@"allowed",@"restricted",@"restored"]],
                        "mode transitions keep the exact same object");
                }
            } else if ([phase isEqual:@"control-producer"]) {
                NSArray *controls=result[@"unhookedMemoryControls"];
                axs_cachekeeper_verification_require(controls.count==2,"unhooked memory-only positive controls cover both entries");
                for (NSDictionary *control in controls)
                    axs_cachekeeper_verification_require([control[@"payloadBytes"] unsignedIntegerValue]==131072 &&
                        [control[@"outcome"] isEqual:@"hit"],"unhooked memory-only admission uses the same nonempty payload");
            }
        }
        NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:nil];
        axs_cachekeeper_verification_require(json!=nil,"result serializes as JSON");
        fwrite(json.bytes,1,json.length,stdout);fputc('\n',stdout);
    }
    return 0;
}
