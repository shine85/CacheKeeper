#import <Foundation/Foundation.h>
#import "AxsCacheKeeperImageCacheStatus.h"
#include <stdio.h>
#include <stdlib.h>

static void ck_write_status_require(BOOL condition,const char *message) {
    if (!condition) {fprintf(stderr,"FAIL: image-write-status: %s\n",message);exit(1);}
}
static void ck_write_status_payload(AxsCacheKeeperWriteObservation *observation,uint64_t epoch,unsigned writer,BOOL blocked,BOOL nonempty) {
#if AXS_CACHEKEEPER_WRITE_PAYLOAD_OBSERVATION
    axs_cachekeeper_write_observe_payload(observation,epoch,writer,blocked,nonempty);
#else
    (void)nonempty;axs_cachekeeper_write_observe(observation,epoch,writer,blocked);
#endif
}
static NSDictionary *ck_write_status_legacy(NSDictionary *record,NSUInteger schema) {
    NSData *bytes=[NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    NSMutableDictionary *legacy=[NSPropertyListSerialization propertyListWithData:bytes options:NSPropertyListMutableContainersAndLeaves format:NULL error:nil];
    legacy[@"schemaVersion"]=@(schema);[legacy removeObjectForKey:@"payloadBasis"];[legacy removeObjectForKey:@"unclassifiedMeaning"];
    NSMutableArray *containers=[legacy[@"epochs"] mutableCopy];[containers addObject:legacy[@"unattributed"]];
    for(NSMutableDictionary *row in containers) {
        if(schema==1) [row removeObjectForKey:@"identityState"];
        for(NSString *writer in @[@"data",@"extended"]) for(NSString *key in @[@"nonemptyAttempts",@"nonemptyAllowed",@"nonemptyBlocked",@"emptyAttempts",@"emptyAllowed",@"emptyBlocked"])
            [row[writer] removeObjectForKey:key];
    }
    return legacy;
}
static void ck_write_status_roundtrip(AxsCacheKeeperWriteObservation observation) {
    NSDictionary *record=axs_cachekeeper_write_observation_record(observation);
    ck_write_status_require(axs_cachekeeper_write_boolean(record[@"truncated"]),"producer truncation is a Foundation boolean at zero and after eviction");
    ck_write_status_require([axs_cachekeeper_write_observation_projection(record) isEqual:record],"actual producer record passes the strict observation projection");
    if ([record[@"schemaVersion"] unsignedIntegerValue]>=2) {
        NSMutableDictionary *legacy;
        for (NSDictionary *row in record[@"epochs"]) {
            ck_write_status_require([row[@"identityState"] isEqual:([row[@"enabled"] boolValue] ? @"verified" : @"notRevalidated")],"current epochs state whether identity was revalidated");
        }
        legacy=[ck_write_status_legacy(record,1) mutableCopy];
        ck_write_status_require([axs_cachekeeper_write_observation_projection(legacy) isEqual:legacy],"schema one stays readable without inventing identity verification");
        legacy=[ck_write_status_legacy(record,2) mutableCopy];
        ck_write_status_require([axs_cachekeeper_write_observation_projection(legacy) isEqual:legacy],"schema two preserves missing payload evidence instead of inventing zeros");
        if ([record[@"epochs"] count]) {
            NSMutableDictionary *badIdentity=[record mutableCopy];NSMutableArray *badRows=[record[@"epochs"] mutableCopy];
            NSMutableDictionary *badRow=[badRows[0] mutableCopy];badRow[@"identityState"]=[badRow[@"enabled"] boolValue] ? @"notRevalidated" : @"verified";
            badRows[0]=badRow;badIdentity[@"epochs"]=badRows;
            ck_write_status_require(!axs_cachekeeper_write_observation_projection(badIdentity),"contradictory identity claim is rejected");
            [badRow removeObjectForKey:@"identityState"];
            ck_write_status_require(!axs_cachekeeper_write_observation_projection(badIdentity),"schema two requires every identity state");
        }
    }
    for (NSNumber *format in @[@(NSPropertyListXMLFormat_v1_0),@(NSPropertyListBinaryFormat_v1_0)]) {
        NSError *error=nil;
        NSData *data=[NSPropertyListSerialization dataWithPropertyList:record format:format.unsignedIntegerValue options:0 error:&error];
        NSDictionary *decoded=data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:&error] : nil;
        ck_write_status_require(data && !error && [decoded isEqual:record] &&
            [axs_cachekeeper_write_observation_projection(decoded) isEqual:record],"XML and binary property lists retain boolean types and exact writer counts");
    }
    NSError *error=nil;NSData *json=[NSJSONSerialization dataWithJSONObject:record options:0 error:&error];
    NSDictionary *decoded=json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:&error] : nil;
    ck_write_status_require(json && !error && [axs_cachekeeper_write_observation_projection(decoded) isEqual:record],"JSON roundtrip retains strict boolean identity");
    NSMutableDictionary *bad=[record mutableCopy];
    // The shipped bug boxes a C relational expression as int, even though it is
    // numerically 0/1. The validator must keep rejecting that old representation.
    bad[@"truncated"]=@(observation.droppedEpochs>0);
    ck_write_status_require(!axs_cachekeeper_write_observation_projection(bad),"integer comparison boxing cannot impersonate a boolean");
    for (NSNumber *integer in @[@0,@1]) {
        bad=[record mutableCopy];bad[@"overflow"]=integer;
        ck_write_status_require(!axs_cachekeeper_write_observation_projection(bad),"overflow rejects numeric zero and one");
    }
    NSDictionary *receipt=@{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"ready",@"reason":@"none",
        @"observed":@0,@"eligible":@0,@"restricted":@0,@"writesBlocked":@0,@"queued":@0,@"submitted":@0,
        @"apiCompleted":@0,@"skipped":@0,@"pending":@0,@"updated":[NSDate dateWithTimeIntervalSince1970:120],
        @"bytesState":@"notMeasured",@"writeObservation":record};
    ck_write_status_require(axs_cachekeeper_image_cache_raw_projection(receipt)!=nil,"producer write observation remains valid inside the full public receipt");
    ck_write_status_require([axs_cachekeeper_image_cache_message(receipt) containsString:@"SDWebImage 写入观测"],
        "summary explicitly identifies the writer observation");
    NSMutableDictionary *legacy=[receipt mutableCopy];[legacy removeObjectForKey:@"writeObservation"];
    legacy[@"writesBlocked"]=@7;legacy[@"apiCompleted"]=@1;legacy[@"queued"]=@1;legacy[@"submitted"]=@1;legacy[@"pending"]=@0;
    NSString *legacyMessage=axs_cachekeeper_image_cache_message(legacy);
    ck_write_status_require([legacyMessage containsString:@"写入观测未记录"] && ![legacyMessage containsString:@"限制写盘 7 次"],
        "legacy API completion and aggregate write counters cannot impersonate writer observation");
    NSMutableDictionary *completionOnly=[legacy mutableCopy];[completionOnly removeObjectForKey:@"writeObservation"];
    NSDictionary *completionExport=axs_cachekeeper_image_cache_projection(completionOnly);
    ck_write_status_require(!completionExport[@"writeObservation"] && ![axs_cachekeeper_image_cache_message(completionOnly) containsString:@"data 1/1/0"],
        "API completion never creates blocked writer evidence");
    legacy[@"reason"]=@"appDisabled";
    ck_write_status_require([axs_cachekeeper_image_cache_message(legacy) containsString:@"未开启"],
        "specific disabled state remains visible without historical writer observations");
}
#if AXS_CACHEKEEPER_WRITE_PAYLOAD_OBSERVATION
static void ck_write_status_owner_evidence(NSDictionary *baseReceipt) {
    AxsCacheKeeperWriteObservation observation={0};
    uint64_t first=axs_cachekeeper_write_epoch_begin(&observation,1,1,true,2);
    AxsCacheKeeperImageOwnerOutcome attributed=axs_cachekeeper_image_owner_outcome_classify(YES,YES,YES,YES,YES,YES,NO);
    axs_cachekeeper_write_observe_owner_outcome(&observation,first,0,YES,2,12,attributed);
    axs_cachekeeper_write_observe_owner_outcome(&observation,first,1,NO,2,12,attributed);
    ck_write_status_payload(&observation,first,0,false,NO);
    uint64_t second=axs_cachekeeper_write_epoch_begin(&observation,2,1,false,2);
    axs_cachekeeper_write_observe_owner_outcome(&observation,second,0,NO,2,12,attributed);
    NSDictionary *writer=axs_cachekeeper_write_observation_record(observation);
    NSDictionary *evidence=axs_cachekeeper_owner_write_evidence_record(&observation);
    NSDictionary *attribution=axs_cachekeeper_owner_attribution_record(&observation);
    NSArray *evidenceEpochs=evidence[@"epochs"];
    NSDictionary *one=evidenceEpochs[0];
    NSDictionary *two=evidenceEpochs[1];
    NSDictionary *owner=one[@"owners"][0];
    NSMutableDictionary *receipt=[baseReceipt mutableCopy];
    receipt[@"writeObservation"]=writer;receipt[@"ownerWriteEvidence"]=evidence;receipt[@"ownerAttribution"]=attribution;
    for (NSNumber *schema in @[@1,@2,@3]) {
        receipt[@"writeObservation"]=[schema isEqual:@3] ? writer : ck_write_status_legacy(writer,schema.unsignedIntegerValue);
        [receipt removeObjectForKey:@"ownerWriteEvidence"];[receipt removeObjectForKey:@"ownerAttribution"];
        NSDictionary *old=axs_cachekeeper_image_cache_projection(receipt);
        ck_write_status_require(old && !old[@"ownerWriteEvidence"],"older receipts omit owner evidence through export");
    }
    receipt[@"writeObservation"]=writer;receipt[@"ownerWriteEvidence"]=evidence;receipt[@"ownerAttribution"]=attribution;
    ck_write_status_require([axs_cachekeeper_image_cache_projection(receipt)[@"ownerAttribution"] isEqual:attribution],
        "versioned owner decision outcomes reconcile with every classified writer epoch");
    ck_write_status_require([axs_cachekeeper_image_cache_projection(receipt)[@"ownerWriteEvidence"] isEqual:evidence],
        "complete nonempty decisions for the same owner survive mode changes and export");
    ck_write_status_require([attribution[@"scope"] isEqual:@"finalOwnerDecision"] &&
        [attribution[@"epochs"][0][@"outcomes"][@"attributed"] isEqual:@2] &&
        [attribution[@"epochs"][1][@"outcomes"][@"attributed"] isEqual:@1],
        "diagnostics classify the same final owner ordinals without re-reading weak owners");
    for (NSDictionary *legacy in @[ck_write_status_legacy(writer,1),ck_write_status_legacy(writer,2)]) {
        receipt[@"writeObservation"]=legacy;
        ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"owner evidence requires classified writer counts");
    }
    [receipt removeObjectForKey:@"writeObservation"];
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"owner evidence requires its writer sibling");
    receipt[@"writeObservation"]=writer;
    NSMutableDictionary *badAttribution=[attribution mutableCopy];[receipt removeObjectForKey:@"ownerAttribution"];
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"owner evidence rejects missing attribution diagnostics");
    receipt[@"ownerAttribution"]=attribution;[receipt removeObjectForKey:@"ownerWriteEvidence"];
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"attribution rejects missing owner evidence");
    receipt[@"ownerWriteEvidence"]=evidence;
    receipt[@"ownerAttribution"]=badAttribution;
    NSMutableArray *badEpochs=[attribution[@"epochs"] mutableCopy];NSMutableDictionary *badOutcome=[badEpochs[0] mutableCopy];
    badOutcome[@"outcomes"]=@{@"attributed":@0};badEpochs[0]=badOutcome;badAttribution[@"epochs"]=badEpochs;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"diagnostics reject unknown or missing outcome enum keys");
    badEpochs=[attribution[@"epochs"] mutableCopy];badOutcome=[badEpochs[0] mutableCopy];
    badOutcome[@"outcomes"]=[attribution[@"epochs"][0][@"outcomes"] mutableCopy];badOutcome[@"outcomes"][@"unclassified"]=@1;
    badEpochs[0]=badOutcome;badAttribution=[attribution mutableCopy];badAttribution[@"epochs"]=badEpochs;receipt[@"ownerAttribution"]=badAttribution;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"an explicit unclassified bucket cannot coexist with other classifications");
    receipt[@"ownerAttribution"]=attribution;
    NSMutableDictionary *badCounter=[attribution mutableCopy];
    NSMutableArray *counterEpochs=[attribution[@"epochs"] mutableCopy];NSMutableDictionary *counterRow=[counterEpochs[0] mutableCopy];
    NSMutableDictionary *outcomes=[counterRow[@"outcomes"] mutableCopy];outcomes[@"attributed"]=@YES;counterRow[@"outcomes"]=outcomes;
    counterEpochs[0]=counterRow;badCounter[@"epochs"]=counterEpochs;receipt[@"ownerAttribution"]=badCounter;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"outcome counters reject boolean-shaped numbers");
    receipt[@"ownerAttribution"]=attribution;
    badCounter=[attribution mutableCopy];counterEpochs=[attribution[@"epochs"] mutableCopy];counterRow=[counterEpochs[0] mutableCopy];
    counterRow[@"overflow"]=@YES;
    counterEpochs[0]=counterRow;badCounter[@"epochs"]=counterEpochs;receipt[@"ownerAttribution"]=badCounter;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"overflow cannot be claimed below the saturated total");
    receipt[@"ownerAttribution"]=attribution;
    badCounter=[attribution mutableCopy];NSMutableDictionary *unattributed=[attribution[@"unattributed"] mutableCopy];
    unattributed[@"unclassified"]=@1;badCounter[@"unattributed"]=unattributed;receipt[@"ownerAttribution"]=badCounter;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"unattributed outcomes reconcile with unattributed writer attempts");
    receipt[@"ownerAttribution"]=attribution;
    NSMutableDictionary *partial=[one mutableCopy];partial[@"owners"]=@[];partial[@"omitted"]=@YES;
    NSMutableDictionary *changed=[evidence mutableCopy];changed[@"epochs"]=@[partial,two];receipt[@"ownerWriteEvidence"]=changed;
    ck_write_status_require(axs_cachekeeper_image_cache_raw_projection(receipt)!=nil,"a partial epoch may omit unattributed decisions");
    partial[@"omitted"]=@NO;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"a complete epoch accounts for every nonempty decision");
    for (NSArray *rows in @[@[one],@[one,two,two],@[two,one],@[one,one]]) {
        changed[@"epochs"]=rows;
        ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"owner epochs must match every retained writer epoch in order");
    }
    NSMutableDictionary *row=[one mutableCopy], *entry=[owner mutableCopy];
    changed[@"epochs"]=@[row,two];row[@"owners"]=@[entry];row[@"omitted"]=@YES;
    for (NSString *key in @[@"dataBlocked",@"dataForwarded",@"extendedBlocked",@"extendedForwarded"]) {
        entry[key]=@2;
        ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"partial owner counts cannot exceed the matching writer decision");
        entry[key]=owner[key];
    }
    for (NSString *key in owner) {
        entry[key]=@YES;
        ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"owner ordinals and all counters reject booleans");
        [entry removeObjectForKey:key];
        ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"each owner requires its ordinal and all four counters");
        entry[key]=owner[key];
    }
    for (id invalid in @[@0,@(-1),@1.5,@"12",@(AXS_CACHEKEEPER_WRITE_MAX+1)]) {
        entry[@"owner"]=invalid;
        ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"owner ordinal must be a positive bounded integer");
    }
    entry[@"owner"]=owner[@"owner"];
    entry[@"dataBlocked"]=@0;entry[@"extendedForwarded"]=@0;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"a zero-evidence owner cannot be listed");
    entry[@"dataBlocked"]=@1;
    NSMutableDictionary *other=[owner mutableCopy];other[@"dataBlocked"]=@0;
    row[@"owners"]=@[entry,other];
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"a repeated owner is rejected even if totals fit");
    other[@"owner"]=@13;
    ck_write_status_require(axs_cachekeeper_image_cache_raw_projection(receipt)!=nil,"distinct owners may divide the matching writer decisions");
    other[@"dataBlocked"]=@1;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"partial owner counts are bounded in aggregate across distinct owners");
    other[@"dataBlocked"]=@0;
    row[@"epoch"]=@YES;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"epoch rejects booleans");
    row[@"epoch"]=@1;row[@"omitted"]=@1;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"omitted requires a Foundation boolean");
    row[@"omitted"]=@NO;changed[@"schemaVersion"]=@YES;
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"owner evidence schema rejects booleans");
    changed[@"schemaVersion"]=@1;changed[@"scope"]=@"sharedBetweenEngines";
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"owner ordinals are restricted to one image cache engine");
    changed[@"scope"]=evidence[@"scope"];
    for (NSMutableDictionary *level in @[changed,row,entry]) {
        level[@"path"]=@"/private/canary";
        ck_write_status_require(!axs_cachekeeper_image_cache_projection(receipt),"unexpected private fields reject the entire export");
        [level removeObjectForKey:@"path"];
    }
    AxsCacheKeeperWriteObservation bounded={0};
    uint64_t boundedEpoch=axs_cachekeeper_write_epoch_begin(&bounded,1,1,true,2);
    for (uint64_t ownerID=1;ownerID<=5;ownerID++)
        axs_cachekeeper_write_observe_owner_outcome(&bounded,boundedEpoch,0,YES,2,ownerID,attributed);
    receipt[@"writeObservation"]=axs_cachekeeper_write_observation_record(bounded);
    receipt[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&bounded);
    receipt[@"ownerAttribution"]=axs_cachekeeper_owner_attribution_record(&bounded);
    NSDictionary *boundedEvidence=axs_cachekeeper_image_cache_raw_projection(receipt);
    ck_write_status_require(boundedEvidence!=nil,"production observation with five owners passes raw receipt validation");
    if (boundedEvidence) {
        NSDictionary *boundedOwnerEpoch=boundedEvidence[@"ownerWriteEvidence"][@"epochs"][0];
        NSArray *boundedOwners=boundedOwnerEpoch[@"owners"];
        ck_write_status_require(boundedOwners.count==AXS_CACHEKEEPER_WRITE_OWNER_CAP &&
            [boundedOwnerEpoch[@"omitted"] boolValue],
            "fifth owner is capped and omission is recorded by the production observation");
        ck_write_status_require([boundedEvidence[@"ownerAttribution"][@"epochs"][0][@"outcomes"][@"attributed"] unsignedLongLongValue]==5,
            "owner outcome totals retain all five decisions despite bounded detail");
    }
    AxsCacheKeeperWriteObservation fourOwners={0};
    uint64_t fourEpoch=axs_cachekeeper_write_epoch_begin(&fourOwners,1,1,true,2);
    for (uint64_t ownerID=1;ownerID<=4;ownerID++)
        axs_cachekeeper_write_observe_owner_outcome(&fourOwners,fourEpoch,0,YES,2,ownerID,attributed);
    receipt[@"writeObservation"]=axs_cachekeeper_write_observation_record(fourOwners);
    receipt[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&fourOwners);
    receipt[@"ownerAttribution"]=axs_cachekeeper_owner_attribution_record(&fourOwners);
    NSDictionary *fourEvidence=axs_cachekeeper_image_cache_raw_projection(receipt);
    ck_write_status_require(fourEvidence!=nil,"four producer-observed owners pass raw receipt validation");
    if (fourEvidence) {
        NSDictionary *fourOwnerEpoch=fourEvidence[@"ownerWriteEvidence"][@"epochs"][0];
        NSArray *fourOwnerRows=fourOwnerEpoch[@"owners"];
        ck_write_status_require(fourOwnerRows.count==AXS_CACHEKEEPER_WRITE_OWNER_CAP &&
            ![fourOwnerEpoch[@"omitted"] boolValue],
            "four producer-observed owners form a complete receipt");
    }
    receipt[@"writeObservation"]=writer;receipt[@"ownerWriteEvidence"]=evidence;receipt[@"ownerAttribution"]=attribution;
    AxsCacheKeeperWriteCounts *data=&observation.epochs[0].writers[0];
    *data=(AxsCacheKeeperWriteCounts){.attempts=AXS_CACHEKEEPER_WRITE_MAX,.allowed=AXS_CACHEKEEPER_WRITE_MAX,
        .nonemptyAttempts=AXS_CACHEKEEPER_WRITE_MAX,.nonemptyAllowed=AXS_CACHEKEEPER_WRITE_MAX,.overflow=true};
    observation.epochs[0].ownerOutcomes.values[AxsCacheKeeperImageOwnerOutcomeAttributed]=AXS_CACHEKEEPER_WRITE_MAX;
    observation.epochs[0].ownerOutcomes.total=AXS_CACHEKEEPER_WRITE_MAX;
    observation.epochs[0].ownerOutcomes.overflow=true;
    receipt[@"writeObservation"]=axs_cachekeeper_write_observation_record(observation);
    receipt[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&observation);
    receipt[@"ownerAttribution"]=axs_cachekeeper_owner_attribution_record(&observation);
    ck_write_status_require(!axs_cachekeeper_image_cache_raw_projection(receipt),"epoch writer overflow prevents claiming complete owner evidence");
    observation.epochs[0].ownersOmitted=true;
    receipt[@"ownerWriteEvidence"]=axs_cachekeeper_owner_write_evidence_record(&observation);
    ck_write_status_require(axs_cachekeeper_image_cache_raw_projection(receipt)!=nil,"overflow in one epoch allows a partial owner record only for that epoch");
#if AXS_CACHEKEEPER_OWNER_WRITES
    AxsCacheKeeperWriteObservation terminal={0};
    for (unsigned i=0;i<AXS_CACHEKEEPER_WRITE_EPOCH_CAP;i++) {
        axs_cachekeeper_write_epoch_begin(&terminal,i+1,1,true,2);
    }
    terminal.lastEpoch=AXS_CACHEKEEPER_WRITE_MAX;
    terminal.droppedEpochs=terminal.lastEpoch-terminal.count;
    for (unsigned i=0;i<terminal.count;i++) terminal.epochs[i].identifier=terminal.droppedEpochs+i+1;
    axs_cachekeeper_write_observe_owner(&terminal,terminal.lastEpoch,0,true,true,12);
    ck_write_status_require(!axs_cachekeeper_write_epoch_begin(&terminal,17,1,true,2) && terminal.overflow,
        "terminal epoch identifier exhaustion is independent of per-writer overflow");
    receipt[@"writeObservation"]=axs_cachekeeper_write_observation_record(terminal);
    NSDictionary *terminalEvidence=axs_cachekeeper_owner_write_evidence_record(&terminal);
    receipt[@"ownerWriteEvidence"]=terminalEvidence;
    ck_write_status_require(![terminalEvidence[@"epochs"][terminal.count-1][@"omitted"] boolValue] &&
        [axs_cachekeeper_image_cache_projection(receipt)[@"ownerWriteEvidence"] isEqual:terminalEvidence],
        "retained owner decisions can be complete after terminal epoch exhaustion");
#endif
}
#endif
void axs_cachekeeper_run_write_status_tests(void) {
    AxsCacheKeeperWriteObservation observation={0};
    ck_write_status_roundtrip(observation);
    NSDictionary *zeroReceipt=@{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"ready",@"reason":@"none",
        @"observed":@0,@"eligible":@0,@"restricted":@0,@"writesBlocked":@0,@"queued":@0,@"submitted":@0,
        @"apiCompleted":@0,@"skipped":@0,@"pending":@0,@"updated":[NSDate dateWithTimeIntervalSince1970:120],
        @"bytesState":@"notMeasured",@"writeObservation":axs_cachekeeper_write_observation_record(observation)};
    ck_write_status_require([axs_cachekeeper_image_cache_message(zeroReceipt) containsString:@"本记录没有 SDWebImage 写入尝试观测"],
        "zero-attempt observation does not claim a writer decision");
    uint64_t epoch=axs_cachekeeper_write_epoch_begin(&observation,1,1,true,2);
    ck_write_status_payload(&observation,epoch,0,true,YES);ck_write_status_payload(&observation,epoch,1,true,YES);
    ck_write_status_roundtrip(observation);
    NSDictionary *blockedReceipt=@{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"ready",@"reason":@"none",
        @"observed":@0,@"eligible":@0,@"restricted":@0,@"writesBlocked":@2,@"queued":@0,@"submitted":@0,
        @"apiCompleted":@0,@"skipped":@0,@"pending":@0,@"updated":[NSDate dateWithTimeIntervalSince1970:120],
        @"bytesState":@"notMeasured",@"writeObservation":axs_cachekeeper_write_observation_record(observation)};
    ck_write_status_require([axs_cachekeeper_image_cache_message(blockedReceipt) containsString:@"prevent data 1/1/0, extended 1/1/0"],
        "nonzero writer fixture reports the exact data and extended decisions");
    NSDictionary *payloadRecord=blockedReceipt[@"writeObservation"];
    ck_write_status_require([payloadRecord[@"schemaVersion"] isEqual:@3] &&
        [payloadRecord[@"epochs"][0][@"data"][@"nonemptyBlocked"] isEqual:@1],"current producer records actual nonempty decisions");
    ck_write_status_require([axs_cachekeeper_image_cache_message(blockedReceipt) containsString:@"非空 data 1/1/0"],"summary distinguishes nonempty decisions");
#if AXS_CACHEKEEPER_WRITE_PAYLOAD_OBSERVATION
    ck_write_status_owner_evidence(blockedReceipt);
#endif
    for(NSString *mutation in @[@"missing",@"sum",@"subset",@"overlap",@"boolean",@"private",@"basis"]) {
        NSData *bytes=[NSPropertyListSerialization dataWithPropertyList:payloadRecord format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        NSMutableDictionary *bad=[NSPropertyListSerialization propertyListWithData:bytes options:NSPropertyListMutableContainersAndLeaves format:NULL error:nil];
        NSMutableDictionary *counts=bad[@"epochs"][0][@"data"];
        if([mutation isEqual:@"missing"]) [counts removeObjectForKey:@"nonemptyAttempts"];
        else if([mutation isEqual:@"sum"]) counts[@"nonemptyAllowed"]=@1;
        else if([mutation isEqual:@"subset"]) {counts[@"nonemptyAttempts"]=@2;counts[@"nonemptyBlocked"]=@2;}
        else if([mutation isEqual:@"overlap"]) {counts[@"emptyAttempts"]=@1;counts[@"emptyBlocked"]=@1;}
        else if([mutation isEqual:@"boolean"]) counts[@"emptyAttempts"]=@NO;
        else if([mutation isEqual:@"private"]) counts[@"payload"]=@"private-canary";
        else bad[@"payloadBasis"]=@"diskWriteVerified";
        ck_write_status_require(!axs_cachekeeper_write_observation_projection(bad),"payload counts reject malformed sums, subsets, overlap, types and semantics");
    }
    for (uint64_t i=2;i<=18;i++) axs_cachekeeper_write_epoch_begin(&observation,i,1,false,2);
    ck_write_status_require(observation.droppedEpochs==2,"fixture genuinely evicts two epochs");
    AxsCacheKeeperWriteCounts *counts=&observation.epochs[observation.count-1].writers[0];
    *counts=(AxsCacheKeeperWriteCounts){.attempts=AXS_CACHEKEEPER_WRITE_MAX,.allowed=AXS_CACHEKEEPER_WRITE_MAX};
    axs_cachekeeper_write_observe(&observation,observation.lastEpoch,0,false);
    ck_write_status_roundtrip(observation);
}
#if AXS_CACHEKEEPER_WRITE_STATUS_STANDALONE
int main(void) {@autoreleasepool {axs_cachekeeper_run_write_status_tests();puts("PASS: image-write-status producer and strict Foundation roundtrip");return 0;}}
#endif
