#import "AxsCacheKeeperReceipts.h"
#import "AxsCacheKeeperReleaseEvidenceStatus.h"
#import "AxsCacheKeeperCleanupHistory.h"

static dispatch_queue_t AxsCacheKeeperReceiptsQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("dev.local.cachekeeper.receipts", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSString *AxsCacheKeeperReceiptsFolder = nil;
static NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *AxsCacheKeeperReceiptsPending = nil;

static NSDictionary *AxsCacheKeeperReadReceipt(NSString *path) {
    NSError *error=nil;
    NSData *data=[NSData dataWithContentsOfFile:path options:0 error:&error];
    if (!data) {
        if ([error.domain isEqual:NSCocoaErrorDomain] && error.code==NSFileReadNoSuchFileError) return @{};
        NSLog(@"[CacheKeeper] 回执读取失败：%@", error); return nil;
    }
    id record=[NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:&error];
    if (![record isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *key in @[@"removed",@"bytes",@"confirmedRemoved",@"confirmedBytes",@"failed",@"lastRemoved",@"lastBytes"])
        if (record[key] && !axs_cachekeeper_release_uint(record[key],NULL)) return nil;
    if (record[@"updated"] && ![record[@"updated"] isKindOfClass:NSDate.class]) return nil;
    if (record[@"releaseEvidence"] && !axs_cachekeeper_release_evidence_projection(record[@"releaseEvidence"],record[@"confirmedRoundID"])) return nil;
    if (!axs_cachekeeper_cleanup_history_projection(record,NO)) return nil;
    return record;
}

static BOOL AxsCacheKeeperReleaseEvidenceStale(NSDictionary *incoming, NSDictionary *previous) {
    if (!previous) return NO;
    if (!incoming) return YES;
    uint64_t oldRevision=[previous[@"revision"] unsignedLongLongValue],newRevision=[incoming[@"revision"] unsignedLongLongValue];
    if (newRevision<oldRevision || (newRevision==oldRevision && ![incoming isEqual:previous])) return YES;
    BOOL terminal=[@[@"finished",@"cancelled"] containsObject:previous[@"state"]];
    return terminal && ![incoming isEqual:previous];
}

@interface AxsCacheKeeperReceipts ()
+ (BOOL)flushQueueForBundle:(NSString *)bundle;
+ (BOOL)attemptSnapshot:(NSDictionary *)snapshot bundle:(NSString *)bundle;
+ (BOOL)writeStatusForBundle:(NSString *)bundle phase:(NSString *)phase message:(NSString *)message failed:(NSUInteger)failed effectivePaths:(NSArray *)effectivePaths discoveredPaths:(NSArray *)discoveredPaths directories:(NSDictionary *)directories invalidateScope:(BOOL)invalidate;
@end

@implementation AxsCacheKeeperReceipts

+ (void)configureWithStatusFolder:(NSString *)folder {
    dispatch_sync(AxsCacheKeeperReceiptsQueue(), ^{
        AxsCacheKeeperReceiptsFolder = [folder copy];
        if (!AxsCacheKeeperReceiptsPending) AxsCacheKeeperReceiptsPending = [NSMutableDictionary new];
    });
}

+ (void)resetForTesting {
    dispatch_sync(AxsCacheKeeperReceiptsQueue(), ^{
        AxsCacheKeeperReceiptsFolder = nil;
        AxsCacheKeeperReceiptsPending = [NSMutableDictionary new];
    });
}

+ (BOOL)hasPendingForBundle:(NSString *)bundle {
    __block BOOL pending = NO;
    dispatch_sync(AxsCacheKeeperReceiptsQueue(), ^{
        pending = AxsCacheKeeperReceiptsPending[bundle].count > 0;
    });
    return pending;
}

+ (BOOL)flushPendingForBundle:(NSString *)bundle {
    __block BOOL done = NO;
    dispatch_sync(AxsCacheKeeperReceiptsQueue(), ^{
        done = [self flushQueueForBundle:bundle];
    });
    return done;
}
+ (void)flushAllPending {
    dispatch_sync(AxsCacheKeeperReceiptsQueue(), ^{
        for (NSString *bundle in AxsCacheKeeperReceiptsPending.allKeys) [self flushQueueForBundle:bundle];
    });
}

+ (BOOL)submitRoundForBundle:(NSString *)bundle roundID:(NSString *)roundID removed:(NSUInteger)removed bytes:(unsigned long long)bytes endReason:(NSInteger)endReason phase:(NSString *)phase message:(NSString *)message failed:(NSUInteger)failed effectivePaths:(NSArray *)effectivePaths discoveredPaths:(NSArray *)discoveredPaths directories:(NSDictionary *)directories round:(NSDictionary *)round coverageComplete:(BOOL)coverageComplete {
    return [self submitRoundForBundle:bundle roundID:roundID removed:removed bytes:bytes endReason:endReason phase:phase message:message
        failed:failed effectivePaths:effectivePaths discoveredPaths:discoveredPaths directories:directories round:round
        coverageComplete:coverageComplete releaseEvidence:nil];
}

+ (BOOL)submitRoundForBundle:(NSString *)bundle roundID:(NSString *)roundID removed:(NSUInteger)removed bytes:(unsigned long long)bytes endReason:(NSInteger)endReason phase:(NSString *)phase message:(NSString *)message failed:(NSUInteger)failed effectivePaths:(NSArray *)effectivePaths discoveredPaths:(NSArray *)discoveredPaths directories:(NSDictionary *)directories round:(NSDictionary *)round coverageComplete:(BOOL)coverageComplete releaseEvidence:(NSDictionary *)releaseEvidence {
    return [self submitRoundForBundle:bundle roundID:roundID removed:removed bytes:bytes endReason:endReason phase:phase message:message
        failed:failed effectivePaths:effectivePaths discoveredPaths:discoveredPaths directories:directories round:round
        coverageComplete:coverageComplete releaseEvidence:releaseEvidence cleanupContext:@{@"state":@"notRecorded"}];
}

+ (BOOL)submitRoundForBundle:(NSString *)bundle roundID:(NSString *)roundID removed:(NSUInteger)removed bytes:(unsigned long long)bytes endReason:(NSInteger)endReason phase:(NSString *)phase message:(NSString *)message failed:(NSUInteger)failed effectivePaths:(NSArray *)effectivePaths discoveredPaths:(NSArray *)discoveredPaths directories:(NSDictionary *)directories round:(NSDictionary *)round coverageComplete:(BOOL)coverageComplete releaseEvidence:(NSDictionary *)releaseEvidence cleanupContext:(NSDictionary *)cleanupContext {
    if (!bundle.length || !roundID.length) return NO;
    NSDictionary *context=axs_cachekeeper_cleanup_context_projection(cleanupContext);
    if (!context || !axs_cachekeeper_cleanup_token(roundID)) return NO;
    NSDictionary *evidence=releaseEvidence ? axs_cachekeeper_release_evidence_projection(releaseEvidence,roundID) : nil;
    if (releaseEvidence && (!evidence || [evidence[@"succeeded"] unsignedLongLongValue]!=removed)) return NO;
    if (round && (![round isKindOfClass:NSDictionary.class] || !axs_cachekeeper_release_uint(round[@"removed"],NULL) ||
        !axs_cachekeeper_release_uint(round[@"bytes"],NULL) || [round[@"removed"] unsignedLongLongValue]!=removed ||
        [round[@"bytes"] unsignedLongLongValue]!=bytes || endReason<1 || endReason>6 || [evidence[@"state"] isEqual:@"recording"])) return NO;
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionaryWithDictionary:@{@"roundID":roundID, @"removed":@(removed), @"bytes":@(bytes), @"endReason":@(endReason), @"phase":phase ?: @"", @"message":message ?: @"", @"failed":@(failed), @"effectivePaths":effectivePaths ?: @[], @"coverageComplete":@(coverageComplete)}];
    snapshot[@"cleanupContext"]=context;
    if (round) snapshot[@"finishedAt"]=NSDate.date;
    if (evidence) snapshot[@"releaseEvidence"]=evidence;
    if (discoveredPaths) snapshot[@"discoveredPaths"] = discoveredPaths;
    if (directories) snapshot[@"directories"] = directories;
    if (round) snapshot[@"round"] = round;
    __block BOOL done = NO;
    dispatch_sync(AxsCacheKeeperReceiptsQueue(), ^{
        if (!AxsCacheKeeperReceiptsPending) AxsCacheKeeperReceiptsPending = [NSMutableDictionary new];
        NSMutableArray *queue = AxsCacheKeeperReceiptsPending[bundle];
        if (!queue.count && AxsCacheKeeperReceiptsFolder.length) {
            NSString *path=[[AxsCacheKeeperReceiptsFolder stringByAppendingPathComponent:bundle] stringByAppendingString:@".auto.plist"];
            NSDictionary *persisted=AxsCacheKeeperReadReceipt(path);
            if ([persisted[@"confirmedRoundID"] isEqual:roundID] && persisted[@"cleanupContext"] &&
                ![persisted[@"cleanupContext"] isEqual:context]) return;
            if ([persisted[@"confirmedRoundID"] isEqual:roundID]) {
                for (NSDictionary *terminal in persisted[@"cleanupHistory"][@"rounds"])
                    if ([terminal[@"roundID"] isEqual:roundID] &&
                        (removed>[terminal[@"removed"] unsignedIntegerValue] || bytes>[terminal[@"bytes"] unsignedLongLongValue])) return;
            }
        }
        if (!queue) { queue = [NSMutableArray new]; AxsCacheKeeperReceiptsPending[bundle] = queue; }
        // 同轮合并：同一 roundID 的快照只留最新累计（原地替换，队列顺序不变）；
        // 不同轮次各占一项——每轮累计量独立核算，跨轮合并会错认已确认量致重复或丢失。
        NSUInteger existing = NSNotFound;
        for (NSUInteger i = 0; i < queue.count; i++) if ([queue[i][@"roundID"] isEqual:roundID]) { existing = i; break; }
        if (existing != NSNotFound) {
            NSDictionary *pending=queue[existing];
            if (![pending[@"cleanupContext"] isEqual:context]) return;
            // A terminal snapshot describes its first finish boundary, including external failures.
            // Retirement after a failed write must flush it without rewriting that boundary.
            if (pending[@"round"]) {
                if (removed>[pending[@"removed"] unsignedIntegerValue] || bytes>[pending[@"bytes"] unsignedLongLongValue]) return;
                done = [self flushQueueForBundle:bundle]; return;
            }
            BOOL stale=removed<[pending[@"removed"] unsignedIntegerValue] || bytes<[pending[@"bytes"] unsignedLongLongValue] || (pending[@"round"] && !round) ||
                AxsCacheKeeperReleaseEvidenceStale(evidence,pending[@"releaseEvidence"]);
            if (!stale) {
                if (pending[@"finishedAt"]) snapshot[@"finishedAt"]=pending[@"finishedAt"];
                queue[existing] = [snapshot copy];
            }
        } else [queue addObject:[snapshot copy]];
        done = [self flushQueueForBundle:bundle];
    });
    return done;
}

+ (BOOL)updateStatusForBundle:(NSString *)bundle phase:(NSString *)phase message:(NSString *)message failed:(NSUInteger)failed effectivePaths:(NSArray *)effectivePaths discoveredPaths:(NSArray *)discoveredPaths directories:(NSDictionary *)directories {
    if (!bundle.length) return NO;
    __block BOOL done = NO;
    dispatch_sync(AxsCacheKeeperReceiptsQueue(), ^{
        if (![self flushQueueForBundle:bundle]) return;
        done = [self writeStatusForBundle:bundle phase:phase message:message failed:failed effectivePaths:effectivePaths discoveredPaths:discoveredPaths directories:directories invalidateScope:NO];
    });
    return done;
}

+ (BOOL)invalidateScopeForBundle:(NSString *)bundle phase:(NSString *)phase message:(NSString *)message failed:(NSUInteger)failed {
    if (!bundle.length) return NO;
    __block BOOL done=NO;
    dispatch_sync(AxsCacheKeeperReceiptsQueue(), ^{
        if (!AxsCacheKeeperReceiptsPending) AxsCacheKeeperReceiptsPending=[NSMutableDictionary new];
        NSMutableArray *queue=AxsCacheKeeperReceiptsPending[bundle];
        if (!queue) {queue=[NSMutableArray new];AxsCacheKeeperReceiptsPending[bundle]=queue;}
        // 连续失效只保留最后的状态，不能越过队列中还未补记的清理轮次。
        if (queue.lastObject[@"invalidateScope"]) [queue removeLastObject];
        [queue addObject:@{@"invalidateScope":@YES,@"phase":phase ?: @"",@"message":message ?: @"",@"failed":@(failed)}];
        done=[self flushQueueForBundle:bundle];
    });
    return done;
}

#pragma mark - 队列内实现（须在串行队列内调用）

// 按序落盘：队首失败即停，后面的快照下次再试。返回 YES 表示队列已空。
+ (BOOL)flushQueueForBundle:(NSString *)bundle {
    NSMutableArray *queue = AxsCacheKeeperReceiptsPending[bundle];
    while (queue.count) {
        NSDictionary *item=queue.firstObject;
        if (item[@"invalidateScope"]) {
            if (![self writeStatusForBundle:bundle phase:item[@"phase"] message:item[@"message"] failed:[item[@"failed"] unsignedIntegerValue]
                effectivePaths:@[] discoveredPaths:@[] directories:@{} invalidateScope:YES]) return NO;
        } else if (![self attemptSnapshot:item bundle:bundle]) return NO;
        [queue removeObjectAtIndex:0];
    }
    [AxsCacheKeeperReceiptsPending removeObjectForKey:bundle];
    return YES;
}

// 一次读改写：返回 YES 表示已落盘或无需落盘；NO 表示损坏、未配置或写失败。
// 增量按 roundID 核算：与已确认轮次相同只计差额（重复提交为 0），不同轮次计全量。
+ (BOOL)attemptSnapshot:(NSDictionary *)snapshot bundle:(NSString *)bundle {
    if (!AxsCacheKeeperReceiptsFolder.length) return NO;
    NSString *path = [[AxsCacheKeeperReceiptsFolder stringByAppendingPathComponent:bundle] stringByAppendingString:@".auto.plist"];
    NSDictionary *previous = AxsCacheKeeperReadReceipt(path);
    if (!previous) {
        // 损坏/不可读的回执：明确失败，永不以累计 0 覆盖。恢复须手动删除损坏文件后重试。
        NSLog(@"[CacheKeeper] 回执文件损坏，拒绝覆盖：%@", path);
        return NO;
    }
    NSString *roundID = snapshot[@"roundID"];
    NSUInteger submittedRemoved = [snapshot[@"removed"] unsignedIntegerValue];
    unsigned long long submittedBytes = [snapshot[@"bytes"] unsignedLongLongValue];
    BOOL sameRound=[previous[@"confirmedRoundID"] isEqual:roundID];
    // Bounded terminal history also rejects delayed resubmission of a retained earlier round.
    // Such a round cannot reopen after a newer round started (Scanner's ordered-submit contract).
    NSDictionary *oldTerminal=nil;
    for (NSDictionary *row in previous[@"cleanupHistory"][@"rounds"])
        if ([row[@"roundID"] isEqual:roundID]) {oldTerminal=row;break;}
    if (!oldTerminal && [previous[@"lastEffectiveCleanup"][@"roundID"] isEqual:roundID]) oldTerminal=previous[@"lastEffectiveCleanup"];
    if (sameRound && previous[@"cleanupContext"] && ![previous[@"cleanupContext"] isEqual:snapshot[@"cleanupContext"]]) return NO;
    if (oldTerminal) {
        if (sameRound && (submittedRemoved>[oldTerminal[@"removed"] unsignedIntegerValue] ||
            submittedBytes>[oldTerminal[@"bytes"] unsignedLongLongValue])) return NO;
        return YES; // A finished round cannot reopen or replace its original terminal evidence.
    }
    if (sameRound && (submittedRemoved<[previous[@"confirmedRemoved"] unsignedIntegerValue] ||
        submittedBytes<[previous[@"confirmedBytes"] unsignedLongLongValue] ||
        AxsCacheKeeperReleaseEvidenceStale(snapshot[@"releaseEvidence"],previous[@"releaseEvidence"]))) return YES;
    NSUInteger prevRemoved = [previous[@"removed"] unsignedIntegerValue];
    unsigned long long prevBytes = [previous[@"bytes"] unsignedLongLongValue];
    NSUInteger incrementRemoved;
    unsigned long long incrementBytes;
    if (sameRound) {
        NSUInteger confirmedRemoved = [previous[@"confirmedRemoved"] unsignedIntegerValue];
        unsigned long long confirmedBytes = [previous[@"confirmedBytes"] unsignedLongLongValue];
        incrementRemoved = submittedRemoved > confirmedRemoved ? submittedRemoved - confirmedRemoved : 0;
        incrementBytes = submittedBytes > confirmedBytes ? submittedBytes - confirmedBytes : 0;
    } else {
        incrementRemoved = submittedRemoved;
        incrementBytes = submittedBytes;
    }
    NSDictionary *round = snapshot[@"round"];
    NSArray *known = snapshot[@"discoveredPaths"] ?: (sameRound ? previous[@"discoveredPaths"] : nil) ?: @[];
    NSDictionary *directories = snapshot[@"directories"];
    NSDictionary *history=axs_cachekeeper_cleanup_history_update(previous,snapshot);
    if (!history) return NO;
    // 去重：增量为 0、非退役、展示内容未变且 30 秒内写过——不重复落盘（沿用旧 report 的去重语义）。
    // 覆盖完整性变化同样打破去重（任务 5/6：发现不完整时面板须如实展示，不得沿用旧的完整标记）。
    if (sameRound && !round && !incrementRemoved && !incrementBytes && [previous[@"phase"] isEqual:snapshot[@"phase"]] && [previous[@"message"] isEqual:snapshot[@"message"]] &&
        [previous[@"failed"] unsignedIntegerValue] == [snapshot[@"failed"] unsignedIntegerValue] && [previous[@"effectivePaths"] isEqual:snapshot[@"effectivePaths"]] &&
        [previous[@"discoveredPaths"] isEqual:known] && [previous[@"coverageComplete"] isEqual:snapshot[@"coverageComplete"]] &&
        ((!previous[@"releaseEvidence"] && !snapshot[@"releaseEvidence"]) || [previous[@"releaseEvidence"] isEqual:snapshot[@"releaseEvidence"]]) &&
        !directories && -[previous[@"updated"] timeIntervalSinceNow] < 30) return YES;
    NSMutableDictionary *report = [@{@"updated":NSDate.date, @"phase":snapshot[@"phase"], @"message":snapshot[@"message"],
        @"removed":@(prevRemoved + incrementRemoved),
        @"bytes":@(prevBytes + incrementBytes), @"failed":snapshot[@"failed"],
        @"lastRemoved":round ? round[@"removed"] : (previous[@"lastRemoved"] ?: @0),
        @"lastBytes":round ? round[@"bytes"] : (previous[@"lastBytes"] ?: @0),
        @"endReason":round ? snapshot[@"endReason"] : (previous[@"endReason"] ?: @0),
        @"confirmedRoundID":roundID, @"confirmedRemoved":@(submittedRemoved), @"confirmedBytes":@(submittedBytes),
        @"coverageComplete":snapshot[@"coverageComplete"] ?: (previous[@"coverageComplete"] ?: @NO),
        @"effectivePaths":snapshot[@"effectivePaths"], @"discoveredPaths":known, @"directories":directories ?: (sameRound ? previous[@"directories"] : nil) ?: @{}} mutableCopy];
    if (snapshot[@"releaseEvidence"]) report[@"releaseEvidence"]=snapshot[@"releaseEvidence"];
    [report addEntriesFromDictionary:history];
    if (![report writeToFile:path atomically:YES]) { NSLog(@"[CacheKeeper] 无法保存 %@ 清理状态", bundle); return NO; }
    return YES;
}

// 展示状态写盘：累计量与已确认轮次原样保留；损坏回执同样明确失败、不覆盖。
+ (BOOL)writeStatusForBundle:(NSString *)bundle phase:(NSString *)phase message:(NSString *)message failed:(NSUInteger)failed effectivePaths:(NSArray *)effectivePaths discoveredPaths:(NSArray *)discoveredPaths directories:(NSDictionary *)directories invalidateScope:(BOOL)invalidate {
    if (!AxsCacheKeeperReceiptsFolder.length) return NO;
    NSString *path = [[AxsCacheKeeperReceiptsFolder stringByAppendingPathComponent:bundle] stringByAppendingString:@".auto.plist"];
    NSDictionary *previous = AxsCacheKeeperReadReceipt(path);
    if (!previous) {
        NSLog(@"[CacheKeeper] 回执文件损坏，拒绝覆盖：%@", path);
        return NO;
    }
    NSArray *known = discoveredPaths ?: (previous[@"discoveredPaths"] ?: @[]);
    if ([previous[@"phase"] isEqual:phase] && [previous[@"message"] isEqual:message] &&
        [previous[@"failed"] unsignedIntegerValue] == failed && [previous[@"effectivePaths"] isEqual:(effectivePaths ?: @[])] &&
        [previous[@"discoveredPaths"] isEqual:known] && (!directories || ([previous[@"directories"] isEqual:directories] &&
        (!invalidate || [previous[@"coverageComplete"] isEqual:@NO]))) && -[previous[@"updated"] timeIntervalSinceNow] < 30) return YES;
    NSMutableDictionary *report = [@{@"updated":NSDate.date, @"phase":phase ?: @"", @"message":message ?: @"",
        @"removed":previous[@"removed"] ?: @0, @"bytes":previous[@"bytes"] ?: @0, @"failed":@(failed),
        @"lastRemoved":previous[@"lastRemoved"] ?: @0, @"lastBytes":previous[@"lastBytes"] ?: @0,
        @"endReason":previous[@"endReason"] ?: @0,
        @"confirmedRoundID":previous[@"confirmedRoundID"] ?: @"", @"confirmedRemoved":previous[@"confirmedRemoved"] ?: @0, @"confirmedBytes":previous[@"confirmedBytes"] ?: @0,
        @"coverageComplete":invalidate ? @NO : (previous[@"coverageComplete"] ?: @NO),
        @"effectivePaths":effectivePaths ?: @[], @"discoveredPaths":known, @"directories":directories ?: previous[@"directories"] ?: @{}} mutableCopy];
    if (previous[@"releaseEvidence"]) report[@"releaseEvidence"]=previous[@"releaseEvidence"];
    for (NSString *key in @[@"cleanupHistory",@"lastEffectiveCleanup",@"cleanupContext"])
        if (previous[key]) report[key]=previous[key];
    if (![report writeToFile:path atomically:YES]) { NSLog(@"[CacheKeeper] 无法保存 %@ 清理状态", bundle); return NO; }
    return YES;
}

@end
