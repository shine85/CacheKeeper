#pragma once
#ifndef AXS_CACHEKEEPER_WRITE_EPOCH_CAP
#import "AxsCacheKeeperImageWriteObservation.h"
#endif

#if defined(__OBJC__) && AXS_CACHEKEEPER_OWNER_WRITES
static inline BOOL axs_cachekeeper_owner_attribution_valid(id attribution,id writer) {
    if (![writer isKindOfClass:NSDictionary.class] || ![writer[@"schemaVersion"] isEqual:@3] ||
        !axs_cachekeeper_write_keys(attribution,@[@"schemaVersion",@"scope",@"epochs",@"unattributed",@"unattributedOverflow"]) ||
        ![attribution[@"schemaVersion"] isEqual:@(AXS_CACHEKEEPER_OWNER_OUTCOME_SCHEMA)] ||
        ![attribution[@"scope"] isEqual:@"finalOwnerDecision"] || !axs_cachekeeper_write_boolean(attribution[@"unattributedOverflow"]))return NO;
    NSArray *rows=writer[@"epochs"],*epochs=attribution[@"epochs"];
    if(![rows isKindOfClass:NSArray.class] || ![epochs isKindOfClass:NSArray.class] || rows.count!=epochs.count)return NO;
    for(NSUInteger i=0;i<rows.count;i++){
        id row=rows[i],epoch=epochs[i];if(!axs_cachekeeper_write_keys(epoch,@[@"epoch",@"outcomes",@"overflow"]) ||
            ![epoch[@"epoch"] isEqual:row[@"epoch"]] || !axs_cachekeeper_write_boolean(epoch[@"overflow"]))return NO;
        NSDictionary *outcomes=epoch[@"outcomes"];if(![outcomes isKindOfClass:NSDictionary.class] || outcomes.count!=AxsCacheKeeperImageOwnerOutcomeCount)return NO;
        uint64_t total=0;for(unsigned j=0;j<AxsCacheKeeperImageOwnerOutcomeCount;j++){id n=outcomes[@(axs_cachekeeper_image_owner_outcome_name(j))];
            if(!axs_cachekeeper_write_number(n) || [n unsignedLongLongValue]>AXS_CACHEKEEPER_WRITE_MAX-total)return NO;total += [n unsignedLongLongValue];}
        NSDictionary *data=row[@"data"],*extended=row[@"extended"];
        uint64_t a=[data[@"nonemptyAttempts"] unsignedLongLongValue],b=[extended[@"nonemptyAttempts"] unsignedLongLongValue];
        uint64_t expected=b>AXS_CACHEKEEPER_WRITE_MAX-a ? AXS_CACHEKEEPER_WRITE_MAX : a+b;
        if(total!=expected || ([epoch[@"overflow"] boolValue] && total!=AXS_CACHEKEEPER_WRITE_MAX))return NO;
    }
    NSDictionary *unattributed=attribution[@"unattributed"];if(![unattributed isKindOfClass:NSDictionary.class] || unattributed.count!=AxsCacheKeeperImageOwnerOutcomeCount)return NO;
    uint64_t total=0;for(unsigned j=0;j<AxsCacheKeeperImageOwnerOutcomeCount;j++){id n=unattributed[@(axs_cachekeeper_image_owner_outcome_name(j))];
        if(!axs_cachekeeper_write_number(n) || [n unsignedLongLongValue]>AXS_CACHEKEEPER_WRITE_MAX-total)return NO;total += [n unsignedLongLongValue];}
    NSDictionary *u=writer[@"unattributed"];uint64_t a=[u[@"data"][@"nonemptyAttempts"] unsignedLongLongValue],b=[u[@"extended"][@"nonemptyAttempts"] unsignedLongLongValue];
    uint64_t expected=b>AXS_CACHEKEEPER_WRITE_MAX-a ? AXS_CACHEKEEPER_WRITE_MAX : a+b;
    return total==expected && (![attribution[@"unattributedOverflow"] boolValue] || total==AXS_CACHEKEEPER_WRITE_MAX);
}
// Only validated writer v3 epochs have separate bounds for all four nonempty decisions.
static inline BOOL axs_cachekeeper_owner_write_evidence_valid(id evidence,id validatedWriter) {
    if (![validatedWriter isKindOfClass:NSDictionary.class] || ![validatedWriter[@"schemaVersion"] isEqual:@3] ||
        !axs_cachekeeper_write_keys(evidence,@[@"schemaVersion",@"scope",@"epochs"]) ||
        !axs_cachekeeper_write_number(evidence[@"schemaVersion"]) || ![evidence[@"schemaVersion"] isEqual:@1] ||
        ![evidence[@"scope"] isEqual:@"singleImageCacheEngine"]) return NO;
    NSArray *epochs=evidence[@"epochs"], *writerEpochs=validatedWriter[@"epochs"];
    if (![epochs isKindOfClass:NSArray.class] || ![writerEpochs isKindOfClass:NSArray.class] || epochs.count!=writerEpochs.count) return NO;
    NSArray *counters=@[@"dataBlocked",@"dataForwarded",@"extendedBlocked",@"extendedForwarded"];
    NSArray *ownerKeys=[counters arrayByAddingObject:@"owner"];
    for (NSUInteger i=0;i<epochs.count;i++) {
        id epoch=epochs[i], writerEpoch=writerEpochs[i];
        if (!axs_cachekeeper_write_keys(epoch,@[@"epoch",@"owners",@"omitted"]) ||
            !axs_cachekeeper_write_number(epoch[@"epoch"]) || ![epoch[@"epoch"] unsignedLongLongValue] ||
            ![epoch[@"epoch"] isEqual:writerEpoch[@"epoch"]] || !axs_cachekeeper_write_boolean(epoch[@"omitted"])) return NO;
        NSArray *owners=epoch[@"owners"];
        if (![owners isKindOfClass:NSArray.class] || owners.count>AXS_CACHEKEEPER_WRITE_OWNER_CAP) return NO;
        NSDictionary *data=writerEpoch[@"data"], *extended=writerEpoch[@"extended"];
        BOOL omitted=[epoch[@"omitted"] boolValue];
        if (!omitted && ([data[@"overflow"] boolValue] || [extended[@"overflow"] boolValue])) return NO;
        uint64_t remaining[]={
            [data[@"nonemptyBlocked"] unsignedLongLongValue], [data[@"nonemptyAllowed"] unsignedLongLongValue],
            [extended[@"nonemptyBlocked"] unsignedLongLongValue], [extended[@"nonemptyAllowed"] unsignedLongLongValue]
        };
        NSMutableSet *seen=[NSMutableSet set];
        for (id entry in owners) {
            if (!axs_cachekeeper_write_keys(entry,ownerKeys)) return NO;
            NSNumber *owner=entry[@"owner"];
            if (!axs_cachekeeper_write_number(owner) || !owner.unsignedLongLongValue || [seen containsObject:owner]) return NO;
            [seen addObject:owner];
            BOOL hasDecision=NO;
            for (NSUInteger j=0;j<counters.count;j++) {
                NSNumber *count=entry[counters[j]];
                if (!axs_cachekeeper_write_number(count)) return NO;
                uint64_t amount=count.unsignedLongLongValue;
                if (amount>remaining[j]) return NO;
                remaining[j]-=amount;
                if (amount) hasDecision=YES;
            }
            if (!hasDecision) return NO;
        }
        if (!omitted) {
            for (NSUInteger j=0;j<counters.count;j++) if (remaining[j]) return NO;
        }
    }
    return YES;
}
#endif
