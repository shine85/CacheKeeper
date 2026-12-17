#import "AxsCacheKeeperStandaloneDiagnostics.h"
#import "AxsCacheKeeperCapacityService.h"
#import "AxsCacheKeeperCapacityStatus.h"
#import "AxsCacheKeeperHostEvidence.h"
#import "AxsCacheKeeperImageCacheStatus.h"
#import "AxsCacheKeeperWebKitStatus.h"
#import "AxsCacheKeeperGurdStatus.h"
#import "AxsCacheKeeperCleanupHistory.h"
#include <CommonCrypto/CommonDigest.h>
#include <TargetConditionals.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>

static const NSUInteger AxsCacheKeeperDiagnoseReportLimit=32*1024*1024;
static const NSUInteger AxsCacheKeeperDiagnoseStateLimit=256*1024;
static const NSUInteger AxsCacheKeeperDiagnoseSavedDetailLimit=64*1024;
static const NSUInteger AxsCacheKeeperDiagnoseCleanupLimit=16*1024*1024;
#ifndef AXS_CACHEKEEPER_DIAGNOSE_VERSION
#define AXS_CACHEKEEPER_DIAGNOSE_VERSION "development"
#endif
#ifndef AXS_CACHEKEEPER_DIAGNOSE_SOURCE
#define AXS_CACHEKEEPER_DIAGNOSE_SOURCE "unrecorded"
#endif
static NSArray *AxsCacheKeeperDiagnoseTargets(void) {return @[@"com.baidu.netdisk",@"com.tencent.mqq",@"com.ss.iphone.ugc.Aweme",@"com.360buy.jdmobile",@"app.swiftgram.ios"];}
static NSString *const AxsCacheKeeperMiHome=@"com.xiaomi.mihome";
static NSArray<NSDictionary *> *AxsCacheKeeperImageAcceptanceProfiles(void) {
    return @[@{@"bundle":AxsCacheKeeperMiHome,@"version":@"11.10.201",@"build":@"11.10.201.367",@"scope":@"imageSDKCloseRecovery",@"name":@"米家普通图片"},
        @{@"bundle":@"com.tencent.mqq",@"version":@"9.3.90",@"build":@"9.3.90.610",@"scope":@"qqQMusicImageAsyncCloseRecovery",@"name":@"QQ QMusic 图片",@"source":@"qqImageFingerprint",@"classMask":@1},
        @{@"bundle":@"com.baidu.netdisk",@"version":@"13.37.5",@"build":@"13.37.5.10",@"scope":@"baiduOrdinaryImageCloseRecovery",@"name":@"百度网盘普通图片",@"source":@"imageFingerprint",@"classMask":@15}];
}
static NSArray *AxsCacheKeeperDiagnoseProcessTargets(void) {
    return [AxsCacheKeeperDiagnoseTargets() arrayByAddingObject:AxsCacheKeeperMiHome];
}
static BOOL AxsCacheKeeperDiagnoseFail(NSError **error,int code) {if(error)*error=[NSError errorWithDomain:NSPOSIXErrorDomain code:code ?: EIO userInfo:nil];return NO;}
static id AxsCacheKeeperDiagnoseJSON(id value,NSUInteger depth) {
    if(depth>32)return NSNull.null;
    if([value isKindOfClass:NSDate.class])return @([value timeIntervalSince1970]);
    if([value isKindOfClass:NSString.class] || value==NSNull.null)return value;
    if([value isKindOfClass:NSNumber.class])return isfinite([value doubleValue]) ? value : NSNull.null;
    if([value isKindOfClass:NSArray.class]){NSMutableArray *out=[NSMutableArray new];for(id item in value)[out addObject:AxsCacheKeeperDiagnoseJSON(item,depth+1)];return out;}
    if([value isKindOfClass:NSDictionary.class]){NSMutableDictionary *out=[NSMutableDictionary new];for(id key in value)if([key isKindOfClass:NSString.class])out[key]=AxsCacheKeeperDiagnoseJSON(value[key],depth+1);return out;}
    return NSNull.null;
}
static NSDictionary *AxsCacheKeeperDiagnoseRead(NSString *folder,NSString *name,NSUInteger limit) {
    NSError *error=nil;NSDictionary *details=nil;
    id value=axs_cachekeeper_capacity_read_plist_details(folder,name,limit,&error,&details);
    NSMutableDictionary *result=[details mutableCopy];
    if(!value){result[@"state"]=error.code==ENOENT ? @"missing" : [details[@"reason"] isEqual:@"invalidPlist"] ? @"invalid" : @"readError";result[@"errorCode"]=@(error.code);}
    else if(![value isKindOfClass:NSDictionary.class]){result[@"state"]=@"invalid";result[@"reason"]=@"dictionaryRequired";}
    else {result[@"state"]=@"available";result[@"data"]=value;}
    return result;
}
static NSDictionary *AxsCacheKeeperDiagnoseConfiguration(id value) {
    if([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID())return @{@"enabled":value};
    if(![value isKindOfClass:NSDictionary.class])return @{@"state":value ? @"invalid" : @"missing"};
    NSMutableDictionary *out=[NSMutableDictionary new];
    for(NSString *key in @[@"enabled",@"urlCache",@"webKitDiskCache",@"autoDiscover"]){id item=value[key];if(item && axs_cachekeeper_input_boolean(item))out[key]=item;else if(item)out[@"invalidFields"]=@YES;}
    if([@[@"auto",@"prevent",@"clean"] containsObject:value[@"mode"]])out[@"mode"]=value[@"mode"];else if(value[@"mode"])out[@"invalidFields"]=@YES;
    return out;
}
static NSDictionary *AxsCacheKeeperDiagnoseCleanup(id value) {
    if(![value isKindOfClass:NSDictionary.class])return nil;
    NSMutableDictionary *out=[NSMutableDictionary new];
    for(NSString *key in @[@"removed",@"bytes",@"confirmedRemoved",@"confirmedBytes",@"failed",@"lastRemoved",@"lastBytes"]){
        if(value[key] && !axs_cachekeeper_release_uint(value[key],NULL))return nil;if(value[key])out[key]=value[key];
    }
    if([value[@"updated"] isKindOfClass:NSDate.class])out[@"updated"]=value[@"updated"];
    if([@[@"waiting",@"cleaning",@"complete",@"error"] containsObject:value[@"phase"]])out[@"phase"]=value[@"phase"];
    NSDictionary *history=axs_cachekeeper_cleanup_history_projection(value,YES);
    if(!history)return nil;[out addEntriesFromDictionary:history];
    // Paths and arbitrary messages never enter this report; history retains its own time/context.
    return out;
}
// Owner numbers are meaningful only inside this receipt. Retain the matching
// writer policies even when the general writer summary keeps just the last epoch.
static void AxsCacheKeeperDiagnoseCopyImageEvidence(NSDictionary *data,NSMutableDictionary *summary) {
    // 汇总可以丢弃动作明细，但已经提交的 SDK 失败仍须和成功次数一起保留。
    if (data[@"apiFailed"]) {
        for (NSString *key in @[@"submitted",@"apiCompleted",@"apiFailed"])
            if (data[key]) summary[key]=data[key];
    }
    if (!data[@"ownerWriteEvidence"]) return;
    NSArray *policies=data[@"ownerEpochPolicies"];
    if (!policies) {
        NSArray *epochs=data[@"writeObservation"][@"epochs"];
        if (!epochs) return;
        NSMutableArray *rows=[NSMutableArray arrayWithCapacity:epochs.count];
        for (NSDictionary *epoch in epochs) {
            [rows addObject:[epoch dictionaryWithValuesForKeys:@[@"epoch",@"enabled",@"mode",@"configuration",@"installation",@"identityState"]]];
        }
        policies=rows;
    }
    summary[@"ownerWriteEvidence"]=data[@"ownerWriteEvidence"];
    if (data[@"ownerAttribution"]) summary[@"ownerAttribution"]=data[@"ownerAttribution"];
    summary[@"ownerEpochPolicies"]=policies;
}
static void AxsCacheKeeperDiagnoseCopyRecentGurdOperations(NSDictionary *data,NSMutableDictionary *summary) {
    NSArray *operations=data[@"operations"];
    if(![data[@"family"] isEqual:@"gurd"] || ![operations isKindOfClass:NSArray.class])return;
    summary[@"family"]=@"gurd";
    if(data[@"contract"])summary[@"contract"]=data[@"contract"];
    NSUInteger retained=MIN(operations.count, (NSUInteger)2);
    NSUInteger first=operations.count-retained;
    NSMutableArray *recent=[NSMutableArray arrayWithCapacity:retained];
    for(NSUInteger index=first;index<operations.count;index++){
        NSDictionary *operation=operations[index];
        NSMutableDictionary *row=[operation mutableCopy];
        NSDictionary *proof=operation[@"scopeProof"];
        if(proof){
            NSMutableDictionary *scope=[NSMutableDictionary new];
            for(NSString *key in @[@"state",@"source",@"candidateCount",@"hostBundle",@"hostVersion",@"hostBuild",@"hostIdentity"])
                if(proof[key])scope[key]=proof[key];
            if([@[@"productionPredicateV1",@"testFixture",@"unavailable"] containsObject:proof[@"candidateSource"] ?: @""])
                scope[@"candidateSource"]=proof[@"candidateSource"];
            row[@"scopeProof"]=scope;
        }
        [recent addObject:row];
    }
    summary[@"operations"]=[recent copy];
    NSUInteger omitted=[data[@"earlierOperationsOmitted"] unsignedIntegerValue]+first;
    if(omitted)summary[@"earlierOperationsOmitted"]=@(omitted);
}
static NSDictionary *AxsCacheKeeperDiagnoseSummary(NSDictionary *projection) {
    NSMutableDictionary *out=[NSMutableDictionary new];
    for(NSString *key in @[@"schemaVersion",@"state",@"reason",@"updated",@"runtimeInfo",@"discoveryCheck",@"prevent",@"applied",@"policyObservation",@"effectVerification",@"source",@"transportTrust",@"configurationReadState",@"existingContainerGatePassed",@"sharedAccessGranted",@"sdk",@"installationCheck",@"authorizationCode",@"observed",@"eligible",@"restricted",@"pending",@"submitted",@"apiCompleted",@"completed",@"queued",@"skipped",@"bytesState",@"removed",@"bytes",@"confirmedRemoved",@"confirmedBytes",@"lastRemoved",@"lastBytes",@"failed",@"phase",@"cleanupContext",@"lastEffectiveCleanup"])
        if(projection[key])out[key]=projection[key];
    AxsCacheKeeperDiagnoseCopyImageEvidence(projection,out);
    AxsCacheKeeperDiagnoseCopyRecentGurdOperations(projection,out);
    NSDictionary *writer=projection[@"writeObservation"];
    if(writer){NSMutableDictionary *sample=[writer mutableCopy];NSArray *epochs=writer[@"epochs"];
        if(epochs.count>1){sample[@"epochs"]=@[epochs.lastObject];sample[@"earlierEpochsOmitted"]=@(epochs.count-1);}
        sample[@"sourceSchemaVersion"]=sample[@"schemaVersion"];[sample removeObjectForKey:@"schemaVersion"];
        out[@"writerSummary"]=sample;}
    NSDictionary *history=projection[@"operationHistory"];NSDictionary *process=[history[@"processes"] lastObject];
    if(process){NSArray *actions=process[@"actions"] ?: @[],*events=process[@"events"] ?: @[];
        out[@"operationSummary"]=@{@"firstObserved":process[@"firstObserved"] ?: @0,@"processAlias":process[@"processAlias"] ?: @0,
            @"historyTruncated":history[@"historyTruncated"] ?: @NO,@"actionCount":@(actions.count),
            @"recentActions":actions.count>4 ? [actions subarrayWithRange:NSMakeRange(actions.count-4,4)] : actions,
            @"recentEvents":events.count>4 ? [events subarrayWithRange:NSMakeRange(events.count-4,4)] : events};}
    NSDictionary *cleanup=projection[@"cleanupHistory"];NSArray *rounds=cleanup[@"rounds"];
    if(cleanup){NSMutableDictionary *summary=[cleanup mutableCopy];if(rounds.count>2){summary[@"rounds"]=[rounds subarrayWithRange:NSMakeRange(rounds.count-2,2)];summary[@"earlierRoundsOmitted"]=@(rounds.count-2);}
        summary[@"sourceSchemaVersion"]=summary[@"schemaVersion"] ?: @0;[summary removeObjectForKey:@"schemaVersion"];out[@"cleanupSummary"]=summary;}
    out[@"detailScope"]=@"technicalSummary";return out;
}
NSDictionary *axs_cachekeeper_diagnose_saved(NSString *folder,NSArray<NSString *> *requested) {
    NSDictionary *configuration=AxsCacheKeeperDiagnoseRead(folder,@"appEnabled.plist",1024*1024);
    NSMutableOrderedSet *bundles=[NSMutableOrderedSet new];
    if(!requested)[bundles addObjectsFromArray:AxsCacheKeeperDiagnoseTargets()];
    for(id bundle in requested)if(axs_cachekeeper_bundle_id(bundle))[bundles addObject:bundle];
    for(id bundle in [[configuration[@"data"] allKeys] sortedArrayUsingSelector:@selector(compare:)])if(axs_cachekeeper_bundle_id(bundle))[bundles addObject:bundle];
    NSMutableArray *apps=[NSMutableArray new];uint64_t readBytes=[configuration[@"readBytes"] unsignedLongLongValue];NSUInteger attempted=0;
    BOOL failed=![@[@"available",@"missing"] containsObject:configuration[@"state"]];
    for(NSString *bundle in bundles){@autoreleasepool{
        NSDictionary *state=AxsCacheKeeperDiagnoseConfiguration(configuration[@"data"][bundle]);
        failed |= [state[@"state"] isEqual:@"invalid"] || [state[@"invalidFields"] boolValue];
        NSMutableDictionary *app=[@{@"bundle":bundle,@"configuration":state} mutableCopy];
        for(NSArray *pair in @[@[@"network",@"network"],@[@"host",@"host"],@[@"image",@"imagecache"],@[@"webkit",@"webkit"],@[@"gurd",@"gurd"],@[@"cleanup",@"auto"]]){
            NSUInteger limit=[pair[0] isEqual:@"cleanup"] ? AxsCacheKeeperDiagnoseCleanupLimit : AxsCacheKeeperDiagnoseStateLimit;
            NSDictionary *read=AxsCacheKeeperDiagnoseRead([folder stringByAppendingPathComponent:@"Status"],[NSString stringWithFormat:@"%@.%@.plist",bundle,pair[1]],limit);
            attempted++;readBytes+=[read[@"readBytes"] unsignedLongLongValue];
            if(![read[@"state"] isEqual:@"available"]){app[pair[0]]=read;failed |= ![read[@"state"] isEqual:@"missing"];continue;}
            id raw=read[@"data"];NSDictionary *projection=nil;
            if([pair[0] isEqual:@"network"])projection=axs_cachekeeper_network_projection(raw);
            else if([pair[0] isEqual:@"host"])projection=axs_cachekeeper_host_projection(raw);
            else if([pair[0] isEqual:@"image"])projection=axs_cachekeeper_image_cache_projection(raw);
            else if([pair[0] isEqual:@"webkit"])projection=axs_cachekeeper_webkit_projection(raw);
            else if([pair[0] isEqual:@"gurd"])projection=axs_cachekeeper_gurd_receipt_projection(raw);
            else projection=AxsCacheKeeperDiagnoseCleanup(raw);
            failed |= projection==nil;
            if(!projection){app[pair[0]]=@{@"state":@"invalid",@"reason":@"recordSchema",@"readBytes":read[@"readBytes"],@"fileBytes":read[@"fileBytes"]};continue;}
            NSDictionary *data=AxsCacheKeeperDiagnoseJSON(projection,0);
            BOOL focus=[AxsCacheKeeperDiagnoseTargets() containsObject:bundle];
            NSData *encoded=focus ? [NSJSONSerialization dataWithJSONObject:data options:0 error:nil] : nil;
            BOOL compact=!focus || !encoded || encoded.length>AxsCacheKeeperDiagnoseSavedDetailLimit;
            if(compact)data=AxsCacheKeeperDiagnoseJSON(AxsCacheKeeperDiagnoseSummary(projection),0);
            app[pair[0]]=@{@"state":@"available",@"data":data,@"detailScope":compact ? @"technicalSummary" : @"fullValidatedRecord",@"readBytes":read[@"readBytes"],@"fileBytes":read[@"fileBytes"]};
        }
        [apps addObject:app];
    }}
    NSData *encoded=[NSJSONSerialization dataWithJSONObject:apps options:0 error:nil];
    BOOL detailLimited=!encoded || encoded.length>4*1024*1024;
    if(detailLimited){
        for(NSMutableDictionary *app in apps)for(NSString *key in @[@"network",@"host",@"image",@"webkit",@"gurd",@"cleanup"]){
            NSDictionary *envelope=app[key],*data=envelope[@"data"];if(!data)continue;
            NSMutableDictionary *minimal=[NSMutableDictionary new];
            AxsCacheKeeperDiagnoseCopyImageEvidence(data,minimal);
            if([key isEqual:@"gurd"])AxsCacheKeeperDiagnoseCopyRecentGurdOperations(data,minimal);
            for(NSString *field in @[@"state",@"reason",@"updated",@"runtimeInfo",@"submitted",@"apiCompleted",@"completed",@"failed",@"bytesState",@"prevent",@"applied",@"removed",@"bytes",@"confirmedBytes",@"lastBytes"])
                if(data[field])minimal[field]=data[field];
            NSDictionary *writer=data[@"writerSummary"] ?: data[@"writeObservation"];
            NSDictionary *epoch=[writer[@"epochs"] lastObject];
            if(epoch)minimal[@"latestWriterEpoch"]=epoch;
            NSDictionary *history=data[@"cleanupSummary"] ?: data[@"cleanupHistory"];
            NSDictionary *round=[history[@"rounds"] lastObject];if(round){NSMutableDictionary *last=[NSMutableDictionary new];
                for(NSString *field in @[@"finishedAt",@"removed",@"bytes",@"failed",@"endReason",@"coverageComplete",@"context"])if(round[field])last[field]=round[field];minimal[@"latestCleanupRound"]=last;}
            NSMutableDictionary *compact=[envelope mutableCopy];compact[@"data"]=minimal;compact[@"detailScope"]=@"budgetSummary";compact[@"omittedHistoryDetail"]=@YES;app[key]=compact;
        }
    }
    return @{@"state":failed || detailLimited ? @"partial" : @"complete",@"detailBudgetApplied":@(detailLimited),@"observation":@"savedRecords",@"capturedAt":@(NSDate.date.timeIntervalSince1970),@"configurationSource":configuration[@"state"],@"nonAtomic":@YES,@"apps":apps,@"omittedApps":@0,@"requestedApps":@(bundles.count),@"attemptedComponents":@(attempted),@"actualReadBytes":@(readBytes),@"recordsAreNotLiveVerification":@YES};
}

static const NSUInteger AxsCacheKeeperTimelineSamples=2048,AxsCacheKeeperTimelineBytes=8*1024*1024;
static const uint64_t AxsCacheKeeperTimelineReadBytes=256*1024*1024,AxsCacheKeeperTimelineTickBytes=20*1024*1024;
static NSArray *AxsCacheKeeperTimelineSignature(NSString *folder,NSString *name) {
    int directory=axs_cachekeeper_open_directory(folder);if(directory<0)return @[@"directoryError",@(errno)];
    struct stat value;int result=fstatat(directory,name.fileSystemRepresentation,&value,AT_SYMLINK_NOFOLLOW),code=errno;
    if(close(directory) && !result)return @[@"closeError",@(errno)];
    if(result)return @[@"statError",@(code)];
    return @[@"statHint",@(value.st_dev),@(value.st_ino),@(value.st_mode),@(value.st_size),
        @(value.st_mtimespec.tv_sec),@(value.st_mtimespec.tv_nsec),@(value.st_ctimespec.tv_sec),@(value.st_ctimespec.tv_nsec)];
}
@interface AxsCacheKeeperStandaloneTimeline ()
@property(nonatomic,copy) NSString *folder;
@property(nonatomic,strong) NSMutableArray *sources,*samples;
@property(nonatomic,strong) NSMutableDictionary *configurationSource,*desired,*configurationEvents,*bundleSources;
@property(nonatomic,strong) NSMutableSet *bundles;
@property(nonatomic) NSUInteger cursor,droppedSamples,readFailures,deferredReads,storedBytes,omittedBundles;
@property(nonatomic) uint64_t readBytes,tickReadBytes;
@property(nonatomic) NSTimeInterval started,lastSample,maximumGap;
@property(nonatomic) BOOL sampled,partial,readBudgetExceeded;
- (void)sampleAtUptime:(NSTimeInterval)uptime force:(BOOL)force;
- (NSDictionary *)imageReadinessSnapshotAtUptime:(NSTimeInterval)uptime;
@end
@implementation AxsCacheKeeperStandaloneTimeline
- (instancetype)initWithFolder:(NSString *)folder bundles:(NSArray<NSString *> *)bundles uptime:(NSTimeInterval)uptime {
    if((self=[super init])){_folder=[folder copy];_started=uptime;_lastSample=uptime;_sources=[NSMutableArray new];_samples=[NSMutableArray new];_bundles=[NSMutableSet new];_desired=[NSMutableDictionary new];
        _configurationEvents=[NSMutableDictionary new];_bundleSources=[NSMutableDictionary new];_configurationSource=[@{@"component":@"configuration",@"folder":folder,@"name":@"appEnabled.plist",@"limit":@(1024*1024)} mutableCopy];
        for(NSString *bundle in bundles)[self addBundle:bundle];}
    return self;
}
- (void)addBundle:(NSString *)bundle {
    if(!axs_cachekeeper_bundle_id(bundle) || [self.bundles containsObject:bundle])return;
    if(self.bundles.count>=2048){self.partial=YES;self.omittedBundles++;return;}[self.bundles addObject:bundle];
    NSMutableArray *sources=[NSMutableArray new];self.bundleSources[bundle]=sources;
    for(NSArray *pair in @[@[@"image",@"imagecache"],@[@"network",@"network"],@[@"host",@"host"]]){
        NSMutableDictionary *source=[@{@"bundle":bundle,@"component":pair[0],@"folder":[self.folder stringByAppendingPathComponent:@"Status"],
            @"name":[NSString stringWithFormat:@"%@.%@.plist",bundle,pair[1]],@"limit":@(AxsCacheKeeperDiagnoseStateLimit)} mutableCopy];
        [sources addObject:source];[self.sources addObject:source];}
}
- (void)append:(NSDictionary *)value source:(NSMutableDictionary *)source uptime:(NSTimeInterval)uptime {
    NSData *canonical=[NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:nil];
    if(!canonical){self.partial=YES;self.droppedSamples++;return;}
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];CC_SHA256(canonical.bytes,(CC_LONG)canonical.length,bytes);
    NSData *digest=[NSData dataWithBytes:bytes length:sizeof(bytes)],*previous=source[@"lastDigest"];
    if([previous isEqual:digest])return;
    source[@"lastDigest"]=digest;
    if(!previous && [value[@"state"] isEqual:@"missing"])return;
    NSMutableDictionary *row=[value mutableCopy];row[@"component"]=source[@"component"];if(source[@"bundle"])row[@"bundle"]=source[@"bundle"];
    row[@"elapsed"]=@(MAX(0,uptime-self.started));row[@"observedAt"]=@(NSDate.date.timeIntervalSince1970);
    row[@"observation"]=previous ? @"publishedChangeObserved" : @"initialSavedObservation";
    id updated=value[@"data"][@"updated"];if(updated)row[@"sourceUpdated"]=updated;
    if([source[@"component"] isEqual:@"image"]){
        row[@"processAliasesScope"]=@"thisSampleOnly";
        NSDictionary *oldRuntime=source[@"runtimeInfo"],*runtime=value[@"data"][@"runtimeInfo"];
        row[@"producerBoundary"]=!oldRuntime || !runtime ? @"unknown" : [oldRuntime isEqual:runtime] ? @"sameSavedProducer" : @"changedOrRestarted";
        if(runtime)source[@"runtimeInfo"]=runtime;else [source removeObjectForKey:@"runtimeInfo"];
    }
    NSData *encoded=[NSJSONSerialization dataWithJSONObject:row options:0 error:nil];
    if(!encoded || encoded.length>128*1024 || self.samples.count>=AxsCacheKeeperTimelineSamples || encoded.length>AxsCacheKeeperTimelineBytes-self.storedBytes){self.droppedSamples++;self.partial=YES;return;}
    self.storedBytes+=encoded.length;[self.samples addObject:[row copy]];
}
- (NSDictionary *)readSource:(NSMutableDictionary *)source uptime:(NSTimeInterval)uptime {
    if(source[@"lastChecked"]){NSTimeInterval gap=uptime-[source[@"lastChecked"] doubleValue];source[@"maximumCheckGapSeconds"]=@(MAX(gap,[source[@"maximumCheckGapSeconds"] doubleValue]));}
    source[@"lastChecked"]=@(uptime);NSArray *signature=AxsCacheKeeperTimelineSignature(source[@"folder"],source[@"name"]);
    NSTimeInterval force=MAX(30.0,[source[@"fileBytes"] doubleValue]*30.0/(256*1024));source[@"forcedReadIntervalSeconds"]=@(force);
    if([signature isEqual:source[@"signature"]] && source[@"lastRead"] && uptime-[source[@"lastRead"] doubleValue]<force){
        source[@"currentCheck"]=@YES;
        return nil;
    }
    source[@"currentCheck"]=@NO;
    NSUInteger limit=[source[@"limit"] unsignedIntegerValue];uint64_t remaining=AxsCacheKeeperTimelineReadBytes-self.readBytes;
    if(remaining<limit){self.partial=YES;self.readBudgetExceeded=YES;self.deferredReads++;return nil;}
    if(self.tickReadBytes+limit>AxsCacheKeeperTimelineTickBytes){self.deferredReads++;return nil;}
    NSDictionary *read=AxsCacheKeeperDiagnoseRead(source[@"folder"],source[@"name"],limit);
    uint64_t consumed=[read[@"readBytes"] unsignedLongLongValue];self.readBytes+=MIN(consumed,remaining);self.tickReadBytes+=consumed;
    source[@"signature"]=signature;source[@"lastRead"]=@(uptime);source[@"fileBytes"]=read[@"fileBytes"] ?: @0;source[@"state"]=read[@"state"] ?: @"invalid";
    source[@"currentCheck"]=@YES;
    if(![@[@"available",@"missing"] containsObject:source[@"state"]]){self.readFailures++;self.partial=YES;}
    return read;
}
- (void)sampleConfiguration:(NSTimeInterval)uptime {
    NSDictionary *read=[self readSource:self.configurationSource uptime:uptime];if(!read)return;
    if(![read[@"state"] isEqual:@"available"]){[self append:@{@"state":read[@"state"],@"reason":read[@"reason"] ?: @"unknown",@"errorCode":read[@"errorCode"] ?: @0} source:self.configurationSource uptime:uptime];return;}
    NSDictionary *input=read[@"data"];
    for(id bundle in input)if(axs_cachekeeper_bundle_id(bundle))[self addBundle:bundle];
    NSMutableSet *known=[self.bundles mutableCopy];
    for(NSString *bundle in [known.allObjects sortedArrayUsingSelector:@selector(compare:)]){
        NSDictionary *policy=AxsCacheKeeperDiagnoseConfiguration(input[bundle]);if([self.desired[bundle] isEqual:policy])continue;
        self.desired[bundle]=policy;
        NSMutableDictionary *event=self.configurationEvents[bundle];
        if(!event){event=[@{@"component":@"configuration",@"bundle":bundle} mutableCopy];self.configurationEvents[bundle]=event;}
        [self append:@{@"state":@"available",@"desiredPolicy":policy,@"adoption":@"notInferred"} source:event uptime:uptime];
        for(NSMutableDictionary *source in self.bundleSources[bundle])source[@"priority"]=@YES;
        if([policy[@"invalidFields"] boolValue] || [policy[@"state"] isEqual:@"invalid"]){self.partial=YES;self.readFailures++;}
    }
}
- (void)sampleSource:(NSMutableDictionary *)source uptime:(NSTimeInterval)uptime {
    NSDictionary *read=[self readSource:source uptime:uptime];if(!read)return;
    NSMutableDictionary *value=[@{@"state":read[@"state"],@"reason":read[@"reason"] ?: @"none"} mutableCopy];
    if(read[@"errorCode"])value[@"errorCode"]=read[@"errorCode"];
    if([read[@"state"] isEqual:@"available"]){
        NSDictionary *projection=nil;NSString *component=source[@"component"];
        if([component isEqual:@"image"])projection=axs_cachekeeper_image_cache_projection(read[@"data"]);
        else if([component isEqual:@"network"])projection=axs_cachekeeper_network_projection(read[@"data"]);
        else projection=axs_cachekeeper_host_projection(read[@"data"]);
        if(!projection){value[@"state"]=@"invalid";value[@"reason"]=@"recordSchema";self.partial=YES;self.readFailures++;}
        else {
            NSMutableDictionary *compact=[([component isEqual:@"host"] ? projection : AxsCacheKeeperDiagnoseSummary(projection)) mutableCopy];
            if(projection[@"writeObservation"]){[compact removeObjectForKey:@"writerSummary"];compact[@"writeObservation"]=projection[@"writeObservation"];}
            if(projection[@"operationHistory"]){[compact removeObjectForKey:@"operationSummary"];compact[@"operationHistory"]=projection[@"operationHistory"];}
            value[@"data"]=AxsCacheKeeperDiagnoseJSON(compact,0);
        }
    }
    source[@"state"]=value[@"state"];
    if (![source[@"component"] isEqual:@"network"])
        for (NSDictionary *profile in AxsCacheKeeperImageAcceptanceProfiles())
            if ([source[@"bundle"] isEqual:profile[@"bundle"]]) source[@"readinessEnvelope"]=[value copy];
    [self append:value source:source uptime:uptime];
}
- (NSDictionary *)imageReadinessSnapshotAtUptime:(NSTimeInterval)uptime {
    @synchronized(self) {
        BOOL (^recent)(NSDictionary *)=^BOOL(NSDictionary *source) {
            return [source[@"currentCheck"] boolValue] && source[@"lastChecked"] && uptime-[source[@"lastChecked"] doubleValue]<=3;
        };
        NSString *configuration=recent(self.configurationSource) ? self.configurationSource[@"state"] : @"unavailable";
        NSMutableArray *apps=[NSMutableArray new];
        for (NSDictionary *profile in AxsCacheKeeperImageAcceptanceProfiles()) {
            NSString *bundle=profile[@"bundle"];
            NSMutableDictionary *row=[@{@"bundle":bundle,@"configuration":self.desired[bundle] ?: @{@"state":@"missing"}} mutableCopy];
            for (NSDictionary *source in self.bundleSources[bundle]) {
                if ([source[@"component"] isEqual:@"network"]) continue;
                row[source[@"component"]]=recent(source) && source[@"readinessEnvelope"] ? source[@"readinessEnvelope"] : @{@"state":@"readError"};
            }
            [apps addObject:row];
        }
        return @{@"configurationSource":configuration ?: @"unavailable", @"apps":apps, @"capturedAt":@(NSDate.date.timeIntervalSince1970)};
    }
}
- (void)sampleAtUptime:(NSTimeInterval)uptime {
    [self sampleAtUptime:uptime force:NO];
}
- (void)sampleAtUptime:(NSTimeInterval)uptime force:(BOOL)force {
    @synchronized(self) {
    if(!isfinite(uptime) || uptime<self.started || (self.sampled && uptime<self.lastSample)){self.partial=YES;return;}
    if(!force && self.sampled && uptime-self.lastSample<1)return;
    if(self.sampled)self.maximumGap=MAX(self.maximumGap,uptime-self.lastSample);
    self.sampled=YES;self.lastSample=uptime;self.tickReadBytes=0;[self sampleConfiguration:uptime];
    NSMutableSet *visited=[NSMutableSet new];NSUInteger count=0;
    for(NSString *bundle in AxsCacheKeeperDiagnoseProcessTargets())for(NSMutableDictionary *source in self.bundleSources[bundle]){
        [source removeObjectForKey:@"priority"];[self sampleSource:source uptime:uptime];[visited addObject:source[@"name"]];count++;}
    NSUInteger priorityCount=0;
    for(NSMutableDictionary *source in self.sources)if([source[@"priority"] boolValue] && priorityCount<4 && ![visited containsObject:source[@"name"]]){[source removeObjectForKey:@"priority"];[self sampleSource:source uptime:uptime];[visited addObject:source[@"name"]];count++;priorityCount++;}
    NSUInteger inspected=0;
    while(count<32 && inspected<self.sources.count){NSMutableDictionary *source=self.sources[self.cursor%self.sources.count];self.cursor=(self.cursor+1)%self.sources.count;inspected++;
        if([visited containsObject:source[@"name"]])continue;[self sampleSource:source uptime:uptime];count++;}
    }
}
- (NSDictionary *)snapshot {
    @synchronized(self) {
    NSMutableArray *coverage=[NSMutableArray new];NSUInteger unchecked=0;
    for(NSDictionary *source in self.sources){NSMutableDictionary *row=[@{@"bundle":source[@"bundle"],@"component":source[@"component"],@"state":source[@"state"] ?: @"notChecked",
        @"maximumCheckGapSeconds":source[@"maximumCheckGapSeconds"] ?: @0,@"forcedReadIntervalSeconds":source[@"forcedReadIntervalSeconds"] ?: @30} mutableCopy];
        if(source[@"lastChecked"])row[@"lastCheckedElapsed"]=@([source[@"lastChecked"] doubleValue]-self.started);
        if(source[@"lastRead"])row[@"lastReadElapsed"]=@([source[@"lastRead"] doubleValue]-self.started);else unchecked++;
        [coverage addObject:row];}
    return @{@"schemaVersion":@1,@"state":self.partial || unchecked ? @"partial" : @"complete",@"scope":@"sampledDesiredConfigurationAndPublishedReceipts",
        @"effectVerification":@"notPerformed",@"diskPersistence":@"notMeasured",@"nonAtomic":@YES,@"completeTransitionHistory":@NO,
        @"elapsedSeconds":@(MAX(0,self.lastSample-self.started)),
        @"maximumSampleGapSeconds":@(self.maximumGap),@"readBytes":@(self.readBytes),@"readBudgetBytes":@(AxsCacheKeeperTimelineReadBytes),
        @"readBudgetExceeded":@(self.readBudgetExceeded),@"readFailures":@(self.readFailures),@"deferredReads":@(self.deferredReads),@"omittedBundles":@(self.omittedBundles),
        @"droppedSamples":@(self.droppedSamples),@"sampleLimit":@(AxsCacheKeeperTimelineSamples),@"sampleBytes":@(self.storedBytes),
        @"sampleByteLimit":@(AxsCacheKeeperTimelineBytes),@"uncheckedSources":@(unchecked),@"sources":coverage,@"samples":[self.samples copy],
        @"limitations":@[@"Changes between checks, before registry completion, after termination, or never published by the host may be absent.",
            @"Stat is only a scheduling hint, not content identity. Large receipts have a proportional forced reread interval.",
            @"Configuration is desired policy; receipt epochs are host observations. No cross-epoch or cross-process deltas are inferred."]};
    }
}
@end
static NSString *AxsCacheKeeperDiagnoseDigest(NSString *text) {
    NSData *bytes=[text dataUsingEncoding:NSUTF8StringEncoding];unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(bytes.bytes,(CC_LONG)bytes.length,digest);
    NSMutableString *out=[NSMutableString new];for(NSUInteger i=0;i<sizeof(digest);i++)[out appendFormat:@"%02x",digest[i]];return out;
}
static NSString *AxsCacheKeeperDiagnoseFaultSubject(NSString *name) {
    NSString *lower=name.lowercaseString;
    for(NSArray *pair in @[@[@"baidunetdisk",@"baidu"],@[@"netdisk",@"baidu"],@[@"aweme",@"douyin"],@[@"qq-",@"qq"],@[@"jd4iphone",@"jd"],@[@"swiftgram",@"swiftgram"],@[@"springboard",@"springboard"]])if([lower hasPrefix:pair[0]])return pair[1];
    if([lower hasPrefix:@"jetsamevent"])return @"unattributedSystemEvent";
    return nil;
}
NSDictionary *axs_cachekeeper_diagnose_fault_metadata(NSArray<NSString *> *folders) {
    NSMutableArray *records=[NSMutableArray new],*sources=[NSMutableArray new];NSUInteger inspected=0;BOOL truncated=NO;
    NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+2;
    for(NSUInteger index=0;index<folders.count;index++){
        NSString *folder=folders[index];int fd=axs_cachekeeper_open_directory(folder);
        if(fd<0){[sources addObject:@{@"source":@(index+1),@"state":errno==ENOENT ? @"missing" : @"readError",@"errorCode":@(errno)}];continue;}
        DIR *directory=fdopendir(fd);if(!directory){int code=errno;close(fd);[sources addObject:@{@"source":@(index+1),@"state":@"readError",@"errorCode":@(code)}];continue;}
        int code=0;
        while(YES){
            if(inspected>=1024 || records.count>=128 || NSProcessInfo.processInfo.systemUptime>=deadline){truncated=YES;break;}
            errno=0;struct dirent *entry=readdir(directory);if(!entry){if(errno && !code)code=errno;break;}
            if(!strcmp(entry->d_name,".") || !strcmp(entry->d_name,".."))continue;inspected++;
            NSString *name=[NSFileManager.defaultManager stringWithFileSystemRepresentation:entry->d_name length:strlen(entry->d_name)];
            NSString *kind=name.pathExtension.lowercaseString,*subject=AxsCacheKeeperDiagnoseFaultSubject(name);
            if(!subject || ![@[@"ips",@"crash",@"spin",@"hang"] containsObject:kind])continue;
            struct stat info;if(fstatat(fd,entry->d_name,&info,AT_SYMLINK_NOFOLLOW)){if(!code)code=errno;continue;}
            if(!S_ISREG(info.st_mode) || info.st_size<0)continue;
            NSString *identifier=AxsCacheKeeperDiagnoseDigest([NSString stringWithFormat:@"%lu:%@",(unsigned long)index,name]);
            [records addObject:@{@"id":identifier,@"subjectHint":subject,@"association":@"filenameOnlyUnverified",@"kind":kind,@"bytes":@((uint64_t)info.st_size),@"modifiedAt":@(info.st_mtimespec.tv_sec),@"source":@(index+1)}];
        }
        if(closedir(directory) && !code)code=errno;
        [sources addObject:@{@"source":@(index+1),@"state":code ? @"readError" : truncated ? @"partial" : @"complete",@"errorCode":@(code)}];
        if(truncated)break;
    }
    BOOL available=NO,failed=NO;for(NSDictionary *source in sources){
        available |= [source[@"state"] isEqual:@"complete"] || [source[@"state"] isEqual:@"partial"];
        failed |= [source[@"state"] isEqual:@"readError"];
    }
    return @{@"state":truncated || (available && failed) ? @"partial" : available ? @"available" : @"unavailable",@"sources":sources,@"records":records,@"entriesExamined":@(inspected),@"contentRead":@NO,@"systemSamplingTriggered":@NO};
}
NSDictionary *axs_cachekeeper_diagnose_match_processes(NSArray<NSDictionary *> *kernelNames,NSArray<NSDictionary *> *targets,NSUInteger nameBytes) {
    NSMutableArray *records=[NSMutableArray new],*coverage=[NSMutableArray new];NSMutableDictionary *matched=[NSMutableDictionary new];NSUInteger omitted=0;
    NSMutableArray *expected=[targets mutableCopy] ?: [NSMutableArray new];
    [expected addObject:@{@"bundle":@"com.apple.springboard",@"executable":@"SpringBoard",@"source":@"systemKnownName"}];
    for(NSDictionary *process in kernelNames){
        NSString *command=process[@"command"];if(![command isKindOfClass:NSString.class])continue;
        NSData *observed=[command dataUsingEncoding:NSUTF8StringEncoding];NSMutableArray *candidates=[NSMutableArray new];BOOL shortened=NO;
        for(NSDictionary *target in expected){
            NSString *name=target[@"executable"],*bundle=target[@"bundle"];if(![name isKindOfClass:NSString.class] || !axs_cachekeeper_bundle_id(bundle))continue;
            NSData *bytes=[name dataUsingEncoding:NSUTF8StringEncoding];if(!bytes.length)continue;
            NSUInteger length=MIN(bytes.length,nameBytes);NSData *prefix=[bytes subdataWithRange:NSMakeRange(0,length)];
            if([observed isEqual:prefix]){[candidates addObject:bundle];matched[bundle]=@([matched[bundle] unsignedIntegerValue]+1);shortened|=bytes.length>nameBytes;}
        }
        if(!candidates.count)continue;
        NSMutableDictionary *record=[@{@"candidateBundles":candidates,@"association":candidates.count>1 ? @"ambiguousName" : shortened ? @"truncatedExecutableName" : @"executableName",@"bundleIdentityVerified":@NO} mutableCopy];
        for(NSString *key in @[@"pid",@"startedSeconds",@"startedMicroseconds",@"kernelState"])if(process[key])record[key]=process[key];
        if(records.count<64)[records addObject:record];else omitted++;
    }
    BOOL coverageComplete=omitted==0;
    for(NSDictionary *target in expected){
        NSString *bundle=target[@"bundle"];if(!axs_cachekeeper_bundle_id(bundle))continue;
        coverageComplete &= [target[@"executable"] length]>0;
        NSUInteger count=[matched[bundle] unsignedIntegerValue];
        [coverage addObject:@{@"bundle":bundle,@"nameSource":target[@"source"] ?: @"unavailable",@"state":![target[@"executable"] length] ? @"metadataUnavailable" : count ? @"nameMatched" : @"notObserved",@"matches":@(count)}];
    }
    for(NSDictionary *row in records)coverageComplete &= ![row[@"association"] isEqual:@"ambiguousName"];
    return @{@"state":coverageComplete ? @"available" : @"partial",@"enumerationState":@"available",@"targetCoverage":coverageComplete ? @"complete" : @"partial",@"identityScope":@"registeredExecutableNameHeuristicNotBundleIdentity",@"records":records,@"omittedProcesses":@(omitted),@"targets":coverage,@"absenceDoesNotProveAppExit":@YES};
}
NSDictionary *axs_cachekeeper_diagnose_processes_for_targets(NSArray<NSDictionary *> *targets) {
    int mib[3]={CTL_KERN,KERN_PROC,KERN_PROC_ALL};size_t size=0;NSMutableData *data=nil;int code=0;
    for(NSUInteger attempt=0;attempt<3;attempt++){
        if(sysctl(mib,3,NULL,&size,NULL,0)){code=errno;break;}
        if(size>4*1024*1024){code=EFBIG;break;}
        data=[NSMutableData dataWithLength:size+32*sizeof(struct kinfo_proc)];size=data.length;
        if(!sysctl(mib,3,data.mutableBytes,&size,NULL,0)){code=0;break;}code=errno;data=nil;if(code!=ENOMEM)break;
    }
    if(!data || code || size%sizeof(struct kinfo_proc))return @{@"state":@"unavailable",@"errorCode":@(code ?: EIO),@"identityScope":@"registeredExecutableNameHeuristicNotBundleIdentity",@"records":@[]};
    NSMutableArray *rows=[NSMutableArray new];struct kinfo_proc *entries=data.mutableBytes;
    for(NSUInteger i=0;i<size/sizeof(*entries);i++){
        char command[sizeof(entries[i].kp_proc.p_comm)+1]={0};memcpy(command,entries[i].kp_proc.p_comm,sizeof(entries[i].kp_proc.p_comm));
        NSString *name=[[NSString alloc] initWithBytes:command length:strnlen(command,sizeof(command)) encoding:NSUTF8StringEncoding];if(!name)continue;
        struct timeval start=entries[i].kp_proc.p_starttime;
        [rows addObject:@{@"command":name,@"pid":@(entries[i].kp_proc.p_pid),@"startedSeconds":@((long long)start.tv_sec),@"startedMicroseconds":@(start.tv_usec),@"kernelState":@((int)entries[i].kp_proc.p_stat)}];
    }
    return axs_cachekeeper_diagnose_match_processes(rows,targets,sizeof(entries[0].kp_proc.p_comm)-1);
}
NSDictionary *axs_cachekeeper_diagnose_processes(void) {return axs_cachekeeper_diagnose_processes_for_targets(@[]);}
NSDictionary *axs_cachekeeper_diagnose_system_plan(NSError **error) {
#if TARGET_OS_IPHONE
    static void *framework;static dispatch_once_t once;dispatch_once(&once,^{framework=dlopen("/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",RTLD_LAZY|RTLD_LOCAL);});
    if(!framework){AxsCacheKeeperDiagnoseFail(error,ENOENT);return nil;}
#endif
    NSMutableDictionary *cache=[NSMutableDictionary new];NSDictionary *plan=nil,*coverage=nil,*registry=nil;
    NSArray *installed=axs_cachekeeper_installed_applications_with_capacity_plan(cache,&coverage,&registry,&plan,error);
    if(!plan)return nil;
    NSMutableArray *metadata=[NSMutableArray new];
    for(NSDictionary *entry in installed){
        if(!axs_cachekeeper_bundle_id(entry[@"id"]))continue;
        NSMutableDictionary *row=[@{@"bundle":entry[@"id"]} mutableCopy];
        for(NSString *key in @[@"version",@"build",@"installationState"])
            if([entry[key] isKindOfClass:NSString.class] && [entry[key] length]<=128)row[key]=entry[key];
        [metadata addObject:row];
    }
    NSMutableArray *targets=[NSMutableArray new];
    for(NSString *bundle in AxsCacheKeeperDiagnoseProcessTargets()){
        NSDictionary *snapshot=cache[bundle][@"installation"];NSString *name=snapshot[@"_executable"];
        BOOL verified=[snapshot[@"installationState"] isEqual:@"verified"] && [name isKindOfClass:NSString.class] && name.length;
        NSMutableDictionary *target=[@{@"bundle":bundle,@"source":verified ? @"verifiedInstallationMetadata" : @"unavailable"} mutableCopy];
        if(verified)target[@"executable"]=name;[targets addObject:target];
    }
    NSMutableDictionary *out=[plan mutableCopy];out[@"applicationMetadata"]=metadata;out[@"processTargets"]=targets;return out;
}
static NSDictionary *AxsCacheKeeperDiagnoseCapacity(NSString *folder,NSDictionary *(^provider)(NSError **),NSTimeInterval seconds,BOOL (^progress)(NSDictionary *,NSError **)) {
    NSString *epoch=NSUUID.UUID.UUIDString,*request=[folder stringByAppendingPathComponent:@"capacityRequest.plist"];NSError *error=nil;
    if(!axs_cachekeeper_capacity_write_request(request,epoch,NO,&error))return @{@"state":@"outputError",@"stopReason":@"requestWriteFailed",@"errorCode":@(error.code)};
    __block NSDictionary *last=nil;__block NSArray *metadata=@[];
    AxsCacheKeeperCapacityService *service=[[AxsCacheKeeperCapacityService alloc] initWithFolder:folder provider:^NSDictionary *(NSError **error){
        NSDictionary *plan=provider ? provider(error) : nil;
        if([plan[@"applicationMetadata"] isKindOfClass:NSArray.class])metadata=[plan[@"applicationMetadata"] copy];
        return plan;
    } writer:^BOOL(NSDictionary *record,NSString *path){
        (void)path;last=[record copy];return YES;
    }];
    NSTimeInterval deadline=NSProcessInfo.processInfo.systemUptime+seconds,published=0;BOOL active=YES,budget=NO,publicationFailed=NO;
    NSError *publicationError=nil;
    while(active){@autoreleasepool{
        if(NSProcessInfo.processInfo.systemUptime>=deadline){budget=YES;break;}
        active=[service tick];
        NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        if(last && progress && now-published>=5){publicationFailed=!progress(last,&publicationError);published=now;if(publicationFailed)break;}
        if(active)usleep(1000);
    }}
    BOOL cancelFailed=NO;
    if(active){
        cancelFailed=!axs_cachekeeper_capacity_write_request(request,epoch,YES,&error);
        if(!cancelFailed)for(NSUInteger i=0;i<3 && active;i++)active=[service tick];
    }
    NSDictionary *closed=axs_cachekeeper_capacity_projection(last);
    if(![closed isKindOfClass:NSDictionary.class])closed=@{@"state":@"invalid"};
    NSDictionary *record=AxsCacheKeeperDiagnoseJSON(closed,0);
    NSData *encoded=[NSJSONSerialization dataWithJSONObject:record options:0 error:nil];
    BOOL overBudget=!encoded || encoded.length>20*1024*1024;
    if(publicationFailed || cancelFailed){
        NSMutableDictionary *failure=[@{@"state":@"outputError",@"stopReason":publicationFailed ? @"publicationFailed" : @"cancelWriteFailed",
            @"errorCode":@(publicationFailed ? publicationError.code : error.code),@"record":overBudget ? @{@"state":@"omitted"} : record,
            @"totalRoots":closed[@"totalRoots"] ?: @0,@"observedRoots":@([closed[@"roots"] count]),@"completedRoots":closed[@"completedRoots"] ?: @0} mutableCopy];
        if(publicationFailed && cancelFailed)failure[@"cancelErrorCode"]=@(error.code);
        return failure;
    }
    if(overBudget)return @{@"state":@"partial",@"stopReason":@"reportBudget",@"record":@{@"state":@"omitted"},@"totalRoots":closed[@"totalRoots"] ?: @0,@"observedRoots":@([closed[@"roots"] count]),@"completedRoots":closed[@"completedRoots"] ?: @0};
    return @{@"state":active ? @"partial" : [closed[@"state"] isEqual:@"complete"] ? @"complete" : @"partial",@"stopReason":budget ? @"timeBudget" : @"serviceFinished",@"record":record,@"applicationMetadata":metadata,@"metadataScope":@"displayEligibleRegistrations",@"liveSample":@YES};
}
NSDictionary *axs_cachekeeper_diagnose_capacity(NSString *folder,NSDictionary *(^provider)(NSError **),NSTimeInterval seconds) {
    return AxsCacheKeeperDiagnoseCapacity(folder,provider,seconds,nil);
}
NSDictionary *axs_cachekeeper_diagnose_report_projection(NSDictionary *report) {
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
    if(bytes && bytes.length<=AxsCacheKeeperDiagnoseReportLimit)return report;
    NSMutableDictionary *out=[report mutableCopy];out[@"outputDetailLimit"]=@"componentDetailsOmitted";
    if(![out[@"state"] isEqual:@"running"])out[@"state"]=@"partial";
    if(report[@"stateTimeline"]){NSMutableDictionary *timeline=[report[@"stateTimeline"] mutableCopy];
        timeline[@"state"]=@"partial";timeline[@"outputOmittedSamples"]=@([timeline[@"samples"] count]);timeline[@"samples"]=@[];out[@"stateTimeline"]=timeline;}
    for(NSString *key in @[@"savedBefore",@"savedAfter"]){
        NSDictionary *source=report[key];if(!source)continue;NSMutableArray *apps=[NSMutableArray new];
        for(NSDictionary *app in source[@"apps"]){NSMutableDictionary *row=[@{@"bundle":app[@"bundle"],@"configuration":app[@"configuration"] ?: @{}} mutableCopy];
            for(NSString *component in @[@"network",@"host",@"image",@"webkit",@"gurd",@"cleanup"]){NSDictionary *entry=app[component],*data=entry[@"data"];
                NSMutableDictionary *status=[NSMutableDictionary new];for(NSString *field in @[@"state",@"reason",@"errorCode",@"fileBytes",@"readBytes"])if(entry[field])status[field]=entry[field];
                if(data){status[@"detailOmitted"]=@"reportByteLimit";status[@"sourceUpdated"]=data[@"updated"] ?: @0;if(data[@"runtimeInfo"])status[@"runtimeInfo"]=data[@"runtimeInfo"];
                    if([component isEqual:@"gurd"] && [data[@"family"] isEqual:@"gurd"]){
                        NSMutableDictionary *evidence=[NSMutableDictionary new];
                        AxsCacheKeeperDiagnoseCopyRecentGurdOperations(data,evidence);
                        if(evidence.count){
                            for(NSString *field in @[@"updated",@"runtimeInfo",@"state",@"reason"])
                                if(data[field])evidence[field]=data[field];
                            status[@"data"]=evidence;
                        }
                    }
                    if ([component isEqual:@"image"]) {
                        NSMutableDictionary *evidence=[NSMutableDictionary new];
                        AxsCacheKeeperDiagnoseCopyImageEvidence(data,evidence);
                        if(evidence.count) {
                            if(data[@"runtimeInfo"])evidence[@"runtimeInfo"]=data[@"runtimeInfo"];
                            if(data[@"updated"])evidence[@"updated"]=data[@"updated"];
                            status[@"data"]=evidence;
                        }
                    }
                }
                row[component]=status;}
            [apps addObject:row];}
        NSMutableDictionary *compact=[source mutableCopy];compact[@"state"]=@"partial";compact[@"apps"]=apps;out[key]=compact;
    }
    NSDictionary *capacity=report[@"capacity"],*record=capacity[@"record"];
    if([record isKindOfClass:NSDictionary.class]){NSMutableArray *roots=[NSMutableArray new];
        for(NSDictionary *root in record[@"roots"]){NSMutableDictionary *summary=[root mutableCopy],*measurement=[root[@"measurement"] mutableCopy];
            if(measurement[@"nodes"]){measurement[@"nodesOmitted"]=@"reportByteLimit";[measurement removeObjectForKey:@"nodes"];}if(measurement)summary[@"measurement"]=measurement;[roots addObject:summary];}
        NSMutableDictionary *body=[record mutableCopy];body[@"roots"]=roots;body[@"sourceSchemaVersion"]=body[@"schemaVersion"] ?: @0;[body removeObjectForKey:@"schemaVersion"];
        NSMutableDictionary *compact=[capacity mutableCopy];if(![capacity[@"state"] isEqual:@"outputError"])compact[@"state"]=@"partial";
        [compact removeObjectForKey:@"record"];compact[@"measurementSummary"]=body;compact[@"detailScope"]=@"nodesOmittedForReportBudget";out[@"capacity"]=compact;}
    NSData *compactBytes=[NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
    if(compactBytes.length>AxsCacheKeeperDiagnoseReportLimit){
        out[@"outputDetailLimit"]=@"coverageOnly";
        for(NSString *key in @[@"savedBefore",@"savedAfter"]){NSDictionary *source=out[key];if(!source)continue;NSMutableArray *apps=[NSMutableArray new];
            for(NSDictionary *app in source[@"apps"]){NSMutableDictionary *row=[@{@"bundle":app[@"bundle"]} mutableCopy];
                for(NSString *component in @[@"network",@"host",@"image",@"webkit",@"gurd",@"cleanup"])row[component]=app[component][@"state"] ?: @"missing";
                [apps addObject:row];}
            out[key]=@{@"state":@"partial",@"apps":apps,@"omittedApps":source[@"omittedApps"] ?: @0,@"detailOmitted":@"reportByteLimit"};}
        NSDictionary *window=out[@"processWindow"];if(window)out[@"processWindow"]=@{@"state":@"partial",@"startedAt":window[@"startedAt"] ?: @0,@"finishedAt":window[@"finishedAt"] ?: @0,@"omittedSamples":@([window[@"samples"] count]),@"reason":@"reportByteLimit"};
    }
    return out;
}
BOOL axs_cachekeeper_diagnose_write_json(NSDictionary *report,NSString *directory,NSError **error) {
    if(error)*error=nil;report=axs_cachekeeper_diagnose_report_projection(report);NSData *bytes=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:error];
    if(!bytes || bytes.length>AxsCacheKeeperDiagnoseReportLimit)return AxsCacheKeeperDiagnoseFail(error,EFBIG);
    int parent=axs_cachekeeper_open_directory(directory);if(parent<0)return AxsCacheKeeperDiagnoseFail(error,errno);
    int code=0;
    struct stat parentBefore,target;
    if(fstat(parent,&parentBefore))code=errno;
    else if(fstatat(parent,"report.json",&target,AT_SYMLINK_NOFOLLOW)){
        if(errno!=ENOENT)code=errno;
    }else if(!S_ISREG(target.st_mode)){
        code=S_ISDIR(target.st_mode) ? EISDIR : S_ISLNK(target.st_mode) ? ELOOP : EINVAL;
    }
    if(code){close(parent);return AxsCacheKeeperDiagnoseFail(error,code);}
    NSString *temporary=[@".report-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd=openat(parent,temporary.fileSystemRepresentation,O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC|O_WRONLY,0600);
    if(fd<0){code=errno;close(parent);return AxsCacheKeeperDiagnoseFail(error,code);}
    NSUInteger written=0;
    while(written<bytes.length){
        ssize_t count=write(fd,(const char *)bytes.bytes+written,bytes.length-written);
        if(count<0 && errno==EINTR)continue;
        if(count<=0){code=count<0 ? errno : EIO;break;}
        written+=(NSUInteger)count;
    }
    if(!code && fsync(fd))code=errno;
    if(close(fd) && !code)code=errno;
    if(!code){
        struct stat parentNow;
        if(lstat(directory.fileSystemRepresentation,&parentNow))code=errno;
        else if(!S_ISDIR(parentNow.st_mode) || parentNow.st_dev!=parentBefore.st_dev ||
                parentNow.st_ino!=parentBefore.st_ino)code=ESTALE;
    }
    if(!code && renameat(parent,temporary.fileSystemRepresentation,parent,"report.json"))code=errno;
    if(code)unlinkat(parent,temporary.fileSystemRepresentation,0);
    close(parent);
    return !code || AxsCacheKeeperDiagnoseFail(error,code);
}
static NSArray *AxsCacheKeeperDiagnoseLargest(NSDictionary *record) {
    if(![record isKindOfClass:NSDictionary.class] || ![record[@"roots"] isKindOfClass:NSArray.class] || ![record[@"entries"] isKindOfClass:NSArray.class])return @[];
    NSMutableArray *apps=[NSMutableArray new];NSMutableDictionary *roots=[NSMutableDictionary new];
    for(NSDictionary *root in record[@"roots"])roots[root[@"id"]]=root;
    for(NSDictionary *entry in record[@"entries"]){
        uint64_t logical=0,allocated=0;NSUInteger completed=0,observed=0,shared=0;
        for(NSNumber *identifier in entry[@"rootIds"]){NSDictionary *root=roots[identifier],*measure=root[@"measurement"];if(!root)continue;observed++;logical+=[measure[@"logicalBytes"] unsignedLongLongValue];allocated+=[measure[@"allocatedBytes"] unsignedLongLongValue];shared += [root[@"owners"] count]>1;if([measure[@"state"] isEqual:@"complete"])completed++;}
        BOOL complete=[entry[@"state"] isEqual:@"registered"] && observed>0 && completed==[entry[@"rootIds"] count];
        [apps addObject:@{@"bundle":entry[@"bundle"],@"state":complete ? @"complete" : observed ? @"partial" : @"notMeasured",@"observedLogicalBytes":@(logical),@"observedAllocatedBytes":@(allocated),@"observedRoots":@(observed),@"declaredRoots":@([entry[@"rootIds"] count]),@"sharedRoots":@(shared)}];
    }
    [apps sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){return [b[@"observedLogicalBytes"] compare:a[@"observedLogicalBytes"]];}];
    return apps.count>20 ? [apps subarrayWithRange:NSMakeRange(0,20)] : apps;
}
static NSDictionary *AxsCacheKeeperDiagnoseFaultChanges(NSDictionary *before,NSDictionary *after) {
    NSMutableDictionary *old=[NSMutableDictionary new];for(NSDictionary *row in before[@"records"])old[row[@"id"]]=row;
    NSUInteger added=0,changed=0;for(NSDictionary *row in after[@"records"]){if(!old[row[@"id"]])added++;else if(![old[row[@"id"]] isEqual:row])changed++;}
    return @{@"newlyObserved":@(added),@"changed":@(changed),@"comparisonScope":@"boundedDirectoryMetadataOnly",@"missingDoesNotProveNoCrash":@YES};
}
static BOOL AxsCacheKeeperDiagnoseCompleteMarker(NSString *output,NSString *state,NSError **error) {
    int directory=axs_cachekeeper_open_directory(output);if(directory<0)return AxsCacheKeeperDiagnoseFail(error,errno);
    int fd=openat(directory,".completion-pending",O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    if(fd<0){int code=errno;close(directory);return AxsCacheKeeperDiagnoseFail(error,code);}
    NSData *text=[[NSString stringWithFormat:@"本轮自动采集已结束（%@）。请将同目录 report.json 发回，无需重新采集；缺失和失败由开发侧处理。\n",state] dataUsingEncoding:NSUTF8StringEncoding];
    NSUInteger offset=0;BOOL ok=YES;
    while(offset<text.length){ssize_t count=write(fd,(const char *)text.bytes+offset,text.length-offset);if(count<0 && errno==EINTR)continue;if(count<=0){ok=NO;break;}offset+=(NSUInteger)count;}
    if(ok)ok=!fsync(fd);int code=errno;if(close(fd)&&ok){ok=NO;code=errno;}
    if(ok && linkat(directory,".completion-pending",directory,"完成.txt",0)){ok=NO;code=errno;}
    unlinkat(directory,".completion-pending",0);close(directory);return ok ?: AxsCacheKeeperDiagnoseFail(error,code);
}
static NSDictionary *AxsCacheKeeperAcceptanceRow(NSArray *rows,NSString *bundle) {
    NSDictionary *match=nil;
    for(NSDictionary *row in rows){
        if(![row[@"bundle"] isEqual:bundle])continue;
        if(match)return nil;
        match=row;
    }
    return match;
}

static NSString *AxsCacheKeeperImageMissingEvidence(NSDictionary *profile,NSDictionary *installation,NSDictionary *saved,
    NSDictionary *processes,NSString *version) {
    NSString *bundle=profile[@"bundle"];
    if(![installation[@"installationState"] isEqual:@"verified"] ||
       ![installation[@"version"] length] || ![installation[@"build"] length])return @"installationUnverified";
    if(![installation[@"version"] isEqual:profile[@"version"]] || ![installation[@"build"] isEqual:profile[@"build"]])return @"installationVersionNotReviewed";
    NSDictionary *app=AxsCacheKeeperAcceptanceRow(saved[@"apps"],bundle);
    BOOL configurationMissing=[saved[@"configurationSource"] isEqual:@"missing"] ||
        [app[@"configuration"][@"state"] isEqual:@"missing"];
    if((![saved[@"configurationSource"] isEqual:@"available"] && ![saved[@"configurationSource"] isEqual:@"missing"]) ||
       [app[@"configuration"][@"invalidFields"] boolValue])return @"configurationNotReady";
    NSDictionary *image=app[@"image"][@"data"], *host=app[@"host"][@"data"];
    NSDictionary *runtime=image[@"runtimeInfo"];
    BOOL currentImage=[axs_cachekeeper_host_version_state(runtime,version) isEqual:@"currentVersion"];
    BOOL currentHost=[axs_cachekeeper_host_version_state(host[@"runtimeInfo"],version) isEqual:@"currentVersion"];
    if(currentImage && ([image[@"state"] isEqual:@"unsupported"] || [image[@"state"] isEqual:@"blocked"]))
        return @"imageSDKNotReady";
    if(currentHost && (![host[@"existingContainerGatePassed"] isEqual:@YES] || ![host[@"sharedAccessGranted"] isEqual:@YES] ||
       ![host[@"configurationReadState"] isEqual:@"readable"]))return @"hostAccessUnconfirmed";
    if(configurationMissing)return @"configurationNotYetRecorded";
    if([app[@"configuration"][@"enabled"] isEqual:@NO])return @"hostDisabled";
    if(![app[@"configuration"][@"enabled"] isEqual:@YES])return @"configurationNotReady";
    if(![app[@"image"][@"state"] isEqual:@"available"] || ![app[@"host"][@"state"] isEqual:@"available"]){
        if([app[@"image"][@"state"] isEqual:@"invalid"] || [app[@"host"][@"state"] isEqual:@"invalid"] ||
           [app[@"image"][@"state"] isEqual:@"readError"] || [app[@"host"][@"state"] isEqual:@"readError"])return @"hostReceiptUnavailable";
        return @"hostReceiptMissing";
    }
    if(!currentImage || !currentHost)return @"currentProducerNotObserved";
    if(![host[@"runtimeInfo"] isEqual:runtime])return @"producerVersionOrProcessMismatch";
    if ([image[@"state"] isEqual:@"disabled"] && [image[@"reason"] isEqual:@"appDisabled"]) return @"imagePolicyNotAdopted";
    if(![image[@"sdk"] isEqual:@"SDWebImage"] || ![image[@"installationCheck"][@"state"] isEqual:@"verified"] ||
       ![image[@"eligible"] unsignedIntegerValue] || ![image[@"reason"] isEqual:@"none"] ||
       ![@[@"ready",@"restricting",@"queued",@"apiCompleted"] containsObject:image[@"state"] ?: @""])return @"imageSDKNotReady";

    if (profile[@"source"]) {
        NSDictionary *discovery=axs_cachekeeper_image_discovery_projection(image[@"discoveryCheck"]);
        if (![discovery[@"stage"] isEqual:@"complete"] || ![discovery[@"failure"] isEqual:@"none"] ||
            ![discovery[@"imageKind"] isEqual:@"main"] || ![discovery[@"source"] isEqual:profile[@"source"]] ||
            ![discovery[@"classMask"] isEqual:profile[@"classMask"]]) return @"imageSourceNotReviewed";
        if ([profile[@"source"] isEqual:@"imageFingerprint"] &&
            (![discovery[@"schemaVersion"] isEqual:@2] || ![discovery[@"loadedRelation"][@"mainUUIDMatchesContract"] boolValue]))
            return @"imageSourceNotReviewed";
    }
    // 完整回执和技术摘要均来自已校验的投影。三个入口都要能按实例核对关闭后的转交。
    NSDictionary *writer=image[@"writeObservation"] ?: image[@"writerSummary"];
    NSDictionary *owners=image[@"ownerWriteEvidence"];
    NSArray *ownerEpochs=owners[@"epochs"];
    NSNumber *schema=image[@"writeObservation"] ? writer[@"schemaVersion"] : writer[@"sourceSchemaVersion"];
    if (![schema isEqual:@3] || ![owners[@"scope"] isEqual:@"singleImageCacheEngine"] ||
        ![writer[@"payloadBasis"] isEqual:@"lengthAtHookEntry"] || ![writer[@"allowedMeaning"] isEqual:@"originalCallForwarded"] ||
        ![ownerEpochs isKindOfClass:NSArray.class] || !ownerEpochs.count ||
        ownerEpochs.count!=[writer[@"lastEpoch"] unsignedIntegerValue] ||
        [writer[@"truncated"] boolValue] || [writer[@"overflow"] boolValue]) return @"ownerEvidenceUnavailable";
    for (NSDictionary *epoch in ownerEpochs)
        if (!axs_cachekeeper_write_boolean(epoch[@"omitted"]) || [epoch[@"omitted"] boolValue]) return @"ownerEvidenceUnavailable";
    NSDictionary *latest=[writer[@"epochs"] lastObject];
    NSString *mode=app[@"configuration"][@"mode"];
    if (![latest[@"epoch"] isEqual:writer[@"lastEpoch"]] || ![latest[@"installation"] unsignedIntegerValue])
        return @"ownerEvidenceUnavailable";
    NSNumber *expectedRestricted=[latest[@"mode"] isEqual:@"clean"] ? @0 : image[@"eligible"];
    if (![latest[@"enabled"] boolValue] || ![latest[@"identityState"] isEqual:@"verified"] ||
        (mode && ![mode isEqual:latest[@"mode"]]) || ![image[@"restricted"] isEqual:expectedRestricted])
        return @"imagePolicyNotAdopted";

    // Process names are only a correlation. Reject ambiguous/reused names and records predating this process.
    NSDictionary *target=AxsCacheKeeperAcceptanceRow(processes[@"targets"],bundle), *match=nil;
    if(![target[@"nameSource"] isEqual:@"verifiedInstallationMetadata"])return @"processMetadataUnavailable";
    if([target[@"state"] isEqual:@"notObserved"] && [target[@"matches"] isEqual:@0])return @"processNotObserved";
    if(![target[@"state"] isEqual:@"nameMatched"] || ![target[@"matches"] isEqual:@1])return @"processAmbiguous";
    for(NSDictionary *record in processes[@"records"]){
        if(![record[@"candidateBundles"] containsObject:bundle])continue;
        if(match || ![record[@"association"] isEqual:@"executableName"] ||
           ![record[@"candidateBundles"] isEqual:@[bundle]] || [record[@"pid"] integerValue]<=0)return @"processAmbiguous";
        match=record;
    }
    NSNumber *seconds=match[@"startedSeconds"], *microseconds=match[@"startedMicroseconds"];
    if(!seconds || !microseconds || seconds.doubleValue<=0 || microseconds.doubleValue<0 || microseconds.doubleValue>=1000000)return @"processNotObserved";
    double first=[runtime[@"firstObserved"] doubleValue], capture=[saved[@"capturedAt"] doubleValue];
    if(first<seconds.doubleValue+microseconds.doubleValue/1000000.0 || first>capture)return @"staleHostReceipt";
    for(NSDictionary *receipt in @[image,host]){
        double updated=[receipt[@"updated"] doubleValue];
        if(updated<first || updated>capture)return @"staleHostReceipt";
    }
    return nil;
}

NSDictionary *axs_cachekeeper_diagnose_target_readiness(NSDictionary *plan,NSDictionary *saved,
    NSDictionary *processes,NSString *packageVersion,BOOL verifierPassed) {
    NSMutableDictionary *targets=[NSMutableDictionary new];
    NSMutableArray *ready=[NSMutableArray new],*observe=[NSMutableArray new],*readyNames=[NSMutableArray new],*observeNames=[NSMutableArray new],*capabilities=[NSMutableArray new];
    for(NSString *bundle in AxsCacheKeeperDiagnoseTargets())
        targets[bundle]=@{@"scope":@"privateCache",@"state":@"notImplemented",@"reason":@"privateAdapterUnavailable"};
    for (NSDictionary *profile in AxsCacheKeeperImageAcceptanceProfiles()) {
        NSString *bundle=profile[@"bundle"];
        NSDictionary *installation=AxsCacheKeeperAcceptanceRow(plan[@"applicationMetadata"],bundle);
        NSString *targetReason=AxsCacheKeeperImageMissingEvidence(profile,installation,saved,processes,packageVersion);
        NSString *reason=verifierPassed ? targetReason : @"toolVerificationFailed";
        NSMutableArray *blockingReasons=[NSMutableArray new];
        if(!verifierPassed)[blockingReasons addObject:@"toolVerificationFailed"];
        if(targetReason)[blockingReasons addObject:targetReason];
        BOOL candidate=verifierPassed && [@[@"configurationNotYetRecorded",@"hostDisabled",@"hostReceiptMissing",@"currentProducerNotObserved",@"processNotObserved",@"imagePolicyNotAdopted"] containsObject:targetReason ?: @""];
        NSMutableDictionary *capability=[@{@"scope":profile[@"scope"],@"state":!reason ? @"readyToTest" : candidate ? @"observationCandidate" : @"waitingForEvidence",
            @"reason":reason ?: @"eligibleImageReceiptAndProcessObservation",
            @"targetEvidenceReason":targetReason ?: @"eligibleImageReceiptAndProcessObservation",@"blockingReasons":blockingReasons,
            @"processIdentityVerified":@NO} mutableCopy];
        for(NSString *key in @[@"version",@"build"])if(installation[key])capability[key]=installation[key];
        if ([bundle isEqual:AxsCacheKeeperMiHome]) targets[bundle]=capability;
        else {NSMutableDictionary *target=[targets[bundle] mutableCopy];target[@"capabilities"]=@[capability];targets[bundle]=target;}
        if (!reason) {[ready addObject:bundle];[readyNames addObject:profile[@"name"]];[capabilities addObject:@{@"bundle":bundle,@"scope":profile[@"scope"]}];}
        if (candidate) {[observe addObject:bundle];[observeNames addObject:profile[@"name"]];}
    }
    NSString *message;
    if (!verifierPassed) message=@"自动验证失败，请勿做功能验收。工具会继续采集并保存报告。";
    else if (readyNames.count) message=[NSString stringWithFormat:@"可以开始操作：%@。本轮只验上述普通图片范围；按交付步骤启用限写、加载新图片，再关闭限制并加载另一张新图片，保持同一进程。其他主体资源未获验收就绪。",[readyNames componentsJoinedByString:@"、"]];
    else if (observeNames.count) message=[NSString stringWithFormat:@"本轮可以正常打开%@，按交付步骤加载图片并保留进程，等待当前来源与对象证据；此提示仅允许普通观察。工具会在后台记录，无需重新运行。",[observeNames componentsJoinedByString:@"、"]];
    else message=@"当前图片能力记录尚不足，请勿做功能验收。工具会继续观察，无需重新运行。";
    return @{@"schemaVersion":@1,@"readyTargets":ready,@"observationTargets":observe,@"readyCapabilities":capabilities,@"targets":targets,@"message":message};
}

static BOOL AxsCacheKeeperDiagnoseReady(int descriptor,NSString *output,NSString *state,NSDictionary *readiness,BOOL prepared) {
    if(descriptor<0)return YES;
    NSMutableDictionary *message=[@{@"state":state,@"pid":@(getpid()),@"report":[output stringByAppendingPathComponent:@"report.json"],
        @"completionMarker":[output stringByAppendingPathComponent:@"完成.txt"],@"completion":@"pending"} mutableCopy];
    if(prepared){message[@"phase"]=[state isEqual:@"preparing"] ? @"verifying" : [state isEqual:@"windowClosed"] ? @"measuringCapacity" : @"observing";
        NSArray *eligible=readiness[@"readyTargets"] ?: @[];
        message[@"functionalAcceptanceAllowed"]=[NSNumber numberWithBool:eligible.count>0];
        message[@"readyTargets"]=eligible;
        message[@"readyCapabilities"]=readiness[@"readyCapabilities"] ?: @[];
        message[@"observationTargets"]=readiness[@"observationTargets"] ?: @[];
        message[@"message"]=readiness ? readiness[@"message"] : @"正在自动验证，请等待操作提示。";}
    NSData *ready=[NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    if(!ready){errno=EINVAL;return NO;}
    NSUInteger offset=0;while(offset<ready.length){ssize_t count=write(descriptor,(const char *)ready.bytes+offset,ready.length-offset);
        if(count<0 && errno==EINTR)continue;if(count<=0){if(!count)errno=EIO;return NO;}offset+=(NSUInteger)count;}
    ssize_t newline;do {newline=write(descriptor,"\n",1);}while(newline<0 && errno==EINTR);
    if(!newline)errno=EIO;
    return newline==1;
}
static BOOL AxsCacheKeeperDiagnosePersistedNotice(int *descriptor,NSString *output,NSString *state,NSDictionary *readiness) {
    if(AxsCacheKeeperDiagnoseReady(*descriptor,output,state,readiness,YES))return YES;
    int code=errno;
    if(*descriptor>=0)close(*descriptor);
    *descriptor=-1;
    // The report is already durable. A vanished terminal revokes only its
    // notification pipe; invalid descriptors and other write failures still fail.
    return code==EPIPE;
}
static void AxsCacheKeeperDiagnoseOptionalNotice(int *descriptor,NSString *output,NSString *state,NSDictionary *readiness) {
    if (*descriptor<0) return;
    if (!AxsCacheKeeperDiagnoseReady(*descriptor,output,state,readiness,YES) || [state isEqual:@"windowClosed"]) {
        close(*descriptor);*descriptor=-1;
    }
}
int axs_cachekeeper_diagnose_collect_with_preparation(NSString *outputBase,NSString *pluginFolder,NSArray<NSString *> *faultFolders,
    NSTimeInterval duration,NSTimeInterval capacitySeconds,NSDictionary *(^planProvider)(NSError **),
    NSDictionary *(^preparation)(NSString *),int readyDescriptor) {
    @autoreleasepool {
    int base=axs_cachekeeper_open_directory(outputBase);if(base<0)return 20;
    NSString *run=[@"CacheKeeper-" stringByAppendingString:NSUUID.UUID.UUIDString];
    if(mkdirat(base,run.fileSystemRepresentation,0700)){close(base);return 21;}close(base);
    NSString *output=[outputBase stringByAppendingPathComponent:run],*capacityFolder=[output stringByAppendingPathComponent:@"capacity"];
    if(![NSFileManager.defaultManager createDirectoryAtPath:capacityFolder withIntermediateDirectories:NO attributes:nil error:nil])return 21;
    // Suppress SIGPIPE before the first preparing/started write, not after it.
    if(readyDescriptor>=0 && fcntl(readyDescriptor,F_SETNOSIGPIPE,1)<0){close(readyDescriptor);return 23;}
    NSTimeInterval started=NSDate.date.timeIntervalSince1970;
    NSMutableDictionary *report=[@{@"schemaVersion":@2,@"toolVersion":@AXS_CACHEKEEPER_DIAGNOSE_VERSION,@"sourceRevision":@AXS_CACHEKEEPER_DIAGNOSE_SOURCE,
        @"environment":@{@"operatingSystem":NSProcessInfo.processInfo.operatingSystemVersionString,@"architecture":sizeof(void *)==8 ? @"64bit" : @"32bit"},
        @"state":@"running",@"phase":@"preparing",@"startedAt":@(started),@"observationSeconds":@(duration),@"capacityBudgetSeconds":@(capacitySeconds),
        @"safety":@{@"configurationModified":@NO,@"resourcesDeleted":@NO,@"businessContentRead":@NO,@"processMemoryRead":@NO,@"processAttached":@NO,@"systemSamplingTriggered":@NO},
        @"scope":@{@"capacity":@"currentSystemRegistryAllApplicationsWithinBudget",@"processes":@"registeredExecutableNameHeuristic",@"faults":@"existingSystemMetadataOnly"},
        @"capacity":@{@"state":@"notStarted",@"reason":@"afterObservationWindow"},
        @"limitations":@[@"No thread stack was collected; this report cannot determine the photo browsing hang root cause.",@"Executable name matching does not authenticate a live app bundle or prove responsiveness.",@"Capacity starts after the user observation window and is a non-atomic metadata traversal; observed bytes are not reclaimable bytes.",@"Private resource adapters and previously blocked runtime collection are not executed."]} mutableCopy];
    BOOL verifierPassed=YES;
    if(preparation){
        report[@"phase"]=@"verifying";report[@"networkVerification"]=@{@"state":@"running"};report[@"functionalAcceptanceAllowed"]=@NO;
        if(!axs_cachekeeper_diagnose_write_json(report,output,NULL)){if(readyDescriptor>=0)close(readyDescriptor);return 22;}
        if(!AxsCacheKeeperDiagnosePersistedNotice(&readyDescriptor,output,@"preparing",nil))return 23;
        NSDictionary *verification=preparation(output);
        if(![verification isKindOfClass:NSDictionary.class])verification=@{@"state":@"failed",@"reason":@"verificationResultInvalid"};
        report[@"networkVerification"]=verification;verifierPassed=[verification[@"state"] isEqual:@"passed"];
        NSMutableDictionary *safety=[report[@"safety"] mutableCopy];
        safety[@"resourcesDeleted"]=@([verification[@"fixtureCleanupPerformed"] boolValue]);
        safety[@"resourceDeletionScope"]=@"collectorOwnedVerificationFixturesOnly";safety[@"applicationResourcesDeleted"]=@NO;report[@"safety"]=safety;
        if(!axs_cachekeeper_diagnose_write_json(report,output,NULL)){if(readyDescriptor>=0)close(readyDescriptor);return 22;}
    }
    NSTimeInterval timelineBegan=NSProcessInfo.processInfo.systemUptime;
    AxsCacheKeeperStandaloneTimeline *timeline=[[AxsCacheKeeperStandaloneTimeline alloc] initWithFolder:pluginFolder bundles:AxsCacheKeeperDiagnoseProcessTargets() uptime:timelineBegan];
    [timeline sampleAtUptime:timelineBegan];report[@"stateTimeline"]=[timeline snapshot];
    dispatch_queue_t timelineQueue=dispatch_queue_create("dev.local.cachekeeper.diagnose.timeline",DISPATCH_QUEUE_SERIAL);
    dispatch_source_t timelineTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,timelineQueue);
    dispatch_source_set_timer(timelineTimer,dispatch_time(DISPATCH_TIME_NOW,0),NSEC_PER_SEC,NSEC_PER_SEC/10);
    dispatch_source_set_event_handler(timelineTimer,^{@autoreleasepool{[timeline sampleAtUptime:NSProcessInfo.processInfo.systemUptime];}});
    dispatch_resume(timelineTimer);
    @try {
    NSError *writeError=nil;if(!axs_cachekeeper_diagnose_write_json(report,output,&writeError))return 22;
    if(!preparation && readyDescriptor>=0){
        BOOL ready=AxsCacheKeeperDiagnoseReady(readyDescriptor,output,@"started",nil,NO);close(readyDescriptor);readyDescriptor=-1;
        if(!ready)return 23;
    }
    NSError *planError=nil;NSDictionary *plan=planProvider ? planProvider(&planError) : nil;
    NSMutableArray *registered=[NSMutableArray new];for(NSDictionary *entry in plan[@"registry"][@"entries"])if(axs_cachekeeper_bundle_id(entry[@"bundle"]))[registered addObject:entry[@"bundle"]];
    [registered addObjectsFromArray:AxsCacheKeeperDiagnoseProcessTargets()];
    NSArray *processTargets=plan[@"processTargets"];
    if(![processTargets isKindOfClass:NSArray.class]){NSMutableArray *missing=[NSMutableArray new];
        for(NSString *bundle in AxsCacheKeeperDiagnoseProcessTargets())[missing addObject:@{@"bundle":bundle,@"source":@"unavailable"}];processTargets=missing;}
    NSDictionary *savedBefore=axs_cachekeeper_diagnose_saved(pluginFolder,registered),*faultBefore=axs_cachekeeper_diagnose_fault_metadata(faultFolders);
    report[@"savedBefore"]=savedBefore;report[@"faultsBefore"]=faultBefore;report[@"phase"]=@"observing";
    NSTimeInterval begin=NSProcessInfo.processInfo.systemUptime,windowStarted=NSDate.date.timeIntervalSince1970,next=begin,published=begin-5;
    @synchronized(timeline) {for(NSString *bundle in registered)[timeline addBundle:bundle];}
    report[@"stateTimeline"]=[timeline snapshot];
    NSMutableArray *samples=[NSMutableArray new];
    if(preparation){
        [samples addObject:@{@"elapsed":@0,@"observation":axs_cachekeeper_diagnose_processes_for_targets(processTargets)}];next=begin+1;
        report[@"processWindow"]=@{@"state":@"running",@"startedAt":@(windowStarted),@"samples":[samples copy]};
        NSDictionary *readiness=axs_cachekeeper_diagnose_target_readiness(plan,savedBefore,samples.lastObject[@"observation"],
            @AXS_CACHEKEEPER_DIAGNOSE_VERSION,verifierPassed);
        report[@"targetReadiness"]=readiness;report[@"functionalAcceptanceAllowed"]=[NSNumber numberWithBool:[readiness[@"readyTargets"] count]>0];
        report[@"targetReadinessLatest"]=readiness;
        if ([readiness[@"readyTargets"] count]) report[@"targetFirstReadyElapsed"]=@0;
        report[@"acceptanceInstruction"]=readiness[@"message"];
        if(!axs_cachekeeper_diagnose_write_json(report,output,&writeError))return 22;published=begin;
        if(!AxsCacheKeeperDiagnosePersistedNotice(&readyDescriptor,output,@"started",readiness))return 23;
        if(readyDescriptor>=0){
            int flags=fcntl(readyDescriptor,F_GETFL);
            if((![readiness[@"observationTargets"] count] && ![readiness[@"readyTargets"] count]) || flags<0 ||
               fcntl(readyDescriptor,F_SETFL,flags|O_NONBLOCK)<0){
                close(readyDescriptor);readyDescriptor=-1;
            }
        }
    }
    NSString *publicationStage=nil;
    while(NSProcessInfo.processInfo.systemUptime<begin+duration){@autoreleasepool{
        NSTimeInterval now=NSProcessInfo.processInfo.systemUptime;
        if(now>=next){[samples addObject:@{@"elapsed":@(now-begin),@"observation":axs_cachekeeper_diagnose_processes_for_targets(processTargets)}];next=now+1;}
        if(now-published>=5){report[@"processWindow"]=@{@"state":@"running",@"startedAt":@(windowStarted),@"samples":[samples copy]};
            report[@"stateTimeline"]=[timeline snapshot];
            BOOL firstReady=NO,readinessChanged=NO;
            if(preparation){
                NSDictionary *current=axs_cachekeeper_diagnose_target_readiness(plan,[timeline imageReadinessSnapshotAtUptime:now],
                    samples.lastObject[@"observation"],@AXS_CACHEKEEPER_DIAGNOSE_VERSION,verifierPassed);
                BOOL eligible=[current[@"readyTargets"] count]>0;
                readinessChanged=![current[@"readyCapabilities"] isEqual:report[@"targetReadinessLatest"][@"readyCapabilities"]];
                firstReady=eligible && !report[@"targetFirstReadyElapsed"];
                if(firstReady)report[@"targetFirstReadyElapsed"]=@(now-begin);
                report[@"targetReadinessLatest"]=current;
                report[@"functionalAcceptanceAllowed"]=@(eligible);
                report[@"acceptanceInstruction"]=current[@"message"];
            }
            if(!axs_cachekeeper_diagnose_write_json(report,output,&writeError)){
                publicationStage=@"observationProgress";
                break;
            }
            if(readinessChanged)AxsCacheKeeperDiagnoseOptionalNotice(&readyDescriptor,output,
                [report[@"targetReadinessLatest"][@"readyTargets"] count] ? @"targetReady" : @"targetReadinessChanged",report[@"targetReadinessLatest"]);
            published=now;}
        usleep(50000);
    }}
    [samples addObject:@{@"elapsed":@(NSProcessInfo.processInfo.systemUptime-begin),@"observation":axs_cachekeeper_diagnose_processes_for_targets(processTargets)}];
    BOOL processAvailable=NO,processComplete=YES;for(NSDictionary *sample in samples){BOOL available=[sample[@"observation"][@"state"] isEqual:@"available"];processAvailable|=available || [sample[@"observation"][@"state"] isEqual:@"partial"];processComplete&=available;}
    if(publicationStage)processComplete=NO;
    report[@"processWindow"]=@{@"state":processComplete ? @"complete" : processAvailable ? @"partial" : @"unavailable",@"startedAt":@(windowStarted),@"finishedAt":@(NSDate.date.timeIntervalSince1970),@"samples":[samples copy],@"responsivenessMeasured":@NO};
    report[@"savedAfter"]=axs_cachekeeper_diagnose_saved(pluginFolder,registered);
    if(preparation){
        report[@"functionalAcceptanceAllowed"]=@NO;
        report[@"acceptanceInstruction"]=@"本轮操作观察已结束，无需继续操作。";
        NSMutableDictionary *end=[axs_cachekeeper_diagnose_target_readiness(plan,report[@"savedAfter"],samples.lastObject[@"observation"],
            @AXS_CACHEKEEPER_DIAGNOSE_VERSION,verifierPassed) mutableCopy];
        [end removeObjectForKey:@"message"];
        report[@"targetReadinessAtEnd"]=end;
    }
    NSDictionary *faultAfter=axs_cachekeeper_diagnose_fault_metadata(faultFolders);report[@"faultsAfter"]=faultAfter;report[@"faultChanges"]=AxsCacheKeeperDiagnoseFaultChanges(faultBefore,faultAfter);
    NSTimeInterval capacityStarted=NSDate.date.timeIntervalSince1970;
    if(!publicationStage){
        report[@"phase"]=@"measuringCapacity";
        if(!axs_cachekeeper_diagnose_write_json(report,output,&writeError))publicationStage=@"capacityStart";
        else if(readyDescriptor>=0)AxsCacheKeeperDiagnoseOptionalNotice(&readyDescriptor,output,@"windowClosed",
            @{@"message":report[@"acceptanceInstruction"]});
    }
    NSDictionary *capacity;
    if(publicationStage){
        report[@"outputFailure"]=@{@"stage":publicationStage,@"errorDomain":writeError.domain,
                                   @"errorCode":@(writeError.code)};
        capacity=@{@"state":@"notStarted",@"stopReason":@"reportPublicationFailed"};
        report[@"capacity"]=capacity;
    }else{
        capacity=AxsCacheKeeperDiagnoseCapacity(capacityFolder,^NSDictionary *(NSError **error){if(error)*error=planError;return plan;},capacitySeconds,^BOOL(NSDictionary *snapshot,NSError **error){
            report[@"capacity"]=@{@"state":@"running",@"startedAt":@(capacityStarted),
                @"progress":@{@"totalRoots":snapshot[@"totalRoots"] ?: @0,@"completedRoots":snapshot[@"completedRoots"] ?: @0,
                    @"failedRoots":snapshot[@"failedRoots"] ?: @0},@"detailScope":@"countsUntilTerminal"};
            report[@"stateTimeline"]=[timeline snapshot];
            return axs_cachekeeper_diagnose_write_json(report,output,error);
        });
        NSMutableDictionary *timed=[capacity mutableCopy];timed[@"startedAt"]=@(capacityStarted);timed[@"finishedAt"]=@(NSDate.date.timeIntervalSince1970);report[@"capacity"]=timed;
    }
    BOOL capacityOutputFailed=[capacity[@"state"] isEqual:@"outputError"];
    report[@"largestObservedApplications"]=AxsCacheKeeperDiagnoseLargest(capacity[@"record"]);
    dispatch_source_cancel(timelineTimer);dispatch_sync(timelineQueue,^{});
    [timeline sampleAtUptime:NSProcessInfo.processInfo.systemUptime force:YES];
    NSMutableDictionary *terminalTimeline=[[timeline snapshot] mutableCopy];terminalTimeline[@"collectionActiveThroughCapacity"]=[NSNumber numberWithBool:publicationStage==nil];
    terminalTimeline[@"collectionFinishedElapsed"]=@(NSProcessInfo.processInfo.systemUptime-timelineBegan);
    report[@"stateTimeline"]=terminalTimeline;
    BOOL complete=verifierPassed && [capacity[@"state"] isEqual:@"complete"] && processComplete &&
        [faultBefore[@"state"] isEqual:@"available"] && [faultAfter[@"state"] isEqual:@"available"] &&
        [savedBefore[@"configurationSource"] isEqual:@"available"] && [report[@"savedAfter"][@"configurationSource"] isEqual:@"available"] &&
        [savedBefore[@"state"] isEqual:@"complete"] && [report[@"savedAfter"][@"state"] isEqual:@"complete"] && [terminalTimeline[@"state"] isEqual:@"complete"];
    report[@"state"]=complete ? @"complete" : @"partial";report[@"phase"]=@"finished";report[@"finishedAt"]=@(NSDate.date.timeIntervalSince1970);
    if(!axs_cachekeeper_diagnose_write_json(report,output,&writeError))return 22;
    NSDictionary *publishedReport=axs_cachekeeper_diagnose_report_projection(report);
    if(!AxsCacheKeeperDiagnoseCompleteMarker(output,publishedReport[@"state"],&writeError))return 24;
    if(publicationStage || capacityOutputFailed)return 22;
    return [publishedReport[@"state"] isEqual:@"complete"] ? 0 : 2;
    } @finally {dispatch_source_cancel(timelineTimer);dispatch_sync(timelineQueue,^{});if(readyDescriptor>=0)close(readyDescriptor);}
    }
}
int axs_cachekeeper_diagnose_collect_with_plan(NSString *outputBase,NSString *pluginFolder,NSArray<NSString *> *faultFolders,
    NSTimeInterval duration,NSTimeInterval capacitySeconds,NSDictionary *(^planProvider)(NSError **),int readyDescriptor) {
    return axs_cachekeeper_diagnose_collect_with_preparation(outputBase,pluginFolder,faultFolders,duration,capacitySeconds,planProvider,nil,readyDescriptor);
}
int axs_cachekeeper_diagnose_collect(NSString *outputBase,NSString *pluginFolder,NSArray<NSString *> *faultFolders,NSTimeInterval duration,int readyDescriptor) {
    return axs_cachekeeper_diagnose_collect_with_plan(outputBase,pluginFolder,faultFolders,duration,1800,
        ^NSDictionary *(NSError **error){return axs_cachekeeper_diagnose_system_plan(error);},readyDescriptor);
}
