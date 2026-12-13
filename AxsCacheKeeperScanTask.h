#pragma once
#import <Foundation/Foundation.h>
#include <sys/stat.h>

// Synchronous, serial-queue-confined observation; info is borrowed for this call.
// Components are raw relative name bytes without NUL, root is an empty array.
// Internal typed callback: pass nil or a valid block with this exact signature.
// Arbitrary Objective-C objects cast to this type do not satisfy the block ABI.
// The cursor copies a nonnil block so captures outlive the calling scope.
typedef void (^AxsCacheKeeperScanMetadataObserver)(const struct stat *info, NSArray<NSData *> *components);

// Confined to one serial queue. Cursors are intentionally process-local.
@interface AxsCacheKeeperScanCursor : NSObject
- (instancetype)initWithRoot:(NSURL *)root entryLimit:(NSUInteger)limit depthLimit:(NSUInteger)depth;
- (instancetype)initWithRoot:(NSURL *)root entryLimit:(NSUInteger)limit depthLimit:(NSUInteger)depth
           metadataObserver:(AxsCacheKeeperScanMetadataObserver)observer;
// rootFD is borrowed; the cursor duplicates it and owns only its duplicate. path is retained for identity rechecks.
// If path identity changes after construction, the cursor terminates partial without scanning the replacement.
- (instancetype)initWithRootFD:(int)rootFD path:(NSURL *)path entryLimit:(NSUInteger)limit depthLimit:(NSUInteger)depth;
- (instancetype)initWithRootFD:(int)rootFD path:(NSURL *)path entryLimit:(NSUInteger)limit depthLimit:(NSUInteger)depth
              metadataObserver:(AxsCacheKeeperScanMetadataObserver)observer;
#if defined(AXS_CACHEKEEPER_SCAN_TESTING)
- (instancetype)initWithRoot:(NSURL *)root entryLimit:(NSUInteger)limit depthLimit:(NSUInteger)depth allocationLimit:(NSUInteger)allocationLimit;
#endif
- (void)advanceEntries:(NSUInteger)entries seconds:(NSTimeInterval)seconds;
- (void)stopWithState:(NSString *)state;
// Attempts every open DIR, returns the first close error, and permanently ends this cursor.
- (int)closeWithErrorCode:(int *)errorCode;
@property(nonatomic,readonly) NSDictionary *result;
@property(nonatomic,readonly) NSString *state;
@property(nonatomic,readonly) NSUInteger openDirectoryCount;
@end

// Resolver returns current home (NSURL), groups (identifier -> NSURL), and optional homeWasRejected.
// writer is injectable solely to test real persistence failures; nil uses atomic plist writes.
@interface AxsCacheKeeperScanService : NSObject
// 由桌面进程提供实际加载的插件版本，不采用请求或面板写入的版本。
@property(nonatomic,copy) NSString *serviceVersion;
// 启动时 previous 为空，返回本轮私有快照。终态复核旧快照，若已失效则返回 nil。
@property(nonatomic,copy) NSDictionary *(^installationProvider)(NSString *bundle, NSDictionary *previous);
@property(nonatomic,copy) void (^acceptedRequest)(NSString *bundle, BOOL diagnostic);
#if defined(AXS_CACHEKEEPER_SCAN_TESTING)
@property(nonatomic,copy) NSTimeInterval (^axs_cachekeeper_clock)(void);
@property(nonatomic,readonly) NSUInteger axs_cachekeeper_historyDecodeCount;
// Called after actual history IO to inject request changes at the publication boundary.
@property(nonatomic,copy) void (^axs_cachekeeper_didReadHistory)(void);
#endif
- (instancetype)initWithFolder:(NSString *)folder
                      resolver:(NSDictionary *(^)(NSString *bundle))resolver
                        writer:(BOOL (^)(NSDictionary *record, NSString *path))writer;
- (BOOL)tick;
@end

#if defined(AXS_CACHEKEEPER_SCAN_TESTING)
#include <sys/stat.h>
// Feed numeric boundary samples into the same production metadata accumulator.
NSDictionary *axs_cachekeeper_scan_allocation_test_stats(const struct stat *samples,NSUInteger count,NSUInteger limit);
// Fail the next child stat or directory open, without affecting root checks.
void axs_cachekeeper_scan_test_entry_error(BOOL opening,int errorCode);
// Inject one closedir failure after the real descriptor has been closed.
void axs_cachekeeper_scan_test_close_error(int errorCode);
#endif
