#pragma once
#import <Foundation/Foundation.h>

@interface AxsCacheKeeperStandaloneTimeline : NSObject
- (instancetype)initWithFolder:(NSString *)folder bundles:(NSArray<NSString *> *)bundles uptime:(NSTimeInterval)uptime;
- (void)sampleAtUptime:(NSTimeInterval)uptime;
- (NSDictionary *)snapshot;
@end

// All output is technical metadata; callers supply only collector-owned output folders.
NSDictionary *axs_cachekeeper_diagnose_saved(NSString *folder,NSArray<NSString *> *requested);
NSDictionary *axs_cachekeeper_diagnose_fault_metadata(NSArray<NSString *> *folders);
NSDictionary *axs_cachekeeper_diagnose_processes(void);
NSDictionary *axs_cachekeeper_diagnose_processes_for_targets(NSArray<NSDictionary *> *targets);
// Pure boundary projection; kernelNames are local metadata and never copied to the report.
NSDictionary *axs_cachekeeper_diagnose_match_processes(NSArray<NSDictionary *> *kernelNames,NSArray<NSDictionary *> *targets,NSUInteger nameBytes);
NSDictionary *axs_cachekeeper_diagnose_target_readiness(NSDictionary *plan, NSDictionary *saved,
    NSDictionary *processes, NSString *packageVersion, BOOL verifierPassed);
NSDictionary *axs_cachekeeper_diagnose_capacity(NSString *folder,NSDictionary *(^provider)(NSError **),NSTimeInterval seconds);
NSDictionary *axs_cachekeeper_diagnose_system_plan(NSError **error);
NSDictionary *axs_cachekeeper_diagnose_report_projection(NSDictionary *report);
BOOL axs_cachekeeper_diagnose_write_json(NSDictionary *report,NSString *directory,NSError **error);
int axs_cachekeeper_diagnose_collect_with_plan(NSString *outputBase,NSString *pluginFolder,NSArray<NSString *> *faultFolders,
    NSTimeInterval observationSeconds,NSTimeInterval capacitySeconds,NSDictionary *(^planProvider)(NSError **),int readyDescriptor);
// Preparation is bounded by the caller and runs before the observation clock.
// A failed verification remains report evidence; read-only collection continues.
int axs_cachekeeper_diagnose_collect_with_preparation(NSString *outputBase,NSString *pluginFolder,NSArray<NSString *> *faultFolders,
    NSTimeInterval observationSeconds,NSTimeInterval capacitySeconds,NSDictionary *(^planProvider)(NSError **),
    NSDictionary *(^preparation)(NSString *reportDirectory),int readyDescriptor);
int axs_cachekeeper_diagnose_collect(NSString *outputBase,NSString *pluginFolder,NSArray<NSString *> *faultFolders,
                                   NSTimeInterval duration,int readyDescriptor);
