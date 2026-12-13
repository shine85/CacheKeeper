#pragma once
#import <Foundation/Foundation.h>
#import "AxsCacheKeeperScanDiagnostics.h"
#include <sys/stat.h>

// 只读档案；识别文件格式不等于证明可以删除。
// searchRoots：孪生扫描的搜索根，每项 @{@"path": 绝对路径, @"label": 显示名}；
// 深度检测发现硬链接文件后，按设备+inode 在这些根中找孪生并记入报告。
@interface AxsCacheKeeperInspection : NSObject
@property(nonatomic,readonly) BOOL complete;
- (instancetype)initWithRoot:(NSString *)root;
- (instancetype)initWithRoot:(NSString *)root searchRoots:(NSArray<NSDictionary *> *)searchRoots;
// 默认孪生预算 100000 项。兼容原 stat 注入；真实身份仍以父 FD 的 fstatat 为准。
- (instancetype)initWithRoot:(NSString *)root searchRoots:(NSArray<NSDictionary *> *)searchRoots
                 searchLimit:(NSUInteger)searchLimit stat:(int (^)(const char *, struct stat *))statBlock;
- (void)advance:(NSUInteger)limit;
// 与 advance 在同一任务线程调用；立即释放主遍历和孪生搜索持有的全部 FD。
- (void)cancel;
- (NSDictionary *)report;
@end

static inline NSDictionary *axs_cachekeeper_recent_scan_entry(id value) {
    if (![value isKindOfClass:NSDictionary.class] || ![value[@"updated"] isKindOfClass:NSDate.class] ||
        ![value[@"rows"] isKindOfClass:NSArray.class]) return nil;
    NSMutableDictionary *entry=[@{@"updated":value[@"updated"],@"rows":value[@"rows"]} mutableCopy];
    if (value[@"scanRoots"]) entry[@"scanRoots"]=value[@"scanRoots"];
    if (value[@"scanRelease"]) entry[@"scanRelease"]=axs_cachekeeper_scan_release(value[@"scanRelease"]);
    if ([value[@"home"] isKindOfClass:NSString.class] && [value[@"home"] length]) entry[@"home"]=value[@"home"];
    if ([value[@"groups"] isKindOfClass:NSDictionary.class] && [value[@"groups"] count]) entry[@"groups"]=value[@"groups"];
    if ([value[@"complete"] isEqual:@NO]) entry[@"complete"]=@NO;
    id diagnostics=value[@"scanDiagnostics"],state=value[@"scanDiagnosticsState"];
    if (!diagnostics && !state) entry[@"scanDiagnosticsState"]=@"unknown";
    else if ([state isEqual:@"unknown"] && !diagnostics) entry[@"scanDiagnosticsState"]=@"unknown";
    else if ([state isEqual:@"invalid"]) entry[@"scanDiagnosticsState"]=@"invalid";
    else {
        NSDictionary *projected=axs_cachekeeper_scan_diagnostics_projection(diagnostics);
        if ([state isEqual:@"available"] && projected) {
            entry[@"scanDiagnosticsState"]=@"available";entry[@"scanDiagnostics"]=projected;
        } else entry[@"scanDiagnosticsState"]=@"invalid";
    }
    return entry;
}
static inline NSArray *axs_cachekeeper_recent_scans(NSDictionary *previous) {
    NSMutableArray *recent=[NSMutableArray new];
    if ([previous[@"recentScans"] isKindOfClass:NSArray.class])
        for (id value in previous[@"recentScans"]) {NSDictionary *entry=axs_cachekeeper_recent_scan_entry(value);if(entry) [recent addObject:entry];}
    if ([previous[@"updated"] isKindOfClass:NSDate.class] && [previous[@"rows"] isKindOfClass:NSArray.class]) {
        NSMutableDictionary *current=[@{@"updated":previous[@"updated"],@"rows":previous[@"rows"]} mutableCopy];
        if ([previous[@"home"] isKindOfClass:NSString.class]) current[@"home"]=previous[@"home"];
        if (previous[@"scanRoots"]) current[@"scanRoots"]=previous[@"scanRoots"];
        if (previous[@"scanRelease"]) current[@"scanRelease"]=previous[@"scanRelease"];
        if (previous[@"groups"]) current[@"groups"]=previous[@"groups"];
        if ([previous[@"complete"] isEqual:@NO] && ![previous[@"scanDiagnostics"][@"measurementComplete"] isEqual:@NO]) current[@"complete"]=@NO;
        if (previous[@"scanDiagnostics"]) {current[@"scanDiagnosticsState"]=@"available";current[@"scanDiagnostics"]=previous[@"scanDiagnostics"];}
        else if ([previous[@"scanDiagnosticsState"] isEqual:@"invalid"]) current[@"scanDiagnosticsState"]=@"invalid";
        NSDictionary *entry=axs_cachekeeper_recent_scan_entry(current);
        // Compare the closed projection so legacy normalization cannot duplicate its current round.
        if (entry && ![recent.lastObject isEqual:entry]) [recent addObject:entry];
    }
    while (recent.count>4) [recent removeObjectAtIndex:0];
    return recent;
}
// 只比较同一容器连续、完整的独立轮次。旧版 Group 记录缺容器映射时不可比较。
static inline NSArray<NSNumber *> *axs_cachekeeper_comparable_sizes(NSString *path, NSArray *history, NSDictionary *current) {
    if (![current[@"updated"] isKindOfClass:NSDate.class] || ![current[@"rows"] isKindOfClass:NSArray.class] ||
        ![current[@"home"] length] || [current[@"complete"] isEqual:@NO] ||
        (current[@"scanProgress"] && ![current[@"scanProgress"][@"state"] isEqual:@"complete"])) return @[];
    NSArray *parts=[path componentsSeparatedByString:@"/"];
    NSString *group=[path hasPrefix:@"Group/"] && parts.count>=3 ? parts[1] : nil;
    NSMutableDictionary *snapshot=[current mutableCopy];snapshot[@"recentScans"]=history ?: @[];
    NSMutableArray *sizes=[NSMutableArray new];
    NSDictionary *previous=nil;
    for (NSDictionary *scan in axs_cachekeeper_recent_scans(snapshot)) {
        if ([scan isEqual:previous]) continue;
        if (previous && [scan[@"updated"] compare:previous[@"updated"]]!=NSOrderedDescending) [sizes removeAllObjects];
        previous=scan;
        NSDictionary *found=nil;
        for (NSDictionary *row in scan[@"rows"]) if ([row[@"path"] isEqual:path]) {
            if (found) {found=nil;break;}
            found=row;
        }
        if (!axs_cachekeeper_scan_same_release(scan,current) || ![scan[@"home"] isEqual:current[@"home"]] ||
            !axs_cachekeeper_scan_same_root(scan[@"scanRoots"],current[@"scanRoots"],@"") ||
            (group && (![scan[@"groups"][group] length] || ![scan[@"groups"][group] isEqual:current[@"groups"][group]] ||
                !axs_cachekeeper_scan_same_root(scan[@"scanRoots"],current[@"scanRoots"],group))) ||
            [scan[@"complete"] isEqual:@NO] || [scan[@"scanDiagnosticsState"] isEqual:@"invalid"] ||
            (scan[@"scanDiagnostics"] && ![scan[@"scanDiagnostics"][@"measurementComplete"] boolValue]) ||
            ![found[@"complete"] isEqual:@YES] || !axs_cachekeeper_scan_integer(found[@"bytes"],9007199254740991ULL)) {
            [sizes removeAllObjects];continue;
        }
        [sizes addObject:found[@"bytes"]];
    }
    return sizes;
}
static inline NSString *axs_cachekeeper_size_trend(NSArray<NSNumber *> *sizes) {
    if (sizes.count<3) return @"趋势：需至少 3 次完整检测；体积变化不等于插件清理量";
    BOOL growing=YES,same=YES;
    for (NSUInteger i=1;i<sizes.count;i++) { growing &= [sizes[i] unsignedLongLongValue]>[sizes[i-1] unsignedLongLongValue];same &= [sizes[i] isEqual:sizes[i-1]]; }
    return [NSString stringWithFormat:@"最近 %lu 次完整检测%@；仅为占用证据，不能判定可删或证明文件未变化",(unsigned long)sizes.count,growing ? @"占用持续增长" : same ? @"总字节数相同" : @"占用有波动"];
}
static inline NSString *axs_cachekeeper_growth_evidence(NSString *path, NSArray *history, NSDictionary *current) {
    return axs_cachekeeper_size_trend(axs_cachekeeper_comparable_sizes(path,history,current));
}
