#define main axs_cachekeeper_existing_standalone_fixture
#import "standalone_diagnostics_tests.m"
#undef main
#import "../AxsCacheKeeperReceipts.h"
#import "../AxsCacheKeeperImageCacheStatus.h"
#import "../AxsCacheKeeperGurdStatus.h"
#include <sys/wait.h>

#if !defined(AXS_CACHEKEEPER_COVERAGE_BASELINE)
static void axs_cachekeeper_coverage_gurd_summary(NSString *base) {
    NSString *folder=axs_cachekeeper_standalone_directory(base,@"gurd-evidence");
    NSString *status=axs_cachekeeper_standalone_directory(folder,@"Status");
    NSDictionary *runtime=@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-202.1",@"firstObserved":@100};
    NSDictionary *empty=@{@"state":@"notRecorded",@"files":@0,@"logicalBytes":@0,@"allocatedBytes":@0,@"entries":@0,@"errorCode":@0};
    NSDictionary *partial=@{@"state":@"timeLimit",@"files":@1,@"logicalBytes":@128,@"allocatedBytes":@4096,@"entries":@2,@"errorCode":@0};
    NSDictionary *a=@{@"event":@1,@"runtimeInfo":runtime,@"configuration":@1,@"phase":@"skipped",@"reason":@"unsupportedHost",
        @"submission":@"notSubmitted",@"hostCompletion":@"notProvided",@"observation":@"notObserved",@"before":empty,@"after":empty,
        @"logicalDecrease":@0,@"allocatedDecrease":@0,@"physicalUniqueReclaimed":@"notMeasured"};
    NSMutableDictionary *b=[a mutableCopy];b[@"event"]=@2;
    NSMutableDictionary *c=[b mutableCopy];c[@"event"]=@3;c[@"reason"]=@"beforeSampleFailed";c[@"before"]=partial;
    NSDictionary *receipt=@{@"schemaVersion":@1,@"updated":[NSDate dateWithTimeIntervalSince1970:120],@"runtimeInfo":runtime,@"family":@"gurd",
        @"contract":@"aweme412021WhitelistV1",@"state":@"idle",@"reason":@"foreground",@"restriction":@"unsupported",@"background":@NO,@"operations":@[a,b,c]};
    NSString *bundle=@"test.gurd.summary";
    NSString *fixture=[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".gurd.plist"]];
    axs_cachekeeper_standalone_require([receipt writeToFile:fixture atomically:YES],"write original validated legacy Gurd input");
    NSDictionary *imageFailure=@{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"blocked",@"reason":@"sdkCallFailed",
        @"observed":@1,@"eligible":@1,@"restricted":@0,@"writesBlocked":@0,@"queued":@3,@"submitted":@3,
        @"apiCompleted":@1,@"apiFailed":@2,@"skipped":@0,@"pending":@0,@"updated":[NSDate dateWithTimeIntervalSince1970:120],
        @"bytesState":@"notMeasured",@"runtimeInfo":runtime};
    NSString *imagePath=[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".imagecache.plist"]];
    axs_cachekeeper_standalone_require([imageFailure writeToFile:imagePath atomically:YES],"save SDK failure without owner write observations");
    NSDictionary *saved=axs_cachekeeper_diagnose_saved(folder,@[bundle]);
    NSDictionary *ordinary=saved[@"apps"][0][@"image"][@"data"];
    axs_cachekeeper_standalone_require([ordinary[@"apiFailed"] isEqual:@2] && [ordinary[@"apiCompleted"] isEqual:@1],
        "saved image summary distinguishes failed SDK calls from completed calls");
    NSDictionary *entry=saved[@"apps"][0][@"gurd"],*data=entry[@"data"];
    NSDictionary *last=[data[@"operations"] lastObject];
    axs_cachekeeper_standalone_require([entry[@"detailScope"] isEqual:@"technicalSummary"] && [data[@"operations"] count]==2 &&
        [data[@"operations"][0][@"event"] isEqual:@2] && [data[@"operations"][0][@"reason"] isEqual:@"unsupportedHost"] &&
        [last[@"event"] isEqual:@3] && [last[@"before"] isEqual:partial] && [last[@"reason"] isEqual:@"beforeSampleFailed"] &&
        [last[@"submission"] isEqual:@"notSubmitted"] && [last[@"after"] isEqual:empty] && [data[@"reason"] isEqual:@"foreground"] &&
        [data[@"earlierOperationsOmitted"] isEqual:@1] && [last[@"scopeProof"] isEqual:@{@"state":@"notRecorded",@"source":@"legacyReceiptV1"}],
        "Gurd summary distinguishes foreground from latest failed operation and retains unknown historical scope");
    // Synthetic requested IDs exceed the aggregate byte budget without creating thousands of files.
    NSMutableArray *requested=[NSMutableArray arrayWithObject:bundle];
    NSString *padding=[@"a" stringByPaddingToLength:16384 withString:@"a" startingAtIndex:0];
    for(NSUInteger i=0;i<256;i++)[requested addObject:[NSString stringWithFormat:@"test.padding.%lu.%@",(unsigned long)i,padding]];
    NSDictionary *budgeted=axs_cachekeeper_diagnose_saved(folder,requested);
    NSDictionary *budgetImage=budgeted[@"apps"][0][@"image"];
    axs_cachekeeper_standalone_require([budgetImage[@"detailScope"] isEqual:@"budgetSummary"] &&
        [budgetImage[@"data"][@"apiFailed"] isEqual:@2],"snapshot budget preserves cumulative SDK failures");
    NSDictionary *small=budgeted[@"apps"][0][@"gurd"];
    axs_cachekeeper_standalone_require([budgeted[@"detailBudgetApplied"] isEqual:@YES] && [small[@"detailScope"] isEqual:@"budgetSummary"] &&
        [small[@"data"][@"operations"] isEqual:data[@"operations"]] && [small[@"data"][@"earlierOperationsOmitted"] isEqual:@1],
        "four-megabyte saved snapshot preserves latest Gurd result without double counting omissions");
    NSString *large=[@"x" stringByPaddingToLength:33*1024*1024 withString:@"x" startingAtIndex:0];
    NSDictionary *report=@{@"state":@"partial",@"savedAfter":saved,@"stateTimeline":@{@"samples":@[large]}};
    NSDictionary *output=axs_cachekeeper_diagnose_report_projection(report);
    NSDictionary *finalImage=output[@"savedAfter"][@"apps"][0][@"image"][@"data"];
    axs_cachekeeper_standalone_require([finalImage[@"submitted"] isEqual:@3] && [finalImage[@"apiFailed"] isEqual:@2] &&
        [finalImage[@"apiCompleted"] isEqual:@1],"report budget preserves SDK outcomes without owner observations");
    NSDictionary *compressed=output[@"savedAfter"][@"apps"][0][@"gurd"][@"data"];
    axs_cachekeeper_standalone_require([compressed[@"operations"] isEqual:data[@"operations"]] && [compressed[@"runtimeInfo"] isEqual:runtime] &&
        [compressed[@"earlierOperationsOmitted"] isEqual:@1],"second compaction keeps both Gurd observations and preserves prior omission count");

    NSMutableDictionary *proof=[axs_cachekeeper_gurd_scope_unproven_default() mutableCopy];
    NSString *digest=[@"a" stringByPaddingToLength:64 withString:@"a" startingAtIndex:0];
    [proof addEntriesFromDictionary:@{@"state":@"complete",@"candidateSource":@"testFixture",@"predicateVersion":@"fixtureV1",
        @"rootIdentity":@"fixture-root-name-not-for-export",@"candidateCount":@1,@"candidateDigest":digest,@"exclusionDigest":digest}];
    NSMutableDictionary *before=[partial mutableCopy], *after=[empty mutableCopy];
    before[@"state"]=@"complete";after[@"state"]=@"complete";
    NSMutableDictionary *first=[a mutableCopy];
    [first addEntriesFromDictionary:@{@"scopeProof":proof,@"phase":@"observed",@"submission":@"submitted",
        @"reason":@"none",@"observation":@"reduced",@"before":before,@"after":after,@"logicalDecrease":@128,@"allocatedDecrease":@4096}];
    NSMutableDictionary *second=[first mutableCopy];second[@"event"]=@2;
    NSMutableDictionary *current=[receipt mutableCopy];current[@"schemaVersion"]=@2;current[@"operations"]=@[first,second];
    axs_cachekeeper_standalone_require([current writeToFile:fixture atomically:YES],"write complete two-operation Gurd receipt");
    NSDictionary *pair=axs_cachekeeper_diagnose_saved(folder,@[bundle])[@"apps"][0][@"gurd"][@"data"];
    axs_cachekeeper_standalone_require([pair[@"operations"] count]==2 && !pair[@"earlierOperationsOmitted"] &&
        [pair[@"contract"] isEqual:@"aweme412021WhitelistV1"],
        "exactly two validated operations are retained without fabricated omissions");
    for(NSDictionary *op in pair[@"operations"]){
        NSDictionary *expected=@{@"state":@"complete",@"candidateCount":@1,@"candidateSource":@"testFixture",
            @"hostBundle":@"com.ss.iphone.ugc.Aweme",@"hostVersion":@"41.2.0",@"hostBuild":@"412021",@"hostIdentity":@"aweme-core-window-set-v1"};
        axs_cachekeeper_standalone_require([op[@"scopeProof"] isEqual:expected] && [op[@"runtimeInfo"] isEqual:runtime] &&
            [op[@"submission"] isEqual:@"submitted"] && [op[@"before"] isEqual:before] && [op[@"after"] isEqual:after],
            "both consecutive operations retain nonempty scope and complete samples without exporting root identity");
    }
}
static void axs_cachekeeper_coverage_owner_evidence(NSString *base) {
    NSString *bundle=@"com.xiaomi.mihome",*folder=axs_cachekeeper_standalone_directory(base,@"owner-evidence");
    NSString *status=axs_cachekeeper_standalone_directory(folder,@"Status");
    NSString *path=[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".imagecache.plist"]];
    AxsCacheKeeperWriteObservation observation={0};
    uint64_t first=axs_cachekeeper_write_epoch_begin(&observation,3,4,true,2);
    axs_cachekeeper_write_observe_owner(&observation,first,0,true,true,12);
    uint64_t second=axs_cachekeeper_write_epoch_begin(&observation,4,4,false,2);
    axs_cachekeeper_write_observe_owner(&observation,second,0,false,true,12);
    NSDictionary *blocked=@{@"owner":@12,@"dataBlocked":@1,@"dataForwarded":@0,@"extendedBlocked":@0,@"extendedForwarded":@0};
    NSDictionary *forwarded=@{@"owner":@12,@"dataBlocked":@0,@"dataForwarded":@1,@"extendedBlocked":@0,@"extendedForwarded":@0};
    NSDictionary *owners=@{@"schemaVersion":@1,@"scope":@"singleImageCacheEngine",@"epochs":@[
        @{@"epoch":@(first),@"owners":@[blocked],@"omitted":@NO},@{@"epoch":@(second),@"owners":@[forwarded],@"omitted":@NO}]};
    NSDictionary *image=@{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"disabled",@"reason":@"none",@"observed":@1,@"eligible":@0,@"restricted":@0,
        @"writesBlocked":@0,@"queued":@1,@"submitted":@1,@"apiCompleted":@0,@"apiFailed":@1,@"skipped":@0,@"pending":@0,@"bytesState":@"notMeasured",
        @"updated":[NSDate dateWithTimeIntervalSince1970:120],@"runtimeInfo":@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-252.1",@"firstObserved":@100},
        @"writeObservation":axs_cachekeeper_write_observation_record(observation),@"ownerWriteEvidence":axs_cachekeeper_owner_write_evidence_record(&observation),
        @"ownerAttribution":axs_cachekeeper_owner_attribution_record(&observation)};
    axs_cachekeeper_standalone_require([image writeToFile:path atomically:YES],"save two owner epochs");
    NSDictionary *saved=axs_cachekeeper_diagnose_saved(folder,@[bundle]);
    NSDictionary *envelope=saved[@"apps"][0][@"image"],*data=envelope[@"data"];
    NSArray *policies=data[@"ownerEpochPolicies"];
    axs_cachekeeper_standalone_require([envelope[@"detailScope"] isEqual:@"technicalSummary"] &&
        [data[@"ownerWriteEvidence"] isEqual:owners] && [data[@"ownerAttribution"] isEqual:axs_cachekeeper_owner_attribution_record(&observation)] && policies.count==2 &&
        [policies[0][@"epoch"] isEqual:@(first)] && [policies[0][@"mode"] isEqual:@"prevent"] && [policies[0][@"enabled"] isEqual:@YES] &&
        [policies[1][@"epoch"] isEqual:@(second)] && [policies[1][@"enabled"] isEqual:@NO] && [policies[1][@"installation"] isEqual:@4],
        "ordinary app retains owner evidence and policies for both epochs in one saved image");
    AxsCacheKeeperStandaloneTimeline *timeline=[[AxsCacheKeeperStandaloneTimeline alloc] initWithFolder:folder bundles:@[bundle] uptime:10];
    [timeline sampleAtUptime:10];BOOL matched=NO;
    for(NSDictionary *sample in [timeline snapshot][@"samples"])if([sample[@"component"] isEqual:@"image"] && [sample[@"data"][@"ownerWriteEvidence"] isEqual:owners]) {
        matched=[sample[@"data"][@"writeObservation"][@"epochs"] count]==2 && [sample[@"data"][@"apiFailed"] isEqual:@1] &&
            [sample[@"observation"] isEqual:@"initialSavedObservation"];
    }
    axs_cachekeeper_standalone_require(matched,"live timeline carries owner and writer epochs from a single image receipt");
    NSString *large=[@"x" stringByPaddingToLength:33*1024*1024 withString:@"x" startingAtIndex:0];
    NSDictionary *report=@{@"state":@"complete",@"savedAfter":saved,@"stateTimeline":@{@"samples":@[large]}};
    NSError *error=nil;
    axs_cachekeeper_standalone_require(axs_cachekeeper_diagnose_write_json(report,folder,&error),"write compact owner evidence report");
    NSData *bytes=[NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"report.json"]];
    NSDictionary *json=[NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil],*compact=json[@"savedAfter"][@"apps"][0][@"image"][@"data"];
    axs_cachekeeper_standalone_require([compact[@"ownerWriteEvidence"] isEqual:owners] && [compact[@"ownerAttribution"] isEqual:data[@"ownerAttribution"]] && [compact[@"ownerEpochPolicies"] isEqual:policies] &&
        [json[@"stateTimeline"][@"outputOmittedSamples"] isEqual:@1],"compact report keeps receipt evidence and marks unavailable live timeline");
}
#endif

static void axs_cachekeeper_coverage_saved(NSString *base) {
    NSString *folder=axs_cachekeeper_standalone_directory(base,@"coverage"),*status=axs_cachekeeper_standalone_directory(folder,@"Status");
    NSMutableDictionary *states=[NSMutableDictionary new];NSMutableArray *bundles=[NSMutableArray new];
    for(NSUInteger i=0;i<126;i++){NSString *bundle=[NSString stringWithFormat:@"test.coverage.app%03lu",(unsigned long)i];states[bundle]=@{@"enabled":@(i%2==0),@"mode":@"clean"};[bundles addObject:bundle];}
    axs_cachekeeper_standalone_require([states writeToFile:[folder stringByAppendingPathComponent:@"appEnabled.plist"] atomically:YES],"126 app configuration saved");
    for(NSUInteger i=126;i<300;i++)[bundles addObject:[NSString stringWithFormat:@"test.registered.app%03lu",(unsigned long)i]];
    NSDictionary *network=@{@"prevent":@NO,@"applied":@YES,@"updated":NSDate.date};
    axs_cachekeeper_standalone_require([network writeToFile:[status stringByAppendingPathComponent:[bundles.lastObject stringByAppendingString:@".network.plist"]] atomically:YES],"last configured app real source saved");
    AxsCacheKeeperWriteObservation observation={0};uint64_t epoch=axs_cachekeeper_write_epoch_begin(&observation,3,4,true,1);
    axs_cachekeeper_write_observe_payload(&observation,epoch,0,false,true);
    NSDictionary *image=@{@"schemaVersion":@1,@"sdk":@"SDWebImage",@"state":@"ready",@"reason":@"none",@"observed":@0,@"eligible":@0,@"restricted":@0,@"writesBlocked":@0,@"queued":@0,@"submitted":@0,@"apiCompleted":@0,@"skipped":@0,@"pending":@0,@"updated":[NSDate dateWithTimeIntervalSince1970:120],@"bytesState":@"notMeasured",@"writeObservation":axs_cachekeeper_write_observation_record(observation),@"runtimeInfo":@{@"schemaVersion":@1,@"packageVersion":@"0.7.2-233.1",@"firstObserved":@100}};
    NSString *imagePath=[status stringByAppendingPathComponent:[bundles.lastObject stringByAppendingString:@".imagecache.plist"]];
    axs_cachekeeper_standalone_require([image writeToFile:imagePath atomically:YES],"ordinary app valid writer evidence saved");
    NSDictionary *result=axs_cachekeeper_diagnose_saved(folder,bundles);
    axs_cachekeeper_standalone_require([result[@"apps"] count]==300 && [result[@"omittedApps"] isEqual:@0],"all 126 configured apps are covered in one invocation");
    NSDictionary *last=[result[@"apps"] lastObject];
    axs_cachekeeper_standalone_require([last[@"network"][@"state"] isEqual:@"available"] && [result[@"attemptedComponents"] isEqual:@1800],"missing sources never exhaust later app reads");
    NSDictionary *exported=last[@"image"][@"data"];
    axs_cachekeeper_standalone_require([exported[@"runtimeInfo"][@"packageVersion"] isEqual:@"0.7.2-233.1"] && [exported[@"bytesState"] isEqual:@"notMeasured"] &&
        [exported[@"writerSummary"][@"epochs"][0][@"data"][@"nonemptyAllowed"] isEqual:@1],"ordinary app summary retains exact nonempty epoch version and bytes uncertainty");
    NSUInteger actual=[[NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"appEnabled.plist"]] length]+[[NSData dataWithContentsOfFile:[status stringByAppendingPathComponent:[bundles.lastObject stringByAppendingString:@".network.plist"]]] length];
    actual+=[NSData dataWithContentsOfFile:imagePath].length;
    axs_cachekeeper_standalone_require([result[@"actualReadBytes"] unsignedLongLongValue]==actual,"actual read budget equals real bytes including configuration");
#if !defined(AXS_CACHEKEEPER_COVERAGE_BASELINE)
    axs_cachekeeper_coverage_owner_evidence(base);
    axs_cachekeeper_coverage_gurd_summary(base);
#endif
}
static void axs_cachekeeper_coverage_large_auto(NSString *base) {
    NSString *folder=axs_cachekeeper_standalone_directory(base,@"large-auto"),*status=axs_cachekeeper_standalone_directory(folder,@"Status");
    NSString *bundle=@"test.large.auto";NSMutableDictionary *directories=[NSMutableDictionary new];
    for(NSUInteger i=0;i<4000;i++)directories[[NSString stringWithFormat:@"Library/Caches/private-%lu",(unsigned long)i]]=@{@"bytes":@123,@"removed":@4};
    NSHashTable *identities=[NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality | NSPointerFunctionsStrongMemory];
    for(id row in directories.allValues)[identities addObject:row];
    fprintf(stderr,"RECEIPT_FIXTURE literalRows=%lu uniqueRows=%lu xmlValid=%d binaryValid=%d\n",(unsigned long)directories.count,(unsigned long)identities.count,
        [NSPropertyListSerialization propertyList:directories isValidForFormat:NSPropertyListXMLFormat_v1_0],
        [NSPropertyListSerialization propertyList:directories isValidForFormat:NSPropertyListBinaryFormat_v1_0]);
    // Real directory statistics are separate objects; a compiler-interned literal can exceed XML reference-width limits.
    for(NSString *key in directories.allKeys)directories[key]=[directories[key] mutableCopy];
    [identities removeAllObjects];for(id row in directories.allValues)[identities addObject:row];
    axs_cachekeeper_standalone_require(identities.count==4000 && [NSPropertyListSerialization propertyList:directories isValidForFormat:NSPropertyListXMLFormat_v1_0],"independent real directory rows form a valid XML receipt fixture");
    [AxsCacheKeeperReceipts configureWithStatusFolder:status];
    axs_cachekeeper_standalone_require([AxsCacheKeeperReceipts updateStatusForBundle:bundle phase:@"waiting" message:@"private-source-message" failed:0 effectivePaths:@[] discoveredPaths:@[] directories:directories],"actual receipt writer saves large valid cleanup status");
    NSString *path=[status stringByAppendingPathComponent:[bundle stringByAppendingString:@".auto.plist"]];NSData *before=[NSData dataWithContentsOfFile:path];
    axs_cachekeeper_standalone_require(before.length>256*1024,"real atomic writer output exceeds former tool limit");
    NSDictionary *result=axs_cachekeeper_diagnose_saved(folder,@[bundle]),*cleanup=result[@"apps"][0][@"cleanup"];
    axs_cachekeeper_standalone_require([cleanup[@"state"] isEqual:@"available"] && [cleanup[@"readBytes"] unsignedLongLongValue]==before.length,"valid large cleanup receipt remains readable through compact projection");
    NSString *json=[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:result options:0 error:nil] encoding:NSUTF8StringEncoding];
    axs_cachekeeper_standalone_require(![json containsString:@"private-"] && [[NSData dataWithContentsOfFile:path] isEqual:before],"large cleanup projection preserves input and omits private paths");
    NSDictionary *details=nil;NSError *error=nil;
    axs_cachekeeper_standalone_require(!axs_cachekeeper_capacity_read_plist_details(status,path.lastPathComponent,16,&error,&details) && [details[@"reason"] isEqual:@"sizeLimit"] && [details[@"readBytes"] isEqual:@0],"size rejection has exact reason and no invented read bytes");
    NSString *empty=[status stringByAppendingPathComponent:@"empty.plist"];axs_cachekeeper_standalone_require([NSData.data writeToFile:empty atomically:YES],"empty fixture saved");
    axs_cachekeeper_standalone_require(!axs_cachekeeper_capacity_read_plist_details(status,@"empty.plist",1024,&error,&details) && [details[@"reason"] isEqual:@"empty"],"empty file is distinct from size limit");
    axs_cachekeeper_standalone_directory(status,@"directory.plist");
    axs_cachekeeper_standalone_require(!axs_cachekeeper_capacity_read_plist_details(status,@"directory.plist",1024,&error,&details) && [details[@"reason"] isEqual:@"notRegular"],"directory source is distinct from malformed plist");
}
#if !defined(AXS_CACHEKEEPER_COVERAGE_BASELINE)
static void axs_cachekeeper_coverage_process(void) {
    NSArray *targets=@[@{@"bundle":@"com.baidu.netdisk",@"executable":@"netdisk_iPhone",@"source":@"verifiedInstallationMetadata"},
        @{@"bundle":@"test.alias",@"executable":@"netdisk_iPhone",@"source":@"verifiedInstallationMetadata"},@{@"bundle":@"test.missing",@"source":@"unavailable"}];
    NSDictionary *kernel=@{@"command":@"netdisk_iPhone",@"pid":@123,@"startedSeconds":@42,@"startedMicroseconds":@0,@"kernelState":@2};
    NSDictionary *result=axs_cachekeeper_diagnose_match_processes(@[kernel],targets,16);
    NSDictionary *row=[result[@"records"] firstObject];
    axs_cachekeeper_standalone_require([row[@"candidateBundles"] count]==2 && [row[@"association"] isEqual:@"ambiguousName"] && [row[@"bundleIdentityVerified"] isEqual:@NO],"registered executable matches actual name without pretending unique bundle identity");
    axs_cachekeeper_standalone_require([result[@"state"] isEqual:@"partial"] && [result[@"enumerationState"] isEqual:@"available"] && [result[@"targetCoverage"] isEqual:@"partial"],"enumeration success never hides missing or ambiguous target metadata");
    axs_cachekeeper_standalone_require(!row[@"command"] && [result[@"targets"][2][@"state"] isEqual:@"metadataUnavailable"],"unmatched names stay private and missing metadata is explicit");
    result=axs_cachekeeper_diagnose_match_processes(@[@{@"command":@"long-executable-",@"pid":@5}],@[@{@"bundle":@"test.long",@"executable":@"long-executable-name",@"source":@"verifiedInstallationMetadata"}],16);
    axs_cachekeeper_standalone_require([result[@"records"][0][@"association"] isEqual:@"truncatedExecutableName"],"kernel fixed-width name truncation remains explicit heuristic");
}
static void axs_cachekeeper_coverage_single_run(NSString *base) {
    NSString *reports=axs_cachekeeper_standalone_directory(base,@"reports"),*plugin=axs_cachekeeper_standalone_directory(base,@"plugin"),*fault=axs_cachekeeper_standalone_directory(base,@"fault"),*home=axs_cachekeeper_standalone_directory(base,@"single-run-home");
    axs_cachekeeper_standalone_require([[NSMutableData dataWithLength:1234] writeToFile:[home stringByAppendingPathComponent:@"kept"] atomically:YES],"single run file saved");
    NSDictionary *plan=axs_cachekeeper_standalone_plan(home);
    int result=axs_cachekeeper_diagnose_collect_with_plan(reports,plugin,@[fault],.05,5,^NSDictionary *(NSError **error){(void)error;return plan;},-1);
    axs_cachekeeper_standalone_require(result==0 || result==2,"single invocation settles without output failure");
    NSString *run=[[NSFileManager.defaultManager contentsOfDirectoryAtPath:reports error:nil] firstObject],*folder=[reports stringByAppendingPathComponent:run];
    NSDictionary *report=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"report.json"]] options:0 error:nil];
    axs_cachekeeper_standalone_require([report[@"capacity"][@"state"] isEqual:@"complete"] && [report[@"capacity"][@"record"][@"roots"][0][@"measurement"][@"logicalBytes"] isEqual:@1234],"same run capacity finishes beyond independent observation window");
    axs_cachekeeper_standalone_require([report[@"capacity"][@"startedAt"] doubleValue]>=[report[@"processWindow"][@"finishedAt"] doubleValue],"heavy capacity traversal starts only after observation ends");
    axs_cachekeeper_standalone_require([report[@"processWindow"][@"state"] isEqual:@"partial"],"enumeration succeeded with missing target metadata remains partial not unavailable");
    axs_cachekeeper_standalone_require([NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:@"完成.txt"]] && [report[@"phase"] isEqual:@"finished"],"completion marker exists only alongside final report");
}
static void axs_cachekeeper_coverage_ready(NSString *base) {
    int channel[2];axs_cachekeeper_standalone_require(!pipe(channel),"ready pipe");
    fcntl(channel[0],F_SETFL,O_NONBLOCK);int readDescriptor=channel[0];
    __block BOOL readyBeforeProvider=NO;
    int result=axs_cachekeeper_diagnose_collect_with_plan(base,base,@[],.02,.1,^NSDictionary *(NSError **error){
        char bytes[8192]={0};ssize_t count=read(readDescriptor,bytes,sizeof(bytes)-1);
        readyBeforeProvider=count>0 && memchr(bytes,'\n',(size_t)count)!=NULL;
        axs_cachekeeper_standalone_require(readyBeforeProvider,"durable ready arrives before slow provider begins");
        sleep(16);if(error)*error=[NSError errorWithDomain:NSPOSIXErrorDomain code:EACCES userInfo:nil];return nil;
    },channel[1]);
    close(channel[0]);axs_cachekeeper_standalone_require(readyBeforeProvider && result==2,"slow registry cannot consume launcher ready timeout");
}
static void axs_cachekeeper_coverage_budget(void) {
    NSString *large=[@"x" stringByPaddingToLength:1024*1024 withString:@"x" startingAtIndex:0];NSMutableArray *apps=[NSMutableArray new];
    for(NSUInteger i=0;i<40;i++)[apps addObject:@{@"bundle":[NSString stringWithFormat:@"test.budget.%lu",(unsigned long)i],@"configuration":@{},@"image":@{@"state":@"available",@"data":@{@"detail":large,@"updated":@120}}}];
    NSDictionary *source=@{@"state":@"complete",@"savedBefore":@{@"state":@"complete",@"apps":apps,@"omittedApps":@0}};
    NSDictionary *projected=axs_cachekeeper_diagnose_report_projection(source);
    axs_cachekeeper_standalone_require([projected[@"state"] isEqual:@"partial"] && [projected[@"savedBefore"][@"apps"] count]==40 &&
        [NSJSONSerialization dataWithJSONObject:projected options:0 error:nil].length<32*1024*1024,"oversize report preserves every app and becomes explicit terminal partial");
    axs_cachekeeper_standalone_require(!source[@"outputDetailLimit"],"budget projection does not mutate caller evidence");
    NSDictionary *failure=@{@"state":@"outputError",@"stopReason":@"publicationFailed",@"errorCode":@(ENOSPC),@"record":@{@"roots":@[]}};
    NSDictionary *failed=axs_cachekeeper_diagnose_report_projection(@{@"state":@"partial",@"savedBefore":source[@"savedBefore"],@"capacity":failure});
    axs_cachekeeper_standalone_require([failed[@"capacity"][@"state"] isEqual:@"outputError"] &&
        [failed[@"capacity"][@"errorCode"] isEqual:@(ENOSPC)] && [failed[@"capacity"][@"stopReason"] isEqual:@"publicationFailed"],
        "report byte budget preserves capacity output failure");
}
 #endif
int main(int argc,const char *argv[]) {@autoreleasepool{
    axs_cachekeeper_standalone_require(argc==3,"coverage scenario and directory supplied");NSString *base=@(argv[2]);
    if(!strcmp(argv[1],"saved"))axs_cachekeeper_coverage_saved(base);
    else if(!strcmp(argv[1],"large-auto"))axs_cachekeeper_coverage_large_auto(base);
#if !defined(AXS_CACHEKEEPER_COVERAGE_BASELINE)
    else if(!strcmp(argv[1],"process"))axs_cachekeeper_coverage_process();
    else if(!strcmp(argv[1],"single-run"))axs_cachekeeper_coverage_single_run(base);
    else if(!strcmp(argv[1],"ready"))axs_cachekeeper_coverage_ready(base);
    else if(!strcmp(argv[1],"budget"))axs_cachekeeper_coverage_budget();
#endif
    else axs_cachekeeper_standalone_require(NO,"known coverage scenario");
    printf("PASS: standalone coverage %s\n",argv[1]);return 0;
}}
