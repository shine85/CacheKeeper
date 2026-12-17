#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#define AXS_CACHEKEEPER_WRITE_EPOCH_CAP 16
#define AXS_CACHEKEEPER_WRITE_MAX UINT64_C(9007199254740991)
#define AXS_CACHEKEEPER_WRITE_PAYLOAD_OBSERVATION 1
#define AXS_CACHEKEEPER_OWNER_WRITES 1
#define AXS_CACHEKEEPER_WRITE_OWNER_CAP 4
#define AXS_CACHEKEEPER_OWNER_OUTCOME_SCHEMA 1
#define AXS_CACHEKEEPER_OWNER_OUTCOME_ENUM_CAP 7
typedef struct {
    uint64_t identifier,blocked[2],forwarded[2];
} AxsCacheKeeperWriteOwner;
typedef struct {
    uint64_t attempts,allowed,blocked;
    bool overflow;
    uint64_t nonemptyAttempts,nonemptyAllowed,nonemptyBlocked;
    uint64_t emptyAttempts,emptyAllowed,emptyBlocked;
} AxsCacheKeeperWriteCounts;
typedef enum {
    AxsCacheKeeperImageOwnerOutcomeAttributed, AxsCacheKeeperImageOwnerOutcomeOwnerUnavailable,
    AxsCacheKeeperImageOwnerOutcomeEpochMismatch, AxsCacheKeeperImageOwnerOutcomeTraceDisabled,
    AxsCacheKeeperImageOwnerOutcomeInvalidated, AxsCacheKeeperImageOwnerOutcomeInstanceCheckFailed,
    AxsCacheKeeperImageOwnerOutcomeUnclassified, AxsCacheKeeperImageOwnerOutcomeCount
} AxsCacheKeeperImageOwnerOutcome;
typedef struct { uint64_t values[AxsCacheKeeperImageOwnerOutcomeCount]; uint64_t total; bool overflow; } AxsCacheKeeperImageOwnerOutcomeCounts;
_Static_assert(AxsCacheKeeperImageOwnerOutcomeCount==AXS_CACHEKEEPER_OWNER_OUTCOME_ENUM_CAP,"update bounded owner outcome storage when the enum changes");
static inline AxsCacheKeeperImageOwnerOutcome axs_cachekeeper_image_owner_outcome_classify(
    bool ownerAssigned,bool ownerPresent,bool validationAttempted,bool valid,bool sameEpoch,bool traceOwner,bool invalidated) {
    // A nonzero ordinal is the final owner decision and can be established by
    // the retained disk binding even when the weak owner reference is absent.
    if (ownerAssigned) return AxsCacheKeeperImageOwnerOutcomeAttributed;
    if (invalidated) return AxsCacheKeeperImageOwnerOutcomeInvalidated;
    if (!traceOwner) return AxsCacheKeeperImageOwnerOutcomeTraceDisabled;
    if (!sameEpoch) return AxsCacheKeeperImageOwnerOutcomeEpochMismatch;
    if (!ownerPresent) return AxsCacheKeeperImageOwnerOutcomeOwnerUnavailable;
    if (validationAttempted && !valid) return AxsCacheKeeperImageOwnerOutcomeInstanceCheckFailed;
    return AxsCacheKeeperImageOwnerOutcomeUnclassified;
}
static inline void axs_cachekeeper_image_owner_outcome_record(AxsCacheKeeperImageOwnerOutcomeCounts *counts,
    AxsCacheKeeperImageOwnerOutcome outcome) {
    if (outcome>=AxsCacheKeeperImageOwnerOutcomeCount) outcome=AxsCacheKeeperImageOwnerOutcomeUnclassified;
    if (counts->total==AXS_CACHEKEEPER_WRITE_MAX || counts->values[outcome]==AXS_CACHEKEEPER_WRITE_MAX) {
        counts->overflow=true;return;
    }
    counts->values[outcome]++;counts->total++;
}
static inline const char *axs_cachekeeper_image_owner_outcome_name(unsigned outcome) {
    static const char *names[]={"attributed","ownerUnavailable","epochMismatch","traceDisabled","invalidated","instanceCheckFailed","unclassified"};
    return names[outcome<AxsCacheKeeperImageOwnerOutcomeCount ? outcome : AxsCacheKeeperImageOwnerOutcomeUnclassified];
}
typedef struct {
    uint64_t identifier,configuration,installation;
    unsigned mode;
    bool enabled;
    AxsCacheKeeperWriteCounts writers[2];
    AxsCacheKeeperWriteOwner owners[AXS_CACHEKEEPER_WRITE_OWNER_CAP];
    unsigned ownerCount;
    bool ownersOmitted;
    AxsCacheKeeperImageOwnerOutcomeCounts ownerOutcomes;
} AxsCacheKeeperWriteEpoch;
typedef struct {
    AxsCacheKeeperWriteEpoch epochs[AXS_CACHEKEEPER_WRITE_EPOCH_CAP];
    unsigned count;
    uint64_t lastEpoch,droppedEpochs;
    bool overflow;
    AxsCacheKeeperWriteCounts unattributed[2];
    AxsCacheKeeperImageOwnerOutcomeCounts unattributedOwnerOutcomes;
} AxsCacheKeeperWriteObservation;
// 与观察计数共用 ledger 锁。常规发布只清 dirty，保留已排队的定时任务，
// 使其仍能覆盖两次发布之间的新写入。
#define AXS_CACHEKEEPER_WRITE_PUBLICATION 1
typedef struct { bool dirty,scheduled; } AxsCacheKeeperWritePublication;
static inline bool axs_cachekeeper_write_dirty(AxsCacheKeeperWritePublication *state) {
    state->dirty=true;
    if (state->scheduled) return false;
    state->scheduled=true;
    return true;
}
static inline bool axs_cachekeeper_write_due(AxsCacheKeeperWritePublication *state) {
    state->scheduled=false;
    return state->dirty;
}
static inline void axs_cachekeeper_write_captured(AxsCacheKeeperWritePublication *state) {
    state->dirty=false;
}
// An explicit disabled-policy skip preserves an earlier identity. An unsuccessful check breaks continuity.
static inline bool axs_cachekeeper_image_installation_changes(bool hadFingerprint,bool hasFingerprint,
    bool sameFingerprint,bool skippedWhileDisabled) {
    if (hasFingerprint) return !sameFingerprint;
    return hadFingerprint && !skippedWhileDisabled;
}
// Caller serializes access. Counting represents the hook decision, not disk persistence.
static inline bool axs_cachekeeper_write_count(AxsCacheKeeperWriteCounts *counts,bool blocked,unsigned payload) {
    if (counts->attempts==AXS_CACHEKEEPER_WRITE_MAX) {counts->overflow=true;return false;}
    counts->attempts++;
    if (blocked) counts->blocked++;else counts->allowed++;
    if (payload==1) {counts->emptyAttempts++;if(blocked) counts->emptyBlocked++;else counts->emptyAllowed++;}
    if (payload==2) {counts->nonemptyAttempts++;if(blocked) counts->nonemptyBlocked++;else counts->nonemptyAllowed++;}
    return true;
}
static inline uint64_t axs_cachekeeper_write_epoch_begin(AxsCacheKeeperWriteObservation *observation,
    uint64_t configuration,uint64_t installation,bool enabled,unsigned mode) {
    if (configuration>AXS_CACHEKEEPER_WRITE_MAX || installation>AXS_CACHEKEEPER_WRITE_MAX || mode>2) return 0;
    AxsCacheKeeperWriteEpoch *last=observation->count ? &observation->epochs[observation->count-1] : NULL;
    if (last && last->configuration==configuration && last->installation==installation && last->enabled==enabled && last->mode==mode) return last->identifier;
    if (observation->lastEpoch==AXS_CACHEKEEPER_WRITE_MAX) {observation->overflow=true;return 0;}
    if (observation->count==AXS_CACHEKEEPER_WRITE_EPOCH_CAP) {
        memmove(observation->epochs,observation->epochs+1,(AXS_CACHEKEEPER_WRITE_EPOCH_CAP-1)*sizeof(*observation->epochs));
        observation->count--;observation->droppedEpochs++;
    }
    AxsCacheKeeperWriteEpoch epoch={0};epoch.identifier=++observation->lastEpoch;
    epoch.configuration=configuration;epoch.installation=installation;epoch.enabled=enabled;epoch.mode=mode;
    observation->epochs[observation->count++]=epoch;return epoch.identifier;
}
static inline void axs_cachekeeper_write_observe_classified_with_outcome(AxsCacheKeeperWriteObservation *observation,uint64_t identifier,
    unsigned writer,bool blocked,unsigned payload,uint64_t owner,AxsCacheKeeperImageOwnerOutcome outcome) {
    if (writer>1) return;
    for (unsigned index=0;index<observation->count;index++) if (observation->epochs[index].identifier==identifier) {
        AxsCacheKeeperWriteEpoch *epoch=&observation->epochs[index];
        if (!axs_cachekeeper_write_count(&epoch->writers[writer],blocked,payload)) {epoch->ownersOmitted=true;return;}
        if (payload==2) axs_cachekeeper_image_owner_outcome_record(&epoch->ownerOutcomes,outcome);
        if (payload!=2) return;
        if (!owner || owner>AXS_CACHEKEEPER_WRITE_MAX) {epoch->ownersOmitted=true;return;}
        unsigned slot=0;
        while (slot<epoch->ownerCount && epoch->owners[slot].identifier!=owner) slot++;
        if (slot==AXS_CACHEKEEPER_WRITE_OWNER_CAP) {epoch->ownersOmitted=true;return;}
        if (slot==epoch->ownerCount) {epoch->owners[slot].identifier=owner;epoch->ownerCount++;}
        if (blocked) epoch->owners[slot].blocked[writer]++;
        else epoch->owners[slot].forwarded[writer]++;
        return;
    }
    if (axs_cachekeeper_write_count(&observation->unattributed[writer],blocked,payload) && payload==2)
        axs_cachekeeper_image_owner_outcome_record(&observation->unattributedOwnerOutcomes,outcome);
}
static inline void axs_cachekeeper_write_observe_classified(AxsCacheKeeperWriteObservation *observation,uint64_t identifier,unsigned writer,bool blocked,unsigned payload,uint64_t owner) {
    axs_cachekeeper_write_observe_classified_with_outcome(observation,identifier,writer,blocked,payload,owner,AxsCacheKeeperImageOwnerOutcomeUnclassified);
}
static inline void axs_cachekeeper_write_observe_owner_outcome(AxsCacheKeeperWriteObservation *observation,uint64_t identifier,
    unsigned writer,bool blocked,unsigned payload,uint64_t owner,AxsCacheKeeperImageOwnerOutcome outcome) {
    axs_cachekeeper_write_observe_classified_with_outcome(observation,identifier,writer,blocked,payload,owner,outcome);
}
// Old source fixtures did not observe length. Their decisions stay unclassified.
static inline void axs_cachekeeper_write_observe(AxsCacheKeeperWriteObservation *observation,uint64_t identifier,unsigned writer,bool blocked) {
    axs_cachekeeper_write_observe_classified(observation,identifier,writer,blocked,0,0);
}
static inline void axs_cachekeeper_write_observe_payload(AxsCacheKeeperWriteObservation *observation,uint64_t identifier,unsigned writer,bool blocked,bool nonempty) {
    axs_cachekeeper_write_observe_classified(observation,identifier,writer,blocked,nonempty ? 2 : 1,0);
}
static inline void axs_cachekeeper_write_observe_owner(AxsCacheKeeperWriteObservation *observation,uint64_t identifier,unsigned writer,bool blocked,bool nonempty,uint64_t owner) {
    axs_cachekeeper_write_observe_classified(observation,identifier,writer,blocked,nonempty ? 2 : 1,owner);
}
#ifdef __OBJC__
#import <Foundation/Foundation.h>
#include <math.h>
static inline NSDictionary *axs_cachekeeper_owner_attribution_record(const AxsCacheKeeperWriteObservation *observation) {
    NSMutableArray *epochs=[NSMutableArray new];
    for (unsigned i=0;i<observation->count;i++) {
        const AxsCacheKeeperWriteEpoch *epoch=&observation->epochs[i];NSMutableDictionary *outcomes=[NSMutableDictionary new];
        for(unsigned j=0;j<AxsCacheKeeperImageOwnerOutcomeCount;j++) outcomes[@(axs_cachekeeper_image_owner_outcome_name(j))]=@(epoch->ownerOutcomes.values[j]);
        [epochs addObject:@{@"epoch":@(epoch->identifier),@"outcomes":[outcomes copy],@"overflow":@(epoch->ownerOutcomes.overflow)}];
    }
    NSMutableDictionary *unattributed=[NSMutableDictionary new];
    for(unsigned j=0;j<AxsCacheKeeperImageOwnerOutcomeCount;j++) unattributed[@(axs_cachekeeper_image_owner_outcome_name(j))]=@(observation->unattributedOwnerOutcomes.values[j]);
    return @{@"schemaVersion":@(AXS_CACHEKEEPER_OWNER_OUTCOME_SCHEMA),@"scope":@"finalOwnerDecision",@"epochs":[epochs copy],
        @"unattributed":[unattributed copy],@"unattributedOverflow":@(observation->unattributedOwnerOutcomes.overflow)};
}
static inline NSDictionary *axs_cachekeeper_owner_write_evidence_record(const AxsCacheKeeperWriteObservation *observation) {
    NSMutableArray *epochs=[NSMutableArray new];
    for (unsigned i=0;i<observation->count;i++) {
        const AxsCacheKeeperWriteEpoch *epoch=&observation->epochs[i];
        NSMutableArray *owners=[NSMutableArray new];
        for (unsigned j=0;j<epoch->ownerCount;j++) {
            const AxsCacheKeeperWriteOwner *value=&epoch->owners[j];
            [owners addObject:@{@"owner":@(value->identifier),@"dataBlocked":@(value->blocked[0]),
                @"dataForwarded":@(value->forwarded[0]),@"extendedBlocked":@(value->blocked[1]),
                @"extendedForwarded":@(value->forwarded[1])}];
        }
        [epochs addObject:@{@"epoch":@(epoch->identifier),@"omitted":@((BOOL)epoch->ownersOmitted),@"owners":[owners copy]}];
    }
    return @{@"schemaVersion":@1,@"scope":@"singleImageCacheEngine",@"epochs":[epochs copy]};
}
static inline BOOL axs_cachekeeper_write_keys(id value,NSArray *keys) {
    return [value isKindOfClass:NSDictionary.class] && [value count]==keys.count &&
        [[NSSet setWithArray:[value allKeys]] isEqual:[NSSet setWithArray:keys]];
}
static inline BOOL axs_cachekeeper_write_number(id value) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()) return NO;
    double n=[value doubleValue];return isfinite(n) && n>=0 && n<=AXS_CACHEKEEPER_WRITE_MAX && floor(n)==n;
}
static inline BOOL axs_cachekeeper_write_boolean(id value) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID();
}
static inline NSDictionary *axs_cachekeeper_write_counts_record(AxsCacheKeeperWriteCounts counts) {
    return @{@"attempts":@(counts.attempts),@"allowed":@(counts.allowed),@"blocked":@(counts.blocked),@"overflow":@(counts.overflow),
        @"nonemptyAttempts":@(counts.nonemptyAttempts),@"nonemptyAllowed":@(counts.nonemptyAllowed),@"nonemptyBlocked":@(counts.nonemptyBlocked),
        @"emptyAttempts":@(counts.emptyAttempts),@"emptyAllowed":@(counts.emptyAllowed),@"emptyBlocked":@(counts.emptyBlocked)};
}
static inline NSDictionary *axs_cachekeeper_write_counts_projection(id value,BOOL payloadRecorded) {
    NSArray *numbers=@[@"attempts",@"allowed",@"blocked"];
    if(payloadRecorded) numbers=[numbers arrayByAddingObjectsFromArray:@[@"nonemptyAttempts",@"nonemptyAllowed",@"nonemptyBlocked",@"emptyAttempts",@"emptyAllowed",@"emptyBlocked"]];
    if (!axs_cachekeeper_write_keys(value,[numbers arrayByAddingObject:@"overflow"]) || !axs_cachekeeper_write_boolean(value[@"overflow"])) return nil;
    for (NSString *key in numbers) if (!axs_cachekeeper_write_number(value[key])) return nil;
    uint64_t attempts=[value[@"attempts"] unsignedLongLongValue],allowed=[value[@"allowed"] unsignedLongLongValue],blocked=[value[@"blocked"] unsignedLongLongValue];
    if (allowed>attempts || blocked!=attempts-allowed || ([value[@"overflow"] boolValue] && attempts!=AXS_CACHEKEEPER_WRITE_MAX)) return nil;
    if(payloadRecorded) {
        uint64_t na=[value[@"nonemptyAttempts"] unsignedLongLongValue],nl=[value[@"nonemptyAllowed"] unsignedLongLongValue],nb=[value[@"nonemptyBlocked"] unsignedLongLongValue],
            ea=[value[@"emptyAttempts"] unsignedLongLongValue],el=[value[@"emptyAllowed"] unsignedLongLongValue],eb=[value[@"emptyBlocked"] unsignedLongLongValue];
        if(nl>na || nb!=na-nl || el>ea || eb!=ea-el || na>attempts || ea>attempts-na ||
            nl>allowed || el>allowed-nl || nb>blocked || eb>blocked-nb) return nil;
    }
    return [value copy];
}
static inline NSDictionary *axs_cachekeeper_write_observation_record(AxsCacheKeeperWriteObservation observation) {
    NSMutableArray *epochs=[NSMutableArray new];NSArray *modes=@[@"auto",@"clean",@"prevent"];
    for (unsigned i=0;i<observation.count && i<AXS_CACHEKEEPER_WRITE_EPOCH_CAP;i++) {
        AxsCacheKeeperWriteEpoch row=observation.epochs[i];if (row.mode>2) return nil;
        [epochs addObject:@{@"epoch":@(row.identifier),@"configuration":@(row.configuration),@"installation":@(row.installation),
            @"identityState":row.enabled ? @"verified" : @"notRevalidated",
            @"enabled":@(row.enabled),@"mode":modes[row.mode],@"data":axs_cachekeeper_write_counts_record(row.writers[0]),
            @"extended":axs_cachekeeper_write_counts_record(row.writers[1])}];
    }
    return @{@"schemaVersion":@3,@"scope":@"boundWriterDecisions",@"attemptBasis":@"dataAndKeyNonNil",@"allowedMeaning":@"originalCallForwarded",
        @"payloadBasis":@"lengthAtHookEntry",@"unclassifiedMeaning":@"totalMinusEmptyAndNonempty",
        @"diskPersistence":@"notMeasured",@"lastEpoch":@(observation.lastEpoch),@"droppedEpochs":@(observation.droppedEpochs),
        @"truncated":@((BOOL)(observation.droppedEpochs>0)),@"overflow":@(observation.overflow),@"epochs":[epochs copy],
        @"unattributed":@{@"data":axs_cachekeeper_write_counts_record(observation.unattributed[0]),@"extended":axs_cachekeeper_write_counts_record(observation.unattributed[1])}};
}
static inline NSDictionary *axs_cachekeeper_write_observation_projection(id value) {
    NSArray *keys=@[@"schemaVersion",@"scope",@"attemptBasis",@"allowedMeaning",@"diskPersistence",@"lastEpoch",@"droppedEpochs",@"truncated",@"overflow",@"epochs",@"unattributed"];
    if(![value isKindOfClass:NSDictionary.class]) return nil;
    BOOL payloadRecorded=[value[@"schemaVersion"] isEqual:@3];
    if(payloadRecorded) keys=[keys arrayByAddingObjectsFromArray:@[@"payloadBasis",@"unclassifiedMeaning"]];
    if (!axs_cachekeeper_write_keys(value,keys) || !axs_cachekeeper_write_number(value[@"schemaVersion"]) || ![@[@1,@2,@3] containsObject:value[@"schemaVersion"]] ||
        (payloadRecorded && (![value[@"payloadBasis"] isEqual:@"lengthAtHookEntry"] || ![value[@"unclassifiedMeaning"] isEqual:@"totalMinusEmptyAndNonempty"])) ||
        ![value[@"scope"] isEqual:@"boundWriterDecisions"] || ![value[@"attemptBasis"] isEqual:@"dataAndKeyNonNil"] ||
        ![value[@"allowedMeaning"] isEqual:@"originalCallForwarded"] || ![value[@"diskPersistence"] isEqual:@"notMeasured"] ||
        !axs_cachekeeper_write_number(value[@"lastEpoch"]) || !axs_cachekeeper_write_number(value[@"droppedEpochs"]) ||
        !axs_cachekeeper_write_boolean(value[@"truncated"]) || !axs_cachekeeper_write_boolean(value[@"overflow"]) ||
        ![value[@"epochs"] isKindOfClass:NSArray.class] || [value[@"epochs"] count]>AXS_CACHEKEEPER_WRITE_EPOCH_CAP ||
        !axs_cachekeeper_write_keys(value[@"unattributed"],@[@"data",@"extended"])) return nil;
    uint64_t last=[value[@"lastEpoch"] unsignedLongLongValue],dropped=[value[@"droppedEpochs"] unsignedLongLongValue];
    NSArray *rows=value[@"epochs"];
    if (dropped>last || last-dropped!=rows.count || (last && rows.count!=MIN(last,AXS_CACHEKEEPER_WRITE_EPOCH_CAP)) ||
        [value[@"truncated"] boolValue]!=(dropped>0) || ([value[@"overflow"] boolValue] && last!=AXS_CACHEKEEPER_WRITE_MAX)) return nil;
    NSMutableArray *epochs=[NSMutableArray new];uint64_t configuration=0,installation=0;NSDictionary *previous=nil;
    BOOL identityRecorded=![value[@"schemaVersion"] isEqual:@1];
    for (NSUInteger i=0;i<rows.count;i++) {
        id row=rows[i];NSArray *rowKeys=@[@"epoch",@"configuration",@"installation",@"enabled",@"mode",@"data",@"extended"];
        if (identityRecorded) rowKeys=[rowKeys arrayByAddingObject:@"identityState"];
        if (!axs_cachekeeper_write_keys(row,rowKeys) || !axs_cachekeeper_write_boolean(row[@"enabled"]) ||
            ![@[@"auto",@"clean",@"prevent"] containsObject:row[@"mode"]]) return nil;
        if (identityRecorded && ![row[@"identityState"] isEqual:([row[@"enabled"] boolValue] ? @"verified" : @"notRevalidated")]) return nil;
        for (NSString *key in @[@"epoch",@"configuration",@"installation"]) if (!axs_cachekeeper_write_number(row[key])) return nil;
        uint64_t currentConfiguration=[row[@"configuration"] unsignedLongLongValue],currentInstallation=[row[@"installation"] unsignedLongLongValue];
        if ([row[@"epoch"] unsignedLongLongValue]!=dropped+i+1 || currentConfiguration<configuration || currentInstallation<installation) return nil;
        NSDictionary *data=axs_cachekeeper_write_counts_projection(row[@"data"],payloadRecorded),*extended=axs_cachekeeper_write_counts_projection(row[@"extended"],payloadRecorded);
        if (!data || !extended || ((! [row[@"enabled"] boolValue] || [row[@"mode"] isEqual:@"clean"]) &&
            ([data[@"blocked"] unsignedLongLongValue] || [extended[@"blocked"] unsignedLongLongValue]))) return nil;
        if (i && currentConfiguration==configuration && currentInstallation==installation &&
            [row[@"enabled"] isEqual:previous[@"enabled"]] && [row[@"mode"] isEqual:previous[@"mode"]]) return nil;
        configuration=currentConfiguration;installation=currentInstallation;
        previous=row;
        NSMutableDictionary *projected=[@{@"epoch":row[@"epoch"],@"configuration":row[@"configuration"],@"installation":row[@"installation"],
            @"enabled":row[@"enabled"],@"mode":[row[@"mode"] copy],@"data":data,@"extended":extended} mutableCopy];
        if (identityRecorded) projected[@"identityState"]=[row[@"identityState"] copy];
        [epochs addObject:[projected copy]];
    }
    NSDictionary *data=axs_cachekeeper_write_counts_projection(value[@"unattributed"][@"data"],payloadRecorded),*extended=axs_cachekeeper_write_counts_projection(value[@"unattributed"][@"extended"],payloadRecorded);
    if (!data || !extended) return nil;
    NSMutableDictionary *result=[value mutableCopy];result[@"epochs"]=[epochs copy];result[@"unattributed"]=@{@"data":data,@"extended":extended};return [result copy];
}
#endif
