#pragma once
#import <Foundation/Foundation.h>
#import "AxsCacheKeeperImageRootGate.h"

// This source owns only QQ's fixed QMusic image cache. No account/media directory discovery.
@interface AxsCacheKeeperQQImageRoot : NSObject
- (void)enter;
- (void)leave;
@end
typedef NS_ENUM(NSUInteger,AxsCacheKeeperQQObservationResult) {
 AxsCacheKeeperQQObservationRetry, AxsCacheKeeperQQObservationRegistered, AxsCacheKeeperQQObservationRejected
};
typedef NS_ENUM(NSUInteger,AxsCacheKeeperQQWritePayload) {
 AxsCacheKeeperQQWritePayloadUnknown, AxsCacheKeeperQQWritePayloadEmpty, AxsCacheKeeperQQWritePayloadNonempty
};
@interface AxsCacheKeeperQQImageSource : NSObject
+ (BOOL)matchesCurrentHost;
// Existing discovery fields are the sole result; only stage=complete permits hooks.
+ (NSDictionary *)prepare;
+ (BOOL)methodsUnchanged;
+ (Class)ownerClass;
+ (void)installWithObserver:(AxsCacheKeeperQQObservationResult (^)(id owner))observer
            forwardedWrite:(void (^)(id owner,unsigned writer,AxsCacheKeeperQQWritePayload payload))forwarded
              blockedWrite:(BOOL (^)(id owner,unsigned writer,AxsCacheKeeperQQWritePayload payload))blocked
               beforeClear:(id (^)(id owner))beforeClear
                afterClear:(void (^)(id owner,id token,BOOL completed))afterClear;
+ (NSDictionary *)bindingForOwner:(id)owner reason:(NSString **)reason;
+ (BOOL)owner:(id)owner matchesBinding:(NSDictionary *)binding;
+ (BOOL)owner:(id)owner hasBindingStructure:(NSDictionary *)binding;
// Forwarding evidence reads only runtime identity, never host-controlled path methods.
+ (BOOL)owner:(id)owner matchesForwardingBinding:(NSDictionary *)binding;
+ (void)clearOwner:(id)owner;
@end
