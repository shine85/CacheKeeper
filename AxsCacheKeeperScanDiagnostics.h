#pragma once
#import <Foundation/Foundation.h>
#include <math.h>
#include <stdint.h>
#include <sys/stat.h>

static const NSUInteger AxsCacheKeeperScanErrorLimit=16;

// 安装快照仅在后台队列的内存中使用，历史只存两个公开版本字段。空字典表示无法核对版本。
static inline NSDictionary *axs_cachekeeper_scan_release(id entry) {
    if (![entry isKindOfClass:NSDictionary.class] ||
        (entry[@"installationState"] && ![entry[@"installationState"] isEqual:@"verified"])) return @{};
    for (NSString *key in @[@"version",@"build"]) {
        NSString *part=entry[key];
        if (![part isKindOfClass:NSString.class] || !part.length || part.length>128 ||
            [part rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound) return @{};
    }
    return @{@"version":entry[@"version"],@"build":entry[@"build"]};
}
// 仅保存本机根目录标识，不导出。根目录内容变化不能使所有历史失效。
// 空键是主容器，其他键是已注册的 Group。零长度表示本次无法确认。
static inline NSData *axs_cachekeeper_scan_root_key(NSURL *root) {
    struct stat st;
    if (![root isKindOfClass:NSURL.class] || !root.isFileURL || !root.fileSystemRepresentation ||
        lstat(root.fileSystemRepresentation,&st) || !S_ISDIR(st.st_mode)) return [NSData data];
    const uint64_t fields[]={(uint64_t)st.st_dev,(uint64_t)st.st_ino,(uint64_t)st.st_birthtimespec.tv_sec,(uint64_t)st.st_birthtimespec.tv_nsec};
    return [NSData dataWithBytes:fields length:sizeof(fields)];
}
static inline NSDictionary *axs_cachekeeper_scan_roots(NSURL *home,NSDictionary *groups) {
    NSMutableDictionary *roots=[NSMutableDictionary new];
    if (home) roots[@""]=axs_cachekeeper_scan_root_key(home);
    for (NSString *key in groups) if (key.length) roots[key]=axs_cachekeeper_scan_root_key(groups[key]);
    return roots;
}
static inline BOOL axs_cachekeeper_scan_same_root(NSDictionary *a,NSDictionary *b,NSString *key) {
    if (!a && !b) return YES; // 旧版历史内部仍可查看，新旧轮次不可混算。
    return [a[key] length] && [a[key] isEqual:b[key]];
}
static inline BOOL axs_cachekeeper_scan_same_release(NSDictionary *left,NSDictionary *right) {
    NSDictionary *a=left[@"scanRelease"],*b=right[@"scanRelease"];
    if (!a && !b) return YES; // 旧版历史内部仍可查看，不能与新版记录混算。
    return a.count && [a isEqual:b];
}
static inline NSString *axs_cachekeeper_scan_release_note(NSDictionary *record,NSDictionary *app) {
    if (!record.count || !app) return nil;
    NSDictionary *current=axs_cachekeeper_scan_release(app);
    if (!current.count || ![record[@"scanRelease"] count]) return @"历史检测版本未确认";
    return [current isEqual:record[@"scanRelease"]] ? nil : @"应用版本已变化，需重新检测";
}

static inline NSDictionary *axs_cachekeeper_scan_progress_projection(id value) {
    if (![value isKindOfClass:NSDictionary.class] ||
        ![@[@"running",@"complete",@"partial",@"cancelled",@"superseded",@"interrupted",@"identityChanged",@"entryLimit",@"depthLimit",@"timeLimit",@"readError",@"saveFailed"] containsObject:value[@"state"] ?: NSNull.null]) return nil;
    NSMutableDictionary *out=[@{@"state":value[@"state"]} mutableCopy];
    for (NSString *key in @[@"slices",@"entriesVisited",@"rootsCompleted",@"rootsTotal",@"entryLimit",@"sliceEntryLimit",@"maxOpenDirectories",@"wallTimeLimitSeconds"]) {
        id number=value[key];
        if (![number isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)number)==CFBooleanGetTypeID() ||
            !isfinite([number doubleValue]) || [number doubleValue]<0 || [number doubleValue]>UINT32_MAX ||
            [number doubleValue]!=trunc([number doubleValue])) return nil;
        out[key]=number;
    }
    if ([out[@"rootsCompleted"] unsignedIntegerValue]>[out[@"rootsTotal"] unsignedIntegerValue]) return nil;
    return out;
}

static inline BOOL axs_cachekeeper_scan_integer(id value, uint64_t maximum) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()) return NO;
    double number=[value doubleValue];
    return isfinite(number) && number>=0 && number==trunc(number) && number<=maximum;
}

// Timings cover one active service period, including any overlapping requests.
// Export only bounded numeric evidence; no paths, tokens or arbitrary text.
static inline NSDictionary *axs_cachekeeper_scan_performance_projection(id value) {
    if (![value isKindOfClass:NSDictionary.class] || ![value[@"scope"] isEqual:@"serviceActivity"] ||
        ![value[@"active"] isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value[@"active"])!=CFBooleanGetTypeID()) return nil;
    NSMutableDictionary *out=[@{@"scope":@"serviceActivity",@"active":value[@"active"]} mutableCopy];
    for (NSString *key in @[@"started",@"updated"]) {
        if (![value[key] isKindOfClass:NSDate.class] || !isfinite([value[key] timeIntervalSince1970])) return nil;
        out[key]=@([value[key] timeIntervalSince1970]);
    }
    for (NSString *key in @[@"elapsedMilliseconds",@"workMilliseconds",@"resolveMilliseconds",@"discoveryMilliseconds",@"traversalMilliseconds",@"historyReadMilliseconds",@"historyWriteMilliseconds",@"historyReads",@"historyDecodes",@"historyWrites",@"historyWriteFailures",@"historyBytesRead",@"slices"]) {
        if (!axs_cachekeeper_scan_integer(value[key],9007199254740991ULL)) return nil;
        out[key]=value[key];
    }
    return out;
}

static inline BOOL axs_cachekeeper_cursor_stat_stage(NSString *stage) {
    return [stage isEqual:@"entryStat"] || [stage isEqual:@"rootStat"] ||
        [stage isEqual:@"rootRecheck"] || [stage isEqual:@"entryRecheck"];
}

// One schema serves persisted-record validation and the privacy boundary of exported reports.
static inline NSDictionary *axs_cachekeeper_scan_diagnostics_projection(id value) {
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *allowed=@{
        @"containerState":@[@"available",@"noHome",@"invalidHome",@"rootMissing",@"unreadable",@"notObserved"],
        @"scope":@[@"home",@"group"],
        @"stage":@[@"containerResolve",@"rootStat",@"rootOpen",@"rootRecheck",@"listChildren",@"entryStat",@"entryOpen",@"entryRecheck",@"enumerate",@"closeDirectory"],
        @"reason":@[@"noHome",@"invalidHome",@"rootMissing",@"permissionDenied",@"readFailure",@"enumeratorUnavailable",@"identityChanged",@"closeFailure"],
        @"errorDomain":@[@"none",@"posix",@"cocoa",@"other"]};
    if (![allowed[@"containerState"] containsObject:value[@"containerState"] ?: NSNull.null]) return nil;
    NSMutableDictionary *out=[@{@"containerState":value[@"containerState"]} mutableCopy];
    for (NSString *key in @[@"discoveryComplete",@"measurementComplete",@"timeBudgetExceeded",@"entryLimitExceeded",@"errorsTruncated"]) {
        id flag=value[key];
        if (![flag isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)flag)!=CFBooleanGetTypeID()) return nil;
        out[key]=flag;
    }
    for (NSString *key in @[@"entriesVisited",@"enumerationErrors",@"statErrors",@"omittedErrorCount"]) {
        if (!axs_cachekeeper_scan_integer(value[key],UINT32_MAX)) return nil;
        out[key]=value[key];
    }
    id errors=value[@"errors"];
    if (![errors isKindOfClass:NSArray.class] || [errors count]>AxsCacheKeeperScanErrorLimit) return nil;
    NSMutableArray *projected=[NSMutableArray new];
    for (id error in errors) {
        if (![error isKindOfClass:NSDictionary.class]) return nil;
        NSMutableDictionary *item=[NSMutableDictionary new];
        for (NSString *key in @[@"scope",@"stage",@"reason",@"errorDomain"]) {
            if (![allowed[key] containsObject:error[key] ?: NSNull.null]) return nil;
            item[key]=error[key];
        }
        NSString *domain=item[@"errorDomain"];
        uint64_t maximum=[domain isEqual:@"posix"] ? 255 : [domain isEqual:@"cocoa"] ? INT32_MAX : 0;
        if (!axs_cachekeeper_scan_integer(error[@"errorCode"],maximum) ||
            !axs_cachekeeper_scan_integer(error[@"count"],UINT32_MAX) || ![error[@"count"] unsignedLongLongValue]) return nil;
        item[@"errorCode"]=error[@"errorCode"];item[@"count"]=error[@"count"];
        [projected addObject:item];
    }
    out[@"errors"]=projected;
    BOOL measurement=[out[@"measurementComplete"] boolValue];
    if ((measurement && (![out[@"discoveryComplete"] boolValue] || [out[@"timeBudgetExceeded"] boolValue] ||
            [out[@"entryLimitExceeded"] boolValue] || [out[@"enumerationErrors"] unsignedIntValue] ||
            [out[@"statErrors"] unsignedIntValue] || projected.count)) ||
        (![out[@"errorsTruncated"] boolValue] && [out[@"omittedErrorCount"] unsignedIntValue])) return nil;
    return out;
}

static inline NSMutableDictionary *axs_cachekeeper_scan_diagnostics_new(void) {
    return [@{@"containerState":@"available",@"discoveryComplete":@YES,@"measurementComplete":@YES,
        @"timeBudgetExceeded":@NO,@"entryLimitExceeded":@NO,@"entriesVisited":@0,@"enumerationErrors":@0,
        @"statErrors":@0,@"errorsTruncated":@NO,@"omittedErrorCount":@0,@"errors":[NSMutableArray new]} mutableCopy];
}

static inline void axs_cachekeeper_scan_count(NSMutableDictionary *diagnostics, NSString *key, uint64_t count) {
    const uint64_t limit=(uint64_t)UINT32_MAX;
    uint64_t previous=[diagnostics[key] unsignedLongLongValue];
    BOOL saturated=previous>limit;
    previous=MIN(previous,limit);
    uint64_t room=limit-previous;
    uint64_t retained=MIN(count,room);
    diagnostics[key]=@(previous+retained);
    if (saturated || count>room) {
        diagnostics[@"errorsTruncated"]=@YES;
        diagnostics[@"measurementComplete"]=@NO;
    }
}

static inline void axs_cachekeeper_scan_error(NSMutableDictionary *diagnostics, NSString *scope, NSString *stage,
                                              NSString *reason, NSString *domain, NSInteger code, uint64_t count) {
    NSMutableArray *errors=[diagnostics[@"errors"] mutableCopy];
    for (NSUInteger index=0;index<errors.count;index++) {
        NSDictionary *known=errors[index];
        if ([known[@"scope"] isEqual:scope] && [known[@"stage"] isEqual:stage] && [known[@"reason"] isEqual:reason] &&
            [known[@"errorDomain"] isEqual:domain] && [known[@"errorCode"] integerValue]==code) {
            NSMutableDictionary *next=[known mutableCopy];
            const uint64_t limit=(uint64_t)UINT32_MAX;
            uint64_t previous=MIN([known[@"count"] unsignedLongLongValue],limit),room=limit-previous;
            uint64_t retained=MIN(count,room);
            next[@"count"]=@(previous+retained);
            errors[index]=next;diagnostics[@"errors"]=errors;
            if (count>room) {
                diagnostics[@"errorsTruncated"]=@YES;diagnostics[@"measurementComplete"]=@NO;
                axs_cachekeeper_scan_count(diagnostics,@"omittedErrorCount",count-room);
            }
            return;
        }
    }
    if (errors.count<AxsCacheKeeperScanErrorLimit) {
        const uint64_t limit=(uint64_t)UINT32_MAX;
        uint64_t retained=MIN(count,limit);
        [errors addObject:@{@"scope":scope,@"stage":stage,@"reason":reason,@"errorDomain":domain,@"errorCode":@(code),@"count":@(retained)}];
        if (count>retained) {
            diagnostics[@"errorsTruncated"]=@YES;diagnostics[@"measurementComplete"]=@NO;
            axs_cachekeeper_scan_count(diagnostics,@"omittedErrorCount",count-retained);
        }
    } else {diagnostics[@"errorsTruncated"]=@YES;axs_cachekeeper_scan_count(diagnostics,@"omittedErrorCount",count);}
    diagnostics[@"errors"]=errors;
}

static inline NSDictionary *axs_cachekeeper_scan_scope(NSDictionary *diagnostics, NSString *scope) {
    NSMutableDictionary *out=[diagnostics mutableCopy];NSMutableArray *errors=[NSMutableArray new];
    for (NSDictionary *error in diagnostics[@"errors"]) {
        NSMutableDictionary *item=[error mutableCopy];item[@"scope"]=scope;[errors addObject:item];
    }
    out[@"errors"]=errors;return out;
}

static inline void axs_cachekeeper_scan_merge(NSMutableDictionary *target, NSDictionary *source) {
    for (NSString *key in @[@"discoveryComplete",@"measurementComplete"])
        target[key]=[target[key] boolValue] && [source[key] boolValue] ? @YES : @NO;
    for (NSString *key in @[@"timeBudgetExceeded",@"entryLimitExceeded",@"errorsTruncated"])
        target[key]=[target[key] boolValue] || [source[key] boolValue] ? @YES : @NO;
    for (NSString *key in @[@"entriesVisited",@"enumerationErrors",@"statErrors",@"omittedErrorCount"])
        axs_cachekeeper_scan_count(target,key,[source[key] unsignedLongLongValue]);
    for (NSDictionary *error in source[@"errors"])
        axs_cachekeeper_scan_error(target,error[@"scope"],error[@"stage"],error[@"reason"],error[@"errorDomain"],
            [error[@"errorCode"] integerValue],[error[@"count"] unsignedLongLongValue]);
}
