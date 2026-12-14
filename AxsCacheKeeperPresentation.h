#pragma once
#import <Foundation/Foundation.h>
#import "AxsCacheKeeperAllocation.h"
#import "AxsCacheKeeperReleaseEvidenceStatus.h"
#import "AxsCacheKeeperRuntimeInfo.h"
#import "AxsCacheKeeperGurdStatus.h"
#import "AxsCacheKeeperImageRootGate.h"
#import "AxsCacheKeeperCleanupHistory.h"

static inline NSString *axs_cachekeeper_presentation_release_evidence(id value) {
    if (!value) return @"本轮删除证据未记录；物理释放量未测定";
    NSDictionary *evidence=axs_cachekeeper_release_evidence_projection(value,nil);
    if (!evidence) return @"本轮删除证据无效；物理释放量未测定";
    if ([evidence[@"state"] isEqual:@"notRecorded"]) return @"本轮尚无实际删除调用；物理释放量未测定";
    NSString *state=[evidence[@"state"] isEqual:@"recording"] ? @"采集中" : [evidence[@"state"] isEqual:@"cancelled"] ? @"已停止" : @"已结束";
    NSMutableString *text=[NSMutableString stringWithFormat:@"本轮删除证据（%@）：成功 %@ 次，失败 %@ 次；物理释放量未测定",state,evidence[@"succeeded"],evidence[@"failed"]];
    if ([evidence[@"postMissing"] unsignedLongLongValue]) [text appendFormat:@"；%@ 次缺少删除后对象观测",evidence[@"postMissing"]];
    if ([evidence[@"detailsOmitted"] unsignedLongLongValue]) [text appendFormat:@"；%@ 条明细因上限省略",evidence[@"detailsOmitted"]];
    if ([evidence[@"overflow"] boolValue]) [text appendString:@"；观测计数或换算超限"];
    NSUInteger lastLink=0,stillLinked=0,unconfirmed=0;
    for (NSDictionary *detail in evidence[@"details"]) {
        if ([detail[@"result"] intValue]) continue;
        if ([detail[@"identityMatch"] isEqual:@"same"] && [detail[@"linkTransition"] isEqual:@"decremented"])
            {if ([detail[@"post"][@"nlink"] unsignedLongLongValue]) stillLinked++;else lastLink++;}
        else unconfirmed++;
    }
    [text appendFormat:@"\n已记录的成功明细：最后一个链接消失 %lu 次；仍有链接 %lu 次；链接变化未确认 %lu 次。链接消失不等于物理块已经释放。",
        (unsigned long)lastLink,(unsigned long)stillLinked,(unsigned long)unconfirmed];
    NSUInteger observed=0;for (NSDictionary *volume in evidence[@"volumes"]) if ([volume[@"state"] isEqual:@"observed"]) observed++;
    if (observed) [text appendFormat:@"；%lu 个卷有前后空闲空间观测，含其他进程影响，不能归为本次释放",(unsigned long)observed];
    for (NSDictionary *volume in evidence[@"volumes"]) {
        if ([volume[@"state"] isEqual:@"observed"]) {
            [text appendFormat:@"\n卷 %@：空闲空间变化 %+lld B；可用空间变化 %+lld B；观察间隔 %.3f 秒。",
                volume[@"volumeID"],[volume[@"freeBytesDelta"] longLongValue],[volume[@"availableBytesDelta"] longLongValue],[volume[@"elapsedSeconds"] doubleValue]];
        } else [text appendFormat:@"\n卷 %@：%@，空间变化未取得完整观测。",volume[@"volumeID"],
            [volume[@"state"] isEqual:@"recording"] ? @"采集中" : [volume[@"state"] isEqual:@"overflow"] ? @"数值超限" : @"观测不可用"];
        if ([volume[@"closeErrno"] unsignedIntegerValue]) [text appendFormat:@" 观测句柄关闭失败（errno %@）。",volume[@"closeErrno"]];
    }
    return text;
}

// A compact link to the last record, never a claim that cleanup is live or the app is empty.
static inline NSString *axs_cachekeeper_presentation_app_record(NSDictionary *report) {
    if (![report isKindOfClass:NSDictionary.class] || !report.count) return @"尚无清理记录";
    NSString *phase=[report[@"phase"] isKindOfClass:NSString.class] ? report[@"phase"] : nil;
    if ([report[@"failed"] unsignedIntegerValue] || [phase isEqual:@"error"]) return @"上次记录：有失败 · 查看详情";
    if ([phase isEqual:@"waiting"]) return @"上次记录：等待处理";
    if ([phase isEqual:@"cleaning"]) return @"上次记录：清理中";
    if ([phase isEqual:@"complete"] && [report[@"coverageComplete"] isKindOfClass:NSNumber.class] &&
        ![report[@"coverageComplete"] boolValue]) return @"上次记录：覆盖未完整";
    return @"清理记录 · 查看详情";
}

// Display-only contracts. Directory coverage never inherits app discovery coverage;
// cleanup byte counters never substitute for a directory size snapshot.
static inline NSString *axs_cachekeeper_presentation_time(id updated) {
    if (![updated isKindOfClass:NSDate.class]) return @"时间未知";
    NSDateFormatter *formatter=[NSDateFormatter new];
    formatter.locale=[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat=@"yyyy-MM-dd HH:mm:ss";
    formatter.timeZone=NSTimeZone.localTimeZone;
    return [formatter stringFromDate:updated];
}
static inline NSString *axs_cachekeeper_presentation_saved_runtime(NSDictionary *record, NSString *panelVersion) {
    NSDictionary *runtime=axs_cachekeeper_runtime_info_projection(record[@"runtimeInfo"]);
    NSString *time=axs_cachekeeper_presentation_time(record[@"updated"]);
    if (!runtime) return [NSString stringWithFormat:@"%@（%@）；不能验证当前模式",record[@"runtimeInfo"] ? @"来源版本无效" : @"来源版本未记录",time];
    NSString *version=runtime[@"packageVersion"];
    BOOL validPanel=axs_cachekeeper_runtime_version_valid(panelVersion);
    if (!validPanel) return [NSString stringWithFormat:@"来源 %@（%@）；面板版本未知，不能验证当前模式",version,time];
    if (![version isEqual:panelVersion]) return [NSString stringWithFormat:@"旧版记录 %@（%@）；不能验证当前模式",version,time];
    return [NSString stringWithFormat:@"同版历史记录 %@（%@）；当前模式效果仍需核验",version,time];
}
static inline BOOL axs_cachekeeper_presentation_needs_host_version(NSString *bundle) {
    return [bundle isEqual:@"com.tencent.mqq"] || [bundle isEqual:AxsCacheKeeperGurdHostBundle];
}
// 适配范围只解释当前版本能核验什么，不能作为实际清理或限写的授权。
static inline NSString *axs_cachekeeper_presentation_special_scope(NSString *bundle,NSDictionary *release) {
    if ([bundle isEqual:@"com.baidu.netdisk"]) return @"普通图片的处理记录见图片 SDK 缓存。网盘主体资源尚未适配，下载、离线和上传数据不在图片规则内。";
    if ([bundle isEqual:@"com.360buy.jdmobile"]) return @"京东专属缓存尚未适配。标准目录的清理记录仅覆盖对应目录。";
    if ([bundle isEqual:@"app.swiftgram.ios"]) return @"聊天媒体由 Swiftgram 管理。自动清理未接入账号的媒体索引，可按下方指引手动管理。";
    if (!axs_cachekeeper_presentation_needs_host_version(bundle)) return nil;
    BOOL qq=[bundle isEqual:@"com.tencent.mqq"];
    NSString *version=release[@"version"],*build=release[@"build"];
    NSString *scope=qq ? @"QQ 仅核验 QMusic 图片，不覆盖聊天附件。" : @"抖音 Gurd 离线资源未启用写入限制。";
    if (![version isKindOfClass:NSString.class] || !version.length || ![build isKindOfClass:NSString.class] || !build.length)
        return [scope stringByAppendingString:@"安装版本未确认。"];
    BOOL matched=qq ? axs_cachekeeper_qq_image_identity(bundle.UTF8String,version.UTF8String,build.UTF8String) :
        axs_cachekeeper_gurd_matches_host_metadata(bundle,version,build);
    return [scope stringByAppendingString:matched ? @"版本匹配，仍需核验实际实例和可清范围。" : @"当前安装版本不匹配，未启用这项专属清理。"];
}
// 仅展示严格校验后的最后一条操作。保存记录的插件可能和实际发起操作的插件不同。
static inline NSString *axs_cachekeeper_presentation_gurd_operation(NSDictionary *operation) {
    NSString *phase=operation[@"phase"],*reason=operation[@"reason"];
    if ([phase isEqual:@"observed"]) {
        if (![operation[@"scopeProof"][@"state"] isEqual:@"complete"]) return @"旧版采样范围未记录，无法核验清理结果";
        NSDictionary *before=operation[@"before"],*after=operation[@"after"];
        return [NSString stringWithFormat:@"采样条目 %@ → %@，逻辑字节 %@ → %@。未测量实际释放空间",
            before[@"entries"],after[@"entries"],before[@"logicalBytes"],after[@"logicalBytes"]];
    }
    if ([phase isEqual:@"submitted"]) return @"已提交，未确认完成";
    if ([phase isEqual:@"interruptedAfterSubmission"]) return [operation[@"submission"] isEqual:@"submitted"] ?
        @"已提交，后续核验中断，结果未知" : @"调用中断，提交结果未知";
    if ([phase isEqual:@"cancelled"]) return @"已取消，未提交清理";
    if ([phase isEqual:@"preparing"] || [phase isEqual:@"samplingBefore"]) return @"当时正在准备，未提交清理";
    if (![phase isEqual:@"skipped"]) return @"没有可核验的提交记录";
    NSDictionary *reasons=@{@"scopeUnproven":@"可清范围未确认",@"unsupportedHost":@"抖音版本不支持",
        @"scopeNotAuthorized":@"目录未获授权",@"excludedOverlap":@"涉及已排除目录",@"beforeSampleFailed":@"清理前采样失败",
        @"appDisabled":@"当时未开启",@"installationUnverified":@"安装身份未确认",@"configurationInvalid":@"配置无效",
        @"identityMismatch":@"应用身份不匹配",@"noBackgroundTime":@"后台时间不足",@"hostNotReady":@"组件未就绪"};
    return [(reasons[reason] ?: @"已跳过") stringByAppendingString:@"，未提交清理"];
}
// 同一份已校验的回执中，实例号只属于当前图片引擎。连续刷新可跨配置代次，不能跨安装或模式。
static inline NSString *axs_cachekeeper_presentation_image_pair(NSDictionary *record) {
    NSDictionary *observation=record[@"writeObservation"];
    NSArray *epochs=observation[@"epochs"],*evidence=record[@"ownerWriteEvidence"][@"epochs"];
    NSDictionary *latest=epochs.lastObject;
    if (!latest || [latest[@"enabled"] boolValue] || ![observation[@"schemaVersion"] isEqual:@3]) return nil;
    NSString *missing=@"实例记录不完整，无法核对关闭前后的写入";
    if (evidence.count!=epochs.count || [observation[@"truncated"] boolValue] || [observation[@"overflow"] boolValue]) return missing;
    for (NSDictionary *row in evidence) if ([row[@"omitted"] boolValue]) return missing;
    // 同一次关闭可能出现多次前台刷新。最近一次写入仍按单阶段展示，配对则查整个连续关闭窗口。
    NSUInteger firstOff=epochs.count;
    BOOL forwarded=NO;
    while (firstOff) {
        NSDictionary *epoch=epochs[firstOff-1];
        if ([epoch[@"enabled"] boolValue] || ![epoch[@"installation"] isEqual:latest[@"installation"]]) break;
        firstOff--;
        if ([evidence[firstOff][@"owners"] count]) forwarded=YES;
    }
    if (!forwarded) return nil;
    NSString *priorMode=firstOff ? epochs[firstOff-1][@"mode"] : nil;
    for (NSUInteger i=firstOff;i>0;) {
        NSDictionary *epoch=epochs[--i];
        if (![epoch[@"installation"] isEqual:latest[@"installation"]] || ![epoch[@"enabled"] boolValue] ||
            [epoch[@"mode"] isEqual:@"clean"] || ![priorMode isEqual:epoch[@"mode"]]) break;
        for (NSUInteger j=firstOff;j<epochs.count;j++) {
            if ([epoch[@"configuration"] unsignedLongLongValue]>=[epochs[j][@"configuration"] unsignedLongLongValue]) continue;
            for (NSDictionary *before in evidence[i][@"owners"]) for (NSDictionary *after in evidence[j][@"owners"]) {
                if (![before[@"owner"] isEqual:after[@"owner"]]) continue;
                if (([before[@"dataBlocked"] boolValue] && [after[@"dataForwarded"] boolValue]) ||
                    ([before[@"extendedBlocked"] boolValue] && [after[@"extendedForwarded"] boolValue]))
                    return @"记录中，同一实例的同一入口在关闭前有拦截、关闭后有放行。放行未核实落盘";
            }
        }
    }
    return @"尚未匹配到同一实例的同一入口";
}
// 最新阶段独立统计，关闭前的拦截不能算到关闭后的写入中。
static inline NSString *axs_cachekeeper_presentation_image_writes(NSDictionary *observation) {
    if (!observation) return @"非空写入未记录";
    if (![observation[@"schemaVersion"] isEqual:@3]) return @"旧版记录未区分空与非空写入";
    NSDictionary *epoch=[observation[@"epochs"] lastObject];
    if (!epoch) return @"尚无可归属的写入阶段";
    NSDictionary *data=epoch[@"data"],*extended=epoch[@"extended"];
    if ([observation[@"overflow"] boolValue] || [data[@"overflow"] boolValue] || [extended[@"overflow"] boolValue])
        return @"写入计数已溢出，无法核实最新阶段";
    NSString *stage=![epoch[@"enabled"] boolValue] ? @"关闭期间" : ([epoch[@"mode"] isEqual:@"clean"] ? @"只清理期间" : @"限制模式期间");
    unsigned long long blocked=[data[@"nonemptyBlocked"] unsignedLongLongValue]+[extended[@"nonemptyBlocked"] unsignedLongLongValue];
    unsigned long long allowed=[data[@"nonemptyAllowed"] unsignedLongLongValue]+[extended[@"nonemptyAllowed"] unsignedLongLongValue];
    NSString *result=blocked || allowed ? [NSString stringWithFormat:@"非空写入拦截 %llu 次，放行 %llu 次",blocked,allowed] : @"未观察到非空写入";
    if (allowed) result=[result stringByAppendingString:@"。放行仅代表转交原调用，未核实落盘"];
    if ([observation[@"truncated"] boolValue]) result=[result stringByAppendingString:@"。早期记录已截断"];
    return [NSString stringWithFormat:@"最近记录的%@：%@",stage,result];
}
static inline NSString *axs_cachekeeper_presentation_cleanup_scope(NSDictionary *report) {
    NSMutableString *text=[NSMutableString stringWithFormat:@"APP 已保存轮次的全部清理范围（非本目录统计）\n状态记录时间：%@",
        axs_cachekeeper_presentation_time(report[@"updated"])];
    NSDictionary *history=axs_cachekeeper_cleanup_history_projection(report,NO);
    if (!history) return [text stringByAppendingString:@"\n清理历史无效；该轮时间、配置和删除证据不能确认"];
    NSString *identifier=report[@"confirmedRoundID"];
    NSDictionary *round=nil;
    for (NSDictionary *candidate in history[@"cleanupHistory"][@"rounds"])
        if ([candidate[@"roundID"] isEqual:identifier]) {round=candidate;break;}
    NSDictionary *effective=history[@"lastEffectiveCleanup"];
    if (!round && [effective[@"roundID"] isEqual:identifier]) round=effective;
    // Status-only writes refresh updated while keeping the preceding round. Only a
    // validated matching terminal supplies its time; another round never substitutes.
    if (round) {
        [text appendFormat:@"\n该轮结束时间：%@",axs_cachekeeper_presentation_time(round[@"finishedAt"])];
        if ([round[@"endReason"] unsignedIntegerValue]==4) [text appendString:@"；该轮已中止"];
        if ([round[@"failed"] unsignedIntegerValue]) [text appendFormat:@"；该轮失败 %@ 项",round[@"failed"]];
        if (![round[@"coverageComplete"] boolValue]) [text appendString:@"；该轮覆盖未完整"];
    } else [text appendString:@"\n该轮结束时间未记录或未确认"];
    NSDictionary *context=round ? round[@"context"] : history[@"cleanupContext"];
    if ([context[@"state"] isEqual:@"recorded"]) {
        NSString *mode=@{@"auto":@"自动",@"clean":@"只清理",@"prevent":@"限制缓存并清理"}[context[@"mode"]];
        [text appendFormat:@"\n该回执配置：%@ · 插件 %@ · APP %@（构建 %@）；当前配置效果仍需核验",
            mode,context[@"packageVersion"],context[@"appVersion"] ?: @"未记录",context[@"appBuild"] ?: @"未记录"];
    } else [text appendString:@"\n该回执配置未记录"];
    id raw=round ? round[@"releaseEvidence"] : report[@"releaseEvidence"];
    if (axs_cachekeeper_release_keys(raw,@[@"state"]) && [raw[@"state"] isEqual:@"notRecorded"])
        [text appendString:@"\n该轮删除证据未记录；物理释放量未测定"];
    else {
        NSDictionary *evidence=axs_cachekeeper_cleanup_token(identifier) ? axs_cachekeeper_release_evidence_projection(raw,identifier) : nil;
        NSString *summary=evidence ? axs_cachekeeper_presentation_release_evidence(evidence) :
            (raw ? @"该轮删除证据无效；物理释放量未测定" : @"该轮删除证据未记录；物理释放量未测定");
        [text appendFormat:@"\n%@",[summary stringByReplacingOccurrencesOfString:@"本轮" withString:@"该轮"]];
    }
    return text;
}
static inline NSUInteger axs_cachekeeper_presentation_deferred(NSDictionary *receipt) {
    return receipt[@"deferred"] ? [receipt[@"deferred"] unsignedIntegerValue] :
        [receipt[@"recent"] unsignedIntegerValue]+[receipt[@"changed"] unsignedIntegerValue];
}
static inline NSString *axs_cachekeeper_presentation_round_state(NSDictionary *receipt) {
    if ([receipt[@"skipped"] boolValue]) return @"本轮未重扫（残留为上轮登记）";
    if ([receipt[@"cancelled"] boolValue]) return @"已中止";
    if (![receipt[@"complete"] boolValue]) return @"尚未完成";
    if (![receipt[@"measurementComplete"] boolValue]) return @"测量未完成，残留数量与大小未知";
    if ([receipt[@"failed"] unsignedIntegerValue]) return [NSString stringWithFormat:@"失败（%@ 项）",receipt[@"failed"]];
    if (!receipt[@"coverageComplete"]) return @"本目录覆盖未知（旧回执缺少覆盖记录）";
    if (![receipt[@"coverageComplete"] boolValue]) return @"本目录未完整覆盖";
    if ([receipt[@"unresolved"] unsignedIntegerValue]) return @"待识别";
    if (axs_cachekeeper_presentation_deferred(receipt)) return @"等待延期文件";
    if ([receipt[@"remaining"] unsignedIntegerValue]) return [NSString stringWithFormat:@"部分完成（待处理 %@ 项）",receipt[@"remaining"]];
    if ([receipt[@"retainedSubtreeCount"] unsignedIntegerValue]) return @"已检查（有整目录保留范围）";
    if ([receipt[@"protected"] unsignedIntegerValue]) return @"已检查（有受保护文件保留）";
    return @"本轮处理结束（不代表目录为空）";
}
static inline NSString *axs_cachekeeper_presentation_allocation(id value) {
    NSDictionary *allocation=axs_cachekeeper_allocation_projection(value);
    if (!allocation) return @"文件已分配量未知（记录无效）";
    if ([allocation[@"state"] isEqual:@"invalidMetadata"]) return @"文件元数据发生变化，已分配量未知";
    NSString *coverage=[allocation[@"state"] isEqual:@"complete"] ? @"" :
        ([allocation[@"state"] isEqual:@"inodeLimit"] ? @"（去重达到上限，未完整计量）" : @"（部分读取）");
    return [NSString stringWithFormat:@"文件已分配快照：%.2f MB%@；本次检测去重后的目录贡献，共享引用与可回收空间未核实",
        [allocation[@"allocatedBytes"] doubleValue]/1048576.0,coverage];
}
static inline BOOL axs_cachekeeper_presentation_denied(NSDictionary *record) {
    for (NSDictionary *error in record[@"scanDiagnostics"][@"errors"])
        if ([error[@"reason"] isEqual:@"permissionDenied"]) return YES;
    return NO;
}
static inline NSString *axs_cachekeeper_presentation_scan_record(NSDictionary *record) {
    NSString *state=record[@"scanProgress"][@"state"];
    if ([state isEqual:@"running"]) return @"检测记录：进行中";
    if ([state isEqual:@"cancelled"]) return @"上次检测已取消";
    if ([state isEqual:@"interrupted"]) return @"上次检测已中断";
    if ([state isEqual:@"saveFailed"]) return @"上次检测保存失败";
    if ([state isEqual:@"identityChanged"]) return @"上次检测时应用或目录已变化";
    if (!state && !record[@"complete"]) return nil;
    if ((!state || [state isEqual:@"complete"]) && [record[@"complete"] isEqual:@YES] &&
        (!record[@"scanDiagnostics"] || [record[@"scanDiagnostics"][@"measurementComplete"] isEqual:@YES])) return @"上次检测完整";
    return axs_cachekeeper_presentation_denied(record) ? @"上次检测不完整 · 部分内容权限不足" : @"上次检测不完整 · 查看详情";
}
// 检测记录只对应响应当时的桌面插件，不能证明 APP 内的限写已经生效。
static inline NSString *axs_cachekeeper_presentation_service(NSDictionary *record,NSString *panelVersion) {
    NSString *version=record[@"scanServiceVersion"];
    if (!axs_cachekeeper_runtime_version_valid(version)) return @"检测服务版本未确认。更新后请重载桌面再检测";
    if (!axs_cachekeeper_runtime_version_valid(panelVersion)) return [NSString stringWithFormat:@"检测服务 %@，面板版本未知",version];
    if ([version isEqual:panelVersion]) return [NSString stringWithFormat:@"检测服务 %@，与面板一致",version];
    return [NSString stringWithFormat:@"检测服务 %@，与面板 %@ 不一致。请重载桌面后重新检测",version,panelVersion];
}
static inline NSString *axs_cachekeeper_presentation_batch(NSDictionary *batch) {
    NSString *state=batch[@"scanState"];
    if (![state isEqual:@"complete"] && ![state isEqual:@"partial"]) return nil;
    NSUInteger total=[batch[@"total"] unsignedIntegerValue],done=[batch[@"completed"] unsignedIntegerValue];
    NSUInteger partial=[batch[@"partialCount"] unsignedIntegerValue];
    if (!total || done!=total || partial>done || (partial>0)!=[state isEqual:@"partial"] || [batch[@"remaining"] count])
        return @"批量检测计数不一致，请重新检测";
    return [NSString stringWithFormat:@"上次批量检测共 %lu 个应用，完整 %lu 个，部分 %lu 个",(unsigned long)total,(unsigned long)(done-partial),(unsigned long)partial];
}
static inline NSString *axs_cachekeeper_presentation_snapshot(NSDictionary *row, id updated) {
    if (!row[@"bytes"]) return @"大小待检测（自动发现尚无大小快照）";
    NSString *coverage=[row[@"complete"] boolValue] ? @"" : @"（未统计完整）";
    if (coverage.length && axs_cachekeeper_presentation_denied(row)) coverage=@"（未统计完整，部分内容权限不足）";
    NSString *logical=[NSString stringWithFormat:@"大小快照（%@）：%.2f MB%@；非实时占用",
        axs_cachekeeper_presentation_time(updated),[row[@"bytes"] doubleValue]/1048576.0,
        coverage];
    return row[@"allocationObservation"] ? [logical stringByAppendingFormat:@"\n%@",axs_cachekeeper_presentation_allocation(row[@"allocationObservation"])] : logical;
}
static inline NSString *axs_cachekeeper_presentation_receipt(NSDictionary *receipt, NSDictionary *appReport) {
    NSMutableString *text=[NSMutableString stringWithFormat:@"清理记录（%@）：%@\n清理分类统计，非目录总占用；字节为逻辑长度，非实测释放空间。",
        axs_cachekeeper_presentation_time(receipt[@"updated"]),axs_cachekeeper_presentation_round_state(receipt)];
    BOOL skipped=[receipt[@"skipped"] boolValue];
    if (!skipped && receipt[@"removed"]) {
        [text appendFormat:@"\n已删除 %@ 项",receipt[@"removed"]];
        if (receipt[@"bytes"]) [text appendFormat:@" · %.2f MB",[receipt[@"bytes"] doubleValue]/1048576.0];
    }
    if ([receipt[@"measurementComplete"] boolValue] || skipped) {
        if (!skipped && receipt[@"protected"]) [text appendFormat:@"\n受保护文件 %@ 项",receipt[@"protected"]];
        for (NSString *key in @[@"remaining",@"deferred",@"unresolved"]) {
            NSUInteger count=[key isEqual:@"deferred"] ? axs_cachekeeper_presentation_deferred(receipt) : [receipt[key] unsignedIntegerValue];
            if (!count) continue;
            NSString *label=[key isEqual:@"remaining"] ? @"待处理" : [key isEqual:@"deferred"] ? @"延期" : @"待识别";
            [text appendFormat:@"\n%@%@: %lu 项",skipped ? @"上轮登记" : @"",label,(unsigned long)count];
            id bytes=receipt[[key stringByAppendingString:@"Bytes"]];
            if (bytes) [text appendFormat:@" · %.2f MB",[bytes doubleValue]/1048576.0];
        }
    }
    if ([receipt[@"failed"] unsignedIntegerValue]) [text appendFormat:@"\n失败 %@ 项",receipt[@"failed"]];
    NSUInteger retained=[receipt[@"retainedSubtreeCount"] unsignedIntegerValue];
    if (retained) [text appendFormat:@"\n整目录保留 %lu 处，内部未遍历，其文件数量和大小未计入清理文件统计；不能据此认定目录为空。",(unsigned long)retained];
    if (appReport[@"coverageComplete"] && ![appReport[@"coverageComplete"] boolValue])
        [text appendFormat:@"\nAPP 汇总覆盖未完整（APP 回执时间：%@）；本目录状态按本目录回执判断。",axs_cachekeeper_presentation_time(appReport[@"updated"])];
    if ([receipt[@"error"] length]) [text appendFormat:@"\n%@",receipt[@"error"]];
    if (appReport[@"confirmedRoundID"] || appReport[@"releaseEvidence"])
        [text appendFormat:@"\n%@",axs_cachekeeper_presentation_cleanup_scope(appReport)];
    return text;
}
static inline NSString *axs_cachekeeper_presentation_inspection(NSDictionary *report) {
    NSString *state=[report[@"cancelled"] boolValue] ? @"已停止（部分结果）" :
        ![report[@"complete"] boolValue] ? @"正在分批读取" :
        [report[@"coverageComplete"] boolValue] ? @"枚举完成" : @"结束但未完整读取";
    return [NSString stringWithFormat:@"深度检测记录（%@）：%@\n读取 %@ 个普通文件，%.2f MB（读取期间观察，非实时占用）",
        axs_cachekeeper_presentation_time(report[@"updated"]),state,report[@"files"] ?: @0,[report[@"bytes"] doubleValue]/1048576.0];
}
