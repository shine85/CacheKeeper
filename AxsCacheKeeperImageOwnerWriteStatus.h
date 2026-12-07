#pragma once
#ifndef AXS_CACHEKEEPER_WRITE_EPOCH_CAP
#import "AxsCacheKeeperImageWriteObservation.h"
#endif

#if defined(__OBJC__) && AXS_CACHEKEEPER_OWNER_WRITES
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
