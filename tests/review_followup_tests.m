#import <Foundation/Foundation.h>
#import "../AxsCacheKeeperPolicy.h"
#import "../AxsCacheKeeperDirectories.h"
#import "../AxsCacheKeeperRecords.h"
#import "../AxsCacheKeeperCleanupRules.h"
#import "../AxsCacheKeeperSweep.h"
#import "../AxsCacheKeeperCleanupSchedule.h"
#import "../AxsCacheKeeperCleanupJob.h"
#import "../AxsCacheKeeperProcessObservation.h"
#import "../AxsCacheKeeperDependencySnapshot.h"
#import "../AxsCacheKeeperInspection.h"
#import "../AxsCacheKeeperSelection.h"
#include <unistd.h>
#include <errno.h>

static void ckcheck(BOOL value, NSString *message) {
    if (!value) { fprintf(stderr,"FAIL: review followup: %s\n",message.UTF8String);exit(1); }
}
static NSString *ckdir(NSString *parent,NSString *relative) {
    NSString *path=[parent stringByAppendingPathComponent:relative];
    ckcheck([NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil],@"建立夹具目录");return path;
}
static void ckput(NSString *path,NSString *contents) {
    ckcheck([contents writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil],@"写入夹具文件");
}
static NSArray<NSString *> *ckfailedDiscovery(NSURL *home,NSError **error) {
    (void)home;
    *error=[NSError errorWithDomain:NSPOSIXErrorDomain code:EACCES userInfo:nil];
    return @[];
}
static void ckfinish(AxsCacheKeeperSweep *sweep) {
    for (NSUInteger n=0;n<10000 && !sweep.complete && !sweep.cancelled;n++) [sweep advance:8 shouldContinue:^BOOL {return YES;}];
    ckcheck(sweep.complete && !sweep.cancelled,@"清理范围应完成");
}
static void ckpreflight(AxsCacheKeeperSweep *sweep) {
    for (NSUInteger n=0;n<10000 && sweep.checking && !sweep.complete;n++) [sweep advancePreflight:4];
    ckcheck(!sweep.checking && !sweep.complete && sweep.removed==0,@"预检完成且尚未删除");
}
static NSString *cksignature(NSString *bundle) {
    return [NSString stringWithFormat:@"instance-I:%lu",(unsigned long)[AxsCacheKeeperProcessObservation revisionForBundle:bundle]];
}
void axs_cachekeeper_run_review_followup_tests(NSString *fixture) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *home=ckdir(fixture,@"review-followup"), *bundle=@"test.review.followup";
    NSTimeInterval future=NSDate.date.timeIntervalSince1970+600;
    AxsCacheKeeperSweep *(^sweep)(NSString *,NSDictionary *,NSString *)=^AxsCacheKeeperSweep *(NSString *root,NSDictionary *state,NSString *version) {
        return [[AxsCacheKeeperSweep alloc] initWithRoot:root bundle:bundle version:version containerPath:home state:state clock:^NSTimeInterval {return future;}];
    };
    [AxsCacheKeeperCleanupRules removeAllRulesForTesting];

    // 预检后原路径被重建，旧轮不得进入新容器。重新发现后才能处理新文件。
    NSString *live=ckdir(fixture,@"container-reuse"),*retired=[fixture stringByAppendingPathComponent:@"retired-container"];
    NSString *cache=ckdir(live,@"Library/Caches"),*file=[cache stringByAppendingPathComponent:@"sample.dat"];
    NSDictionary *scope=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_container_scope_for_home:live];
    ckput(file,@"before");ckput([live stringByAppendingPathComponent:@"keep"],@"necessary");
    ckcheck(scope && [scope isEqual:[AxsCacheKeeperCleanupSchedule axs_cachekeeper_container_scope_for_home:live]] &&
        ![AxsCacheKeeperCleanupSchedule axs_cachekeeper_container_scope_for_home:file],@"容器内容变化不换代，普通文件不能成为数据容器");
    NSDictionary *rootsBefore=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:nil scope:scope revision:0 manual:NO now:100 reader:axs_cachekeeper_discover_cache_roots];
    NSDictionary *candidatesBefore=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:nil scope:scope revision:0 manual:NO now:100 reader:axs_cachekeeper_purge_candidates];
    ckdir(live,@"tmp");ckdir(live,@"Library/NewResource");
    ckcheck([rootsBefore[@"paths"] isEqual:@[@"Library/Caches"]] &&
        [AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:rootsBefore scope:scope revision:0 manual:NO now:129.99 reader:axs_cachekeeper_discover_cache_roots]==rootsBefore,@"同一代 30 秒内复用发现结果");
    NSDictionary *afterExit=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:rootsBefore scope:scope revision:1 manual:NO now:101 reader:axs_cachekeeper_discover_cache_roots];
    NSDictionary *manualCandidates=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:candidatesBefore scope:scope revision:0 manual:YES now:101 reader:axs_cachekeeper_purge_candidates];
    ckcheck([afterExit[@"paths"] containsObject:@"tmp"] && [manualCandidates[@"paths"] containsObject:@"Library/NewResource"],@"执行代次变化和手动重查立即发现新目录");
    for (NSNumber *timestamp in @[@99,@130]) {
        NSDictionary *expired=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:rootsBefore scope:scope revision:0 manual:NO now:timestamp.doubleValue reader:axs_cachekeeper_discover_cache_roots];
        ckcheck([expired[@"paths"] containsObject:@"tmp"],@"时钟回退或满 30 秒必须重查");
    }
    NSDictionary *readFailed=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:afterExit scope:scope revision:2 manual:NO now:102 reader:ckfailedDiscovery];
    ckcheck([readFailed[@"paths"] isEqual:afterExit[@"paths"]] && [readFailed[@"error"] length],@"同一容器发现失败保留已知范围和错误");
    AxsCacheKeeperCleanupJob *(^makeJob)(void)=^{
        AxsCacheKeeperSweep *item=[[AxsCacheKeeperSweep alloc] initWithRoot:cache bundle:bundle version:@"1" containerPath:live state:@{} clock:^NSTimeInterval{return future;}];
        return [[AxsCacheKeeperCleanupJob alloc] initWithSweeps:@[item] signature:@"unchanged" instance:@"" clock:^NSTimeInterval{return 100;}];
    };
    AxsCacheKeeperCleanupJob *containerJob=makeJob();
    __block NSError *gateError=nil;
    BOOL (^matches)(void)=^BOOL{return [AxsCacheKeeperCleanupSchedule axs_cachekeeper_validate_scope:scope home:live error:&gateError];};
    for (NSUInteger i=0;i<100 && containerJob.phase==AxsCacheKeeperCleanupPhaseChecking;i++) [containerJob advanceCycleWithPerRootLimit:8 gate:matches];
    ckcheck(containerJob.phase==AxsCacheKeeperCleanupPhaseReady && !containerJob.removed,@"原容器预检后尚未删除");
    ckcheck([fm moveItemAtPath:live toPath:retired error:NULL] && ![AxsCacheKeeperCleanupSchedule axs_cachekeeper_container_scope_for_home:live],@"容器缺失不能继续旧任务");
    ckdir(live,@"Library/Caches");ckput(file,@"after");
    NSString *required=[ckdir(live,@"Documents") stringByAppendingPathComponent:@"draft"];
    ckput(required,@"keep");
    NSDictionary *replacement=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_container_scope_for_home:live];
    ckcheck(replacement && !matches(),@"同路径物理替换必须使旧范围失效");
    [containerJob advanceCycleWithPerRootLimit:8 gate:matches];
    ckcheck(containerJob.endReason==AxsCacheKeeperCleanupEndReasonCancelled && !containerJob.removed && [fm fileExistsAtPath:file] &&
        [fm fileExistsAtPath:[retired stringByAppendingPathComponent:@"Library/Caches/sample.dat"]],@"旧轮停止且两个容器均保留");
    ckcheck(gateError.localizedDescription.length>0,@"生产分片校验必须返回容器换代原因");
    NSDictionary *newRoots=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:afterExit scope:replacement revision:1 manual:NO now:102 reader:axs_cachekeeper_discover_cache_roots];
    NSDictionary *failedNew=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:afterExit scope:replacement revision:1 manual:NO now:102 reader:ckfailedDiscovery];
    ckcheck([newRoots[@"paths"] isEqual:@[@"Library/Caches"]] && ![failedNew[@"paths"] count] && [failedNew[@"error"] length],@"换代后不复用旧发现，失败也不能带入旧目录");
    AxsCacheKeeperCleanupJob *fresh=makeJob();
    for (NSUInteger i=0;i<100 && fresh.phase!=AxsCacheKeeperCleanupPhaseFinished;i++)
        [fresh advanceCycleWithPerRootLimit:8 gate:^BOOL{return [AxsCacheKeeperCleanupSchedule axs_cachekeeper_validate_scope:replacement home:live error:NULL];}];
    ckcheck(fresh.endReason==AxsCacheKeeperCleanupEndReasonCompleted && fresh.removed==1 && ![fm fileExistsAtPath:file] &&
        [[NSString stringWithContentsOfFile:required encoding:NSUTF8StringEncoding error:NULL] isEqual:@"keep"],@"重新预检后只清新容器标准缓存，保留草稿");

    // A malformed exclusion must revoke cleanup, not silently become an empty exclusion list.
    NSString *configHome=ckdir(home,@"configuration-boundary");
    NSString *configRoot=ckdir(configHome,@"Library/Caches");
    NSString *unique=[configRoot stringByAppendingPathComponent:@"keep-me"];
    ckput(unique,@"unique contents");
    NSString *configFile=[configHome stringByAppendingPathComponent:@"appEnabled.plist"];
    NSString *selectionFile=[configHome stringByAppendingPathComponent:@"directories.plist"];
    for (NSDictionary *bad in @[@{@"enabled":@YES,@"excludedPaths":@"Library/Caches/keep-me"},
        @{@"enabled":@YES,@"excludedPaths":@[@1]},@{@"enabled":@YES,@"excludedPaths":@[@"../outside"]},
        @{@"enabled":@YES,@"autoDiscover":@"yes"},@{@"enabled":@YES,@"mode":@"unknown"}]) {
        ckcheck(!axs_cachekeeper_app_enabled(bad),@"坏配置不能授予后台清理或网络限制资格");
        ckcheck([@{bundle:bad} writeToFile:configFile atomically:YES],@"写坏配置夹具");
        NSData *before=[NSData dataWithContentsOfFile:configFile];
        ckcheck(!axs_cachekeeper_edit_configuration(configFile),@"详情页写入入口拒绝坏嵌套配置");
        ckcheck(axs_cachekeeper_set_log_path(configHome,bundle,@"Library/alog",YES)!=nil,@"日志定级不能覆盖损坏的排除意图");
        ckcheck(axs_cachekeeper_set_excluded_path(configHome,bundle,@"Library/Caches/keep-me",YES)!=nil,@"保留开关不能归一化损坏配置");
        ckcheck([[NSData dataWithContentsOfFile:configFile] isEqual:before],@"拒绝写入后配置原始字节不变");
        AxsCacheKeeperSweep *blocked=[[AxsCacheKeeperSweep alloc] initWithRoot:configRoot bundle:bundle version:@"1" containerPath:configHome state:bad clock:^NSTimeInterval{return future;}];
        ckfinish(blocked);
        ckcheck(blocked.removed==0 && blocked.failed>0 && !blocked.measurementComplete &&
            [[NSString stringWithContentsOfFile:unique encoding:NSUTF8StringEncoding error:nil] isEqual:@"unique contents"],@"直接清理入口拒绝坏状态，文件原样保留且报告失败");
    }
    NSDictionary *validState=@{@"enabled":@YES,@"autoDiscover":@NO};
    ckcheck([@{bundle:validState} writeToFile:configFile atomically:YES],@"恢复合法配置");
    NSError *configError=nil;
    ckcheck(axs_cachekeeper_app_enabled(axs_cachekeeper_read_input(configFile,&configError)[bundle]) && !configError,@"配置修复后重新读取可恢复资格");
    AxsCacheKeeperSweep *inFlight=[[AxsCacheKeeperSweep alloc] initWithRoot:configRoot bundle:bundle version:@"1" containerPath:configHome state:validState clock:^NSTimeInterval{return future;}];
    ckpreflight(inFlight);
    ckcheck([@{bundle:@{@"enabled":@YES,@"excludedPaths":@1}} writeToFile:configFile atomically:YES],@"预检后损坏排除字段");
    [inFlight advance:8 shouldContinue:^BOOL {
        return axs_cachekeeper_cleanup_inputs(selectionFile,configFile,bundle,NULL,NULL);
    }];
    ckcheck(inFlight.cancelled && inFlight.removed==0 && [fm fileExistsAtPath:unique],@"预检后的坏配置使执行门停止，不能沿用旧快照删除");
    NSString *purgeRoot=ckdir(configHome,@"Library/Resources");
    NSString *purgeFile=[purgeRoot stringByAppendingPathComponent:@"recoverable"];
    [AxsCacheKeeperCleanupRules registerRule:[[AxsCacheKeeperAppRule alloc] initWithRuleID:@"consent-gate" revision:@"1" appVersion:@"1"
        cleanablePaths:@[@"Library/Resources"] retentionPaths:@[] dependencyPaths:@[]] forBundle:bundle];
    for (NSUInteger transition=0;transition<4;transition++) {
        ckput(purgeFile,@"recoverable resource");
        ckcheck([@{bundle:validState} writeToFile:configFile atomically:YES],@"纯非标准范围先取得启用资格");
        ckcheck(axs_cachekeeper_cleanup_inputs(selectionFile,configFile,bundle,NULL,NULL) &&
            !axs_cachekeeper_effective_paths(@[],validState,@[]).count,@"缺目录选择允许启用的纯非标准范围，无标准缓存根");
        AxsCacheKeeperSweep *purge=[[AxsCacheKeeperSweep alloc] initWithRoot:purgeRoot bundle:bundle version:@"1" containerPath:configHome state:validState clock:^NSTimeInterval{return future;}];
        ckpreflight(purge);
        if (transition==0) ckcheck([@{bundle:@{@"enabled":@NO,@"autoDiscover":@NO}} writeToFile:configFile atomically:YES],@"预检后关闭开关");
        if (transition==1) ckcheck([@{} writeToFile:configFile atomically:YES],@"预检后移除 APP 配置键");
        if (transition==2) ckcheck([fm removeItemAtPath:configFile error:nil],@"预检后配置文件消失");
        for (NSUInteger n=0;n<100 && !purge.complete && !purge.cancelled;n++)
            [purge advance:8 shouldContinue:^BOOL {return axs_cachekeeper_cleanup_inputs(selectionFile,configFile,bundle,NULL,NULL);}];
        if (transition<3) ckcheck(purge.cancelled && purge.removed==0 && [fm fileExistsAtPath:purgeFile],@"执行门撤回纯非标准范围资格，文件保留且零删除");
        else ckcheck(purge.complete && purge.removed==1 && ![fm fileExistsAtPath:purgeFile],@"未撤回资格的对照范围实际删除，夹具具有可删性");
    }
    [AxsCacheKeeperCleanupRules removeAllRulesForTesting];
    for (NSDictionary *badRequest in @[
        @{@"name":@"batch.plist",@"value":@{@"token":@"test",@"remaining":@1}},
        @{@"name":@"batch.plist",@"value":@{@"token":@"test",@"remaining":@[@1]}},
        @{@"name":@"inspectionRequest.plist",@"value":@{@"token":@"test",@"bundle":bundle,@"path":@"Library/Caches",@"cancel":@{}}},
        @{@"name":@"directories.plist",@"value":@{bundle:@"Library/Caches"}}
    ]) {
        NSString *path=[configHome stringByAppendingPathComponent:badRequest[@"name"]];
        ckcheck([badRequest[@"value"] writeToFile:path atomically:YES],@"写入坏请求");
        NSError *failure=nil;
        ckcheck(!axs_cachekeeper_read_input(path,&failure) && failure,@"共享服务读取入口拒绝坏容器或布尔字段");
    }
    ckcheck(axs_cachekeeper_input_schema(@{@"token":@"valid",@"bundle":bundle,@"path":@"Library/Caches",@"cancel":@YES},@"inspectionRequest.plist"),@"合法取消请求继续接受");
    ckcheck(axs_cachekeeper_edit_configuration([configHome stringByAppendingPathComponent:@"absent/appEnabled.plist"])!=nil,@"不存在的配置可初始化，区别于坏配置");
    for (NSDictionary *badHistory in @[
        @{@"name":@"snapshots.plist",@"value":@{bundle:@1}},
        @{@"name":@"snapshots.plist",@"value":@{bundle:@{@"rows":@[@1]}}},
        @{@"name":@"snapshots.plist",@"value":@{bundle:@{@"rows":@[@{@"path":@"Library/Caches",@"readOnly":@{}}]}}},
        @{@"name":@"snapshots.plist",@"value":@{bundle:@{@"rows":@[@{@"bytes":@[]}],@"error":@1}}},
        @{@"name":@"test.inspection.plist",@"value":@{@"reports":@[]}},
        @{@"name":@"test.inspection.plist",@"value":@{@"reports":@{@"Library/Caches":@1}}},
        @{@"name":@"test.inspection.plist",@"value":@{@"reports":@{@"Library/Caches":@{@"types":@{@"text":@1}}}}},
        @{@"name":@"test.auto.plist",@"value":@{@"directories":@{@"Library/Caches":@{@"retainedSubtrees":@[@1]}}}}
    ]) {
        NSString *file=[configHome stringByAppendingPathComponent:badHistory[@"name"]];
        ckcheck([badHistory[@"value"] writeToFile:file atomically:YES],@"写入损坏的历史或回执");
        NSData *original=[NSData dataWithContentsOfFile:file];NSError *failure=nil;
        ckcheck(!axs_cachekeeper_read_records(file,&failure) && failure,@"历史读写共同入口拒绝损坏的嵌套容器");
        ckcheck([[NSData dataWithContentsOfFile:file] isEqual:original],@"损坏历史保留原始字节");
    }
    NSDictionary *goodHistory=@{bundle:@{@"rows":@[@{@"path":@"Library/Caches",@"bytes":@1,@"complete":@YES}],@"recentScans":@[],@"updated":[NSDate dateWithTimeIntervalSince1970:100],@"futureField":@1}};
    NSString *historyFile=[configHome stringByAppendingPathComponent:@"snapshots.plist"];
    ckcheck([goodHistory writeToFile:historyFile atomically:YES] && [axs_cachekeeper_read_records(historyFile,NULL) isEqual:goodHistory],@"合法旧历史与未知扩展字段继续可读");
    NSDictionary *batch=@{@"token":@"save-test",@"remaining":@[bundle,@"test.next"],@"completed":@2,@"total":@4};
    NSDictionary *stopped=axs_cachekeeper_batch_result(batch,@"save-test",bundle,@"历史文件损坏");
    ckcheck([stopped[@"completed"] isEqual:@2] && [stopped[@"remaining"] isEqual:batch[@"remaining"]] && [stopped[@"error"] length],@"历史保存失败不虚增完成数、不丢失待处理项，批量停止并保留错误");
    NSDictionary *advanced=axs_cachekeeper_batch_result(batch,@"save-test",bundle,nil);
    ckcheck([advanced[@"completed"] isEqual:@3] && [advanced[@"remaining"] isEqual:@[@"test.next"]] && !advanced[@"error"],@"保存成功才推进批量回执");
    ckcheck(!axs_cachekeeper_batch_result(batch,@"stale",bundle,nil),@"旧请求不能推进新批量任务");
    __block NSUInteger writeAttempts=0;
    NSDictionary *pending=axs_cachekeeper_retry_batch_receipt(advanced,batch,^BOOL(NSDictionary *receipt) {
        writeAttempts++;return NO;
    });
    ckcheck([pending isEqual:advanced],@"回执保存失败保留待写内容");
    pending=axs_cachekeeper_retry_batch_receipt(pending,batch,^BOOL(NSDictionary *receipt) {
        writeAttempts++;return [receipt isEqual:advanced];
    });
    ckcheck(!pending && writeAttempts==2 && [advanced[@"completed"] isEqual:@3],@"写入恢复只补写一次既有回执，不重新推进完成数");
    ckcheck(!axs_cachekeeper_retry_batch_receipt(advanced,@{@"token":@"new-request"},^BOOL(NSDictionary *receipt) {
        writeAttempts++;return YES;
    }) && writeAttempts==2,@"新请求使待补写的旧回执失效");

    // 名称保护不能过滤用户保留意图；真正执行父根清理，排除内容须逐个完整。
    NSArray *excluded=[@[@"Library/Caches/database",@"Library/Caches/sqlite",@"Library/Caches/realm",
        @"Library/Caches/state.json",@"Library/Caches/state.plist",@"Library/Caches/state.db"] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableDictionary *previous=[@{@"enabled":@YES,@"mode":@"auto",@"urlCache":@NO,@"autoDiscover":@NO,
        @"fullClear":@NO,@"excludedPaths":excluded} mutableCopy];
    NSMutableArray *payloads=[NSMutableArray new];
    for (NSString *relative in excluded) {
        NSString *path=[ckdir(home,relative) stringByAppendingPathComponent:@"unique"];
        ckput(path,@"must stay");[payloads addObject:path];
    }
    NSString *root=[home stringByAppendingPathComponent:@"Library/Caches"];
    NSString *ordinary=[root stringByAppendingPathComponent:@"ordinary"];ckput(ordinary,@"can go");
    NSDictionary *normalized=axs_cachekeeper_app_state(previous,YES);
    ckcheck([axs_cachekeeper_exclusions(normalized) isEqual:excluded] && !normalized[@"fullClear"],@"迁移保留格式词排除，移除旧 fullClear");
    AxsCacheKeeperSweep *excludedSweep=sweep(root,normalized,@"1.0");ckfinish(excludedSweep);
    ckcheck(excludedSweep.removed==1 && ![fm fileExistsAtPath:ordinary],@"独立缓存恰好删除一项");
    for (NSString *path in payloads) ckcheck([[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] isEqual:@"must stay"],@"已排除内容完整保留");
    ckcheck(axs_cachekeeper_exclusions(@{@"excludedPaths":@[@"../outside",@"/absolute",@"a//b"]}).count==0,@"越界/无效排除路径仍被拒绝");
    for (NSNumber *network in @[@NO,@YES]) {
        previous[@"urlCache"]=network;
        NSDictionary *current=previous;
        for (NSString *mode in @[@"clean",@"prevent",@"auto"]) {
            current=axs_cachekeeper_state_with_mode(current,mode);
            ckcheck([current[@"urlCache"] isEqual:network] && [current[@"mode"] isEqual:mode] &&
                ![current[@"autoDiscover"] boolValue] && [current[@"excludedPaths"] isEqual:excluded],@"模式往返保留网络、发现与排除选择");
        }
    }

    // A new destructive capability requires explicit consent independent of legacy modes.
    for (id oldState in @[@YES,@NO,@{},@{@"enabled":@YES,@"urlCache":@YES}])
        ckcheck([axs_cachekeeper_app_state(oldState,YES)[@"webKitDiskCache"] isEqual:@NO],@"旧配置升级不能自动授权网页缓存回收");
    for (NSNumber *choice in @[@NO,@YES]) {
        NSDictionary *chosen=@{@"enabled":@YES,@"webKitDiskCache":choice,@"excludedPaths":excluded};
        for (NSString *mode in @[@"auto",@"prevent",@"clean"])
            for (NSNumber *enabled in @[@NO,@YES]) {
                NSDictionary *saved=axs_cachekeeper_app_state(axs_cachekeeper_state_with_mode(chosen,mode),enabled.boolValue);
                ckcheck([saved[@"webKitDiskCache"] isEqual:choice] && [saved[@"excludedPaths"] isEqual:excluded],@"总开关和模式往返保留网页缓存授权及排除");
            }
    }
    for (id malformed in @[@"yes",@2,@[],@{}])
        ckcheck(!axs_cachekeeper_state_valid(@{@"enabled":@YES,@"webKitDiskCache":malformed}),@"网页缓存开关非法类型拒绝整个配置");

    // 已确认必需例外在 APP 升级/版本缺失时继续保留，独立平台缓存仍能处理。
    [AxsCacheKeeperCleanupRules registerRule:[[AxsCacheKeeperAppRule alloc] initWithRuleID:@"preserve-business" revision:@"1" appVersion:@"1.0"
        cleanablePaths:@[@"Library/Resources"] retentionPaths:@[@"Library/Caches/business"] dependencyPaths:@[]] forBundle:bundle];
    NSString *business=[ckdir(home,@"Library/Caches/business") stringByAppendingPathComponent:@"record"];ckput(business,@"unique business");
    for (NSString *version in @[@"2.0",@""]) {
        AxsCacheKeeperCleanupDecision *decision=[AxsCacheKeeperCleanupRules decisionForBundle:bundle version:version relativePath:@"Library/Caches/business/record" state:@{} evidence:@{}];
        ckcheck(decision.disposition==AxsCacheKeeperCleanupKeep,@"版本失配不得撤销已确认保留");
    }
    ckput(ordinary,@"can go again");AxsCacheKeeperSweep *upgrade=sweep(root,normalized,@"2.0");ckfinish(upgrade);
    ckcheck(upgrade.removed==1 && [fm fileExistsAtPath:business],@"升级后保留业务例外且独立缓存被删");
    [AxsCacheKeeperCleanupRules removeAllRulesForTesting];

    // 完整目录依赖分批采集；后代原地变化、成员增删、不可读/链接均不能放行旧决定。
    NSString *dependencies=ckdir(home,@"Library/Index/deep");
    for (NSUInteger n=0;n<40;n++) ckput([dependencies stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu",(unsigned long)n]],@"original");
    NSString *depRoot=dependencies.stringByDeletingLastPathComponent;
    AxsCacheKeeperDependencySnapshot *snapshot=[[AxsCacheKeeperDependencySnapshot alloc] initWithPath:depRoot];
    ckcheck([snapshot advance:3]==3 && !snapshot.complete,@"大集合采集遵守本批预算");
    for (NSUInteger n=0;n<1000 && !snapshot.complete;n++) [snapshot advance:3];
    ckcheck(snapshot.valid && snapshot.complete,@"依赖集合采集完整");
    [snapshot beginVerification];
    for (NSUInteger n=0;n<1000 && !snapshot.complete;n++) [snapshot advance:3];
    ckcheck(snapshot.valid,@"稳定集合复核通过");
    [snapshot beginVerification];NSUInteger verificationSteps=0;
    while (!snapshot.complete) { [snapshot advance:1];verificationSteps++; }
    NSString *resources=ckdir(home,@"Library/Resources");NSString *download=[resources stringByAppendingPathComponent:@"download"];
    ckput(download,@"resource");
    [AxsCacheKeeperCleanupRules registerRule:[[AxsCacheKeeperAppRule alloc] initWithRuleID:@"directory-dependency" revision:@"1" appVersion:@"1.0"
        cleanablePaths:@[@"Library/Resources"] retentionPaths:@[] dependencyPaths:@[@"Library/Index"]] forBundle:bundle];
    AxsCacheKeeperSweep *sameTurn=sweep(resources,@{},@"1.0");ckpreflight(sameTurn);
    for (NSUInteger n=0;n<verificationSteps;n++) [sameTurn advanceDeletion:1 shouldContinue:^BOOL {return YES;}];
    ckcheck(sameTurn.removed==1 && ![fm fileExistsAtPath:download],@"完整核验结束的同次推进处理候选，不跨周期复用");
    ckput(download,@"resource");
    AxsCacheKeeperSweep *stale=sweep(resources,@{},@"1.0");ckpreflight(stale);
    struct stat before,after;ckcheck(!lstat(depRoot.fileSystemRepresentation,&before),@"记录依赖根");
    ckput([dependencies stringByAppendingPathComponent:@"0"],@"changed in place and larger");
    ckcheck(!lstat(depRoot.fileSystemRepresentation,&after) && before.st_mtimespec.tv_sec==after.st_mtimespec.tv_sec &&
        before.st_mtimespec.tv_nsec==after.st_mtimespec.tv_nsec,@"后代改写不改变根目录时间戳");
    ckfinish(stale);
    ckcheck(stale.removed==0 && stale.changedCount==1 && stale.dependencyInvalidated && [fm fileExistsAtPath:download],@"后代变化否决旧删除计划");
    ckfinish(sweep(resources,@{},@"1.0"));ckcheck(![fm fileExistsAtPath:download],@"稳定后新轮实际回收");
    for (NSString *operation in @[@"add",@"remove",@"link"]) {
        AxsCacheKeeperDependencySnapshot *mutation=[[AxsCacheKeeperDependencySnapshot alloc] initWithPath:depRoot];
        while (!mutation.complete) [mutation advance:8];
        NSString *extra=[dependencies stringByAppendingPathComponent:operation];
        if ([operation isEqual:@"remove"]) ckcheck([fm removeItemAtPath:[dependencies stringByAppendingPathComponent:@"1"] error:nil],@"删除测试依赖成员");
        else if ([operation isEqual:@"link"]) ckcheck(!symlink("0",extra.fileSystemRepresentation),@"创建测试依赖链接");
        else ckput(extra,@"new member");
        [mutation beginVerification];while (!mutation.complete) [mutation advance:8];
        ckcheck(!mutation.valid,@"依赖成员增删和链接使集合失效");
    }
    [AxsCacheKeeperCleanupRules removeAllRulesForTesting];

    NSString *sharedRoot=ckdir(home,@"Library/SharedResources");
    NSString *firstRoot=ckdir(sharedRoot,@"A"),*secondRoot=ckdir(sharedRoot,@"B");
    ckput([firstRoot stringByAppendingPathComponent:@"x"],@"first");ckput([secondRoot stringByAppendingPathComponent:@"y"],@"second");
    [AxsCacheKeeperCleanupRules registerRule:[[AxsCacheKeeperAppRule alloc] initWithRuleID:@"shared-dependency" revision:@"1" appVersion:@"1.0"
        cleanablePaths:@[@"Library/SharedResources"] retentionPaths:@[] dependencyPaths:@[@"Library/SharedResources"]] forBundle:bundle];
    AxsCacheKeeperCleanupJob *sharedJob=[[AxsCacheKeeperCleanupJob alloc] initWithSweeps:@[sweep(firstRoot,@{},@"1.0"),sweep(secondRoot,@{},@"1.0")]
        signature:@"shared" instance:@"" clock:^NSTimeInterval {return 100;}];
    for (NSUInteger n=0;n<1000 && sharedJob.phase!=AxsCacheKeeperCleanupPhaseFinished;n++) [sharedJob advanceCycleWithPerRootLimit:4 gate:^BOOL {return YES;}];
    ckcheck(sharedJob.phase==AxsCacheKeeperCleanupPhaseFinished && sharedJob.removed==2 && sharedJob.changedCount==0 &&
        ![fm contentsOfDirectoryAtPath:firstRoot error:nil].count && ![fm contentsOfDirectoryAtPath:secondRoot error:nil].count,@"同轮自身删除推进所有范围的共同依赖，不使 sibling 误延期");
    [AxsCacheKeeperCleanupRules removeAllRulesForTesting];

    // 忙碌入口已看到同实例再次执行，之后直接终止也必须打断旧静默和未知登记。
    [AxsCacheKeeperProcessObservation invalidateAllBundles];
    [AxsCacheKeeperProcessObservation observeBundle:bundle state:AxsCacheKeeperExecExecuting identity:@"I" atMonotonicTime:1];
    [AxsCacheKeeperProcessObservation observeBundle:bundle state:AxsCacheKeeperExecSuspended identity:@"I" atMonotonicTime:2];
    NSString *oldSignature=cksignature(bundle);
    NSDictionary *done=@{@"signature":oldSignature,@"finishedAt":@100,@"endReason":@(AxsCacheKeeperCleanupEndReasonCompleted),@"coverageComplete":@YES};
    ckcheck([AxsCacheKeeperCleanupSchedule shouldSkipSummary:done signature:oldSignature now:101],@"干净静默生效");
    [AxsCacheKeeperProcessObservation observeBundle:bundle state:AxsCacheKeeperExecExecuting identity:@"I" atMonotonicTime:101];
    [AxsCacheKeeperProcessObservation observeBundle:bundle state:AxsCacheKeeperExecTerminated identity:nil atMonotonicTime:102];
    ckcheck([[AxsCacheKeeperProcessObservation lastExecutingIdentityForBundle:bundle] isEqual:@"I"] &&
        ![AxsCacheKeeperCleanupSchedule shouldSkipSummary:done signature:cksignature(bundle) now:103],@"同实例短暂活动打断干净静默");
    NSString *beforeRecheck=cksignature(bundle);[AxsCacheKeeperProcessObservation requestRecheckForBundle:bundle];
    ckcheck(![beforeRecheck isEqual:cksignature(bundle)],@"普通检测请求使旧登记签名失效");
    ckcheck(![AxsCacheKeeperCleanupSchedule shouldSkipSummary:done signature:oldSignature now:99] &&
        ![AxsCacheKeeperCleanupSchedule shouldSkipSummary:done signature:oldSignature now:1900],@"异常时钟与静默边界不继续跳过");
    ckcheck(![AxsCacheKeeperProcessObservation allowsSuspendedCleanupForBundle:bundle identity:@"I" atMonotonicTime:200],@"重检不绕过挂起门控");
    [AxsCacheKeeperProcessObservation observeBundle:bundle state:AxsCacheKeeperExecSuspended identity:@"I" atMonotonicTime:300];
    [AxsCacheKeeperProcessObservation requestRecheckForBundle:bundle];
    ckcheck(![AxsCacheKeeperProcessObservation allowsSuspendedCleanupForBundle:bundle identity:@"I" atMonotonicTime:359] &&
        [AxsCacheKeeperProcessObservation allowsSuspendedCleanupForBundle:bundle identity:@"I" atMonotonicTime:360],@"挂起期间重检仍需满60秒且不改变真实挂起起点");

    [AxsCacheKeeperProcessObservation axs_cachekeeper_request_manual_cleanup:bundle];
    NSUInteger firstRequest=[AxsCacheKeeperProcessObservation axs_cachekeeper_pending_manual_cleanup:bundle];
    [AxsCacheKeeperProcessObservation axs_cachekeeper_request_manual_cleanup:bundle];
    NSUInteger nextRequest=[AxsCacheKeeperProcessObservation axs_cachekeeper_pending_manual_cleanup:bundle];
    [AxsCacheKeeperProcessObservation axs_cachekeeper_finish_manual_discovery:bundle request:firstRequest];
    ckcheck(firstRequest && nextRequest>firstRequest && nextRequest==[AxsCacheKeeperProcessObservation revisionForBundle:bundle] &&
        [AxsCacheKeeperProcessObservation axs_cachekeeper_pending_manual_cleanup:bundle]==nextRequest,@"前次发现的迟到回调不能清掉后一次快捷清理");
    NSString *emptyHome=ckdir(fixture,@"no-cache");
    NSDictionary *emptyDiscovery=[AxsCacheKeeperCleanupSchedule axs_cachekeeper_discovery:nil
        scope:[AxsCacheKeeperCleanupSchedule axs_cachekeeper_container_scope_for_home:emptyHome] revision:nextRequest manual:YES now:100 reader:axs_cachekeeper_discover_cache_roots];
    ckcheck(![emptyDiscovery[@"paths"] count] && ![emptyDiscovery[@"error"] length],@"没有可处理目录也完成发现");
    [AxsCacheKeeperProcessObservation axs_cachekeeper_finish_manual_discovery:bundle request:nextRequest];
    ckcheck(![AxsCacheKeeperProcessObservation axs_cachekeeper_pending_manual_cleanup:bundle],@"空范围请求只消费一次");
    [AxsCacheKeeperProcessObservation axs_cachekeeper_request_manual_cleanup:bundle];
    [AxsCacheKeeperProcessObservation beginCycleWithEnabledBundles:[NSSet set] configurationReadable:YES];
    ckcheck(![AxsCacheKeeperProcessObservation axs_cachekeeper_pending_manual_cleanup:bundle],@"停用撤销待处理的快捷清理");

    // 孪生搜索真实推进到注入上限；单条 lstat 失败时零匹配也必须覆盖不完整。
    NSString *source=ckdir(home,@"twins-source"),*search=ckdir(home,@"twins-search");
    NSString *sourceFile=[source stringByAppendingPathComponent:@"one"];ckput(sourceFile,@"linked");
    ckcheck(!link(sourceFile.fileSystemRepresentation,[[search stringByAppendingPathComponent:@"twin"] fileSystemRepresentation]),@"创建孪生硬链接");
    for (NSUInteger n=0;n<6;n++) ckput([search stringByAppendingPathComponent:[NSString stringWithFormat:@"other%lu",(unsigned long)n]],@"ordinary");
    NSArray *searchRoots=@[@{@"path":search,@"label":@"别处"}];
    AxsCacheKeeperInspection *limited=[[AxsCacheKeeperInspection alloc] initWithRoot:source searchRoots:searchRoots searchLimit:3 stat:^int(const char *p,struct stat *info) {return lstat(p,info);}];
    for (NSUInteger n=0;n<100 && !limited.complete;n++) [limited advance:2];
    NSDictionary *limitedReport=[limited report];
    ckcheck(limited.complete && [limitedReport[@"twinScanned"] unsignedIntegerValue]==3 &&
        [limitedReport[@"twinScanTruncated"] boolValue] && ![limitedReport[@"twinCoverageComplete"] boolValue],@"搜索预算精确触顶并报告截断");
    AxsCacheKeeperInspection *failed=[[AxsCacheKeeperInspection alloc] initWithRoot:source searchRoots:searchRoots searchLimit:100000 stat:^int(const char *p,struct stat *info) {
        if ([[[NSString stringWithUTF8String:p] lastPathComponent] isEqual:@"twin"]) {errno=EIO;return -1;}return lstat(p,info);
    }];
    for (NSUInteger n=0;n<100 && !failed.complete;n++) [failed advance:2];
    NSDictionary *failedReport=[failed report];
    ckcheck(failed.complete && [failedReport[@"twinFailures"] unsignedIntegerValue]==1 && [failedReport[@"linkTwins"] count]==0 &&
        ![failedReport[@"twinCoverageComplete"] boolValue] && ![failedReport[@"twinScanTruncated"] boolValue],@"零匹配的搜索读取失败与截断分开报告");
    // 真机诊断回归：被整树保留的内容不能被零文件统计掩盖；孪生路径不能丢失中间目录。
    NSString *diagnosticRoot=ckdir(home,@"Library/Caches/diagnostic");
    NSString *retainedFile=[ckdir(diagnosticRoot,@"WebKit/NetworkCache") stringByAppendingPathComponent:@"payload"];
    ckput(retainedFile,@"retained contents");
    NSString *cleanableFile=[diagnosticRoot stringByAppendingPathComponent:@"ordinary"];ckput(cleanableFile,@"cache");
    AxsCacheKeeperSweep *diagnosticSweep=sweep(diagnosticRoot,@{},@"1.0");ckfinish(diagnosticSweep);
    NSDictionary *diagnosticReport=[diagnosticSweep directoryReport];
    ckcheck(diagnosticSweep.removed==1 && ![fm fileExistsAtPath:cleanableFile] &&
        [[NSString stringWithContentsOfFile:retainedFile encoding:NSUTF8StringEncoding error:nil] isEqual:@"retained contents"],@"诊断统计不得改变原来的删除与保留结果");
    BOOL retainedReported=[diagnosticReport[@"retainedSubtreeCount"] unsignedIntegerValue]==1 &&
        [diagnosticReport[@"retainedSubtrees"][0][@"path"] isEqual:@"Library/Caches/diagnostic/WebKit"];
    NSString *nested=ckdir(search,@"nested");
    NSString *largeFile=[source stringByAppendingPathComponent:@"large-resource"];
    ckput(largeFile,[@"x" stringByPaddingToLength:8192 withString:@"x" startingAtIndex:0]);
    ckcheck(!link(largeFile.fileSystemRepresentation,[[nested stringByAppendingPathComponent:@"resource-blob"] fileSystemRepresentation]),@"创建深层资源硬链接");
    // Foundation 会标准化末尾分隔符；旧代码字符串前缀失配后退化为文件名。
    AxsCacheKeeperInspection *diagnostic=[[AxsCacheKeeperInspection alloc] initWithRoot:source
        searchRoots:@[@{@"path":[search stringByAppendingString:@"/"],@"label":@"容器"}]];
    for (NSUInteger n=0;n<1000 && !diagnostic.complete;n++) [diagnostic advance:2];
    NSDictionary *inspectionReport=[diagnostic report];
    BOOL fullTwinPath=NO;
    for (NSDictionary *twin in inspectionReport[@"linkTwins"]) if ([twin[@"source"] isEqual:@"large-resource"])
        fullTwinPath=[twin[@"twin"] isEqual:@"容器/nested/resource-blob"];
    NSArray *largestLinks=inspectionReport[@"largestHardLinks"];
    BOOL hardLinksReported=largestLinks.count==2 && [largestLinks[0][@"path"] isEqual:@"large-resource"] &&
        [largestLinks[0][@"bytes"] unsignedLongLongValue]==8192 && [largestLinks[0][@"nlink"] unsignedIntegerValue]==2;
    fprintf(stderr,"DIAGNOSTIC REGRESSION: retained=%d twinPath=%d hardLinks=%d\n",retainedReported,fullTwinPath,hardLinksReported);
    ckcheck(diagnostic.complete && retainedReported && fullTwinPath && hardLinksReported,@"保留子树明示、孪生完整路径及硬链接大文件应全部可见");
    ckcheck([[fm attributesOfItemAtPath:largeFile error:nil][NSFileSize] unsignedLongLongValue]==8192 &&
        [inspectionReport[@"files"] unsignedIntegerValue]==0,@"硬链接仅采集属性，未读取文件头或修改文件");
    puts("PASS: device diagnostics: retained subtrees, complete twin paths and largest hard links");
    puts("PASS: review followup: exclusions, mode preservation, activity/recheck, dependency collections, upgrade retention and twin boundaries");
}
