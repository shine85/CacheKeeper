#import <Foundation/Foundation.h>
#import "../AxsCacheKeeperPresentation.h"
#import "../AxsCacheKeeperInspection.h"

static void pcheck(BOOL condition, NSString *message) {
    if (!condition) { fprintf(stderr,"FAIL: presentation: %s\n",message.UTF8String); exit(1); }
}
void axs_cachekeeper_run_presentation_tests(void) {
    pcheck([axs_cachekeeper_presentation_app_record(nil) isEqual:@"尚无清理记录"],@"没有回执不显示成功");
    pcheck([axs_cachekeeper_presentation_app_record(@{@"phase":@"complete",@"failed":@2}) containsString:@"有失败"],@"失败优先于阶段");
    pcheck([axs_cachekeeper_presentation_app_record(@{@"phase":@"waiting"}) containsString:@"等待处理"],@"等待记录不能当正在清理");
    pcheck([axs_cachekeeper_presentation_app_record(@{@"phase":@"cleaning"}) containsString:@"清理中"],@"仅表达回执记录的阶段");
    pcheck([axs_cachekeeper_presentation_app_record(@{@"phase":@"complete",@"coverageComplete":@NO}) containsString:@"覆盖未完整"],@"结束阶段不掩盖覆盖缺口");
    pcheck([axs_cachekeeper_presentation_app_record(@{@"phase":@"complete",@"coverageComplete":@YES,@"bytes":@999}) isEqual:@"清理记录 · 查看详情"],@"紧凑行不把结束或计数字节当清空和实际释放");
    pcheck([axs_cachekeeper_presentation_app_record(@{@"phase":@42,@"coverageComplete":@[]}) isEqual:@"清理记录 · 查看详情"],@"旧记录的未知阶段不强转或臆测");
    NSString *qq=@"com.tencent.mqq";
    NSString *qqNew=axs_cachekeeper_presentation_special_scope(qq,@{@"version":@"9.3.95",@"build":@"9.3.95.616"});
    pcheck([qqNew containsString:@"QMusic"] && [qqNew containsString:@"版本不匹配"] &&
        [axs_cachekeeper_presentation_special_scope(qq,@{@"version":@"9.3.90",@"build":@"9.3.90.610"}) containsString:@"仍需核验"] &&
        [axs_cachekeeper_presentation_special_scope(qq,@{}) containsString:@"版本未确认"],@"QQ 已核版本、升级和未知版本分开显示");
    pcheck([axs_cachekeeper_presentation_special_scope(@"com.baidu.netdisk",nil) containsString:@"普通图片"] &&
        [axs_cachekeeper_presentation_special_scope(@"com.360buy.jdmobile",nil) containsString:@"尚未适配"] &&
        [axs_cachekeeper_presentation_special_scope(@"app.swiftgram.ios",nil) containsString:@"聊天媒体"] &&
        !axs_cachekeeper_presentation_special_scope(@"other.app",nil),@"各应用的专属范围不外推给其他应用");
    pcheck([axs_cachekeeper_presentation_special_scope(@"com.ss.iphone.ugc.Aweme",@{@"version":@"41.4.0",@"build":@"414023"}) containsString:@"版本不匹配"],@"抖音未核实版本不表述为可清理");
    NSDictionary *submitted=@{@"phase":@"submitted",@"submission":@"submitted"};
    pcheck([axs_cachekeeper_presentation_gurd_operation(submitted) containsString:@"已提交"] &&
        [axs_cachekeeper_presentation_gurd_operation(submitted) containsString:@"未确认完成"],@"不能把提交等同清理成功");
    pcheck([axs_cachekeeper_presentation_gurd_operation(@{@"phase":@"interruptedAfterSubmission",@"submission":@"enteredUnknown"}) containsString:@"提交结果未知"],@"中断时不能假定已提交或已撤销");
    pcheck([axs_cachekeeper_presentation_gurd_operation(@{@"phase":@"observed",@"scopeProof":@{@"state":@"notRecorded"}}) containsString:@"范围未记录"],@"旧版无范围数据不显示成已验证减少");
    NSDictionary *observed=@{@"phase":@"observed",@"scopeProof":@{@"state":@"complete"},@"before":@{@"entries":@3,@"logicalBytes":@80},@"after":@{@"entries":@2,@"logicalBytes":@41}};
    pcheck([axs_cachekeeper_presentation_gurd_operation(observed) containsString:@"3 → 2"] &&
        [axs_cachekeeper_presentation_gurd_operation(observed) containsString:@"80 → 41"] &&
        [axs_cachekeeper_presentation_gurd_operation(observed) containsString:@"未测量实际释放空间"],@"采样只展示前后实测值");
    pcheck([axs_cachekeeper_presentation_image_writes(nil) containsString:@"未记录"] &&
        [axs_cachekeeper_presentation_image_writes(@{@"schemaVersion":@2}) containsString:@"未区分"] &&
        [axs_cachekeeper_presentation_image_writes(@{@"schemaVersion":@3,@"epochs":@[]}) containsString:@"尚无"],@"缺失、旧版、无归属阶段不冒充零拦截");
    NSDictionary *cleanStage=@{@"enabled":@YES,@"mode":@"clean",@"data":@{@"nonemptyAllowed":@1},@"extended":@{@"nonemptyAllowed":@2}};
    NSString *cleanNote=axs_cachekeeper_presentation_image_writes(@{@"schemaVersion":@3,@"epochs":@[cleanStage],@"truncated":@YES});
    pcheck([cleanNote containsString:@"只清理期间"] && [cleanNote containsString:@"放行 3 次"] && [cleanNote containsString:@"已截断"],@"同阶段两个入口相加并说明历史截断");
    pcheck([axs_cachekeeper_presentation_image_writes(@{@"schemaVersion":@3,@"epochs":@[cleanStage],@"overflow":@YES}) containsString:@"溢出"],@"饱和计数不能当作完整次数");
    NSDictionary *blocked=@{@"owner":@1,@"dataBlocked":@1},*forwarded=@{@"owner":@1,@"dataForwarded":@1};
    NSDictionary *on=@{@"enabled":@YES,@"mode":@"prevent",@"installation":@1,@"configuration":@1};
    NSDictionary *off=@{@"enabled":@NO,@"mode":@"prevent",@"installation":@1,@"configuration":@3};
    NSString *(^pair)(NSString *,BOOL)=^NSString *(NSString *mode,BOOL omitted) {
        NSDictionary *middle=@{@"enabled":@YES,@"mode":mode,@"installation":@1,@"configuration":@2};
        return axs_cachekeeper_presentation_image_pair(@{
            @"writeObservation":@{@"schemaVersion":@3,@"epochs":@[on,middle,off]},
            @"ownerWriteEvidence":@{@"epochs":@[@{@"owners":@[blocked],@"omitted":@(omitted)},
                @{@"owners":[mode isEqual:@"prevent"] ? @[blocked] : @[]},@{@"owners":@[forwarded]}]}});
    };
    pcheck([pair(@"prevent",YES) containsString:@"不完整"],@"有缺失的历史不可因最近两个阶段匹配而跳过检查");
    pcheck([pair(@"auto",NO) containsString:@"尚未匹配"] && [pair(@"clean",NO) containsString:@"尚未匹配"],@"关闭后不能跨越其他启用模式匹配旧实例");
    NSDate *old=[NSDate dateWithTimeIntervalSince1970:1794441600];
    NSDate *recent=[old dateByAddingTimeInterval:86400];
    NSDictionary *(^scanRound)(NSUInteger,NSNumber *,BOOL)=^NSDictionary *(NSUInteger index,NSNumber *bytes,BOOL complete) {
        NSMutableDictionary *row=[@{@"path":@"tmp",@"complete":@(complete)} mutableCopy];
        if (bytes) row[@"bytes"]=bytes;
        return @{@"updated":[old dateByAddingTimeInterval:index],@"home":@"/same",@"rows":@[row]};
    };
    NSDictionary *one=scanRound(1,@0,YES),*two=scanRound(2,@10,YES),*three=scanRound(3,@20,YES);
    pcheck([axs_cachekeeper_growth_evidence(@"tmp",@[one,two],two) containsString:@"需至少"],@"终态已入历史，两次检测不能算成三次");
    pcheck([axs_cachekeeper_growth_evidence(@"tmp",@[one,two,three],three) containsString:@"持续增长"],@"真实零值和三个独立终态应显示持续增长");
    pcheck([axs_cachekeeper_growth_evidence(@"tmp",@[one,one],three) containsString:@"需至少"],@"重复的旧记录不能增加轮次");
    pcheck(axs_cachekeeper_comparable_sizes(@"tmp",@[one,two,one],three).count<3,@"回退的旧轮次不能制造趋势");
    pcheck(axs_cachekeeper_comparable_sizes(@"tmp",@[one,two],scanRound(2,@30,YES)).count<2,@"同一时间两组读数不能比较");
    for (NSString *key in @[@"updated",@"rows",@"home"]) {
        NSMutableDictionary *missing=[three mutableCopy];[missing removeObjectForKey:key];
        pcheck(!axs_cachekeeper_comparable_sizes(@"tmp",@[one,two,three],missing).count,@"不能用历史末项代替缺失的本轮");
    }
    NSDictionary *installed=@{@"version":@"1.0",@"build":@"2"};
    NSMutableDictionary *priorBuild=[two mutableCopy],*currentBuild=[three mutableCopy];
    priorBuild[@"scanRelease"]=@{@"version":@"1.0",@"build":@"1"};currentBuild[@"scanRelease"]=installed;
    pcheck([axs_cachekeeper_scan_release_note(priorBuild,installed) containsString:@"版本已变化"] &&
        !axs_cachekeeper_scan_release_note(currentBuild,installed),@"构建升级后不能把已停用应用的旧快照显示成当前检测");
    pcheck(axs_cachekeeper_comparable_sizes(@"tmp",@[priorBuild],currentBuild).count==1 &&
        axs_cachekeeper_comparable_sizes(@"tmp",@[two],currentBuild).count==1,@"不同构建或旧版未标版本的大小不得混算");
    priorBuild[@"scanRelease"]=installed;
    pcheck(axs_cachekeeper_comparable_sizes(@"tmp",@[priorBuild],currentBuild).count==2,@"相同构建的独立读数可比较");
    priorBuild[@"scanRelease"]=@{};currentBuild[@"scanRelease"]=@{};
    pcheck(!axs_cachekeeper_comparable_sizes(@"tmp",@[priorBuild],currentBuild).count &&
        [axs_cachekeeper_scan_release_note(priorBuild,installed) containsString:@"未确认"],@"版本未知的两轮不能视作同一构建");
    NSString *shared=@"Group/group.app/Library/Caches";
    NSDictionary *(^groupRound)(NSUInteger,NSString *)=^NSDictionary *(NSUInteger index,NSString *home) {
        return @{@"updated":[old dateByAddingTimeInterval:index],@"home":@"/same",@"groups":home ? @{@"group.app":home} : @{},
            @"rows":@[@{@"path":shared,@"complete":@YES,@"bytes":@(index)}]};
    };
    pcheck(axs_cachekeeper_comparable_sizes(shared,@[groupRound(1,@"/g")],groupRound(2,@"/g")).count==2,@"同一共享容器可比较");
    pcheck(axs_cachekeeper_comparable_sizes(shared,@[groupRound(1,nil)],groupRound(2,@"/g")).count==1 &&
        axs_cachekeeper_comparable_sizes(shared,@[groupRound(1,@"/old")],groupRound(2,@"/g")).count==1,@"未知或更换共享容器必须截断历史");
    for (id bytes in @[NSNull.null,@YES,@(-1),@1.5]) {
        NSDictionary *bad=scanRound(2,bytes==NSNull.null ? nil : bytes,YES);
        pcheck([axs_cachekeeper_growth_evidence(@"tmp",@[one,bad],three) containsString:@"需至少"],@"缺值、布尔和非法字节不能替代真实占用");
    }
    NSMutableDictionary *incomplete=[three mutableCopy];incomplete[@"complete"]=@NO;
    pcheck([axs_cachekeeper_growth_evidence(@"tmp",@[one,two],incomplete) containsString:@"需至少"],@"本轮快照不完整不得归因趋势");
    NSMutableDictionary *denied=axs_cachekeeper_scan_diagnostics_new();denied[@"measurementComplete"]=@NO;denied[@"statErrors"]=@1;
    axs_cachekeeper_scan_error(denied,@"home",@"entryStat",@"permissionDenied",@"posix",1,1);
    pcheck([axs_cachekeeper_presentation_scan_record(@{@"complete":@NO,@"scanDiagnostics":denied}) containsString:@"权限不足"],@"列表显示部分读数原因");
    pcheck(!axs_cachekeeper_presentation_scan_record(@{}) && !axs_cachekeeper_presentation_scan_record(nil),@"空记录不能宣称已检测");
    pcheck([axs_cachekeeper_presentation_scan_record(@{@"complete":@NO,@"scanProgress":@{@"state":@"running"}}) containsString:@"进行中"],@"进行中和终态不完整分开");
    pcheck([axs_cachekeeper_presentation_scan_record(@{@"complete":@YES,@"scanProgress":@{@"state":@"cancelled"}}) containsString:@"取消"],@"取消优先于旧完成标记");
    NSString *panel=@"0.7.2-276.1";
    NSString *mismatch=axs_cachekeeper_presentation_service(@{@"scanServiceVersion":@"0.7.2-272.1"},panel);
    pcheck([mismatch containsString:@"272.1"] && [mismatch containsString:panel] && [mismatch containsString:@"重载桌面"],@"旧服务响应必须说明版本及如何刷新");
    pcheck([axs_cachekeeper_presentation_service(@{@"scanServiceVersion":panel},panel) containsString:@"与面板一致"],@"同版仅确认响应来源");
    pcheck([axs_cachekeeper_presentation_service(@{},panel) containsString:@"版本未确认"] &&
        [axs_cachekeeper_presentation_service(@{@"scanServiceVersion":@[]},panel) containsString:@"版本未确认"] &&
        ![axs_cachekeeper_presentation_service(@{@"scanServiceVersion":panel},nil) containsString:@"与面板一致"],@"缺失和无效来源不能推定服务版本");
    NSDictionary *mixed=@{@"scanState":@"partial",@"total":@8,@"completed":@8,@"partialCount":@2};
    pcheck([axs_cachekeeper_presentation_batch(mixed) containsString:@"完整 6 个，部分 2 个"],@"批量进度不能当作完整覆盖");
    pcheck(!axs_cachekeeper_presentation_batch(@{@"total":@3,@"completed":@3}) &&
        [axs_cachekeeper_presentation_batch(@{@"scanState":@"partial",@"total":@1,@"completed":@1,@"partialCount":@2}) containsString:@"不一致"],@"旧进度和矛盾计数不能当作成功");
    NSString *partialSize=axs_cachekeeper_presentation_snapshot(@{@"bytes":@1,@"complete":@NO,@"scanDiagnostics":denied},old);
    pcheck([partialSize containsString:@"未统计完整"] && [partialSize containsString:@"权限不足"],@"有权限缺口的快照保留部分读数并说明原因");
    NSDictionary *oldRuntime=@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-179.2",@"firstObserved":@1794441500};
    NSString *oldObservation=axs_cachekeeper_presentation_saved_runtime(@{@"runtimeInfo":oldRuntime,@"updated":old},@"0.7.2-188.1");
    pcheck([oldObservation containsString:@"179.2"] && [oldObservation containsString:@"旧版记录"] &&
        [oldObservation containsString:@"不能验证当前模式"] && [oldObservation containsString:axs_cachekeeper_presentation_time(old)],@"旧宿主结果必须带版本时间且不能验证当前模式");
    NSMutableDictionary *currentRuntime=[oldRuntime mutableCopy];currentRuntime[@"packageVersion"]=@"0.7.2-188.1";
    NSString *currentObservation=axs_cachekeeper_presentation_saved_runtime(@{@"runtimeInfo":currentRuntime,@"updated":recent},@"0.7.2-188.1");
    pcheck([currentObservation containsString:@"188.1"] && [currentObservation containsString:@"同版历史记录"] &&
        [currentObservation containsString:@"当前模式效果仍需核验"],@"同版本不能单独证明同一配置阶段已生效");
    pcheck([axs_cachekeeper_presentation_saved_runtime(@{@"updated":old},@"0.7.2-188.1") containsString:@"来源版本未记录"],@"旧格式不伪造运行版本");
    pcheck([axs_cachekeeper_presentation_saved_runtime(@{@"runtimeInfo":@{@"schemaVersion":@1}},@"0.7.2-188.1") containsString:@"来源版本无效"],@"损坏来源不能当无记录或当前版本");
    pcheck([axs_cachekeeper_presentation_saved_runtime(@{@"runtimeInfo":currentRuntime},nil) containsString:@"面板版本未知"],@"缺面板版本不能判定当前版本");
    NSDictionary *receipt=@{@"complete":@YES,@"measurementComplete":@YES,@"coverageComplete":@YES,
        @"retainedSubtreeCount":@12,@"removed":@0,@"updated":recent};
    NSString *state=axs_cachekeeper_presentation_round_state(receipt);
    pcheck([state containsString:@"整目录保留"] && ![state containsString:@"发现不完整"] && ![state isEqual:@"完成"],@"本目录完整且保留12子树不能受全APP汇总覆盖未完整影响或报完成");
    NSString *text=axs_cachekeeper_presentation_receipt(receipt,@{@"coverageComplete":@NO});
    pcheck([text containsString:@"APP 汇总覆盖未完整"] && [text containsString:@"12"] && [text containsString:@"未计入"] && [text containsString:@"总占用"],@"全APP汇总覆盖另注且保留子树统计不冒充总占用");
    NSString *size=axs_cachekeeper_presentation_snapshot(@{@"bytes":@0,@"complete":@YES},old);
    pcheck([size containsString:@"大小快照（"] && [size containsString:@"0.00 MB"] && [size containsString:@"非实时占用"],@"旧零大小必须有独立快照时间和性质");
    pcheck(![size containsString:@"105.00"] && ![size containsString:@"8.82"],@"不得用清理字节替代目录大小");
    pcheck([axs_cachekeeper_presentation_snapshot(@{},nil) containsString:@"大小待检测"],@"自动发现没有大小即未知");
    pcheck([axs_cachekeeper_presentation_snapshot(@{@"bytes":@1},nil) containsString:@"时间未知"],@"遗留大小快照缺时间应明示");
    pcheck([axs_cachekeeper_presentation_round_state(@{@"complete":@YES,@"measurementComplete":@YES}) containsString:@"覆盖未知"],@"旧回执缺目录coverage不能继承APP值或当完整");
    pcheck([axs_cachekeeper_presentation_round_state(@{@"complete":@YES,@"measurementComplete":@YES,@"coverageComplete":@NO}) containsString:@"本目录未完整覆盖"],@"目录覆盖不完整必须保留提示");
    pcheck([axs_cachekeeper_presentation_round_state(@{@"skipped":@YES}) containsString:@"未重扫"],@"结转不能冒充本轮重新测量");
    pcheck([axs_cachekeeper_presentation_round_state(@{@"cancelled":@YES}) isEqual:@"已中止"],@"中止优先于完成和覆盖");
    pcheck([axs_cachekeeper_presentation_round_state(@{@"complete":@YES,@"measurementComplete":@YES,@"coverageComplete":@YES,@"failed":@1}) containsString:@"失败"],@"失败不能被目录完整标志覆盖");
    NSString *unmeasured=axs_cachekeeper_presentation_receipt(@{@"complete":@YES,@"measurementComplete":@NO,@"remaining":@0},@{});
    pcheck([unmeasured containsString:@"残留数量与大小未知"] && ![unmeasured containsString:@"待处理: 0"],@"未测完不能把缺失残留当零");
    pcheck([size containsString:axs_cachekeeper_presentation_time(old)] && ![size containsString:axs_cachekeeper_presentation_time(recent)],@"目录大小保留自身快照时间");
    pcheck([text containsString:axs_cachekeeper_presentation_time(recent)] && ![text containsString:axs_cachekeeper_presentation_time(old)],@"清理记录保留独立回执时间");
    NSDictionary *alog=@{@"complete":@YES,@"measurementComplete":@YES,@"coverageComplete":@YES,@"removed":@1,@"bytes":@(105*1048576),@"unresolved":@2,@"unresolvedBytes":@(9250406),@"updated":recent};
    NSString *alogText=axs_cachekeeper_presentation_receipt(alog,@{});
    NSString *alogSize=axs_cachekeeper_presentation_snapshot(@{@"bytes":@(18863882),@"complete":@YES},old);
    pcheck([alogText containsString:@"105.00 MB"] && [alogText containsString:@"8.82 MB"] && [alogText containsString:@"非目录总占用"] && [alogSize containsString:@"17.99 MB"],@"旧大小与新清理/待识别字节各自标注，互不替代");
    NSString *inspection=axs_cachekeeper_presentation_inspection(@{@"complete":@YES,@"coverageComplete":@YES,@"updated":old,@"files":@0,@"bytes":@0});
    pcheck([inspection containsString:@"深度检测记录（"] && [inspection containsString:@"非实时占用"],@"深度检测与清理回执分别注明时间和性质");
    NSDictionary *allocation=@{@"schemaVersion":@1,@"scope":@"taskUniqueRegularFileInodeFirstObservation",@"state":@"complete",
        @"allocatedBytes":@(4*1048576),@"uniqueFiles":@2,@"duplicateFiles":@1,@"untrackedFiles":@0,@"inodeBudget":@65536};
    NSString *allocationText=axs_cachekeeper_presentation_snapshot(@{@"bytes":@(8*1048576),@"complete":@YES,@"allocationObservation":allocation},old);
    pcheck([allocationText containsString:@"8.00 MB"] && [allocationText containsString:@"4.00 MB"] && [allocationText containsString:@"可回收空间未核实"],@"逻辑与去重分配量分别显示，不冒充释放量");
    NSMutableDictionary *limited=[allocation mutableCopy];limited[@"state"]=@"inodeLimit";limited[@"untrackedFiles"]=@1;
    pcheck([axs_cachekeeper_presentation_allocation(limited) containsString:@"未完整计量"],@"分配量预算不足不能显示完整");
    limited[@"state"]=@"invalidMetadata";
    pcheck([axs_cachekeeper_presentation_allocation(limited) containsString:@"已分配量未知"] && ![axs_cachekeeper_presentation_allocation(limited) containsString:@"4.00"],@"变化元数据不能显示已核验容量");
    limited[@"allocatedBytes"]=@YES;
    pcheck([axs_cachekeeper_presentation_allocation(limited) containsString:@"记录无效"],@"无效分配记录不冒充零值");
    pcheck(![size containsString:@"已分配"],@"旧快照缺分配量不伪造测量");
    NSDictionary *context=axs_cachekeeper_cleanup_context(@"clean",YES,YES,NO,YES,@"0.7.2-188.1",@"1.0",@"110",@"platform-cache:2",@[],@[],@[]);
    NSDictionary *round=@{@"roundID":@"saved-round",@"finishedAt":old,@"removed":@1,@"bytes":@12,@"failed":@1,
        @"endReason":@4,@"coverageComplete":@NO,@"context":context,@"releaseEvidence":@{@"state":@"notRecorded"}};
    NSDictionary *history=@{@"schemaVersion":@1,@"state":@"recorded",@"capacity":@16,@"truncatedCount":@0,@"rounds":@[round]};
    NSMutableDictionary *status=[@{@"updated":recent,@"confirmedRoundID":@"saved-round",@"cleanupContext":context,
        @"cleanupHistory":history,@"lastEffectiveCleanup":round,@"releaseEvidence":@{@"state":@"notRecorded"}} mutableCopy];
    NSString *savedDetail=axs_cachekeeper_presentation_receipt(receipt,status);
    pcheck([savedDetail containsString:[NSString stringWithFormat:@"该轮结束时间：%@",axs_cachekeeper_presentation_time(old)]] &&
        [savedDetail containsString:[NSString stringWithFormat:@"状态记录时间：%@",axs_cachekeeper_presentation_time(recent)]] &&
        [savedDetail containsString:@"该回执配置：只清理"] && [savedDetail containsString:@"插件 0.7.2-188.1"] &&
        [savedDetail containsString:@"该轮已中止"] && [savedDetail containsString:@"该轮失败 1 项"] &&
        [savedDetail containsString:@"该轮覆盖未完整"] && ![savedDetail containsString:@"APP 本轮全部清理范围"],
        @"status-only updates cannot relabel historical cleanup time or configuration");
    NSString *legacyDetail=axs_cachekeeper_presentation_receipt(receipt,@{@"updated":recent,@"confirmedRoundID":@"legacy",@"releaseEvidence":@{@"state":@"notRecorded"}});
    pcheck([legacyDetail containsString:@"该轮结束时间未记录或未确认"] && [legacyDetail containsString:@"该回执配置未记录"],@"legacy receipt cannot invent a round time or mode");
    status[@"confirmedRoundID"]=@"running-round";
    NSString *runningDetail=axs_cachekeeper_presentation_receipt(receipt,status);
    pcheck([runningDetail containsString:@"该轮结束时间未记录或未确认"] &&
        ![runningDetail containsString:@"该轮结束时间："],@"unmatched running round cannot borrow preceding effective time");
    status[@"cleanupHistory"]=@{@"state":@"invalid"};
    NSString *invalidDetail=axs_cachekeeper_presentation_receipt(receipt,status);
    pcheck([invalidDetail containsString:@"清理历史无效"] && ![invalidDetail containsString:@"该回执配置："],@"invalid history cannot supply trusted round context");
    NSDictionary *emptyRound=@{@"roundID":@"empty-round",@"finishedAt":recent,@"removed":@0,@"bytes":@0,@"failed":@0,
        @"endReason":@1,@"coverageComplete":@YES,@"context":context,@"releaseEvidence":@{@"state":@"notRecorded"}};
    NSMutableArray *retainedRounds=[NSMutableArray new];
    for (NSUInteger i=0;i<16;i++) {
        NSMutableDictionary *copy=[emptyRound mutableCopy];copy[@"roundID"]=[NSString stringWithFormat:@"empty-%lu",(unsigned long)i];
        [retainedRounds addObject:copy];
    }
    status[@"confirmedRoundID"]=@"saved-round";
    status[@"cleanupHistory"]=@{@"schemaVersion":@1,@"state":@"recorded",@"capacity":@16,@"truncatedCount":@1,@"rounds":retainedRounds};
    NSString *truncatedDetail=axs_cachekeeper_presentation_receipt(receipt,status);
    pcheck([truncatedDetail containsString:[NSString stringWithFormat:@"该轮结束时间：%@",axs_cachekeeper_presentation_time(old)]],
        @"same confirmed effective round retains time outside truncated history");
    status[@"confirmedRoundID"]=@"other-unretained";
    pcheck([axs_cachekeeper_presentation_receipt(receipt,status) containsString:@"该轮结束时间未记录或未确认"],
        @"truncated unrelated round cannot substitute last retained time");
    status[@"confirmedRoundID"]=@"saved-round";
    status[@"cleanupHistory"]=history;
    NSMutableDictionary *badRound=[round mutableCopy];badRound[@"releaseEvidence"]=@{@"state":@"recording"};
    status[@"lastEffectiveCleanup"]=badRound;
    pcheck([axs_cachekeeper_presentation_receipt(receipt,status) containsString:@"清理历史无效"],@"invalid effective evidence cannot be trusted independently");
    fprintf(stdout,"PASS: presentation contracts\n");
}
