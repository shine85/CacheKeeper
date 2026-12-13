#pragma once
#import <Foundation/Foundation.h>
#include <sys/stat.h>
@class AxsCacheKeeperSweep, AxsCacheKeeperCleanupJob;

typedef NSArray<NSString *> *(*AxsCacheKeeperDiscoveryReader)(NSURL *,NSError **);

typedef NS_ENUM(NSInteger, AxsCacheKeeperRangeState) {
    AxsCacheKeeperRangeScan, AxsCacheKeeperRangeUnchanged,
    AxsCacheKeeperRangeMissing, AxsCacheKeeperRangeFailed
};

// Scanner 与原生回归共用的调度契约；设备进程采样仍留在 Scanner 主线程入口。
@interface AxsCacheKeeperCleanupSchedule : NSObject
// 工作队列使用。路径相同但目录已重建时，旧轮和旧发现集都必须失效。
+ (NSDictionary *)axs_cachekeeper_container_scope_for_home:(NSString *)home;
+ (BOOL)axs_cachekeeper_validate_scope:(NSDictionary *)scope home:(NSString *)home error:(NSError **)error;
+ (NSDictionary *)axs_cachekeeper_discovery:(NSDictionary *)known scope:(NSDictionary *)scope revision:(NSUInteger)revision
    manual:(BOOL)manual now:(NSTimeInterval)now reader:(AxsCacheKeeperDiscoveryReader)reader;
+ (NSDictionary *)registrationForSweep:(AxsCacheKeeperSweep *)sweep signature:(NSString *)signature now:(NSTimeInterval)now;
+ (AxsCacheKeeperRangeState)checkRoot:(NSString *)root registration:(NSDictionary *)registration signature:(NSString *)signature
                                now:(NSTimeInterval)now stat:(int (^)(const char *, struct stat *))statBlock error:(NSString **)error;
+ (NSArray<AxsCacheKeeperSweep *> *)sweepsForRanges:(NSArray<NSString *> *)ranges home:(NSString *)home
    bundle:(NSString *)bundle version:(NSString *)version state:(NSDictionary *)state signature:(NSString *)signature
    registrations:(NSMutableDictionary *)registrations exclusions:(NSArray<NSString *> *)exclusions
    restoreError:(NSString *)restoreError now:(NSTimeInterval)now diagnostics:(NSMutableDictionary *)diagnostics;
+ (BOOL)hasWorkForSweeps:(NSArray *)sweeps diagnostics:(NSDictionary *)diagnostics externalFailures:(NSUInteger)failures manual:(BOOL)manual;
+ (NSDictionary *)carriedReport:(NSDictionary *)registration;
+ (NSDictionary *)summaryForJob:(AxsCacheKeeperCleanupJob *)job directories:(NSDictionary *)directories
              externalFailures:(NSUInteger)externalFailures discoveryComplete:(BOOL)discoveryComplete;
+ (NSTimeInterval)quietIntervalForSummary:(NSDictionary *)summary;
+ (BOOL)shouldSkipSummary:(NSDictionary *)summary signature:(NSString *)signature now:(NSTimeInterval)now;
+ (BOOL)retireJob:(AxsCacheKeeperCleanupJob *)job bundle:(NSString *)bundle message:(NSString *)message;
// 只取当前容器内的失败路径；后代路径可加入本轮排除，独立范围继续。
+ (NSArray<NSString *> *)restoreExclusions:(NSDictionary *)restored home:(NSString *)home;
@end
